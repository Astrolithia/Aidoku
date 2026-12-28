import AidokuMacRunner
import SwiftUI

struct CommunitySourceHomeView: View {
    private typealias HomeLink = AidokuMacRunner.HomeComponent.Value.Link

    private struct Shelf {
        let title: String?
        let subtitle: String?
        let links: [HomeLink]
        let listing: AidokuMacRunner.Listing?
        let bannerAspect: CGFloat?
        let bannerAutoScroll: TimeInterval?
        var featured: [AidokuMacRunner.Manga]? = nil
        var autoScrollInterval: TimeInterval? = nil

        init?(_ component: AidokuMacRunner.HomeComponent) {
            title = component.title
            subtitle = component.subtitle
            switch component.value {
            case .imageScroller(let images, let interval, let width, let height):
                links = images
                listing = nil
                bannerAutoScroll = interval
                if let width, let height, width > 0, height > 0 {
                    bannerAspect = min(max(CGFloat(width) / CGFloat(height), 1.5), 2.35)
                } else {
                    bannerAspect = 1.95
                }
            case .bigScroller(let entries, let interval):
                links = []
                featured = entries
                autoScrollInterval = interval
                listing = nil
                bannerAspect = nil
                bannerAutoScroll = nil
            case .scroller(let entries, let destination), .mangaList(_, _, let entries, let destination):
                links = entries
                listing = destination
                bannerAspect = nil
                bannerAutoScroll = nil
            case .mangaChapterList(_, let entries, let destination):
                links = entries.map { item in
                    var link = item.manga.intoLink()
                    link.subtitle = item.chapter.communityDisplayTitle
                    return link
                }
                listing = destination
                bannerAspect = nil
                bannerAutoScroll = nil
            case .links(let entries):
                links = entries
                listing = nil
                bannerAspect = nil
                bannerAutoScroll = nil
            case .filters:
                return nil
            }
            guard !links.isEmpty || featured?.isEmpty == false else { return nil }
        }
    }

    let sourceID: String
    let home: AidokuMacRunner.Home
    var isEnabled = true
    let onManga: (AidokuMacRunner.Manga) -> Void
    let onListing: (AidokuMacRunner.Listing) -> Void

    @Environment(\.colorScheme) private var colorScheme
    @EnvironmentObject private var library: CommunityLibrary

    var body: some View {
        let shelves = home.components.compactMap { Shelf($0) }
        if shelves.isEmpty {
            ContentUnavailableView("图源没有返回首页内容", systemImage: "books.vertical")
                .frame(maxWidth: .infinity, maxHeight: .infinity)
        } else {
            ScrollView(.vertical) {
                LazyVStack(alignment: .leading, spacing: 28) {
                    ForEach(shelves.indices, id: \.self) { index in
                        shelf(shelves[index])
                    }
                }
                .padding(.top, 8)
                .padding(.bottom, 34)
            }
        }
    }

    private func shelf(_ shelf: Shelf) -> some View {
        VStack(alignment: .leading, spacing: 12) {
            if let title = shelf.title, !title.isEmpty {
                HStack(alignment: .firstTextBaseline) {
                    VStack(alignment: .leading, spacing: 3) {
                        Text(title)
                            .font(.title3.weight(.bold))
                            .accessibilityAddTraits(.isHeader)
                        if let subtitle = shelf.subtitle, !subtitle.isEmpty {
                            Text(subtitle).font(.caption).foregroundStyle(.secondary)
                        }
                    }
                    Spacer()
                    if let listing = shelf.listing {
                        Button {
                            onListing(listing)
                        } label: {
                            HStack(spacing: 4) {
                                Text("查看全部")
                                Image(systemName: "chevron.right")
                                    .font(.caption2.weight(.bold))
                            }
                            .font(.caption.weight(.semibold))
                        }
                        .buttonStyle(.glass)
                        .buttonBorderShape(.capsule)
                        .controlSize(.small)
                        .help("查看全部 · \(title)")
                    }
                }
                .padding(.horizontal, 28)
            }

            if let entries = shelf.featured {
                CommunityHomeBigScroller(sourceID: sourceID, entries: entries, autoScrollInterval: shelf.autoScrollInterval,
                                         isEnabled: isEnabled, onManga: onManga)
                    .padding(.horizontal, 28)
            } else if let bannerAspect = shelf.bannerAspect {
                MacHomeBannerCarousel(
                    links: shelf.links,
                    bannerAspect: bannerAspect,
                    autoScrollInterval: shelf.bannerAutoScroll,
                    isEnabled: isEnabled,
                    onOpen: openLink
                )
            } else {
                ScrollView(.horizontal) {
                    LazyHStack(alignment: .top, spacing: 20) {
                        ForEach(shelf.links.indices, id: \.self) { index in
                            homeShelfTile(shelf.links[index])
                        }
                    }
                    .padding(.horizontal, 28)
                    .padding(.vertical, 6)
                }
                .scrollIndicators(.hidden)
            }
        }
    }

