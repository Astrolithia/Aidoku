import Foundation

@main
struct CommunityWebtoonContinuationChecks {
    static func main() throws {
        try expect(!CommunityWebtoonContinuation.isAtEnd(offset: 0, maximum: 0, height: 0), "unmeasured viewport is not at the end")
        try expect(!CommunityWebtoonContinuation.isAtEnd(offset: 600, maximum: 900, height: 500), "seeing the last page isn't enough")
        try expect(CommunityWebtoonContinuation.isAtEnd(offset: 899, maximum: 900, height: 500), "allow subpixel rounding at the real end")
        try expect(action() == .advance && action(enabled: false) == .pause && action(hasNext: false) == .pause,
                   "only enabled autoplay with a successor carries on")
        try expect(action(playing: false) == .none && action(loadedEnd: false) == .none && action(interacting: true) == .none,
                   "manual reading, placeholder end, and interaction never trigger autoplay handoff")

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
        playing: Bool = true, loadedEnd: Bool = true, hasNext: Bool = true, enabled: Bool = true, interacting: Bool = false
    ) -> CommunityWebtoonContinuation.EndAction {
        CommunityWebtoonContinuation.endAction(
            isPlaying: playing, atLoadedEnd: loadedEnd, hasNext: hasNext, enabled: enabled, isInteracting: interacting
        )
    }

    private static func expect(_ condition: Bool, _ reason: String) throws {
        if !condition { throw Failure(reason: reason) }
    }

    private struct Failure: Error {
        let reason: String
    }
}
