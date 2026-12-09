import Foundation

@main
struct CommunityNovelPageTurnChecks {
    static func main() throws {
        let first = NSRange(location: 0, length: 275)
        let second = NSRange(location: 275, length: 181)
        let third = NSRange(location: 456, length: 223)
        let next = CommunityNovelPageTurn(from: first, to: second, rightToLeft: false)
        try expect(next?.curlsFromRight == true, "LTR forward curls from the right side")
        try expect(CommunityNovelPageTurn(from: second, to: first, rightToLeft: false)?.curlsFromRight == false,
                   "LTR backward curls from the other side")
        try expect(CommunityNovelPageTurn(from: first, to: second, rightToLeft: true)?.curlsFromRight == false
                   && CommunityNovelPageTurn(from: second, to: first, rightToLeft: true)?.curlsFromRight == true,
                   "novel RTL independently reverses both directions")
        try expect(next?.matches(displayed: first, incoming: second) == true
                   && next?.matches(displayed: nil, incoming: second) == false
                   && next?.matches(displayed: second, incoming: second) == false
                   && next?.matches(displayed: first, incoming: third) == false,
                   "the renderer only animates when the requested endpoints match both snapshots")
        try expect(CommunityNovelPageTurn(from: first, to: third, rightToLeft: false) == nil,
                   "jumps across several pages do not curl")
        try expect(CommunityNovelPageTurn(from: second, to: second, rightToLeft: false) == nil
                   && CommunityNovelPageTurn(from: second, to: NSRange(location: 275, length: 190), rightToLeft: false) == nil,
                   "the same offset after reflow is not a turn")
        try expect(CommunityNovelPageTurn(from: first, to: NSRange(location: 274, length: 181), rightToLeft: false) == nil
                   && CommunityNovelPageTurn(from: first, to: NSRange(location: 275, length: 0), rightToLeft: false) == nil
                   && CommunityNovelPageTurn(from: first, to: NSRange(location: NSNotFound, length: 1), rightToLeft: false) == nil,
                   "overlapping or invalid page ranges do not animate")
        let pages = [first, second, third]
        try expect(CommunityNovelPageTurn.fromEdge(.right, horizontal: -85, vertical: 5, pageIndex: 1,
                                                  ranges: pages, rightToLeft: false)?.to == third,
                   "pulling in from the right advances an LTR novel")
        try expect(CommunityNovelPageTurn.fromEdge(.right, horizontal: -85, vertical: 5, pageIndex: 1,
                                                  ranges: pages, rightToLeft: true)?.to == first,
                   "the same edge goes back in RTL rather than selecting the wrong page")
        try expect(CommunityNovelPageTurn.fromEdge(.left, horizontal: -85, vertical: 5, pageIndex: 1,
                                                  ranges: pages, rightToLeft: false) == nil
                   && CommunityNovelPageTurn.fromEdge(.left, horizontal: 12, vertical: 35, pageIndex: 1,
                                                      ranges: pages, rightToLeft: false) == nil,
                   "outward and vertical drags don't turn from a novel edge")
        try expect(CommunityNovelPageTurn.fromEdge(.right, horizontal: -85, vertical: 5, pageIndex: 2,
                                                  ranges: pages, rightToLeft: false) == nil,
                   "dragging on the final novel page cannot jump chapters")
        print("Community novel page turn and edge drag checks passed")
    }

    private static func expect(_ matches: Bool, _ reason: String) throws {
        if !matches { throw Failure(reason: reason) }
    }

    private struct Failure: Error, CustomStringConvertible {
        let reason: String
        var description: String { reason }
    }
}
