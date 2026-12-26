import Foundation
#if canImport(CoreGraphics)
import CoreGraphics
#endif

/// Mobile (iPhone & iPad) paged novel column layout.
/// Automatic mode uses two columns on wide landscape windows (such as iPad landscape
/// or wide Stage Manager windows), and falls back to one column in portrait or narrow windows.
nonisolated struct MobileNovelBookLayout: Equatable, Sendable {
    static let topMargin: CGFloat = 20
    static let footerHeight: CGFloat = 38
    static let automaticMinWidth: CGFloat = 780
    static let automaticMinHeight: CGFloat = 500
    static let maxSingleColumnWidth: CGFloat = 704
    static let maxDoubleColumnWidth: CGFloat = 540

    let columns: Int
    let columnSize: CGSize
    let gap: CGFloat
    let outerHorizontalPadding: CGFloat

    var textSpreadWidth: CGFloat {
        columnSize.width * CGFloat(columns) + gap
    }

    init(
        viewport: CGSize,
        preferred: CommunityNovelBookLayout.Columns,
        padding: CGFloat,
        fontSize: CGFloat
    ) {
        let width = max(1, viewport.width)
        let height = max(1, viewport.height)
        let clampedPadding = min(max(8, padding), max(8, width / 5))
        let doubleOuter = min(max(clampedPadding, 32), width / 5)
        let gutter = min(72, max(40, floor(width * 0.055)))
        let availableDouble = max(1, width - 2 * doubleOuter - gutter)
        let doubleWidth = floor(min(Self.maxDoubleColumnWidth, availableDouble / 2))
        let minReadableDoubleWidth = max(210, fontSize * 10.5)
        let canFitTwo = doubleWidth >= minReadableDoubleWidth

        let isAutomaticLandscapeWide =
            width >= Self.automaticMinWidth && width > height && height >= Self.automaticMinHeight
        let wantsTwo = preferred == .double || (preferred == .automatic && isAutomaticLandscapeWide)

        columns = (wantsTwo && canFitTwo) ? 2 : 1
        gap = columns == 2 ? gutter : 0
        outerHorizontalPadding = columns == 2 ? doubleOuter : clampedPadding

        let singleAvailable = max(1, width - 2 * clampedPadding)
        let columnWidth = columns == 2
            ? doubleWidth
            : max(1, floor(min(Self.maxSingleColumnWidth, singleAvailable)))
        let columnHeight = max(1, floor(height - Self.topMargin - Self.footerHeight))
        columnSize = CGSize(width: columnWidth, height: columnHeight)
    }

    func physicalSlot(for logicalSlot: Int, rightToLeft: Bool) -> Int {
        rightToLeft ? columns - 1 - logicalSlot : logicalSlot
    }
}
