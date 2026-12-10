@main
struct CommunityLibraryChapterCheckChecks {
    private nonisolated struct Work: Hashable, Sendable {
        let source: String
        let key: String
    }

    private struct Book {
        let id: Work
        let title: String
    }

    static func main() throws {
        typealias Check = CommunityLibraryChapterCheck<Work>
        let successful = Work(source: "working", key: "A")
        let recovered = Work(source: "temporarily-down", key: "A")
        let stillFailing = Work(source: "still-down", key: "B")
        let removed = Work(source: "old-source", key: "removed")
        let neverChecked = Work(source: "new-source", key: "fresh")
        var batch = Check()
        batch.finishAttempt([.init(work: successful, change: .checked(newKeys: ["10"]))], failures: [
            .init(id: recovered, message: "offline"), .init(id: stillFailing, message: "offline"),
            .init(id: removed, message: "offline")
        ])
        let liveShelf = [
            Book(id: successful, title: "A"), Book(id: recovered, title: "Updated title"),
            Book(id: stillFailing, title: "B"), Book(id: recovered, title: "Duplicate"),
            Book(id: neverChecked, title: "Just added")
        ]
        let retry = batch.retryTargets(in: liveShelf, id: \.id)
        try expect(retry.map(\.id) == [recovered, stillFailing] && retry.first?.title == "Updated title",
                   "only retry failed live works, use current shelf metadata, and never requery a successful or removed work")
        batch.finishAttempt([], failures: [.init(id: recovered, message: "not saved"), .init(id: stillFailing, message: "offline")])
        try expect(batch.report.newChaptersByWork == [successful: ["10"]] && batch.failures.count == 2,
                   "a wholly unsuccessful retry leaves the existing receipt and pending work untouched")
        batch.finishAttempt([.init(work: recovered, change: .checked(newKeys: ["8", "9"]))], failures: [
            .init(id: stillFailing, message: "still offline"),
            .init(id: recovered, message: "duplicated failure"),
            .init(id: stillFailing, message: "duplicate")
        ])
        try expect(batch.report.newChaptersByWork == [successful: ["10"], recovered: ["8", "9"]]
                   && batch.report.chapterCount == 3 && batch.failures.map(\.id) == [stillFailing],
                   "merge recovered chapters into the same receipt and keep only unresolved failures")
        try expect(batch.retryTargets(in: liveShelf, id: \.id).map(\.id) == [stillFailing], "successful retries are not tried again")
        batch.finishAttempt([.init(work: stillFailing, change: .baseline)], failures: [])
        try expect(batch.report.baselineCount == 1 && batch.report.chapterCount == 3 && batch.failures.isEmpty,
                   "a recovered first-time catalogue establishes a baseline, not false new chapters")
        let freshCheck = Check()
        try expect(!freshCheck.report.hasObservations && freshCheck.failures.isEmpty, "a new full check does not inherit retry state")
        print("Community library chapter retry checks passed")
    }

    private static func expect(_ condition: Bool, _ reason: String) throws {
        if !condition { throw Failure(reason: reason) }
    }

    private struct Failure: Error { let reason: String }
}
