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
            let returned = manga.key == "wrong" ? "other" : manga.key
            return Manga(sourceKey: key, key: returned, title: "not the saved title",
                         cover: "https://example.invalid/\(returned).jpg")
        }
    }
}

enum CommunitySourceLoader {
    static var calls: [String] = []
    static var duringLookup: ((String) throws -> Void)?
    static func installedSources() throws -> [(id: String, name: String)] { [("test", "Fixture")] }
    static func isInstalled(_ id: String) -> Bool { id == "test" }
    static func openInstalled(_ id: String) async throws -> LoadedCommunitySource {
        precondition(isInstalled(id))
        return .init(source: .init(key: id))
    }
}

@main
struct CommunityCoverRepairChecks {
    @MainActor static func main() async throws {
        defer { try? FileManager.default.removeItem(at: CommunityMacStorage.folder) }
        typealias Work = CommunityLibraryEntry.ID
        func work(_ key: String) -> Work { Work(sourceID: key == "absent" ? "uninstalled" : "test", mangaKey: key) }
        let keys = ["book", "custom", "wrong", "offline", "removed", "absent", "changed", "hidden", "later"]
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
        precondition(CommunitySourceLoader.calls.sorted() == ["book", "changed", "later", "offline", "removed", "wrong"])
        let reopened = CommunityLibrary()
        precondition(reopened.entries.map(\.title) == keys.filter { $0 != "removed" })
        precondition(reopened.entries.compactMap(\.cover) == ["https://example.invalid/book.jpg", "https://example.invalid/prior.jpg"])
        print("PASS: WebDAV shelf → details only → persistent covers; deduplication, custom artwork, identity, offline, scroll and removal races")
    }
}
