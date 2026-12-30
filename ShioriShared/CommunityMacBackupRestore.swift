import Foundation

/// Only operations proposed in the preview may be applied. Apply-time checks can shrink that set.
@MainActor
struct CommunityMacBackupRestore {
    struct Summary {
        var books = 0
        var categories = 0
        var memberships = 0
        var progress = 0
        var recent = 0
        var covers = 0
        var pinnedSources = 0
        var disabledSources = 0
        var failures: [String] = []
    }

    let createdAt: Date
    let missingSources: [CommunityMacBackup.MissingSource]?
    let books: [CommunityMacBackup.Book]
    let categories: [CommunityLibraryCategories.MissingCategory]
    let progress: [CommunityMacBackup.Progress]
    let covers: [CommunityMacBackup.Cover]
    let recent: CommunityBackupHistoryMerge
    let sourcePreferences: CommunityMacBackup.SourcePreferences.MergePlan?
    let historyUnavailable: Bool
    let keptProgress: Int
    let keptCovers: Int

    var hasChanges: Bool {
        hasChanges(includeSourcePreferences: false)
    }

    func hasChanges(includeSourcePreferences: Bool) -> Bool {
        !books.isEmpty || !categories.isEmpty || !progress.isEmpty || !covers.isEmpty || !recent.additions.isEmpty
            || (includeSourcePreferences && sourcePreferences?.hasAdditions == true)
    }

    init(_ backup: CommunityMacBackup, library: CommunityLibrary, history: CommunityReadingHistory, covers: CommunityCoverOverrides) throws {
        let state = try library.macBackupState()
        let ids = Set(state.entries.map(\.id))
        let categoryIDs = Set(state.categories.categories.map(\.id))
        let classified = state.categories.membershipByWork
        let localHistory = history.backupChapterIDs
        covers.reload()
        createdAt = backup.createdAt
        let installed = try? Set(CommunitySourceLoader.installedSources().map(\.id))
        missingSources = backup.missingSources(installedIDs: installed)
        books = backup.books.filter { !ids.contains($0.id) }
        categories = backup.categories.compactMap { category in
            let new = !categoryIDs.contains(category.id)
            let members = Set(category.members.filter { classified[$0]?.isEmpty ?? true })
            guard new || !members.isEmpty else { return nil }
            return .init(id: category.id, name: category.name, canCreate: new, members: members)
        }
        progress = backup.progress.filter { record in
            guard let localHistory, let id = record.chapterID, !localHistory.contains(id) else { return false }
            return !Self.chapterState(record).hasSavedProgress()
        }
        self.covers = backup.covers.filter { !covers.hasCoverFile(for: $0.work) }
        let available = max(0, CommunityBackupHistoryMerge.capacity - history.entries.count)
        let metadata = Dictionary(backup.books.map { ($0.id, $0) }, uniquingKeysWith: { first, _ in first })
        let candidates = (backup.recent ?? []).sorted { $0.date > $1.date }
        let additions = candidates.compactMap { item -> CommunityBackupHistoryMerge.Entry? in
            guard let id = item.chapterID, let localHistory, !localHistory.contains(id), let book = metadata[item.work] else { return nil }
            return .init(id: id, book: .init(id: id.work, title: book.title, url: nil, cover: nil, viewer: book.aidokuViewer),
                         chapterTitle: item.title, dateRead: item.date)
        }
        recent = .init(additions: Array(additions.prefix(available)))
        if let incomingPrefs = backup.sourcePreferences, !incomingPrefs.isEmpty {
            let localPolicy = CommunitySourcePolicy()
            sourcePreferences = incomingPrefs.mergePlan(localPinned: localPolicy.pinned, localDisabled: localPolicy.disabled)
        } else {
            sourcePreferences = nil
        }
        historyUnavailable = localHistory == nil
        keptProgress = backup.progress.count - progress.count
        keptCovers = backup.covers.count - self.covers.count
    }

    func apply(
        library: CommunityLibrary, history: CommunityReadingHistory, covers: CommunityCoverOverrides,
        includeSourcePreferences: Bool = false
    ) async throws -> Summary {
        try await CommunityLocalBackups.shared.protect(library: library, history: history, covers: covers) {
            try await merge(library: library, history: history, covers: covers, includeSourcePreferences: includeSourcePreferences)
        }
    }

    private func merge(
        library: CommunityLibrary, history: CommunityReadingHistory, covers: CommunityCoverOverrides,
        includeSourcePreferences: Bool
    ) async throws -> Summary {
        var result = try await library.applyMacBackup(books: books, categories: categories) { projected in
            let merged = try history.projectedHistory(recent, library: projected.entries)
            try await CommunityLocalBackups.validateMerge(state: projected, history: history, covers: covers,
                mergedHistory: merged, addingProgress: progress, addingCovers: self.covers)
        }
        var works = Set(library.entries.map(\.id))
        var localHistory = history.backupChapterIDs
        for (index, record) in progress.enumerated() {
            if index.isMultiple(of: 64) {
                await Task.yield()
                works = Set(library.entries.map(\.id))
                localHistory = history.backupChapterIDs
            }
            guard works.contains(record.work), let localHistory, let id = record.chapterID, !localHistory.contains(id) else { continue }
            do {
                if try Self.chapterState(record).restoreMacProgress(record) { result.progress += 1 }
            } catch {
                if !result.failures.contains("有章节进度无法保存，可重新预览后重试。") {
                    result.failures.append("有章节进度无法保存，可重新预览后重试。")
                }
            }
        }
        // Progress must be restored first: an existing history row protects its chapter.
        if result.failures.isEmpty && !recent.additions.isEmpty {
            do { result.recent = try history.importHistory(recent, library: library.entries) }
            catch { result.failures.append("阅读历史未能保存，请重新预览后重试。") }
        }
        var failedCovers = 0
        for cover in self.covers {
            await Task.yield()
            guard library.contains(cover.work) else { continue }
            do {
                if try covers.restoreMissingCover(cover) { result.covers += 1 }
            } catch { failedCovers += 1 }
        }
        if failedCovers > 0 { result.failures.append("有 \(failedCovers.formatted()) 张封面无法保存，可重新预览后重试。") }
        if includeSourcePreferences, let prefs = sourcePreferences, prefs.hasAdditions {
            let applied = CommunitySourcePolicy.restoreMissing(pinned: prefs.addPinned, disabled: prefs.addDisabled)
            result.pinnedSources = applied.pinned
            result.disabledSources = applied.disabled
        }
        return result
    }

    private static func chapterState(_ record: CommunityMacBackup.Progress) -> CommunityChapterProgress {
        .init(sourceID: record.work.sourceID, mangaKey: record.work.mangaKey, chapterKey: record.chapterKey)
    }
}
