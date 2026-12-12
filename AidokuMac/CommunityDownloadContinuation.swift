import AidokuMacRunner
import Foundation

@MainActor
enum CommunityDownloadContinuation {
    case none, ambiguous, historyUnavailable
    case missing(String), positionCleared(String), ready(CommunityChapterDownload)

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
