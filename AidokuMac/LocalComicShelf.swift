import Combine
import Foundation

@MainActor
final class LocalComicShelf: ObservableObject {
    typealias Entry = LocalComicShelfIndex.Entry

    @Published private(set) var index = LocalComicShelfIndex()
    private(set) var loadError: Error?

    var entries: [Entry] { index.entries }

    init() {
        do {
            index = try JSONDecoder().decode(LocalComicShelfIndex.self, from: Data(contentsOf: Self.fileURL()))
        } catch let error as CocoaError where error.code == .fileReadNoSuchFile || error.code == .fileNoSuchFile {
            // Begin with an empty local shelf; no file is written until the first addition.
        } catch {
            loadError = error
        }
    }

    func entry(for url: URL) -> Entry? {
        index.entry(for: url) { data in try? Self.resolve(data).url }
    }

    func contains(_ id: Entry.ID) -> Bool { entries.contains { $0.id == id } }

    func add(url: URL, title: String) throws -> Entry {
        if let existing = entry(for: url) { return existing }
        var next = index
        let entry = try next.insert(title: title, bookmark: Self.bookmark(for: url))
        try save(next)
        return entry
    }

    func refreshBookmark(_ bookmark: Data, for id: Entry.ID) throws {
        var next = index
        next.refresh(bookmark, for: id)
        try save(next)
    }

    func remove(_ id: Entry.ID) throws {
        var next = index
        next.remove(id)
        try save(next)
        LocalComicReadingPosition.forgetShelfPosition(id)
    }

    static func bookmark(for url: URL) throws -> Data {
        let access = url.startAccessingSecurityScopedResource()
        defer { if access { url.stopAccessingSecurityScopedResource() } }
        return try url.bookmarkData(options: [.withSecurityScope, .securityScopeAllowOnlyReadAccess],
                                    includingResourceValuesForKeys: nil, relativeTo: nil)
    }

    static func resolve(_ data: Data) throws -> (url: URL, isStale: Bool) {
        var isStale = false
        let url = try URL(resolvingBookmarkData: data, options: [.withSecurityScope, .withoutUI, .withoutMounting],
                          relativeTo: nil, bookmarkDataIsStale: &isStale)
        return (url, isStale)
    }

    private static func fileURL() throws -> URL {
        try CommunityMacStorage.root().appendingPathComponent("LocalComicShelf.json")
    }

    private func save(_ next: LocalComicShelfIndex) throws {
        if let loadError { throw loadError }
        guard next != index else { return }
        let file = try Self.fileURL()
        try FileManager.default.createDirectory(at: file.deletingLastPathComponent(), withIntermediateDirectories: true)
        try JSONEncoder().encode(next).write(to: file, options: .atomic)
        index = next
    }
}
