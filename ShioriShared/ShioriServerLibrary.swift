import Foundation

/// An explicit Bearer endpoint, never an automatic probe of an arbitrary OPDS host.
nonisolated struct ShioriServerLibrary: Sendable {
    let root: URL
    let base: URL
    private let origin: OPDSOrigin

    init?(root: URL) {
        guard let origin = OPDSOrigin(root), root.query == nil,
              var components = URLComponents(url: root, resolvingAgainstBaseURL: false) else { return nil }
        let path = components.percentEncodedPath
        if path.hasSuffix("/api/v1/series") {
            self.root = root
        } else if path.hasSuffix("/api/v1") {
            components.percentEncodedPath = path + "/series"
            guard let normalized = components.url, OPDSOrigin(normalized) == origin else { return nil }
            self.root = normalized
        } else if path.hasSuffix("/api/v1/") {
            components.percentEncodedPath = path + "series"
            guard let normalized = components.url, OPDSOrigin(normalized) == origin else { return nil }
            self.root = normalized
        } else {
            return nil
        }
        self.origin = origin
        base = self.root.deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()
    }

    struct InvalidPage: LocalizedError {
        var errorDescription: String? { "无法读取 Shiori Server 书库，请检查原生接口地址和服务端版本。" }
    }

    func series(matching query: String) throws -> URL {
        let text = query.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !text.isEmpty else { return root }
        return try adding("q", value: text, to: root)
    }

    private func adding(_ name: String, value: String, to url: URL) throws -> URL {
        guard value.utf8.count <= 2048, var parts = URLComponents(url: url, resolvingAgainstBaseURL: false) else { throw InvalidPage() }
        let previous = (parts.queryItems ?? []).filter { $0.name != name }
        parts.queryItems = previous + [URLQueryItem(name: name, value: value)]
        // The server decodes form-style query parameters, where raw '+' denotes a space.
        parts.percentEncodedQuery = parts.percentEncodedQuery?.replacingOccurrences(of: "+", with: "%2B")
        guard let result = parts.url, OPDSOrigin(result) == origin else { throw InvalidPage() }
        return result
    }

    private struct Page<Item: Decodable>: Decodable {
        let items: [Item]
        let next_cursor: String?
        let series: Series?
    }

    private struct Series: Decodable {
        let id: String
        let title: String
        let cover_book_id: String?
        let cover_path: String?
    }

    private struct Book: Decodable {
        let id: String
        let legacy_id: String
        let series_id: String
        let title: String
        let cover_path: String?
        let download_path: String
        let pages: Int?
        let asset_version: Int?
    }

    func validID(_ id: String) -> Bool {
        !id.isEmpty && id.utf8.count <= 512 && id != "." && id != ".." && id.utf8.allSatisfy {
            (48...57).contains($0) || (65...90).contains($0) || (97...122).contains($0) || "-_.:~".utf8.contains($0)
        }
    }

    func seriesID(from directoryURL: URL) -> String? {
        guard OPDSOrigin(directoryURL) == origin else { return nil }
        let prefix = root.path(percentEncoded: true) + "/"
        let suffix = "/books"
        let path = directoryURL.path(percentEncoded: true)
        guard path.hasPrefix(prefix), path.hasSuffix(suffix) else { return nil }
        let id = String(path.dropFirst(prefix.count).dropLast(suffix.count))
        return validID(id) ? id : nil
    }

    private func artwork(coverPath: String?, expectedBookID: String? = nil, legacyID: String?) throws -> OPDSArtwork {
        var art = OPDSArtwork()
        if let coverPath, !coverPath.isEmpty {
            let prefix = "/api/v1/books/"
            let suffix = "/cover"
            guard coverPath.hasPrefix(prefix), coverPath.hasSuffix(suffix) else { throw InvalidPage() }
            let bookID = String(coverPath.dropFirst(prefix.count).dropLast(suffix.count))
            guard validID(bookID), expectedBookID == nil || bookID == expectedBookID else { throw InvalidPage() }
            let cover = base.appendingPathComponent("api/v1/books/\(bookID)/cover")
            art.add(cover, relation: "http://opds-spec.org/image", mime: "image/jpeg")
            return art
        }
        if let legacyID, !legacyID.isEmpty {
            guard validID(legacyID) else { throw InvalidPage() }
            let cover = base.appendingPathComponent("opds/covers/\(legacyID).jpg")
            art.add(cover, relation: "http://opds-spec.org/image", mime: "image/jpeg")
        }
        return art
    }

    func parse(_ data: Data, from url: URL) throws -> OPDSCatalogue {
        guard data.count <= OPDSCatalogue.maxFeedBytes, OPDSOrigin(url) == origin,
              let parts = URLComponents(url: url, resolvingAgainstBaseURL: false) else { throw InvalidPage() }
        let decoder = JSONDecoder()
        let title: String
        let entries: [OPDSCatalogue.Entry]
        let cursor: String?
        let path = url.path(percentEncoded: true)
        let seriesPath = root.path(percentEncoded: true)
        if path == seriesPath {
            guard let page = try? decoder.decode(Page<Series>.self, from: data), page.items.count <= 100 else { throw InvalidPage() }
            let query = parts.queryItems?.first { $0.name == "q" }?.value ?? ""
            title = query.isEmpty ? "全部系列" : "搜索：\(query)"
            cursor = page.next_cursor
            entries = try page.items.map { series in
                guard validID(series.id), !series.title.isEmpty else { throw InvalidPage() }
                return .init(title: series.title, directory: root.appendingPathComponent("\(series.id)/books"),
                             acquisitions: [], publication: nil,
                             artwork: try artwork(coverPath: series.cover_path, legacyID: series.cover_book_id))
            }
        } else {
            guard let page = try? decoder.decode(Page<Book>.self, from: data), page.items.count <= 100,
                  let series = page.series, validID(series.id), !series.title.isEmpty,
                  path == seriesPath + "/\(series.id)/books" else { throw InvalidPage() }
            title = series.title
            cursor = page.next_cursor
            entries = try page.items.map { book in
                guard validID(book.id), validID(book.legacy_id), book.series_id == series.id, !book.title.isEmpty,
                      book.download_path == "/api/v1/books/\(book.id)/download" else { throw InvalidPage() }
                let download = base.appendingPathComponent("api/v1/books/\(book.id)/download")
                let legacy = base.appendingPathComponent("opds/books/\(book.legacy_id)/download")
                var edition: ShioriBookEdition?
                if let version = book.asset_version, version > 0, let pages = book.pages, (1...10_000).contains(pages) {
                    edition = .init(id: book.id, version: version, pages: pages)
                }
                let acquisition = OPDSAcquisition(url: download, format: .cbz, identityURL: legacy, edition: edition)
                return .init(title: book.title, directory: nil, acquisitions: [acquisition], publication: download,
                             artwork: try artwork(coverPath: book.cover_path, expectedBookID: book.id, legacyID: book.legacy_id))
            }
        }
        var next: URL?
        if let cursor, !cursor.isEmpty {
            guard !entries.isEmpty, parts.queryItems?.first(where: { $0.name == "cursor" })?.value != cursor else { throw InvalidPage() }
            next = try adding("cursor", value: cursor, to: url)
        }
        return .init(title: title, entries: entries, next: next, artwork: OPDSArtwork())
    }
}
