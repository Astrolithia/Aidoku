import SwiftUI

struct CommunityMangaCover: View {
    let cover: String?

    private let shape = RoundedRectangle(cornerRadius: 8)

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
            .font(.largeTitle)
            .foregroundStyle(.secondary)
    }
}
