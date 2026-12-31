import Foundation

@main
struct CommunityShelfPerformanceChecks {
    struct Book {
        let id: Int
        var title: String { "漫画 \(id)" }
    }

    @MainActor static func main() {
        let domain = "Shiori.ShelfChecks.\(UUID())"
        let defaults = UserDefaults(suiteName: domain)!
        defer { defaults.removePersistentDomain(forName: domain) }
        let cache = CommunityUnreadCache<Int>(defaults: defaults)
        var calls = 0
        func counts(_ ids: [Int], _ revision: Int) -> [Int: Int] {
            cache.counts(for: ids, catalogue: revision) {
                calls += 1
                return defaults.bool(forKey: "read") ? [1: 0] : [1: 2]
            }
        }
        precondition(counts([1], 1)[1] == 2 && counts([1], 1)[1] == 2 && calls == 1)
        defaults.set(true, forKey: "read")
        precondition(counts([1], 1)[1] == 0 && calls == 2)
        _ = counts([1, 2], 1)
        _ = counts([1, 2], 2)
        precondition(calls == 4)
        defaults.removeObject(forKey: "read")
        precondition(counts([1, 2], 2)[1] == 2 && calls == 5)

        let category = UUID()
        for size in [100, 500, 1000, 3000] {
            let books = (1...size).reversed().map(Book.init)
            let index = CommunityShelfIndex(books, id: \.id, title: \.title, source: { $0.id.isMultiple(of: 2) ? "a" : "b" },
                                           name: { _ in "同名" }, membership: [2: [category]])
            precondition(index.byID[2]?.id == 2 && index.sources.count == 2)
            precondition(index.sourceCounts["a"] == size / 2 && index.sourceCounts["b"] == size - size / 2)
            func results(_ query: CommunityLibraryQuery, dates: [Int: Date] = [:], updated: Set<Int> = [],
                         unread: [Int: Int] = [:]) -> [Int] {
                index.matches(query, dates: dates, updated: updated, unread: unread).map(\.id)
            }
            let recent = CommunityLibraryQuery(text: "", sourceID: nil, order: .recentRead)
            precondition(results(recent, dates: [3: .now]).first == 3)
            precondition(results(recent, dates: [4: .now]).first == 4)
            let unread = CommunityLibraryQuery(text: "", sourceID: nil, order: .libraryOrder, chapterFilter: .unread)
            precondition(results(unread, unread: [1: 1, 2: 0]) == [1])
            precondition(results(unread, unread: [1: 0, 2: 1]) == [2])
            let latest = CommunityLibraryQuery(text: "", sourceID: nil, order: .title, chapterFilter: .latestUpdates)
            precondition(results(latest, updated: [2]) == [2] && results(latest, updated: [1]) == [1])
            precondition(results(.init(text: "漫画 2", sourceID: "a", order: .title, categoryID: category)) == [2])
            let sorted = CommunityLibraryQuery(text: "漫画", sourceID: nil, order: .title)
            let cold = ContinuousClock().measure { precondition(results(sorted) == Array(1...size)) }
            let warm = ContinuousClock().measure {
                for _ in 0..<100 {
                    let result = index.matches(sorted, dates: [:], updated: [], unread: [:])
                    precondition(result.count == size && result.first?.id == 1 && result.last?.id == size)
                }
            }
            print("\(size) books: first search + sort \(cold); 100 cached lookups \(warm)")
        }
    }
}
