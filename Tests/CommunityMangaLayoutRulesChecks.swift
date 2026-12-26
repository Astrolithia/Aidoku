import Foundation

@main
struct CommunityMangaLayoutRulesChecks {
    static func main() throws {
        typealias Rules = CommunityMangaLayoutRules
        let portrait = CGSize(width: 900, height: 1350)
        let wide = CGSize(width: 1800, height: 1200)
        let longPanel = CGSize(width: 800, height: 2700)
        let longStrip = CGSize(width: 800, height: 5400)
        try expect(Rules.isWidePage(wide) && !Rules.isWidePage(portrait) && !Rules.isWidePage(.zero),
                   "wide artwork and ordinary upright artwork have different pairing rules")
        try expect(Rules.detectMode(in: [wide, portrait, portrait]) == .rightToLeft && Rules.detectMode(in: []) == .rightToLeft,
                   "ordinary manga and inconclusive probes default to right-to-left paging")
        try expect(Rules.detectMode(in: [wide, longPanel, longPanel]) == .webtoon
                   && Rules.detectMode(in: [longStrip]) == .webtoon,
                   "a cover doesn't hide a chapter of long panels; one very tall strip is enough")
        try expect(Rules.detectMode(in: [portrait, portrait, longPanel]) == .rightToLeft,
                   "one moderately tall insert doesn't force an ordinary chapter into Webtoon mode")

        let singles: Set<Int> = [2, 5]
        let expected = [0...1, 0...1, 2...2, 3...4, 3...4, 5...5, 6...7, 6...7, 8...8]
        let actual = expected.indices.map {
            Rules.spread(containing: $0, pageCount: expected.count, pairPages: true, singlePages: singles, firstPageAlone: false)
        }
        try expect(actual == expected, "isolated wide or manual pages restart pairing without dropping a page")
        try expect(Rules.spread(containing: 1, pageCount: 4, pairPages: true, singlePages: [1], firstPageAlone: true) == 1...1
                   && Rules.spread(containing: 2, pageCount: 4, pairPages: true, singlePages: [1], firstPageAlone: true) == 2...3,
                   "first-page-alone and the independent exceptions coexist")
        try expect(Rules.spread(containing: 3, pageCount: 6, pairPages: false, singlePages: [], firstPageAlone: false) == 3...3,
                   "explicit single-page layout is never forced into pairs")
        // A long press can target either side of a spread, including in RTL.
        // Rebuilding from that page must not lose its old partner or pair a wide image.
        for firstAlone in [false, true] {
            let wide: Set<Int> = [5]
            func ranges(_ marked: Set<Int>) -> [ClosedRange<Int>] {
                (0..<9).map {
                    Rules.spread(containing: $0, pageCount: 9, pairPages: true,
                                 singlePages: wide.union(marked), firstPageAlone: firstAlone)
                }
            }
            let original = ranges([])
            for index in original.indices where original[index].count == 2 {
                var marked: Set<Int> = [index]
                let updated = ranges(marked)
                try expect(updated[index] == index...index && updated[5] == 5...5,
                           "the pressed page and wide art are independent singles")
                let spreads = updated.enumerated().compactMap { $0.offset == $0.element.lowerBound ? $0.element : nil }
                try expect(spreads.flatMap(Array.init) == Array(original.indices)
                           && spreads.allSatisfy { range in range.allSatisfy { updated[$0] == range } },
                           "forward and backward navigation agree and visit every page once")
                marked.remove(index)
                try expect(ranges(marked) == original, "unmarking restores the original pairs")
            }
        }
        print("Community manga layout rules checks passed")
    }

    private static func expect(_ condition: Bool, _ reason: String) throws {
        if !condition { throw Failure(reason: reason) }
    }

    private struct Failure: Error {
        let reason: String
    }
}
