import AidokuMacRunner
import SwiftUI

struct CommunityWebtoonOpening {
    enum Location {
        case online([AidokuMacRunner.Page])
        case downloaded(folderID: UUID, folder: URL)
    }

    let chapterKey: String
    let location: Location
    let image: ReaderPlatformImage

    var ratio: CGFloat { image.size.height / image.size.width }
}

struct CommunityWebtoonHandoff {
    let opening: CommunityWebtoonOpening
    let offset: CGFloat
}

enum CommunityWebtoonPreview {
    case opening(CommunityWebtoonOpening)
    case openSeparately
}

/// A row in the same scroll document, not an overlay or a timer in front of the next chapter.
struct CommunityWebtoonChapterBridge: View {
    let currentTitle: String
    let nextTitle: String
    let width: CGFloat
    let height: CGFloat
    let viewportHeight: CGFloat
    let result: Result<CommunityWebtoonPreview, Error>?
    let opening: CommunityWebtoonOpening?
    let onRetry: () -> Void
    let onOpenSeparately: () -> Void

    var body: some View {
        VStack(spacing: 0) {
            VStack(spacing: 8) {
                chapterLabel("已阅：", title: currentTitle)
                chapterLabel("接下来阅读：", title: nextTitle)
                status
            }
            .multilineTextAlignment(.center)
            .padding(.horizontal, 12)
            .frame(width: max(width, 230), height: height)

            if let opening {
                let imageHeight = width * opening.ratio
                Image(platformImage: opening.image)
                    .resizable()
                    .frame(width: width, height: imageHeight)
                    .accessibilityLabel(Text("\(nextTitle)开头"))
                // Let even a short first panel reach the top, where the full next chapter takes over.
                Color.clear.frame(height: max(0, viewportHeight - imageHeight))
                    .accessibilityHidden(true)
                    .allowsHitTesting(false)
            }
        }
        .frame(maxWidth: .infinity)
    }

    private func chapterLabel(_ caption: String, title: String) -> some View {
        VStack(spacing: 1) {
            Text(caption).fontWeight(.semibold)
            Text(title).lineLimit(1)
        }
        .font(.caption2)
        .accessibilityElement(children: .combine)
    }

    @ViewBuilder
    private var status: some View {
        switch result {
        case .failure:
            Button("重试加载下一话", systemImage: "arrow.clockwise", action: onRetry)
                .controlSize(.small)
        case .success(.openSeparately):
            Button("打开下一话", action: onOpenSeparately)
                .controlSize(.small)
        case .success(.opening):
            EmptyView()
        case nil:
            ProgressView("正在准备下一话…")
                .labelsHidden()
                .controlSize(.small)
        }
    }
}
