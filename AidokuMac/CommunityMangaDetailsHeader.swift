import AidokuRunner
import SwiftUI

struct CommunityMangaDetailsHeader: View {
    let manga: AidokuRunner.Manga
    let sourceName: String
    var actionForTag: (String) -> (() -> Void)? = { _ in nil }
    var actionForCredit: (CommunityMangaCreditRole, String) -> (() -> Void)? = { _, _ in nil }

    @State private var showsFullSynopsis = false

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            HStack(alignment: .top, spacing: 16) {
                CommunityMangaCover(cover: manga.cover)
                    .frame(width: 108, height: 162)
                    .accessibilityHidden(true)

                VStack(alignment: .leading, spacing: 8) {
                    Text(manga.title)
                        .font(.title2.weight(.semibold))
                        .textSelection(.enabled)
                        .fixedSize(horizontal: false, vertical: true)

                    let authors = CommunityMangaTags.displayNames(manga.authors)
                    let artists = CommunityMangaTags.displayNames(manga.artists)
                    if !authors.isEmpty { credits(authors, role: .author) }
                    if !artists.isEmpty, artists != authors { credits(artists, role: .artist) }

                    HStack(spacing: 10) {
                        Label(sourceName, systemImage: "globe")
                        if let publicationStatus {
                            Text(publicationStatus)
                                .padding(.horizontal, 7)
                                .padding(.vertical, 3)
                                .background(.quaternary, in: Capsule())
                        }
                    }
                    .font(.caption)
                    .foregroundStyle(.secondary)
                }
                .frame(maxWidth: .infinity, alignment: .leading)
            }

            let tags = CommunityMangaTags.displayNames(manga.tags)
            if !tags.isEmpty {
                VStack(alignment: .leading, spacing: 5) {
                    Text("标签").font(.headline).accessibilityAddTraits(.isHeader)
                    TagFlowLayout {
                        ForEach(tags, id: \.self) { tag in
                            if let action = actionForTag(tag) {
                                Button(action: action) { tagPill(tag, linksToSource: true) }
                                    .buttonStyle(.plain)
                                    .accessibilityHint("浏览此图源的同类作品")
                                    .help("在\(sourceName)浏览「\(tag)」")
                            } else {
                                tagPill(tag, linksToSource: false).help(tag)
                            }
                        }
                    }
                }
            }

            if let synopsis {
                VStack(alignment: .leading, spacing: 5) {
                    Text("简介").font(.headline)
                    Text(synopsis)
                        .lineLimit(showsFullSynopsis ? nil : 3)
                        .foregroundStyle(.secondary)
                        .textSelection(.enabled)
                        .fixedSize(horizontal: false, vertical: true)

                    if synopsis.count > 90 || synopsis.contains("\n") {
                        Button(showsFullSynopsis ? "收起简介" : "展开简介") {
                            showsFullSynopsis.toggle()
                        }
                        .buttonStyle(.link)
                    }
                }
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(.vertical, 8)
    }

    private func tagPill(_ tag: String, linksToSource: Bool) -> some View {
        HStack(spacing: 4) {
            Text(tag).lineLimit(2)
            if linksToSource {
                Image(systemName: "chevron.forward")
                    .font(.caption2.weight(.semibold))
                    .accessibilityHidden(true)
            }
        }
        .font(.caption.weight(.semibold))
        .foregroundStyle(.tint)
        .padding(.horizontal, 8)
        .padding(.vertical, 4)
        .background(.quaternary, in: Capsule())
        .contentShape(Capsule())
    }

    private func credits(_ names: [String], role: CommunityMangaCreditRole) -> some View {
        HStack(alignment: .top, spacing: 2) {
            Text("\(role.title)：").foregroundStyle(.secondary)
            TagFlowLayout {
                ForEach(names.indices, id: \.self) { index in
                    let name = names[index]
                    HStack(spacing: 0) {
                        if let action = actionForCredit(role, name) {
                            Button(action: action) {
                                Text(name).foregroundStyle(.tint).lineLimit(1)
                            }
                            .buttonStyle(.plain)
                            .accessibilityHint("浏览此图源的\(role.title)作品")
                            .help("在\(sourceName)浏览「\(name)」的作品")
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
        .font(.subheadline)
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
