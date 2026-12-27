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
        installedSources: Set<String>, localHistory: Set<CommunityBackupReconciliation.ChapterID>?,
        works: Set<CommunityMacBackup.Work>, in defaults: UserDefaults
    ) throws -> Int {
        guard let localHistory else { throw ImportError.localHistoryUnavailable }
        let candidates = chapters.filter { installedSources.contains($0.work.sourceID) && !localHistory.contains($0) }
        try CommunityChapterProgress.validateBackupMerge(for: works, adding: candidates, in: defaults)
        var added = 0
        for chapter in candidates {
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
