nonisolated enum CommunityChapterReadBatch {
    /// Source catalogues are ordered newest first. Use the catalogue order, not chapter numbers or titles.
    static func unreadKeysBefore<Chapter>(
        _ selected: String, in newestFirst: [Chapter], key: (Chapter) -> String,
        isLocked: (Chapter) -> Bool, isRead: (String) -> Bool
    ) -> [String] {
        guard !selected.isEmpty, let index = newestFirst.firstIndex(where: { key($0) == selected }) else { return [] }
        // A repeated key must never cause the selected chapter or a newer one to be marked read.
        var seen = Set(newestFirst[...index].map(key))
        return newestFirst.dropFirst(index + 1).compactMap { chapter in
            let id = key(chapter)
            guard !id.isEmpty, !isLocked(chapter), seen.insert(id).inserted, !isRead(id) else { return nil }
            return id
        }
    }
}
