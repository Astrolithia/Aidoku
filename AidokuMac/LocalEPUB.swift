import Foundation
import SwiftSoup
import ZIPFoundation

/// Read the package spine in-place. XHTML becomes text or raster page references, never a web view.
nonisolated struct LocalEPUB {
    let title: String?
    let cover: String?
    let pages: [String]
    let text: String?

    private struct Item {
        let path: String
        let mime: String
        let properties: Set<String>

        var isImage: Bool {
            ["image/jpeg", "image/png", "image/gif", "image/webp", "image/avif"].contains(mime)
        }
    }

    static func load(_ archive: Archive, coverOnly: Bool) throws -> Self {
        let container = try xml(read("META-INF/container.xml", from: archive, limit: 128 * 1024))
        let root = try nodes("//*[local-name()='rootfile']", in: container)
            .first { $0.attribute(forName: "media-type")?.stringValue == "application/oebps-package+xml" }
        guard let raw = root?.attribute(forName: "full-path")?.stringValue,
              let packagePath = path(raw, relativeTo: "") else { throw Failure.package }
        let package = try xml(read(packagePath, from: archive, limit: 2 * 1024 * 1024))
        let title = try package.nodes(forXPath: "//*[local-name()='metadata']/*[local-name()='title']").first?.stringValue?
            .trimmingCharacters(in: .whitespacesAndNewlines)
        let fixedLayout = try nodes("//*[local-name()='metadata']/*[local-name()='meta'][@property='rendition:layout']", in: package)
            .contains { $0.stringValue?.trimmingCharacters(in: .whitespacesAndNewlines) == "pre-paginated" }
        let manifest = try nodes("//*[local-name()='manifest']/*[local-name()='item']", in: package)
        guard manifest.count <= 10_000 else { throw Failure.tooLarge }
        var items: [String: Item] = [:]
        var cover: String?
        for node in manifest {
            guard let id = node.attribute(forName: "id")?.stringValue, items[id] == nil,
                  let href = node.attribute(forName: "href")?.stringValue, let itemPath = path(href, relativeTo: packagePath) else { continue }
            let properties = Set((node.attribute(forName: "properties")?.stringValue ?? "").split(whereSeparator: \.isWhitespace).map(String.init))
            let item = Item(path: itemPath, mime: node.attribute(forName: "media-type")?.stringValue ?? "", properties: properties)
            items[id] = item
            if cover == nil, item.isImage, properties.contains("cover-image") { cover = item.path }
        }
        if cover == nil, let id = try nodes("//*[local-name()='metadata']/*[local-name()='meta'][@name='cover']", in: package)
            .first?.attribute(forName: "content")?.stringValue, let item = items[id], item.isImage { cover = item.path }
        if coverOnly, let cover { return Self(title: title, cover: cover, pages: [], text: nil) }

        let spine = try nodes("//*[local-name()='spine']/*[local-name()='itemref']", in: package)
        guard spine.count <= 4_000 else { throw Failure.tooLarge }
        let allowedImages = Set(items.values.filter(\.isImage).map(\.path))
        var pages: [String] = []
        var sections: [String] = []
        var textBytes = 0
        var markupBytes = 0
        var hasTextOnlySection = false
        let selected = coverOnly ? Array(spine.prefix(3)) : spine
        for node in selected where node.attribute(forName: "linear")?.stringValue != "no" {
            try Task.checkCancellation()
            guard let id = node.attribute(forName: "idref")?.stringValue, let item = items[id] else { continue }
            if item.properties.contains("nav") { continue }
            if item.isImage {
                if archive[item.path]?.type == .file { pages.append(item.path) }
            } else if ["application/xhtml+xml", "text/html", "image/svg+xml"].contains(item.mime) {
                let data = try read(item.path, from: archive, limit: 2 * 1024 * 1024)
                markupBytes += data.count
                guard markupBytes <= 48 * 1024 * 1024 else { throw Failure.tooLarge }
                let section = try contents(data, documentPath: item.path, images: allowedImages, archive: archive)
                pages.append(contentsOf: section.images)
                if !section.text.isEmpty, !coverOnly {
                    if section.images.isEmpty { hasTextOnlySection = true }
                    textBytes += section.text.utf8.count
                    guard textBytes <= 8 * 1024 * 1024 else { throw Failure.tooLarge }
                    sections.append(section.text)
                }
            }
            guard pages.count <= 10_000 else { throw Failure.tooLarge }
            if coverOnly, !pages.isEmpty { break }
        }
        // An illustrated novel still uses the text reader; fixed/image chapters remain full pages in spine order.
        if !sections.isEmpty, !fixedLayout || pages.isEmpty || hasTextOnlySection {
            return Self(title: title, cover: cover ?? pages.first, pages: [], text: sections.joined(separator: "\n\n"))
        }
        if !coverOnly, pages.isEmpty { throw Failure.empty }
        return Self(title: title, cover: cover ?? pages.first, pages: pages, text: nil)
    }

    static func read(_ path: String, from archive: Archive, limit: Int) throws -> Data {
        guard let entry = archive[path], entry.type == .file else { throw Failure.package }
        guard entry.uncompressedSize <= limit else { throw Failure.tooLarge }
        var data = Data()
        do {
            _ = try archive.extract(entry) { chunk in
                try Task.checkCancellation()
                guard chunk.count <= limit - data.count else { throw Failure.tooLarge }
                data.append(chunk)
            }
        } catch is CancellationError { throw CancellationError() }
        catch let error as Failure { throw error }
        catch { throw Failure.package }
        return data
    }

    private static func xml(_ data: Data) throws -> XMLDocument {
        guard let string = String(data: data, encoding: .utf8), !string.contains("\0"), !string.contains("<!DOCTYPE") else { throw Failure.package }
        return try XMLDocument(xmlString: string, options: [.nodeLoadExternalEntitiesNever])
    }

    private static func nodes(_ query: String, in xml: XMLDocument) throws -> [XMLElement] {
        try xml.nodes(forXPath: query).compactMap { $0 as? XMLElement }
    }

    private static func path(_ reference: String, relativeTo document: String) -> String? {
        let base = reference.split(separator: "#", maxSplits: 1, omittingEmptySubsequences: false).first ?? ""
        guard let relative = String(base).removingPercentEncoding, !relative.isEmpty, !relative.hasPrefix("/"),
              !relative.contains(":"), !relative.contains("?"), !relative.contains("\\"), !relative.contains("\0"),
              relative.utf8.count <= 4096 else { return nil }
        var parts = Array(document.split(separator: "/").dropLast())
        for part in relative.split(separator: "/") {
            if part == "." { continue }
            if part == ".." {
                guard !parts.isEmpty else { return nil }
                parts.removeLast()
            } else { parts.append(part) }
        }
        return parts.isEmpty ? nil : parts.joined(separator: "/")
    }

    private static func contents(_ data: Data, documentPath: String, images: Set<String>, archive: Archive) throws -> (images: [String], text: String) {
        guard let markup = String(data: data, encoding: .utf8) else { throw Failure.package }
        let doc = try SwiftSoup.parse(markup)
        guard let body = doc.body() else { return ([], "") }
        _ = try body.select("script,style,nav,noscript,iframe,rp,rt,[hidden]").remove()
        var pages: [String] = []
        for image in try body.select("img,svg image").array() {
            let name = image.tagName() == "img" ? "src" : (image.hasAttr("href") ? "href" : "xlink:href")
            if let candidate = path(try image.attr(name), relativeTo: documentPath),
               images.contains(candidate), archive[candidate]?.type == .file { pages.append(candidate) }
        }
        let block: Set<String> = ["p", "div", "section", "article", "blockquote", "li", "h1", "h2", "h3", "h4", "h5", "h6", "tr", "pre", "br"]
        var text = ""
        var pending: [(Node, Bool)] = [(body, false)]
        while let (node, exiting) = pending.popLast() {
            if let leaf = node as? TextNode {
                text += leaf.getWholeText().replacingOccurrences(of: #"[\t\r\n ]+"#, with: " ", options: .regularExpression)
            } else if let element = node as? Element {
                let breaks = block.contains(element.tagName())
                if breaks, !text.isEmpty { text += "\n" }
                if !exiting {
                    if breaks { pending.append((node, true)) }
                    pending.append(contentsOf: element.getChildNodes().reversed().map { ($0, false) })
                }
            }
        }
        return (pages, text.split(separator: "\n").map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }
            .filter { !$0.isEmpty }.joined(separator: "\n\n"))
    }

    enum Failure: LocalizedError {
        case package, empty, tooLarge

        var errorDescription: String? {
            switch self {
            case .package: "无法读取 EPUB 内容。文件可能损坏、使用了不支持的格式或受 DRM 保护。"
            case .empty: "EPUB 中没有可阅读的正文或图片。"
            case .tooLarge: "EPUB 的单个资源或整本正文超过读取上限。"
            }
        }
    }
}
