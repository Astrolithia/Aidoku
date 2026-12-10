import Foundation

/// Portable checks for local library browsing without SwiftUI or network requests.
@main
struct CommunityLibraryQueryChecks {
    static func main() throws {
        typealias Query = CommunityLibraryQuery
        let old = Date(timeIntervalSince1970: 100)
        let recent = Date(timeIntervalSince1970: 200)
        let locale = Locale(identifier: "en_US_POSIX")
        let items: [Query.Item] = [
            .init(title: "漫畫 10", sourceID: "zh.first", lastReadAt: nil),
            .init(title: "漫畫 2", sourceID: "zh.first", lastReadAt: old),
            .init(title: "漫畫 2", sourceID: "zh.second", lastReadAt: recent),
            .init(title: "Ｃａｆé 第 ３ 话", sourceID: "zh.second", lastReadAt: recent),
            .init(title: "Other", sourceID: "zh.other", lastReadAt: nil)
        ]
        func results(_ query: String = "", _ source: String? = nil, _ order: Query.Order = .libraryOrder) -> [Int] {
            Query(text: query, sourceID: source, order: order).matchingIndices(in: items, locale: locale)
        }

        try expect(results(" \n ") == [0, 1, 2, 3, 4], "whitespace-only search keeps original order")
        try expect(results("漫畫") == [0, 1, 2], "Chinese title substring search")
        try expect(results("cafe 3", "zh.second") == [3], "width, diacritics, case, and multiple search terms")
        try expect(results("Cafe", "zh.first").isEmpty, "title and source filters are combined")
        try expect(results("漫畫", "zh.first", .title) == [1, 0], "title sorting is numeric rather than lexical")
        try expect(results("漫畫", nil, .title) == [1, 2, 0], "identical titles keep both works and stable order")
        try expect(results("", nil, .recentRead) == [2, 3, 1, 0, 4], "recent reads precede unknown dates with stable ties")
        try expect(results("", "zh.uninstalled").isEmpty, "removed or unknown source has no matches")
        let empty = Query(text: "", sourceID: nil, order: .title).matchingIndices(in: [])
        try expect(empty.isEmpty, "empty library")

        let later = UUID()
        let favorites = UUID()
        var categorized = items
        categorized[0].categoryIDs = [later]
        categorized[1].categoryIDs = [later, favorites]
        categorized[2].categoryIDs = [favorites]
        categorized[3].categoryIDs = [later]
        try expect(Query(text: "漫畫", sourceID: "zh.first", order: .title, categoryID: later)
            .matchingIndices(in: categorized, locale: locale) == [1, 0], "category and source/title filters compose before sorting")
        try expect(Query(text: "", sourceID: nil, order: .recentRead, categoryID: favorites)
            .matchingIndices(in: categorized, locale: locale) == [2, 1], "a book in two categories appears correctly in either view")
        try expect(Query(text: "", sourceID: nil, order: .libraryOrder, categoryID: UUID())
            .matchingIndices(in: categorized, locale: locale).isEmpty, "empty or unknown categories do not show unrelated works")

        let unread: [CommunityLibraryChapterSnapshot.UnreadState] = [.hasUnread, .noUnread, .unknown, .hasUnread, .unknown]
        var checked: [Int] = []
        let matchingUnread = Query(text: "漫畫", sourceID: "zh.first", order: .title, categoryID: later, chapterFilter: .unread)
            .matchingIndices(in: categorized, locale: locale) { index in
                checked.append(index)
                return unread[index]
            }
        try expect(matchingUnread == [0] && checked == [0, 1],
                   "unread matching intersects title, source and category, and only looks up eligible works")
        let unknown = Query(text: "漫畫", sourceID: "zh.second", order: .libraryOrder, chapterFilter: .unread)
            .matchingIndices(in: categorized, locale: locale) { unread[$0] }
        try expect(unknown.isEmpty, "unknown is excluded, not treated as a chapter to read")
        var previouslyUnknown = CommunityLibraryChapterSnapshot(sourceID: "zh.second", mangaKey: "chapter-coverage")
        let rediscovered = Query(text: "漫畫", sourceID: "zh.second", order: .libraryOrder, chapterFilter: .unread)
        try expect(rediscovered.matchingIndices(in: categorized, locale: locale) { _ in
            previouslyUnknown.unreadState { _ in false }
        }.isEmpty, "an old title missing catalogue data is unknown before an explicit fetch")
        previouslyUnknown.replaceCatalogue(with: ["read", "not-read"])
        try expect(rediscovered.matchingIndices(in: categorized, locale: locale) { _ in
            previouslyUnknown.unreadState { $0 == "read" }
        } == [2] && previouslyUnknown.new.isEmpty && previouslyUnknown.known == nil,
                   "filling the catalogue reveals a partially read work without manufacturing new-chapter badges")
        checked.removeAll()
        let all = Query(text: "", sourceID: nil, order: .libraryOrder)
            .matchingIndices(in: categorized, locale: locale) { index in
                checked.append(index)
                return unread[index]
            }
        try expect(all == [0, 1, 2, 3, 4] && checked.isEmpty, "turning the toggle off restores all titles without checking progress")

        var latest = categorized
        latest[1].updatedInLatestCheck = true
        latest[3].updatedInLatestCheck = true
        checked.removeAll()
        let updated = Query(text: "", sourceID: nil, order: .recentRead, chapterFilter: .latestUpdates)
            .matchingIndices(in: latest, locale: locale) { index in
                checked.append(index)
                return unread[index]
            }
        try expect(updated == [3, 1] && checked.isEmpty,
                   "the latest check lists updated works even without unread chapters; no progress lookup occurs")
        try expect(Query(text: "漫畫", sourceID: "zh.first", order: .title, categoryID: later, chapterFilter: .latestUpdates)
            .matchingIndices(in: latest, locale: locale) == [1],
                   "new-chapter membership composes with search, category and source scope")
        try expect(Query(text: "", sourceID: nil, order: .libraryOrder, chapterFilter: .latestUpdates)
            .matchingIndices(in: categorized, locale: locale).isEmpty,
                   "without an update receipt old unread works are not implicitly selected")

        let sources = Query.sourceOptions(from: [
            ("zh.first", " Shared "), ("zh.first", "Older display name"), ("zh.second", "Shared"), ("zh.other", " ")
        ])
        try expect(Set(sources.map(\.id)) == ["zh.first", "zh.second", "zh.other"], "one option per source identity")
        let names = Dictionary(uniqueKeysWithValues: sources.map { ($0.id, $0.title) })
        try expect(names["zh.first"] == "Shared（zh.first）" && names["zh.second"] == "Shared（zh.second）",
                   "same-named sources remain distinguishable")
        try expect(names["zh.other"] == "zh.other", "fallback when an old entry has no display name")
        print("Community library query checks passed")
    }

    private static func expect(_ condition: Bool, _ reason: String) throws {
        if !condition { throw Failure(reason: reason) }
    }

    private struct Failure: Error, CustomStringConvertible {
        let reason: String
        var description: String { reason }
    }
}
