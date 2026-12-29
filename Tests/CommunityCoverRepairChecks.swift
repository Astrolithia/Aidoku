import AidokuMacRunner
import Foundation

// Standalone integration check. Compile only with the files in docs/webdav-sync.md.
// Use the real synced library, storage codec and repair queue, never the app's home or a live source.
enum CommunityMacStorage {
    static let folder = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
    static func root() throws -> URL { folder }
}

enum CommunityMacBackupRestore {
    struct Summary {
        var books = 0, categories = 0, memberships = 0
        var failures: [String] = []
    }
}

// Model the suspension point of the trial export without opening real history or defaults.
// The library under test must re-read its files after this point, before the first save.
struct CommunityReadingHistory {}

@MainActor
enum CommunityLocalBackups {
    static var duringValidation: ((CommunityLibrary.MacBackupState) throws -> Void)?

    static func validateMerge(
        state: CommunityLibrary.MacBackupState, history: CommunityReadingHistory, covers: CommunityCoverOverrides
    ) async throws {
        await Task.yield()
        try duringValidation?(state)
    }
}

final class CommunityCoverOverrides {
    var custom: Set<CommunityLibraryEntry.ID> = []
    func customURL(for id: CommunityLibraryEntry.ID) -> URL? {
        custom.contains(id) ? URL(fileURLWithPath: "/fixture.cover") : nil
    }
}

struct LoadedCommunitySource {
    let source: Fixture

    struct Fixture {
        let key: String
        func getMangaUpdate(manga: Manga, needsDetails: Bool, needsChapters: Bool) async throws -> Manga {
            precondition(needsDetails && !needsChapters && manga.sourceKey == key)
            CommunitySourceLoader.calls.append(manga.key)
            await Task.yield()
            try CommunitySourceLoader.duringLookup?(manga.key)
            if manga.key == "offline" { throw URLError(.notConnectedToInternet) }
            let returned: String = switch manga.key {
            case "wrong": "other"
            case "partial": ""
            default: manga.key
            }
            let cover = manga.key == "fallback" ? nil : "https://example.invalid/\(manga.key).jpg"
            return Manga(sourceKey: key, key: returned, title: "not the saved title", cover: cover)
        }
    }

    @MainActor
    func recoveredCover(for details: Manga) -> String? {
        if let cover = details.cover { return cover }
        if details.key == "fallback" { return "https://example.invalid/recovered-fallback.jpg" }
        return nil
    }
}

enum CommunitySourceLoader {
    static var calls: [String] = []
    static var duringLookup: ((String) throws -> Void)?
    static func installedSources() throws -> [(id: String, name: String)] { [("test", "Fixture")] }
    static var installed: Set<String> = ["test"]
    static func isAvailable(_ id: String) -> Bool { installed.contains(id) && !disabled.contains(id) }
    static var disabled: Set<String> = []
    static func openInstalled(_ id: String) async throws -> LoadedCommunitySource {
        precondition(isAvailable(id))
        return .init(source: .init(key: id))
    }
}

