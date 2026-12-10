import Foundation
#if canImport(FoundationNetworking)
import FoundationNetworking
#endif

@main
struct CommunityShelfFixtureChecks {
    typealias Fixture = CommunityShelfFixture
    typealias Book = Fixture.Book
    typealias Check = CommunityLibraryChapterCheck<CommunityWorkRecovery.ID>

    static func main() throws {
        try expect(!Fixture.isActive, "the portable check must not be running as the acceptance app")
        let shelf = Book.allCases.filter(\.startsOnShelf)
        try expect(shelf == [.stable, .intermittent, .missingCover, .missingOriginal], "only four seeded books, not the replacement")
        var snapshots = Dictionary(uniqueKeysWithValues: shelf.map { book in
            var snapshot = CommunityLibraryChapterSnapshot(sourceID: book.id.sourceID, mangaKey: book.id.mangaKey)
            snapshot.replaceCatalogue(with: book.seededKeys)
            _ = snapshot.updateBadgeBaseline(with: book.seededKeys)
            return (book.id, snapshot)
        })
        var batch = Check()
        check(shelf, restored: false, snapshots: &snapshots, batch: &batch)
        try expect(batch.report.newChaptersByWork == [Book.stable.id: ["2", "3"]], "initial check discovers exactly A's two arrivals")
        let retry = batch.retryTargets(in: shelf, id: \.id)
        try expect(retry == [.intermittent, .missingOriginal], "the slow source and original missing ID are the only initial failures")
        let readingPlan = CommunityLatestChapterPlan.make(
            latestKeys: batch.report.newChaptersByWork[Book.stable.id] ?? [], newestFirst: ["3", "2", "1"],
            key: { $0 }, isLocked: { _ in false }, isCompleted: { _ in false }
        )
        try expect(readingPlan.firstUnreadKey == "2" && readingPlan.markedKeys == ["2", "3"], "the scripted first new chapter is 2, not ongoing chapter 1")
        let downloadPlan = CommunityLatestChapterPlan.make(
            latestKeys: batch.report.newChaptersByWork[Book.stable.id] ?? [], newestFirst: ["3", "2", "1"],
            key: { $0 }, isLocked: { _ in false }, isCompleted: { $0 == "2" }
        )
        let queued = downloadPlan.downloadCandidates(in: ["3", "2", "1"], excluding: [], key: { $0 }, isLocked: { _ in false })
        try expect(queued == ["3"] && downloadPlan.downloadCandidates(in: ["3", "2", "1"], excluding: Set(queued),
                                                                     key: { $0 }, isLocked: { _ in false }).isEmpty,
                   "after marking chapter 2 read, only 3 is queued and clicking again is harmless")
        check(retry, restored: true, snapshots: &snapshots, batch: &batch)
        try expect(batch.report.newChaptersByWork == [Book.stable.id: ["2", "3"], Book.intermittent.id: ["2"]]
                   && batch.report.chapterCount == 3 && batch.failures.map(\.id) == [Book.missingOriginal.id],
                   "restore B and merge its chapter without losing A or treating citrus as restored")
        let oldSnapshot = snapshots[Book.missingOriginal.id]
        try expect(oldSnapshot?.readable == ["1"], "the failed original catalogue is not changed")
        var repeatCheck = Check()
        check(shelf, restored: true, snapshots: &snapshots, batch: &repeatCheck)
        try expect(repeatCheck.report.newChaptersByWork.isEmpty, "rechecking unchanged synthetic sources does not report new chapters again")
        var offlineCheck = Check()
        let stableSnapshot = snapshots[Book.stable.id]
        check([.stable], restored: true, stableOffline: true, snapshots: &snapshots, batch: &offlineCheck)
        try expect(offlineCheck.failures.map(\.id) == [Book.stable.id] && stableSnapshot == snapshots[Book.stable.id],
                   "A's simulated disconnect fails the live catalogue without changing the last known catalogue")
        try expect(Book.stable.catalogue(restored: true) == .available([3, 2, 1]), "reconnecting A restores its ordered catalogue")
        try checkRecovery()
        print("Offline shelf acceptance fixture checks passed")
    }

    private static func check(
        _ books: [Book], restored: Bool, stableOffline: Bool = false,
        snapshots: inout [CommunityWorkRecovery.ID: CommunityLibraryChapterSnapshot], batch: inout Check
    ) {
        var observations: [Check.Observation] = []
        var failures: [Check.Failure] = []
        for book in books {
            if case .available(let chapters) = book.catalogue(restored: restored, stableOffline: stableOffline), var snapshot = snapshots[book.id] {
                let keys = Set(chapters.map { String($0) })
                observations.append(.init(work: book.id, change: snapshot.updateBadgeBaseline(with: keys)))
                snapshot.replaceCatalogue(with: keys)
                snapshots[book.id] = snapshot
            } else {
                failures.append(.init(id: book.id, message: "Fixture did not provide a catalogue"))
            }
        }
        batch.finishAttempt(observations, failures: failures)
    }

    private static func checkRecovery() throws {
        let missing = Book.missingOriginal
        let candidate = Book.missingCover
        guard let probe = CommunityWorkRecovery.diagnosticURL(for: missing.id), let cover = candidate.coverURL else {
            throw Failure(reason: "fixture URLs not initialized")
        }
        let (body, response) = try Fixture.response(for: URLRequest(url: probe))
        try expect(CommunityWorkRecovery.confirmsMissing(missing.id, finalURL: response.url, status: response.statusCode, data: body),
                   "the fixture exercises the exact production missing-ID proof")
        let (image, imageResponse) = try Fixture.response(for: URLRequest(url: cover))
        try expect(candidate.savedCover == nil && imageResponse.mimeType == "image/png"
                   && image.prefix(8) == Data([137, 80, 78, 71, 13, 10, 26, 10])
                   && CommunityWorkRecovery.missingCover(current: nil, expected: candidate.id,
                       candidate: .init(work: candidate.id, address: cover.absoluteString)) == cover.absoluteString,
                   "the initially coverless valid work can recover a renderable PNG only for its own ID")
        try expect(Book.replacement.id != missing.id && Book.replacement.title.hasPrefix("citrus")
                   && CommunityWorkRecovery.suggestedSearch(missing.title, from: missing.source.rawValue) == "citrus",
                   "the suggestion finds a different available work, never automatically rebinds it")
        let other = URLRequest(url: URL(string: "https://www.zerobyw33.com/pc/details/?kuid=1")!)
        do {
            _ = try Fixture.response(for: other)
            throw Failure(reason: "fixture accepted a nonfixture request")
        } catch let error as URLError {
            try expect(error.code == .notConnectedToInternet, "a fixture request never falls back to the network")
        }
    }

    private static func expect(_ condition: Bool, _ reason: String) throws {
        if !condition { throw Failure(reason: reason) }
    }

    private struct Failure: Error { let reason: String }
}
