import Foundation

/// Local-only library navigation; results are indices into the original, unchanged collection.
nonisolated struct CommunityLibraryQuery: Equatable, Sendable {
    enum Order: String, CaseIterable, Sendable {
        case libraryOrder, title, recentRead

        var title: String {
            switch self {
            case .libraryOrder: "加入顺序"
            case .title: "标题"
            case .recentRead: "最近阅读"
            }
        }
    }

    enum ChapterFilter: String, CaseIterable, Sendable {
        case all, unread, latestUpdates

        var title: String {
            switch self {
            case .all: "全部作品"
            case .unread: "有未读章节"
            case .latestUpdates: "本次有新章"
            }
        }
    }

    struct Item: Sendable {
        let title: String
        let sourceID: String
        let lastReadAt: Date?
        var categoryIDs: Set<UUID> = []
        var updatedInLatestCheck = false
    }

    struct SourceOption: Identifiable, Equatable, Sendable {
        let id: String
        let title: String
    }

    let text: String
    let sourceID: String?
    let order: Order
    var categoryID: UUID? = nil
    var chapterFilter: ChapterFilter = .all

    func matchingIndices(
        in items: [Item], locale: Locale = .current,
        unreadState: (Int) -> CommunityLibraryChapterSnapshot.UnreadState = { _ in .unknown }
    ) -> [Int] {
        let terms = text.split(whereSeparator: \.isWhitespace).map(String.init)
        let matches = items.indices.filter { index in
            let item = items[index]
            guard sourceID == nil || item.sourceID == sourceID else { return false }
            if let categoryID, !item.categoryIDs.contains(categoryID) { return false }
            guard terms.allSatisfy({ term in
                item.title.range(of: term, options: [.caseInsensitive, .diacriticInsensitive, .widthInsensitive], locale: locale) != nil
            }) else { return false }
            switch chapterFilter {
            case .all: return true
            case .unread: return unreadState(index) == .hasUnread
            case .latestUpdates: return item.updatedInLatestCheck
            }
        }

        switch order {
        case .libraryOrder:
            return matches
        case .title:
            return matches.sorted { lhs, rhs in
                let comparison = items[lhs].title.compare(
                    items[rhs].title, options: [.caseInsensitive, .diacriticInsensitive, .widthInsensitive, .numeric], locale: locale
                )
                return comparison == .orderedSame ? lhs < rhs : comparison == .orderedAscending
            }
        case .recentRead:
            return matches.sorted { lhs, rhs in
                switch (items[lhs].lastReadAt, items[rhs].lastReadAt) {
                case (let first?, let second?) where first != second: first > second
                case (_?, nil): true
                case (nil, _?): false
                default: lhs < rhs
                }
            }
        }
    }

    static func sourceOptions(from entries: [(id: String, name: String)]) -> [SourceOption] {
        let names = Dictionary(entries.map { entry in
            let name = entry.name.trimmingCharacters(in: .whitespacesAndNewlines)
            return (entry.id, name.isEmpty ? entry.id : name)
        }, uniquingKeysWith: { first, _ in first })
        let counts = Dictionary(names.values.map { ($0, 1) }, uniquingKeysWith: +)
        return names.map { id, name in .init(id: id, title: counts[name, default: 0] > 1 ? "\(name)（\(id)）" : name) }
            .sorted { first, second in
                let comparison = first.title.localizedStandardCompare(second.title)
                return comparison == .orderedSame ? first.id < second.id : comparison == .orderedAscending
            }
    }
}
