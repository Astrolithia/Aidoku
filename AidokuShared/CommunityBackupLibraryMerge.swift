import Foundation

/// The exact additions offered by a backup preview. Applying the plan here only produces in-memory values.
nonisolated struct CommunityBackupLibraryMerge: Sendable {
    struct Book: Equatable, Sendable {
        enum Viewer: Int, Sendable {
            // Matches the raw values written by Aidoku's BackupManga.
            case unknown = 0, rightToLeft, leftToRight, vertical, webtoon
        }

        let id: CommunityBackupReconciliation.WorkID
        let title: String
        let url: URL?
        let cover: URL?
        let viewer: Viewer

        init(id: CommunityBackupReconciliation.WorkID, title: String, url: String?, cover: String?, viewer: Int?) {
            self.id = id
            self.title = title
            self.url = Self.webURL(url)
            self.cover = Self.webURL(cover)
            self.viewer = viewer.flatMap(Viewer.init(rawValue:)) ?? .unknown
        }

        private static func webURL(_ value: String?) -> URL? {
            guard let value, let url = URL(string: value), let scheme = url.scheme?.lowercased(),
                  scheme == "http" || scheme == "https", let host = url.host, !host.isEmpty,
                  url.user == nil, url.password == nil else { return nil }
            return url
        }
    }

    struct Result<Entry> {
        let entries: [Entry]
        let added: Int
    }

    let additions: [Book]

    /// Keep local entries and their order; recheck current identities and source availability at apply time.
    /// Unknown local state is not an empty library. Nothing outside the confirmed plan is ever added.
    func merge<Entry>(
        into currentEntries: [Entry]?, installedSources: Set<String>?,
        identity: (Entry) -> CommunityBackupReconciliation.WorkID?, makeEntry: (Book) -> Entry
    ) -> Result<Entry>? {
        guard let currentEntries, let installedSources else { return nil }
        var known = Set(currentEntries.compactMap(identity))
        var merged = currentEntries
        for book in additions where installedSources.contains(book.id.sourceID) && known.insert(book.id).inserted {
            merged.append(makeEntry(book))
        }
        return Result(entries: merged, added: merged.count - currentEntries.count)
    }
}
