import Foundation

@main
struct CommunityChapterScheduleChecks {
    static func main() throws {
        typealias Queue = CommunityChapterSchedule<String>
        let now = Date(timeIntervalSince1970: 1_800_000_000)
        let library = ["A", "B", "C", "D", "removed"]
        var queue = Queue()
        let batch = UUID()
        precondition(queue.targets(live: library + ["A"], now: now, batchID: batch) == library)
        precondition(queue.batch == batch)
        queue.finish(processed: 2, failed: ["B", "C"], now: now, hours: 6)
        precondition(queue.failures == ["B"] && queue.due == now.addingTimeInterval(900))
        precondition(queue.targets(live: library, now: now).isEmpty)

        // Simulate process death between background grants, deletion, reorder and an addition.
        queue = try JSONDecoder().decode(Queue.self, from: JSONEncoder().encode(queue))
        let live = ["new", "D", "C", "B", "A"]
        precondition(queue.targets(live: live, now: queue.due) == ["C", "D"] && queue.batch == batch)
        queue.finish(processed: 2, failed: ["C"], now: queue.due, hours: 6)
        precondition(queue.retrying && queue.due == now.addingTimeInterval(2700))
        precondition(Set(queue.targets(live: live, now: queue.due)) == ["B", "C"])
        queue.manualRetry(["C"], now: queue.due, hours: 6)
        precondition(queue.targets(live: live, now: queue.due) == ["B"])
        let retried = queue.due
        queue.finish(processed: 1, failed: ["B"], now: retried, hours: 6)
        precondition(!queue.retrying && queue.remaining.isEmpty && queue.due == retried.addingTimeInterval(21600))
        precondition(queue.targets(live: live, now: queue.due.addingTimeInterval(-1)).isEmpty)
        precondition(queue.targets(live: live, now: queue.due) == live && queue.batch != batch)

        queue.finish(processed: live.count, failed: ["D"], now: now, hours: 12)
        precondition(queue.targets(live: ["A"], now: queue.due).isEmpty)
        queue.finish(processed: 0, failed: [], now: now, hours: 12)
        precondition(!queue.retrying && queue.due == now.addingTimeInterval(43200))

        // A committed delta is consumed once, even across relaunch, badge clearing and reordering.
        var snap = CommunityLibraryChapterSnapshot(sourceID: "s", mangaKey: "m")
        precondition(snap.updateBadgeBaseline(with: ["1"]) == .baseline)
        precondition(snap.updateBadgeBaseline(with: ["1", "2"]) == .checked(newKeys: ["2"]))
        snap = try JSONDecoder().decode(CommunityLibraryChapterSnapshot.self, from: JSONEncoder().encode(snap))
        snap.clearBadge()
        precondition(snap.updateBadgeBaseline(with: ["1"]) == .checked(newKeys: []))
        precondition(snap.updateBadgeBaseline(with: ["2", "1"]) == .checked(newKeys: []))
        print("Chapter scheduling, partial grants, bounded retries and persistent deduplication passed")
    }
}
