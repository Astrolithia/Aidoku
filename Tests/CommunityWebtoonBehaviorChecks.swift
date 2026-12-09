import Foundation

@main
struct CommunityWebtoonBehaviorChecks {
    static func main() throws {
        let wide = CGSize(width: 1200, height: 850)
        let tall = CGSize(width: 620, height: 900)
        let normal = width(in: wide, enabled: false)
        try expect(normal == 760, "Pillarbox off keeps the existing width cap")
        try expect(width(in: wide, orientation: .both) == 646, "15% narrows the normal reading column by 15% total")
        try expect(width(in: wide, orientation: .portrait) == normal, "portrait-only leaves a landscape window unchanged")
        try expect(width(in: tall, orientation: .landscape) == 604, "landscape-only leaves a portrait window unchanged")
        try expect(abs(width(in: tall, orientation: .portrait) - 513.4) < 0.001, "orientation follows viewport, not monitor")
        try expect(width(in: wide, amount: 100) == 38 && width(in: wide, amount: 0) == 722,
                   "honor the 5–95% upstream bounds")
        try expect(width(in: CGSize(width: 0, height: 0)) == 1, "transient empty view cannot create a negative or zero column")

        let speed = CommunityWebtoonAutoScroll.defaultSpeed
        let at60 = CommunityWebtoonAutoScroll.distance(elapsed: 1 / 60, speed: speed)
        let at120 = CommunityWebtoonAutoScroll.distance(elapsed: 1 / 120, speed: speed)
        try expect(abs(at60 * 60 - 500) < 0.001 && abs(at120 * 120 - 500) < 0.001,
                   "default 5 travels 500 points per second on both 60 and 120 Hz displays")
        try expect(CommunityWebtoonAutoScroll.distance(elapsed: 0.02, speed: -1) == 2
                   && CommunityWebtoonAutoScroll.distance(elapsed: 0.02, speed: 11) == 20, "speed clamps to 1–10")
        try expect(CommunityWebtoonAutoScroll.distance(elapsed: 2, speed: speed) == 25
                   && CommunityWebtoonAutoScroll.distance(elapsed: .nan, speed: speed) == 0,
                   "delay and invalid timestamps cannot cause a big catch-up jump")
        try expect(moves() && !moves(playing: false) && !moves(manual: true) && !moves(loaded: false) && !moves(zoomed: true),
                   "only a playing, loaded, unzoomed reader that isn't manually scrolling moves")
        print("Community Webtoon behavior checks passed")
    }

    private static func width(
        in viewport: CGSize, enabled: Bool = true, amount: Int = CommunityWebtoonLayout.defaultPillarbox,
        orientation: CommunityWebtoonLayout.Orientation = .both
    ) -> CGFloat {
        CommunityWebtoonLayout.pageWidth(in: viewport, pillarbox: enabled, amount: amount, orientation: orientation)
    }

    private static func moves(playing: Bool = true, manual: Bool = false, loaded: Bool = true, zoomed: Bool = false) -> Bool {
        CommunityWebtoonAutoScroll.shouldMove(isPlaying: playing, isManualScrolling: manual, hasLoadedTopPage: loaded, isZoomed: zoomed)
    }

    private static func expect(_ condition: Bool, _ reason: String) throws {
        if !condition { throw Failure(reason: reason) }
    }

    private struct Failure: Error {
        let reason: String
    }
}
