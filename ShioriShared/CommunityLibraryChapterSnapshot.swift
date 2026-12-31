import Foundation

/// Keep the latest readable catalogue separate from the cumulative new-chapter badge baseline.
nonisolated struct CommunityLibraryChapterSnapshot: Codable, Equatable, Sendable {
    enum UnreadState: Equatable, Sendable {
        case unknown, hasUnread, noUnread
    }

    enum BadgeCheck: Equatable, Sendable {
        case baseline
        case checked(newKeys: Set<String>)
    }

    let sourceID: String
    let mangaKey: String
    private(set) var known: Set<String>?
    private(set) var new: Set<String> = []
    private(set) var readable: Set<String>?
    private(set) var catalogueUpdatedAt: Date? = nil

    init(sourceID: String, mangaKey: String) {
        self.sourceID = sourceID
        self.mangaKey = mangaKey
    }

    mutating func replaceCatalogue(with keys: Set<String>, observedAt: Date? = nil) {
        let changed = readable != keys
        readable = keys
        if let observedAt {
            if changed || catalogueUpdatedAt == nil {
                catalogueUpdatedAt = observedAt
            }
        }
    }

    mutating func applySyncedCatalogue(keys: Set<String>, updatedAt: Date?) {
        readable = keys
        catalogueUpdatedAt = updatedAt
    }

    mutating func updateBadgeBaseline(with keys: Set<String>) -> BadgeCheck {
        if var known {
            let additions = keys.subtracting(known)
            known.formUnion(keys)
            self.known = known
            new.formIntersection(keys)
            new.formUnion(additions)
            return .checked(newKeys: additions)
        }
        known = keys
        return .baseline
    }

    mutating func clearBadge() { new.removeAll() }

    var hasCatalogue: Bool { readable != nil }

    func unreadState(isCompleted: (String) -> Bool) -> UnreadState {
        guard let readable else { return .unknown }
        return readable.contains { !isCompleted($0) } ? .hasUnread : .noUnread
    }

    func unreadCount(completed: Set<String>) -> Int? {
        guard let readable else { return nil }
        let (smaller, larger) = completed.count <= readable.count ? (completed, readable) : (readable, completed)
        let completedCount = smaller.reduce(into: 0) { count, key in
            if larger.contains(key) { count += 1 }
        }
        return readable.count - completedCount
    }

    static func readableKeys(from chapters: [(key: String, locked: Bool)]) -> Set<String> {
        Set(chapters.lazy.filter { !$0.locked && !$0.key.isEmpty }.map(\.key))
    }
}

/// Adds counts from known catalogues without mistaking a missing catalogue for zero.
nonisolated struct CommunityLibraryUnreadSummary: Equatable {
    private(set) var chapterCount = 0
    private(set) var knownWorks = 0
    private(set) var unknownWorks = 0

    init(_ counts: some Sequence<Int?>) {
        for count in counts {
            if let count {
                chapterCount += count
                knownWorks += 1
            } else {
                unknownWorks += 1
            }
        }
    }
}

/// A receipt for one check, separate from unread progress and cumulative badges.
nonisolated struct CommunityLibraryUpdateReport<Work: Hashable & Sendable>: Sendable {
    private var observations: [Work: CommunityLibraryChapterSnapshot.BadgeCheck] = [:]
    private(set) var newChaptersByWork: [Work: Set<String>] = [:]
    private(set) var baselineCount = 0
    private(set) var chapterCount = 0

    var hasObservations: Bool { !observations.isEmpty }
    var comparedExisting: Bool { observations.count > baselineCount }

    func didCheck(_ work: Work) -> Bool { observations[work] != nil }

    mutating func record(_ observation: CommunityLibraryChapterSnapshot.BadgeCheck, for work: Work) {
        guard observations[work] == nil else { return }
        observations[work] = observation
        switch observation {
        case .baseline: baselineCount += 1
        case .checked(let keys) where !keys.isEmpty:
            newChaptersByWork[work] = keys
            chapterCount += keys.count
        case .checked: break
        }
    }
}
