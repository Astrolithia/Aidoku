import AidokuMacRunner
import SwiftUI

/// Render the source's BigScroller as featured recommendations, not as another cover shelf.
struct CommunityHomeBigScroller: View {
    private struct Playback: Equatable {
        let page: Int
        let interval: TimeInterval?
        let active: Bool
    }

    let sourceID: String
    let entries: [AidokuMacRunner.Manga]
    let autoScrollInterval: TimeInterval?
    let isEnabled: Bool
    let onManga: (AidokuMacRunner.Manga) -> Void

    @Environment(\.colorScheme) private var colorScheme
    @Environment(\.colorSchemeContrast) private var colorSchemeContrast
    @Environment(\.appearsActive) private var appearsActive
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(CommunityReaderPresentation.self) private var reader
    @State private var page: Int? = 0
    @State private var visible = false
    @State private var hovering = false
    @State private var isCardHovered = false
    @State private var scrolling = false
    @State private var paused = false

    private let coverHeight: CGFloat = 170
    private var hasTags: Bool { entries.contains { !CommunityMangaTags.displayNames($0.tags).isEmpty } }
    private var cardHeight: CGFloat { coverHeight + 36 }
    private var current: Int { min(max(page ?? 0, 0), max(0, entries.count - 1)) }
    private var interval: TimeInterval? {
        guard let autoScrollInterval, autoScrollInterval.isFinite, autoScrollInterval > 0, entries.count > 1 else { return nil }
        return min(max(autoScrollInterval, 3), 120)
    }
    private var playback: Playback {
        .init(page: current, interval: interval,
              active: interval != nil && visible && isEnabled && appearsActive && !reduceMotion
                && !hovering && !scrolling && !paused && reader.session == nil)
    }

    var body: some View {
        VStack(spacing: 8) {
            GeometryReader { geometry in
                let width = max(1, geometry.size.width)
                ScrollView(.horizontal) {
                    LazyHStack(alignment: .top, spacing: 0) {
                        ForEach(entries.indices, id: \.self) { index in
                            featured(entries[index], width: width)
                                .frame(width: width, height: cardHeight, alignment: .topLeading)
                                .id(index)
                        }
                    }
                    .scrollTargetLayout()
                }
                .scrollTargetBehavior(.viewAligned)
                .scrollPosition(id: $page, anchor: .leading)
                .scrollIndicators(.hidden)
                .onScrollPhaseChange { _, phase in scrolling = phase.isScrolling }
            }
            .frame(height: cardHeight)
            if entries.count > 1 { navigation }
        }
        .onScrollVisibilityChange(threshold: 0.5) { visible = $0 }
        .onHover { hovering = $0 }
        .onDisappear { visible = false }
        .onChange(of: entries.map(\.key)) { _, _ in page = 0 }
        .onChange(of: sourceID) { _, _ in page = 0 }
        .task(id: playback) { [request = playback] in
            guard request.active, let interval = request.interval else { return }
            do { try await Task.sleep(for: .seconds(interval)) } catch { return }
            guard !Task.isCancelled, playback == request else { return }
            select((current + 1) % entries.count)
        }
    }

