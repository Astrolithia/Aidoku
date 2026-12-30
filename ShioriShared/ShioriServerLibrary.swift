import Foundation

/// An explicit Bearer endpoint, never an automatic probe of an arbitrary OPDS host.
nonisolated struct ShioriServerLibrary: Sendable {
    struct CategoryItem: Codable, Equatable, Hashable, Identifiable, Sendable {
        let name: String
        let series: Int
        var id: String { name }
    }

    private struct CategoriesEnvelope: Decodable {
        let items: [CategoryItem]
    }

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

    var categoriesURL: URL {
        base.appendingPathComponent("api/v1/categories")
    }

    func seriesCategoryURL(seriesID: String) throws -> URL {
        guard validID(seriesID) else { throw InvalidPage() }
        return base.appendingPathComponent("api/v1/series/\(seriesID)")
    }

    func deleteBookURL(bookID: String, deleteFile: Bool) throws -> URL {
        guard validID(bookID) else { throw InvalidPage() }
        let url = base.appendingPathComponent("api/v1/books/\(bookID)")
        return deleteFile ? try adding("delete_file", value: "true", to: url) : url
    }

    func deleteSeriesURL(seriesID: String, deleteFile: Bool) throws -> URL {
        guard validID(seriesID) else { throw InvalidPage() }
        let url = base.appendingPathComponent("api/v1/series/\(seriesID)")
        return deleteFile ? try adding("delete_file", value: "true", to: url) : url
    }

    func bookID(from downloadURL: URL) -> String? {
        guard OPDSOrigin(downloadURL) == origin else { return nil }
        let basePrefix = base.path(percentEncoded: true)
        let prefix = (basePrefix.hasSuffix("/") ? basePrefix : basePrefix + "/") + "api/v1/books/"
        let suffix = "/download"
        let path = downloadURL.path(percentEncoded: true)
        guard path.hasPrefix(prefix), path.hasSuffix(suffix) else { return nil }
        let id = String(path.dropFirst(prefix.count).dropLast(suffix.count))
        return validID(id) ? id : nil
    }

    func decodeCategories(_ data: Data) throws -> [CategoryItem] {
        guard data.count <= 256 * 1024,
              let envelope = try? JSONDecoder().decode(CategoriesEnvelope.self, from: data) else {
            throw InvalidPage()
        }
        return envelope.items.filter { !$0.name.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty && $0.series >= 1 }
    }

    func series(matching query: String, category: String? = nil, format: OPDSAcquisition.Format? = nil) throws -> URL {
        var url = root
        let text = query.trimmingCharacters(in: .whitespacesAndNewlines)
        if !text.isEmpty {
            url = try adding("q", value: text, to: url)
        }
        if let cleanCategory = category?.trimmingCharacters(in: .whitespacesAndNewlines), !cleanCategory.isEmpty {
            url = try adding("category", value: cleanCategory, to: url)
        }
        if let format {
            url = try adding("format", value: format.rawValue, to: url)
        }
        return url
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
        let category: String?
        let format: String?
        let cover_book_id: String?
        let cover_path: String?
        let missing_volumes: [Int]?
        let has_unnumbered: Bool?
    }

    private struct Book: Decodable {
        let id: String
        let legacy_id: String
        let series_id: String
        let title: String
        let volume: String?
        let format: String?
        let cover_path: String?
        let download_path: String
        let pages: Int?
        let characters: Int?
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

    private static func parseMediaFormat(_ raw: String?) throws -> OPDSAcquisition.Format {
        guard let raw, !raw.isEmpty else { return .cbz }
        guard let fmt = OPDSAcquisition.Format(rawValue: raw.lowercased()) else { throw InvalidPage() }
        return fmt
    }

    func parse(_ data: Data, from url: URL) throws -> OPDSCatalogue {
        guard data.count <= OPDSCatalogue.maxFeedBytes, OPDSOrigin(url) == origin,
              let parts = URLComponents(url: url, resolvingAgainstBaseURL: false) else { throw InvalidPage() }
        let decoder = JSONDecoder()
        let title: String
        let entries: [OPDSCatalogue.Entry]
        let cursor: String?
        var parsedSeriesID: String?
        var parsedCategory: String?
        var parsedMissing: [Int] = []
        var parsedHasUnnumbered = false

        let path = url.path(percentEncoded: true)
        let seriesPath = root.path(percentEncoded: true)
        if path == seriesPath {
            guard let page = try? decoder.decode(Page<Series>.self, from: data), page.items.count <= 100 else { throw InvalidPage() }
            let query = parts.queryItems?.first { $0.name == "q" }?.value ?? ""
            let catFilter = parts.queryItems?.first { $0.name == "category" }?.value ?? ""
            let fmtFilter = parts.queryItems?.first { $0.name == "format" }?.value ?? ""
            if !query.isEmpty {
                title = "搜索：\(query)"
            } else if !catFilter.isEmpty {
                title = "分类：\(catFilter)"
            } else if fmtFilter == "epub" {
                title = "全部轻小说"
            } else if fmtFilter == "cbz" {
                title = "全部漫画"
            } else {
                title = "全部系列"
            }
            cursor = page.next_cursor
            entries = try page.items.map { series in
                guard validID(series.id), !series.title.isEmpty else { throw InvalidPage() }
                let fmt = try Self.parseMediaFormat(series.format)
                return .init(
                    title: series.title,
                    directory: root.appendingPathComponent("\(series.id)/books"),
                    acquisitions: [],
                    publication: nil,
                    artwork: try artwork(coverPath: series.cover_path, legacyID: series.cover_book_id),
                    category: series.category,
                    mediaFormat: fmt,
                    missingVolumes: (series.missing_volumes ?? []).filter { $0 > 0 }
                )
            }
        } else {
            guard let page = try? decoder.decode(Page<Book>.self, from: data), page.items.count <= 100,
                  let series = page.series, validID(series.id), !series.title.isEmpty,
                  path == seriesPath + "/\(series.id)/books" else { throw InvalidPage() }
            title = series.title
            cursor = page.next_cursor
            parsedSeriesID = series.id
            parsedCategory = series.category
            let explicitMissing = (series.missing_volumes ?? []).filter { $0 > 0 }
            if !explicitMissing.isEmpty {
                parsedMissing = explicitMissing
                parsedHasUnnumbered = series.has_unnumbered ?? false
            } else if page.next_cursor == nil || page.next_cursor?.isEmpty == true {
                let derived = page.items.contains(where: { $0.volume != nil })
                    ? ShioriMissingVolumes.analyze(volumeStrings: page.items.map { $0.volume ?? "" })
                    : ShioriMissingVolumes.analyze(titles: page.items.map(\.title), seriesTitle: series.title)
                parsedMissing = derived.missing
                parsedHasUnnumbered = derived.hasUnnumbered
            }

            entries = try page.items.map { book in
                guard validID(book.id), validID(book.legacy_id), book.series_id == series.id, !book.title.isEmpty,
                      book.download_path == "/api/v1/books/\(book.id)/download" else { throw InvalidPage() }
                let fmt = try Self.parseMediaFormat(book.format)
                let download = base.appendingPathComponent("api/v1/books/\(book.id)/download")
                let legacy = base.appendingPathComponent("opds/books/\(book.legacy_id)/download")
                var edition: ShioriBookEdition?
                if let version = book.asset_version, version > 0 {
                    if fmt == .cbz, let pages = book.pages, (1...10_000).contains(pages) {
                        edition = .init(id: book.id, version: version, pages: pages, format: .cbz, characters: 0)
                    } else if fmt == .epub {
                        let chars = max(0, book.characters ?? 0)
                        let pages = max(1, min(100_000, book.pages ?? 1))
                        if chars > 0 {
                            edition = .init(id: book.id, version: version, pages: pages, format: .epub, characters: chars)
                        }
                    }
                }
                let acquisition = OPDSAcquisition(url: download, format: fmt, identityURL: legacy, edition: edition)
                return .init(
                    title: book.title,
                    directory: nil,
                    acquisitions: [acquisition],
                    publication: download,
                    artwork: try artwork(coverPath: book.cover_path, expectedBookID: book.id, legacyID: book.legacy_id),
                    mediaFormat: fmt,
                    characters: book.characters
                )
            }
        }
        var next: URL?
        if let cursor, !cursor.isEmpty {
            guard !entries.isEmpty, parts.queryItems?.first(where: { $0.name == "cursor" })?.value != cursor else { throw InvalidPage() }
            next = try adding("cursor", value: cursor, to: url)
        }
        return .init(
            title: title,
            entries: entries,
            next: next,
            artwork: OPDSArtwork(),
            seriesID: parsedSeriesID,
            seriesCategory: parsedCategory,
            missingVolumes: parsedMissing,
            hasUnnumberedVolumes: parsedHasUnnumbered
        )
    }
}
