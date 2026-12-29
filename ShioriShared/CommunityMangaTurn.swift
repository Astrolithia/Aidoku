/// Only explicit turns between adjacent spreads should animate.
nonisolated struct CommunityMangaTurn: Equatable, Sendable {
    enum Style: String, CaseIterable, Sendable {
        case slide, pageFlip

        var title: String { self == .slide ? "滑动" : "翻页" }

        func effective(enabled: Bool, isPaged: Bool, reduceMotion: Bool) -> Self? {
            enabled && isPaged && !reduceMotion ? self : nil
        }
    }

    let from: ClosedRange<Int>
    let to: ClosedRange<Int>
    let travelsLeft: Bool
    let style: Style

    init?(from: ClosedRange<Int>, to: ClosedRange<Int>, rightToLeft: Bool, style: Style) {
        let forward = to.lowerBound > 0 && from.upperBound == to.lowerBound - 1
        let backward = from.lowerBound > 0 && to.upperBound == from.lowerBound - 1
        guard forward || backward else { return nil }
        self.init(from: from, to: to, travelsLeft: forward != rightToLeft, style: style)
    }

    /// Chapter indices reset to zero, so this requires an explicit forward chapter handoff.
    static func afterSinglePageChapter(
        to opening: ClosedRange<Int>, entryIndex: Int, rightToLeft: Bool, style: Style
    ) -> Self? {
        guard entryIndex == 0, opening.lowerBound == 0 else { return nil }
        return Self(from: 0...0, to: opening, travelsLeft: !rightToLeft, style: style)
    }

    private init(from: ClosedRange<Int>, to: ClosedRange<Int>, travelsLeft: Bool, style: Style) {
        self.from = from
        self.to = to
        self.travelsLeft = travelsLeft
        self.style = style
    }
}
