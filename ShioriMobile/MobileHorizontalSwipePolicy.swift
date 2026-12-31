import CoreGraphics
import Foundation

/// Pure directional swipe policy shared by Library scope switching and Browse tab switching.
struct MobileHorizontalSwipePolicy: Equatable, Sendable {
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
}
