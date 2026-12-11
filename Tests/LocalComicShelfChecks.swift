import Foundation

@main
struct LocalComicShelfChecks {
    static func main() throws {
        try checkIndex()
        try checkPositions()
        try checkGroups()
        try checkAcquisitionIdentity()
        try checkInferredSeries()
        print("Local comic shelf checks passed")
    }

    private static func checkIndex() throws {
        let firstURL = URL(fileURLWithPath: "/comics/a/Comic.cbz")
        let secondURL = URL(fileURLWithPath: "/comics/b/Comic.cbz")
        let movedURL = URL(fileURLWithPath: "/comics/c/Comic.cbz")
        let firstBookmark = Data([1])
        let secondBookmark = Data([2])
        let refreshedBookmark = Data([3])
        var index = LocalComicShelfIndex()
        let first = index.insert(title: "Comic", bookmark: firstBookmark)
        let second = index.insert(title: "Comic", bookmark: secondBookmark)

        let serialized = try JSONEncoder().encode(index)
        let reloaded = try JSONDecoder().decode(LocalComicShelfIndex.self, from: serialized)
        try expect(reloaded.entries.map(\.id) == [second.id, first.id], "a reload keeps the same stable IDs and newest-first order")
        let locations = [firstBookmark: firstURL, secondBookmark: secondURL]
        let normalized = URL(fileURLWithPath: "/comics/a/../a/Comic.cbz")
        try expect(reloaded.entry(for: normalized) { locations[$0] }?.id == first.id, "dedupe uses normalized resolved location")
        try expect(reloaded.entry(for: secondURL) { locations[$0] }?.id == second.id, "equal titles in other folders do not merge")
        try expect(reloaded.entry(for: firstURL) { _ in nil } == nil, "an unresolved bookmark must not match by title")
        try expect(reloaded.entry(for: movedURL) { $0 == firstBookmark ? movedURL : nil }?.id == first.id,
                   "the book keeps its identity when its bookmark now resolves to another location")
        index.refresh(refreshedBookmark, for: first.id)
        try expect(index.entries.last?.id == first.id && index.entries.last?.bookmark == refreshedBookmark,
                   "a stale bookmark is refreshed without making a new entry")
        index.remove(first.id)
        try expect(index.entries == [second], "removal only affects the exact selected record")
    }

    private static func checkGroups() throws {
        var index = LocalComicShelfIndex()
        let ten = index.insert(title: "卷 10", bookmark: Data([1]), managedArchive: true, opdsDirectoryKey: "exact-directory")
        let unrelated = index.insert(title: "卷 2", bookmark: Data([2]), managedArchive: true, opdsDirectoryKey: "other-directory")
        let legacy = index.insert(title: "卷 2", bookmark: Data([3]))
        index.enableGroup(forDirectory: "exact-directory", title: "一部作品")
        guard let group = index.group(forDirectory: "exact-directory") else { throw Failure(description: "missing OPDS group") }
        let two = index.insert(title: "卷 2", bookmark: Data([4]), managedArchive: true, opdsDirectoryKey: "exact-directory")
        try expect(index.volumes(in: group.id).map(\.id) == [two.id, ten.id], "future downloads use the exact directory and volumes sort naturally")
        try expect(index.entries.filter { $0.groupID == nil }.map(\.id) == [legacy.id, unrelated.id], "legacy entries and other directories do not merge by title")
        try expect(index.tiles(matching: "卷 10").map(\.id) == [.group(group.id)], "matching one volume surfaces its complete group")
        let reloaded = try JSONDecoder().decode(LocalComicShelfIndex.self, from: JSONEncoder().encode(index))
        try expect(reloaded == index, "group identity and membership survive saving and reopening")
        try index.createGroup(title: "手动作品", entries: [legacy.id, unrelated.id])
        let manual = index.groups.first { $0.opdsDirectoryKey == nil }!
        try expect(index.volumes(in: manual.id).count == 2, "explicitly selected volumes can be manually grouped")
        index.dissolve(group.id)
        try expect(index.group(forDirectory: "exact-directory") == nil && index.entries.contains(where: { $0.id == ten.id && $0.groupID == nil }),
                   "dissolving stops future auto-grouping without removing a download or changing its ID")
    }

