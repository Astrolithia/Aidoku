import Foundation
#if canImport(CoreGraphics)
import CoreGraphics
#endif

@main
struct CommunityMangaTurnChecks {
    static func main() throws {
        for style in CommunityMangaTurn.Style.allCases {
            try expect(style.effective(enabled: true, isPaged: true, reduceMotion: false) == style, "enabled styles survive in paged mode")
            try expect(style.effective(enabled: false, isPaged: true, reduceMotion: false) == nil, "the toggle disables either style")
            try expect(style.effective(enabled: true, isPaged: false, reduceMotion: false) == nil, "scrolling does not animate turns")
            try expect(style.effective(enabled: true, isPaged: true, reduceMotion: true) == nil, "reduce motion disables both styles")
        }
        try expect(CommunityMangaTurn.Style.allCases.map(\.rawValue) == ["slide", "pageFlip"], "both animation styles have stable storage keys")

        let cover = 0...0
        let spread = 1...2
        let nextSpread = 3...4
        let ltrNext = CommunityMangaTurn(from: cover, to: spread, rightToLeft: false, style: .slide)
        try expect(ltrNext?.travelsLeft == true && ltrNext?.from == cover && ltrNext?.to == spread,
                   "LTR goes forward from a single cover into a spread without losing its bounds")
        let ltrBack = CommunityMangaTurn(from: nextSpread, to: spread, rightToLeft: false, style: .pageFlip)
        try expect(ltrBack?.travelsLeft == false && ltrBack?.style == .pageFlip, "LTR backwards flips the other way between spreads")
        try expect(CommunityMangaTurn(from: spread, to: nextSpread, rightToLeft: true, style: .pageFlip)?.travelsLeft == false,
                   "RTL forward reverses the physical direction")
        try expect(CommunityMangaTurn(from: 1...1, to: cover, rightToLeft: true, style: .slide)?.travelsLeft == true,
                   "RTL back reverses the physical direction for individual pages too")
        try expect(CommunityMangaTurn(from: cover, to: nextSpread, rightToLeft: false, style: .slide) == nil,
                   "non-adjacent jumps do not animate")
        try expect(CommunityMangaTurn(from: spread, to: 2...3, rightToLeft: false, style: .pageFlip) == nil,
                   "reflowing a spread is not a turn")
        try expect(CommunityMangaTurn(from: spread, to: spread, rightToLeft: false, style: .pageFlip) == nil,
                   "retrying the same spread is not a turn")
        for style in CommunityMangaTurn.Style.allCases {
            let nextChapter = CommunityMangaTurn.afterSinglePageChapter(to: cover, entryIndex: 0, rightToLeft: false, style: style)
            try expect(nextChapter?.from == cover && nextChapter?.to == cover && nextChapter?.travelsLeft == true
                       && nextChapter?.style == style, "chapter handoff animates even when both pages are numbered zero")
            let openingSpread = 0...1
            let rtlChapter = CommunityMangaTurn.afterSinglePageChapter(to: openingSpread, entryIndex: 0, rightToLeft: true, style: style)
            try expect(rtlChapter?.to == openingSpread && rtlChapter?.travelsLeft == false,
                       "RTL uses the opposite direction into an opening spread")
            try expect(CommunityMangaTurn.afterSinglePageChapter(to: openingSpread, entryIndex: 1, rightToLeft: false, style: style) == nil
                       && CommunityMangaTurn.afterSinglePageChapter(to: spread, entryIndex: 1, rightToLeft: false, style: style) == nil,
                       "resuming partway into the next chapter is not a consecutive turn, even within its opening spread")
        }
        try checkCurl()
        try checkInput()
        try checkSpreadLayout()
        print("Community manga turn, curl, and input checks passed")
    }

