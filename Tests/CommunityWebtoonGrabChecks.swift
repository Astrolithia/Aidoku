import Foundation

@main
struct CommunityWebtoonGrabChecks {
    static func main() throws {
        var grab = CommunityWebtoonGrab()
        try expect(grab.scrollDelta(for: CGSize(width: 2, height: 5)) == nil, "small movement remains a click")
        try expect(grab.scrollDelta(for: CGSize(width: 1, height: -12)) == 12, "dragging the picture up reveals content below")
        try expect(grab.scrollDelta(for: CGSize(width: 2, height: -39)) == 27, "later positions yield incremental travel")
        try expect(grab.scrollDelta(for: CGSize(width: 42, height: -34)) == -5,
                   "vertical intent stays locked and reversing direction moves immediately")
        try expect(grab.scrollDelta(for: CGSize(width: 42, height: -34)) == 0, "stationary pointer does not move the viewport")

        grab = CommunityWebtoonGrab()
        try expect(grab.scrollDelta(for: CGSize(width: 1, height: 15)) == -15,
                   "a fresh drag downward scrolls toward the top without carrying the previous drag")

        var horizontal = CommunityWebtoonGrab()
        try expect(horizontal.scrollDelta(for: CGSize(width: 18, height: 11)) == nil
                   && horizontal.scrollDelta(for: CGSize(width: 18, height: 41)) == nil,
                   "a gesture that started horizontally doesn't take over vertical scrolling")

        var invalid = CommunityWebtoonGrab()
        try expect(invalid.scrollDelta(for: CGSize(width: 0, height: CGFloat.infinity)) == nil
                   && invalid.scrollDelta(for: CGSize(width: 0, height: -8)) == 8,
                   "invalid coordinates don't prevent a later valid drag")
        print("Community Webtoon grab checks passed")
    }

    private static func expect(_ condition: Bool, _ reason: String) throws {
        if !condition { throw Failure(reason: reason) }
    }

    private struct Failure: Error {
        let reason: String
    }
}
