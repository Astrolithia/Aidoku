import Foundation

@main
struct CommunityLibraryChapterSnapshotChecks {
    static func main() throws {
        typealias Snapshot = CommunityLibraryChapterSnapshot
        let legacy = Data(#"{"sourceID":"zh.source","mangaKey":"story","known":["old","remaining"],"new":["remaining"]}"#.utf8)
        var decoded = try JSONDecoder().decode(Snapshot.self, from: legacy)
        try expect(!decoded.hasCatalogue && decoded.unreadState { _ in false } == .unknown && decoded.new == ["remaining"],
                   "legacy badges survive, but historical known keys are not a current catalogue")

        let readable = Snapshot.readableKeys(from: [
            ("remaining", false), ("next", false), ("next", false), ("locked", true), ("", false)
        ])
        try expect(readable == ["remaining", "next"], "exclude locked or keyless chapters and deduplicate")
        decoded.replaceCatalogue(with: readable)
        try expect(decoded.hasCatalogue && decoded.unreadState { $0 == "remaining" } == .hasUnread, "a partially read catalogue includes a remaining chapter")
        try expect(decoded.unreadState { _ in true } == .noUnread, "all known readable chapters were completed")
        try expect(decoded.new == ["remaining"] && decoded.known == ["old", "remaining"],
                   "recording a catalogue from details does not set or clear new-chapter badges")

        try expect(decoded.updateBadgeBaseline(with: readable) == .checked(newCount: 1),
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
        try expect(fromDetails.hasCatalogue && fromDetails.unreadState { _ in false } == .noUnread, "a known empty catalogue is not fetched repeatedly")
        print("Community library chapter snapshot checks passed")
    }

    private static func expect(_ condition: Bool, _ reason: String) throws {
        if !condition { throw Failure(reason: reason) }
    }

    private struct Failure: Error, CustomStringConvertible {
        let reason: String
        var description: String { reason }
    }
}
