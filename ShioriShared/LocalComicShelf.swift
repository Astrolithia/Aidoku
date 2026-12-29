import Combine
import CoreGraphics
import Foundation
import ZIPFoundation

@MainActor
final class LocalComicShelf: ObservableObject {
    typealias Entry = LocalComicShelfIndex.Entry

    @Published private(set) var index = LocalComicShelfIndex()
    @Published private var coverRevisions: [Entry.ID: UUID] = [:]
    @Published private(set) var loadError: Error?

    private let coverQueue = CoverLoadQueue()
    private lazy var covers = CommunityCoverLoading<CGImage>(byteLimit: 48 * 1024 * 1024) { [weak self] key in
        guard let self, let id = UUID(uuidString: key.lastPathComponent),
              let entry = self.entries.first(where: { $0.id == id }), await self.coverQueue.acquire() else { return nil }
        defer { self.coverQueue.release() }
        guard let resolved = try? self.resolve(entry),
              let book = try? await LocalComicDocument.open(url: resolved.url, title: entry.title,
                                                            managed: entry.managedArchive == true, coverOnly: true),
              let image = await book.cover() else { return nil }
        return .init(value: image, byteCount: image.bytesPerRow * image.height)
    }

    var entries: [Entry] { index.entries }

    func coverKey(for entry: Entry) -> URL {
        URL(fileURLWithPath: "/" + (coverRevisions[entry.id]?.uuidString ?? "original") + "/" + entry.id.uuidString)
    }

    func hasOPDSDownload(for key: String) -> Bool {
        guard let entry = index.opdsDownload(for: key), let url = try? Self.managedURL(for: entry) else { return false }
        return (try? url.resourceValues(forKeys: [.isRegularFileKey]).isRegularFile) == true
    }

    func cachedCover(for entry: Entry) -> CGImage? { covers.cached(coverKey(for: entry)) }

    func cover(for entry: Entry) async -> CGImage? { await covers.load(coverKey(for: entry)) }

    func loadDocument(for entry: Entry) async throws -> LocalComicDocument {
        let resolved = try resolve(entry)
        var book = try await LocalComicDocument.open(url: resolved.url, title: entry.title, managed: entry.managedArchive == true)
        if let edition = entry.shioriEdition {
            if edition.format == .cbz, edition.pages == book.pageCount {
                book.shioriEdition = edition
            } else if edition.format == .epub, let text = book.novelText, LocalEPUB.TextLength(text).matches(edition.characters) {
                book.shioriEdition = edition
            }
        }
        if resolved.isStale, let bookmark = try? Self.bookmark(for: resolved.url) {
            try? refreshBookmark(bookmark, for: entry.id)
        }
        return book
    }

    func addWhileReading(_ playback: LocalComicPlayback) throws {
        let document = playback.document
        let position = LocalComicReadingPosition.resume(url: document.url, shelfID: playback.shelfID, pageCount: document.pageCount)
        let entry = try add(url: document.url, title: document.title)
        playback.shelfID = entry.id
        LocalComicReadingPosition.record(position, url: document.url, shelfID: entry.id)
    }

    init() { reload() }

    func reload() {
        do {
            let current = try Self.readIndex(at: Self.fileURL())
            if current != index { index = current }
            if loadError != nil { loadError = nil }
        } catch {
            loadError = error
        }
    }

    func entry(for url: URL) -> Entry? {
        index.entry(for: url) { data in try? Self.resolve(data).url }
    }

    func contains(_ id: Entry.ID) -> Bool { entries.contains { $0.id == id } }

    func add(url: URL, title: String) throws -> Entry {
        try updateIndex { next in
            if let existing = next.entry(for: url, resolving: { try? Self.resolve($0).url }) { return existing }
            return try next.insert(title: title, bookmark: Self.bookmark(for: url))
        }
    }

    func groupVolumes(_ ids: Set<Entry.ID>, title: String, into group: LocalComicShelfIndex.Group.ID?) throws {
        try updateIndex { next in
            if let group { try next.move(ids, into: group) }
            else { try next.createGroup(title: title, entries: ids) }
        }
    }

    func separateVolume(_ id: Entry.ID) throws { try updateIndex { try $0.move([id], into: nil) } }

    func dissolveGroup(_ id: LocalComicShelfIndex.Group.ID) throws {
        try updateIndex { $0.dissolve(id) }
        LocalComicReadingPosition.forgetGroup(id)
    }

    func groupOPDSDirectory(_ directory: OPDSDirectoryIdentity) throws {
        try updateIndex { $0.enableGroup(forDirectory: directory.key, title: directory.title) }
    }

