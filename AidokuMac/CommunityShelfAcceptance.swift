#if DEBUG
import AidokuMacRunner
import Foundation
import SwiftUI

@MainActor
enum CommunityShelfAcceptance {
    private(set) static var restored = false
    private(set) static var stableOffline = false

    static func restoreSource() { restored = true }
    static func disconnectStableBook() { stableOffline = true }
    static func reconnectStableBook() { stableOffline = false }

    static func catalogue(for book: CommunityShelfFixture.Book) -> CommunityShelfFixture.Catalogue {
        book.catalogue(restored: restored, stableOffline: stableOffline)
    }

    private static var icon: URL { CommunityShelfFixture.root.appendingPathComponent("test-chart.png") }

    static func seed() throws {
        let root = CommunityShelfFixture.root
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        try CommunityShelfFixture.image.write(to: icon, options: .atomic)
        let shelf = CommunityShelfFixture.Book.allCases.filter(\.startsOnShelf)
        let entries = shelf.map { book in
            let id = CommunityBackupReconciliation.WorkID(sourceID: book.source.rawValue, mangaKey: book.rawValue)!
            let backup = CommunityBackupLibraryMerge.Book(id: id, title: book.title, url: nil,
                                                          cover: book.savedCover?.absoluteString, viewer: nil)
            return CommunityLibraryEntry(backupBook: backup, sourceName: book.source.name)
        }
        let snapshots = shelf.map { book in
            var snapshot = CommunityLibraryChapterSnapshot(sourceID: book.source.rawValue, mangaKey: book.rawValue)
            snapshot.replaceCatalogue(with: book.seededKeys)
            _ = snapshot.updateBadgeBaseline(with: book.seededKeys)
            return snapshot
        }
        try JSONEncoder().encode(entries).write(to: root.appendingPathComponent("CommunityLibrary.json"), options: .atomic)
        try JSONEncoder().encode(snapshots).write(to: root.appendingPathComponent("CommunityLibraryUpdates.json"), options: .atomic)

        // This uses the acceptance bundle's preferences only; reset just its synthetic progress keys.
        for book in CommunityShelfFixture.Book.allCases {
            for number in 1...3 { progress(book, number).markUnread() }
        }
        progress(.stable, 1).recordDisplayedPage(1, pageCount: 3, isImageChapter: true)
        progress(.missingOriginal, 1).markRead()
    }

    private static func progress(_ book: CommunityShelfFixture.Book, _ number: Int) -> CommunityChapterProgress {
        CommunityChapterProgress(sourceID: book.source.rawValue, mangaKey: book.rawValue, chapterKey: String(number))
    }

    static var sources: [InstalledCommunitySource] {
        CommunityShelfFixture.Source.allCases.map {
            InstalledCommunitySource(id: $0.rawValue, name: $0.name, version: 1, languages: ["zh"], iconURL: icon)
        }
    }

    static func open(_ id: String) throws -> LoadedCommunitySource {
        guard let source = CommunityShelfFixture.Source(rawValue: id) else { throw URLError(.fileDoesNotExist) }
        let runner = FixtureRunner(source: source)
        let loaded = AidokuMacRunner.Source(key: id, name: source.name, version: 1, languages: ["zh"],
                                           contentRating: .safe, imageUrl: icon, runner: runner)
        return LoadedCommunitySource(source: loaded, session: .forSource(id))
    }
}

private nonisolated struct FixtureRunner: AidokuMacRunner.Runner {
    let source: CommunityShelfFixture.Source
    let features = SourceFeatures(providesHome: true)

    func getHome() async throws -> Home {
        let books = CommunityShelfFixture.Book.allCases.filter { $0.source == source && $0 != .missingOriginal }
        let entries = books.enumerated().map { index, book in
            Manga(sourceKey: source.rawValue, key: book.rawValue, title: book.title, cover: book.coverURL?.absoluteString,
                  authors: ["模拟作者"], description: index == 0 ? "这是生成的推荐样例，展示原生大封面、作者、简介和标签。点击推荐会打开同一作品，不访问真实图源。" : nil,
                  tags: index == 0 ? ["标签一", "较长的示例标签", "生成样例"] : nil)
        }
        return Home(components: [
            HomeComponent(title: "推荐大轮播", value: .bigScroller(entries: entries, autoScrollInterval: 5)),
            HomeComponent(title: "普通封面书架", value: .scroller(entries: entries.map { $0.intoLink() }))
        ])
    }

    func getSearchMangaList(query: String?, page: Int, filters: [FilterValue]) async throws -> MangaPageResult {
        let entries = CommunityShelfFixture.Book.allCases.filter { book in
            guard book.source == source, book != .missingOriginal, page == 1 else { return false }
            return query.map { $0.isEmpty || book.title.localizedCaseInsensitiveContains($0) } ?? true
        }.map { book in
            Manga(sourceKey: source.rawValue, key: book.rawValue, title: book.title, cover: book.coverURL?.absoluteString)
        }
        return MangaPageResult(entries: entries, hasNextPage: false)
    }

    func getMangaUpdate(manga: Manga, needsDetails: Bool, needsChapters: Bool) async throws -> Manga {
        guard let book = CommunityShelfFixture.Book(rawValue: manga.key), book.source == source else { throw SourceError.unimplemented }
        var updated = manga
        switch await CommunityShelfAcceptance.catalogue(for: book) {
        case .offline: throw SourceError.networkError
        case .missing:
            if needsDetails { throw SourceError.message("Synthetic missing original") }
            if needsChapters { updated.chapters = [] }
        case .available(let numbers):
            if needsDetails {
                updated.title = book.title
                updated.cover = book.coverURL?.absoluteString
                updated.description = "离线验收样例，不是线上作品。"
            }
            if needsChapters {
                updated.chapters = numbers.map { number in
                    book == .replacement ? Chapter(key: String(number), volumeNumber: Float(number))
                                         : Chapter(key: String(number), chapterNumber: Float(number))
                }
            }
        }
        return updated
    }

    func getPageList(manga: Manga, chapter: Chapter) async throws -> [AidokuMacRunner.Page] {
        guard let book = CommunityShelfFixture.Book(rawValue: manga.key), book.source == source,
              case .available(let chapters) = await CommunityShelfAcceptance.catalogue(for: book),
              chapters.contains(where: { String($0) == chapter.key }) else { throw SourceError.networkError }
        guard let image = PlatformImage(data: CommunityShelfFixture.image) else { throw URLError(.cannotDecodeContentData) }
        return Array(repeating: AidokuMacRunner.Page(content: .image(image)), count: 3)
    }
}

struct CommunityShelfAcceptanceCommands: Commands {
    var body: some Commands {
        CommandMenu("验收") {
            Button("恢复模拟图源 B", action: CommunityShelfAcceptance.restoreSource)
            Divider()
            Button("模拟 A 断线", action: CommunityShelfAcceptance.disconnectStableBook)
            Button("恢复 A 连线", action: CommunityShelfAcceptance.reconnectStableBook)
            Divider()
            Button("清除模拟启动检查日期", action: CommunityLibraryStartupCheck.resetFixtureMarker)
        }
    }
}
#endif
