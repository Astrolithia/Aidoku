import SwiftUI

// MARK: - Compact Left-Aligned Header Bar with Inline Expandable Liquid Glass Search

struct MobileCompactHeaderBar<TrailingActions: View>: View {
    let title: String
    var sidePadding: CGFloat = 16
    var showsSearchButton: Bool = true
    var searchPrompt: String = "搜索"
    @Binding var searchText: String
    @Binding var isSearching: Bool
    @ViewBuilder var trailingActions: () -> TrailingActions

    @Environment(\.colorScheme) private var colorScheme
    @Environment(\.colorSchemeContrast) private var colorSchemeContrast
    @Environment(\.accessibilityReduceTransparency) private var reduceTransparency
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @FocusState private var isSearchFieldFocused: Bool

    var body: some View {
        HStack(spacing: 10) {
            if isSearching && showsSearchButton {
                inlineSearchBar
                    .transition(reduceMotion ? .opacity : .opacity.combined(with: .move(edge: .trailing)))
            } else {
                Text(title)
                    .font(.title3.weight(.bold))
                    .foregroundStyle(.primary)
                    .lineLimit(1)
                    .truncationMode(.tail)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .contentTransition(.opacity)
                    .accessibilityAddTraits(.isHeader)

                GlassEffectContainer(spacing: 4) {
                    HStack(spacing: 2) {
                        if showsSearchButton {
                            Button {
                                activateSearch()
                            } label: {
                                Image(systemName: "magnifyingglass")
                                    .font(.subheadline.weight(.semibold))
                                    .foregroundStyle(.primary)
                                    .frame(width: 36, height: 36)
                                    .contentShape(Circle())
                            }
                            .buttonStyle(.plain)
                            .accessibilityLabel(searchPrompt)
                        }

                        trailingActions()
                    }
                    .padding(.horizontal, 3)
                    .frame(minHeight: 40)
                    .modifier(MobileCompactHeaderGlassCapsule())
                }
            }
        }
        .padding(.horizontal, sidePadding)
        .frame(height: 46)
        .animation(reduceMotion ? nil : .snappy(duration: 0.22), value: isSearching)
        .onChange(of: showsSearchButton) { _, canSearch in
            if !canSearch && isSearching {
                cancelSearch(clearText: false)
            }
        }
    }

    private var inlineSearchBar: some View {
        HStack(spacing: 8) {
            HStack(spacing: 6) {
                Image(systemName: "magnifyingglass")
                    .font(.footnote.weight(.semibold))
                    .foregroundStyle(.secondary)

                TextField(searchPrompt, text: $searchText)
                    .font(.subheadline)
                    .textInputAutocapitalization(.never)
                    .autocorrectionDisabled()
                    .submitLabel(.search)
                    .focused($isSearchFieldFocused)
                    .onSubmit {
                        isSearchFieldFocused = false
                        MobileKeyboard.dismiss()
                    }

                if !searchText.isEmpty {
                    Button {
                        searchText = ""
                    } label: {
                        Image(systemName: "xmark.circle.fill")
                            .font(.footnote)
                            .foregroundStyle(.secondary)
                            .frame(width: 28, height: 28)
                            .contentShape(Circle())
                    }
                    .buttonStyle(.plain)
                    .accessibilityLabel("清空搜索")
                }
            }
            .padding(.horizontal, 12)
            .frame(height: 36)
            .modifier(MobileCompactHeaderGlassCapsule())
            .contentShape(Capsule())
            .onTapGesture(count: 2) {
                focusInlineSearchField()
            }
            .onTapGesture {
                if !isSearchFieldFocused {
                    focusInlineSearchField()
                }
            }

            Button("取消") {
                cancelSearch(clearText: true)
            }
            .font(.subheadline.weight(.semibold))
            .foregroundStyle(Color.accentColor)
            .frame(minHeight: 36)
            .contentShape(Rectangle())
        }
    }

    private func activateSearch() {
        MobileHaptics.light()
        withAnimation(reduceMotion ? nil : .snappy(duration: 0.22)) {
            isSearching = true
        }
        focusInlineSearchField()
    }

    private func focusInlineSearchField() {
        isSearchFieldFocused = true
        Task { @MainActor in
            try? await Task.sleep(for: .milliseconds(60))
            if isSearching && !isSearchFieldFocused {
                isSearchFieldFocused = true
            }
        }
    }

    private func cancelSearch(clearText: Bool) {
        if clearText {
            searchText = ""
        }
        isSearchFieldFocused = false
        MobileKeyboard.dismiss()
        withAnimation(reduceMotion ? nil : .snappy(duration: 0.20)) {
            isSearching = false
        }
    }
}

struct MobileHeaderIconButton: View {
    let label: String
    let systemImage: String
    var disabled: Bool = false
    let action: () -> Void

    var body: some View {
        Button(action: action) {
            Image(systemName: systemImage)
                .font(.subheadline.weight(.semibold))
                .foregroundStyle(disabled ? .tertiary : .primary)
                .frame(width: 36, height: 36)
                .contentShape(Circle())
        }
        .buttonStyle(.plain)
        .disabled(disabled)
        .accessibilityLabel(label)
    }
}

