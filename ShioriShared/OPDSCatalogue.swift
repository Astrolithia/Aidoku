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

nonisolated struct OPDSAcquisition: Hashable, Sendable {
    enum Format: String, Codable, CaseIterable, Sendable {
        case cbz, epub

        var label: String { rawValue.uppercased() }

        var acceptHeader: String {
            switch self {
            case .cbz: "application/vnd.comicbook+zip, application/x-cbz, application/zip, application/octet-stream"
            case .epub: "application/epub+zip, application/zip;q=0.5, application/octet-stream;q=0.5"
            }
        }
    }

    let url: URL
    let format: Format
    // Native requests use the API URL, but the same volume must keep its previous OPDS shelf key.
    let identityURL: URL
    let edition: ShioriBookEdition?

    init(url: URL, format: Format, identityURL: URL? = nil, edition: ShioriBookEdition? = nil) {
        self.url = url
        self.format = format
        self.identityURL = identityURL ?? url
        self.edition = edition
    }
}

nonisolated struct OPDSCatalogue: Sendable {
    struct Entry: Hashable, Sendable {
        let title: String
        let directory: URL?
        let acquisitions: [OPDSAcquisition]
        let publication: URL?
        let artwork: OPDSArtwork
        let category: String?
        let mediaFormat: OPDSAcquisition.Format?
        let missingVolumes: [Int]
        let characters: Int?

        init(
            title: String,
            directory: URL?,
            acquisitions: [OPDSAcquisition],
            publication: URL?,
            artwork: OPDSArtwork,
            category: String? = nil,
            mediaFormat: OPDSAcquisition.Format? = nil,
            missingVolumes: [Int] = [],
            characters: Int? = nil
        ) {
            self.title = title
            self.directory = directory
            self.acquisitions = acquisitions
            self.publication = publication
            self.artwork = artwork
            let cleanCat = category?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
            self.category = cleanCat.isEmpty ? nil : cleanCat
            self.mediaFormat = mediaFormat
            self.missingVolumes = missingVolumes
            self.characters = (characters ?? 0) > 0 ? characters : nil
        }

        // Only CBZ acquisitions are evidence for comic volume grouping.
        var archive: URL? { acquisitions.first { $0.format == .cbz }?.url }
    }

    let title: String
    let entries: [Entry]
    let next: URL?
    let artwork: OPDSArtwork
    let seriesID: String?
    let seriesCategory: String?
    let missingVolumes: [Int]
    let hasUnnumberedVolumes: Bool

    init(
        title: String,
        entries: [Entry],
        next: URL?,
        artwork: OPDSArtwork,
        seriesID: String? = nil,
        seriesCategory: String? = nil,
        missingVolumes: [Int] = [],
        hasUnnumberedVolumes: Bool = false
    ) {
        self.title = title
        self.entries = entries
        self.next = next
        self.artwork = artwork
        self.seriesID = seriesID
        let cleanCat = seriesCategory?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        self.seriesCategory = cleanCat.isEmpty ? nil : cleanCat
        self.missingVolumes = missingVolumes
        self.hasUnnumberedVolumes = hasUnnumberedVolumes
    }

    /// Filter only what has already loaded. Don't send a reading interest to the catalogue or fetch sibling pages.
    func matching(_ query: String) -> Self {
        let terms = query.split(whereSeparator: \.isWhitespace).map(String.init)
        guard !terms.isEmpty else { return self }
        let results = entries.filter { entry in
            terms.allSatisfy { term in
                entry.title.range(of: term, options: [.caseInsensitive, .diacriticInsensitive, .widthInsensitive]) != nil
            }
        }
        return Self(
            title: title,
            entries: results,
            next: next,
            artwork: artwork,
            seriesID: seriesID,
            seriesCategory: seriesCategory,
            missingVolumes: missingVolumes,
            hasUnnumberedVolumes: hasUnnumberedVolumes
        )
    }

    /// A folder preview describes only this page, without traversing nested folders or pagination.
    var directoryPreview: OPDSDirectoryPreview {
        let publications = Set(entries.compactMap(\.publication))
        let representative = entries.first { $0.publication != nil && !$0.artwork.urls.isEmpty }
            ?? entries.first { $0.directory == nil && !$0.artwork.urls.isEmpty }
        let preview = artwork.urls.isEmpty ? representative?.artwork ?? OPDSArtwork() : artwork
        return .init(artwork: preview, publicationsOnPage: publications.count, hasMore: next != nil)
    }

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
        return .init(title: delegate.title.isEmpty ? "OPDS" : delegate.title, entries: delegate.entries,
                     next: delegate.next, artwork: delegate.artwork)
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

nonisolated struct OPDSDirectoryPreview: Equatable, Sendable {
    let artwork: OPDSArtwork
    let publicationsOnPage: Int
    let hasMore: Bool

    var backgroundBooks: Int { min(max(publicationsOnPage - 1, 0), 2) }

    var stackLabel: String? {
        guard backgroundBooks > 0 else { return nil }
        return "\(publicationsOnPage.formatted())\(hasMore ? "+" : "") 册"
    }
}

nonisolated struct OPDSArtwork: Hashable, Sendable {
    private(set) var thumbnail: URL?
    private(set) var cover: URL?

    var urls: [URL] { [thumbnail, cover == thumbnail ? nil : cover].compactMap { $0 } }

    @discardableResult
    mutating func add(_ url: URL, relation: String, mime: String?) -> Bool {
        let prefixes = ["http://opds-spec.org/", "https://opds-spec.org/"]
        let standard = prefixes.first(where: relation.hasPrefix).map { String(relation.dropFirst($0.count)) } ?? relation
        let isThumbnail = ["image/thumbnail", "thumbnail", "http://stanza.cloudapp.net/thumbnail"].contains(standard)
        let isCover = ["image", "cover", "http://stanza.cloudapp.net/cover"].contains(standard)
        guard isThumbnail || isCover else { return false }
        if mime == nil || mime?.hasPrefix("image/") == true || mime == "application/octet-stream" {
            if isThumbnail, thumbnail == nil { thumbnail = url }
            if isCover, cover == nil { cover = url }
        }
        return true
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
    private(set) var artwork = OPDSArtwork()
    private(set) var entries: [OPDSCatalogue.Entry] = []

    private struct Draft {
        var title = ""
        var directory: URL?
        var acquisitions: [OPDSAcquisition.Format: URL] = [:]
        var publication: URL?
        var artwork = OPDSArtwork()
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
            let rawRelation = attributes["rel"] ?? "alternate"
            let securePrefix = "https://opds-spec.org/"
            let rel = rawRelation.hasPrefix(securePrefix) ? "http://opds-spec.org/" + rawRelation.dropFirst(securePrefix.count) : rawRelation
            let type = attributes["type"]?.lowercased() ?? ""
            let mime = type.split(separator: ";", maxSplits: 1).first?.trimmingCharacters(in: .whitespaces)
            if depth == 2 {
                if rel == "next", next == nil { next = link }
                artwork.add(link, relation: rel, mime: mime)
            } else if depth == 3, entry != nil {
                if entry?.artwork.add(link, relation: rel, mime: mime) == true { return }
                let fullPublication = [Self.acquisition, Self.acquisition + "/open-access"].contains(rel)
                if fullPublication, mime != "application/atom+xml", mime != "text/html" {
                    if entry?.publication == nil { entry?.publication = link }
                    // EPUB requires an explicit MIME type. Keep CBZ's existing extension fallback.
                    if mime == "application/epub+zip", entry?.acquisitions[.epub] == nil {
                        entry?.acquisitions[.epub] = link
                    } else if entry?.acquisitions[.cbz] == nil,
                              ["application/vnd.comicbook+zip", "application/x-cbz"].contains(mime)
                                || (link.pathExtension.lowercased() == "cbz"
                                    && (type.isEmpty || mime == "application/zip" || mime == "application/octet-stream")) {
                        entry?.acquisitions[.cbz] = link
                    }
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
            let acquisitions = OPDSAcquisition.Format.allCases.compactMap { format in
                entry.acquisitions[format].map { OPDSAcquisition(url: $0, format: format) }
            }
            entries.append(.init(title: entry.title.isEmpty ? "未命名条目" : entry.title,
                                 directory: entry.directory, acquisitions: acquisitions, publication: entry.publication, artwork: entry.artwork))
            self.entry = nil
        }
    }
}
