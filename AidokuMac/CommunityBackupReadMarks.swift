import Foundation

/// A confirmed list of completed chapters, independent of paginated or text resume positions.
nonisolated struct CommunityBackupReadMarks: Sendable {
    let chapters: [CommunityBackupReconciliation.ChapterID]

    enum ImportError: LocalizedError {
        case localHistoryUnavailable

        var errorDescription: String? { "无法读取本机历史，已读标记未导入。" }
    }

    @MainActor
    func apply(
        installedSources: Set<String>, localHistory: Set<CommunityBackupReconciliation.ChapterID>?, in defaults: UserDefaults
    ) throws -> Int {
        guard let localHistory else { throw ImportError.localHistoryUnavailable }
        var added = 0
        for chapter in chapters where installedSources.contains(chapter.work.sourceID) && !localHistory.contains(chapter) {
            let progress = CommunityChapterProgress(
                sourceID: chapter.work.sourceID, mangaKey: chapter.work.mangaKey, chapterKey: chapter.chapterKey
            )
            guard !progress.hasSavedProgress(in: defaults) else { continue }
            // Don't invent a resume page, last-read timestamp, or history entry.
            defaults.set(true, forKey: progress.completedKey)
            added += 1
        }
        return added
    }
}
