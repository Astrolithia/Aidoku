import Foundation
#if canImport(CoreGraphics)
import CoreGraphics
#endif

nonisolated enum CommunityMangaTurnInput {
    enum Side: Equatable, Sendable {
        case left, right

        func pageOffset(rightToLeft: Bool) -> Int {
            (self == .right) != rightToLeft ? 1 : -1
        }
    }

    static func clickSide(at x: CGFloat, in readingBounds: CGRect) -> Side? {
        guard readingBounds.width > 0 else { return nil }
        let fraction = (x - readingBounds.minX) / readingBounds.width
        if fraction < 0.3 { return .left }
        if fraction >= 0.7 { return .right }
        return nil
    }

    static func canAdvanceChapter(from spread: ClosedRange<Int>, pageCount: Int, offset: Int, isLoaded: Bool) -> Bool {
        offset > 0 && isLoaded && pageCount > 0 && spread.lowerBound >= 0 && spread.upperBound == pageCount - 1
    }

    static func dragSide(horizontal: CGFloat, vertical: CGFloat) -> Side? {
        guard abs(horizontal) >= 10, abs(horizontal) > abs(vertical) * 1.25 else { return nil }
        return horizontal < 0 ? .right : .left
    }

    static func dragProgress(horizontal: CGFloat, width: CGFloat, from side: Side) -> CGFloat {
        guard width > 0 else { return 0 }
        let distance = side == .right ? -horizontal : horizontal
        return min(max(distance / width, 0), 1)
    }

    static func commitsDrag(horizontal: CGFloat, predicted: CGFloat, width: CGFloat, from side: Side) -> Bool {
        let actual = dragProgress(horizontal: horizontal, width: width, from: side)
        let ending = dragProgress(horizontal: predicted, width: width, from: side)
        return actual >= 0.27 || (actual >= 0.07 && ending >= 0.4)
    }
}
