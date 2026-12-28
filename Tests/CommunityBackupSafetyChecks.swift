import Combine
import Foundation

// Exercise the real coordinator and archive without opening the app's storage.
enum CommunityMacStorage {
    static let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString, isDirectory: true)
    static func root() throws -> URL { directory }
}

struct CommunityLibraryEntry: Equatable {
    typealias ID = CommunityLibraryCategories.WorkID
    let id: ID
    let title = "Fixture"
    let sourceName = "Local"
    enum Viewer: Int { case page = 1 }
    let viewer = Viewer.page
}

final class CommunityLibrary {
    struct MacBackupState: Equatable {
        var entries: [CommunityLibraryEntry] = []
        var categories = CommunityLibraryCategories()
    }
    var state = MacBackupState()
    func macBackupState() throws -> MacBackupState { state }
}

struct CommunityHistoryEntry: Equatable {
    let manga: CommunityLibraryEntry
    let chapterKey = "first"
    let chapterTitle = "First"
    let lastReadAt = Date()
}

final class CommunityReadingHistory {
    var entries: [CommunityHistoryEntry] = []
    let storageError: String? = nil
    let backupChapterIDs: Set<CommunityBackupReconciliation.ChapterID>? = []
}

@main
struct CommunityBackupSafetyChecks {
    static func main() async throws {
        defer { try? FileManager.default.removeItem(at: CommunityMacStorage.directory) }
        let backups = CommunityLocalBackups.shared
        let library = CommunityLibrary(), history = CommunityReadingHistory(), covers = CommunityCoverOverrides()
        let book = CommunityLibraryEntry(id: .init(sourceID: "zh.fixture", mangaKey: UUID().uuidString))
        var applied = 0
        func restore() async throws {
            try await backups.protect(library: library, history: history, covers: covers) { applied += 1 }
        }
        try await restore()
        precondition(applied == 1 && backups.items.isEmpty)
        library.state.entries = [book]
        // A published archive listing gives a deterministic edit after save and before apply.
        func expectRejection(_ change: @escaping () -> Void) async throws {
            let observation = backups.$items.dropFirst().prefix(1).sink { _ in change() }
            defer { observation.cancel() }
            do {
                try await restore()
                throw NSError(domain: "AppliedAfterSnapshotChanged", code: applied)
            } catch CommunityMacBackup.Failure.changedDuringCheck {}
            precondition(applied == 1 && !backups.busy)
            let data = try Data(contentsOf: backups.items[0].url)
            let copy = try CommunityMacBackup.decodeIfSupported(data)
            precondition(copy?.books.map(\.id) == [book.id])
        }
        try await expectRejection { library.state.entries = [] }
        library.state.entries = [book]
        try await expectRejection { history.entries = [.init(manga: book)] }
        var categories = library.state.categories
        _ = try categories.create(named: "Fixture")
        try await expectRejection { library.state.categories = categories }
        let chapter = CommunityChapterProgress(sourceID: book.id.sourceID, mangaKey: book.id.mangaKey, chapterKey: "first")
        // Registration is process-local; never persist test progress to the user's defaults.
        try await expectRejection { UserDefaults.standard.register(defaults: [chapter.pageKey: 2]) }
        let image = Data(base64Encoded: "iVBORw0KGgoAAAANSUhEUgAAAAEAAAABCAQAAAC1HAwCAAAAC0lEQVR42mNk+A8AAQUBAScY42YAAAAASUVORK5CYII=")!
        try await expectRejection {
            let installed = try? covers.restoreMissingCover(.init(work: book.id, bytes: image))
            precondition(installed == true)
        }
        try await restore()
        precondition(applied == 2 && backups.items.count == 5)
        let data = try Data(contentsOf: backups.items[0].url)
        let latest = try CommunityMacBackup.decodeIfSupported(data)
        precondition(latest?.progress.first?.pageIndex == 2 && latest?.covers.first?.bytes == image)
        print("PASS: empty library, shelf/history/category/progress/cover edits during safety save, readable copies and clean retry")
    }
}
