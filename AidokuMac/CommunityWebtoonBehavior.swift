import Foundation

nonisolated enum CommunityWebtoonLayout {
    enum Orientation: String, CaseIterable {
        case both, portrait, landscape

        var title: String {
            switch self {
            case .both: "横向和纵向"
            case .portrait: "仅纵向"
            case .landscape: "仅横向"
            }
        }
    }

    static let pillarboxRange = 5...95
    static let defaultPillarbox = 15

    static func pageWidth(in viewport: CGSize, pillarbox: Bool, amount: Int, orientation: Orientation) -> CGFloat {
        // Apply the upstream percentage to the normal Mac column, not to the window's surplus space.
        let normalWidth = max(1, min(viewport.width - 16, 760))
        let current: Orientation = viewport.height > viewport.width ? .portrait : .landscape
        guard pillarbox, orientation == .both || orientation == current else { return normalWidth }
        let percent = min(max(amount, pillarboxRange.lowerBound), pillarboxRange.upperBound)
        return max(1, normalWidth * CGFloat(100 - percent) / 100)
    }
}

nonisolated enum CommunityWebtoonAutoScroll {
    enum ButtonSide: String, CaseIterable {
        case left, right

        var title: String { self == .left ? "左下角" : "右下角" }
    }

    static let speedRange = 1...10
    static let defaultSpeed = 5

    static func distance(elapsed: TimeInterval, speed: Int) -> CGFloat {
        guard elapsed.isFinite, elapsed > 0 else { return 0 }
        let level = min(max(speed, speedRange.lowerBound), speedRange.upperBound)
        // Match Aidoku's points per second; don't jump ahead after a missed or blocked frame.
        return CGFloat(level * 100) * min(elapsed, 0.05)
    }

    static func shouldMove(isPlaying: Bool, isManualScrolling: Bool, hasLoadedTopPage: Bool, isZoomed: Bool) -> Bool {
        isPlaying && !isManualScrolling && hasLoadedTopPage && !isZoomed
    }
}

/// Convert viewport-relative pointer translation into incremental, content-following scroll steps.
nonisolated struct CommunityWebtoonGrab {
    static let minimumDistance: CGFloat = 8

    private var vertical: Bool?
    private var lastY: CGFloat = 0

    mutating func scrollDelta(for translation: CGSize) -> CGFloat? {
        let x = abs(translation.width)
        let y = abs(translation.height)
        guard x.isFinite, y.isFinite else { return nil }
        if vertical == nil {
            guard max(x, y) >= Self.minimumDistance else { return nil }
            vertical = y > x
        }
        guard vertical == true else { return nil }
        let delta = lastY - translation.height
        lastY = translation.height
        return delta
    }
}
