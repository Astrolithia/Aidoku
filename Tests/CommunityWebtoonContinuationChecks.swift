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
        try expect(action() == .advance && action(hasNext: false) == .pause,
                   "autoplay always carries on when there is a successor, and pauses otherwise")
        try expect(action(playing: false) == .none && action(loadedEnd: false) == .none && action(interacting: true) == .none,
                   "manual reading, placeholder end, and interaction never trigger autoplay handoff")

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

        var drag = CommunityWebtoonContinuation()
        try expect(!drag.grab(delta: 8, canAdvance: false) && !drag.grab(delta: 200, canAdvance: true),
                   "one long drag that reaches the end doesn't advance")
        drag.endGrab()
        try expect(!drag.grab(delta: 8, canAdvance: true) && drag.grab(delta: 15, canAdvance: true)
                   && !drag.grab(delta: 40, canAdvance: true), "a new downward drag at the end advances exactly once")
        drag.endGrab()
        try expect(!drag.grab(delta: -8, canAdvance: true) && !drag.grab(delta: 30, canAdvance: true),
                   "pulling back up and reversing doesn't count as a new downward drag")

        var trackpad = CommunityWebtoonContinuation()
        try expect(!trackpad.wheel(phase: .began, down: 0, timestamp: 0, canAdvance: false)
                   && !trackpad.wheel(phase: .changed, down: 44, timestamp: 0.1, canAdvance: true)
                   && !trackpad.wheel(phase: .momentum, down: 80, timestamp: 0.5, canAdvance: true),
                   "same gesture and trackpad momentum cannot advance at the end")
        try expect(!trackpad.wheel(phase: .began, down: 0, timestamp: 1, canAdvance: true)
                   && !trackpad.wheel(phase: .changed, down: 12, timestamp: 1.1, canAdvance: true)
                   && trackpad.wheel(phase: .changed, down: 12, timestamp: 1.2, canAdvance: true)
                   && !trackpad.wheel(phase: .changed, down: 80, timestamp: 1.3, canAdvance: true),
                   "a fresh gesture accumulates an intentional downward pull once")
        var newChapter = CommunityWebtoonContinuation()
        try expect(!newChapter.wheel(phase: .changed, down: 70, timestamp: 2, canAdvance: true),
                   "a gesture from the prior chapter cannot arm the new chapter")

        var wheel = CommunityWebtoonContinuation()
        try expect(!wheel.wheel(phase: .discrete, down: 1, timestamp: 0, canAdvance: false)
                   && !wheel.wheel(phase: .discrete, down: 1, timestamp: 0.1, canAdvance: true)
                   && !wheel.wheel(phase: .discrete, down: 1, timestamp: 0.2, canAdvance: true)
                   && wheel.wheel(phase: .discrete, down: 1, timestamp: 0.5, canAdvance: true),
                   "a burst of notches stops before requiring a fresh downward wheel input")
        print("Community Webtoon continuation checks passed")
    }

    private static func action(
        playing: Bool = true, loadedEnd: Bool = true, hasNext: Bool = true, interacting: Bool = false
    ) -> CommunityWebtoonContinuation.EndAction {
        CommunityWebtoonContinuation.endAction(
            isPlaying: playing, atLoadedEnd: loadedEnd, hasNext: hasNext, isInteracting: interacting
        )
    }

    private static func expect(_ condition: Bool, _ reason: String) throws {
        if !condition { throw Failure(reason: reason) }
    }

    private struct Failure: Error {
        let reason: String
    }
}