    func inferOPDSGroup(_ directory: OPDSDirectoryIdentity) throws {
        try updateIndex { $0.inferGroup(forDirectory: directory.key, title: directory.title) }
    }

    func importOPDSArchive(
        _ archive: ValidatedOPDSArchive, title: String, directoryKey: String?, acquisitionKey: String, inferredSeries: OPDSDirectoryIdentity?,
        edition: ShioriBookEdition? = nil
    ) throws {
        let file = archive.url
        let isEPUB = archive.format == .epub
        let verified: ShioriBookEdition?
        if let edition {
            if !isEPUB, edition.format == .cbz, edition.pages == archive.pageCount {
                verified = edition
            } else if isEPUB, edition.format == .epub, archive.textLength?.matches(edition.characters) == true {
                verified = edition
            } else {
                verified = nil
            }
        } else {
            verified = nil
        }
        var newFile: URL?
        do {
            let replacedID: Entry.ID? = try updateIndex { next in
                if let existing = next.opdsDownload(for: acquisitionKey) {
                    guard existing.managedExtension == archive.format.rawValue else {
                        throw OPDSClient.Failure.unreadableArchive(archive.format)
                    }
                    try Self.replaceOPDSArchive(file, for: existing)
                    next.setEdition(verified, for: existing.id)
                    return existing.id
                }
                if !isEPUB, let series = inferredSeries, series.key == directoryKey {
                    next.inferGroup(forDirectory: series.key, title: series.title, incomingTitle: title)
                }
                let entry = next.insert(title: title, bookmark: Data(), managedArchive: true, managedEPUB: isEPUB,
                                        opdsDirectoryKey: directoryKey, opdsAcquisitionKey: acquisitionKey)
                next.setEdition(verified, for: entry.id)
                let destination = try Self.managedURL(for: entry)
                let files = FileManager.default
                try files.createDirectory(at: destination.deletingLastPathComponent(), withIntermediateDirectories: true)
                try files.moveItem(at: file, to: destination)
                newFile = destination
                return nil
            }
            if let replacedID { coverRevisions[replacedID] = UUID() }
        } catch {
            if let newFile { try? FileManager.default.removeItem(at: newFile) }
            throw error
        }
    }

    private static func replaceOPDSArchive(_ file: URL, for entry: Entry) throws {
        let destination = try managedURL(for: entry)
        let folder = destination.deletingLastPathComponent()
        let manager = FileManager.default
        try manager.createDirectory(at: folder, withIntermediateDirectories: true)
        // Stage on the destination volume. A failed download or validation never touches the current copy.
        let staged = folder.appendingPathComponent(".replacement-\(UUID().uuidString)").appendingPathExtension(entry.managedExtension)
        try manager.moveItem(at: file, to: staged)
        defer { try? manager.removeItem(at: staged) }
        if manager.fileExists(atPath: destination.path) {
            _ = try manager.replaceItemAt(destination, withItemAt: staged, backupItemName: nil, options: .usingNewMetadataOnly)
        } else {
            try manager.moveItem(at: staged, to: destination)
        }
    }

    func resolve(_ entry: Entry) throws -> (url: URL, isStale: Bool) {
        if entry.managedArchive == true { return (try Self.managedURL(for: entry), false) }
        return try Self.resolve(entry.bookmark)
    }

    private static func managedURL(for entry: Entry) throws -> URL {
        try CommunityMacStorage.root().appendingPathComponent("OPDSArchives", isDirectory: true)
            .appendingPathComponent(entry.id.uuidString).appendingPathExtension(entry.managedExtension)
    }

    func refreshBookmark(_ bookmark: Data, for id: Entry.ID) throws {
        try updateIndex { $0.refresh(bookmark, for: id) }
    }

    func remove(_ id: Entry.ID) throws {
        let removed: (id: Entry.ID, archive: URL?)? = try updateIndex { next in
            guard let entry = next.entries.first(where: { $0.id == id }) else { return nil }
            let archive = entry.managedArchive == true ? try Self.managedURL(for: entry) : nil
            next.remove(id)
            return (entry.id, archive)
        }
        guard let (id, archive) = removed else { return }
        LocalComicReadingPosition.forgetShelfPosition(id, managedArchive: archive)
        coverRevisions.removeValue(forKey: id)
        if let archive {
            let key = archive.standardizedFileURL.path
            let source = LocalComicDocument.sourceID
            ShioriBookmarkStore.shared.removeLocalBookmarks(for: archive)
            CommunityMangaOverrides.removeSettings(sourceID: source, mangaKey: key)
            for chapter in ["local-pages", "local-\(id.uuidString)"] {
                CommunityChapterProgress(sourceID: source, mangaKey: key, chapterKey: chapter).removeLocalReaderSettings()
            }
            do { try FileManager.default.removeItem(at: archive) }
            catch CocoaError.fileNoSuchFile { /* The download was already missing. */ }
            catch { throw RemovalError.archive }
        }
    }

