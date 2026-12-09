import Foundation

/// One source's manual pagination, with an independent cursor and retry state.
nonisolated struct CommunitySearchPagination<Entry: Sendable>: Sendable {
    struct Request: Equatable, Sendable {
        let id = UUID()
        let page: Int
    }

    private(set) var entries: [Entry]
    private(set) var nextPage: Int?
    private(set) var loading: Request?
    private(set) var error: String?
    private(set) var lastPageHadNoNewResults = false

    init(firstPage: [Entry], hasNextPage: Bool, key: (Entry) -> String) {
        entries = CommunitySearchBatch.uniqueResults(firstPage, key: key)
        nextPage = hasNextPage ? 2 : nil
    }

    mutating func begin() -> Request? {
        guard loading == nil, let nextPage else { return nil }
        let request = Request(page: nextPage)
        loading = request
        error = nil
        return request
    }

    mutating func receive(_ page: [Entry], hasNextPage: Bool, for request: Request, key: (Entry) -> String) {
        guard loading == request else { return }
        let additions = CommunitySearchBatch.uniqueResults(page, excluding: Set(entries.map(key)), key: key)
        entries.append(contentsOf: additions)
        nextPage = hasNextPage && request.page < Int.max ? request.page + 1 : nil
        lastPageHadNoNewResults = additions.isEmpty
        loading = nil
    }

    mutating func fail(_ message: String, for request: Request) {
        guard loading == request else { return }
        // Leave the cursor and all preceding results untouched so retry targets the same page.
        loading = nil
        error = message
    }

    mutating func cancel() { loading = nil }
}
