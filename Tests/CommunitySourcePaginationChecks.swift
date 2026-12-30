import Foundation

/// Regression checks for single-flight community source pagination across iPad, iPhone, and macOS.
@main
struct CommunitySourcePaginationChecks {
    private enum Kind: Equatable, Sendable {
        case listing(String)
        case search(String?)
    }

    private struct Item: Equatable, Sendable {
        let key: String
    }

    private struct Failure: Error, CustomStringConvertible {
        let description: String
    }

    private static func expect(_ condition: @autoclosure () -> Bool, _ message: String) throws {
        guard condition() else { throw Failure(description: message) }
    }

    static func main() throws {
        try checkSameFrameMultiColumnPagination(columns: 5, pageSize: 20, totalPages: 6)
        try checkSameFrameMultiColumnPagination(columns: 4, pageSize: 20, totalPages: 6)
        try checkSameFrameMultiColumnPagination(columns: 2, pageSize: 20, totalPages: 6)
        try checkEmptyAndDuplicatePageTolerance()
        try checkRetryAndStaleInvalidation()
        try checkSeededInitialization()
        print("Community source pagination checks passed: single-flight 2/4/5-col pagination, duplicate-page tolerance, retry, stale invalidation, and search seed verified")
    }

    private static func checkSameFrameMultiColumnPagination(columns: Int, pageSize: Int, totalPages: Int) throws {
        var pager = CommunitySourcePagination<Kind, Item>()
        let p1 = pager.start(.listing("popular"))
        try expect(pager.isLoading && p1.page == 1, "start enters loading state on page 1")

        let page1Items = (0..<pageSize).map { Item(key: "k-\($0)") }
        try expect(pager.finish(p1, fetched: page1Items, hasNextPage: true, key: \.key), "finish page 1")
        try expect(!pager.isLoading && pager.nextPage == 2 && pager.entries.count == pageSize, "page 1 ready for page 2")

        var fetchedPages = [1]
        for expectedPage in 2...totalPages {
            guard let completed = pager.request, let next = pager.nextPage else {
                throw Failure(description: "pagination stalled unexpectedly before page \(expectedPage) (\(columns) cols)")
            }
            try expect(next == expectedPage, "expected nextPage \(expectedPage), got \(next)")

            // Simulate an entire row (plus footer sentinel) triggering loadMore in the exact same frame.
            var accepted: [CommunitySourcePagination<Kind, Item>.Request] = []
            for _ in 0...(columns + 1) {
                if let req = pager.loadMore(after: completed, page: next) {
                    accepted.append(req)
                }
            }
            try expect(accepted.count == 1, "same-frame multi-trigger (\(columns) cols) must accept exactly 1 request, got \(accepted.count)")
            let active = accepted[0]
            try expect(active.page == expectedPage && pager.isLoading, "accepted request targets page \(expectedPage)")
            fetchedPages.append(active.page)

            let start = (expectedPage - 1) * pageSize
            let batch = (start..<(start + pageSize)).map { Item(key: "k-\($0)") }
            let hasMore = expectedPage < totalPages
            try expect(pager.finish(active, fetched: batch, hasNextPage: hasMore, key: \.key), "finish page \(expectedPage)")

            // A late duplicate completion for the same request must be ignored and must not clobber nextPage.
            try expect(!pager.finish(active, fetched: batch, hasNextPage: hasMore, key: \.key), "duplicate finish must be ignored")
            try expect(pager.entries.count == expectedPage * pageSize, "entry count grows monotonically")
            try expect(pager.nextPage == (hasMore ? expectedPage + 1 : nil), "nextPage advances cleanly after page \(expectedPage)")
        }
        try expect(fetchedPages == Array(1...totalPages), "fetched each page exactly once: \(fetchedPages)")
    }

