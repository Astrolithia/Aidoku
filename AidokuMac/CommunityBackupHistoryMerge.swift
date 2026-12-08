import Foundation

/// Preview and in-memory merge only. Import never makes room by removing local history.
nonisolated struct CommunityBackupHistoryMerge: Sendable {
    static let capacity = 100

    struct Candidate: Sendable {
        let chapter: CommunityBackupReconciliation.ChapterID?
        let dateRead: Date?
    }

    struct Entry: Sendable {
        let id: CommunityBackupReconciliation.ChapterID
        let book: CommunityBackupLibraryMerge.Book
        let chapterTitle: String
        let dateRead: Date
    }

    struct Result<Local> {
        let entries: [Local]
        let added: Int
    }

    let additions: [Entry]

    static func prepare(
        candidates: [Candidate], chapterTitles: [CommunityBackupReconciliation.ChapterID: String],
        metadata: [CommunityBackupReconciliation.WorkID: CommunityBackupLibraryMerge.Book],
        local: CommunityBackupReconciliation.LocalSnapshot,
        sourceBlocker: (String) -> CommunityBackupReconciliation.Outcome?
    ) throws -> (CommunityBackupReconciliation.Summary, Self) {
        typealias Outcome = CommunityBackupReconciliation.Outcome
        var summary = CommunityBackupReconciliation.Summary()
        var valid: [(id: CommunityBackupReconciliation.ChapterID, date: Date, order: Int)] = []
        for (order, row) in candidates.enumerated() {
            try Task.checkCancellation()
            guard let chapter = row.chapter else {
                summary.record(.invalidIdentity)
                continue
            }
            // Upstream uses distantPast when there is no actual read date.
            guard let date = row.dateRead, date.timeIntervalSinceReferenceDate.isFinite, date > .distantPast else {
                summary.record(.invalidHistoryDate)
                continue
            }
            valid.append((chapter, date, order))
        }
        valid.sort { $0.date == $1.date ? $0.order < $1.order : $0.date > $1.date }

        var remaining = max(0, capacity - max(local.historyCount ?? 0, local.history?.count ?? 0))
        var seen = Set<CommunityBackupReconciliation.ChapterID>()
        var additions: [Entry] = []
        func select(_ id: CommunityBackupReconciliation.ChapterID, date: Date) -> Outcome {
            guard seen.insert(id).inserted else { return .duplicate }
            guard let existing = local.history else { return .unknownLocalStatus }
            if existing.contains(id) { return .keepLocal }
            if let blocker = sourceBlocker(id.work.sourceID) { return blocker }
            guard let book = local.libraryMetadata[id.work] ?? metadata[id.work] else { return .missingMetadata }
            guard remaining > 0 else { return .historyCapacity }
            additions.append(.init(id: id, book: book, chapterTitle: chapterTitles[id] ?? "未命名章节", dateRead: date))
            remaining -= 1
            return .add
        }
        for row in valid {
            try Task.checkCancellation()
            let outcome = select(row.id, date: row.date)
            summary.record(outcome)
        }
        return (summary, Self(additions: additions))
    }

    func merge<Local>(
        into current: [Local]?, installedSources: Set<String>?,
        identity: (Local) -> CommunityBackupReconciliation.ChapterID?, dateRead: (Local) -> Date,
        makeEntry: (Entry) -> Local
    ) -> Result<Local>? {
        guard let current, let installedSources else { return nil }
        var existing = Set(current.compactMap(identity))
        var merged = current
        for entry in additions {
            guard merged.count < Self.capacity else { break }
            guard installedSources.contains(entry.id.work.sourceID), existing.insert(entry.id).inserted else { continue }
            // Equal dates prefer the local order, and even anomalous local rows are never rearranged.
            let at = merged.firstIndex { dateRead($0) < entry.dateRead } ?? merged.endIndex
            merged.insert(makeEntry(entry), at: at)
        }
        return .init(entries: merged, added: merged.count - current.count)
    }
}
