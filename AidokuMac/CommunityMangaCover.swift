import SwiftUI

struct CommunityMangaCover: View {
    let cover: String?
    var cornerRadius: CGFloat = 8
    var placeholderFont: Font = .largeTitle

    private var shape: RoundedRectangle { RoundedRectangle(cornerRadius: cornerRadius) }

    var body: some View {
        shape
            .fill(.quaternary)
            .aspectRatio(2.0 / 3.0, contentMode: .fit)
            .overlay {
                if let coverURL {
                    AsyncImage(url: coverURL) { phase in
                        switch phase {
                        case .empty:
                            ProgressView().controlSize(.small)
                        case .success(let image):
                            GeometryReader { proxy in
                                image.resizable().scaledToFill()
                                    .frame(width: proxy.size.width, height: proxy.size.height)
                            }
                        case .failure:
                            placeholder
                        @unknown default:
                            placeholder
                        }
                    }
                } else {
                    placeholder
                }
            }
            .clipShape(shape)
    }

    private var coverURL: URL? {
        guard let cover, let url = URL(string: cover),
              let scheme = url.scheme?.lowercased(), ["https", "http"].contains(scheme),
              url.host != nil else { return nil }
        return CommunityImageURL.upgradeKnownHTTPHost(url)
    }

    private var placeholder: some View {
        Image(systemName: "book.closed")
            .font(placeholderFont)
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
