import Combine
import CoreGraphics
import Foundation
import ZIPFoundation

@MainActor
final class LocalComicShelf: ObservableObject {
    typealias Entry = LocalComicShelfIndex.Entry

    @Published private(set) var index = LocalComicShelfIndex()
    @Published private var coverRevisions: [Entry.ID: UUID] = [:]
    private(set) var loadError: Error?

    private let coverQueue = CoverLoadQueue()
    private lazy var covers = CommunityCoverLoading<CGImage>(byteLimit: 48 * 1024 * 1024) { [weak self] key in
        guard let self, let id = UUID(uuidString: key.lastPathComponent),
              let entry = self.entries.first(where: { $0.id == id }), await self.coverQueue.acquire() else { return nil }
        defer { self.coverQueue.release() }
        guard let resolved = try? self.resolve(entry),
              let book = try? await LocalComicDocument.open(url: resolved.url, title: entry.title, managed: entry.managedArchive == true),
              let image = await book.cover() else { return nil }
        return .init(value: image, byteCount: image.bytesPerRow * image.height)
    }

    var entries: [Entry] { index.entries }

    func coverKey(for entry: Entry) -> URL {
        URL(fileURLWithPath: "/" + (coverRevisions[entry.id]?.uuidString ?? "original") + "/" + entry.id.uuidString)
    }

    func hasOPDSDownload(for key: String) -> Bool {
        guard let entry = index.opdsDownload(for: key), let url = try? Self.managedURL(for: entry.id) else { return false }
        return (try? url.resourceValues(forKeys: [.isRegularFileKey]).isRegularFile) == true
    }

    func cachedCover(for entry: Entry) -> CGImage? { covers.cached(coverKey(for: entry)) }

    func cover(for entry: Entry) async -> CGImage? { await covers.load(coverKey(for: entry)) }

    func loadDocument(for entry: Entry) async throws -> LocalComicDocument {
        let resolved = try resolve(entry)
        let book = try await LocalComicDocument.open(url: resolved.url, title: entry.title, managed: entry.managedArchive == true)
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

    func groupVolumes(_ ids: Set<Entry.ID>, title: String, into group: LocalComicShelfIndex.Group.ID?) throws {
        var next = index
        if let group { try next.move(ids, into: group) }
        else { try next.createGroup(title: title, entries: ids) }
        try save(next)
    }

    func separateVolume(_ id: Entry.ID) throws {
        var next = index
        try next.move([id], into: nil)
        try save(next)
    }

    func dissolveGroup(_ id: LocalComicShelfIndex.Group.ID) throws {
        var next = index
        next.dissolve(id)
        try save(next)
    }

    func groupOPDSDirectory(_ directory: OPDSDirectoryIdentity) throws {
        var next = index
        next.enableGroup(forDirectory: directory.key, title: directory.title)
        try save(next)
    }

    func inferOPDSGroup(_ directory: OPDSDirectoryIdentity) throws {
        var next = index
        next.inferGroup(forDirectory: directory.key, title: directory.title)
        try save(next)
    }

    func importOPDSArchive(
        _ file: URL, title: String, directoryKey: String?, acquisitionKey: String, inferredSeries: OPDSDirectoryIdentity?
    ) throws {
        if let loadError { throw loadError }
        guard let archive = try? Archive(url: file, accessMode: .read, pathEncoding: nil) else { throw OPDSClient.Failure.unreadableArchive }
        var pageCount = 0
        var entryCount = 0
        for item in archive {
            entryCount += 1
            guard entryCount <= 10_000 else { throw OPDSClient.Failure.unreadableArchive }
            if item.type == .file && LocalComicDocument.isReadableImagePath(item.path) {
                guard item.uncompressedSize > 0, item.uncompressedSize <= LocalComicDocument.maxManagedPageBytes else {
                    throw OPDSClient.Failure.unreadableArchive
                }
                pageCount += 1
            }
        }
        guard pageCount > 0 else { throw OPDSClient.Failure.unreadableArchive }
        if let existing = index.opdsDownload(for: acquisitionKey) {
            try Self.replaceOPDSArchive(file, for: existing.id)
            coverRevisions[existing.id] = UUID()
            return
        }
        var next = index
        if let series = inferredSeries, series.key == directoryKey {
            next.inferGroup(forDirectory: series.key, title: series.title, incomingTitle: title)
        }
        let entry = next.insert(title: title, bookmark: Data(), managedArchive: true, opdsDirectoryKey: directoryKey,
                                opdsAcquisitionKey: acquisitionKey)
        let destination = try Self.managedURL(for: entry.id)
        let files = FileManager.default
        try files.createDirectory(at: destination.deletingLastPathComponent(), withIntermediateDirectories: true)
        try files.moveItem(at: file, to: destination)
        do { try save(next) }
        catch {
            try? files.removeItem(at: destination)
            throw error
        }
    }

    private static func replaceOPDSArchive(_ file: URL, for id: Entry.ID) throws {
        let destination = try managedURL(for: id)
        let folder = destination.deletingLastPathComponent()
        let manager = FileManager.default
        try manager.createDirectory(at: folder, withIntermediateDirectories: true)
        // Stage on the destination volume. A failed download or validation never touches the current copy.
        let staged = folder.appendingPathComponent(".replacement-\(UUID().uuidString).cbz")
        try manager.moveItem(at: file, to: staged)
        defer { try? manager.removeItem(at: staged) }
        if manager.fileExists(atPath: destination.path) {
            _ = try manager.replaceItemAt(destination, withItemAt: staged, backupItemName: nil, options: .usingNewMetadataOnly)
        } else {
            try manager.moveItem(at: staged, to: destination)
        }
    }

    func resolve(_ entry: Entry) throws -> (url: URL, isStale: Bool) {
        if entry.managedArchive == true { return (try Self.managedURL(for: entry.id), false) }
        return try Self.resolve(entry.bookmark)
    }

    private static func managedURL(for id: UUID) throws -> URL {
        try CommunityMacStorage.root().appendingPathComponent("OPDSArchives", isDirectory: true)
            .appendingPathComponent(id.uuidString).appendingPathExtension("cbz")
    }

    func refreshBookmark(_ bookmark: Data, for id: Entry.ID) throws {
        var next = index
        next.refresh(bookmark, for: id)
        try save(next)
    }

    func remove(_ id: Entry.ID) throws {
        let wasManaged = entries.first { $0.id == id }?.managedArchive == true
        var next = index
        next.remove(id)
        try save(next)
        LocalComicReadingPosition.forgetShelfPosition(id)
        coverRevisions.removeValue(forKey: id)
        if wasManaged, let file = try? Self.managedURL(for: id) { try? FileManager.default.removeItem(at: file) }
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
