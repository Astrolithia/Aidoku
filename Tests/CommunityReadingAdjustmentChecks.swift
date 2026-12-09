import Foundation

@main
struct CommunityReadingAdjustmentChecks {
    static func main() throws {
        let preload = CommunityReadingAdjustment(bounds: 1...10)
        let font = CommunityReadingAdjustment(bounds: 10...44)
        let padding = CommunityReadingAdjustment(bounds: 0...88, step: 4)
        let lineHeight = CommunityReadingAdjustment(bounds: 10...25)
        try expect(preload.adjusted(1, increasing: false) == 1 && preload.adjusted(10, increasing: true) == 10,
                   "preload does not leave its original range")
        try expect(font.adjusted(17, increasing: false) == 16 && font.adjusted(43, increasing: true) == 44,
                   "font size still moves one point at a time")
        try expect(padding.adjusted(24, increasing: true) == 28 && padding.adjusted(2, increasing: false) == 0,
                   "margins still move four points and clamp arbitrary saved values")
        try expect(padding.adjusted(86, increasing: true) == 88, "the upper bound remains reachable without overshooting")
        let original = CommunityReadingAdjustment.lineHeightTenths(1.3)
        let increased = lineHeight.adjusted(original, increasing: true)
        try expect(original == 13 && Double(increased) / 10 == 1.4, "line height preserves the stored units and adjusts one tenth")
        try expect(lineHeight.adjusted(25, increasing: true) == 25 && lineHeight.adjusted(10, increasing: false) == 10,
                   "line height stops exactly at 1.0 and 2.5")
        try expect(CommunityReadingAdjustment.lineHeightTenths(.nan) == 13, "a bad saved decimal safely displays the default")
        print("Community reading adjustment checks passed")
    }

    private static func expect(_ matches: Bool, _ reason: String) throws {
        if !matches { throw Failure(reason: reason) }
    }

    private struct Failure: Error, CustomStringConvertible {
        let reason: String
        var description: String { reason }
    }
}
