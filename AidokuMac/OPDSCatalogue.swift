import Foundation
#if canImport(FoundationXML)
import FoundationXML
#endif

nonisolated struct OPDSOrigin: Equatable, Sendable {
    let host: String
    let port: Int

    init?(_ url: URL) {
        guard let parts = URLComponents(url: url, resolvingAgainstBaseURL: true),
              parts.scheme?.lowercased() == "https", let host = parts.host?.lowercased(), !host.isEmpty,
              parts.user == nil, parts.password == nil, parts.fragment == nil else { return nil }
        self.host = host
        let port = parts.port ?? 443
        guard (1...65_535).contains(port) else { return nil }
        self.port = port
    }

    func permitsBasicCredentials(host: String, port: Int, scheme: String?, isProxy: Bool, failureCount: Int) -> Bool {
        !isProxy && failureCount == 0 && scheme?.lowercased() == "https" && host.lowercased() == self.host && port == self.port
    }
}

nonisolated struct OPDSCatalogue: Sendable {
    struct Entry: Sendable {
        let title: String
        let directory: URL?
        let archive: URL?
    }

    let title: String
    let entries: [Entry]
    let next: URL?

    static let maxFeedBytes = 2 * 1024 * 1024

    static func parse(_ data: Data, from url: URL) throws -> Self {
        guard data.count <= maxFeedBytes else { throw Failure.tooLarge }
        guard let origin = OPDSOrigin(url), let xml = String(data: data, encoding: .utf8),
              !xml.contains("\u{0}"), !xml.contains("<!DOCTYPE") else { throw Failure.invalidFeed }
        let delegate = FeedParser(base: url, origin: origin)
        let parser = XMLParser(data: data)
        parser.shouldProcessNamespaces = true
        parser.shouldResolveExternalEntities = false
#if os(macOS)
        parser.externalEntityResolvingPolicy = .never
#endif
        parser.delegate = delegate
        guard parser.parse(), delegate.isAtomFeed else { throw Failure.invalidFeed }
        return .init(title: delegate.title.isEmpty ? "OPDS" : delegate.title, entries: delegate.entries, next: delegate.next)
    }

    enum Failure: LocalizedError {
        case invalidFeed, tooLarge

        var errorDescription: String? {
            switch self {
            case .invalidFeed: "没有收到 OPDS 1.x 目录。请核对目录地址；网页表单登录暂不支持。"
            case .tooLarge: "目录超过大小限制。"
            }
        }
    }
}

private nonisolated final class FeedParser: NSObject, XMLParserDelegate {
    private static let atom = "http://www.w3.org/2005/Atom"
    private static let acquisition = "http://opds-spec.org/acquisition"
    private let origin: OPDSOrigin
    private var bases: [URL]
    private var fieldDepth: Int?
    private var text = ""
    private var entry: Draft?
    private(set) var isAtomFeed = false
    private(set) var title = ""
    private(set) var next: URL?
    private(set) var entries: [OPDSCatalogue.Entry] = []

    private struct Draft {
        var title = ""
        var directory: URL?
        var archive: URL?
    }

    init(base: URL, origin: OPDSOrigin) {
        self.bases = [base]
        self.origin = origin
    }

    func parser(_ parser: XMLParser, didStartElement name: String, namespaceURI: String?, qualifiedName: String?,
                attributes: [String: String]) {
        let depth = bases.count
        guard depth <= 64, let parentBase = bases.last else { parser.abortParsing(); return }
        let base = attributes["xml:base"].flatMap { URL(string: $0, relativeTo: parentBase)?.absoluteURL } ?? parentBase
        bases.append(base)
        guard namespaceURI == Self.atom else { return }
        if depth == 1 {
            isAtomFeed = name == "feed"
            if !isAtomFeed { parser.abortParsing() }
        } else if depth == 2, name == "entry" {
            entry = Draft()
        } else if name == "title", depth == 2 || (depth == 3 && entry != nil) {
            fieldDepth = depth
            text = ""
        } else if name == "link", let raw = attributes["href"], !raw.isEmpty,
                  let link = URL(string: raw, relativeTo: base)?.absoluteURL, OPDSOrigin(link) == origin {
            let rel = attributes["rel"] ?? "alternate"
            let type = attributes["type"]?.lowercased() ?? ""
            if depth == 2, rel == "next", next == nil {
                next = link
            } else if depth == 3, entry != nil {
                let mime = type.split(separator: ";", maxSplits: 1).first?.trimmingCharacters(in: .whitespaces)
                let cbz = ["application/vnd.comicbook+zip", "application/x-cbz"].contains(mime)
                    || (link.pathExtension.lowercased() == "cbz" && (type.isEmpty || mime == "application/zip" || mime == "application/octet-stream"))
                // A sample/preview is not a complete comic, even if offered as CBZ.
                if cbz, [Self.acquisition, Self.acquisition + "/open-access"].contains(rel), entry?.archive == nil {
                    entry?.archive = link
                } else if mime == "application/atom+xml", !rel.hasPrefix(Self.acquisition), entry?.directory == nil {
                    entry?.directory = link
                }
            }
        }
    }

    func parser(_ parser: XMLParser, foundCharacters string: String) {
        if fieldDepth != nil, text.count < 512 { text += String(string.prefix(512 - text.count)) }
    }

    func parser(_ parser: XMLParser, didEndElement name: String, namespaceURI: String?, qualifiedName: String?) {
        bases.removeLast()
        let depth = bases.count
        guard namespaceURI == Self.atom else { return }
        if name == "title", fieldDepth == depth {
            let value = text.trimmingCharacters(in: .whitespacesAndNewlines)
            if depth == 2 { title = value } else { entry?.title = value }
            fieldDepth = nil
        } else if name == "entry", depth == 2, let entry {
            if entries.count >= 2_000 { parser.abortParsing(); return }
            entries.append(.init(title: entry.title.isEmpty ? "未命名条目" : entry.title,
                                 directory: entry.directory, archive: entry.archive))
            self.entry = nil
        }
    }
}
