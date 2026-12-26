import AidokuMacRunner
import Foundation

@MainActor
enum CommunityDownloadContinuation {
    case none, ambiguous, historyUnavailable
    case missing(String), positionCleared(String), ready(CommunityChapterDownload)

    /// A history row can be older than local progress (e.g. after restoring a backup).
    static func canResume(_ entry: CommunityHistoryEntry, in history: CommunityReadingHistory) -> Bool {
        let work = entry.manga.id
        guard history.storageError == nil, history.latestWorks.contains(where: { $0.id == entry.id }) else { return false }
        var dates = CommunityChapterProgress.lastReadDates(for: [work])[work] ?? [:]
        for visit in history.entries where visit.manga.id == work {
            dates[visit.chapterKey] = max(dates[visit.chapterKey] ?? .distantPast, visit.lastReadAt)
        }
        guard case .chapter(let key) = CommunityOfflineChapters.latestReading(
            in: Set(dates.keys), lastReadAt: { dates[$0] }
        ), key == entry.chapterKey else { return false }
        return CommunityChapterProgress(sourceID: work.sourceID, mangaKey: work.mangaKey, chapterKey: key).hasSavedProgress()
    }

    static func make(
        work: CommunityDownloadWork, dates: [String: Date], history: [CommunityHistoryEntry], historyReadable: Bool
    ) -> Self {
        guard historyReadable else { return .historyUnavailable }
        let visits = history.filter { $0.manga.id == work.id }
        var observed = dates
        for visit in visits where visit.lastReadAt.timeIntervalSinceReferenceDate.isFinite {
            observed[visit.chapterKey] = max(observed[visit.chapterKey] ?? .distantPast, visit.lastReadAt)
        }
        switch CommunityOfflineChapters.latestReading(in: Set(observed.keys), lastReadAt: { observed[$0] }) {
        case .none: return .none
        case .ambiguous: return .ambiguous
        case .chapter(let key):
            let title = visits.first { $0.chapterKey == key }?.chapterTitle ?? "上次章节"
            guard let copy = work.copies.first(where: { $0.chapter.key == key && !$0.chapter.locked }) else { return .missing(title) }
            let progress = CommunityChapterProgress(sourceID: work.id.sourceID, mangaKey: work.id.mangaKey, chapterKey: key)
            guard progress.hasSavedProgress() else { return .positionCleared(copy.chapter.communityDisplayTitle) }
            return .ready(copy)
        }
    }
}
