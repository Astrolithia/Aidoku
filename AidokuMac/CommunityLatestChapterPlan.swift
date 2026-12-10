/// Project one check's new keys onto the current catalogue without writing reading state.
nonisolated struct CommunityLatestChapterPlan: Equatable, Sendable {
    var markedKeys: Set<String> = []
    var firstUnreadKey: String?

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
            if plan.firstUnreadKey == nil && !isCompleted(id) { plan.firstUnreadKey = id }
        }
        return plan
    }
}
