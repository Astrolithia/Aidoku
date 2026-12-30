import Foundation

/// Single-flight pagination state for community source listings and search results.
/// Prevents same-frame concurrent triggers (such as multi-column iPad/iPhone grids)
/// from issuing duplicate page requests and clobbering `nextPage`, while tolerating
/// transient overlapping/duplicate pages before pausing auto-load.
nonisolated struct CommunitySourcePagination<Kind: Equatable, Entry> {
    struct Request: Equatable {
        let kind: Kind
        let page: Int
        let id: UUID

        init(kind: Kind, page: Int, id: UUID = UUID()) {
            self.kind = kind
            self.page = page
            self.id = id
        }
    }

    static var emptyPageLimit: Int { 3 }
    static var emptyPagePauseMessage: String { "图源连续返回空白或重复结果，已暂停自动加载。" }

    private(set) var request: Request?
    private(set) var entries: [Entry] = []
    private(set) var nextPage: Int?
    private(set) var isLoading = false
    private(set) var errorMessage: String?
    private(set) var consecutiveEmptyPages = 0

    init() {}

    init(seededKind: Kind, entries: [Entry], nextPage: Int?) {
        self.request = Request(kind: seededKind, page: 1)
        self.entries = entries
        self.nextPage = nextPage
        self.isLoading = false
        self.errorMessage = nil
        self.consecutiveEmptyPages = 0
    }

    /// Starts a fresh page-1 load for `kind`, invalidating any in-flight request.
    @discardableResult
    mutating func start(_ kind: Kind) -> Request {
        entries = []
        nextPage = nil
        consecutiveEmptyPages = 0
        return enqueue(kind, page: 1)
    }

    /// Synchronously claims the next page after `completed`.
    /// Duplicate same-frame triggers return `nil` immediately because `isLoading`
    /// and `request` advance synchronously before any async fetch begins.
    @discardableResult
    mutating func loadMore(after completed: Request, page: Int) -> Request? {
        guard !isLoading, errorMessage == nil, request == completed, nextPage == page else {
            return nil
        }
        return enqueue(completed.kind, page: page)
    }

    /// Retries a failed page or resumes after a consecutive-empty pause.
    @discardableResult
    mutating func retry() -> Request? {
        guard !isLoading, let request else { return nil }
        consecutiveEmptyPages = 0
        return enqueue(request.kind, page: nextPage ?? request.page)
    }

    /// Clears buffered results and invalidates any in-flight request identity.
    mutating func reset() {
        request = nil
        entries = []
        nextPage = nil
        consecutiveEmptyPages = 0
        errorMessage = nil
        isLoading = false
    }

    /// Commits a page response if `active` is still the current in-flight request.
    @discardableResult
    mutating func finish(
        _ active: Request,
        fetched: [Entry],
        hasNextPage: Bool,
        key: (Entry) -> String
    ) -> Bool {
        guard isLoading, request == active else { return false }
        let existingKeys = Set(entries.map(key))
        let added = CommunitySearchBatch.uniqueResults(fetched, excluding: existingKeys, key: key)
        entries.append(contentsOf: added)
        nextPage = hasNextPage ? active.page + 1 : nil
        consecutiveEmptyPages = added.isEmpty ? consecutiveEmptyPages + 1 : 0
        if nextPage != nil, consecutiveEmptyPages >= Self.emptyPageLimit {
            errorMessage = Self.emptyPagePauseMessage
        } else {
            errorMessage = nil
        }
        isLoading = false
        return true
    }

    /// Records a fetch failure if `active` is still the current in-flight request.
    @discardableResult
    mutating func fail(_ active: Request, message: String) -> Bool {
        guard isLoading, request == active else { return false }
        errorMessage = message
        isLoading = false
        return true
    }

    /// Releases the loading flag on task cancellation without overwriting a newer request.
    @discardableResult
    mutating func cancel(_ active: Request) -> Bool {
        guard isLoading, request == active else { return false }
        isLoading = false
        return true
    }

    private mutating func enqueue(_ kind: Kind, page: Int) -> Request {
        errorMessage = nil
        isLoading = true
        let next = Request(kind: kind, page: page)
        request = next
        return next
    }
}

extension CommunitySourcePagination.Request: Sendable where Kind: Sendable {}
extension CommunitySourcePagination: Sendable where Kind: Sendable, Entry: Sendable {}