    private static func checkEmptyAndDuplicatePageTolerance() throws {
        var pager = CommunitySourcePagination<Kind, Item>()
        let p1 = pager.start(.listing("latest"))
        let dupBatch = [Item(key: "a"), Item(key: "b")]
        pager.finish(p1, fetched: dupBatch, hasNextPage: true, key: \.key)

        // 1st duplicate page: keep nextPage and continue auto-loading.
        let p2 = try unwrap(pager.loadMore(after: p1, page: 2), "page 2 starts")
        pager.finish(p2, fetched: dupBatch, hasNextPage: true, key: \.key)
        try expect(pager.nextPage == 3 && pager.errorMessage == nil && pager.consecutiveEmptyPages == 1,
                   "first duplicate page must not kill nextPage")

        // 2nd consecutive empty page: still allowed to auto-load.
        let p3 = try unwrap(pager.loadMore(after: p2, page: 3), "page 3 starts")
        pager.finish(p3, fetched: [], hasNextPage: true, key: \.key)
        try expect(pager.nextPage == 4 && pager.errorMessage == nil && pager.consecutiveEmptyPages == 2,
                   "second consecutive empty page still keeps auto-load active")

        // 3rd consecutive empty page: pause auto-load with retryable message, keep nextPage = 5.
        let p4 = try unwrap(pager.loadMore(after: p3, page: 4), "page 4 starts")
        pager.finish(p4, fetched: dupBatch, hasNextPage: true, key: \.key)
        try expect(pager.nextPage == 5 && pager.errorMessage == CommunitySourcePagination<Kind, Item>.emptyPagePauseMessage,
                   "third consecutive empty page pauses auto-load with message while retaining nextPage")
        try expect(pager.loadMore(after: p4, page: 5) == nil, "auto loadMore is blocked while paused")

        // Manual retry resumes from page 5 and resets consecutiveEmptyPages.
        let p5 = try unwrap(pager.retry(), "manual retry resumes from page 5")
        try expect(p5.page == 5 && pager.consecutiveEmptyPages == 0 && pager.errorMessage == nil, "retry targets page 5")
        pager.finish(p5, fetched: [Item(key: "c")], hasNextPage: true, key: \.key)
        try expect(pager.entries.map(\.key) == ["a", "b", "c"] && pager.nextPage == 6 && pager.consecutiveEmptyPages == 0,
                   "fresh item resets empty streak")
    }

    private static func checkRetryAndStaleInvalidation() throws {
        var pager = CommunitySourcePagination<Kind, Item>()
        let p1 = pager.start(.search("one piece"))
        try expect(pager.fail(p1, message: "network timeout"), "page 1 failure recorded")
        try expect(!pager.isLoading && pager.errorMessage == "network timeout" && pager.nextPage == nil, "page 1 error state")

        let retryP1 = try unwrap(pager.retry(), "retry page 1")
        try expect(retryP1.page == 1 && pager.isLoading && pager.errorMessage == nil, "retry re-requests page 1")
        pager.finish(retryP1, fetched: [Item(key: "x")], hasNextPage: true, key: \.key)

        // Fail page 2, then retry should target page 2 (not reset to 1).
        let p2 = try unwrap(pager.loadMore(after: retryP1, page: 2), "start page 2")
        pager.fail(p2, message: "503")
        try expect(pager.errorMessage == "503" && pager.nextPage == 2, "page 2 error preserves nextPage = 2")
        try expect(pager.loadMore(after: p2, page: 2) == nil, "auto loadMore blocked while error is shown")

        let retryP2 = try unwrap(pager.retry(), "retry page 2")
        try expect(retryP2.page == 2, "retry targets failed page 2")

        // Switch listing while retryP2 is still in flight; stale responses/cancellations must be ignored.
        let newTabP1 = pager.start(.listing("ranking"))
        try expect(!pager.finish(retryP2, fetched: [Item(key: "stale")], hasNextPage: false, key: \.key),
                   "stale page response must be ignored after switching mode")
        try expect(!pager.fail(retryP2, message: "stale error"), "stale failure must be ignored")
        try expect(!pager.cancel(retryP2), "stale cancellation must not clear active loading flag")
        try expect(pager.isLoading && pager.entries.isEmpty && pager.errorMessage == nil, "new mode stays cleanly loading")

        // Cancelling the active request clears isLoading without setting an error.
        try expect(pager.cancel(newTabP1), "active cancellation clears loading")
        try expect(!pager.isLoading && pager.errorMessage == nil, "cancellation does not show error")
    }

    private static func checkSeededInitialization() throws {
        var pager = CommunitySourcePagination<Kind, Item>(
            seededKind: .search("yotsuba"),
            entries: [Item(key: "m1"), Item(key: "m2")],
            nextPage: 2
        )
        try expect(!pager.isLoading && pager.entries.count == 2 && pager.nextPage == 2, "seed keeps preloaded page 1")
        let completed = try unwrap(pager.request, "seeded request exists")
        let p2 = try unwrap(pager.loadMore(after: completed, page: 2), "seeded state immediately supports loading page 2")
        try expect(p2.page == 2 && p2.kind == .search("yotsuba"), "seeded page 2 preserves query kind")
        pager.finish(p2, fetched: [Item(key: "m3")], hasNextPage: false, key: \.key)
        try expect(pager.entries.map(\.key) == ["m1", "m2", "m3"] && pager.nextPage == nil, "seeded pagination completes")
    }

    private static func unwrap<T>(_ value: T?, _ message: String) throws -> T {
        guard let value else { throw Failure(description: message) }
        return value
    }
}