    private func featured(_ manga: AidokuMacRunner.Manga, width: CGFloat) -> some View {
        let coverWidth = min(coverHeight * 2 / 3, max(84, width * 0.20))
        let authors = CommunityMangaTags.displayNames(manga.authors)
        let tags = CommunityMangaTags.displayNames(manga.tags)
        let synopsis = manga.description?.trimmingCharacters(in: .whitespacesAndNewlines)
        let shape = RoundedRectangle(cornerRadius: 18, style: .continuous)
        let coverShape = RoundedRectangle(cornerRadius: 10, style: .continuous)
        let tone = ShioriMacPalette.SourceTone.forSource(id: sourceID, name: sourceID)
        let crimson = ShioriMacPalette.crimson(for: colorScheme, contrast: colorSchemeContrast)
        return Button { onManga(manga) } label: {
            HStack(alignment: .center, spacing: 20) {
                CommunityMangaCover(cover: manga.cover,
                                    cornerRadius: 0,
                                    workID: .init(sourceID: sourceID, mangaKey: manga.key),
                                    fallbackCover: CommunityWenkuCover.canonical(sourceID: sourceID, mangaKey: manga.key)?.absoluteString)
                    .frame(width: coverWidth, height: coverHeight)
                    .overlay { ShioriBookSpineCrease() }
                    .clipShape(coverShape)
                    .overlay {
                        coverShape.strokeBorder(
                            ShioriMacPalette.cardBorder(for: colorScheme, contrast: colorSchemeContrast),
                            lineWidth: 0.75
                        )
                    }
                    .shadow(color: .black.opacity(colorScheme == .dark ? 0.42 : 0.16), radius: 10, y: 4)
                    .accessibilityHidden(true)

                VStack(alignment: .leading, spacing: 8) {
                    Text(manga.title)
                        .font(.title3.weight(.bold))
                        .lineLimit(2)
                        .fixedSize(horizontal: false, vertical: true)
                    if !authors.isEmpty {
                        Text(authors.joined(separator: "、"))
                            .font(ShioriMacGlass.controlFont(weight: .regular))
                            .foregroundStyle(.secondary)
                            .lineLimit(1)
                    }
                    if let synopsis, !synopsis.isEmpty {
                        Text(synopsis)
                            .font(ShioriMacGlass.controlFont(weight: .regular))
                            .foregroundStyle(.secondary)
                            .lineLimit(3)
                    }
                    if hasTags {
                        Spacer(minLength: 0)
                        if !tags.isEmpty {
                            ViewThatFits(in: .horizontal) {
                                tagRow(Array(tags.prefix(6)))
                                tagRow(Array(tags.prefix(4)))
                                tagRow(Array(tags.prefix(2)))
                                tagRow(Array(tags.prefix(1)))
                            }
                            .frame(height: ShioriMacGlass.controlHeight, alignment: .leading)
                        } else {
                            Color.clear
                                .frame(height: ShioriMacGlass.controlHeight)
                                .accessibilityHidden(true)
                        }
                    }
                }
                .frame(maxWidth: .infinity, alignment: .leading)

                HStack(spacing: 4) {
                    Text("立即查看")
                    Image(systemName: "chevron.right")
                        .font(.system(size: 11, weight: .bold))
                }
                .shioriMacGlassPill(.prominent)
            }
            .padding(.horizontal, 20)
            .padding(.vertical, 16)
            .multilineTextAlignment(.leading)
            .foregroundStyle(.primary)
            .frame(width: width, height: cardHeight, alignment: .leading)
            .background {
                ZStack(alignment: .topLeading) {
                    shape.fill(ShioriMacPalette.cardSurface(for: colorScheme))
                    RadialGradient(
                        colors: [tone.glow(for: colorScheme), .clear],
                        center: .topLeading,
                        startRadius: 12,
                        endRadius: 340
                    )
                    .clipShape(shape)
                }
            }
            .overlay {
                shape.strokeBorder(
                    isCardHovered
                        ? crimson.opacity(colorSchemeContrast == .increased ? 0.75 : 0.36)
                        : ShioriMacPalette.cardBorder(for: colorScheme, contrast: colorSchemeContrast),
                    lineWidth: colorSchemeContrast == .increased ? 1.25 : 0.75
                )
            }
            .shadow(
                color: .black.opacity(isCardHovered ? (colorScheme == .dark ? 0.42 : 0.12) : (colorScheme == .dark ? 0.24 : 0.05)),
                radius: isCardHovered ? 14 : 7,
                y: isCardHovered ? 6 : 3
            )
            .offset(y: isCardHovered && !reduceMotion ? -2 : 0)
            .animation(reduceMotion ? nil : .easeOut(duration: 0.16), value: isCardHovered)
            .contentShape(shape)
        }
        .buttonStyle(.plain)
        .onHover { isCardHovered = $0 }
        .help("打开《\(manga.title)》")
        .accessibilityHint("打开作品详情")
    }

    private func tagRow(_ tags: [String]) -> some View {
        GlassEffectContainer(spacing: 8) {
            HStack(spacing: 8) {
                ForEach(tags, id: \.self) { tag in
                    ShioriMacGlassTag(text: tag, size: .regular)
                }
            }
        }
    }

    private var navigation: some View {
        let crimson = ShioriMacPalette.crimson(for: colorScheme)
        return GlassEffectContainer(spacing: 8) {
            HStack(spacing: 8) {
                Button {
                    select(current - 1)
                } label: {
                    Image(systemName: "chevron.left")
                        .shioriMacGlassCircle()
                }
                .buttonStyle(.plain)
                .disabled(current == 0)
                .opacity(current == 0 ? 0.45 : 1)
                .accessibilityLabel("上一项推荐")
                .help("上一项推荐")

                Spacer(minLength: 4)
                if entries.count <= 10 {
                    HStack(spacing: 2) {
                        ForEach(entries.indices, id: \.self) { index in
                            let selected = current == index
                            Button { select(index) } label: {
                                Capsule()
                                    .fill(selected ? crimson : Color.primary.opacity(0.22))
                                    .frame(width: selected ? 20 : 7, height: 7)
                                    .frame(minWidth: 20, minHeight: 20)
                                    .contentShape(Rectangle())
                            }
                            .buttonStyle(.plain)
                            .accessibilityLabel("第 \(index + 1) 项，共 \(entries.count) 项推荐")
                            .accessibilityValue(selected ? "当前推荐" : "")
                            .help(entries[index].title)
                        }
                    }
                } else {
                    ShioriMacGlassTag(text: "\((current + 1).formatted()) / \(entries.count.formatted())", size: .compact)
                        .monospacedDigit()
                }
                Spacer(minLength: 4)

                if interval != nil, !reduceMotion {
                    Button {
                        paused.toggle()
                    } label: {
                        Image(systemName: paused ? "play.fill" : "pause.fill")
                            .shioriMacGlassCircle()
                    }
                    .buttonStyle(.plain)
                    .accessibilityLabel(paused ? "恢复推荐轮播" : "暂停推荐轮播")
                    .help(paused ? "恢复推荐轮播" : "暂停推荐轮播")
                }

                Button {
                    select(current + 1)
                } label: {
                    Image(systemName: "chevron.right")
                        .shioriMacGlassCircle()
                }
                .buttonStyle(.plain)
                .disabled(current == entries.count - 1)
                .opacity(current == entries.count - 1 ? 0.45 : 1)
                .accessibilityLabel("下一项推荐")
                .help("下一项推荐")
            }
            .frame(height: ShioriMacGlass.controlHeight)
        }
    }

    private func select(_ index: Int) {
        guard entries.indices.contains(index), index != current else { return }
        if reduceMotion { page = index }
        else { withAnimation(.easeInOut(duration: 0.25)) { page = index } }
    }
}
