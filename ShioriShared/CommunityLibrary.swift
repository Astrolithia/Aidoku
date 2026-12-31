import AidokuMacRunner
import Combine
import Foundation

struct CommunityLibraryEntry: Codable, Identifiable, Equatable {
    typealias ID = CommunityLibraryCategories.WorkID

    let sourceID: String
    let sourceName: String
    let mangaKey: String
    let title: String
    let url: URL?
    fileprivate(set) var cover: String?
    let viewer: AidokuMacRunner.Viewer

    var id: ID { ID(sourceID: sourceID, mangaKey: mangaKey) }

    var manga: AidokuMacRunner.Manga {
        .init(
            sourceKey: sourceID,
            key: mangaKey,
            title: title,
            cover: cover,
            url: url,
            viewer: viewer
        )
    }

    init(source: AidokuMacRunner.Source, manga: AidokuMacRunner.Manga) {
        sourceID = source.key
        sourceName = source.name
        mangaKey = manga.key
        title = CommunityMangaTitle.cleaned(manga.title, sourceID: sourceID)
        url = manga.url
        cover = manga.cover
        viewer = manga.viewer
    }

    // Read existing entries with the same rule. This does not rewrite the library on launch;
    // the next normal save/export uses the cleaned title and the original identity and metadata.
    init(from decoder: any Decoder) throws {
        let values = try decoder.container(keyedBy: CodingKeys.self)
        sourceID = try values.decode(String.self, forKey: .sourceID)
        sourceName = try values.decode(String.self, forKey: .sourceName)
        mangaKey = try values.decode(String.self, forKey: .mangaKey)
        title = CommunityMangaTitle.cleaned(try values.decode(String.self, forKey: .title), sourceID: sourceID)
        url = try values.decodeIfPresent(URL.self, forKey: .url)
        cover = try values.decodeIfPresent(String.self, forKey: .cover)
        viewer = try values.decode(AidokuMacRunner.Viewer.self, forKey: .viewer)
    }

