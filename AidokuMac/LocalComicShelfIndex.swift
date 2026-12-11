import Foundation

nonisolated struct LocalComicShelfIndex: Codable, Equatable {
    struct Entry: Codable, Equatable, Identifiable {
        let id: UUID
        let title: String
        var bookmark: Data
        let managedArchive: Bool?
    }

    private(set) var entries: [Entry] = []

    /// Compare resolved file locations, not display names or opaque bookmark bytes.
    func entry(for url: URL, resolving resolve: (Data) -> URL?) -> Entry? {
        let path = url.standardizedFileURL.path
        return entries.first { resolve($0.bookmark)?.standardizedFileURL.path == path }
    }

    mutating func insert(title: String, bookmark: Data, managedArchive: Bool? = nil) -> Entry {
        let entry = Entry(id: UUID(), title: title, bookmark: bookmark, managedArchive: managedArchive)
        entries.insert(entry, at: 0)
        return entry
    }

    mutating func refresh(_ bookmark: Data, for id: Entry.ID) {
        guard let index = entries.firstIndex(where: { $0.id == id }) else { return }
        entries[index].bookmark = bookmark
    }

    mutating func remove(_ id: Entry.ID) {
        entries.removeAll { $0.id == id }
    }
}

nonisolated enum LocalComicReadingPosition {
    private static func pathKey(_ url: URL) -> String { "reader.page.\(url.standardizedFileURL.path)" }
    private static func shelfKey(_ id: UUID) -> String { "reader.localShelf.page.\(id.uuidString)" }

    static func resume(url: URL, shelfID: UUID?, pageCount: Int, defaults: UserDefaults = .standard) -> Int {
        guard pageCount > 0 else { return 0 }
        let namedPosition = shelfID.flatMap { defaults.object(forKey: shelfKey($0)) as? Int }
        let page = namedPosition ?? defaults.integer(forKey: pathKey(url))
        return min(max(0, page), pageCount - 1)
    }

    /// Only call after successfully showing the page. Retain the old path key for unshelved reading.
    static func record(_ page: Int, url: URL, shelfID: UUID?, defaults: UserDefaults = .standard) {
        defaults.set(page, forKey: pathKey(url))
        if let shelfID { defaults.set(page, forKey: shelfKey(shelfID)) }
    }

    static func forgetShelfPosition(_ id: UUID, defaults: UserDefaults = .standard) {
        defaults.removeObject(forKey: shelfKey(id))
    }
}
