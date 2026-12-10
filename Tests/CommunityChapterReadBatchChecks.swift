@main
struct CommunityChapterReadBatchChecks {
    private struct Chapter {
        let key: String
        var locked = false
    }

    static func main() throws {
        let catalogue = [
            Chapter(key: "newer"), Chapter(key: "selected"), Chapter(key: "already read"),
            Chapter(key: "extra"), Chapter(key: "locked", locked: true), Chapter(key: ""),
            Chapter(key: "newer"), Chapter(key: "selected"), Chapter(key: "extra"), Chapter(key: "oldest")
        ]
        func affected(_ key: String) -> [String] {
            CommunityChapterReadBatch.unreadKeysBefore(key, in: catalogue, key: \.key, isLocked: \.locked) { $0 == "already read" }
        }
        try expect(affected("selected") == ["extra", "oldest"],
                   "only earlier unread, unlocked and distinct keys are changed; preserve selected and newer even if repeated")
        try expect(affected("oldest").isEmpty, "the earliest chapter has no predecessors")
        try expect(affected("missing").isEmpty && affected("").isEmpty, "stale or blank anchors never change progress")
        try expect(affected("newer") == ["selected", "extra", "oldest"],
                   "use the catalogue order even for extras and chapters with no number")
        print("Community chapter read batch checks passed")
    }

    private static func expect(_ condition: Bool, _ reason: String) throws {
        if !condition { throw Failure(reason: reason) }
    }

    private struct Failure: Error { let reason: String }
}
