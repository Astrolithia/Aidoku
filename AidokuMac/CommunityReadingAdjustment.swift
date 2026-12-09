import Foundation

nonisolated struct CommunityReadingAdjustment {
    let bounds: ClosedRange<Int>
    var step = 1

    func clamped(_ value: Int) -> Int { min(max(value, bounds.lowerBound), bounds.upperBound) }

    func adjusted(_ value: Int, increasing: Bool) -> Int {
        let (next, overflow) = clamped(value).addingReportingOverflow(increasing ? step : -step)
        if overflow { return increasing ? bounds.upperBound : bounds.lowerBound }
        return clamped(next)
    }

    // Stepping in integer tenths avoids accumulating Double rounding error at the limits.
    static func lineHeightTenths(_ value: Double) -> Int {
        guard value.isFinite else { return 13 }
        return Int((min(max(value, 1), 2.5) * 10).rounded())
    }
}