    private static func checkCurl() throws {
        let viewport = CGSize(width: 1_200, height: 800)
        let rect = CommunityMangaCurlGeometry.fittedRect(imageSize: CGSize(width: 600, height: 1_200), in: viewport)
        try expect(rect == CGRect(x: 400, y: 0, width: 400, height: 800), "portrait curl follows the artwork rather than the window gutters")
        let wide = CommunityMangaCurlGeometry.fittedRect(imageSize: CGSize(width: 2_400, height: 1_200), in: viewport)
        try expect(wide == CGRect(x: 0, y: 100, width: 1_200, height: 600), "landscape images also preserve their fitted aspect ratio")
        try expect(CommunityMangaCurlGeometry(rect: .zero, progress: 0.5, curlsFromRight: true) == nil,
                   "an empty viewport cannot create a fold")
        try expect(CommunityMangaCurlGeometry(rect: rect, progress: .nan, curlsFromRight: true) == nil,
                   "non-finite progress cannot create drawing geometry")

        guard let start = CommunityMangaCurlGeometry(rect: rect, progress: 0, curlsFromRight: true),
              let right = CommunityMangaCurlGeometry(rect: rect, progress: 0.5, curlsFromRight: true),
              let left = CommunityMangaCurlGeometry(rect: rect, progress: 0.5, curlsFromRight: false),
              let end = CommunityMangaCurlGeometry(rect: rect, progress: 1, curlsFromRight: true) else {
            throw Failure(reason: "all stages must have geometry")
        }
        func projection(_ point: CGPoint, along normal: CGPoint) -> CGFloat { point.x * normal.x + point.y * normal.y }
        func close(_ a: CGFloat, _ b: CGFloat) -> Bool { abs(a - b) < 0.001 }
        func mirror(_ a: CGPoint, _ b: CGPoint) -> Bool { close(a.x + b.x, rect.minX + rect.maxX) && close(a.y, b.y) }

        try expect(start.foldWidth == 0 && close(start.crease.start.x, rect.maxX) && close(start.crease.end.x, rect.maxX),
                   "the curl starts along the side rather than at one corner")
        try expect(right.foldWidth > 0 && close(right.crease.start.x, right.crease.end.x)
                   && right.crease.start.y == rect.minY && right.crease.end.y == rect.maxY,
                   "a centered turn rolls across the full height with a nearly vertical crease")
        try expect(right.paperEdge.start.x < right.crease.start.x && right.paperEdge.end.x < right.crease.end.x
                   && right.paperEdge.midpoint.x < right.crease.midpoint.x,
                   "paper back spans the sheet instead of tapering into a pointed corner")
        try expect(mirror(right.crease.control, left.crease.control) && mirror(right.paperEdge.midpoint, left.paperEdge.midpoint)
                   && close(right.normal.x, -left.normal.x) && close(right.normal.y, left.normal.y),
                   "a reverse turn mirrors the fold, paper and shadow normal")

        let upperGrip = CommunityMangaCurlGeometry.Grip(startY: rect.minY + rect.height / 4, translationY: 0, in: rect)
        let lowerGrip = CommunityMangaCurlGeometry.Grip(startY: rect.maxY - rect.height / 4, translationY: 0, in: rect)
        let pullingDown = CommunityMangaCurlGeometry.Grip(startY: rect.midY, translationY: rect.height / 8, in: rect)
        guard let upper = CommunityMangaCurlGeometry(rect: rect, progress: 0.5, curlsFromRight: true, grip: upperGrip),
              let lower = CommunityMangaCurlGeometry(rect: rect, progress: 0.5, curlsFromRight: true, grip: lowerGrip),
              let down = CommunityMangaCurlGeometry(rect: rect, progress: 0.5, curlsFromRight: true, grip: pullingDown),
              let opposite = CommunityMangaCurlGeometry(rect: rect, progress: 0.5, curlsFromRight: false, grip: pullingDown) else {
            throw Failure(reason: "off-center drags have a valid fold")
        }
        try expect(upper.crease.start.x < upper.crease.end.x && lower.crease.start.x > lower.crease.end.x,
                   "grabbing away from the middle tilts toward the pointer instead of forcing the bottom corner")
        try expect(down.crease.start.x < down.crease.end.x && mirror(down.crease.end, opposite.crease.end),
                   "vertical movement affects the crease and mirrors consistently")
        let beyond = CommunityMangaCurlGeometry.Grip(startY: rect.maxY + 100, translationY: .greatestFiniteMagnitude, in: rect)
        try expect(beyond.anchor == 1 && beyond.pull == 0.4, "extreme drags keep grip geometry bounded")

        let original = CGPoint(x: rect.midX, y: rect.midY)
        let reflected = right.reflect(original)
        let restored = right.reflect(reflected)
        try expect(close(restored.x, original.x) && close(restored.y, original.y) && right.reflect(right.crease.midpoint) == right.crease.midpoint,
                   "reflected ink is symmetric about the crease")
        try expect(end.foldWidth < 0.001 && projection(end.crease.midpoint, along: end.normal) < projection(rect.origin, along: end.normal),
                   "the back collapses and the entire new page is exposed by the end")
    }

