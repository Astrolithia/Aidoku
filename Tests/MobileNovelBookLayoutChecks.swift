import Foundation
#if canImport(CoreGraphics)
import CoreGraphics
#endif

@main
struct MobileNovelBookLayoutChecks {
    static func main() throws {
        // 1. iPad Pro 11" landscape: automatic uses 2 columns with an open gutter
        let ipad11Land = MobileNovelBookLayout(
            viewport: CGSize(width: 1194, height: 810),
            preferred: .automatic,
            padding: 26,
            fontSize: 18, isPad: true
        )
        try expect(ipad11Land.columns == 2 && ipad11Land.gap >= 40 && ipad11Land.columnSize.width > 400,
                   "iPad 11 landscape automatic should use two balanced columns")
        try expect(ipad11Land.textSpreadWidth < 1194,
                   "iPad 11 landscape spread should keep balanced outer margins")

        // 2. iPad Pro 13" landscape: match reference proportions, not a fixed phone width.
        let ipad13Land = MobileNovelBookLayout(
            viewport: CGSize(width: 1376, height: 1000),
            preferred: .automatic,
            padding: 26,
            fontSize: 18, isPad: true
        )
        try expect(ipad13Land.columns == 2 && ipad13Land.columnSize.width == 557,
                   "iPad 13 landscape uses both page rails")
        for size in [CGSize(width: 1000, height: 699), CGSize(width: 1194, height: 810), CGSize(width: 1376, height: 1000)] {
            let layout = MobileNovelBookLayout(viewport: size, preferred: .automatic, padding: 26, fontSize: 18, isPad: true)
            try expect(abs(layout.outerHorizontalPadding - size.width * 0.0615) <= 1 &&
                       abs(layout.gap - size.width * 0.066) <= 0.51, "match Books outer rails and open gutter")
            try expect(layout.textSpreadWidth + 2 * layout.outerHorizontalPadding == size.width &&
                       layout.header + layout.columnSize.height + layout.footer == size.height, "pagination fits the canvas")
            try expect(abs(layout.header - size.height * 0.12) <= 0.51 && abs(layout.footer - size.height * 0.106) <= 0.51,
                       "header and folio preserve breathing room")
            let narrower = MobileNovelBookLayout(viewport: size, preferred: .automatic, padding: 36, fontSize: 18, isPad: true)
            try expect(narrower.outerHorizontalPadding == layout.outerHorizontalPadding + 10, "custom padding remains adjustable")
        }

        // 3. iPad Pro 11" portrait: automatic uses 1 column; explicit double uses 2 columns
        let ipad11PortAuto = MobileNovelBookLayout(
            viewport: CGSize(width: 834, height: 1160),
            preferred: .automatic,
            padding: 26,
            fontSize: 18, isPad: true
        )
        try expect(ipad11PortAuto.columns == 1 && ipad11PortAuto.gap == 0
                   && ipad11PortAuto.columnSize.width == MobileNovelBookLayout.maxSingleColumnWidth,
                   "iPad portrait automatic should stay single column with readable max width")

        let ipad11PortDouble = MobileNovelBookLayout(
            viewport: CGSize(width: 834, height: 1160),
            preferred: .double,
            padding: 26,
            fontSize: 18, isPad: true
        )
        try expect(ipad11PortDouble.columns == 2 && ipad11PortDouble.columnSize.width >= 300,
                   "iPad portrait explicit double should render two readable columns")

        // 4. iPad Pro 11" landscape explicit single stays single column
        let ipad11LandSingle = MobileNovelBookLayout(
            viewport: CGSize(width: 1194, height: 810),
            preferred: .single,
            padding: 26,
            fontSize: 18, isPad: true
        )
        try expect(ipad11LandSingle.columns == 1 && ipad11LandSingle.columnSize.width == MobileNovelBookLayout.maxSingleColumnWidth,
                   "explicit single column stays single on iPad landscape")

        // 5. iPad narrow Split View: automatic falls back to 1 column; unreadable double falls back to 1 column
        let splitHalfAuto = MobileNovelBookLayout(
            viewport: CGSize(width: 590, height: 800),
            preferred: .automatic,
            padding: 26,
            fontSize: 18, isPad: true
        )
        try expect(splitHalfAuto.columns == 1, "narrow Split View automatic uses single column")

        let splitHalfLargeFontDouble = MobileNovelBookLayout(
            viewport: CGSize(width: 590, height: 800),
            preferred: .double,
            padding: 26,
            fontSize: 28, isPad: true
        )
        try expect(splitHalfLargeFontDouble.columns == 1,
                   "explicit double falls back to single column when font size makes columns too narrow")

        // 6. iPhone portrait: preserves exact user horizontal padding and never forces unreadable double columns
        let iphonePort = MobileNovelBookLayout(
            viewport: CGSize(width: 402, height: 780),
            preferred: .double,
            padding: 26,
            fontSize: 18
        )
        try expect(!iphonePort.usesBookMargins && iphonePort.columnSize.height == 722, "iPhone retains previous rails")
        try expect(iphonePort.columns == 1 && iphonePort.columnSize.width == 350,
                   "iPhone portrait falls back to single column and preserves exact horizontal padding")

        // 7. iPhone landscape: automatic stays single column (short height < 500), explicit double allows 2 columns
        let iphoneLandAuto = MobileNovelBookLayout(
            viewport: CGSize(width: 800, height: 370),
            preferred: .automatic,
            padding: 26,
            fontSize: 18
        )
        try expect(iphoneLandAuto.columns == 1, "short iPhone landscape stays single column in automatic mode")

        let iphoneLandDouble = MobileNovelBookLayout(
            viewport: CGSize(width: 800, height: 370),
            preferred: .double,
            padding: 26,
            fontSize: 18
        )
        try expect(iphoneLandDouble.columns == 2 && iphoneLandDouble.columnSize.width >= 300,
                   "explicit double column works on wide iPhone landscape")

        // 8. RTL / LTR slot mapping and UTF-16 offset preservation across reflow
        try expect(ipad11Land.physicalSlot(for: 0, rightToLeft: false) == 0
                   && ipad11Land.physicalSlot(for: 1, rightToLeft: false) == 1,
                   "LTR places first page on left and second page on right")
        try expect(ipad11Land.physicalSlot(for: 0, rightToLeft: true) == 1
                   && ipad11Land.physicalSlot(for: 1, rightToLeft: true) == 0,
                   "RTL places first page on right and second page on left")

        let pages = [
            NSRange(location: 0, length: 240),
            NSRange(location: 240, length: 260),
            NSRange(location: 500, length: 250),
            NSRange(location: 750, length: 270),
            NSRange(location: 1020, length: 180)
        ]
        let doubleSpreads = CommunityNovelSpread.group(pages, columns: 2)
        try expect(doubleSpreads.count == 3 && doubleSpreads.last?.pages == [pages[4]],
                   "odd final page leaves second slot empty")
        let anchor = 610 // inside pages[2] -> spread 1 in double mode, spread 2 in single mode
        try expect(CommunityNovelSpread.index(containing: anchor, in: doubleSpreads) == 1,
                   "UTF-16 anchor resolves to spread 1 in double column mode")
        let singleSpreads = CommunityNovelSpread.group(pages, columns: 1)
        try expect(CommunityNovelSpread.index(containing: anchor, in: singleSpreads) == 2,
                   "reflowing to single column preserves exact UTF-16 anchor rather than old spread index")
        let backToDouble = CommunityNovelSpread.group(pages, columns: 2)
        try expect(CommunityNovelSpread.index(containing: anchor, in: backToDouble) == 1,
                   "reflowing back to double column returns to exact spread without drift")

        print("Mobile novel book layout checks passed")
    }

    private static func expect(_ condition: Bool, _ reason: String) throws {
        if !condition { throw Failure(reason: reason) }
    }

    private struct Failure: Error, CustomStringConvertible {
        let reason: String
        var description: String { reason }
    }
}
