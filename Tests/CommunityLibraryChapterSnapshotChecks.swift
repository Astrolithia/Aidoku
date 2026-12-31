import Foundation

@main
struct CommunityLibraryChapterSnapshotChecks {
    static func main() throws {
        typealias Snapshot = CommunityLibraryChapterSnapshot
        let legacy = Data(#"{"sourceID":"zh.source","mangaKey":"story","known":["old","remaining"],"new":["remaining"]}"#.utf8)
        var decoded = try JSONDecoder().decode(Snapshot.self, from: legacy)
        try expect(!decoded.hasCatalogue && decoded.unreadCount(completed: []) == nil
                   && decoded.unreadState { _ in false } == .unknown && decoded.new == ["remaining"],
                   "legacy badges survive, but historical known keys are not a current catalogue")

        let readable = Snapshot.readableKeys(from: [
            ("remaining", false), ("next", false), ("next", false), ("locked", true), ("", false)
        ])
        try expect(readable == ["remaining", "next"], "exclude locked or keyless chapters and deduplicate")
        decoded.replaceCatalogue(with: readable)
        try expect(decoded.hasCatalogue && decoded.unreadState { $0 == "remaining" } == .hasUnread, "a partially read catalogue includes a remaining chapter")
        try expect(decoded.unreadState { _ in true } == .noUnread, "all known readable chapters were completed")
        try expect(decoded.unreadCount(completed: ["remaining", "removed", "locked"]) == 1
                   && decoded.unreadCount(completed: ["remaining", "next"]) == 0,
                   "only current readable chapters count; removed and locked chapters have no effect")
        try expect(decoded.new == ["remaining"] && decoded.known == ["old", "remaining"],
                   "recording a catalogue from details does not set or clear new-chapter badges")

        try expect(decoded.updateBadgeBaseline(with: readable) == .checked(newKeys: ["next"]),
                   "manual checks still detect a new chapter relative to the old baseline")
        decoded.replaceCatalogue(with: ["next"])
        decoded.clearBadge()
        try expect(decoded.known == ["old", "remaining", "next"] && decoded.new.isEmpty && decoded.unreadState { $0 == "next" } == .noUnread,
                   "removed catalogue chapters do not stay unread, and badge clearing does not affect progress")
        try expect(decoded.unreadState { _ in false } == .hasUnread, "marking the last known chapter unread requalifies the title")

        var fromDetails = Snapshot(sourceID: "zh.source", mangaKey: "fresh")
        fromDetails.replaceCatalogue(with: ["1", "2"])
        let reloaded = try JSONDecoder().decode(Snapshot.self, from: JSONEncoder().encode(fromDetails))
        try expect(reloaded == fromDetails && reloaded.known == nil && reloaded.unreadState { $0 == "1" } == .hasUnread,
                   "the latest catalogue persists without manufacturing a badge baseline")
        try expect(fromDetails.updateBadgeBaseline(with: ["1", "2", "3"]) == .baseline && fromDetails.new.isEmpty,
                   "the first explicit check still establishes a quiet baseline")
        fromDetails.replaceCatalogue(with: [])
        try expect(fromDetails.hasCatalogue && fromDetails.unreadCount(completed: []) == 0
                   && fromDetails.unreadState { _ in false } == .noUnread, "a known empty catalogue is not fetched repeatedly")

        // Timestamps track catalogue freshness without churning when identical keys are re-observed.
        var stamped = Snapshot(sourceID: "zh.source", mangaKey: "stamped")
        let t1 = Date(timeIntervalSince1970: 1_800_000_000)
        let t2 = Date(timeIntervalSince1970: 1_800_000_120)
        let t3 = Date(timeIntervalSince1970: 1_800_000_240)
        stamped.replaceCatalogue(with: ["1", "2"], observedAt: t1)
        try expect(stamped.catalogueUpdatedAt == t1, "initial observation records timestamp")
        stamped.replaceCatalogue(with: ["1", "2"], observedAt: t2)
        try expect(stamped.catalogueUpdatedAt == t1, "re-observing identical catalogue does not churn timestamp")
        stamped.replaceCatalogue(with: ["1", "2", "3"], observedAt: t2)
        try expect(stamped.catalogueUpdatedAt == t2, "changed catalogue advances timestamp")
        let decodedStamped = try JSONDecoder().decode(Snapshot.self, from: JSONEncoder().encode(stamped))
        try expect(decodedStamped == stamped && decodedStamped.catalogueUpdatedAt == t2, "timestamp persists across JSON coding")
        stamped.applySyncedCatalogue(keys: ["1", "2", "3", "4"], updatedAt: t3)
        try expect(stamped.readable == ["1", "2", "3", "4"] && stamped.catalogueUpdatedAt == t3 && stamped.known == nil && stamped.new.isEmpty,
                   "synced catalogue updates readable keys and timestamp without altering badge baselines")

        let partial = CommunityLibraryUnreadSummary([nil, 3, 0, nil, 17])
        try expect(partial.chapterCount == 20 && partial.knownWorks == 3 && partial.unknownWorks == 2,
                   "the shelf totals known works and reports how many are still uncounted")
        let unknown = CommunityLibraryUnreadSummary([nil, nil])
        try expect(unknown.knownWorks == 0 && unknown.unknownWorks == 2, "all-unknown catalogues are not a zero-unread shelf")
        try checkCompletionIndex()
        try checkUpdateReports()
        print("Community library chapter snapshot checks passed")
    }

    private static func checkUpdateReports() throws {
        let a = "source-one:A"
        let b = "source-two:A"
        var original = CommunityLibraryChapterSnapshot(sourceID: "source-one", mangaKey: "A")
        var second = CommunityLibraryChapterSnapshot(sourceID: "source-two", mangaKey: "A")
        var firstCheck = CommunityLibraryUpdateReport<String>()
        firstCheck.record(original.updateBadgeBaseline(with: ["old"]), for: a)
        firstCheck.record(second.updateBadgeBaseline(with: ["old"]), for: b)
        try expect(firstCheck.baselineCount == 2 && firstCheck.newChaptersByWork.isEmpty && !firstCheck.comparedExisting,
                   "the first check only establishes baselines, even for works with unread chapters")

        var check = CommunityLibraryUpdateReport<String>()
        check.record(original.updateBadgeBaseline(with: ["old", "new1"]), for: a)
        check.record(second.updateBadgeBaseline(with: ["old", "new1", "new2"]), for: b)
        check.record(.checked(newKeys: ["double-count"]), for: b)
        try expect(check.newChaptersByWork == [a: ["new1"], b: ["new1", "new2"]] && check.chapterCount == 3 && check.comparedExisting,
                   "show just detected additions, without merging different sources or counting a duplicated observation")
        var repeated = CommunityLibraryUpdateReport<String>()
        repeated.record(original.updateBadgeBaseline(with: ["old", "new1"]), for: a)
        repeated.record(second.updateBadgeBaseline(with: ["old", "new1", "new2"]), for: b)
        try expect(repeated.comparedExisting && repeated.newChaptersByWork.isEmpty && repeated.chapterCount == 0
                   && original.new.count == 1 && second.new.count == 2,
                   "a second unchanged refresh has no results even if cumulative badges are still visible")

        second.replaceCatalogue(with: ["old", "new1", "new2"])
        second.clearBadge()
        try expect(check.newChaptersByWork[b] == ["new1", "new2"] && second.unreadCount(completed: ["old"]) == 2,
                   "clearing the cumulative badge changes neither the prior check receipt nor reading progress")
    }

    @MainActor
    private static func checkCompletionIndex() throws {
        let suite = "aidoku-unread-checks.\(UUID().uuidString)"
        guard let defaults = UserDefaults(suiteName: suite) else { throw Failure(reason: "could not open isolated suite") }
        defer { defaults.removePersistentDomain(forName: suite) }
        let read = CommunityChapterProgress(sourceID: "zh.source", mangaKey: "m.漫", chapterKey: "第1话/甲")
        let started = CommunityChapterProgress(sourceID: "zh.source", mangaKey: "m.漫", chapterKey: "第2话")
        let otherSource = CommunityChapterProgress(sourceID: "zh.other", mangaKey: "m.漫", chapterKey: "第2话")
        let first = CommunityBackupReconciliation.WorkID(sourceID: "zh.source", mangaKey: "m.漫")!
        let other = CommunityBackupReconciliation.WorkID(sourceID: "zh.other", mangaKey: "m.漫")!
        read.markRead(in: defaults)
        started.recordDisplayedPage(1, pageCount: 8, in: defaults)
        otherSource.markRead(in: defaults)
        defaults.set(true, forKey: "reader.community.page.invalid.completed")
        let index = CommunityChapterProgress.completedChapters(in: defaults)
        try expect(index == [first: ["第1话/甲"], other: ["第2话"]],
                   "only completion markers count, without mixing identical manga keys from different sources")
        read.markUnread(in: defaults)
        try expect(CommunityChapterProgress.completedChapters(in: defaults) == [other: ["第2话"]],
                   "clearing a read marker updates the next unread count")
    }

    private static func expect(_ condition: Bool, _ reason: String) throws {
        if !condition { throw Failure(reason: reason) }
    }

    private struct Failure: Error, CustomStringConvertible {
        let reason: String
        var description: String { reason }
    }
}
