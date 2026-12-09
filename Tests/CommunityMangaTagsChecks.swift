import Foundation

@main
struct CommunityMangaTagsChecks {
    static func main() throws {
        try expect(CommunityMangaTags.displayNames(nil).isEmpty && CommunityMangaTags.displayNames(["", " \n"]).isEmpty,
                   "no label section is needed when the source has no displayable tags")
        try expect(CommunityMangaTags.displayNames([" 奇幻\n", "冒险", "奇幻", "  Slice of Life "]) == ["奇幻", "冒险", "Slice of Life"],
                   "clean and deduplicate source tags without changing their order or internal wording")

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
