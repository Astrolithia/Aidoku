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

nonisolated enum CommunityReaderChapterEntry {
    case resume, fromBeginning, autoScroll

    var usesSavedPosition: Bool { self == .resume }
    var startsPlayback: Bool { self == .autoScroll }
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

    static func loadRange(visible: ClosedRange<Int>, pageCount: Int, online: Bool, isPlaying: Bool) -> ClosedRange<Int>? {
        guard pageCount > 0, visible.lowerBound >= 0, visible.upperBound < pageCount else { return nil }
        let behind = online ? 0 : 1
        let ahead = !online || isPlaying ? 1 : 0
        return max(0, visible.lowerBound - behind)...min(pageCount - 1, visible.upperBound + ahead)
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

/// A new manual gesture must begin while already at the loaded end of the chapter.
nonisolated struct CommunityWebtoonContinuation {
    enum WheelPhase {
        case began, changed, ended, discrete, momentum
    }

    enum EndAction: Equatable {
        case none, pause, advance
    }

    static let inputThreshold: CGFloat = 22
    static let wheelBurstGap: TimeInterval = 0.23
    private var grabDistance: CGFloat?
    private var wheelDistance: CGFloat?
    private var lastDiscreteWheel: TimeInterval?

    static func isAtEnd(offset: CGFloat, maximum: CGFloat, height: CGFloat) -> Bool {
        height > 0 && offset >= maximum - 2
    }

    static func reachedLoadedEnd(pageCount: Int, lastVisible: Int?, lastLoaded: Bool, atScrollEnd: Bool) -> Bool {
        pageCount > 0 && lastVisible == pageCount - 1 && lastLoaded && atScrollEnd
    }

    static func endAction(
        isPlaying: Bool, atLoadedEnd: Bool, hasNext: Bool, isInteracting: Bool
    ) -> EndAction {
        guard isPlaying, atLoadedEnd, !isInteracting else { return .none }
        return hasNext ? .advance : .pause
    }

    mutating func grab(delta: CGFloat, canAdvance: Bool) -> Bool {
        if grabDistance == nil { grabDistance = canAdvance ? 0 : -.infinity }
        return Self.push(delta, while: canAdvance, distance: &grabDistance)
    }

    mutating func endGrab() { grabDistance = nil }

    mutating func wheel(phase: WheelPhase, down: CGFloat, timestamp: TimeInterval, canAdvance: Bool) -> Bool {
        switch phase {
        case .began:
            wheelDistance = canAdvance ? 0 : nil
        case .changed:
            break
        case .ended:
            wheelDistance = nil
            return false
        case .discrete:
            guard down != 0 else { return false }
            let previous = lastDiscreteWheel
            lastDiscreteWheel = timestamp
            // Treat a burst of wheel notches as one downward operation, just like one trackpad gesture.
            return canAdvance && down > 0 && (previous.map { timestamp - $0 >= Self.wheelBurstGap } ?? true)
        case .momentum:
            return false
        }
        return Self.push(down, while: canAdvance, distance: &wheelDistance)
    }

    private static func push(_ down: CGFloat, while canAdvance: Bool, distance: inout CGFloat?) -> Bool {
        guard let current = distance, current.isFinite else { return false }
        guard canAdvance, down >= 0 else { distance = -.infinity; return false }
        let next = current + down
        guard next >= inputThreshold else { distance = next; return false }
        distance = -.infinity
        return true
    }
}