@main
struct CommunityCoverRepairChecks {
    @MainActor static func main() async throws {
        defer { try? FileManager.default.removeItem(at: CommunityMacStorage.folder) }
        typealias Work = CommunityLibraryEntry.ID
        func work(_ key: String) -> Work { Work(sourceID: key == "absent" ? "uninstalled" : "test", mangaKey: key) }
        let keys = ["book", "fallback", "partial", "custom", "wrong", "offline", "removed", "absent", "changed", "hidden", "later"]
        let shelf = DAVShelf(books: keys.map { .init(id: work($0), title: $0, sourceName: "Test", viewer: 1) })
        let library = CommunityLibrary()
        try library.installSyncedShelf(shelf)
        precondition(library.entries.allSatisfy { $0.cover == nil })
        let overrides = CommunityCoverOverrides()
        overrides.custom.insert(work("custom"))
        CommunitySourceLoader.duringLookup = { key in
            switch key {
            case "removed": try library.remove(work(key))
            case "changed": overrides.custom.insert(work(key))
            case "later":
                let id = work(key)
                try library.repairMissingCovers([id: .init(work: id, address: "https://example.invalid/prior.jpg")])
            default: break
            }
        }
        for key in keys + ["book", "offline"] {
            let row = UUID()
            library.coverRepairs.request(work(key), row: row, library: library, overrides: overrides)
            if key == "hidden" { library.coverRepairs.withdraw(row) }
        }
        await library.coverRepairs.worker?.value
        for key in ["book", "offline", "wrong"] {
            library.coverRepairs.request(work(key), row: UUID(), library: library, overrides: overrides)
        }
        await library.coverRepairs.worker?.value
        precondition(CommunitySourceLoader.calls.sorted() == ["book", "changed", "fallback", "later", "offline", "partial", "removed", "wrong"])
        let reopened = CommunityLibrary()
        precondition(reopened.entries.map(\.title) == keys.filter { $0 != "removed" })
        precondition(reopened.entries.compactMap(\.cover) == [
            "https://example.invalid/book.jpg",
            "https://example.invalid/recovered-fallback.jpg",
            "https://example.invalid/partial.jpg",
            "https://example.invalid/prior.jpg"
        ])
        print("PASS: WebDAV shelf → details only → persistent covers; deduplication, custom artwork, identity, offline, scroll and removal races")

        // A sync finished in Settings: there are no shelf rows to request artwork.
        CommunitySourceLoader.calls.removeAll()
        CommunitySourceLoader.duringLookup = nil
        library.refreshMissingCovers(overrides: overrides)
        await library.coverRepairs.worker?.value
        precondition(CommunitySourceLoader.calls == ["hidden"])
        precondition(library.coverRefreshRevision == 1)
        precondition(library.entries.first { $0.id == work("absent") }?.cover == nil)

        // Install after sync. A parallel row disappearing must not cancel the repair.
        CommunitySourceLoader.installed.insert("uninstalled")
        CommunitySourceLoader.disabled.insert("uninstalled")
        library.coverRepairs.prepareShelf(library: library, overrides: overrides, installedSource: "uninstalled")
        await library.coverRepairs.worker?.value
        precondition(CommunitySourceLoader.calls == ["hidden"])
        CommunitySourceLoader.disabled.remove("uninstalled")
        library.refreshMissingCovers(overrides: overrides, installedSource: "uninstalled")
        let row = UUID()
        library.coverRepairs.request(work("absent"), row: row, library: library, overrides: overrides)
        library.coverRepairs.withdraw(row)
        await library.coverRepairs.worker?.value
        library.refreshMissingCovers(overrides: overrides)
        await library.coverRepairs.worker?.value
        precondition(library.coverRefreshRevision == 3)
        precondition(CommunitySourceLoader.calls == ["hidden", "absent"])
        precondition(CommunityLibrary().entries.first { $0.id == work("absent") }?.cover == "https://example.invalid/absent.jpg")
        print("PASS: no mounted rows, late source install, same-ID sync, cooldown and persistence")

        let large = (1...60).map { "volume-\($0)" }
        try library.installSyncedShelf(DAVShelf(books: large.map { .init(id: work($0), title: $0, sourceName: "Test", viewer: 1) }))
        CommunitySourceLoader.calls.removeAll()
        library.refreshMissingCovers(overrides: overrides)
        library.refreshMissingCovers(overrides: overrides)
        library.coverRepairs.request(work("volume-60"), row: UUID(), library: library, overrides: overrides)
        await library.coverRepairs.worker?.value
        precondition(CommunitySourceLoader.calls == ["volume-60"] + Array(large.prefix(24)))
        precondition(CommunityLibrary().entries.compactMap(\.cover).count == 25)
        print("PASS: visible rows take priority, duplicate refreshes coalesce, no unbounded prefetch")

        // Multi-source sync: a newly installed source must not be starved by 24 queued works from another source,
        // and default shelf prefetch distributes round-robin across available sources.
        CommunitySourceLoader.installed.insert("second")
        let multiBooks: [CommunityMacBackup.Book] =
            (1...30).map { .init(id: Work(sourceID: "test", mangaKey: "a-\($0)"), title: "a-\($0)", sourceName: "A", viewer: 1) }
            + (1...6).map { .init(id: Work(sourceID: "second", mangaKey: "b-\($0)"), title: "b-\($0)", sourceName: "B", viewer: 1) }
        try library.installSyncedShelf(DAVShelf(books: multiBooks))
        CommunitySourceLoader.calls.removeAll()
        CommunitySourceLoader.installed.remove("second")
        library.refreshMissingCovers(overrides: overrides)
        CommunitySourceLoader.installed.insert("second")
        library.refreshMissingCovers(overrides: overrides, installedSource: "second")
        await library.coverRepairs.worker?.value
        precondition((1...6).allSatisfy { CommunitySourceLoader.calls.contains("b-\($0)") })
        print("PASS: late-installed source is not starved by another source's 24-work prefetch")

        // Restore single-source large shelf for migration check below.
        try library.installSyncedShelf(DAVShelf(books: large.map { .init(id: work($0), title: $0, sourceName: "Test", viewer: 1) }))

        // Migration uses the same on-disk shelf writer as WebDAV. Keep the destination's metadata.
        let old = work("volume-60")
        let new = Work(sourceID: "other", mangaKey: "target")
        let originalCategory = try library.createCategory(named: "Original")
        let targetCategory = try library.createCategory(named: "Destination")
        try library.assignCategories([originalCategory], to: old)
        let id = CommunityBackupReconciliation.WorkID(sourceID: new.sourceID, mangaKey: new.mangaKey)!
        let target = CommunityLibraryEntry(backupBook: .init(id: id, title: "Target", url: nil, cover: nil, viewer: 1), sourceName: "Other")
        try library.migrate(old, to: target, replacing: false)
        precondition(library.entries.map(\.id).filter { $0 == old || $0 == new } == [old, new])
        precondition(library.categoryIndex.categoryIDs(for: new) == [originalCategory])
        try library.assignCategories([targetCategory], to: new)
        try library.migrate(old, to: target, replacing: true)
        let restarted = CommunityLibrary()
        precondition(!restarted.contains(old) && restarted.entries.filter { $0.id == new }.count == 1)
        precondition(restarted.categoryIndex.categoryIDs(for: new) == [originalCategory, targetCategory])
        precondition(restarted.categoryIndex.categoryIDs(for: old).isEmpty)
        print("PASS: migration copy, replacement, category union and restart")

        let incoming = work("incoming")
        let bookID = CommunityBackupReconciliation.WorkID(sourceID: incoming.sourceID, mangaKey: incoming.mangaKey)!
        let plan = CommunityBackupLibraryMerge(additions: [
            .init(id: bookID, title: "Incoming", url: nil, cover: nil, viewer: 1)
        ])
        let history = CommunityReadingHistory()
        let removed = work("volume-1")
        CommunityLocalBackups.duringValidation = { projected in
            precondition(projected.entries.contains { $0.id == incoming })
            let otherWindow = CommunityLibrary()
            precondition(otherWindow.contains(removed) && !otherWindow.contains(incoming))
            try otherWindow.remove(removed)
        }
        do {
            _ = try await restarted.importBackup(plan, history: history, covers: overrides)
            fatalError("restored a work removed while validating the upstream import")
        } catch CommunityMacBackup.Failure.changedDuringCheck {}
        CommunityLocalBackups.duringValidation = nil
        let afterRemoval = CommunityLibrary()
        precondition(!afterRemoval.contains(removed) && !afterRemoval.contains(incoming))

        let book = CommunityMacBackup.Book(id: incoming, title: "Incoming", sourceName: "Fixture", viewer: 1)
        do {
            _ = try await afterRemoval.applyMacBackup(books: [book], categories: []) { projected in
                precondition(projected.entries.contains { $0.id == incoming })
                let otherWindow = CommunityLibrary()
                precondition(!otherWindow.contains(incoming))
                _ = try otherWindow.createCategory(named: "During validation")
            }
            fatalError("unified restore ignored a concurrent category change")
        } catch CommunityMacBackup.Failure.changedDuringCheck {}
        let afterCategory = CommunityLibrary()
        precondition(!afterCategory.contains(incoming) && afterCategory.categoryIndex.categories.contains { $0.name == "During validation" })
        let added = try await afterCategory.importBackup(plan, history: history, covers: overrides)
        let repeated = try await afterCategory.importBackup(plan, history: history, covers: overrides)
        let saved = CommunityLibrary()
        precondition(added == 1 && repeated == 0 && saved.contains(incoming) && !saved.contains(removed))
        precondition(saved.categoryIndex == afterCategory.categoryIndex)
        print("PASS: upstream and unified trial exports reject concurrent shelf edits before writing; retry and replay persisted")
        try await checkReadingDirections(library: saved)
    }

