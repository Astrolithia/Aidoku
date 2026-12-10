import Foundation

@main
struct CommunityHistoryListChecks {
    private struct Work: Hashable {
        let source: String
        let key: String
    }

    private struct Entry: Equatable {
        let work: Work
        let chapter: Int
        let date: Date
    }

    static func main() throws {
        let original = Work(source: "one", key: "A")
        let alternate = Work(source: "two", key: "A")
        let other = Work(source: "one", key: "B")
        let a1 = entry(original, 1, 1), a2 = entry(original, 2, 2), a3 = entry(original, 3, 3), a4 = entry(original, 4, 4)
        let fromOtherSource = entry(alternate, 1, 6)
        let b = entry(other, 8, 5)
        let history = [a1, fromOtherSource, a2, a4, b, a3]
        let latest = CommunityHistoryList.latestPerWork(history, work: \.work, lastReadAt: \.date)
        try expect(latest == [fromOtherSource, b, a4], "keep only the most recent chapter per source and manga, newest work first")
        let reread = entry(original, 2, 7)
        try expect(CommunityHistoryList.latestPerWork(history + [reread], work: \.work, lastReadAt: \.date).first == reread,
                   "revisiting an earlier chapter should replace the visible row")
        let sameTime = entry(original, 3, 4)
        try expect(CommunityHistoryList.latestPerWork([a4, sameTime], work: \.work, lastReadAt: \.date) == [a4],
                   "tie timestamps retain the stored order")
        print("Community history list checks passed")
    }

    private static func entry(_ work: Work, _ chapter: Int, _ seconds: TimeInterval) -> Entry {
        Entry(work: work, chapter: chapter, date: Date(timeIntervalSince1970: seconds))
    }

    private static func expect(_ condition: Bool, _ reason: String) throws {
        if !condition { throw Failure(reason: reason) }
    }

    private struct Failure: Error {
        let reason: String
    }
}
