import Foundation

/// One immutable library snapshot. Keep only the last filter, not every search prefix.
@MainActor
final class CommunityShelfIndex<Entry, ID: Hashable> {
    private struct Filter: Equatable {
        let query: CommunityLibraryQuery
        let locale: Locale
        let dates: [ID: Date]
        let updated: Set<ID>
        let unread: [ID: Int]
    }

    let ids: [ID]
    let byID: [ID: Entry]
    let sources: [CommunityLibraryQuery.SourceOption]
    let sourceCounts: [String: Int]
    private let entries: [Entry]
    private let title: (Entry) -> String
    private let source: (Entry) -> String
    private let membership: [ID: Set<UUID>]
    private var last: (filter: Filter, results: [Entry])?

    init(_ entries: [Entry], id: (Entry) -> ID, title: @escaping (Entry) -> String,
         source: @escaping (Entry) -> String, name: (Entry) -> String, membership: [ID: Set<UUID>]) {
        self.entries = entries
        self.title = title
        self.source = source
        self.membership = membership
        ids = entries.map(id)
        byID = Dictionary(zip(ids, entries), uniquingKeysWith: { first, _ in first })
        var counts: [String: Int] = [:]
        counts.reserveCapacity(16)
        var pairs: [(String, String)] = []
        pairs.reserveCapacity(entries.count)
        for entry in entries {
            let sid = source(entry)
            counts[sid, default: 0] += 1
            pairs.append((sid, name(entry)))
        }
        sourceCounts = counts
        sources = CommunityLibraryQuery.sourceOptions(from: pairs)
    }

    func matches(_ query: CommunityLibraryQuery, dates: [ID: Date], updated: Set<ID>,
                 unread: [ID: Int], locale: Locale = .current) -> [Entry] {
        let filter = Filter(query: query, locale: locale, dates: query.order == .recentRead ? dates : [:],
                            updated: query.chapterFilter == .latestUpdates ? updated : [],
                            unread: query.chapterFilter == .unread ? unread : [:])
        if let last, last.filter == filter { return last.results }
        let items = entries.indices.map { i in
            let id = ids[i]
            return CommunityLibraryQuery.Item(title: title(entries[i]), sourceID: source(entries[i]),
                                              lastReadAt: filter.dates[id], categoryIDs: membership[id] ?? [],
                                              updatedInLatestCheck: filter.updated.contains(id))
        }
        let results = query.matchingIndices(in: items, locale: locale) { i in
            guard let count = filter.unread[ids[i]] else { return .unknown }
            return count > 0 ? .hasUnread : .noUnread
        }.map { entries[$0] }
        last = (filter, results)
        return results
    }
}