    @ViewBuilder
    private func homeShelfTile(_ link: HomeLink) -> some View {
        let id = workID(for: link)
        let inLib = id.map { library.contains($0) } ?? false
        let tone = ShioriMacPalette.SourceTone.forSource(id: sourceID, name: sourceID)
        let subtitle = (link.subtitle?.isEmpty == false) ? link.subtitle! : "推荐"

        switch link.value {
        case .manga(let manga):
            MacHomePosterTile(
                title: link.title,
                tagText: subtitle,
                tagTone: tone,
                cover: link.imageUrl,
                workID: id,
                fallbackCover: fallbackCover(for: link),
                inLibrary: inLib
            ) { onManga(manga) }
        case .listing(let listing):
            MacHomePosterTile(
                title: link.title,
                tagText: subtitle,
                tagTone: tone,
                cover: link.imageUrl,
                workID: id,
                fallbackCover: fallbackCover(for: link),
                inLibrary: inLib
            ) { onListing(listing) }
        case .url(let address):
            if let url = webURL(address) {
                Link(destination: url) {
                    ShioriMacPosterCard(
                        title: link.title,
                        tagText: subtitle,
                        tagTone: tone,
                        artwork: {
                            CommunityMangaCover(cover: link.imageUrl, cornerRadius: 0, workID: id, fallbackCover: fallbackCover(for: link))
                        },
                        topTrailingBadges: { EmptyView() },
                        footerAccessory: {
                            ShioriMacActionCircle(systemImage: "arrow.up.right", fontSize: 9, isHovered: false)
                        }
                    )
                    .frame(width: 216)
                }
                .buttonStyle(.plain)
                .help(link.title)
            }
        case nil:
            ShioriMacPosterCard(
                title: link.title,
                tagText: subtitle,
                tagTone: tone,
                artwork: {
                    CommunityMangaCover(cover: link.imageUrl, cornerRadius: 0, workID: id, fallbackCover: fallbackCover(for: link))
                },
                topTrailingBadges: { EmptyView() },
                footerAccessory: { EmptyView() }
            )
            .frame(width: 216)
        }
    }

    private func openLink(_ link: HomeLink) {
        switch link.value {
        case .manga(let manga):
            onManga(manga)
        case .listing(let listing):
            onListing(listing)
        case .url(let address):
            if let url = webURL(address) { NSWorkspace.shared.open(url) }
        case nil:
            break
        }
    }

    private func workID(for link: HomeLink) -> CommunityLibraryEntry.ID? {
        guard case .manga(let manga) = link.value, !manga.key.isEmpty else { return nil }
        return .init(sourceID: sourceID, mangaKey: manga.key)
    }

    private func fallbackCover(for link: HomeLink) -> String? {
        guard case .manga(let manga) = link.value else { return nil }
        return CommunityWenkuCover.canonical(sourceID: sourceID, mangaKey: manga.key)?.absoluteString
    }

    private func webURL(_ address: String?) -> URL? {
        guard let address, let url = URL(string: address), url.host != nil,
              let scheme = url.scheme?.lowercased(), scheme == "http" || scheme == "https" else { return nil }
        return url
    }
}

private struct MacHomePosterTile: View {
    let title: String
    let tagText: String
    let tagTone: ShioriMacPalette.SourceTone
    let cover: String?
    let workID: CommunityLibraryEntry.ID?
    let fallbackCover: String?
    let inLibrary: Bool
    let action: () -> Void

    @State private var isHovered = false