    init(backupBook: CommunityBackupLibraryMerge.Book, sourceName: String) {
        sourceID = backupBook.id.sourceID
        self.sourceName = sourceName
        mangaKey = backupBook.id.mangaKey
        title = CommunityMangaTitle.cleaned(backupBook.title, sourceID: sourceID)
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
    let coverRepairs = CommunityCoverRepairs()
    @Published private(set) var coverRefreshRevision = 0

    /// A completed sync can leave both the work ID and the URL unchanged. Wake
    /// existing shelf/history cells too, including a previously failed image load.
    func refreshMissingCovers(
        overrides: CommunityCoverOverrides,
        installedSource: String? = nil,
        clearFailures: Bool = false
    ) {
        guard loadError == nil else { return }
        coverRepairs.prepareShelf(
            library: self,
            overrides: overrides,
            installedSource: installedSource,
            clearFailures: clearFailures
        )
        coverRefreshRevision &+= 1
    }

    @Published private(set) var entries: [CommunityLibraryEntry] = [] {
        didSet { rebuildShelfIndex() }
    }
    @Published private(set) var categoryIndex = CommunityLibraryCategories() {
        didSet { rebuildShelfIndex() }
    }
    private(set) var shelfRevision = 0
    private(set) var shelfIndex = CommunityShelfIndex<CommunityLibraryEntry, CommunityLibraryEntry.ID>(
        [],
        id: \.id,
        title: \.title,
        source: \.sourceID,
        name: \.sourceName,
        membership: [:]
    )
    private(set) var loadError: Error?
    private(set) var categoryLoadError: Error?

    init() {
        do {
            entries = try Self.readEntries(from: Self.fileURL())
        } catch let error as CocoaError where error.code == .fileReadNoSuchFile {
            // The library does not exist until the first addition.
        } catch {
            loadError = error
        }
        do {
            categoryIndex = try CommunityLibraryCategories.read(from: Self.fileURL(.categories))
        } catch let error as CocoaError where error.code == .fileReadNoSuchFile {
            // Older libraries have no category file.
        } catch {
            categoryLoadError = error
        }
        rebuildShelfIndex()
    }

    func entry(for id: CommunityLibraryEntry.ID) -> CommunityLibraryEntry? {
        shelfIndex.byID[id]
    }

    private func rebuildShelfIndex() {
        shelfRevision &+= 1
        shelfIndex = CommunityShelfIndex(
            entries,
            id: \.id,
            title: \.title,
            source: \.sourceID,
            name: \.sourceName,
            membership: categoryIndex.membershipByWork
        )
    }

    func createCategory(named name: String) throws -> UUID {
        try editCategories { try $0.create(named: name) }
    }

    func renameCategory(_ id: UUID, to name: String) throws {
        try editCategories { try $0.rename(id, to: name) }
    }

    func deleteCategory(_ id: UUID) throws {
        try editCategories { $0.delete(id) }
    }

    func assignCategories(_ ids: Set<UUID>, to work: CommunityLibraryEntry.ID) throws {
        guard contains(work) else { throw CommunityLibraryCategories.CategoryError.missingWork }
        try editCategories { try $0.assign(ids, to: work) }
    }

    private func editCategories<T>(_ edit: (inout CommunityLibraryCategories) throws -> T) throws -> T {
        if let categoryLoadError { throw categoryLoadError }
        var draft = categoryIndex
        let result = try edit(&draft)
        if draft != categoryIndex {
            try draft.write(to: Self.fileURL(.categories))
            categoryIndex = draft
        }
        return result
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

    /// Fill only missing cover fields. Recheck live entries in case of removal or changes during the fetch.
    @discardableResult
    func repairMissingCovers(_ candidates: [CommunityLibraryEntry.ID: CommunityWorkRecovery.CoverCandidate]) throws -> Int {
        guard !candidates.isEmpty else { return 0 }
        var updated = entries
        var repaired = 0
        for index in updated.indices {
            let entry = updated[index]
            guard let cover = CommunityWorkRecovery.missingCover(
                current: entry.cover, expected: entry.id, candidate: candidates[entry.id]
            ) else { continue }
            updated[index].cover = cover
            repaired += 1
        }
        if repaired > 0 { try save(updated) }
        return repaired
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
    func importBackup(_ plan: CommunityBackupLibraryMerge, history: CommunityReadingHistory, covers: CommunityCoverOverrides) async throws -> Int {
        if let loadError { throw loadError }
        guard !plan.additions.isEmpty else { return 0 }

        let state = try macBackupState()

        let sources = try CommunitySourceLoader.installedSources()
        let names = Dictionary(sources.map { ($0.id, $0.name) }, uniquingKeysWith: { first, _ in first })
        let merged = plan.merge(into: state.entries, installedSources: Set(names.keys)) { entry in
            .init(sourceID: entry.sourceID, mangaKey: entry.mangaKey)
        } makeEntry: { book in
            CommunityLibraryEntry(backupBook: book, sourceName: names[book.id.sourceID] ?? book.id.sourceID)
        }
        guard let merged else { throw CocoaError(.fileReadUnknown) }
        if merged.added > 0 {
            let works = Set(merged.entries.map(\.id))
            _ = try CommunityMacBackup.mergingShelf(works: works, index: state.categories, actions: [])
            // Re-adding a work also makes any retained local cover part of the next export.
            try await CommunityLocalBackups.validateMerge(
                state: .init(entries: merged.entries, categories: state.categories), history: history, covers: covers
            )
            let currentSources = try CommunitySourceLoader.installedSources()
            guard try macBackupState() == state,
                  Dictionary(currentSources.map { ($0.id, $0.name) }, uniquingKeysWith: { first, _ in first }) == names
            else { throw CommunityMacBackup.Failure.changedDuringCheck }
            try save(merged.entries)
        } else {
            entries = state.entries
        }
        return merged.added
    }

    struct MacBackupState: Equatable {
        let entries: [CommunityLibraryEntry]
        let categories: CommunityLibraryCategories
    }

    func macBackupState() throws -> MacBackupState {
        guard loadError == nil, categoryLoadError == nil else { throw CommunityMacBackup.Failure.unreadableLocalData }
        let liveBooks: [CommunityLibraryEntry]
        let liveCategories: CommunityLibraryCategories
        do {
            do { liveBooks = try Self.readEntries(from: Self.fileURL()) }
            catch let error as CocoaError where (error.code == .fileReadNoSuchFile || error.code == .fileNoSuchFile) && entries.isEmpty { liveBooks = [] }
            do { liveCategories = try CommunityLibraryCategories.read(from: Self.fileURL(.categories)) }
            catch let error as CocoaError where (error.code == .fileReadNoSuchFile || error.code == .fileNoSuchFile) && categoryIndex.categories.isEmpty {
                liveCategories = CommunityLibraryCategories()
            }
        } catch { throw CommunityMacBackup.Failure.unreadableLocalData }
        return .init(entries: liveBooks, categories: liveCategories)
    }

    func applyMacBackup(
        books: [CommunityMacBackup.Book], categories: [CommunityLibraryCategories.MissingCategory],
        validateAdditions: (MacBackupState) async throws -> Void
    ) async throws -> CommunityMacBackupRestore.Summary {
        // Preserve live records from another window or process. Write append-only changes, never the backup's original index.
        let state = try macBackupState()
        var known = Set(state.entries.map(\.id))
        var next = state.entries
        for book in books {
            guard let work = CommunityBackupReconciliation.WorkID(sourceID: book.id.sourceID, mangaKey: book.id.mangaKey),
                  known.insert(book.id).inserted else { continue }
            next.append(.init(backupBook: .init(id: work, title: book.title, url: nil, cover: nil, viewer: book.aidokuViewer), sourceName: book.sourceName))
        }
        let added = try CommunityMacBackup.mergingShelf(works: known, index: state.categories, actions: categories)
        try await validateAdditions(.init(entries: next, categories: added.index))
        guard try macBackupState() == state else { throw CommunityMacBackup.Failure.changedDuringCheck }
        var report = CommunityMacBackupRestore.Summary()
        if next.count > state.entries.count {
            try save(next)
            report.books = next.count - state.entries.count
        } else { entries = state.entries }
        let index = added.index
        if index != state.categories {
            do {
                try index.write(to: Self.fileURL(.categories))
                categoryIndex = index
                report.categories = added.categories
                report.memberships = added.memberships
            } catch {
                categoryIndex = state.categories
                report.failures.append("无法保存分类。已恢复的作品仍在，可重新预览后重试分类。")
            }
        } else { categoryIndex = state.categories }
        return report
    }

    /// Retain metadata and order for works already on this device. Only identity and
    /// display fields cross devices; never replace a local URL with a remote value.
    func installSyncedShelf(_ shelf: DAVShelf) throws {
        let state = try macBackupState()
        let allowed = shelf.ids
        let existing = Set(state.entries.map(\.id))
        var next = state.entries.filter { allowed.contains($0.id) }
        for book in shelf.books where !existing.contains(book.id) {
            guard let id = CommunityBackupReconciliation.WorkID(sourceID: book.id.sourceID, mangaKey: book.id.mangaKey)
            else { throw DAVFailure.invalid }
            let item = CommunityBackupLibraryMerge.Book(id: id, title: book.title, url: nil, cover: nil, viewer: book.aidokuViewer)
            next.append(.init(backupBook: item, sourceName: book.sourceName))
        }
        let order = Dictionary(uniqueKeysWithValues: state.categories.categories.enumerated().map { ($0.element.id, $0.offset) })
        let categories = shelf.categories.sorted { (order[$0.id] ?? Int.max) < (order[$1.id] ?? Int.max) }
        var index = CommunityLibraryCategories()
        _ = index.restoreMissingCategories(categories.map {
            .init(id: $0.id, name: $0.name, canCreate: true, members: Set($0.members))
        }, allowing: allowed)
        try saveShelf(next, categories: index, previous: state)
    }

    func migrate(_ original: CommunityLibraryEntry.ID, to target: CommunityLibraryEntry, replacing: Bool) throws {
        let state = try macBackupState()
        guard let position = state.entries.firstIndex(where: { $0.id == original }),
              original.sourceID != target.sourceID else { throw DAVFailure.localChanged }
        var next = state.entries
        if replacing { next.remove(at: position) }
        if !next.contains(where: { $0.id == target.id }) {
            next.insert(target, at: replacing ? position : position + 1)
        }
        var index = state.categories
        try index.assign(index.categoryIDs(for: original).union(index.categoryIDs(for: target.id)), to: target.id)
        if replacing { try index.assign([], to: original) }
        try saveShelf(next, categories: index, previous: state)
    }

    private func saveShelf(_ next: [CommunityLibraryEntry], categories index: CommunityLibraryCategories,
                           previous state: MacBackupState) throws {
        let changed = index != state.categories
        if changed { try index.write(to: Self.fileURL(.categories)) }
        do {
            if next.map(\.id) != state.entries.map(\.id) { try save(next) } else { entries = state.entries }
            categoryIndex = index
        } catch {
            if changed { try state.categories.write(to: Self.fileURL(.categories)) }
            throw error
        }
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

    private enum StoreFile: String {
        case library = "CommunityLibrary.json"
        case categories = "CommunityLibraryCategories.json"
    }

    private static func fileURL(_ kind: StoreFile = .library) throws -> URL {
        try CommunityMacStorage.root()
        .appendingPathComponent(kind.rawValue, isDirectory: false)
    }
}