    enum RemovalError: LocalizedError {
        case archive
        var errorDescription: String? { "已移出书库，但未能删除磁盘上的副本。" }
    }

#if os(iOS)
    /// Import a user-selected or Files-shared CBZ/ZIP/EPUB as a managed copy inside the app sandbox
    /// so iOS never revokes file access after relaunch.
    func importLocalArchive(from sourceURL: URL) async throws -> Entry {
        let accessed = sourceURL.startAccessingSecurityScopedResource()
        defer { if accessed { sourceURL.stopAccessingSecurityScopedResource() } }
        let ext = sourceURL.pathExtension.lowercased()
        let isEPUB = ext == "epub"
        let doc = try await LocalComicDocument.open(url: sourceURL, managed: true, coverOnly: false)
        var newFile: URL?
        do {
            let created: Entry = try updateIndex { next in
                let entry = next.insert(title: doc.title, bookmark: Data(), managedArchive: true, managedEPUB: isEPUB)
                let destination = try Self.managedURL(for: entry)
                let files = FileManager.default
                try files.createDirectory(at: destination.deletingLastPathComponent(), withIntermediateDirectories: true)
                try files.copyItem(at: sourceURL, to: destination)
                newFile = destination
                return entry
            }
            return created
        } catch {
            if let newFile { try? FileManager.default.removeItem(at: newFile) }
            throw error
        }
    }
#endif

    static func bookmark(for url: URL) throws -> Data {
        let access = url.startAccessingSecurityScopedResource()
        defer { if access { url.stopAccessingSecurityScopedResource() } }
#if os(macOS)
        return try url.bookmarkData(options: [.withSecurityScope, .securityScopeAllowOnlyReadAccess],
                                    includingResourceValuesForKeys: nil, relativeTo: nil)
#else
        return try url.bookmarkData(options: .minimalBookmark, includingResourceValuesForKeys: nil, relativeTo: nil)
#endif
    }

    static func resolve(_ data: Data) throws -> (url: URL, isStale: Bool) {
        var isStale = false
#if os(macOS)
        let url = try URL(resolvingBookmarkData: data, options: [.withSecurityScope, .withoutUI, .withoutMounting],
                          relativeTo: nil, bookmarkDataIsStale: &isStale)
#else
        let url = try URL(resolvingBookmarkData: data, options: [], relativeTo: nil, bookmarkDataIsStale: &isStale)
#endif
        return (url, isStale)
    }

    private static func fileURL() throws -> URL {
        try CommunityMacStorage.root().appendingPathComponent("LocalComicShelf.json")
    }

    private static func readIndex(at file: URL) throws -> LocalComicShelfIndex {
        do { return try JSONDecoder().decode(LocalComicShelfIndex.self, from: Data(contentsOf: file)) }
        catch let error as CocoaError where error.code == .fileReadNoSuchFile || error.code == .fileNoSuchFile {
            return LocalComicShelfIndex()
        }
    }

    /// Two app instances (for example an installed version and Xcode) may share this container.
    /// Coordinate the read, change and atomic write of the whole index, not a stale in-memory copy.
    private func updateIndex<Value>(_ change: (inout LocalComicShelfIndex) throws -> Value) throws -> Value {
        let file = try Self.fileURL()
        try FileManager.default.createDirectory(at: file.deletingLastPathComponent(), withIntermediateDirectories: true)
        var coordinationError: NSError?
        var result: Result<(LocalComicShelfIndex, Value), Error>?
        NSFileCoordinator().coordinate(writingItemAt: file, options: .forReplacing, error: &coordinationError) { url in
            result = Result {
                let stored = try Self.readIndex(at: url)
                var next = stored
                let value = try change(&next)
                if next != stored { try JSONEncoder().encode(next).write(to: url, options: .atomic) }
                return (next, value)
            }
        }
        if let coordinationError { throw coordinationError }
        guard let result else { throw CocoaError(.fileWriteUnknown) }
        let (next, value) = try result.get()
        if next != index { index = next }
        if loadError != nil { loadError = nil }
        return value
    }
}
