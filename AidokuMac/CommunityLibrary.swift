import AidokuRunner
import Combine
import Foundation

struct CommunityLibraryEntry: Codable, Identifiable {
    struct ID: Hashable {
        let sourceID: String
        let mangaKey: String
    }

    let sourceID: String
    let sourceName: String
    let mangaKey: String
    let title: String
    let url: URL?
    let cover: String?
    let viewer: AidokuRunner.Viewer

    var id: ID { ID(sourceID: sourceID, mangaKey: mangaKey) }

    var manga: AidokuRunner.Manga {
        .init(
            sourceKey: sourceID,
            key: mangaKey,
            title: title,
            cover: cover,
            url: url,
            viewer: viewer
        )
    }

    init(source: AidokuRunner.Source, manga: AidokuRunner.Manga) {
        sourceID = source.key
        sourceName = source.name
        mangaKey = manga.key
        title = manga.title
        url = manga.url
        cover = manga.cover
        viewer = manga.viewer
    }
}

@MainActor
final class CommunityLibrary: ObservableObject {
    @Published private(set) var entries: [CommunityLibraryEntry] = []
    private(set) var loadError: Error?

    init() {
        do {
            let file = try Self.fileURL()
            let data = try Data(contentsOf: file)
            entries = try JSONDecoder().decode([CommunityLibraryEntry].self, from: data)
        } catch let error as CocoaError where error.code == .fileReadNoSuchFile {
            // The library does not exist until the first addition.
        } catch {
            loadError = error
        }
    }

    func contains(_ id: CommunityLibraryEntry.ID) -> Bool {
        entries.contains { $0.id == id }
    }

    func add(_ entry: CommunityLibraryEntry) throws {
        guard !contains(entry.id) else { return }
        try save(entries + [entry])
    }

    func remove(_ id: CommunityLibraryEntry.ID) throws {
        guard contains(id) else { return }
        try save(entries.filter { $0.id != id })
    }

    private func save(_ updated: [CommunityLibraryEntry]) throws {
        if let loadError { throw loadError }
        let file = try Self.fileURL()
        try FileManager.default.createDirectory(
            at: file.deletingLastPathComponent(),
            withIntermediateDirectories: true
        )
        try JSONEncoder().encode(updated).write(to: file, options: .atomic)
        entries = updated
    }

    private static func fileURL() throws -> URL {
        try FileManager.default.url(
            for: .applicationSupportDirectory,
            in: .userDomainMask,
            appropriateFor: nil,
            create: true
        )
        .appendingPathComponent("AidokuMac", isDirectory: true)
        .appendingPathComponent("CommunityLibrary.json", isDirectory: false)
    }
}
