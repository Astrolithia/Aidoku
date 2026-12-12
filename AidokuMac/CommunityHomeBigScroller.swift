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

    @Environment(\.appearsActive) private var appearsActive
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(CommunityReaderPresentation.self) private var reader
    @State private var page: Int? = 0
    @State private var visible = false
    @State private var hovering = false
    @State private var scrolling = false
    @State private var paused = false

    private let coverHeight: CGFloat = 170
    private var hasTags: Bool { entries.contains { !CommunityMangaTags.displayNames($0.tags).isEmpty } }
    private var cardHeight: CGFloat { coverHeight + (hasTags ? 36 : 0) }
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
        let coverWidth = min(coverHeight * 2 / 3, max(76, width * 0.24))
        let authors = CommunityMangaTags.displayNames(manga.authors)
        let tags = CommunityMangaTags.displayNames(manga.tags)
        let synopsis = manga.description?.trimmingCharacters(in: .whitespacesAndNewlines)
        return Button { onManga(manga) } label: {
            VStack(alignment: .leading, spacing: 10) {
                HStack(alignment: .top, spacing: 14) {
                    CommunityMangaCover(cover: manga.cover,
                                        workID: .init(sourceID: sourceID, mangaKey: manga.key),
                                        fallbackCover: CommunityWenkuCover.canonical(sourceID: sourceID, mangaKey: manga.key)?.absoluteString)
                        .frame(width: coverWidth, height: coverWidth * 1.5)
                        .accessibilityHidden(true)
                    VStack(alignment: .leading, spacing: 6) {
                        Text(manga.title)
                            .font(.title3.weight(.semibold))
                            .lineLimit(3)
                            .fixedSize(horizontal: false, vertical: true)
                        if !authors.isEmpty {
                            Text(authors.joined(separator: "、"))
                                .font(.subheadline).foregroundStyle(.secondary).lineLimit(1)
                        }
                        if let synopsis, !synopsis.isEmpty {
                            Text(synopsis).font(.callout).foregroundStyle(.secondary).lineLimit(3)
                        }
                        Spacer(minLength: 0)
                    }
                    .frame(maxWidth: .infinity, alignment: .leading)
                }
                .frame(height: coverHeight, alignment: .top)
                if hasTags {
                    if !tags.isEmpty {
                        ViewThatFits(in: .horizontal) {
                            tagRow(Array(tags.prefix(6)), fixed: true)
                            tagRow(Array(tags.prefix(4)), fixed: true)
                            tagRow(Array(tags.prefix(2)), fixed: true)
                            tagRow(Array(tags.prefix(1)), fixed: false)
                        }
                        .frame(height: 24, alignment: .leading)
                    } else { Color.clear.frame(height: 24).accessibilityHidden(true) }
                }
            }
            .multilineTextAlignment(.leading)
            .foregroundStyle(.primary)
            .frame(width: width, height: cardHeight, alignment: .topLeading)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .help("打开《\(manga.title)》")
        .accessibilityHint("打开作品详情")
    }

    private func tagRow(_ tags: [String], fixed: Bool) -> some View {
        HStack(spacing: 6) {
            ForEach(tags, id: \.self) { tag in
                Text(tag).font(.caption).lineLimit(1)
                    .fixedSize(horizontal: fixed, vertical: false)
                    .padding(.horizontal, 7).padding(.vertical, 3)
                    .background(.quaternary, in: Capsule())
            }
        }
    }

    private var navigation: some View {
        HStack(spacing: 8) {
            Button("上一项推荐", systemImage: "chevron.left") { select(current - 1) }
                .labelStyle(.iconOnly).buttonStyle(.glass).controlSize(.mini)
                .disabled(current == 0)
            Spacer(minLength: 4)
            if entries.count <= 10 {
                HStack(spacing: 2) {
                    ForEach(entries.indices, id: \.self) { index in
                        Button { select(index) } label: {
                            Image(systemName: current == index ? "circle.fill" : "circle")
                                .font(.system(size: 6))
                                .frame(width: 18, height: 22)
                        }
                        .buttonStyle(.plain)
                        .accessibilityLabel("第 \(index + 1) 项，共 \(entries.count) 项推荐")
                        .accessibilityValue(current == index ? "当前推荐" : "")
                        .help(entries[index].title)
                    }
                }
            } else {
                Text("\((current + 1).formatted()) / \(entries.count.formatted())")
                    .font(.caption).monospacedDigit().foregroundStyle(.secondary)
            }
            Spacer(minLength: 4)
            if interval != nil, !reduceMotion {
                Button(paused ? "恢复推荐轮播" : "暂停推荐轮播", systemImage: paused ? "play.fill" : "pause.fill") { paused.toggle() }
                    .labelStyle(.iconOnly).buttonStyle(.glass).controlSize(.mini)
            }
            Button("下一项推荐", systemImage: "chevron.right") { select(current + 1) }
                .labelStyle(.iconOnly).buttonStyle(.glass).controlSize(.mini)
                .disabled(current == entries.count - 1)
        }
        .frame(height: 24)
    }

    private func select(_ index: Int) {
        guard entries.indices.contains(index), index != current else { return }
        if reduceMotion { page = index }
        else { withAnimation(.easeInOut(duration: 0.25)) { page = index } }
    }
}
