import Foundation
import SwiftSoup
import ZIPFoundation

/// Read the package spine in-place. XHTML becomes text or raster page references, never a web view.
nonisolated struct LocalEPUB {
    let title: String?
    let cover: String?
    let pages: [String]
    let text: String?

    /// TextKit positions are UTF-16 offsets. Pre-2.4.2 ingests advertised grapheme counts.
    struct TextLength: Sendable {
        let utf16: Int
        private let legacy: Int

        init(_ text: String) {
            utf16 = text.utf16.count
            legacy = text.count
        }

        func matches(_ advertised: Int) -> Bool {
            advertised > 0 && (advertised == utf16 || advertised == legacy)
        }
    }

    private struct Item {
        let path: String
        let mime: String
        let properties: Set<String>

        var isImage: Bool {
            ["image/jpeg", "image/png", "image/gif", "image/webp", "image/avif"].contains(mime)
        }
    }

    static func load(_ archive: Archive, coverOnly: Bool) throws -> Self {
        let container = try XMLDoc(read("META-INF/container.xml", from: archive, limit: 128 * 1024))
        let root = try container.nodes(localName: "rootfile")
            .first { $0.attribute("media-type") == "application/oebps-package+xml" }
        guard let raw = root?.attribute("full-path"),
              let packagePath = path(raw, relativeTo: "") else { throw Failure.package }
        let package = try XMLDoc(read(packagePath, from: archive, limit: 2 * 1024 * 1024))
        let title = try package.nodes(parentLocalName: "metadata", localName: "title").first?.text?
            .trimmingCharacters(in: .whitespacesAndNewlines)
        let fixedLayout = try package.nodes(parentLocalName: "metadata", localName: "meta")
            .filter { $0.attribute("property") == "rendition:layout" }
            .contains { $0.text?.trimmingCharacters(in: .whitespacesAndNewlines) == "pre-paginated" }
        let manifest = try package.nodes(parentLocalName: "manifest", localName: "item")
        guard manifest.count <= 10_000 else { throw Failure.tooLarge }
        var items: [String: Item] = [:]
        var cover: String?
        for node in manifest {
            guard let id = node.attribute("id"), items[id] == nil,
                  let href = node.attribute("href"), let itemPath = path(href, relativeTo: packagePath) else { continue }
            let properties = Set((node.attribute("properties") ?? "").split(whereSeparator: \.isWhitespace).map(String.init))
            let item = Item(path: itemPath, mime: node.attribute("media-type") ?? "", properties: properties)
            items[id] = item
            if cover == nil, item.isImage, properties.contains("cover-image") { cover = item.path }
        }
        if cover == nil, let id = try package.nodes(parentLocalName: "metadata", localName: "meta")
            .first(where: { $0.attribute("name") == "cover" })?.attribute("content"),
           let item = items[id], item.isImage { cover = item.path }
        if coverOnly, let cover { return Self(title: title, cover: cover, pages: [], text: nil) }

        let spine = try package.nodes(parentLocalName: "spine", localName: "itemref")
        guard spine.count <= 4_000 else { throw Failure.tooLarge }
        let allowedImages = Set(items.values.filter(\.isImage).map(\.path))
        var pages: [String] = []
        var sections: [String] = []
        var textBytes = 0
        var markupBytes = 0
        var hasTextOnlySection = false
        let selected = coverOnly ? Array(spine.prefix(3)) : spine
        for node in selected where node.attribute("linear") != "no" {
            try Task.checkCancellation()
            guard let id = node.attribute("idref"), let item = items[id] else { continue }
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

    private struct XMLTag {
#if os(macOS)
        let element: XMLElement

        func attribute(_ name: String) -> String? {
            element.attribute(forName: name)?.stringValue
        }

        var text: String? {
            element.stringValue
        }
#else
        let element: Element

        func attribute(_ name: String) -> String? {
            guard element.hasAttr(name) else { return nil }
            return try? element.attr(name)
        }

        var text: String? {
            try? element.text()
        }
#endif
    }

    private struct XMLDoc {
#if os(macOS)
        let document: XMLDocument

        init(_ data: Data) throws {
            guard let string = String(data: data, encoding: .utf8), !string.contains("\0"), !string.contains("<!DOCTYPE") else {
                throw Failure.package
            }
            document = try XMLDocument(xmlString: string, options: [.nodeLoadExternalEntitiesNever])
        }

        func nodes(localName: String) throws -> [XMLTag] {
            try document.nodes(forXPath: "//*[local-name()='\(localName)']")
                .compactMap { ($0 as? XMLElement).map(XMLTag.init) }
        }

        func nodes(parentLocalName: String, localName: String) throws -> [XMLTag] {
            try document.nodes(forXPath: "//*[local-name()='\(parentLocalName)']/*[local-name()='\(localName)']")
                .compactMap { ($0 as? XMLElement).map(XMLTag.init) }
        }
#else
        let document: Document

        init(_ data: Data) throws {
            guard let string = String(data: data, encoding: .utf8), !string.contains("\0"), !string.contains("<!DOCTYPE") else {
                throw Failure.package
            }
            document = try SwiftSoup.parse(string, "", Parser.xmlParser())
        }

        func nodes(localName: String) throws -> [XMLTag] {
            try document.getAllElements().array()
                .filter { Self.localTagName($0) == localName }
                .map(XMLTag.init)
        }

        func nodes(parentLocalName: String, localName: String) throws -> [XMLTag] {
            try document.getAllElements().array()
                .filter { element in
                    Self.localTagName(element) == localName
                        && element.parent().map(Self.localTagName) == parentLocalName
                }
                .map(XMLTag.init)
        }

        private static func localTagName(_ element: Element) -> String {
            let name = element.tagName()
            if let colon = name.lastIndex(of: ":") {
                return String(name[name.index(after: colon)...]).lowercased()
            }
            return name.lowercased()
        }
#endif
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
