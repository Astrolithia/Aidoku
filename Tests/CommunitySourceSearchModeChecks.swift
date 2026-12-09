import Foundation

@main
struct CommunitySourceSearchModeChecks {
    static func main() throws {
        let copyManga = CommunitySourceSearchMode(hasFilters: true, hidesFiltersWithTitle: true)
        try expect(copyManga.showsFilters(in: "") && copyManga.intent(for: " \t\n") == .browseByFilter,
                   "a source with a homepage may still browse its filters without a title")
        try expect(!copyManga.showsFilters(in: "  咒术  ")
                   && copyManga.intent(for: "  咒术  ") == .title("咒术", includesFilters: false),
                   "CopyManga hides and omits filters only when the keyword is nonempty")
        try expect(copyManga.intent(for: "") == .browseByFilter && copyManga.showsFilters(in: ""),
                   "clearing a title brings back the actual source filters")
        let canCombine = CommunitySourceSearchMode(hasFilters: true, hidesFiltersWithTitle: false)
        try expect(canCombine.showsFilters(in: "奇幻") && canCombine.intent(for: "奇幻") == .title("奇幻", includesFilters: true),
                   "other sources can send their filters and title together")
        let keywordsOnly = CommunitySourceSearchMode(hasFilters: false, hidesFiltersWithTitle: false)
        try expect(!keywordsOnly.showsFilters(in: "") && keywordsOnly.intent(for: "") == .promptForTitle
                   && keywordsOnly.intent(for: "冒险") == .title("冒险", includesFilters: false),
                   "keyword-only sources don't issue an empty request")
        print("Community source search mode checks passed")
    }

    private static func expect(_ condition: Bool, _ reason: String) throws {
        if !condition { throw Failure(reason: reason) }
    }

    private struct Failure: Error {
        let reason: String
    }
}
