import Foundation

@main
struct CommunityMangaTagsChecks {
    static func main() throws {
        try expect(CommunityMangaTags.displayNames(nil).isEmpty && CommunityMangaTags.displayNames(["", " \n"]).isEmpty,
                   "no label section is needed when the source has no displayable tags")
        try expect(CommunityMangaTags.displayNames([" 奇幻\n", "冒险", "奇幻", "  Slice of Life "]) == ["奇幻", "冒险", "Slice of Life"],
                   "clean and deduplicate source tags without changing their order or internal wording")

        let sourceMatches = ["奇幻": "genre:fantasy"]
        let link = CommunityMangaTags.search(for: " 奇幻 ") { sourceMatches[$0] }
        try expect(link?.title == "奇幻" && link?.filters == ["genre:fantasy"],
                   "keep the actual source filter instead of treating the tag name as a keyword")
        try expect(CommunityMangaTags.search(for: "未知") { sourceMatches[$0] } == nil
                   && CommunityMangaTags.search(for: " ") { _ in "should-not-link" } == nil,
                   "unsupported and blank tags never become browse links")

        typealias Search = CommunityMangaDetailsSearch<String>
        let makeFilter: (String, String) -> String = { "\($0)=\($1)" }
        let author = Search.credit(" 作者甲 ", role: .author, supported: true, makeFilter: makeFilter)
        let artist = Search.credit("作者乙", role: .artist, supported: true, makeFilter: makeFilter)
        try expect(author?.filters == ["author=作者甲"] && author?.resultTitle == "作者：作者甲"
                   && artist?.filters == ["artist=作者乙"], "source-only author and artist actions retain their real filters")
        try expect(Search.credit("作者甲", role: .author, supported: false, makeFilter: makeFilter) == nil
                   && Search.credit(" ", role: .author, supported: true, makeFilter: makeFilter) == nil,
                   "unsupported names or blank inputs never produce a source-only filter")

        let sizes = [CGSize(width: 40, height: 20), CGSize(width: 50, height: 22), CGSize(width: 70, height: 19)]
        let wrapped = CommunityMangaTagLayout(sizes: sizes, width: 96)
        try expect(wrapped.frames.map(\.origin) == [.zero, CGPoint(x: 46, y: 0), CGPoint(x: 0, y: 28)]
                   && wrapped.size == CGSize(width: 96, height: 47),
                   "tags that exactly fit stay together; the next row uses the tallest chip in the prior row")
        let wide = CommunityMangaTagLayout(sizes: sizes, width: nil)
        try expect(wide.frames.map(\.minY) == [0, 0, 0] && wide.size == CGSize(width: 172, height: 22),
                   "without a width constraint the tags use one row at their natural widths")
        let narrow = CommunityMangaTagLayout(sizes: [CGSize(width: 320, height: 36), CGSize(width: 32, height: 19)], width: 100)
        try expect(narrow.frames[0].width == 100 && narrow.frames[1].origin == CGPoint(x: 0, y: 42),
                   "a long tag stays within the available width and leaves room for the following row")
        print("Community manga tags checks passed")
    }

    private static func expect(_ condition: Bool, _ reason: String) throws {
        if !condition { throw Failure(reason: reason) }
    }

    private struct Failure: Error {
        let reason: String
    }
}