    private static func checkInput() throws {
        let artwork = CGRect(x: 420, y: 0, width: 360, height: 900)
        try expect(CommunityMangaTurnInput.clickSide(at: 428, in: artwork) == .left
                   && CommunityMangaTurnInput.clickSide(at: 774, in: artwork) == .right,
                   "portrait edges remain clickable even inside the middle of a wide window")
        try expect(CommunityMangaTurnInput.clickSide(at: 600, in: artwork) == nil,
                   "clicking the center still belongs to the reader tools")
        let rtlForward = CommunityMangaTurnInput.Side.left.pageOffset(rightToLeft: true)
        let ltrForward = CommunityMangaTurnInput.Side.right.pageOffset(rightToLeft: false)
        try expect(CommunityMangaTurnInput.canAdvanceChapter(from: 7...8, pageCount: 9, offset: rtlForward, isLoaded: true)
                   && CommunityMangaTurnInput.canAdvanceChapter(from: 8...8, pageCount: 9, offset: ltrForward, isLoaded: true),
                   "the forward edge on a loaded final single or double spread advances in either reading direction")
        try expect(!CommunityMangaTurnInput.canAdvanceChapter(from: 6...7, pageCount: 9, offset: 1, isLoaded: true)
                   && !CommunityMangaTurnInput.canAdvanceChapter(from: 7...8, pageCount: 9, offset: 1, isLoaded: false)
                   && !CommunityMangaTurnInput.canAdvanceChapter(from: 7...8, pageCount: 9, offset: -1, isLoaded: true),
                   "a nonfinal spread, unloaded page, or backward action cannot advance chapters")
        try expect(CommunityMangaTurnInput.dragSide(horizontal: -16, vertical: 4) == .right
                   && CommunityMangaTurnInput.dragSide(horizontal: 20, vertical: -8) == .left,
                   "drag direction chooses the physical edge in either direction")
        try expect(CommunityMangaTurnInput.dragSide(horizontal: 9, vertical: 0) == nil
                   && CommunityMangaTurnInput.dragSide(horizontal: 32, vertical: 36) == nil,
                   "tiny or mostly vertical movement cannot start a page drag")
        try expect(CommunityMangaTurnInput.Side.right.pageOffset(rightToLeft: false) == 1
                   && CommunityMangaTurnInput.Side.right.pageOffset(rightToLeft: true) == -1
                   && CommunityMangaTurnInput.Side.left.pageOffset(rightToLeft: true) == 1,
                   "the same physical input follows the current reading direction")
        try expect(CommunityMangaTurnInput.dragProgress(horizontal: -250, width: 500, from: .right) == 0.5
                   && CommunityMangaTurnInput.dragProgress(horizontal: 250, width: 500, from: .right) == 0
                   && CommunityMangaTurnInput.dragProgress(horizontal: 800, width: 500, from: .left) == 1,
                   "drag progress tracks movement, rolls back if reversed, and never overshoots")
        try expect(CommunityMangaTurnInput.commitsDrag(horizontal: -150, predicted: -151, width: 500, from: .right),
                   "a long, slow drag turns the page")
        try expect(CommunityMangaTurnInput.commitsDrag(horizontal: 48, predicted: 225, width: 500, from: .left),
                   "a deliberate flick can finish at shorter travel")
        try expect(!CommunityMangaTurnInput.commitsDrag(horizontal: -25, predicted: -225, width: 500, from: .right)
                   && !CommunityMangaTurnInput.commitsDrag(horizontal: 70, predicted: 80, width: 500, from: .left)
                   && !CommunityMangaTurnInput.commitsDrag(horizontal: -90, predicted: -240, width: 500, from: .left),
                   "a tiny, short, or reversed drag rolls back")
    }

