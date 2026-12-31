import CoreGraphics
import Foundation

/// Pure directional swipe & continuous paging math shared by Library and Browse pagers.
struct MobileHorizontalSwipePolicy: Equatable, Sendable {
    struct IndicatorSegment: Equatable, Sendable {
        let minX: CGFloat
        let width: CGFloat
    }

    var dominanceRatio: CGFloat = 1.35
    var distanceThreshold: CGFloat = 52
    var velocityThreshold: CGFloat = 420
    var maxDragPreviewOffset: CGFloat = 72

    /// Returns `+1` (advance / swipe left) or `-1` (go back / swipe right)
    /// only when horizontal movement clearly dominates vertical movement.
    func horizontalStep(translation: CGSize, velocity: CGSize) -> Int? {
        let vx = abs(velocity.width)
        let vy = abs(velocity.height)
        if vx > 1 || vy > 1 {
            guard vx > vy * dominanceRatio else { return nil }
            return velocity.width < 0 ? 1 : -1
        }
        let dx = abs(translation.width)
        let dy = abs(translation.height)
        guard dx > 1, dx > dy * dominanceRatio else { return nil }
        return translation.width < 0 ? 1 : -1
    }

    /// Resolves whether a completed horizontal pan commits to the next (`+1`) or previous (`-1`) tab.
    func committedStep(
        translationX: CGFloat,
        velocityX: CGFloat,
        canStepBackward: Bool,
        canStepForward: Bool
    ) -> Int? {
        if (translationX <= -distanceThreshold || velocityX <= -velocityThreshold),
           velocityX <= 120,
           canStepForward {
            return 1
        }
        if (translationX >= distanceThreshold || velocityX >= velocityThreshold),
           velocityX >= -120,
           canStepBackward {
            return -1
        }
        return nil
    }

    /// Softly damped horizontal preview offset clamped to `maxDragPreviewOffset`.
    func dampedOffset(
        for translationX: CGFloat,
        canStepBackward: Bool,
        canStepForward: Bool
    ) -> CGFloat {
        if translationX < 0 && !canStepForward { return 0 }
        if translationX > 0 && !canStepBackward { return 0 }
        let limit = maxDragPreviewOffset
        guard limit > 0 else { return 0 }
        let magnitude = abs(translationX)
        let damped = limit * (1 - exp(-magnitude / (limit * 2.2)))
        return translationX < 0 ? -damped : damped
    }

    /// Returns the adjacent item in `items` relative to `current` by `step` (`-1` or `+1`).
    static func adjacentItem<T: Equatable>(in items: [T], from current: T, step: Int) -> T? {
        guard step == -1 || step == 1,
              let index = items.firstIndex(of: current) else { return nil }
        let nextIndex = index + step
        guard items.indices.contains(nextIndex) else { return nil }
        return items[nextIndex]
    }

    /// Clamps continuous page progress to `[0, max(0, count - 1)]`.
    static func clampedProgress(_ progress: CGFloat, count: Int) -> CGFloat {
        guard count > 1 else { return 0 }
        return min(max(progress, 0), CGFloat(count - 1))
    }

    /// Nearest page index for a continuous pager progress value.
    static func nearestIndex(progress: CGFloat, count: Int) -> Int {
        guard count > 0 else { return 0 }
        let clamped = clampedProgress(progress, count: count)
        return min(max(Int(clamped.rounded()), 0), count - 1)
    }

    /// Linearly interpolates the active pill indicator frame (`minX` and `width`) across adjacent pills.
    static func interpolatedIndicator(
        segments: [IndicatorSegment],
        progress: CGFloat
    ) -> IndicatorSegment? {
        guard !segments.isEmpty else { return nil }
        let clamped = clampedProgress(progress, count: segments.count)
        let lower = Int(floor(clamped))
        let upper = min(segments.count - 1, lower + 1)
        let fraction = clamped - CGFloat(lower)
        let a = segments[lower]
        let b = segments[upper]
        return IndicatorSegment(
            minX: a.minX + (b.minX - a.minX) * fraction,
            width: a.width + (b.width - a.width) * fraction
        )
    }

    /// Smoothly fades out the page-0 Hero ambient backdrop as the user swipes away from index 0.
    static func heroBackdropOpacity(progress: CGFloat) -> Double {
        let clamped = max(0, Double(progress))
        return max(0, min(1, 1.0 - clamped * 1.15))
    }

    /// Determines whether a lazy pager page should be mounted right now.
    /// Avoids triggering remote network loads on distant tabs while ensuring immediate
    /// visual continuity as soon as the user begins dragging toward a neighboring tab.
    static func shouldMountPage(
        index: Int,
        activeIndex: Int,
        progress: CGFloat,
        visited: Bool,
        preloadAdjacent: Bool
    ) -> Bool {
        if visited || index == activeIndex {
            return true
        }
        if preloadAdjacent && abs(index - activeIndex) <= 1 {
            return true
        }
        return abs(progress - CGFloat(index)) < 0.96
    }
}
