import Foundation

/// Describes an adjacent manual turn in the novel's UTF-16 offsets, independent of rendering.
nonisolated struct CommunityNovelPageTurn {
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

    func matches(displayed: NSRange?, incoming: NSRange) -> Bool {
        from == displayed && to == incoming
    }
}
