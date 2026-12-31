import AidokuMacRunner
import Combine
import Foundation

struct CommunityHistoryEntry: Codable, Identifiable, Equatable {
    struct ID: Hashable {
        let manga: CommunityLibraryEntry.ID
        let chapterKey: String
    }

    let manga: CommunityLibraryEntry
    let chapterKey: String
    let chapterTitle: String
    let lastReadAt: Date

    var id: ID { ID(manga: manga.id, chapterKey: chapterKey) }
}

@MainActor
final class CommunityReadingHistory: ObservableObject {
    @Published private(set) var entries: [CommunityHistoryEntry] = [] {
        didSet { rebuildCache() }
    }
    @Published private(set) var storageError: String?
    private(set) var revision = 0
    private(set) var latestWorks: [CommunityHistoryEntry] = []
    private(set) var latestWorkByID: [CommunityLibraryEntry.ID: CommunityHistoryEntry] = [:]
    private(set) var latestReadAtByWork: [CommunityLibraryEntry.ID: Date] = [:]

    private static let storageKey = "reader.community.history.v1"
    private static let maximumEntries = CommunityBackupHistoryMerge.capacity
    private let defaults = UserDefaults.standard
    private var canSaveHistory = true

    init() {
        guard let data = defaults.data(forKey: Self.storageKey) else { return }
        do {
            entries = try JSONDecoder().decode([CommunityHistoryEntry].self, from: data)
            rebuildCache()
        } catch {
            canSaveHistory = false
            storageError = "读取历史失败：\(error.localizedDescription)"
        }
    }

    private func rebuildCache() {
        revision &+= 1
        let latest = CommunityHistoryList.latestPerWork(entries, work: { $0.manga.id }, lastReadAt: { $0.lastReadAt })
        latestWorks = latest
        var byID: [CommunityLibraryEntry.ID: CommunityHistoryEntry] = [:]
        var dates: [CommunityLibraryEntry.ID: Date] = [:]
        byID.reserveCapacity(latest.count)
        dates.reserveCapacity(latest.count)
        for item in latest {
            let workID = item.manga.id
            byID[workID] = item
            dates[workID] = item.lastReadAt
        }
        latestWorkByID = byID
        latestReadAtByWork = dates
    }

    var backupChapterIDs: Set<CommunityBackupReconciliation.ChapterID>? {
        guard storageError == nil else { return nil }
        return Set(entries.compactMap { entry in
            CommunityBackupReconciliation.ChapterID(
                work: .init(sourceID: entry.manga.sourceID, mangaKey: entry.manga.mangaKey), chapterKey: entry.chapterKey
            )
        })
    }

    func record(
        manga: CommunityLibraryEntry,
        chapter: AidokuMacRunner.Chapter
    ) {
        let entry = CommunityHistoryEntry(
            manga: manga,
            chapterKey: chapter.key,
            chapterTitle: chapter.communityDisplayTitle,
            lastReadAt: Date()
        )
        let others = entries.lazy.filter { $0.id != entry.id }
        save([entry] + Array(others.prefix(Self.maximumEntries - 1)))
    }

    func removeWork(_ id: CommunityLibraryEntry.ID) {
        save(entries.filter { $0.manga.id != id })
    }

    /// Recheck identities, available space and sources at apply time, not just at preview.
    func projectedHistory(_ plan: CommunityBackupHistoryMerge, library: [CommunityLibraryEntry]?) throws -> [CommunityHistoryEntry] {
        guard canSaveHistory, storageError == nil else { throw CommunityMacBackup.Failure.unreadableLocalData }
        let books = Dictionary((library ?? []).map { ($0.id, $0) }, uniquingKeysWith: { first, _ in first })
        let names: [String: String]
        if library != nil {
            names = Dictionary(books.values.map { ($0.sourceID, $0.sourceName) }, uniquingKeysWith: { first, _ in first })
        } else {
            names = Dictionary(try CommunitySourceLoader.installedSources().map { ($0.id, $0.name) }, uniquingKeysWith: { first, _ in first })
        }
        let available = plan.additions.filter { entry in
            library == nil || books[.init(sourceID: entry.id.work.sourceID, mangaKey: entry.id.work.mangaKey)] != nil
        }
        let eligible = CommunityBackupHistoryMerge(additions: available)
        let result = eligible.merge(into: entries, installedSources: Set(names.keys), identity: { entry in
            .init(work: .init(sourceID: entry.manga.sourceID, mangaKey: entry.manga.mangaKey), chapterKey: entry.chapterKey)
        }, dateRead: \.lastReadAt) { item in
            let work = item.id.work
            let book = books[.init(sourceID: work.sourceID, mangaKey: work.mangaKey)]
                ?? CommunityLibraryEntry(backupBook: item.book, sourceName: names[work.sourceID] ?? work.sourceID)
            return CommunityHistoryEntry(manga: book, chapterKey: item.id.chapterKey, chapterTitle: item.chapterTitle, lastReadAt: item.dateRead)
        }
        return result?.entries ?? entries
    }

    func importHistory(_ plan: CommunityBackupHistoryMerge, library: [CommunityLibraryEntry]? = nil) throws -> Int {
        let merged = try projectedHistory(plan, library: library)
        let added = merged.count - entries.count
        guard added > 0 else { return 0 }
        save(merged)
        guard storageError == nil else { throw CocoaError(.fileWriteUnknown) }
        return added
    }

    func installSyncedHistory(_ rows: [CommunityMacBackup.Recent], library: [CommunityLibraryEntry]) throws {
        guard canSaveHistory, storageError == nil else { throw DAVFailure.localData }
        let books = Dictionary(uniqueKeysWithValues: library.map { ($0.id, $0) })
        // A sync must not evict unrelated, non-library history from this device.
        let other = entries.filter { books[$0.manga.id] == nil }
        let synced = rows.prefix(max(0, Self.maximumEntries - other.count)).compactMap { item -> CommunityHistoryEntry? in
            guard let book = books[item.work] else { return nil }
            return .init(manga: book, chapterKey: item.chapterKey, chapterTitle: item.title, lastReadAt: item.date)
        }
        save((other + synced).sorted { $0.lastReadAt > $1.lastReadAt })
        guard storageError == nil else { throw DAVFailure.localData }
    }

    /// Redirect matched rows in place: no extra slots, no eviction of unrelated history.
    func prepareMigration(from original: CommunityLibraryEntry.ID, to target: CommunityLibraryEntry,
                          chapters: [String: (key: String, title: String)]) throws -> () -> Void {
        guard canSaveHistory, storageError == nil else { throw DAVFailure.localData }
        let updated = entries.map { entry in
            guard entry.manga.id == original, let chapter = chapters[entry.chapterKey] else { return entry }
            return CommunityHistoryEntry(manga: target, chapterKey: chapter.key, chapterTitle: chapter.title,
                                         lastReadAt: entry.lastReadAt)
        }
        let data = try JSONEncoder().encode(updated)
        return {
            self.defaults.set(data, forKey: Self.storageKey)
            self.entries = updated
        }
    }

    private func save(_ updated: [CommunityHistoryEntry]) {
        // Never overwrite existing history data we could not decode.
        guard canSaveHistory else { return }
        do {
            let data = try JSONEncoder().encode(updated)
            defaults.set(data, forKey: Self.storageKey)
            entries = updated
            storageError = nil
        } catch {
            storageError = "保存历史失败：\(error.localizedDescription)"
        }
    }
}
