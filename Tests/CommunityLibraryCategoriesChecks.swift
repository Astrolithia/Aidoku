import Foundation

@main
struct CommunityLibraryCategoriesChecks {
    static func main() throws {
        let first = CommunityLibraryCategories.WorkID(sourceID: "zh.first", mangaKey: "same-key")
        let second = CommunityLibraryCategories.WorkID(sourceID: "zh.second", mangaKey: "same-key")
        var index = CommunityLibraryCategories()
        let reading = try index.create(named: "  在读 \n")
        let later = try index.create(named: "Next")
        try expect(index.categories.map(\.name) == ["在读", "Next"], "create trims names and retains creation order")
        try expectError(.emptyName) { _ = try index.create(named: " \n ") }
        try expectError(.nameTooLong) { _ = try index.create(named: String(repeating: "书", count: 41)) }
        try expectError(.duplicateName) { _ = try index.create(named: " ｎｅｘｔ ") }

        try index.assign([reading, later], to: first)
        try index.assign([later], to: second)
        let assigned = index
        try expect(index.membershipByWork == [first: [reading, later], second: [later]],
                   "multi-category membership is scoped to source and work, not title or manga key alone")
        try expectError(.missingCategory) { try index.assign([UUID()], to: first) }
        let oversized = "a" + String(repeating: "\u{301}", count: 512)
        try expect(oversized.count == 1 && oversized.utf8.count == 1_025, "fixture exceeds only the byte limit")
        try expectError(.nameTooLong) { _ = try index.create(named: oversized) }
        try expectError(.nameTooLong) { try index.rename(reading, to: oversized) }
        try expectError(.invalidName) { _ = try index.create(named: "读\0书") }
        try expectError(.invalidName) { try index.rename(later, to: "读\0书") }
        try expect(index == assigned, "rejected edits do not change existing names or memberships")
        try expectError(.duplicateName) { try index.rename(reading, to: "NEXT") }
        try index.rename(later, to: "稍后读")
        try expect(index.categories.map(\.id) == [reading, later] && index.membershipByWork == assigned.membershipByWork,
                   "renaming preserves identity, order, and assigned works")

        let folder = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString, isDirectory: true)
        defer { try? FileManager.default.removeItem(at: folder) }
        let file = folder.appendingPathComponent("CommunityLibraryCategories.json")
        try index.write(to: file)
        try expect(try CommunityLibraryCategories.read(from: file) == index, "restart restores all classes and memberships")
        let libraryFile = folder.appendingPathComponent("CommunityLibrary.json")
        let original = Data("existing library".utf8)
        try original.write(to: libraryFile)
        index.delete(reading)
        try index.write(to: file)
        let afterDeletion = try CommunityLibraryCategories.read(from: file)
        try expect(afterDeletion.categories.map(\.id) == [later] && afterDeletion.categoryIDs(for: first) == [later],
                   "deleting a category removes only that category and its membership")
        try expect(try Data(contentsOf: libraryFile) == original, "category writes never touch the library file")
        try index.assign([], to: first)
        try expect(index.categoryIDs(for: first).isEmpty && index.categoryIDs(for: second) == [later],
                   "clearing one work's assignment leaves other works alone")

        // Earlier versions accepted names within 40 characters but above the backup byte limit.
        let old = try JSONSerialization.data(withJSONObject: ["categories": [
            ["id": later.uuidString, "name": oversized, "members": []] as [String: Any]
        ]])
        try old.write(to: file)
        var repair = try CommunityLibraryCategories.read(from: file)
        try expect(try Data(contentsOf: file) == old, "opening an old name must not silently rewrite it")
        try repair.rename(later, to: "修复")
        try repair.write(to: file)
        try expect(try CommunityLibraryCategories.read(from: file) == repair, "legacy names can still be repaired")

        let duplicate = """
            {"categories":[{"id":"\(later.uuidString)","name":"One","members":[]},
                           {"id":"\(later.uuidString)","name":"Other","members":[]}]}
            """
        let invalid = Data(duplicate.utf8)
        try invalid.write(to: file)
        try expectError(.invalidFile) { _ = try CommunityLibraryCategories.read(from: file) }
        try expect(try Data(contentsOf: file) == invalid, "invalid files are not silently rewritten on load")
        print("Community library category checks passed")
    }

    private static func expect(_ matches: Bool, _ reason: String) throws {
        if !matches { throw Failure(reason: reason) }
    }

    private static func expectError(_ reason: CommunityLibraryCategories.CategoryError, action: () throws -> Void) throws {
        do {
            try action()
            throw Failure(reason: "expected \(reason)")
        } catch let error as CommunityLibraryCategories.CategoryError {
            try expect(error == reason, "expected \(reason), got \(error)")
        }
    }

    private struct Failure: Error, CustomStringConvertible {
        let reason: String
        var description: String { reason }
    }
}
