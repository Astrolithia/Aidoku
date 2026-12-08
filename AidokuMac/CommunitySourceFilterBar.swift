import AidokuRunner
import SwiftUI

struct CommunityBrowseFilter: Identifiable {
    struct Option {
        let title: String
        let value: String
    }

    enum Kind {
        case select(options: [Option], defaultID: String)
        case sort(options: [String], canAscend: Bool, defaultIndex: Int, defaultAscending: Bool)
    }

    let id: String
    let title: String
    let kind: Kind

    init?(_ filter: AidokuRunner.Filter) {
        guard filter.hideFromHeader != true else { return nil }
        id = filter.id
        title = filter.title ?? filter.id
        switch filter.value {
        case .select(let value):
            guard let first = value.options.first else { return nil }
            let ids = value.ids ?? []
            let options = value.options.enumerated().map { index, option in
                Option(title: option, value: ids.indices.contains(index) ? ids[index] : option)
            }
            kind = .select(options: options, defaultID: value.defaultValue ?? ids.first ?? first)
        case .sort(let canAscend, let options, let defaultValue):
            guard !options.isEmpty else { return nil }
            let index = defaultValue?.index ?? 0
            kind = .sort(
                options: options,
                canAscend: canAscend,
                defaultIndex: options.indices.contains(index) ? index : 0,
                defaultAscending: defaultValue?.ascending ?? false
            )
        default:
            return nil
        }
    }
}

struct CommunitySourceFilterBar: View {
    let filters: [CommunityBrowseFilter]
    let overrides: [String: FilterValue]
    let onChange: (String, FilterValue?) -> Void
    let onReset: () -> Void

    var body: some View {
        ScrollView(.horizontal) {
            HStack(spacing: 6) {
                ForEach(filters) { filter in
                    filterMenu(filter)
                }
                if !overrides.isEmpty {
                    Button("重置筛选", systemImage: "arrow.counterclockwise", action: onReset)
                        .buttonStyle(.glass)
                }
            }
            .controlSize(.small)
            .padding(.vertical, 4)
        }
        .scrollIndicators(.hidden)
    }

    @ViewBuilder
    private func filterMenu(_ filter: CommunityBrowseFilter) -> some View {
        switch filter.kind {
        case .select(let options, let defaultID):
            let selected: String = if case .select(_, let value)? = overrides[filter.id] {
                value
            } else {
                defaultID
            }
            let display = options.first { $0.value == selected }?.title
            glassMenu(display.map { "\(filter.title)：\($0)" } ?? filter.title) {
                ForEach(options.indices, id: \.self) { index in
                    let option = options[index]
                    choice(option.title, selected: option.value == selected) {
                        // Default selections are implicit in Aidoku's source API.
                        let value: FilterValue? = option.value == defaultID ? nil : .select(id: filter.id, value: option.value)
                        onChange(filter.id, value)
                    }
                }
            }
        case .sort(let options, let canAscend, let defaultIndex, let defaultAscending):
            let selected: SortFilterValue? = if case .sort(let value)? = overrides[filter.id] { value } else { nil }
            let index = selected.map { Int($0.index) } ?? defaultIndex
            let ascending = selected?.ascending ?? defaultAscending
            let title = "\(filter.title)：\(options[index])" + (canAscend ? (ascending ? " ↑" : " ↓") : "")
            glassMenu(title) {
                ForEach(options.indices, id: \.self) { option in
                    choice(options[option], selected: option == index) {
                        if option != index {
                            setSort(filter.id, index: option, ascending: false,
                                    defaultIndex: defaultIndex, defaultAscending: defaultAscending)
                        }
                    }
                }
                if canAscend {
                    Divider()
                    choice("升序", selected: ascending) {
                        setSort(filter.id, index: index, ascending: true,
                                defaultIndex: defaultIndex, defaultAscending: defaultAscending)
                    }
                    choice("降序", selected: !ascending) {
                        setSort(filter.id, index: index, ascending: false,
                                defaultIndex: defaultIndex, defaultAscending: defaultAscending)
                    }
                }
            }
        }
    }

    private func glassMenu<Items: View>(_ title: String, @ViewBuilder items: () -> Items) -> some View {
        // macOS renders a native Menu bezel instead of the glass button style.
        Menu(content: items) {
            HStack(spacing: 6) {
                Text(title)
                Image(systemName: "chevron.down")
                    .font(.caption2.weight(.semibold))
                    .accessibilityHidden(true)
            }
            .padding(.horizontal, 8)
            .padding(.vertical, 4)
        }
        .menuStyle(.borderlessButton)
        .menuIndicator(.hidden)
        .glassEffect(.regular.interactive(), in: Capsule())
    }

    private func choice(_ title: String, selected: Bool, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            if selected {
                Label(title, systemImage: "checkmark")
            } else {
                Text(title)
            }
        }
    }

    private func setSort(_ id: String, index: Int, ascending: Bool, defaultIndex: Int, defaultAscending: Bool) {
        if index == defaultIndex && ascending == defaultAscending {
            onChange(id, nil)
        } else {
            onChange(id, .sort(.init(id: id, index: index, ascending: ascending)))
        }
    }
}
