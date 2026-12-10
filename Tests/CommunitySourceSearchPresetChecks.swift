import AidokuMacRunner
import Foundation

@main
struct CommunitySourceSearchPresetChecks {
    static func main() throws {
        let original = [select(options: ["All", "Action"], ids: ["all", "action"]), sort(["Popular", "Updated"])]
        let action = FilterValue.select(id: "category", value: "action")
        let ascendingUpdate = FilterValue.sort(.init(id: "order", index: 1, ascending: true))
        let preset = CommunitySourceSearchPreset(query: "漫画", submitted: [action, ascendingUpdate], filters: original)
        try expect(CommunitySourceSearchPreset(data: preset.encoded()) == preset, "preset round-trips")
        try expect(CommunitySourceSearchPreset(data: Data("invalid".utf8)) == nil, "invalid local data is ignored")
        try expect(CommunitySourceSearchPreset.storageKey(for: "a") != CommunitySourceSearchPreset.storageKey(for: "b"),
                   "saved presets are source-scoped")

        let restored = preset.resolve(against: original, acceptsTitleFilters: true)
        try expect(restored.omittedCount == 0 && restored.overrides == ["category": action, "order": ascendingUpdate],
                   "restore exact submitted filter overrides")
        let updated = [select(options: ["动作", "全部"], ids: ["action", "all"], defaultID: "all"), sort(["Updated", "Popular"])]
        let reordered = preset.resolve(against: updated, acceptsTitleFilters: true)
        try expect(reordered.overrides == ["category": action, "order": .sort(.init(id: "order", index: 0, ascending: true))],
                   "select choices match stable IDs and sorting follows the option across reordering")
        try expect(reordered.selections.first?.label == "分类：动作", "preview uses the current declaration's title")

        let changedDefaults = [select(options: ["All", "Action"], ids: ["all", "action"], defaultID: "action"),
                               sort(["Popular", "Updated"], defaultValue: .init(index: 1, ascending: true))]
        let defaults = preset.resolve(against: changedDefaults, acceptsTitleFilters: true)
        try expect(defaults.overrides.isEmpty && defaults.selections.count == 2 && defaults.omittedCount == 0,
                   "choices that are now defaults are shown but need not be sent")
        let removed = preset.resolve(against: [sort(["Updated"], canAscend: false)], acceptsTitleFilters: true)
        try expect(removed.overrides.isEmpty && removed.omittedCount == 2, "drop removed filters and unsupported sort directions")
        let ambiguous = preset.resolve(against: [sort(["Updated", "Updated"])], acceptsTitleFilters: true)
        try expect(ambiguous.overrides.isEmpty && ambiguous.omittedCount == 2, "never guess among duplicate sort labels")
        let forbidden = preset.resolve(against: original, acceptsTitleFilters: false)
        try expect(forbidden.overrides.isEmpty && forbidden.omittedCount == 2, "title search honors the current source capability")

        let browsePreset = CommunitySourceSearchPreset(query: nil, submitted: [action], filters: original)
        let savedBrowse = CommunitySourceSearchPreset(data: browsePreset.encoded())
        try expect(savedBrowse == browsePreset && savedBrowse?.query == nil, "persist keyword-free browsing without converting nil to a title")
        try expect(savedBrowse?.resolve(against: original, acceptsTitleFilters: false).overrides == ["category": action],
                   "title search limits do not disable keyword-free browse filters")
        let defaultsOnly = CommunitySourceSearchPreset(query: "base", submitted: [], filters: original)
        try expect(!defaultsOnly.hasFilters && defaultsOnly.resolve(against: updated, acceptsTitleFilters: true).overrides.isEmpty,
                   "do not install overrides for implicit defaults")
        print("Community source search preset checks passed")
    }

    private static func select(options: [String], ids: [String], defaultID: String? = nil) -> CommunityBrowseFilter {
        CommunityBrowseFilter(.init(id: "category", title: "分类", value: .select(.init(
            options: options, ids: ids, defaultValue: defaultID
        ))))!
    }

    private static func sort(
        _ options: [String], canAscend: Bool = true, defaultValue: AidokuMacRunner.Filter.SortDefault? = nil
    ) -> CommunityBrowseFilter {
        CommunityBrowseFilter(.init(id: "order", title: "排序", value: .sort(
            canAscend: canAscend, options: options, defaultValue: defaultValue
        )))!
    }

    private static func expect(_ matches: Bool, _ reason: String) throws {
        if !matches { throw Failure(reason: reason) }
    }

    private struct Failure: Error, CustomStringConvertible {
        let reason: String
        var description: String { reason }
    }
}
