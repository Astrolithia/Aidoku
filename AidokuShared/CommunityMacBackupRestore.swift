import Foundation

/// Only operations proposed in the preview may be applied. Apply-time checks can shrink that set.
@MainActor
struct CommunityMacBackupRestore {
    struct Summary {
        var books = 0
        var categories = 0
        var memberships = 0
        var progress = 0
        var covers = 0
        var failures: [String] = []
    }

    let createdAt: Date
    let books: [CommunityMacBackup.Book]
    let categories: [CommunityLibraryCategories.MissingCategory]
    let progress: [CommunityMacBackup.Progress]
    let covers: [CommunityMacBackup.Cover]
    let historyUnavailable: Bool
    let keptProgress: Int
    let keptCovers: Int

    var hasChanges: Bool { !books.isEmpty || !categories.isEmpty || !progress.isEmpty || !covers.isEmpty }

    init(_ backup: CommunityMacBackup, library: CommunityLibrary, history: CommunityReadingHistory, covers: CommunityCoverOverrides) throws {
        let state = try library.macBackupState()
        let ids = Set(state.entries.map(\.id))
        let categoryIDs = Set(state.categories.categories.map(\.id))
        let classified = state.categories.membershipByWork
        let localHistory = history.backupChapterIDs
        covers.reload()
        createdAt = backup.createdAt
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
        historyUnavailable = localHistory == nil
        keptProgress = backup.progress.count - progress.count
        keptCovers = backup.covers.count - self.covers.count
    }

    func apply(library: CommunityLibrary, history: CommunityReadingHistory, covers: CommunityCoverOverrides) async throws -> Summary {
        var result = try library.applyMacBackup(books: books, categories: categories)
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
        var failedCovers = 0
        for cover in self.covers {
            await Task.yield()
            guard library.contains(cover.work) else { continue }
            do {
                if try covers.restoreMissingCover(cover) { result.covers += 1 }
            } catch { failedCovers += 1 }
        }
        if failedCovers > 0 { result.failures.append("有 \(failedCovers.formatted()) 张封面无法保存，可重新预览后重试。") }
        return result
    }

    private static func chapterState(_ record: CommunityMacBackup.Progress) -> CommunityChapterProgress {
        .init(sourceID: record.work.sourceID, mangaKey: record.work.mangaKey, chapterKey: record.chapterKey)
    }
}
