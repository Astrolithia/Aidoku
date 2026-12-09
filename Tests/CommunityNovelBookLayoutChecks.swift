import Foundation
#if canImport(CoreGraphics)
import CoreGraphics
#endif

@main
struct CommunityNovelBookLayoutChecks {
    static func main() throws {
        let wide = CommunityNovelBookLayout(viewport: CGSize(width: 1280, height: 800), preferred: .automatic,
                                            padding: 24, fontSize: 17)
        try expect(wide.columns == 2 && wide.gap == 80 && wide.columnSize.height == 728,
                   "wide windows use two equal columns with a spine and reserved footer")
        try expect(wide.textSpreadSize.width == wide.columnSize.width * 2 + wide.gap && wide.textSpreadSize.width < 1280,
                   "the spread keeps margin space for the outside arrows")
        try expect(wide.physicalSlot(for: 0, rightToLeft: false) == 0 && wide.physicalSlot(for: 0, rightToLeft: true) == 1,
                   "the first logical page moves to the right for RTL without reordering the text")
        let narrow = CommunityNovelBookLayout(viewport: CGSize(width: 620, height: 540), preferred: .automatic,
                                              padding: 24, fontSize: 17)
        try expect(narrow.columns == 1 && narrow.gap == 0 && narrow.textSpreadSize == narrow.columnSize,
                   "automatic falls back to one column on a narrow window")
        let tooNarrow = CommunityNovelBookLayout(viewport: CGSize(width: 390, height: 540), preferred: .double,
                                                 padding: 24, fontSize: 30)
        try expect(tooNarrow.columns == 1 && tooNarrow.columnSize.width > 0, "explicit double layout still prevents unreadable columns")
        let roomy = CommunityNovelBookLayout(viewport: CGSize(width: 1280, height: 800), preferred: .double,
                                             padding: 72, fontSize: 17)
        try expect(roomy.columns == 2 && roomy.columnSize.width < wide.columnSize.width,
                   "the existing outer margin preference still controls line length")
        let single = CommunityNovelBookLayout(viewport: CGSize(width: 1280, height: 800), preferred: .single,
                                              padding: 24, fontSize: 17)
        try expect(single.columns == 1 && single.columnSize.width <= 704, "single keeps a readable maximum line width")

        let pages = [NSRange(location: 0, length: 205), NSRange(location: 205, length: 317),
                     NSRange(location: 522, length: 286), NSRange(location: 808, length: 259),
                     NSRange(location: 1067, length: 127)]
        let spreads = CommunityNovelSpread.group(pages, columns: 2)
        try expect(spreads.map(\.firstPage) == [0, 2, 4] && spreads.last?.pages == [pages[4]],
                   "an odd ending leaves the second slot blank rather than duplicating a page")
        try expect(spreads.map(\.range) == [NSRange(location: 0, length: 522), NSRange(location: 522, length: 545), pages[4]],
                   "double spreads are contiguous UTF-16 ranges")
        try expect(CommunityNovelSpread.index(containing: 380, in: spreads) == 0,
                   "a saved offset halfway through the second page still selects the first spread")
        let sidebar = wide.edgeRailWidth(in: 1280)
        try expect(sidebar > 36 && sidebar * 2 + wide.textSpreadSize.width == 1280,
                   "both drag rails include all outer margin without overlapping text")
        try expect(wide.dragCommitWidth == 720 && narrow.dragCommitWidth == narrow.textSpreadSize.width,
                   "a wide double spread does not demand an excessively long release gesture")
        let viewport = CGSize(width: 1280, height: 800)
        let sheet = CGRect(origin: .zero, size: viewport)
        let left = wide.textFrame(for: 0, in: viewport, rightToLeft: false)
        let right = wide.textFrame(for: 1, in: viewport, rightToLeft: false)
        let rtlFirst = wide.textFrame(for: 0, in: viewport, rightToLeft: true)
        let footer = wide.footerFrame(for: 1, in: viewport, rightToLeft: false)
        try expect(left.minX == sidebar && left.minY == CommunityNovelBookLayout.topMargin && right.minX - left.maxX == wide.gap,
                   "using the whole paper does not move the text columns or change their gutter")
        try expect(rtlFirst == right && footer.midX == right.midX && footer.minY == right.maxY && sheet.contains(footer),
                   "footer numbers are centered on their physical page inside the same viewport")
        guard let curl = CommunityMangaCurlGeometry(rect: sheet, progress: 0, curlsFromRight: true) else {
            throw Failure(reason: "visible paper must be a valid curl surface")
        }
        try expect(curl.crease.start == CGPoint(x: sheet.maxX, y: sheet.minY)
                   && curl.crease.end == CGPoint(x: sheet.maxX, y: sheet.maxY) && right.maxX < curl.crease.start.x,
                   "the curl starts at the full visible edge, spanning above the text and below its final line")
        let reflow = CommunityNovelSpread.group(pages, columns: 1)
        try expect(CommunityNovelSpread.index(containing: 380, in: reflow) == 1,
                   "switching back to a single page resolves that exact offset, not the previous spread number")
        let forward = CommunityNovelPageTurn(from: spreads[0].range, to: spreads[1].range, rightToLeft: false)
        try expect(forward?.to.location == 522 && forward?.curlsFromRight == true,
                   "one action turns a whole spread using existing direction rules")
        try expect(CommunityNovelSpread.group([], columns: 2).isEmpty, "empty content creates no empty spread")
        print("Community novel book layout checks passed")
    }

    private static func expect(_ matches: Bool, _ reason: String) throws {
        if !matches { throw Failure(reason: reason) }
    }

    private struct Failure: Error, CustomStringConvertible {
        let reason: String
        var description: String { reason }
    }
}
