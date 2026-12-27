import AidokuMacRunner
import Foundation

@MainActor
struct CommunityMigration {
    typealias Plan = CommunityMigrationPlan
    let library: CommunityLibrary
    let history: CommunityReadingHistory

    struct Preview {
        let original: CommunityLibraryEntry
        let target: CommunityLibraryEntry
        let version: Int
        let plan: Plan
        let offline: Bool
        var replacing = false
    }

    private func snapshot(from original: Plan.Work, to target: Plan.Work) throws -> Plan.Snapshot {
        let state = try library.macBackupState()
        guard history.storageError == nil, state.entries.contains(where: { $0.id == original }),
              state.entries.map(\.id) == library.entries.map(\.id), state.categories == library.categoryIndex else {
            throw Plan.Failure.stale
        }
        let works: Set = [original, target]
        let recent = history.entries.compactMap { entry -> Plan.Recent? in
            guard works.contains(entry.manga.id) else { return nil }
            return .init(work: entry.manga.id, chapterKey: entry.chapterKey, title: entry.chapterTitle, date: entry.lastReadAt)
        }
        return .init(original: original, target: target, targetExists: state.entries.contains { $0.id == target },
                     categories: state.categories.categoryIDs(for: original), targetCategories: state.categories.categoryIDs(for: target),
                     progress: CommunityChapterProgress.macBackupProgress(for: works), history: recent)
    }

    private func catalogue(_ book: CommunityLibraryEntry) async throws -> [Plan.Chapter] {
        let loaded = try await CommunitySourceLoader.openInstalled(book.sourceID)
        try Task.checkCancellation()
        let result = try await CommunitySavedWorkLookup.load(book.manga, from: loaded, includeDetails: false)
        guard let chapters = result.chapters, chapters.contains(where: { !$0.locked && !$0.key.isEmpty }) else {
            throw Plan.Failure.empty
        }
        return chapters.map {
            .init(key: $0.key, title: $0.communityDisplayTitle, volume: $0.volumeNumber, number: $0.chapterNumber, locked: $0.locked)
        }
    }

    func preview(_ original: CommunityLibraryEntry, target: CommunityLibraryEntry, version: Int) async throws -> Preview {
        guard original.sourceID != target.sourceID, !target.mangaKey.isEmpty,
              !target.title.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else { throw Plan.Failure.empty }
        let destination = library.entries.first { $0.id == target.id } ?? target
        let chapters = try await catalogue(destination)
        try Task.checkCancellation()
        let old = try? await catalogue(original)
        try Task.checkCancellation()
        let current = try snapshot(from: original.id, to: destination.id)
        return Preview(original: original, target: destination, version: version,
                       plan: Plan(snapshot: current, original: old ?? [], target: chapters), offline: old == nil)
    }

    /// No suspension between the live read and writes. Each book is a separate retry boundary.
    func commit(_ preview: Preview) throws {
        guard WebDAVSync.shared.canMigrate else { throw Plan.Failure.busy }
        let original = preview.original.id
        let target = preview.target
        guard try CommunitySourceLoader.installedSources().contains(where: {
            $0.id == target.sourceID && $0.version == preview.version
        }) else { throw Plan.Failure.stale }
        try preview.plan.validate(current: snapshot(from: original, to: target.id), replacing: preview.replacing)
        var redirects: [String: (key: String, title: String)] = [:]
        for row in preview.plan.matched where row.history != nil {
            if let chapter = row.destination { redirects[row.id] = (chapter.key, chapter.title) }
        }
        let updateHistory = try history.prepareMigration(from: original, to: target, chapters: redirects)
        try preview.plan.applyProgress {
            try library.migrate(original, to: target, replacing: preview.replacing)
        }
        if !redirects.isEmpty { updateHistory() }
        NotificationCenter.default.post(name: CommunityChapterProgress.marksChanged, object: nil)
    }
}