    private static func checkInferredSeries() throws {
        let work = "A漫画"
        try expect(LocalComicVolumeTitle.number(in: "A漫画──卷1", work: work) == 1, "recognize explicit title and volume")
        try expect(LocalComicVolumeTitle.display("A漫画 - 第２卷", in: work) == "卷 2", "shorten the volume only in its work")
        try expect(LocalComicVolumeTitle.display("A漫画Ⅱ──卷1", in: work) == "A漫画Ⅱ──卷1", "a title prefix alone is not the same work")
        try expect(LocalComicVolumeTitle.number(in: "A漫画──话1", work: work) == nil, "do not treat a chapter as a volume")
        var index = LocalComicShelfIndex()
        let exact = index.insert(title: "A漫画──卷 10", bookmark: Data(), managedArchive: true, opdsDirectoryKey: "series")
        let otherDirectory = index.insert(title: "A漫画──卷 1", bookmark: Data(), managedArchive: true, opdsDirectoryKey: "elsewhere")
        let unrelated = index.insert(title: "B漫画──卷 2", bookmark: Data(), managedArchive: true, opdsDirectoryKey: "series")
        index.inferGroup(forDirectory: "series", title: work)
        guard let group = index.group(forDirectory: "series") else { throw Failure(description: "missing inferred group") }
        let two = index.insert(title: "A漫画──卷 2", bookmark: Data(), managedArchive: true, opdsDirectoryKey: "series")
        try expect(index.volumes(in: group.id).map(\.id) == [two.id, exact.id], "only this directory's matched volumes go in, sorted numerically")
        try expect(index.entries.filter { $0.groupID == nil }.map(\.id) == [unrelated.id, otherDirectory.id], "leave unrelated downloads ungrouped")
        index.dissolve(group.id)
        index.inferGroup(forDirectory: "series", title: work)
        try expect(index.group(forDirectory: "series") == nil, "dissolving opts out of automatic regrouping")
        index.enableGroup(forDirectory: "series", title: work)
        try expect(index.group(forDirectory: "series")?.inferred != true && index.allowsInferredGroup(forDirectory: "series"),
                   "the user may explicitly re-enable the directory")
    }

    private static func checkAcquisitionIdentity() throws {
        var index = LocalComicShelfIndex()
        _ = index.insert(title: "同名卷", bookmark: Data(), managedArchive: true)
        let known = index.insert(title: "同名卷", bookmark: Data(), managedArchive: true, opdsAcquisitionKey: "exact-acquisition")
        let other = index.insert(title: "同名卷", bookmark: Data(), managedArchive: true, opdsAcquisitionKey: "other-acquisition")
        let decoded = try JSONDecoder().decode(LocalComicShelfIndex.self, from: JSONEncoder().encode(index))
        try expect(decoded.opdsDownload(for: "exact-acquisition")?.id == known.id
                   && decoded.opdsDownload(for: "other-acquisition")?.id == other.id,
                   "only exact acquisitions match and the match survives restart")
        try expect(decoded.opdsDownload(for: "unknown-acquisition") == nil, "legacy copies are not guessed by title")
    }

    private static func checkPositions() throws {
        let suite = "aidoku.localComicShelfChecks.\(UUID().uuidString)"
        guard let defaults = UserDefaults(suiteName: suite) else { throw Failure(description: "could not open isolated preferences") }
        defer { defaults.removePersistentDomain(forName: suite) }
        let original = URL(fileURLWithPath: "/comics/original.cbz")
        let moved = URL(fileURLWithPath: "/comics/moved.cbz")
        let id = UUID()
        let other = UUID()
        defaults.set(3, forKey: "reader.page./comics/original.cbz")
        func resume(_ url: URL, id: UUID? = nil, count: Int = 8) -> Int {
            LocalComicReadingPosition.resume(url: url, shelfID: id, pageCount: count, defaults: defaults)
        }
        try expect(resume(original, id: id) == 3, "existing path-based progress carries forward")
        LocalComicReadingPosition.record(3, url: original, shelfID: id, defaults: defaults)
        try expect(resume(moved, id: id) == 3 && resume(moved, id: other) == 0, "bookmarked position survives a move, not a different entry")
        try expect(resume(moved, id: id, count: 2) == 1 && resume(moved, id: id, count: 0) == 0, "positions are bounded by the live page count")
        LocalComicReadingPosition.record(0, url: moved, shelfID: id, defaults: defaults)
        try expect(resume(original, id: id) == 0, "a valid shelf page zero wins over older path progress")
        LocalComicReadingPosition.forgetShelfPosition(id, defaults: defaults)
        try expect(resume(original, id: id) == 3 && resume(moved) == 0, "removing a shelf entry does not remove path-based history")
    }

    private static func expect(_ condition: Bool, _ message: String) throws {
        if !condition { throw Failure(description: message) }
    }

    private struct Failure: Error, CustomStringConvertible { let description: String }
}
