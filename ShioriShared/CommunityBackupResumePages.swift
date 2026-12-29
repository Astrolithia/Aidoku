import Foundation

/// Imported positions are hints until the reader can compare them with a real image page list.
nonisolated struct CommunityBackupResumePages: Sendable {
    struct Position: Codable, Equatable, Sendable {
        let pageIndex: Int
        let pageCount: Int
        let dateRead: Date?

        init?(pageNumber: Int?, totalPages: Int?, dateRead: Date?) {
            guard let pageNumber, let totalPages, pageNumber >= 1, pageNumber <= totalPages,
                  totalPages <= Int(Int16.max) else { return nil }
            // Aidoku's backup stores the displayed, one-based page number.
            pageIndex = pageNumber - 1
            pageCount = totalPages
            self.dateRead = dateRead.flatMap { $0.timeIntervalSinceReferenceDate.isFinite ? $0 : nil }
        }

        func pageIndex(matching actualPageCount: Int) -> Int? {
            guard actualPageCount == pageCount, pageIndex >= 0, pageIndex < pageCount else { return nil }
            return pageIndex
        }
    }

    struct Candidate: Sendable {
        let chapter: CommunityBackupReconciliation.ChapterID?
        let position: Position?
    }

    struct Entry: Sendable {
        let chapter: CommunityBackupReconciliation.ChapterID
        let position: Position
    }

    enum ImportError: LocalizedError {
        case localHistoryUnavailable

        var errorDescription: String? { "无法读取本机历史，续读页码未导入。" }
    }

    let entries: [Entry]

    @MainActor
    func apply(
        installedSources: Set<String>, localHistory: Set<CommunityBackupReconciliation.ChapterID>?,
        works: Set<CommunityMacBackup.Work>, in defaults: UserDefaults
    ) throws -> Int {
        guard let localHistory else { throw ImportError.localHistoryUnavailable }
        let candidates = entries.filter { installedSources.contains($0.chapter.work.sourceID) && !localHistory.contains($0.chapter) }
        try CommunityChapterProgress.validateBackupMerge(for: works, adding: candidates.map(\.chapter), in: defaults)
        let encoder = PropertyListEncoder()
        encoder.outputFormat = .binary
        var prepared: [(key: String, data: Data)] = []
        var seen = Set<CommunityBackupReconciliation.ChapterID>()
        for entry in candidates {
            let id = entry.chapter
            let progress = CommunityChapterProgress(sourceID: id.work.sourceID, mangaKey: id.work.mangaKey, chapterKey: id.chapterKey)
            guard seen.insert(id).inserted, !progress.hasSavedProgress(in: defaults) else { continue }
            prepared.append((progress.importedResumeKey, try encoder.encode(entry.position)))
        }
        // Prepare the whole batch before writing anything. These are never local page or history keys.
        for entry in prepared { defaults.set(entry.data, forKey: entry.key) }
        return prepared.count
    }
}
