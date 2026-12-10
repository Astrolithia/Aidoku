import Foundation

/// Portable checks for grouped search and handoff to a source without running real extensions.
@main
struct CommunitySearchBatchChecks {
    private enum Outcome: Equatable, Sendable {
        case empty, failed, matches
    }

    private actor Sources {
        private var started: [Int] = []
        private var running: [Int: CheckedContinuation<Outcome, Never>] = [:]
        private var waiters: [(count: Int, continuation: CheckedContinuation<Void, Never>)] = []
        private(set) var peak = 0
        var startedIDs: Set<Int> { Set(started) }

        func search(_ id: Int) async -> Outcome {
            await withCheckedContinuation { continuation in
                running[id] = continuation
                started.append(id)
                peak = max(peak, running.count)
                let reached = waiters.filter { $0.count <= started.count }
                waiters.removeAll { $0.count <= started.count }
                for waiter in reached { waiter.continuation.resume() }
            }
        }

        func waitForStarts(_ count: Int) async {
            if started.count >= count { return }
            await withCheckedContinuation { continuation in waiters.append((count, continuation)) }
        }

        func finish(_ id: Int, _ outcome: Outcome) {
            running.removeValue(forKey: id)?.resume(returning: outcome)
        }
    }

    static func main() async throws {
        try expect(CommunitySearchBatch.keyword("  \n ") == nil, "blank search submits no keyword")
        try expect(CommunitySearchBatch.keyword("  漫画 标题 \n") == "漫画 标题", "trim only surrounding whitespace")
        try expect(CommunitySearchBatch.uniqueResults(["a", "", "b", "a"], key: { $0 }) == ["a", "b"], "deduplicate and keep first-page order")

        let sources = Sources()
        var results: [(Int, Outcome)] = []
        let batch = Task {
            await CommunitySearchBatch.run([1, 2, 3, 4, 5], search: { await sources.search($0) }) {
                results.append(($0, $1))
            }
        }
        await sources.waitForStarts(3)
        let initial = await sources.startedIDs
        try expect(initial == [1, 2, 3], "only the first three sources start")
        await sources.finish(2, .failed)
        await sources.waitForStarts(4)
        try expect(results.count == 1 && results[0].0 == 2 && results[0].1 == .failed, "show failure before slow sources complete")
        await sources.finish(4, .matches)
        await sources.waitForStarts(5)
        try expect(results.count == 2 && results[1].0 == 4 && results[1].1 == .matches, "continue with later results after an isolated failure")
        await sources.finish(5, .empty)
        await sources.finish(3, .matches)
        await sources.finish(1, .matches)
        await batch.value
        let peak = await sources.peak
        try expect(peak == 3 && Set(results.map(\.0)) == [1, 2, 3, 4, 5], "bounded concurrency with all source outcomes delivered")

        let old = Sources()
        var staleResults = 0
        let cancelled = Task {
            await CommunitySearchBatch.run([10, 11], maximumConcurrent: 1, search: { await old.search($0) }) { _, _ in
                staleResults += 1
            }
        }
        await old.waitForStarts(1)
        cancelled.cancel()
        // Simulate a runner that returns a result even after the user submits a new search.
        await old.finish(10, .matches)
        await cancelled.value
        let abandoned = await old.startedIDs
        try expect(staleResults == 0 && abandoned == [10], "cancelled searches publish nothing and don't start pending sources")
        try checkSearchHandoff()
        try checkDetailNavigation()
        print("Community search and handoff checks passed")
    }

    @MainActor
    private static func checkDetailNavigation() throws {
        let navigation = CommunityGlobalSearchNavigation()
        let otherWindow = CommunityGlobalSearchNavigation()
        navigation.open(" \n ")
        try expect(navigation.pending == nil, "blank detail labels never select the search sidebar")
        navigation.open("  学园偶像大师 GOLD RUSH [1-72话] ")
        guard let title = navigation.pending else { throw Failure(reason: "title must launch search") }
        try expect(title.query == "学园偶像大师 GOLD RUSH [1-72话]" && otherWindow.pending == nil,
                   "pass the whole title only to the current window")
        navigation.open("猪ノ谷言葉")
        guard let author = navigation.pending else { throw Failure(reason: "author must launch search") }
        try expect(!navigation.take(title) && author.query == "猪ノ谷言葉" && navigation.take(author),
                   "consume only the latest launch and do not let an older view discard it")
        try expect(navigation.pending == nil && !navigation.take(author), "returning to the sidebar cannot replay a consumed search")
        navigation.open("猪ノ谷言葉")
        try expect(navigation.pending?.query == author.query && navigation.pending?.id != author.id,
                   "explicitly clicking the same keyword again starts a fresh search")
    }

    private static func checkSearchHandoff() throws {
        let first = CommunitySourceSearchSeed(query: "四叶妹妹", firstPage: ["a", "b", "a", ""], hasNextPage: true, key: { $0 })
        try expect(first.query == "四叶妹妹" && first.entries == ["a", "b"] && first.nextPage == 2 && first.canOpenFullResults,
                   "handoff keeps the submitted query, first-page order, and next page")

        let secondPage = CommunitySearchBatch.uniqueResults(["b", "c", "c", "d", ""], excluding: Set(first.entries), key: { $0 })
        try expect(secondPage == ["c", "d"] && first.entries == ["a", "b"],
                   "source results omit repeated keys without mutating the overview")

        let singlePage = CommunitySourceSearchSeed(query: "四叶妹妹", firstPage: ["x"], hasNextPage: false, key: { $0 })
        try expect(singlePage.canOpenFullResults && singlePage.nextPage == nil,
                   "even a single page with hits can be opened in the dedicated source view")
        let blankPage = CommunitySourceSearchSeed<String>(query: "四叶妹妹", firstPage: [], hasNextPage: true, key: { $0 })
        try expect(blankPage.canOpenFullResults && blankPage.nextPage == 2, "an empty first page can still lead to later results")
        let noResults = CommunitySourceSearchSeed<String>(query: "四叶妹妹", firstPage: [], hasNextPage: false, key: { $0 })
        try expect(!noResults.canOpenFullResults && noResults.nextPage == nil, "an empty completed result has no drill-down")
    }

    private static func expect(_ matches: Bool, _ reason: String) throws {
        if !matches { throw Failure(reason: reason) }
    }

    private struct Failure: Error, CustomStringConvertible {
        let reason: String
        var description: String { reason }
    }
}