    var body: some View {
        Button(action: action) {
            ShioriMacPosterCard(
                title: title,
                tagText: tagText,
                tagTone: tagTone,
                isHovered: isHovered,
                artwork: {
                    CommunityMangaCover(cover: cover, cornerRadius: 0, workID: workID, fallbackCover: fallbackCover)
                },
                topTrailingBadges: {
                    if inLibrary {
                        ShioriMacCornerBadge(text: "已在书库", style: .crimson)
                    }
                },
                footerAccessory: {
                    ShioriMacActionCircle(systemImage: "chevron.right", fontSize: 9.5, isHovered: isHovered)
                }
            )
            .frame(width: 216)
        }
        .buttonStyle(.plain)
        .onHover { isHovered = $0 }
        .accessibilityLabel(inLibrary ? "\(title)，已在书库" : title)
        .help(title)
    }
}

/// Mac desktop adaptation of iPad's `MobileBannerLayout`: sizes banners proportionally to available
/// window width (showing 3 cinema-scale banners on wide screens, 2 on standard windows) instead of tiny strips.
private struct MacBannerLayout {
    static let spacing: CGFloat = 18
    static let margin: CGFloat = 28
    static let maxImageHeight: CGFloat = 240

    let cardWidth: CGFloat
    let imageHeight: CGFloat
    let positions: Int
    let visibleCount: Int

    init(width: CGFloat, aspect: CGFloat, count: Int) {
        let available = max(0, width - Self.margin * 2)
        let maxWidth = Self.maxImageHeight * aspect
        let ideal = min(460, maxWidth)
        let columns = max(1, Int(((available + Self.spacing) / (ideal + Self.spacing)).rounded()))
        let visible = max(1, min(count, columns))
        let gaps = CGFloat(visible - 1) * Self.spacing
        cardWidth = min(maxWidth, max(240, (available - gaps) / CGFloat(visible)))
        imageHeight = (cardWidth / aspect).rounded()
        visibleCount = visible
        positions = max(0, count - visible + 1)
    }
}

private struct MacHomeBannerCarousel: View {
    typealias HomeLink = AidokuMacRunner.HomeComponent.Value.Link

    let links: [HomeLink]
    let bannerAspect: CGFloat
    let autoScrollInterval: TimeInterval?
    let isEnabled: Bool
    let onOpen: (HomeLink) -> Void

    @Environment(\.colorScheme) private var colorScheme
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var currentPage: Int? = 0
    @State private var isUserScrolling = false
    @State private var containerWidth: CGFloat = 1200

    var body: some View {
        let layout = MacBannerLayout(width: containerWidth, aspect: bannerAspect, count: links.count)
        let activeIndex = min(max(currentPage ?? 0, 0), max(0, layout.positions - 1))
        let crimson = ShioriMacPalette.crimson(for: colorScheme)

        VStack(spacing: 12) {
            if layout.positions <= 1 {
                HStack(spacing: MacBannerLayout.spacing) {
                    ForEach(links.indices, id: \.self) { index in
                        MacBannerCard(
                            link: links[index],
                            width: layout.cardWidth,
                            height: layout.imageHeight
                        ) { onOpen(links[index]) }
                    }
                }
                .padding(.horizontal, MacBannerLayout.margin)
                .padding(.vertical, 4)
                .frame(maxWidth: .infinity, alignment: links.count < layout.visibleCount ? .center : .leading)
            } else {
                ScrollView(.horizontal, showsIndicators: false) {
                    LazyHStack(spacing: MacBannerLayout.spacing) {
                        ForEach(links.indices, id: \.self) { index in
                            MacBannerCard(
                                link: links[index],
                                width: layout.cardWidth,
                                height: layout.imageHeight
                            ) { onOpen(links[index]) }
                            .id(index)
                        }
                    }
                    .scrollTargetLayout()
                    .padding(.vertical, 4)
                }
                .contentMargins(.horizontal, MacBannerLayout.margin, for: .scrollContent)
                .scrollTargetBehavior(.viewAligned)
                .scrollPosition(id: $currentPage, anchor: .leading)
                .onScrollPhaseChange { _, phase in
                    isUserScrolling = phase.isScrolling
                }

                HStack(spacing: 8) {
                    Button {
                        withAnimation(.snappy(duration: 0.25)) {
                            currentPage = (activeIndex - 1 + layout.positions) % layout.positions
                        }
                    } label: {
                        Image(systemName: "chevron.left")
                            .font(.caption2.weight(.bold))
                    }
                    .buttonStyle(.glass)
                    .buttonBorderShape(.circle)
                    .controlSize(.small)
                    .help("上一张横幅")

                    HStack(spacing: 6) {
                        ForEach(0..<layout.positions, id: \.self) { index in
                            let selected = index == activeIndex
                            Button {
                                withAnimation(.snappy(duration: 0.25)) {
                                    currentPage = index
                                }
                            } label: {
                                Capsule()
                                    .fill(selected ? crimson : Color.primary.opacity(0.22))
                                    .frame(width: selected ? 18 : 6, height: 6)
                            }
                            .buttonStyle(.plain)
                        }
                    }
                    .padding(.horizontal, 4)

                    Button {
                        withAnimation(.snappy(duration: 0.25)) {
                            currentPage = (activeIndex + 1) % layout.positions
                        }
                    } label: {
                        Image(systemName: "chevron.right")
                            .font(.caption2.weight(.bold))
                    }
                    .buttonStyle(.glass)
                    .buttonBorderShape(.circle)
                    .controlSize(.small)
                    .help("下一张横幅")
                }
            }
        }
        .onGeometryChange(for: CGFloat.self) { proxy in
            proxy.size.width
        } action: { newWidth in
            if newWidth > 0 { containerWidth = newWidth }
        }
        .onChange(of: layout.positions) { _, positions in
            if positions <= 1 { isUserScrolling = false }
            if let currentPage, currentPage >= positions {
                self.currentPage = max(0, positions - 1)
            }
        }
        .task(id: "\(isEnabled)-\(activeIndex)-\(layout.positions)-\(isUserScrolling)") {
            guard isEnabled, !reduceMotion, !isUserScrolling, layout.positions > 1,
                  let raw = autoScrollInterval, raw.isFinite, raw > 0 else { return }
            let delay = min(max(raw, 4.0), 60)
            do { try await Task.sleep(for: .seconds(delay)) } catch { return }
            guard !Task.isCancelled, !isUserScrolling else { return }
            withAnimation(.snappy(duration: 0.3)) {
                currentPage = (activeIndex + 1) % layout.positions
            }
        }
    }
}

