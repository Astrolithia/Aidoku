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

    let usesBookMargins: Bool
    let header: CGFloat
    let footer: CGFloat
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
        fontSize: CGFloat,
        isPad: Bool = false
    ) {
        let width = max(1, viewport.width)
        let height = max(1, viewport.height)
        let clampedPadding = min(max(8, padding), max(8, width / 5))
        // In the Books reference, the text spans x=123…934 and 1066…1877 at 2000 px.
        // Treat the existing 26 pt preference as neutral, retaining custom adjustments.
        usesBookMargins = isPad && height >= 360
        let bookOuter = min(width / 5, max(16, width * 0.0615 + clampedPadding - 26))
        let doubleOuter = usesBookMargins ? bookOuter : min(max(clampedPadding, 32), width / 5)
        let gutter = usesBookMargins ? (width * 0.066).rounded() : min(72, max(40, floor(width * 0.055)))
        let availableDouble = max(1, width - 2 * doubleOuter - gutter)
        let adjustment = clampedPadding - 26
        let doubleWidth = floor(min(usesBookMargins ? 600 - adjustment : Self.maxDoubleColumnWidth, availableDouble / 2))
        let minReadableDoubleWidth = max(210, fontSize * 10.5)
        let canFitTwo = doubleWidth >= minReadableDoubleWidth

        let isAutomaticLandscapeWide =
            width >= Self.automaticMinWidth && width > height && height >= Self.automaticMinHeight
        let wantsTwo = preferred == .double || (preferred == .automatic && isAutomaticLandscapeWide)

        columns = (wantsTwo && canFitTwo) ? 2 : 1
        gap = columns == 2 ? gutter : 0
        let singleAvailable = max(1, width - 2 * (usesBookMargins ? bookOuter : clampedPadding))
        let singleLimit = Self.maxSingleColumnWidth - (usesBookMargins ? adjustment * 2 : 0)
        let columnWidth = columns == 2 ? doubleWidth : max(1, floor(min(singleLimit, singleAvailable)))
        outerHorizontalPadding = (width - CGFloat(columns) * columnWidth - gap) / 2
        // Reserve the same rectangles for pagination and display, including the curl snapshot.
        header = usesBookMargins ? min(120, max(48, (height * 0.12).rounded())) : Self.topMargin
        footer = usesBookMargins ? min(106, max(42, (height * 0.106).rounded())) : Self.footerHeight
        let columnHeight = max(1, floor(height - header - footer))
        columnSize = CGSize(width: columnWidth, height: columnHeight)
    }

    func physicalSlot(for logicalSlot: Int, rightToLeft: Bool) -> Int {
        rightToLeft ? columns - 1 - logicalSlot : logicalSlot
    }
}
