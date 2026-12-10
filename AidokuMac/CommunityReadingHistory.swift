import AidokuMacRunner
import Combine
import Foundation

struct CommunityHistoryEntry: Codable, Identifiable {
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
    @Published private(set) var entries: [CommunityHistoryEntry] = []
    @Published private(set) var storageError: String?

    private static let storageKey = "reader.community.history.v1"
    private static let maximumEntries = CommunityBackupHistoryMerge.capacity
    private let defaults = UserDefaults.standard
    private var canSaveHistory = true

    init() {
        guard let data = defaults.data(forKey: Self.storageKey) else { return }
        do {
            entries = try JSONDecoder().decode([CommunityHistoryEntry].self, from: data)
        } catch {
            canSaveHistory = false
            storageError = "读取历史失败：\(error.localizedDescription)"
        }
    }

    var latestWorks: [CommunityHistoryEntry] {
        CommunityHistoryList.latestPerWork(entries, work: { $0.manga.id }, lastReadAt: { $0.lastReadAt })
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
