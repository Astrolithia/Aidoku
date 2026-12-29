import AidokuMacRunner
import AppKit
import SwiftUI

struct CommunityMangaDetailsHeader<PrimaryActions: View>: View {
    enum LayoutStyle {
        case compact
        case editorialSidebar
    }

    let manga: AidokuMacRunner.Manga
    let sourceID: String
    let sourceName: String
    var layoutStyle: LayoutStyle = .compact
    var actionForTitle: (String) -> (() -> Void)? = { _ in nil }
    var actionForTag: (String) -> (() -> Void)? = { _ in nil }
    var actionForCredit: (CommunityMangaCreditRole, String) -> (() -> Void)? = { _, _ in nil }
    var actionForAuthorInSource: (String) -> (() -> Void)? = { _ in nil }
    var coverWorkID: CommunityLibraryEntry.ID? = nil
    var coverFallback: String? = nil
    var onOpenCover: (() -> Void)? = nil
    @ViewBuilder let primaryActions: () -> PrimaryActions

    @Environment(\.colorScheme) private var colorScheme
    @Environment(\.colorSchemeContrast) private var colorSchemeContrast
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.accessibilityReduceTransparency) private var reduceTransparency
    @State private var showsFullSynopsis = false
    @State private var isCoverHovered = false

    var body: some View {
        let tone = ShioriMacPalette.SourceTone.forSource(id: sourceID, name: sourceName)
        VStack(alignment: .leading, spacing: layoutStyle == .editorialSidebar ? 18 : 16) {
            if layoutStyle == .editorialSidebar {
                editorialTopBlock(tone: tone)
            } else {
                compactTopBlock(tone: tone)
            }

            primaryActions()

            if let synopsis {
                VStack(alignment: .leading, spacing: 8) {
                    Text("简介")
                        .font(.system(size: 13.5, weight: .semibold))
                        .foregroundStyle(.primary)
                        .accessibilityAddTraits(.isHeader)
                    Text(synopsis)
                        .font(ShioriMacGlass.controlFont(weight: .regular))
                        .lineSpacing(4)
                        .lineLimit(showsFullSynopsis ? nil : (layoutStyle == .editorialSidebar ? 5 : 3))
                        .foregroundStyle(.secondary)
                        .textSelection(.enabled)
                        .fixedSize(horizontal: false, vertical: true)

                    if synopsis.count > 90 || synopsis.contains("\n") {
                        Button {
                            withAnimation(reduceMotion ? nil : .snappy(duration: 0.2)) {
                                showsFullSynopsis.toggle()
                            }
                        } label: {
                            Label(
                                showsFullSynopsis ? "收起简介" : "展开简介",
                                systemImage: showsFullSynopsis ? "chevron.up" : "chevron.down"
                            )
                            .shioriMacGlassPill(.regular)
                        }
                        .buttonStyle(.plain)
                        .padding(.top, 2)
                    }
                }
            }

            let tags = CommunityMangaTags.displayNames(manga.tags)
            if !tags.isEmpty {
                VStack(alignment: .leading, spacing: 8) {
                    Text("标签")
                        .font(.system(size: 13.5, weight: .semibold))
                        .foregroundStyle(.primary)
                        .accessibilityAddTraits(.isHeader)
                    GlassEffectContainer(spacing: 6) {
                        TagFlowLayout {
                            ForEach(tags, id: \.self) { tag in
                                if let action = actionForTag(tag) {
                                    Button(action: action) {
                                        interactiveTagPill(tag)
                                    }
                                    .buttonStyle(.plain)
                                    .accessibilityHint("浏览此图源的同类作品")
                                    .help("在\(sourceName)浏览「\(tag)」")
                                } else {
                                    ShioriMacGlassTag(text: tag, size: .compact)
                                        .help(tag)
                                }
                            }
                        }
                    }
                }
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }

    private func editorialTopBlock(tone: ShioriMacPalette.SourceTone) -> some View {
        VStack(alignment: .leading, spacing: 16) {
            HStack {
                Spacer(minLength: 0)
                coverButton(width: 176, height: 264)
                Spacer(minLength: 0)
            }
            .padding(.top, 2)

            VStack(alignment: .leading, spacing: 10) {
                titleLabel
                creditsBlock
                sourceMetadataPills(tone: tone)
            }
        }
    }

    private func compactTopBlock(tone: ShioriMacPalette.SourceTone) -> some View {
        ComicWorkSummary(coverWidth: 124) {
            coverButton(width: 124, height: 186)
        } details: {
            titleLabel
            creditsBlock
            sourceMetadataPills(tone: tone)
        }
    }

    @ViewBuilder
    private func coverButton(width: CGFloat, height: CGFloat) -> some View {
        let styled = styledCoverArtwork(width: width, height: height)
        if let onOpenCover {
            Button(action: onOpenCover) {
                styled
            }
            .buttonStyle(.plain)
            .onHover { isCoverHovered = $0 }
            .help("查看封面大图")
            .accessibilityLabel("查看封面大图")
        } else {
            styled
        }
    }

    private func styledCoverArtwork(width: CGFloat, height: CGFloat) -> some View {
        let shape = RoundedRectangle(cornerRadius: 12, style: .continuous)
        let crimson = ShioriMacPalette.crimson(for: colorScheme, contrast: colorSchemeContrast)
        let border = ShioriMacPalette.cardBorder(for: colorScheme, contrast: colorSchemeContrast)
        return coverArtwork
            .frame(width: width, height: height)
            .overlay { ShioriBookSpineCrease() }
            .clipShape(shape)
            .overlay {
                shape.strokeBorder(
                    isCoverHovered
                        ? crimson.opacity(colorSchemeContrast == .increased ? 0.80 : 0.45)
                        : border,
                    lineWidth: isCoverHovered || colorSchemeContrast == .increased ? 1.25 : 0.75
                )
            }
            .shadow(
                color: .black.opacity(isCoverHovered ? (colorScheme == .dark ? 0.56 : 0.22) : (colorScheme == .dark ? 0.36 : 0.14)),
                radius: isCoverHovered ? 18 : 11,
                y: isCoverHovered ? 9 : 5
            )
            .offset(y: isCoverHovered && !reduceMotion ? -3 : 0)
            .animation(reduceMotion ? nil : .easeOut(duration: 0.18), value: isCoverHovered)
            .contentShape(shape)
    }

    private var coverArtwork: some View {
        CommunityMangaCover(
            cover: CommunityImageURL.coverAddress(manga.cover) == nil ? coverFallback : manga.cover,
            cornerRadius: 0,
            workID: coverWorkID ?? .init(sourceID: sourceID, mangaKey: manga.key)
        )
    }

    @ViewBuilder
    private var creditsBlock: some View {
        let authors = CommunityMangaTags.displayNames(manga.authors)
        let artists = CommunityMangaTags.displayNames(manga.artists)
        if !authors.isEmpty { credits(authors, role: .author) }
        if !artists.isEmpty, artists != authors { credits(artists, role: .artist) }
    }

    private func sourceMetadataPills(tone: ShioriMacPalette.SourceTone) -> some View {
        GlassEffectContainer(spacing: 8) {
            HStack(spacing: 8) {
                ShioriMacGlassTag(text: sourceName, systemImage: "globe", tone: tone, size: .compact)
                if let publicationStatus {
                    ShioriMacGlassTag(text: publicationStatus, size: .compact)
                }
            }
        }
    }

    @ViewBuilder
    private var titleLabel: some View {
        let displayTitle = CommunityMangaTitle.cleaned(manga.title, sourceID: sourceID)
        let title = Text(displayTitle)
            .font(.title2.weight(.bold))
            .fixedSize(horizontal: false, vertical: true)
        if let action = actionForTitle(displayTitle) {
            Button(action: action) {
                HStack(alignment: .firstTextBaseline, spacing: 6) {
                    title.multilineTextAlignment(.leading)
                    Image(systemName: "magnifyingglass")
                        .font(.caption.weight(.semibold))
                        .foregroundStyle(ShioriMacPalette.crimson(for: colorScheme, contrast: colorSchemeContrast))
                        .accessibilityHidden(true)
                }
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .accessibilityHint("跨图源搜索标题")
            .help("在所有已安装图源中搜索此标题")
            .contextMenu {
                Button("复制标题", systemImage: "doc.on.doc") {
                    let pasteboard = NSPasteboard.general
                    pasteboard.clearContents()
                    pasteboard.setString(displayTitle, forType: .string)
                }
            }
        } else {
            title.textSelection(.enabled)
        }
    }

    @ViewBuilder
    private func interactiveTagPill(_ tag: String) -> some View {
        let tintedFg = ShioriMacPalette.tintedCrimsonForeground(for: colorScheme, contrast: colorSchemeContrast)
        let prominentBg = ShioriMacPalette.prominentCrimson(for: colorScheme, contrast: colorSchemeContrast)
        let tintOpacity: Double = colorScheme == .dark ? 0.20 : 0.13
        let base = HStack(spacing: 4) {
            Text(tag)
                .font(ShioriMacGlass.tagFont)
                .lineLimit(2)
            Image(systemName: "chevron.forward")
                .font(.system(size: 9.5, weight: .bold))
                .accessibilityHidden(true)
        }
        .foregroundStyle(tintedFg)
        .padding(.horizontal, 10)
        .frame(minHeight: ShioriMacGlass.tagHeight)
        .contentShape(Capsule())

        if reduceTransparency {
            base
                .background(ShioriMacPalette.cardSurface(for: colorScheme), in: Capsule())
                .overlay {
                    Capsule().strokeBorder(
                        tintedFg.opacity(colorSchemeContrast == .increased ? 0.75 : 0.40),
                        lineWidth: colorSchemeContrast == .increased ? 1.25 : 0.75
                    )
                }
        } else {
            base
                .glassEffect(.regular.tint(prominentBg.opacity(tintOpacity)).interactive(), in: Capsule())
                .overlay {
                    if colorSchemeContrast == .increased {
                        Capsule().strokeBorder(
                            ShioriMacPalette.cardBorder(for: colorScheme, contrast: .increased),
                            lineWidth: 1
                        )
                    }
                }
        }
    }

    private func credits(_ names: [String], role: CommunityMangaCreditRole) -> some View {
        HStack(alignment: .top, spacing: 2) {
            Text("\(role.title)：").foregroundStyle(.secondary)
            TagFlowLayout {
                ForEach(names.indices, id: \.self) { index in
                    let name = names[index]
                    HStack(spacing: 0) {
                        if let action = actionForCredit(role, name) {
                            creditLink(name, role: role, action: action)
                        } else {
                            Text(name).foregroundStyle(.secondary).lineLimit(1)
                        }
                        if index < names.count - 1 {
                            Text("、").foregroundStyle(.secondary).accessibilityHidden(true)
                        }
                    }
                }
            }
        }
        .font(ShioriMacGlass.controlFont(weight: .regular))
    }

    @ViewBuilder
    private func creditLink(_ name: String, role: CommunityMangaCreditRole, action: @escaping () -> Void) -> some View {
        let scope = role == .author ? "所有已安装图源" : sourceName
        let link = Button(action: action) {
            Text(name)
                .underline()
                .foregroundStyle(ShioriMacPalette.crimson(for: colorScheme, contrast: colorSchemeContrast))
                .lineLimit(1)
                .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityHint(role == .author ? "跨图源搜索作者名" : "在此图源搜索作画名")
        .help("在\(scope)搜索「\(name)」")

        if role == .author, let sameSource = actionForAuthorInSource(name) {
            link.contextMenu {
                Button("只看此图源的作者作品", action: sameSource)
            }
        } else {
            link
        }
    }

    private var synopsis: String? {
        guard let value = manga.description?.trimmingCharacters(in: .whitespacesAndNewlines),
              !value.isEmpty else { return nil }
        return value
    }

    private var publicationStatus: String? {
        switch manga.status {
        case .ongoing: "连载中"
        case .completed: "已完结"
        case .cancelled: "已取消"
        case .hiatus: "休刊中"
        case .unknown: nil
        @unknown default: nil
        }
    }
}

extension CommunityMangaDetailsHeader where PrimaryActions == EmptyView {
    init(
        manga: AidokuMacRunner.Manga,
        sourceID: String,
        sourceName: String,
        layoutStyle: LayoutStyle = .compact,
        actionForTitle: @escaping (String) -> (() -> Void)? = { _ in nil },
        actionForTag: @escaping (String) -> (() -> Void)? = { _ in nil },
        actionForCredit: @escaping (CommunityMangaCreditRole, String) -> (() -> Void)? = { _, _ in nil },
        actionForAuthorInSource: @escaping (String) -> (() -> Void)? = { _ in nil },
        coverWorkID: CommunityLibraryEntry.ID? = nil,
        coverFallback: String? = nil,
        onOpenCover: (() -> Void)? = nil
    ) {
        self.init(
            manga: manga,
            sourceID: sourceID,
            sourceName: sourceName,
            layoutStyle: layoutStyle,
            actionForTitle: actionForTitle,
            actionForTag: actionForTag,
            actionForCredit: actionForCredit,
            actionForAuthorInSource: actionForAuthorInSource,
            coverWorkID: coverWorkID,
            coverFallback: coverFallback,
            onOpenCover: onOpenCover,
            primaryActions: { EmptyView() }
        )
    }
}

private struct TagFlowLayout: Layout {
    func sizeThatFits(proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) -> CGSize {
        layout(width: proposal.width, subviews: subviews).size
    }

    func placeSubviews(in bounds: CGRect, proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) {
        let layout = layout(width: bounds.width, subviews: subviews)
        for (subview, frame) in zip(subviews, layout.frames) {
            subview.place(at: CGPoint(x: bounds.minX + frame.minX, y: bounds.minY + frame.minY),
                          anchor: .topLeading, proposal: ProposedViewSize(frame.size))
        }
    }

    private func layout(width: CGFloat?, subviews: Subviews) -> CommunityMangaTagLayout {
        let limit = CommunityMangaTagLayout.widthLimit(width)
        let sizes = subviews.map { subview in
            let ideal = subview.sizeThatFits(.unspecified)
            guard let limit, ideal.width > limit else { return ideal }
            return subview.sizeThatFits(ProposedViewSize(width: limit, height: nil))
        }
        return CommunityMangaTagLayout(sizes: sizes, width: limit)
    }
}
