import Foundation

@main
struct CommunityMangaTurnChecks {
    static func main() throws {
        for style in CommunityMangaTurn.Style.allCases {
            try expect(style.effective(enabled: true, isPaged: true, reduceMotion: false) == style, "enabled styles survive in paged mode")
            try expect(style.effective(enabled: false, isPaged: true, reduceMotion: false) == nil, "the toggle disables either style")
            try expect(style.effective(enabled: true, isPaged: false, reduceMotion: false) == nil, "scrolling does not animate turns")
            try expect(style.effective(enabled: true, isPaged: true, reduceMotion: true) == nil, "reduce motion disables both styles")
        }
        try expect(CommunityMangaTurn.Style.allCases.map(\.rawValue) == ["slide", "pageFlip"], "both animation styles have stable storage keys")

        let cover = 0...0
        let spread = 1...2
        let nextSpread = 3...4
        let ltrNext = CommunityMangaTurn(from: cover, to: spread, rightToLeft: false, style: .slide)
        try expect(ltrNext?.travelsLeft == true && ltrNext?.from == cover && ltrNext?.to == spread,
                   "LTR goes forward from a single cover into a spread without losing its bounds")
        let ltrBack = CommunityMangaTurn(from: nextSpread, to: spread, rightToLeft: false, style: .pageFlip)
        try expect(ltrBack?.travelsLeft == false && ltrBack?.style == .pageFlip, "LTR backwards flips the other way between spreads")
        try expect(CommunityMangaTurn(from: spread, to: nextSpread, rightToLeft: true, style: .pageFlip)?.travelsLeft == false,
                   "RTL forward reverses the physical direction")
        try expect(CommunityMangaTurn(from: 1...1, to: cover, rightToLeft: true, style: .slide)?.travelsLeft == true,
                   "RTL back reverses the physical direction for individual pages too")
        try expect(CommunityMangaTurn(from: cover, to: nextSpread, rightToLeft: false, style: .slide) == nil,
                   "non-adjacent jumps do not animate")
        try expect(CommunityMangaTurn(from: spread, to: 2...3, rightToLeft: false, style: .pageFlip) == nil,
                   "reflowing a spread is not a turn")
        try expect(CommunityMangaTurn(from: spread, to: spread, rightToLeft: false, style: .pageFlip) == nil,
                   "retrying the same spread is not a turn")
        print("Community manga turn checks passed")
    }

    private static func expect(_ matches: Bool, _ reason: String) throws {
        if !matches { throw Failure(reason: reason) }
    }

    private struct Failure: Error, CustomStringConvertible {
        let reason: String
        var description: String { reason }
    }
}
