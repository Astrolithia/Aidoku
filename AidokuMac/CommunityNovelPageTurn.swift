import Foundation

/// Describes an adjacent manual turn in the novel's UTF-16 offsets, independent of rendering.
nonisolated struct CommunityNovelPageTurn: Equatable {
    let from: NSRange
    let to: NSRange
    let curlsFromRight: Bool

    init?(from: NSRange, to: NSRange, rightToLeft: Bool) {
        guard from.location >= 0, to.location >= 0, from.location != NSNotFound, to.location != NSNotFound,
              from.length > 0, to.length > 0, from.location != to.location else { return nil }
        let forward = from.location < to.location
        guard forward ? to.location - from.location == from.length : from.location - to.location == to.length else { return nil }
        self.from = from
        self.to = to
        curlsFromRight = forward != rightToLeft
    }

    static func fromEdge(
        _ side: CommunityMangaTurnInput.Side, horizontal: CGFloat, vertical: CGFloat,
        pageIndex: Int, ranges: [NSRange], rightToLeft: Bool
    ) -> Self? {
        guard ranges.indices.contains(pageIndex),
              CommunityMangaTurnInput.dragSide(horizontal: horizontal, vertical: vertical) == side else { return nil }
        let target = pageIndex + side.pageOffset(rightToLeft: rightToLeft)
        guard ranges.indices.contains(target) else { return nil }
        return Self(from: ranges[pageIndex], to: ranges[target], rightToLeft: rightToLeft)
    }

    func matches(displayed: NSRange?, incoming: NSRange) -> Bool {
        from == displayed && to == incoming
    }
}