private struct MobileCompactHeaderGlassCapsule: ViewModifier {
    @Environment(\.colorScheme) private var colorScheme
    @Environment(\.colorSchemeContrast) private var colorSchemeContrast
    @Environment(\.accessibilityReduceTransparency) private var reduceTransparency

    func body(content: Content) -> some View {
        if reduceTransparency {
            content
                .background(Capsule().fill(ShioriTheme.card))
                .overlay {
                    Capsule().strokeBorder(
                        ShioriTheme.cardBorder(for: colorScheme, contrast: colorSchemeContrast),
                        lineWidth: 0.75
                    )
                }
        } else {
            content.glassEffect(.regular.interactive(), in: .capsule)
        }
    }
}

// MARK: - Continuous Morphing Pill Strip

struct MobilePillDescriptor<Item: Hashable>: Identifiable {
    let item: Item
    let title: String
    var showsAlertDot: Bool = false
    var isDimmedByFilter: Bool = false

    var id: Item { item }
}

struct MobileContinuousPillStrip<Item: Hashable, Trailing: View>: View {
    let items: [MobilePillDescriptor<Item>]
    let progress: CGFloat
    let selected: Item
    var sidePadding: CGFloat = 16
    let onSelect: (Item) -> Void
    @ViewBuilder var trailing: () -> Trailing

    @Environment(\.colorScheme) private var colorScheme
    @Environment(\.colorSchemeContrast) private var colorSchemeContrast
    @Environment(\.accessibilityReduceTransparency) private var reduceTransparency
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    @State private var measuredFrames: [Item: CGRect] = [:]

    private let coordinateSpaceName = "shiori.mobile.pillStrip"

    private var effectiveProgress: CGFloat {
        if reduceMotion, let idx = items.firstIndex(where: { $0.item == selected }) {
            return CGFloat(idx)
        }
        return MobileHorizontalSwipePolicy.clampedProgress(progress, count: items.count)
    }

    private var nearestIndex: Int {
        MobileHorizontalSwipePolicy.nearestIndex(progress: effectiveProgress, count: items.count)
    }

    private var activeIndicator: MobileHorizontalSwipePolicy.IndicatorSegment? {
        let segments: [MobileHorizontalSwipePolicy.IndicatorSegment] = items.compactMap { desc in
            guard let frame = measuredFrames[desc.item], frame.width > 1 else { return nil }
            return .init(minX: frame.minX, width: frame.width)
        }
        guard segments.count == items.count else { return nil }
        return MobileHorizontalSwipePolicy.interpolatedIndicator(
            segments: segments,
            progress: effectiveProgress
        )
    }

    var body: some View {
        ScrollViewReader { scrollProxy in
            ScrollView(.horizontal, showsIndicators: false) {
                HStack(spacing: 8) {
                    ZStack(alignment: .leading) {
                        if let indicator = activeIndicator {
                            let activeItem = items.indices.contains(nearestIndex) ? items[nearestIndex] : nil
                            if activeItem?.isDimmedByFilter != true {
                                Capsule()
                                    .fill(ShioriTheme.activePillFill(for: colorScheme))
                                    .frame(width: indicator.width, height: 34)
                                    .offset(x: indicator.minX)
                                    .shadow(
                                        color: .black.opacity(colorScheme == .dark ? 0.35 : 0.14),
                                        radius: 8,
                                        y: 2
                                    )
                                    .allowsHitTesting(false)
                            }
                        }

                        HStack(spacing: 8) {
                            ForEach(Array(items.enumerated()), id: \.element.id) { index, descriptor in
                                let isActive = index == nearestIndex && !descriptor.isDimmedByFilter
                                pillButton(descriptor: descriptor, isActive: isActive)
                                    .id(descriptor.item)
                                    .onGeometryChange(for: CGRect.self) { proxy in
                                        proxy.frame(in: .named(coordinateSpaceName))
                                    } action: { frame in
                                        if measuredFrames[descriptor.item] != frame {
                                            measuredFrames[descriptor.item] = frame
                                        }
                                    }
                            }
                        }
                    }
                    .coordinateSpace(name: coordinateSpaceName)

                    trailing()
                }
                .padding(.horizontal, sidePadding)
                .padding(.vertical, 4)
            }
            .onChange(of: nearestIndex) { _, nextIndex in
                guard items.indices.contains(nextIndex) else { return }
                let targetID = items[nextIndex].item
                withAnimation(reduceMotion ? nil : .snappy(duration: 0.24)) {
                    scrollProxy.scrollTo(targetID, anchor: .center)
                }
            }
        }
    }