private struct MacBannerCard: View {
    let link: AidokuMacRunner.HomeComponent.Value.Link
    let width: CGFloat
    let height: CGFloat
    let action: () -> Void

    @Environment(\.colorScheme) private var colorScheme
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var isHovered = false

    private var imageURL: URL? {
        guard let address = link.imageUrl, let url = URL(string: address), url.host != nil,
              let scheme = url.scheme?.lowercased(), scheme == "http" || scheme == "https" else { return nil }
        return url
    }

    var body: some View {
        let shape = RoundedRectangle(cornerRadius: 14, style: .continuous)
        let crimson = ShioriMacPalette.crimson(for: colorScheme)
        Button(action: action) {
            shape
                .fill(ShioriMacPalette.cardSurface(for: colorScheme))
                .overlay {
                    AsyncImage(url: imageURL) { phase in
                        if case .success(let image) = phase {
                            image
                                .resizable()
                                .scaledToFill()
                                .frame(width: width, height: height)
                        } else if case .empty = phase, imageURL != nil {
                            ProgressView().controlSize(.small)
                        } else {
                            Label(link.title.isEmpty ? "推荐" : link.title, systemImage: "photo")
                                .font(.callout)
                                .foregroundStyle(.secondary)
                                .lineLimit(2)
                                .padding(12)
                        }
                    }
                }
                .frame(width: width, height: height)
                .clipShape(shape)
                .overlay {
                    shape.strokeBorder(
                        isHovered ? crimson.opacity(0.36) : ShioriMacPalette.cardBorder(for: colorScheme),
                        lineWidth: 0.75
                    )
                }
                .shadow(
                    color: .black.opacity(isHovered ? (colorScheme == .dark ? 0.48 : 0.16) : (colorScheme == .dark ? 0.28 : 0.08)),
                    radius: isHovered ? 14 : 7,
                    y: isHovered ? 6 : 3
                )
                .offset(y: isHovered && !reduceMotion ? -2 : 0)
                .animation(reduceMotion ? nil : .easeOut(duration: 0.18), value: isHovered)
                .contentShape(shape)
        }
        .buttonStyle(.plain)
        .onHover { isHovered = $0 }
        .help(link.title.isEmpty ? "推荐横幅" : link.title)
        .accessibilityLabel(link.title.isEmpty ? "推荐横幅" : link.title)
    }
}
