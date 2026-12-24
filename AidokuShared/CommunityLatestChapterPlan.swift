/// Project one check's new keys onto the current catalogue without writing reading state.
nonisolated struct CommunityLatestChapterPlan: Equatable, Sendable {
    var markedKeys: Set<String> = []
    private(set) var unreadKeys: [String] = []

    var firstUnreadKey: String? { unreadKeys.first }

    static func make<Chapter>(
        latestKeys: Set<String>, newestFirst: [Chapter], key: (Chapter) -> String,
        isLocked: (Chapter) -> Bool, isCompleted: (String) -> Bool
    ) -> Self {
        var plan = Self()
        guard !latestKeys.isEmpty else { return plan }
        // Chapters remain in source order. Read new arrivals in the same older-to-newer order as the reader.
        for chapter in newestFirst.reversed() where !isLocked(chapter) {
            let id = key(chapter)
            guard !id.isEmpty, latestKeys.contains(id), plan.markedKeys.insert(id).inserted else { continue }
            if !isCompleted(id) { plan.unreadKeys.append(id) }
        }
        return plan
    }

    /// Project the unread keys onto the live catalogue and skip anything already offline or in the queue.
    func downloadCandidates<Chapter>(
        in newestFirst: [Chapter], excluding blocked: Set<String>, key: (Chapter) -> String, isLocked: (Chapter) -> Bool
    ) -> [Chapter] {
        var remaining = Set(unreadKeys).subtracting(blocked)
        guard !remaining.isEmpty else { return [] }
        return newestFirst.reversed().filter { !isLocked($0) && remaining.remove(key($0)) != nil }
    }
}
