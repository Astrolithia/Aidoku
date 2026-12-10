import Foundation

nonisolated enum CommunityHistoryList {
    /// The visible history is per work; callers keep the original chapter history separately.
    static func latestPerWork<Entry, Work: Hashable>(
        _ entries: [Entry], work: (Entry) -> Work, lastReadAt: (Entry) -> Date
    ) -> [Entry] {
        var seen = Set<Work>()
        return entries.enumerated().sorted { lhs, rhs in
            let left = lastReadAt(lhs.element)
            let right = lastReadAt(rhs.element)
            return left == right ? lhs.offset < rhs.offset : left > right
        }.compactMap { _, entry in
            seen.insert(work(entry)).inserted ? entry : nil
        }
    }
}
