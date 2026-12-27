import Foundation

/// Device-local work queue. A short background grant can finish part of a sweep;
/// keep the tail ahead of failures so a bad source can't starve the rest of the shelf.
nonisolated struct CommunityChapterSchedule<Work: Hashable & Codable>: Codable {
    private(set) var due = Date.distantPast
    private(set) var remaining: [Work] = []
    private(set) var failures: Set<Work> = []
    private(set) var retrying = false
    private(set) var batch = UUID()

    mutating func targets(live: [Work], now: Date, batchID: UUID = UUID()) -> [Work] {
        guard now >= due else { return [] }
        let saved = Set(live)
        failures.formIntersection(saved)
        if remaining.isEmpty {
            batch = batchID
            var seen = Set<Work>()
            remaining = live.filter { seen.insert($0).inserted }
        } else {
            remaining.removeAll { !saved.contains($0) }
        }
        return remaining
    }

    mutating func finish(processed: Int, failed: Set<Work>, now: Date, hours: Int) {
        let attempted = remaining.prefix(processed)
        if !retrying { failures.formUnion(failed.intersection(attempted)) }
        remaining.removeFirst(attempted.count)
        if !remaining.isEmpty {
            due = now.addingTimeInterval(15 * 60)
        } else if !retrying && !failures.isEmpty {
            retrying = true
            remaining = Array(failures)
            failures = []
            due = now.addingTimeInterval(30 * 60)
        } else {
            retrying = false
            due = now.addingTimeInterval(Double(hours) * 3600)
        }
    }

    mutating func manualRetry(_ attempted: Set<Work>, now: Date, hours: Int) {
        failures.subtract(attempted)
        if retrying {
            remaining.removeAll { attempted.contains($0) }
            if remaining.isEmpty { finish(processed: 0, failed: [], now: now, hours: hours) }
        }
    }
}
