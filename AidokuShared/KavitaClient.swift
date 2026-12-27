import Foundation

/// The progress route needs the library, series and volume, not just the chapter ID.
nonisolated struct KavitaChapterReference: Decodable, Sendable {
    let libraryId: Int
    let seriesId: Int
    let volumeId: Int
    let pages: Int
    let seriesFormat: Int
}

private nonisolated enum KavitaDTO {
    struct Library: Decodable { let id: Int; let name: String }
    struct Pagination: Decodable { let totalPages: Int }
    struct Series: Decodable {
        let id: Int
        let libraryId: Int
        let name: String
        let pages: Int
        let pagesRead: Int
    }
    struct Volume: Decodable {
        let name: String
        let minNumber: Double
        let chapters: [Chapter]
    }
    struct Chapter: Decodable {
        struct File: Decodable { let format: Int }
        let id: Int
        let titleName: String?
        let title: String?
        let range: String
        let sortOrder: Double
        let pages: Int
        let pagesRead: Int
        let files: [File]?

        func displayName(volume: String) -> String {
            // Kavita uses negative sentinel numbers for loose chapters and complete volumes.
            func label(_ value: String?) -> String? {
                guard let value, !value.isEmpty, !value.hasPrefix("-"), value != "0" else { return nil }
                return value
            }
            var parts: [String] = []
            if let volume = label(volume) { parts.append("第 \(volume) 卷") }
            if let number = label(range) { parts.append("第 \(number) 话") }
            if let name = label(titleName) ?? label(title), name != range { parts.append(name) }
            return parts.isEmpty ? "章节 \(id)" : parts.joined(separator: " · ")
        }
    }
    struct Progress: Decodable { let chapterId: Int; let pageNum: Int }
}

extension ReadingServerClient {
    func kavitaLibraries() async throws -> [Library] {
        let values: [KavitaDTO.Library] = try decode(await request(["Library", "libraries"]))
        return values.map { Library(id: String($0.id), name: $0.name) }
    }

    func kavitaSeries(library: String, search: String, page: Int) async throws -> Page<Series> {
        // SeriesFilterV2: Libraries Equal, SeriesName Matches, AND, SortName ascending.
        var statements: [[String: Any]] = [["field": 19, "comparison": 0, "value": library]]
        if !search.isEmpty { statements.append(["field": 1, "comparison": 7, "value": search]) }
        let filter: [String: Any] = ["statements": statements, "combination": 1,
                                     "sortOptions": ["sortField": 1, "isAscending": true]]
        let result = try await response(["Series", "v2"], query: [
            .init(name: "PageNumber", value: String(page + 1)), .init(name: "PageSize", value: "36")
        ], method: "POST", body: JSONSerialization.data(withJSONObject: filter))
        let values: [KavitaDTO.Series] = try decode(result.data)
        let pagination = result.pagination.flatMap { try? JSONDecoder().decode(KavitaDTO.Pagination.self, from: Data($0.utf8)) }
        let content = values.filter { String($0.libraryId) == library }.map { item in
            Series(id: String(item.id), name: item.name, metadata: .init(title: nil, readingDirection: nil),
                   booksCount: 0, booksReadCount: nil, pageSummary: "已读 \(item.pagesRead) / \(item.pages) 页")
        }
        return Page(content: content, last: pagination.map { page + 1 >= $0.totalPages } ?? (values.count < 36), number: page)
    }

    func kavitaBooks(series: String, page: Int) async throws -> Page<Book> {
        let volumes: [KavitaDTO.Volume] = try decode(await request(["Series", "volumes"], query: [
            .init(name: "seriesId", value: series)
        ]))
        var books: [Book] = []
        // Volumes is an unpaginated endpoint. Show regular volumes before loose chapters and specials.
        for volume in volumes.sorted(by: { ($0.minNumber < 0 ? .infinity : $0.minNumber) < ($1.minNumber < 0 ? .infinity : $1.minNumber) }) {
            for chapter in volume.chapters.sorted(by: { $0.sortOrder < $1.sortOrder }) {
                let supported = chapter.files?.first.map { [0, 1].contains($0.format) } ?? false
                let media = Book.Media(status: supported ? "READY" : "UNSUPPORTED", pagesCount: chapter.pages,
                                       mediaProfile: nil, epubDivinaCompatible: nil)
                books.append(Book(id: String(chapter.id), name: chapter.displayName(volume: volume.name),
                                  metadata: .init(title: nil, readingDirection: nil), media: media,
                                  readProgress: Self.kavitaProgress(chapter.pagesRead, total: chapter.pages)))
            }
        }
        let start = min(books.count, page * 60)
        let end = min(books.count, start + 60)
        return Page(content: Array(books[start..<end]), last: end == books.count, number: page)
    }

    // Kavita's web reader stores zero-based page indices, except that N means completed.
    private static func kavitaProgress(_ index: Int, total: Int) -> Book.Progress? {
        guard index > 0, total > 0 else { return nil }
        if index >= total { return .init(page: total, completed: true) }
        return .init(page: index + 1, completed: false)
    }

    func kavitaRefresh(_ book: Book) async throws -> Book {
        let query = [URLQueryItem(name: "chapterId", value: book.id)]
        let info: KavitaChapterReference = try decode(await request(["Reader", "chapter-info"], query: query))
        guard [0, 1].contains(info.seriesFormat), info.pages > 0 else { throw Failure.unavailable }
        let progress: KavitaDTO.Progress = try decode(await request(["Reader", "get-progress"], query: query))
        guard String(progress.chapterId) == book.id else { throw Failure.invalid }
        return Book(id: book.id, name: book.name, metadata: book.metadata,
                    media: .init(status: "READY", pagesCount: info.pages, mediaProfile: nil, epubDivinaCompatible: nil),
                    readProgress: Self.kavitaProgress(progress.pageNum, total: info.pages), kavita: info)
    }

    func kavitaRecord(_ book: Book, page: Int) async throws {
        guard let info = book.kavita, let id = Int(book.id) else { throw Failure.invalid }
        let payload = ["chapterId": id, "libraryId": info.libraryId, "seriesId": info.seriesId,
                       "volumeId": info.volumeId, "pageNum": page == info.pages ? info.pages : page - 1]
        _ = try await request(["Reader", "progress"], method: "POST", body: JSONEncoder().encode(payload))
    }
}