    @MainActor private static func checkReadingDirections(library: CommunityLibrary) async throws {
        typealias Backup = CommunityMacBackup
        let directions: [AidokuMacRunner.Viewer] = [.unknown, .rightToLeft, .leftToRight, .vertical, .webtoon]
        func books(_ prefix: String) -> [Backup.Book] {
            directions.enumerated().map { index, direction in
                .init(id: .init(sourceID: "test", mangaKey: "\(prefix)-\(index)"), title: "Direction \(index)",
                      sourceName: "Fixture", viewer: Int(direction.rawValue))
            }
        }
        func verify(_ expected: [Backup.Book]) throws {
            let reopened = CommunityLibrary()
            for (item, direction) in zip(expected, directions) {
                let matches = reopened.entries.filter { $0.id == item.id }
                guard matches.count == 1, matches.first?.viewer == direction else {
                    throw NSError(domain: "WrongRestoredDirection.\(item.id.mangaKey)", code: item.viewer)
                }
            }
        }
        let original = books("unified")
        let data = try await Backup.encode(books: original, categories: [], progress: [], coverURLs: [:])
        var root = try PropertyListSerialization.propertyList(from: data, format: nil) as! [String: Any]
        var manga = root["manga"] as! [[String: Any]]
        let raw = manga.compactMap { $0["viewer"] as? Int }
        guard raw == [0, 1, 2, 3, 4] else { throw NSError(domain: "WrongAidokuViewer.\(raw)", code: 1) }
        let decoded = try Backup.decodeIfSupported(data)!
        precondition(decoded.books == original)
        func apply(_ items: [Backup.Book]) async throws {
            let first = try await library.applyMacBackup(books: items, categories: []) { _ in }
            let again = try await library.applyMacBackup(books: items, categories: []) { _ in }
            precondition(first.books == items.count && again.books == 0)
            try verify(items)
        }
        try await apply(decoded.books)

        // Before the direction marker, both the standard field and WebDAV stored runner raw values.
        var extra = root["aidokuMac"] as! [String: Any]
        extra["viewerEncoding"] = nil
        root["aidokuMac"] = extra
        for i in manga.indices { manga[i]["viewer"] = original[i].viewer }
        root["manga"] = manga
        let legacy = try PropertyListSerialization.data(fromPropertyList: root, format: .binary, options: 0)
        let old = try Backup.decodeIfSupported(legacy)!
        precondition(old.books == original)
        let synced = books("webdav")
        let shelf = DAVShelf(books: library.entries.map {
            .init(id: $0.id, title: $0.title, sourceName: $0.sourceName, viewer: Int($0.viewer.rawValue))
        } + synced)
        try library.installSyncedShelf(shelf)
        try library.installSyncedShelf(shelf)
        try verify(synced)
        try verify(original)
        print("PASS: all five reading directions across upstream fields, old/new unified backups, WebDAV, replay and restart")
    }
}