    private func pillButton(descriptor: MobilePillDescriptor<Item>, isActive: Bool) -> some View {
        let fg: Color = if isActive {
            ShioriTheme.activePillForeground(for: colorScheme)
        } else if descriptor.showsAlertDot {
            ShioriTheme.crimsonForeground(for: colorScheme, contrast: colorSchemeContrast)
        } else {
            .primary.opacity(colorScheme == .dark ? 0.80 : 0.74)
        }

        return Button {
            MobileHaptics.selection()
            onSelect(descriptor.item)
        } label: {
            HStack(spacing: 5) {
                if descriptor.showsAlertDot {
                    Circle()
                        .fill(isActive
                              ? ShioriTheme.activePillForeground(for: colorScheme)
                              : ShioriTheme.crimsonForeground(for: colorScheme, contrast: colorSchemeContrast))
                        .frame(width: 6, height: 6)
                }
                Text(descriptor.title)
                    .font(.footnote.weight(.semibold))
                    .monospacedDigit()
                    .lineLimit(1)
            }
            .padding(.horizontal, 14)
            .frame(minHeight: 34)
            .foregroundStyle(fg)
            .background {
                if !isActive {
                    if reduceTransparency {
                        Capsule()
                            .fill(ShioriTheme.card)
                            .overlay {
                                Capsule().strokeBorder(
                                    ShioriTheme.cardBorder(for: colorScheme, contrast: colorSchemeContrast),
                                    lineWidth: colorSchemeContrast == .increased ? 1.0 : 0.6
                                )
                            }
                    } else {
                        Capsule()
                            .fill(Color.primary.opacity(colorScheme == .dark ? 0.08 : 0.05))
                            .overlay {
                                Capsule().strokeBorder(
                                    ShioriTheme.cardBorder(for: colorScheme, contrast: colorSchemeContrast),
                                    lineWidth: 0.6
                                )
                            }
                    }
                }
            }
            .frame(minHeight: 40)
            .contentShape(Capsule())
        }
        .buttonStyle(.plain)
        .accessibilityAddTraits(isActive ? .isSelected : [])
    }
}

extension MobileContinuousPillStrip where Trailing == EmptyView {
    init(
        items: [MobilePillDescriptor<Item>],
        progress: CGFloat,
        selected: Item,
        sidePadding: CGFloat = 16,
        onSelect: @escaping (Item) -> Void
    ) {
        self.items = items
        self.progress = progress
        self.selected = selected
        self.sidePadding = sidePadding
        self.onSelect = onSelect
        self.trailing = { EmptyView() }
    }
}

// MARK: - True 1:1 Continuous Horizontal Pager (Native iOS 26 Paging ScrollView)

struct MobileHorizontalPager<Item: Hashable, PageContent: View>: View {
    let items: [Item]
    @Binding var selection: Item
    @Binding var progress: CGFloat
    @ViewBuilder let pageContent: (Item, Int) -> PageContent

    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var scrolledItem: Item?
    @State private var isProgrammaticScroll = false

    var body: some View {
        ScrollView(.horizontal) {
            HStack(spacing: 0) {
                ForEach(Array(items.enumerated()), id: \.element) { index, item in
                    pageContent(item, index)
                        .containerRelativeFrame(.horizontal)
                        .id(item)
                }
            }
            .scrollTargetLayout()
        }
        .scrollIndicators(.hidden)
        .scrollTargetBehavior(.paging)
        .scrollPosition(id: $scrolledItem)
        .onScrollGeometryChange(for: CGFloat.self) { geo in
            let width = geo.containerSize.width
            guard width > 1 else { return 0 }
            let raw = (geo.contentOffset.x + geo.contentInsets.leading) / width
            return MobileHorizontalSwipePolicy.clampedProgress(raw, count: items.count)
        } action: { _, nextProgress in
            if abs(nextProgress - progress) > 0.0005 {
                progress = nextProgress
            }
        }
        .onAppear {
            if scrolledItem == nil {
                scrolledItem = selection
                if let idx = items.firstIndex(of: selection) {
                    progress = CGFloat(idx)
                }
            }
        }
        .onChange(of: scrolledItem) { _, landed in
            guard let landed, landed != selection else { return }
            if !isProgrammaticScroll {
                MobileKeyboard.dismiss()
                MobileHaptics.selection()
            }
            selection = landed
        }
        .onChange(of: selection) { _, next in
            guard scrolledItem != next else { return }
            isProgrammaticScroll = true
            if reduceMotion {
                scrolledItem = next
                if let idx = items.firstIndex(of: next) {
                    progress = CGFloat(idx)
                }
                isProgrammaticScroll = false
            } else {
                withAnimation(.snappy(duration: 0.30)) {
                    scrolledItem = next
                }
                Task { @MainActor in
                    try? await Task.sleep(for: .milliseconds(340))
                    isProgrammaticScroll = false
                }
            }
        }
        .onChange(of: items) { _, nextItems in
            if let idx = nextItems.firstIndex(of: selection) {
                if scrolledItem != selection {
                    scrolledItem = selection
                }
                progress = CGFloat(idx)
            } else if let first = nextItems.first {
                selection = first
                scrolledItem = first
                progress = 0
            }
        }
    }
}
