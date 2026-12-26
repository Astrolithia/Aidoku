import Foundation

@main
struct CommunityOfflineChaptersChecks {
    static func main() throws {
        try checkResume()
        try checkFiles()
        try expect(CommunityOfflineChapters.pauseReason(for: URLError(.notConnectedToInternet)) != nil, "offline pauses queue")
        let wrapped = NSError(domain: "Fixture", code: 1, userInfo: [NSUnderlyingErrorKey: CocoaError(.fileWriteOutOfSpace)])
        try expect(CommunityOfflineChapters.pauseReason(for: wrapped) != nil, "nested full disk pauses queue")
        try expect(CommunityOfflineChapters.pauseReason(for: URLError(.badURL)) == nil, "isolated failures continue")
        print("Community offline chapter checks passed")
    }

    private static func checkResume() throws {
        let known: Set<String> = ["1", "2", "3"]
        let saved: Set<String> = ["1", "3"]
        let first = Date(timeIntervalSince1970: 1)
        let later = Date(timeIntervalSince1970: 2)
        func resume(_ dates: [String: Date], completed: Set<String> = [], catalogue: Set<String> = known) -> String? {
            CommunityOfflineChapters.resumeKey(knownKeys: catalogue, downloadedKeys: saved,
                                               lastReadAt: { dates[$0] }, isCompleted: completed.contains)
        }
        try expect(resume(["1": first]) == "1", "the exact unfinished local position is offered")
        try expect(resume(["1": first], catalogue: []) == "1", "local positions work without a cached catalogue")
        try expect(resume(["1": first, "2": later]) == nil, "the newer online position does not fall back to an older download")
        try expect(resume(["1": first], completed: ["1"]) == nil, "completing chapter 1 does not jump a gap to 3")
        try expect(resume(["1": first, "3": first]) == nil, "ambiguous legacy positions require a manual selection")
        try expect(resume([:]) == nil, "no reading position is not a resume")

        typealias Latest = CommunityOfflineChapters.LatestReading
        func latest(_ dates: [String: Date]) -> Latest {
            CommunityOfflineChapters.latestReading(in: Set(dates.keys), lastReadAt: { dates[$0] })
        }
        try expect(latest([:]) == .none, "no stored or historical visit does not pick an arbitrary chapter")
        try expect(latest(["1": first, "2": later]) == .chapter("2"),
                   "keep the actual newest chapter even if it is outside the downloaded subset")
        try expect(latest(["1": first, "3": first]) == .ambiguous,
                   "legacy equal timestamps cannot select an arbitrary downloaded chapter")
        try expect(latest(["1": first, "2": first, "3": later]) == .chapter("3"),
                   "a newer exact chapter supersedes ambiguous older visits")
        try expect(latest(["": later, "1": first]) == .chapter("1"), "ignore empty chapter identities")
    }

    private static func checkFiles() throws {
        let fm = FileManager.default
        let directory = fm.temporaryDirectory.appendingPathComponent(UUID().uuidString, isDirectory: true)
        try fm.createDirectory(at: directory, withIntermediateDirectories: false)
        defer { try? fm.removeItem(at: directory) }
        let first = directory.appendingPathComponent("0.png")
        let second = directory.appendingPathComponent("1.txt")
        func complete() -> Bool { CommunityOfflineChapters.containsEveryPage([first, second]) }
        try expect(!CommunityOfflineChapters.containsEveryPage([]), "an empty manifest is never complete")
        try Data([1, 2, 3]).write(to: first)
        try expect(!complete(), "a published record missing its last page is not a complete download")
        try Data().write(to: second)
        try expect(complete(), "every expected page is present, including an intentionally blank text page")
        try Data().write(to: first)
        try expect(!complete(), "an empty image is not a saved page")
        try fm.removeItem(at: first)
        try fm.createDirectory(at: first, withIntermediateDirectories: false)
        try expect(!complete(), "a directory in place of a page is not a saved page")
        try fm.removeItem(at: first)
        try Data([4]).write(to: first)
        try expect(complete(), "a repaired page is visible without restarting")
        try fm.removeItem(at: second)
        try fm.createSymbolicLink(at: second, withDestinationURL: first)
        try expect(!complete(), "linked files are not downloaded pages")
    }

    private static func expect(_ condition: Bool, _ message: String) throws {
        if !condition { throw Failure(description: message) }
    }

    private struct Failure: Error, CustomStringConvertible { let description: String }
}
