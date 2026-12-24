import Foundation

/// A dry run only. Candidates are identified by source keys, never by display title.
nonisolated struct CommunityBackupReconciliation: Sendable {
    struct WorkID: Hashable, Sendable {
        let sourceID: String
        let mangaKey: String

        init?(sourceID: String?, mangaKey: String?) {
            guard let sourceID, let mangaKey,
                  !sourceID.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty,
                  !mangaKey.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else { return nil }
            self.sourceID = sourceID
            self.mangaKey = mangaKey
        }
    }

    struct ChapterID: Hashable, Sendable {
        let work: WorkID
        let chapterKey: String

        init?(work: WorkID?, chapterKey: String?) {
            guard let work, let chapterKey,
                  !chapterKey.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else { return nil }
            self.work = work
            self.chapterKey = chapterKey
        }
    }

    struct LocalSnapshot: Sendable {
        /// Nil indicates unreadable storage, not an empty collection.
        let library: Set<WorkID>?
        let history: Set<ChapterID>?
        let historyCount: Int?
        let libraryMetadata: [WorkID: CommunityBackupLibraryMerge.Book]

        init(
            library: Set<WorkID>?, history: Set<ChapterID>?, historyCount: Int? = nil,
            libraryMetadata: [WorkID: CommunityBackupLibraryMerge.Book] = [:]
        ) {
            self.library = library
            self.history = history
            self.historyCount = historyCount
            self.libraryMetadata = libraryMetadata
        }
    }

    enum Outcome: String, CaseIterable, Sendable {
        case add, keepLocal
        case duplicate, invalidIdentity, invalidPageRange, missingSource, unsupportedSource, missingMetadata
        case unknownSourceStatus, unknownLocalStatus, invalidHistoryDate, historyCapacity

        var isSkipped: Bool { self != .add && self != .keepLocal }
    }

    struct Summary: Sendable {
        private var counts: [Outcome: Int] = [:]

        subscript(_ outcome: Outcome) -> Int { counts[outcome, default: 0] }
        var skipped: Int { counts.reduce(0) { $0 + ($1.key.isSkipped ? $1.value : 0) } }

        mutating func record(_ outcome: Outcome) { counts[outcome, default: 0] += 1 }
    }

    let library: Summary
    let progress: Summary
    let readMarksSummary: Summary
    let resumeSummary: Summary
    let historySummary: Summary
    let libraryMerge: CommunityBackupLibraryMerge
    let readMarks: CommunityBackupReadMarks
    let resumePages: CommunityBackupResumePages
    let historyMerge: CommunityBackupHistoryMerge

    static func make(
        library: [WorkID?], metadata: [WorkID: CommunityBackupLibraryMerge.Book], progress: [ChapterID?],
        completedChapters: [ChapterID?], resumeCandidates: [CommunityBackupResumePages.Candidate],
        historyCandidates: [CommunityBackupHistoryMerge.Candidate], chapterTitles: [ChapterID: String],
        installedSources: Set<String>?, unsupportedSources: Set<String>, local: LocalSnapshot,
        hasSavedProgress: (ChapterID) -> Bool
    ) throws -> Self {
        func sourceBlocker(_ source: String) -> Outcome? {
            if unsupportedSources.contains(source) { return .unsupportedSource }
            guard let installedSources else { return .unknownSourceStatus }
            return installedSources.contains(source) ? nil : .missingSource
        }

        var additions: [CommunityBackupLibraryMerge.Book] = []
        let librarySummary = try summarize(library) { work in
            guard let existing = local.library else { return .unknownLocalStatus }
            if existing.contains(work) { return .keepLocal }
            if let blocker = sourceBlocker(work.sourceID) { return blocker }
            guard let book = metadata[work] else { return .missingMetadata }
            additions.append(book)
            return .add
        }
        func progressOutcome(_ chapter: ChapterID) -> Outcome {
            // A local page (including page zero), read flag, or text position always wins.
            if hasSavedProgress(chapter) { return .keepLocal }
            guard let history = local.history else { return .unknownLocalStatus }
            // History can outlive a deliberate 'mark unread'; don't put progress back silently.
            if history.contains(chapter) { return .keepLocal }
            return sourceBlocker(chapter.work.sourceID) ?? .add
        }
        let progressSummary = try summarize(progress, classify: progressOutcome)
        var readMarks: [ChapterID] = []
        let readMarksSummary = try summarize(completedChapters) { chapter in
            let outcome = progressOutcome(chapter)
            if outcome == .add { readMarks.append(chapter) }
            return outcome
        }
        let completed = Set(completedChapters.compactMap { $0 })
        var seenResumes = Set<ChapterID>()
        var resumeSummary = Summary()
        var resumes: [CommunityBackupResumePages.Entry] = []
        for candidate in resumeCandidates {
            try Task.checkCancellation()
            guard let chapter = candidate.chapter else {
                resumeSummary.record(.invalidIdentity)
                continue
            }
            // A duplicate unfinished record must not block the confirmed read mark for the same chapter.
            guard !completed.contains(chapter) else {
                resumeSummary.record(.duplicate)
                continue
            }
            guard let position = candidate.position else {
                resumeSummary.record(.invalidPageRange)
                continue
            }
            guard seenResumes.insert(chapter).inserted else {
                resumeSummary.record(.duplicate)
                continue
            }
            let outcome = progressOutcome(chapter)
            if outcome == .add { resumes.append(.init(chapter: chapter, position: position)) }
            resumeSummary.record(outcome)
        }
        let (historySummary, historyMerge) = try CommunityBackupHistoryMerge.prepare(
            candidates: historyCandidates, chapterTitles: chapterTitles, metadata: metadata,
            local: local, sourceBlocker: sourceBlocker
        )
        return Self(
            library: librarySummary, progress: progressSummary, readMarksSummary: readMarksSummary, resumeSummary: resumeSummary,
            historySummary: historySummary, libraryMerge: .init(additions: additions), readMarks: .init(chapters: readMarks),
            resumePages: .init(entries: resumes), historyMerge: historyMerge
        )
    }

    private static func summarize<ID: Hashable>(
        _ candidates: [ID?], classify: (ID) -> Outcome
    ) throws -> Summary {
        var seen = Set<ID>()
        var result = Summary()
        for candidate in candidates {
            try Task.checkCancellation()
            if let candidate {
                result.record(seen.insert(candidate).inserted ? classify(candidate) : .duplicate)
            } else {
                result.record(.invalidIdentity)
            }
        }
        return result
    }
}
