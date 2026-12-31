import AidokuMacRunner
import Foundation

/// Main-actor barrier around the existing stores. No suspension between the final
/// comparison and installing the result, including writes to chapter defaults.
@MainActor
struct DAVDevice {
    let library: CommunityLibrary
    let history: CommunityReadingHistory
    let covers: CommunityCoverOverrides
    let updates: CommunityLibraryUpdates

    func capture() throws -> DAVShelf {
        guard history.storageError == nil else { throw DAVFailure.localData }
        let state = try library.macBackupState()
        let ids = Set(state.entries.map(\.id))
        let installedSources = try CommunitySourceLoader.installedSources().map(\.id)
        var result = DAVShelf(
            books: state.entries.map { .init(id: $0.id, title: $0.title, sourceName: $0.sourceName, viewer: Int($0.viewer.rawValue)) },
            categories: state.categories.categories.map {
                .init(id: $0.id, name: $0.name, members: Array($0.members.intersection(ids)))
            },
            progress: CommunityChapterProgress.macBackupProgress(for: ids),
            recent: history.entries.compactMap { entry in
                guard ids.contains(entry.manga.id) else { return nil }
                return .init(work: entry.manga.id, chapterKey: entry.chapterKey, title: entry.chapterTitle, date: entry.lastReadAt)
            },
            sources: installedSources,
            catalogues: updates.syncedCatalogues(for: ids)
        )
        try result.normalize()
        return result
    }

    func install(_ plan: DAVPlan) throws {
        let shelf = plan.target.shelf
        let local = plan.local
        let existing = local.ids
        if existing != shelf.ids || local.categories != shelf.categories {
            try library.installSyncedShelf(shelf)
        }
        let old = Dictionary(uniqueKeysWithValues: local.progress.map { ($0.syncID, $0) })
        let current = Set(shelf.progress.map(\.syncID))
        let works = shelf.ids
        for id in old.keys where works.contains(id.work) && !current.contains(id) {
            CommunityChapterProgress(sourceID: id.work.sourceID, mangaKey: id.work.mangaKey, chapterKey: id.key).markUnread()
        }
        for row in shelf.progress where old[row.syncID] != row {
            let state = CommunityChapterProgress(sourceID: row.work.sourceID, mangaKey: row.work.mangaKey, chapterKey: row.chapterKey)
            // A just-added book may already have been read here without being favourited.
            if !existing.contains(row.work), state.hasSavedProgress() { continue }
            state.markUnread()
            guard try state.restoreMacProgress(row) else { throw DAVFailure.localData }
        }
        if local.recent != shelf.recent || existing != works {
            var rows = Dictionary(uniqueKeysWithValues: shelf.recent.map { ($0.syncID, $0) })
            for entry in history.entries where !existing.contains(entry.manga.id) && works.contains(entry.manga.id) {
                let row = CommunityMacBackup.Recent(work: entry.manga.id, chapterKey: entry.chapterKey,
                                                   title: entry.chapterTitle, date: entry.lastReadAt)
                if (rows[row.syncID]?.date ?? .distantPast) < row.date { rows[row.syncID] = row }
            }
            try history.installSyncedHistory(rows.values.sorted { $0.date > $1.date }, library: library.entries)
        }
        if plan.downloadsCatalogues {
            updates.installSyncedCatalogues(shelf.catalogues, allowedWorks: works)
        }
        for sourceID in plan.sourcesToUninstall {
            try CommunitySourceLoader.uninstall(sourceID, fromSync: true)
        }
    }
}
