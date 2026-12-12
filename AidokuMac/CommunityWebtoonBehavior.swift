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

nonisolated enum CommunityWebtoonContinuation {
    static func isAtEnd(offset: CGFloat, maximum: CGFloat, height: CGFloat) -> Bool {
        height > 0 && offset >= maximum - 2
    }

    static func reachedLoadedEnd(pageCount: Int, lastVisible: Int?, lastLoaded: Bool, atScrollEnd: Bool) -> Bool {
        pageCount > 0 && lastVisible == pageCount - 1 && lastLoaded && atScrollEnd
    }

    /// Previewing the next image is safe as soon as the chapter end is near. Actual handoff
    /// still requires the decoded last page, decoded opening, and a scroll through the seam.
    static func shouldPreparePreview(pageCount: Int, lastVisible: Int?, bridgeVisible: Bool) -> Bool {
        guard pageCount > 0 else { return false }
        if bridgeVisible { return true }
        guard let lastVisible, (0..<pageCount).contains(lastVisible) else { return false }
        return lastVisible >= max(0, pageCount - 3)
    }

    struct Seam: Equatable {
        static let interstitialHeight: CGFloat = 96

        let cardTop: CGFloat
        let cardHeight: CGFloat
        let viewportHeight: CGFloat

        var showsEndOfArtwork: Bool {
            viewportHeight > 0 && cardTop.isFinite && cardTop <= viewportHeight + 2
        }

        var reachedOpening: Bool {
            showsEndOfArtwork && cardHeight > 0 && cardHeight.isFinite && cardTop + cardHeight <= 1
        }

        /// Carry only the distance already scrolled into the real opening image.
        func handoffOffset(openingHeight: CGFloat) -> CGFloat? {
            guard reachedOpening, openingHeight > 0, openingHeight.isFinite else { return nil }
            return min(max(0, -(cardTop + cardHeight)), max(0, openingHeight - 1))
        }
    }
}
