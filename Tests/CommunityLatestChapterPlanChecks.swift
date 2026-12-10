@main
struct CommunityLatestChapterPlanChecks {
    private struct Chapter {
        let key: String
        var locked = false
    }

    static func main() throws {
        let chapters = [
            Chapter(key: "fresh-2"), Chapter(key: "in-progress-not-new"), Chapter(key: "fresh-1"),
            Chapter(key: "newly-locked", locked: true), Chapter(key: "fresh-1"), Chapter(key: "completed-new"),
            Chapter(key: "older-not-new"), Chapter(key: "")
        ]
        let latest: Set<String> = ["fresh-1", "fresh-2", "completed-new", "newly-locked", "removed", ""]
        func plan(_ completed: Set<String>) -> CommunityLatestChapterPlan {
            CommunityLatestChapterPlan.make(latestKeys: latest, newestFirst: chapters, key: \.key,
                                            isLocked: \.locked, isCompleted: completed.contains)
        }
        let first = plan(["completed-new"])
        try expect(first.markedKeys == ["fresh-1", "fresh-2", "completed-new"] && first.firstUnreadKey == "fresh-1",
                   "show only matching readable new chapters, start at the oldest unread, and never choose an older non-new chapter")
        try expect(plan(["completed-new", "fresh-1"]).firstUnreadKey == "fresh-2",
                   "choose the next unread chapter once the earliest has finished")
        let completed = plan(first.markedKeys)
        try expect(completed.firstUnreadKey == nil && completed.markedKeys == first.markedKeys,
                   "all read means no start button; their latest-update labels are still historical facts")
        let empty = CommunityLatestChapterPlan.make(latestKeys: [], newestFirst: chapters, key: \.key, isLocked: \.locked) { _ in
            fatalError("an empty check must not consult reading progress")
        }
        try expect(empty.markedKeys.isEmpty && empty.firstUnreadKey == nil, "subsequent checks with no additions remove the previous highlight")
        let downloadable = first.downloadCandidates(in: chapters, excluding: [], key: \.key, isLocked: \.locked)
        try expect(downloadable.map(\.key) == ["fresh-1", "fresh-2"],
                   "queue only unread current arrivals in reading order, with duplicate keys collapsed")
        let blocked = first.downloadCandidates(in: chapters, excluding: ["fresh-1"], key: \.key, isLocked: \.locked)
        try expect(blocked.map(\.key) == ["fresh-2"], "a downloaded or scheduled chapter is not queued again")
        let changed = [Chapter(key: "fresh-2", locked: true), Chapter(key: "recent-but-not-in-check"), Chapter(key: "older-not-new")]
        try expect(first.downloadCandidates(in: changed, excluding: [], key: \.key, isLocked: \.locked).isEmpty
                   && empty.downloadCandidates(in: chapters, excluding: [], key: \.key, isLocked: \.locked).isEmpty,
                   "removed and newly locked chapters cannot be queued, and an empty check never falls back to all unread")
        print("Community latest chapter selection checks passed")
    }

    private static func expect(_ condition: Bool, _ reason: String) throws {
        if !condition { throw Failure(reason: reason) }
    }

    private struct Failure: Error { let reason: String }
}
