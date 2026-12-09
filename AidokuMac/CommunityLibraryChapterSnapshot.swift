import Foundation

/// Keep the latest readable catalogue separate from the cumulative new-chapter badge baseline.
nonisolated struct CommunityLibraryChapterSnapshot: Codable, Equatable, Sendable {
    enum UnreadState: Equatable, Sendable {
        case unknown, hasUnread, noUnread
    }

    enum BadgeCheck: Equatable, Sendable {
        case baseline
        case checked(newCount: Int)
    }

    let sourceID: String
    let mangaKey: String
    private(set) var known: Set<String>?
    private(set) var new: Set<String> = []
    private(set) var readable: Set<String>?

    init(sourceID: String, mangaKey: String) {
        self.sourceID = sourceID
        self.mangaKey = mangaKey
    }

    mutating func replaceCatalogue(with keys: Set<String>) {
        readable = keys
    }

    mutating func updateBadgeBaseline(with keys: Set<String>) -> BadgeCheck {
        if var known {
            let additions = keys.subtracting(known)
            known.formUnion(keys)
            self.known = known
            new.formIntersection(keys)
            new.formUnion(additions)
            return .checked(newCount: additions.count)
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

    static func readableKeys(from chapters: [(key: String, locked: Bool)]) -> Set<String> {
        Set(chapters.lazy.filter { !$0.locked && !$0.key.isEmpty }.map(\.key))
    }
}
