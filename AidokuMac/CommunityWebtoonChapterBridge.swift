import AidokuRunner
import AppKit
import SwiftUI

struct CommunityWebtoonOpening {
    let chapterKey: String
    let pages: [AidokuRunner.Page]
    let image: NSImage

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
    let title: String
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
                Image(systemName: "chevron.down")
                    .font(.caption.weight(.semibold))
                    .accessibilityHidden(true)
                Text("即将阅读")
                    .font(.caption)
                    .foregroundStyle(.secondary)
                Text(title)
                    .font(.headline)
                    .lineLimit(2)
                    .accessibilityAddTraits(.isHeader)
                if let result {
                    switch result {
                    case .failure:
                        Button("重试加载下一话", systemImage: "arrow.clockwise", action: onRetry)
                            .controlSize(.small)
                    case .success(.openSeparately):
                        Button("打开下一话", action: onOpenSeparately)
                            .controlSize(.small)
                    case .success(.opening):
                        EmptyView()
                    }
                } else {
                    ProgressView("正在准备下一话…")
                        .labelsHidden()
                        .controlSize(.small)
                }
            }
            .multilineTextAlignment(.center)
            .padding(.horizontal, 12)
            .frame(width: max(width, 230), height: height)
            .overlay(alignment: .top) { Divider().accessibilityHidden(true) }
            .overlay(alignment: .bottom) { Divider().accessibilityHidden(true) }

            if let opening {
                let imageHeight = width * opening.ratio
                Image(nsImage: opening.image)
                    .resizable()
                    .frame(width: width, height: imageHeight)
                    .accessibilityLabel(Text("\(title)开头"))
                // Let even a short first panel reach the top, where the full next chapter takes over.
                Color.clear.frame(height: max(0, viewportHeight - imageHeight))
                    .accessibilityHidden(true)
                    .allowsHitTesting(false)
            }
        }
        .frame(maxWidth: .infinity)
    }
}
