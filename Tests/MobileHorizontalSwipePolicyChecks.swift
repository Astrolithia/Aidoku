import CoreGraphics
import Foundation

@main
struct MobileHorizontalSwipePolicyChecks {
    enum LibraryScope: Equatable {
        case all, updates, local, history, category(String)
    }

    enum BrowseTab: Equatable {
        case sources, mihon, updates, komga, kavita, suwayomi, opds
    }

    static func main() {
        let policy = MobileHorizontalSwipePolicy()

        // 1. Horizontal dominance detection
        precondition(policy.horizontalStep(translation: .init(width: -20, height: 4), velocity: .init(width: -300, height: 40)) == 1)
        precondition(policy.horizontalStep(translation: .init(width: 20, height: 4), velocity: .init(width: 300, height: 40)) == -1)
        precondition(policy.horizontalStep(translation: .init(width: -20, height: -30), velocity: .init(width: -120, height: -260)) == nil)
        precondition(policy.horizontalStep(translation: .init(width: -10, height: -10), velocity: .init(width: -100, height: -100)) == nil)
        precondition(policy.horizontalStep(translation: .init(width: -18, height: 2), velocity: .zero) == 1)
        precondition(policy.horizontalStep(translation: .init(width: 18, height: 2), velocity: .zero) == -1)

        // 2. Commit threshold & velocity rules + opposing flick cancellation
        precondition(policy.committedStep(translationX: -60, velocityX: -50, canStepBackward: true, canStepForward: true) == 1)
        precondition(policy.committedStep(translationX: -15, velocityX: -500, canStepBackward: true, canStepForward: true) == 1)
        precondition(policy.committedStep(translationX: -70, velocityX: 300, canStepBackward: true, canStepForward: true) == nil)
        precondition(policy.committedStep(translationX: 60, velocityX: 50, canStepBackward: true, canStepForward: true) == -1)
        precondition(policy.committedStep(translationX: 15, velocityX: 500, canStepBackward: true, canStepForward: true) == -1)
        precondition(policy.committedStep(translationX: 70, velocityX: -300, canStepBackward: true, canStepForward: true) == nil)
        precondition(policy.committedStep(translationX: -30, velocityX: -150, canStepBackward: true, canStepForward: true) == nil)
        precondition(policy.committedStep(translationX: -80, velocityX: -600, canStepBackward: true, canStepForward: false) == nil)
        precondition(policy.committedStep(translationX: 80, velocityX: 600, canStepBackward: false, canStepForward: true) == nil)

        // 3. Damped preview offset clamping & boundary lock
        precondition(policy.dampedOffset(for: -100, canStepBackward: true, canStepForward: false) == 0)
        precondition(policy.dampedOffset(for: 100, canStepBackward: false, canStepForward: true) == 0)
        let leftPreview = policy.dampedOffset(for: -200, canStepBackward: true, canStepForward: true)
        precondition(leftPreview < 0 && abs(leftPreview) < policy.maxDragPreviewOffset)
        let rightPreview = policy.dampedOffset(for: 200, canStepBackward: true, canStepForward: true)
        precondition(rightPreview > 0 && rightPreview < policy.maxDragPreviewOffset)

        // 4. Adjacent item traversal for Library (全部 -> 本地 -> 历史 -> 分类)
        let libraryScopes: [LibraryScope] = [.all, .local, .history, .category("连载中")]
        precondition(MobileHorizontalSwipePolicy.adjacentItem(in: libraryScopes, from: .all, step: -1) == nil)
        precondition(MobileHorizontalSwipePolicy.adjacentItem(in: libraryScopes, from: .all, step: 1) == .local)
        precondition(MobileHorizontalSwipePolicy.adjacentItem(in: libraryScopes, from: .local, step: 1) == .history)
        precondition(MobileHorizontalSwipePolicy.adjacentItem(in: libraryScopes, from: .history, step: -1) == .local)
        precondition(MobileHorizontalSwipePolicy.adjacentItem(in: libraryScopes, from: .history, step: 1) == .category("连载中"))
        precondition(MobileHorizontalSwipePolicy.adjacentItem(in: libraryScopes, from: .category("连载中"), step: 1) == nil)

        // 5. Adjacent item traversal for Browse (全部图源 -> Mihon扩展 -> Komga -> Kavita -> Suwayomi -> OPDS)
        let browseTabs: [BrowseTab] = [.sources, .mihon, .komga, .kavita, .suwayomi, .opds]
        precondition(MobileHorizontalSwipePolicy.adjacentItem(in: browseTabs, from: .sources, step: -1) == nil)
        precondition(MobileHorizontalSwipePolicy.adjacentItem(in: browseTabs, from: .sources, step: 1) == .mihon)
        precondition(MobileHorizontalSwipePolicy.adjacentItem(in: browseTabs, from: .mihon, step: 1) == .komga)
        precondition(MobileHorizontalSwipePolicy.adjacentItem(in: browseTabs, from: .komga, step: 1) == .kavita)
        precondition(MobileHorizontalSwipePolicy.adjacentItem(in: browseTabs, from: .kavita, step: 1) == .suwayomi)
        precondition(MobileHorizontalSwipePolicy.adjacentItem(in: browseTabs, from: .suwayomi, step: 1) == .opds)
        precondition(MobileHorizontalSwipePolicy.adjacentItem(in: browseTabs, from: .opds, step: 1) == nil)
        precondition(MobileHorizontalSwipePolicy.adjacentItem(in: browseTabs, from: .opds, step: -1) == .suwayomi)

        // 6. Continuous pill indicator interpolation & nearest index
        let segments: [MobileHorizontalSwipePolicy.IndicatorSegment] = [
            .init(minX: 0, width: 84),
            .init(minX: 92, width: 68),
            .init(minX: 168, width: 52),
        ]
        precondition(MobileHorizontalSwipePolicy.interpolatedIndicator(segments: segments, progress: -0.5) == segments[0])
        precondition(MobileHorizontalSwipePolicy.interpolatedIndicator(segments: segments, progress: 0.0) == segments[0])
        let mid01 = MobileHorizontalSwipePolicy.interpolatedIndicator(segments: segments, progress: 0.5)!
        precondition(abs(mid01.minX - 46) < 0.001 && abs(mid01.width - 76) < 0.001)
        precondition(MobileHorizontalSwipePolicy.interpolatedIndicator(segments: segments, progress: 1.0) == segments[1])
        precondition(MobileHorizontalSwipePolicy.interpolatedIndicator(segments: segments, progress: 2.8) == segments[2])
        precondition(MobileHorizontalSwipePolicy.nearestIndex(progress: 0.49, count: 3) == 0)
        precondition(MobileHorizontalSwipePolicy.nearestIndex(progress: 0.51, count: 3) == 1)
        precondition(MobileHorizontalSwipePolicy.nearestIndex(progress: 5.0, count: 3) == 2)

        // 7. Hero ambient backdrop opacity curve
        precondition(abs(MobileHorizontalSwipePolicy.heroBackdropOpacity(progress: 0) - 1.0) < 0.001)
        precondition(MobileHorizontalSwipePolicy.heroBackdropOpacity(progress: 0.5) > 0.3 && MobileHorizontalSwipePolicy.heroBackdropOpacity(progress: 0.5) < 0.5)
        precondition(MobileHorizontalSwipePolicy.heroBackdropOpacity(progress: 1.0) == 0)

        // 8. Lazy page mounting on drag vs resting
        precondition(MobileHorizontalSwipePolicy.shouldMountPage(index: 0, activeIndex: 0, progress: 0, visited: false, preloadAdjacent: false))
        precondition(!MobileHorizontalSwipePolicy.shouldMountPage(index: 1, activeIndex: 0, progress: 0, visited: false, preloadAdjacent: false))
        precondition(MobileHorizontalSwipePolicy.shouldMountPage(index: 1, activeIndex: 0, progress: 0.1, visited: false, preloadAdjacent: false))
        precondition(MobileHorizontalSwipePolicy.shouldMountPage(index: 1, activeIndex: 0, progress: 0, visited: false, preloadAdjacent: true))
        precondition(MobileHorizontalSwipePolicy.shouldMountPage(index: 3, activeIndex: 0, progress: 0, visited: true, preloadAdjacent: false))

        print("PASS: horizontal swipe dominance, thresholds, boundary damping, continuous pill interpolation, hero fade, lazy mount, and Library/Browse tab traversal")
    }
}
