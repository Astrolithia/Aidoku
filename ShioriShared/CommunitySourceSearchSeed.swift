/// An already-loaded first page, shared by the cross-source preview and the source search.
nonisolated struct CommunitySourceSearchSeed<Entry: Sendable>: Sendable {
    let query: String
    let entries: [Entry]
    let nextPage: Int?

    var canOpenFullResults: Bool { !entries.isEmpty || nextPage != nil }

    init(query: String, firstPage: [Entry], hasNextPage: Bool, key: (Entry) -> String) {
        self.query = query
        entries = CommunitySearchBatch.uniqueResults(firstPage, key: key)
        nextPage = hasNextPage ? 2 : nil
    }
}
