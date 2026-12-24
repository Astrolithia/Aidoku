import AidokuMacRunner
import Foundation

/// A single local snapshot of a source's submitted search. Unchanged defaults stay implicit.
struct CommunitySourceSearchPreset: Codable, Equatable {
    private enum Choice: Codable, Equatable {
        case select(id: String, value: String)
        case sort(id: String, option: String, ascending: Bool)

        var id: String {
            switch self {
            case .select(let id, _), .sort(let id, _, _): id
            }
        }
    }

    struct Selection: Identifiable {
        let id: String
        let label: String
        let filterValue: FilterValue?
    }

    struct Resolution {
        let selections: [Selection]
        let omittedCount: Int

        var overrides: [String: FilterValue] {
            Dictionary(uniqueKeysWithValues: selections.compactMap { selection in
                selection.filterValue.map { (selection.id, $0) }
            })
        }
    }

    let query: String?
    private let choices: [Choice]

    var hasFilters: Bool { !choices.isEmpty }

    static func storageKey(for sourceID: String) -> String { "browse.community.searchPreset.v1.\(sourceID)" }

    init(query: String?, submitted: [FilterValue], filters: [CommunityBrowseFilter]) {
        self.query = query
        choices = submitted.compactMap { value in
            guard let filter = filters.first(where: { $0.id == value.id }) else { return nil }
            switch (value, filter.kind) {
            case (.select(let id, let choice), .select):
                return .select(id: id, value: choice)
            case (.sort(let sort), .sort(let options, _, _, _)):
                let index = Int(sort.index)
                guard options.indices.contains(index) else { return nil }
                // A plugin update can reorder options. Never persist the numeric index.
                return .sort(id: sort.id, option: options[index], ascending: sort.ascending)
            default:
                return nil
            }
        }
    }

    init?(data: Data?) {
        guard let data, let preset = try? JSONDecoder().decode(Self.self, from: data) else { return nil }
        self = preset
    }

    func encoded() -> Data? { try? JSONEncoder().encode(self) }

    func resolve(against filters: [CommunityBrowseFilter], acceptsTitleFilters: Bool) -> Resolution {
        guard query == nil || acceptsTitleFilters else {
            return Resolution(selections: [], omittedCount: choices.count)
        }
        var matchedIDs: Set<String> = []
        let selections = choices.compactMap { choice -> Selection? in
            guard !matchedIDs.contains(choice.id), let filter = filters.first(where: { $0.id == choice.id }),
                  let selection = resolve(choice, in: filter) else { return nil }
            matchedIDs.insert(choice.id)
            return selection
        }
        return Resolution(selections: selections, omittedCount: choices.count - selections.count)
    }

    private func resolve(_ choice: Choice, in filter: CommunityBrowseFilter) -> Selection? {
        let id = filter.id
        switch (choice, filter.kind) {
        case (.select(_, let value), .select(let options, let defaultID)):
            guard let option = options.first(where: { $0.value == value }) else { return nil }
            return Selection(id: id, label: "\(filter.title)：\(option.title)",
                             filterValue: value == defaultID ? nil : .select(id: id, value: value))
        case (.sort(_, let option, let ascending), .sort(let options, let canAscend, let defaultIndex, let defaultAscending)):
            guard let index = options.firstIndex(of: option), index == options.lastIndex(of: option),
                  index <= Int(Int32.max), canAscend || !ascending else { return nil }
            let isDefault = index == defaultIndex && ascending == defaultAscending
            let direction = canAscend ? (ascending ? " ↑" : " ↓") : ""
            return Selection(id: id, label: "\(filter.title)：\(option)\(direction)",
                             filterValue: isDefault ? nil : .sort(.init(id: id, index: index, ascending: ascending)))
        default:
            return nil
        }
    }
}