    private static func checkSpreadLayout() throws {
        let viewport = CGSize(width: 1201, height: 800)
        let portrait = CGSize(width: 400, height: 800)
        let landscape = CGSize(width: 1000, height: 600)
        guard let cover = CommunityMangaSpreadLayout(sizes: [portrait], viewport: viewport, displayScale: 1),
              let pair = CommunityMangaSpreadLayout(sizes: [portrait, landscape], viewport: viewport, displayScale: 1),
              let reversed = CommunityMangaSpreadLayout(sizes: [landscape, portrait], viewport: viewport, displayScale: 1) else {
            throw Failure(reason: "a single cover and asymmetric spreads must fit the same viewport")
        }
        try expect(cover.pageRects == [CGRect(x: 400.5, y: 0, width: 400, height: 800)],
                   "a single cover remains centered during a transition into a pair")
        try expect(pair.pageRects == [CGRect(x: 201, y: 0, width: 400, height: 800),
                                      CGRect(x: 601, y: 220, width: 600, height: 360)],
                   "two different aspect ratios fit against the same spine without stretching")
        try expect(pair.bounds == CGRect(x: 201, y: 0, width: 1000, height: 800)
                   && pair.pageRects[0].maxX == pair.pageRects[1].minX,
                   "the curl joins both inner edges with no gap")
        try expect(reversed.pageRects[0].minX == 0 && reversed.pageRects[0].width == 601
                   && reversed.pageRects[0].maxX == reversed.pageRects[1].minX
                   && reversed.pageRects[1].width == 400,
                   "reversed physical page order still meets at the same pixel-aligned spine")
        let retinaWidths = CommunityMangaSpreadLayout.columnWidths(viewportWidth: 1201, pageCount: 2, displayScale: 2)
        let fractionalWidths = CommunityMangaSpreadLayout.columnWidths(viewportWidth: 1201.5, pageCount: 2, displayScale: 2)
        try expect(retinaWidths == [600.5, 600.5] && fractionalWidths == [601, 600.5],
                   "Retina columns meet on a backing pixel and still fill the full viewport")
        guard let leftEdge = CommunityMangaCurlGeometry(rect: reversed.bounds, progress: 0, curlsFromRight: false),
              let rightEdge = CommunityMangaCurlGeometry(rect: pair.bounds, progress: 0, curlsFromRight: true) else {
            throw Failure(reason: "both outer edges must support a curl")
        }
        try expect(leftEdge.crease.midpoint.x == reversed.bounds.minX && rightEdge.crease.midpoint.x == pair.bounds.maxX,
                   "a double spread starts curling from its outside edge, not the middle seam")
        try expect(CommunityMangaSpreadLayout(sizes: [portrait, .zero], viewport: viewport, displayScale: 1) == nil
                   && CommunityMangaSpreadLayout(sizes: [portrait, portrait, portrait], viewport: viewport, displayScale: 1) == nil,
                   "empty or unsupported spreads never create invalid drawing geometry")

        // Horizontal spacing keeps symmetric white breathing room from both the outer edges and the center spine.
        let wideViewport = CGSize(width: 1200, height: 800)
        guard let spacedPair = CommunityMangaSpreadLayout(
            sizes: [portrait, portrait], viewport: wideViewport, displayScale: 2, horizontalMargin: 24
        ) else {
            throw Failure(reason: "spaced double spread must produce valid layout")
        }
        try expect(spacedPair.pageRects == [CGRect(x: 176, y: 0, width: 400, height: 800),
                                            CGRect(x: 624, y: 0, width: 400, height: 800)],
                   "height-constrained double spread shifts symmetrically away from the center spine")
        try expect(spacedPair.pageRects[1].minX - spacedPair.pageRects[0].maxX == 48,
                   "double spread center gutter is twice the per-side spacing")

        let tightViewport = CGSize(width: 1000, height: 800)
        let tallPage = CGSize(width: 600, height: 800)
        guard let tightSpaced = CommunityMangaSpreadLayout(
            sizes: [tallPage, tallPage], viewport: tightViewport, displayScale: 2, horizontalMargin: 24
        ) else {
            throw Failure(reason: "width-constrained spaced spread must fit cleanly")
        }
        try expect(abs(tightSpaced.pageRects[0].minX - 24) < 0.001
                   && abs(tightSpaced.pageRects[0].maxX - 476) < 0.001
                   && abs(tightSpaced.pageRects[1].minX - 524) < 0.001
                   && abs(tightSpaced.pageRects[1].maxX - 976) < 0.001,
                   "width-constrained double spread preserves both outer and spine margins")

        guard let singleSpaced = CommunityMangaSpreadLayout(
            sizes: [CGSize(width: 1200, height: 800)], viewport: tightViewport, displayScale: 2, horizontalMargin: 24
        ) else {
            throw Failure(reason: "spaced single page must fit cleanly")
        }
        try expect(abs(singleSpaced.pageRects[0].minX - 24) < 0.001
                   && abs(singleSpaced.pageRects[0].maxX - 976) < 0.001,
                   "single page honors left and right horizontal margins")

        try expect(CommunityMangaSpreadLayout.clampedHorizontalMargin(-10, forColumnWidth: 500) == 0
                   && CommunityMangaSpreadLayout.clampedHorizontalMargin(.nan, forColumnWidth: 500) == 0
                   && CommunityMangaSpreadLayout.clampedHorizontalMargin(64, forColumnWidth: 100) == 35,
                   "invalid or oversized horizontal margins clamp safely without collapsing artwork")
        try expect(CommunityMangaSpreadLayout.spineShadowWidth(forHorizontalMargin: 0) == 24
                   && CommunityMangaSpreadLayout.spineShadowWidth(forHorizontalMargin: 8) == 8
                   && CommunityMangaSpreadLayout.spineShadowWidth(forHorizontalMargin: 16) == 16
                   && CommunityMangaSpreadLayout.spineShadowWidth(forHorizontalMargin: 40) == 24,
                   "spine shadow stays within the white gutter when horizontal spacing is active")
    }

    private static func expect(_ matches: Bool, _ reason: String) throws {
        if !matches { throw Failure(reason: reason) }
    }

    private struct Failure: Error, CustomStringConvertible {
        let reason: String
        var description: String { reason }
    }
}
