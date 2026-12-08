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

    init(backupBook: CommunityBackupLibraryMerge.Book, sourceName: String) {
        sourceID = backupBook.id.sourceID
        self.sourceName = sourceName
        mangaKey = backupBook.id.mangaKey
        title = backupBook.title
        url = backupBook.url
        cover = backupBook.cover?.absoluteString
        viewer = switch backupBook.viewer {
        case .unknown: .unknown
        case .rightToLeft: .rightToLeft
        case .leftToRight: .leftToRight
        case .vertical: .vertical
        case .webtoon: .webtoon
        }
    }
}

@MainActor
final class CommunityLibrary: ObservableObject {
    @Published private(set) var entries: [CommunityLibraryEntry] = []
    private(set) var loadError: Error?

    init() {
        do {
            entries = try Self.readEntries(from: Self.fileURL())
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

    func backupBooks() throws -> [CommunityBackupLibraryMerge.Book] {
        if let loadError { throw loadError }
        return try entries.map { entry in
            guard let id = CommunityBackupReconciliation.WorkID(sourceID: entry.sourceID, mangaKey: entry.mangaKey) else {
                throw CommunityBackupExport.ExportError.invalidWork
            }
            let viewer: CommunityBackupLibraryMerge.Book.Viewer = switch entry.viewer {
            case .unknown: .unknown
            case .rightToLeft: .rightToLeft
            case .leftToRight: .leftToRight
            case .vertical: .vertical
            case .webtoon: .webtoon
            @unknown default: .unknown
            }
            return .init(id: id, title: entry.title, url: entry.url?.absoluteString, cover: entry.cover, viewer: viewer.rawValue)
        }
    }

    /// Only apply the additions shown in the preview, against the latest readable library.
    func importBackup(_ plan: CommunityBackupLibraryMerge) throws -> Int {
        if let loadError { throw loadError }
        guard !plan.additions.isEmpty else { return 0 }

        let file = try Self.fileURL()
        let current: [CommunityLibraryEntry]
        do {
            current = try Self.readEntries(from: file)
        } catch let error as CocoaError where error.code == .fileReadNoSuchFile && entries.isEmpty {
            current = []
        }

        let sources = try CommunitySourceLoader.installedSources()
        let names = Dictionary(sources.map { ($0.id, $0.name) }, uniquingKeysWith: { first, _ in first })
        let merged = plan.merge(into: current, installedSources: Set(names.keys)) { entry in
            .init(sourceID: entry.sourceID, mangaKey: entry.mangaKey)
        } makeEntry: { book in
            CommunityLibraryEntry(backupBook: book, sourceName: names[book.id.sourceID] ?? book.id.sourceID)
        }
        guard let merged else { throw CocoaError(.fileReadUnknown) }
        if merged.added > 0 {
            try save(merged.entries, to: file)
        } else {
            entries = current
        }
        return merged.added
    }

    private static func readEntries(from url: URL) throws -> [CommunityLibraryEntry] {
        try JSONDecoder().decode([CommunityLibraryEntry].self, from: Data(contentsOf: url))
    }

    private func save(_ updated: [CommunityLibraryEntry], to destination: URL? = nil) throws {
        if let loadError { throw loadError }
        let file = try destination ?? Self.fileURL()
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
