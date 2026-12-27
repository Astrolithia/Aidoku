import Foundation

/// Page URLs use the source order, but writes must target the stable chapter ID.
nonisolated struct SuwayomiChapterReference: Decodable, Sendable {
    let mangaId: Int
    let index: Int

    var mangaPath: [String] { ["v1", "manga", String(mangaId)] }
    var chapterPath: [String] { mangaPath + ["chapter", String(index)] }
}

private nonisolated enum SuwayomiDTO {
    struct Category: Decodable { let id: Int; let name: String }
    struct Manga: Decodable {
        let id: Int
        let title: String
        let chapterCount: Int?
        let unreadCount: Int?
    }
    struct Chapter: Decodable {
        let id: Int
        let mangaId: Int
        let index: Int
        let name: String
        let pageCount: Int
        let read: Bool
        let lastPageRead: Int
        let lastReadAt: Int64

        func book() -> ReadingServerClient.Book {
            // A new chapter has pageCount -1. Page zero means either unread or page one.
            let count = max(0, pageCount)
            let started = lastReadAt > 0 || lastPageRead > 0
            let page = started && count > 0 ? min(max(0, lastPageRead), count - 1) + 1 : nil
            return .init(id: String(id), name: name, metadata: .init(title: nil, readingDirection: nil),
                         media: .init(status: count > 0 ? "READY" : "PENDING", pagesCount: count,
                                      mediaProfile: nil, epubDivinaCompatible: nil),
                         readProgress: .init(page: page, completed: read),
                         suwayomi: .init(mangaId: mangaId, index: index))
        }
    }
}

nonisolated extension ReadingServerClient {
    func suwayomiLibraries() async throws -> [Library] {
        let values: [SuwayomiDTO.Category] = try decode(await request(["v1", "category"]))
        return values.map { Library(id: String($0.id), name: $0.name) }
    }

    // Both REST collections are unpaginated. Filter and order before taking the requested slice.
    private func suwayomiPage<T>(_ values: [T], page: Int, size: Int) throws -> Page<T> {
        guard page >= 0, page <= Int.max / size else { throw Failure.invalid }
        let start = min(values.count, page * size)
        let content = Array(values.dropFirst(start).prefix(size))
        return Page(content: content, last: start + content.count == values.count, number: page)
    }

    func suwayomiSeries(library: String, search: String, page: Int) async throws -> Page<Series> {
        let values: [SuwayomiDTO.Manga] = try decode(await request(["v1", "category", library]))
        let filtered = values.filter { search.isEmpty || $0.title.localizedStandardContains(search) }.sorted {
            let order = $0.title.localizedStandardCompare($1.title)
            return order == .orderedSame ? $0.id < $1.id : order == .orderedAscending
        }
        let series = filtered.map { manga in
            let total = max(0, manga.chapterCount ?? 0)
            let read = manga.unreadCount.map { max(0, total - max(0, $0)) }
            return Series(id: String(manga.id), name: manga.title, metadata: .init(title: nil, readingDirection: nil),
                          booksCount: total, booksReadCount: read,
                          pageSummary: total == 0 ? "打开查看章节" : (read == nil ? "共 \(total) 话" : nil))
        }
        return try suwayomiPage(series, page: page, size: 36)
    }

    private func suwayomiChapters(_ series: String) async throws -> [SuwayomiDTO.Chapter] {
        let values: [SuwayomiDTO.Chapter] = try decode(await request(["v1", "manga", series, "chapters"]))
        guard values.allSatisfy({ String($0.mangaId) == series }) else { throw Failure.invalid }
        return values
    }

    func suwayomiBooks(series: String, page: Int) async throws -> Page<Book> {
        let values = try await suwayomiChapters(series).sorted { $0.index < $1.index }
        return try suwayomiPage(values.map { $0.book() }, page: page, size: 60)
    }

    func suwayomiRefresh(_ book: Book, policy: CommunityReadingPolicy) async throws -> Book {
        guard let ref = book.suwayomi else { throw Failure.invalid }
        let chapter: SuwayomiDTO.Chapter
        if policy.recordsActivity {
            chapter = try decode(await request(ref.chapterPath))
        } else {
            // The ordinary chapter GET can pull KOReader progress into the server database.
            // Prepare the page list via metadata only; never fall back to that GET in private mode.
            _ = try await request(["opds", "v1.2", "series", String(ref.mangaId), "chapter", String(ref.index), "metadata"])
            let values = try await suwayomiChapters(String(ref.mangaId))
            guard let match = values.first(where: { $0.index == ref.index }) else { throw Failure.unavailable }
            chapter = match
        }
        guard String(chapter.id) == book.id, chapter.mangaId == ref.mangaId, chapter.index == ref.index,
              chapter.pageCount > 0 else { throw Failure.unavailable }
        return chapter.book()
    }

    func suwayomiImage(_ book: Book, page: Int) async throws -> Data {
        guard let ref = book.suwayomi else { throw Failure.invalid }
        return try await request(ref.chapterPath + ["page", String(page - 1)],
                                 query: [.init(name: "updateProgress", value: "false")], image: true)
    }

    func suwayomiRecord(_ book: Book, page: Int) async throws {
        guard let ref = book.suwayomi, let id = Int(book.id) else { throw Failure.invalid }
        var change: [String: Any] = ["lastPageRead": page - 1]
        // Don't reset a completion made on another device when sending an intermediate page.
        if page == book.media.pagesCount { change["isRead"] = true }
        let body = try JSONSerialization.data(withJSONObject: ["chapterIds": [id], "change": change])
        _ = try await request(ref.mangaPath + ["chapter", "batch"], method: "POST", body: body)
    }
}
