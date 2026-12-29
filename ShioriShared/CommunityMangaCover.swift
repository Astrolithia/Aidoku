import CoreGraphics
import SwiftUI

struct CommunityMangaCover: View {
    let cover: String?
    var cornerRadius: CGFloat = 8
    var placeholderFont: Font = .largeTitle
    var workID: CommunityLibraryEntry.ID? = nil
    var fallbackCover: String? = nil
    var retryRevision = 0
    @EnvironmentObject private var coverOverrides: CommunityCoverOverrides

    var body: some View {
        CommunityCoverFrame(cornerRadius: cornerRadius) {
            if !coverURLs.isEmpty {
                CommunityCachedCover(urls: coverURLs, placeholderFont: placeholderFont, retryRevision: retryRevision)
                    .id(coverURLs)
            } else {
                CommunityCoverPlaceholder(font: placeholderFont)
            }
        }
    }

    private var coverURLs: [URL] {
        // A broken custom file must not silently become a different, remote cover.
        if let custom = workID.flatMap({ coverOverrides.customURL(for: $0) }) { return [custom] }
        var seen = Set<URL>()
        return [cover, fallbackCover].compactMap(CommunityImageURL.coverAddress).filter { seen.insert($0).inserted }
    }
}

/// Visible rows take priority over the post-sync queue. History holds a snapshot,
/// so use the live library as fallback.
struct CommunityLibraryCover: View {
    let entry: CommunityLibraryEntry
    var isHistory = false
    var cornerRadius: CGFloat = 8
    var placeholderFont: Font = .largeTitle
    @EnvironmentObject private var library: CommunityLibrary
    @EnvironmentObject private var overrides: CommunityCoverOverrides
    @Environment(\.scenePhase) private var phase
    @State private var row = UUID()

    private struct Request: Equatable {
        let id: CommunityLibraryEntry.ID
        let revision: Int
    }

    var body: some View {
        let saved = isHistory ? library.entries.first { $0.id == entry.id } : entry
        let cover = saved?.cover
        let wenkuFallback = CommunityWenkuCover.canonical(sourceID: entry.sourceID, mangaKey: entry.mangaKey)?.absoluteString
        let fallbackCover = (isHistory ? entry.cover : nil) ?? wenkuFallback
        let missing = phase == .active && saved != nil && CommunityImageURL.coverAddress(cover) == nil
            && CommunityImageURL.coverAddress(entry.cover) == nil && overrides.customURL(for: entry.id) == nil
        let revision = library.coverRefreshRevision
        let request = missing ? Request(id: entry.id, revision: revision) : nil
        CommunityMangaCover(cover: cover, cornerRadius: cornerRadius, placeholderFont: placeholderFont,
                            workID: entry.id, fallbackCover: fallbackCover, retryRevision: revision)
            .task(id: request) {
                library.coverRepairs.withdraw(row)
                guard let request else { return }
                // Do not queue every book during a fast scroll.
                do { try await Task.sleep(for: .milliseconds(180)) } catch { return }
                guard !Task.isCancelled else { return }
                library.coverRepairs.request(request.id, row: row, library: library, overrides: overrides)
            }
            .onDisappear { library.coverRepairs.withdraw(row) }
    }
}

struct CommunityCoverFrame<Artwork: View>: View {
    var cornerRadius: CGFloat = 8
    @ViewBuilder let artwork: () -> Artwork

    var body: some View {
        let shape = RoundedRectangle(cornerRadius: cornerRadius)
        shape
            .fill(.quaternary)
            .aspectRatio(2.0 / 3.0, contentMode: .fit)
            .overlay { artwork() }
            .clipShape(shape)
    }
}

private struct CommunityCachedCover: View {
    let urls: [URL]
    let placeholderFont: Font
    let retryRevision: Int

    @State private var image: CGImage?
    @State private var failed = false

    var body: some View {
        let loader = CommunityCoverImages.shared
        Group {
            // Read the shared cache synchronously when a list recreates this view.
            if let image = image ?? urls.lazy.compactMap({ loader.cached($0) }).first {
                GeometryReader { proxy in
                    Image(decorative: image, scale: 1).resizable().scaledToFill()
                        .frame(width: proxy.size.width, height: proxy.size.height)
                }
            } else if failed {
                CommunityCoverPlaceholder(font: placeholderFont)
            } else {
                ProgressView().controlSize(.small)
            }
        }
        .task(id: retryRevision) {
            guard image == nil else { return }
            failed = false
            if let cached = urls.lazy.compactMap({ loader.cached($0) }).first {
                image = cached
                return
            }
            for url in urls {
                let loaded = await loader.load(url)
                guard !Task.isCancelled else { return }
                if let loaded { image = loaded; return }
            }
            failed = true
        }
    }
}

struct CommunityCoverPlaceholder: View {
    let font: Font

    var body: some View {
        Image(systemName: "book.closed")
            .font(font)
            .foregroundStyle(.secondary)
    }
}

/// A fixed portrait slot keeps dense lists aligned while covers are loading or missing.
struct CommunityMangaThumbnail: View {
    let cover: String?

    var body: some View {
        CommunityMangaCover(cover: cover, cornerRadius: 5, placeholderFont: .callout)
            .frame(width: 40, height: 60)
            .accessibilityHidden(true)
    }
}
