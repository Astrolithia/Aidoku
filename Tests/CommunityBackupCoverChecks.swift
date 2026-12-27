import Foundation

// Compile the real cover store against a temporary root, never the app's container.
enum CommunityMacStorage {
    static let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString, isDirectory: true)
    static func root() throws -> URL { directory }
}

enum CommunityLibraryEntry {
    typealias ID = CommunityLibraryCategories.WorkID
}

@main
struct CommunityBackupCoverChecks {
    typealias Backup = CommunityMacBackup

    static func main() async throws {
        let manager = FileManager.default
        let root = CommunityMacStorage.directory
        defer { try? manager.removeItem(at: root) }
        let store = CommunityCoverOverrides()
        let image = Data(base64Encoded: "iVBORw0KGgoAAAANSUhEUgAAAAEAAAABCAQAAAC1HAwCAAAAC0lEQVR42mNk+A8AAQUBAScY42YAAAAASUVORK5CYII=")!
        let ids = (0...Backup.maxCovers).map { Backup.Work(sourceID: "zh.test", mangaKey: String($0)) }
        let covers = ids.map { Backup.Cover(work: $0, bytes: image) }
        let all = Set(ids)
        let first = ids[0], second = ids[1], third = ids[2]
        func reject(_ works: Set<Backup.Work>, _ incoming: [Backup.Cover]) throws {
            do {
                _ = try store.backupFiles(for: works, adding: incoming)
                fatalError("accepted an unexportable cover merge")
            } catch Backup.Failure.coverLimit {}
        }
        func rejectDamaged() throws {
            do {
                _ = try store.backupFiles(for: [first])
                fatalError("silently omitted damaged cover")
            } catch Backup.Failure.invalidCover {}
        }

        let empty = try store.backupFiles(for: all)
        precondition(empty.isEmpty)
        let installed = try store.restoreMissingCover(covers[0])
        precondition(installed)
        let url = try store.backupFiles(for: [first])[first]!
        // 1 local + 1,000 incoming. A local cover that appeared after preview must count only once.
        try reject(all, Array(covers.dropFirst()))
        let overlap = try store.backupFiles(for: all, adding: Array(covers.prefix(Backup.maxCovers)))
        precondition(overlap.count == 1 && overlap[first]?.path == url.path)
        let omitted = try store.backupFiles(for: Set(ids.dropFirst()), adding: covers)
        precondition(omitted.isEmpty)
        let books = ids.dropLast().map { Backup.Book(id: $0, title: "样例", sourceName: "测试", viewer: 1) }
        var atLimit = Dictionary(uniqueKeysWithValues: books.map { ($0.id, url) })
        let data = try await Backup.encode(books: books, categories: [], progress: [], coverURLs: atLimit)
        let decoded = try Backup.decodeIfSupported(data)!
        precondition(decoded.covers.count == Backup.maxCovers && decoded.covers.allSatisfy { $0.bytes == image })
        _ = try store.backupFiles(for: all, adding: decoded.covers)
        atLimit[ids.last!] = url
        do {
            _ = try await Backup.encode(books: books, categories: [], progress: [], coverURLs: atLimit)
            fatalError("accepted too many covers")
        } catch Backup.Failure.tooLarge {}

        let invalid = Backup.Cover(work: first, bytes: Data([0]))
        try await Backup.validateMergedExport(books: [books[0]], categories: [], progress: [], coverURLs: overlap,
                                              recent: [], addingProgress: [], addingCovers: [invalid], appVersion: nil)
        do {
            try await Backup.validateMergedExport(books: [books[0]], categories: [], progress: [], coverURLs: [:],
                                                  recent: [], addingProgress: [], addingCovers: [invalid], appVersion: nil)
            fatalError("trial export omitted incoming cover")
        } catch Backup.Failure.invalidCover {}

        // Inspect fresh sizes, not the size cached when the preview opened.
        let half = Backup.maxCoverBytes / 2
        let block = Data(repeating: 1, count: half)
        try block.write(to: url, options: .atomic)
        let changed = try store.backupFiles(for: all, adding: [])
        precondition(changed[first] != overlap[first])
        let incoming = Backup.Cover(work: second, bytes: block)
        _ = try store.backupFiles(for: all, adding: [incoming])
        try reject(all, [incoming, .init(work: third, bytes: Data([1]))])
        _ = try store.backupFiles(for: [first, second], adding: [incoming, covers[2]])
        let retained = try store.restoreMissingCover(incoming)
        precondition(retained)
        let extra = try store.restoreMissingCover(covers[2])
        precondition(extra)
        try reject(all, []) // Restoring the work alone reattaches its old local cover.
        _ = try store.backupFiles(for: [first, second], adding: [])
        let unchanged = try Data(contentsOf: url)
        precondition(unchanged == block)

        try Data().write(to: url, options: .atomic)
        store.reload()
        precondition(store.customURL(for: first) == nil)
        try rejectDamaged()
        _ = try store.backupFiles(for: [second])
        try manager.removeItem(at: url)
        let other = try store.backupFiles(for: [second])[second]!
        try manager.createSymbolicLink(at: url, withDestinationURL: other)
        try rejectDamaged()
        try manager.removeItem(at: url)
        let missing = try store.backupFiles(for: [first])
        precondition(missing.isEmpty)
        print("PASS: cover count and byte limits, overlap, stale preview, retained covers, invalid files and .aib round-trip")
    }
}
