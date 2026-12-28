import AidokuMacRunner
import SwiftUI

struct CommunitySourceFilterBar: View {
    let filters: [CommunityBrowseFilter]
    let overrides: [String: FilterValue]
    let onChange: (String, FilterValue?) -> Void
    let onReset: () -> Void

    @Environment(\.colorScheme) private var colorScheme

    var body: some View {
        ScrollView(.horizontal) {
            HStack(spacing: 8) {
                ForEach(filters) { filter in
                    filterMenu(filter)
                }
                if !overrides.isEmpty {
                    Button(action: onReset) {
                        pill(Label("重置筛选", systemImage: "arrow.counterclockwise"), isActive: false)
                    }
                    .buttonStyle(.plain)
                }
            }
            .controlSize(.small)
            .padding(.vertical, 2)
        }
        .scrollIndicators(.hidden)
    }

    @ViewBuilder
    private func filterMenu(_ filter: CommunityBrowseFilter) -> some View {
        let isActive = overrides[filter.id] != nil
        switch filter.kind {
        case .select(let options, let defaultID):
            let selected: String = if case .select(_, let value)? = overrides[filter.id] {
                value
            } else {
                defaultID
            }
            let display = options.first { $0.value == selected }?.title
            filterPillMenu(display.map { "\(filter.title)：\($0)" } ?? filter.title, isActive: isActive) {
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
            filterPillMenu(title, isActive: isActive) {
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

    private func filterPillMenu<Items: View>(_ title: String, isActive: Bool, @ViewBuilder items: () -> Items) -> some View {
        // Native macOS menus can flatten custom labels. Size the pill around the rendered menu.
        pill(
            Menu(content: items) { Text(title).lineLimit(1) }
                .menuStyle(.borderlessButton)
                .menuIndicator(.visible),
            isActive: isActive
        )
    }

    private func pill<Content: View>(_ content: Content, isActive: Bool) -> some View {
        let crimson = ShioriMacPalette.crimson(for: colorScheme)
        return content
            .font(.callout.weight(isActive ? .semibold : .regular))
            .foregroundStyle(isActive ? crimson : Color.primary)
            .padding(.horizontal, 11)
            .frame(height: 28)
            .background {
                Capsule()
                    .fill(isActive ? ShioriMacPalette.softCrimson(for: colorScheme) : ShioriMacPalette.cardSurface(for: colorScheme))
            }
            .overlay {
                Capsule()
                    .strokeBorder(
                        isActive ? crimson.opacity(0.32) : ShioriMacPalette.cardBorder(for: colorScheme),
                        lineWidth: 0.75
                    )
            }
            .contentShape(Capsule())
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
