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
        var featured: [AidokuMacRunner.Manga]? = nil
        var autoScrollInterval: TimeInterval? = nil

        init?(_ component: AidokuMacRunner.HomeComponent) {
            title = component.title
            subtitle = component.subtitle
            switch component.value {
            case .imageScroller(let images, _, let width, let height):
                links = images
                listing = nil
                if let width, let height, width > 0, height > 0 {
                    bannerAspect = min(max(CGFloat(width) / CGFloat(height), 1.4), 3.0)
                } else {
                    bannerAspect = 2.0
                }
            case .bigScroller(let entries, let interval):
                links = []
                featured = entries
                autoScrollInterval = interval
                listing = nil
                bannerAspect = nil
            case .scroller(let entries, let destination), .mangaList(_, _, let entries, let destination):
                links = entries
                listing = destination
                bannerAspect = nil
            case .mangaChapterList(_, let entries, let destination):
                links = entries.map { item in
                    var link = item.manga.intoLink()
                    link.subtitle = item.chapter.communityDisplayTitle
                    return link
                }
                listing = destination
                bannerAspect = nil
            case .links(let entries):
                links = entries
                listing = nil
                bannerAspect = nil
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

    var body: some View {
        let shelves = home.components.compactMap { Shelf($0) }
        if shelves.isEmpty {
            ContentUnavailableView("图源没有返回首页内容", systemImage: "books.vertical")
                .frame(maxWidth: .infinity, maxHeight: .infinity)
        } else {
            ScrollView(.vertical) {
                LazyVStack(alignment: .leading, spacing: 26) {
                    ForEach(shelves.indices, id: \.self) { index in
                        shelf(shelves[index])
                    }
                }
                .padding(.horizontal, 28)
                .padding(.top, 8)
                .padding(.bottom, 32)
            }
        }
    }

    private func shelf(_ shelf: Shelf) -> some View {
        VStack(alignment: .leading, spacing: 8) {
            if let title = shelf.title, !title.isEmpty {
                HStack {
                    VStack(alignment: .leading, spacing: 3) {
                        Text(title).font(.headline).accessibilityAddTraits(.isHeader)
                        if let subtitle = shelf.subtitle, !subtitle.isEmpty {
                            Text(subtitle).font(.caption).foregroundStyle(.secondary)
                        }
                    }
                    Spacer()
                    if let listing = shelf.listing {
                        Button("查看全部", systemImage: "chevron.right") { onListing(listing) }
                            .labelStyle(.iconOnly)
                            .buttonStyle(.glass)
                            .buttonBorderShape(.circle)
                            .controlSize(.small)
                            .help("查看全部 · \(title)")
                    }
                }
            }
            if let entries = shelf.featured {
                CommunityHomeBigScroller(sourceID: sourceID, entries: entries, autoScrollInterval: shelf.autoScrollInterval,
                                         isEnabled: isEnabled, onManga: onManga)
            } else {
                ScrollView(.horizontal) {
                    LazyHStack(alignment: .top, spacing: 18) {
                        ForEach(shelf.links.indices, id: \.self) { index in
                            let link = shelf.links[index]
                            homeTile(link, bannerAspect: shelf.bannerAspect)
                        }
                    }
                    .padding(.vertical, 4)
                }
                .scrollIndicators(.hidden)
            }
        }
    }

    @ViewBuilder
    private func homeTile(_ link: HomeLink, bannerAspect: CGFloat?) -> some View {
        switch link.value {
        case .manga(let manga):
            Button { onManga(manga) } label: { tileContent(link, bannerAspect: bannerAspect) }
                .buttonStyle(.plain)
                .accessibilityLabel(accessibilityTitle(link))
        case .listing(let listing):
            Button { onListing(listing) } label: { tileContent(link, bannerAspect: bannerAspect) }
                .buttonStyle(.plain)
                .accessibilityLabel(accessibilityTitle(link))
        case .url(let address):
            if let url = webURL(address) {
                Link(destination: url) { tileContent(link, bannerAspect: bannerAspect) }
                    .buttonStyle(.plain)
                    .accessibilityLabel(accessibilityTitle(link))
            } else {
                tileContent(link, bannerAspect: bannerAspect)
            }
        case nil:
            tileContent(link, bannerAspect: bannerAspect)
        }
    }

    @ViewBuilder
    private func tileContent(_ link: HomeLink, bannerAspect: CGFloat?) -> some View {
        if let bannerAspect {
            banner(link, width: 104 * bannerAspect)
                .contentShape(Rectangle())
        } else {
            let tone = ShioriMacPalette.SourceTone.forSource(id: sourceID, name: sourceID)
            let subtitle = (link.subtitle?.isEmpty == false) ? link.subtitle! : "推荐"
            ShioriMacPosterCard(
                title: link.title,
                tagText: subtitle,
                tagTone: tone,
                artwork: {
                    CommunityMangaCover(cover: link.imageUrl, cornerRadius: 0, workID: workID(for: link), fallbackCover: fallbackCover(for: link))
                },
                topTrailingBadges: { EmptyView() },
                footerAccessory: {
                    ShioriMacActionCircle(systemImage: "chevron.right", fontSize: 9, isHovered: false)
                }
            )
            .frame(width: 184)
            .help(link.title)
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

    private func banner(_ link: HomeLink, width: CGFloat) -> some View {
        let shape = RoundedRectangle(cornerRadius: 7)
        return shape
            .fill(.quaternary)
            .overlay {
                AsyncImage(url: webURL(link.imageUrl)) { phase in
                    if case .success(let image) = phase {
                        image.resizable().scaledToFill().frame(width: width, height: 104)
                    } else if case .empty = phase, webURL(link.imageUrl) != nil {
                        ProgressView().controlSize(.small)
                    } else {
                        Label(link.title.isEmpty ? "推荐" : link.title, systemImage: "photo")
                            .font(.caption)
                            .foregroundStyle(.secondary)
                            .lineLimit(2)
                            .padding(8)
                    }
                }
            }
            .frame(width: width, height: 104)
            .clipShape(shape)
            .help(accessibilityTitle(link))
    }

    private func accessibilityTitle(_ link: HomeLink) -> String {
        link.title.isEmpty ? "推荐横幅" : link.title
    }

    private func webURL(_ address: String?) -> URL? {
        guard let address, let url = URL(string: address), url.host != nil,
              let scheme = url.scheme?.lowercased(), ["https", "http"].contains(scheme) else { return nil }
        return url
    }
}
