import Foundation

@main
struct CommunityWebtoonContinuationChecks {
    static func main() throws {
        try expect(!CommunityWebtoonContinuation.isAtEnd(offset: 0, maximum: 0, height: 0), "unmeasured viewport is not at the end")
        try expect(!CommunityWebtoonContinuation.isAtEnd(offset: 600, maximum: 900, height: 500), "seeing the last page isn't enough")
        try expect(CommunityWebtoonContinuation.isAtEnd(offset: 899, maximum: 900, height: 500), "allow subpixel rounding at the real end")
        try expect(CommunityWebtoonContinuation.reachedLoadedEnd(pageCount: 50, lastVisible: 49, lastLoaded: true, atScrollEnd: true),
                   "the real bottom of the decoded last page counts without a separate visibility marker")
        try expect(!CommunityWebtoonContinuation.reachedLoadedEnd(pageCount: 50, lastVisible: 49, lastLoaded: true, atScrollEnd: false)
                   && !CommunityWebtoonContinuation.reachedLoadedEnd(pageCount: 50, lastVisible: 49, lastLoaded: false, atScrollEnd: true)
                   && !CommunityWebtoonContinuation.reachedLoadedEnd(pageCount: 50, lastVisible: 48, lastLoaded: true, atScrollEnd: true),
                   "don't advance mid-page, at an unloaded placeholder, or on a chapter length estimate")
        try expect(!CommunityWebtoonContinuation.reachedLoadedEnd(pageCount: 0, lastVisible: nil, lastLoaded: false, atScrollEnd: true),
                   "an empty chapter is not a readable end")
        try expect(CommunityReaderChapterEntry.autoScroll.startsPlayback && !CommunityReaderChapterEntry.autoScroll.usesSavedPosition,
                   "an automatic handoff starts a new playing chapter from its first page")
        try expect(!CommunityReaderChapterEntry.fromBeginning.startsPlayback && !CommunityReaderChapterEntry.fromBeginning.usesSavedPosition
                   && CommunityReaderChapterEntry.resume.usesSavedPosition, "manual continuation and opening from history stay distinct")
        try expect(CommunityWebtoonAutoScroll.loadRange(visible: 0...0, pageCount: 4, online: true, isPlaying: true) == 0...1
                   && CommunityWebtoonAutoScroll.loadRange(visible: 1...1, pageCount: 4, online: true, isPlaying: true) == 1...2
                   && CommunityWebtoonAutoScroll.loadRange(visible: 3...3, pageCount: 4, online: true, isPlaying: true) == 3...3,
                   "autoplay in the new chapter prepares each following image without stepping past its last page")
        try expect(CommunityWebtoonAutoScroll.loadRange(visible: 1...1, pageCount: 4, online: true, isPlaying: false) == 1...1
                   && CommunityWebtoonAutoScroll.loadRange(visible: 0...0, pageCount: 0, online: true, isPlaying: true) == nil,
                   "normal online loading does not eagerly mount extra rows; an empty chapter has no load range")

        try expect(CommunityWebtoonContinuation.shouldPreparePreview(pageCount: 20, lastVisible: nil, bridgeVisible: true),
                   "the seam can prepare its opening before target visibility catches up after a mode switch")
        try expect(CommunityWebtoonContinuation.shouldPreparePreview(pageCount: 20, lastVisible: 17, bridgeVisible: false),
                   "scrolling near the end still begins preparation before the bridge appears")
        try expect(!CommunityWebtoonContinuation.shouldPreparePreview(pageCount: 20, lastVisible: 8, bridgeVisible: false)
                   && !CommunityWebtoonContinuation.shouldPreparePreview(pageCount: 20, lastVisible: 20, bridgeVisible: false)
                   && !CommunityWebtoonContinuation.shouldPreparePreview(pageCount: 0, lastVisible: nil, bridgeVisible: true),
                   "do not preview from mid-chapter, an invalid page ID, or an empty chapter")

        let notYet = seam(top: 650)
        try expect(!notYet.showsEndOfArtwork && !notYet.reachedOpening, "the last artwork still extends beyond the viewport")
        let cardEnters = seam(top: 430)
        try expect(cardEnters.showsEndOfArtwork && cardEnters.handoffOffset(openingHeight: 1300) == nil,
                   "reaching the chapter end reveals the card instead of replacing the chapter")
        let openingPartlyVisible = seam(top: -80)
        try expect(openingPartlyVisible.handoffOffset(openingHeight: 1300) == nil,
                   "keep the two chapters and card in the same scroll document while the card is visible")
        let openingAtTop = seam(top: -200)
        try expect(openingAtTop.reachedOpening && openingAtTop.handoffOffset(openingHeight: 1300) == 0,
                   "handoff sticks to the exact first image when the card leaves the top")
        try expect(seam(top: -247).handoffOffset(openingHeight: 1300) == 47,
                   "carried scroll distance prevents a jump backwards at the seam")
        try expect(seam(top: -450).handoffOffset(openingHeight: 100) == 99
                   && seam(top: -450).handoffOffset(openingHeight: 0) == nil,
                   "never skip past a short opening image or hand off into an unavailable image")
        let compactHeight = CommunityWebtoonContinuation.Seam.interstitialHeight
        let compactCard = CommunityWebtoonContinuation.Seam(cardTop: -compactHeight + 8, cardHeight: compactHeight, viewportHeight: 600)
        let compactSeam = CommunityWebtoonContinuation.Seam(cardTop: -compactHeight, cardHeight: compactHeight, viewportHeight: 600)
        try expect(!compactCard.reachedOpening && compactSeam.handoffOffset(openingHeight: 500) == 0,
                   "the compact interstitial still scrolls off screen before the next chapter takes over")
        print("Community Webtoon continuation checks passed")
    }

    private static func seam(top: CGFloat) -> CommunityWebtoonContinuation.Seam {
        .init(cardTop: top, cardHeight: 200, viewportHeight: 600)
    }

    private static func expect(_ condition: Bool, _ reason: String) throws {
        if !condition { throw Failure(reason: reason) }
    }

    private struct Failure: Error {
        let reason: String
    }
}
