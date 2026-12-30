#if OPDS_SESSION_CHECKS
import Foundation

// Compile the production window session against in-memory peers only: no network, shelf or Keychain access.
@MainActor
final class OPDSClient {
    enum Failure: Error { case address, offline }
    static var load: (URL) async throws -> OPDSCatalogue = { _ in throw Failure.offline }
    let library: ShioriServerLibrary?
    let access = ShioriLibraryAccess()
    struct DeleteBookOutcome: Equatable, Sendable {
        let deleted: Bool
        let book_id: String
        let series_id: String
        let series_deleted: Bool
        let files_deleted: Int
    }
    struct DeleteSeriesOutcome: Equatable, Sendable {
        let deleted: Bool
        let series_id: String
        let books_deleted: Int
        let files_deleted: Int
    }
    var categoryAttempts = 0
    var deleteBookAttempts: [(String, Bool)] = []
    var deleteSeriesAttempts: [(String, Bool)] = []
    var nextDeleteBookSeriesDeleted = false
    func updateSeriesCategory(seriesID: String, category: String) async throws {
        categoryAttempts += 1
        throw Failure.offline
    }
    func deleteBook(bookID: String, deleteFile: Bool) async throws -> DeleteBookOutcome {
        deleteBookAttempts.append((bookID, deleteFile))
        return .init(deleted: true, book_id: bookID, series_id: "s", series_deleted: nextDeleteBookSeriesDeleted, files_deleted: deleteFile ? 1 : 0)
    }
    func deleteSeries(seriesID: String, deleteFile: Bool) async throws -> DeleteSeriesOutcome {
        deleteSeriesAttempts.append((seriesID, deleteFile))
        return .init(deleted: true, series_id: seriesID, books_deleted: 1, files_deleted: deleteFile ? 1 : 0)
    }
    init?(url: URL, credentials: OPDSCredentials) { library = ShioriServerLibrary(root: url) }
    func catalogue(at url: URL) async throws -> OPDSCatalogue { try await Self.load(url) }
    static func failureMessage(for error: Error) -> String { "offline" }
    var summaryCount = 0
    func librarySummary() async throws -> ShioriServerLibrary.Summary {
        summaryCount += 1
        let summary = ShioriServerLibrary.Summary(series: 1, books: 2, changes: 7, token_scope: "write")
        access.finish(access.begin(), summary: summary)
        return summary
    }
    func disconnect() { access.disconnect() }
}

enum LocalKeychainStore { enum Failure: Error {} }
struct OPDSServerStore {
    enum Failure: Error {}
    let servers: [OPDSSavedServer] = []
    let loadFailed = false
    let previousServer: OPDSSavedServer? = nil
    func password(for server: OPDSSavedServer) async throws -> String? { fatalError() }
    func recordConnection(to url: URL, username: String, authentication: OPDSAuthentication) { fatalError() }
    func clearPreviousConnection(to url: URL, username: String, authentication: OPDSAuthentication) { fatalError() }
    func save(address: URL, username: String, authentication: OPDSAuthentication, name: String, rememberedPassword: String?) async throws { fatalError() }
    func forgetPassword(_ id: UUID) async throws { fatalError() }
    func remove(_ id: UUID) async throws { fatalError() }
}

struct LocalComicShelf {
    func inferOPDSGroup(_ directory: OPDSDirectoryIdentity) throws { fatalError() }
    func groupOPDSDirectory(_ directory: OPDSDirectoryIdentity) throws { fatalError() }
    func dissolveGroup(_ id: UUID) throws { fatalError() }
}
struct OPDSDownloadQueue {
    struct Failed { typealias ID = UUID }
    func reset() {}
    func enqueue(_ acquisition: OPDSAcquisition, acquisitionKey: String, title: String, directoryKey: String?,
                 inferredSeries: OPDSDirectoryIdentity?, client: OPDSClient, shelf: LocalComicShelf) { fatalError() }
    func retry(_ id: UUID, client: OPDSClient, shelf: LocalComicShelf) { fatalError() }
}

@main
struct WindowChecks {
    @MainActor static func main() async throws {
        let workspace = OPDSWorkspace()
        let session = workspace.current
        let root = URL(string: "https://host.example/api/v1/series")!
        let library = ShioriServerLibrary(root: root)!
        let response = Data(#"{"items":[{"id":"s","title":"星"}],"next_cursor":"2"}"#.utf8)
        let volumes = Data(#"{"series":{"id":"s","title":"星"},"items":[{"id":"1","series_id":"s","legacy_id":"a","title":"星 第01卷","download_path":"/api/v1/books/1/download"},{"id":"2","series_id":"s","legacy_id":"b","title":"星 第02卷","download_path":"/api/v1/books/2/download"}]}"#.utf8)
        func finish() async { while session.isWorking { await Task.yield() } }
        OPDSClient.load = { try library.parse(response, from: $0) }
        session.address = "https://host.example/api/v1"
        session.authentication = .bearer
        session.password = "fixture"
        session.savesServer = false
        session.connect(using: OPDSServerStore())
        await finish()
        precondition(session.canSearchLibrary && session.password.isEmpty && session.route.first?.url == root)
        precondition(workspace.writableIngestSession === session)
        await session.refreshAccess(for: session.route[0], client: session.client!)
        precondition(session.client?.summaryCount == 1)
        session.searchLibrary("星")
        await finish()
        let first = session.route[0]
        precondition(first.url.query != nil && first.feed.title == "搜索：星")
        OPDSClient.load = { _ in throw OPDSClient.Failure.offline }
        session.searchLibrary("失败")
        await finish()
        precondition(session.route[0].id == first.id && session.failure != nil)
        OPDSClient.load = { try library.parse(Data(#"{"items":[]}"#.utf8), from: $0) }
        session.browseNext(first.feed.next!)
        await finish()
        precondition(session.route.count == 2 && session.route.last?.url == first.feed.next)
        session.goBack()
        OPDSClient.load = { try library.parse(volumes, from: $0) }
        session.browseDirectory(first.feed.entries[0].directory!, title: "星")
        await finish()
        let original = session.route.last!
        let client = session.client!
        let fixture = URL(fileURLWithPath: "/synthetic/example.epub")
        client.access.finish(client.access.begin(), summary: .init(series: 1, books: 2, changes: 18, token_scope: "read"))
        workspace.enqueueIngestURLs([fixture])
        session.saveCategory("test", for: "s")
        await finish()
        precondition(client.categoryAttempts == 0 && workspace.pendingIngestURLs.isEmpty)
        client.access.finish(client.access.begin(), summary: .init(series: 1, books: 2, changes: 18, token_scope: "write"))
        workspace.enqueueIngestURLs([fixture])
        precondition(workspace.consumePendingIngestURLs(for: client) == [fixture])
        workspace.enqueueIngestURLs([fixture])
        client.access.finish(client.access.begin(), summary: .init(series: 1, books: 2, changes: 18, token_scope: "read"))
        precondition(workspace.consumePendingIngestURLs(for: client).isEmpty)
        client.access.finish(client.access.begin(), summary: .init(series: 1, books: 2, changes: 18, token_scope: "write"))
        session.saveCategory("test", for: "another-series")
        session.saveCategory("test", for: "s")
        await finish()
        precondition(client.categoryAttempts == 1 && session.failure != nil)
        session.searchText = "02"
        precondition(!session.canSearchLibrary && session.route.last?.visibleFeed.entries.count == 1)
        precondition(session.recognizedSeries != nil)
        OPDSClient.load = { _ in throw OPDSClient.Failure.offline }
        await session.pullToRefresh()
        precondition(session.route.last?.id == original.id && session.failure != nil && session.searchText == "02")
        OPDSClient.load = { url in
            precondition(url == original.url)
            return try library.parse(volumes, from: url)
        }
        session.refresh()
        session.cancelWork()
        await finish()
        precondition(session.route.last?.id == original.id && session.failure == nil)
        session.refresh()
        session.searchText = "01"
        await finish()
        precondition(session.route.last?.id != original.id && session.route.last?.directory == original.directory)
        precondition(session.searchText == "01" && session.route.last?.visibleFeed.entries.first?.title == "星 第01卷")
        session.goBack()
        precondition(session.route.last?.id == first.id && session.searchText.isEmpty)
        let suite = "shiori.fixture." + UUID().uuidString
        let defaults = UserDefaults(suiteName: suite)!
        defer { defaults.removePersistentDomain(forName: suite) }
        let bookmark = ShioriUpdateBookmark(library: library, defaults: defaults)!
        let volume = ShioriServerLibrary.Updates.Item(id: 1, title: "星 第01卷", kind: .book(pages: 50, version: 1),
                                                         directory: first.feed.entries[0].directory!)
        session.openUpdatedSeries(volume)
        await finish()
        precondition(session.route.last?.directory == original.directory && session.recognizedSeries != nil)
        session.goBack()
        OPDSClient.load = { _ in throw OPDSClient.Failure.offline }
        session.reloadLibrary(after: 0, bookmark: bookmark)
        await finish()
        precondition(session.failure != nil && bookmark.cursor == 0 && session.route.last?.id == first.id)
        OPDSClient.load = { try library.parse(response, from: $0) }
        session.reloadLibrary(after: 0, bookmark: bookmark)
        session.cancelWork()
        await finish()
        precondition(bookmark.cursor == 0 && session.route.last?.id == first.id)
        session.reloadLibrary(after: 0, bookmark: bookmark)
        await finish()
        precondition(bookmark.cursor == 7 && session.route.count == 1 && session.route.first?.url == root)
        let secondFile = URL(fileURLWithPath: "/synthetic/second.cbz")
        workspace.enqueueIngestURLs([fixture])
        workspace.enqueueIngestURLs([secondFile])
        workspace.newConnection()
        let other = workspace.current
        other.address = "https://other.example/api/v1"
        other.authentication = .bearer
        other.password = "fixture"
        other.savesServer = false
        let secondLibrary = ShioriServerLibrary(root: URL(string: "https://other.example/api/v1/series")!)!
        OPDSClient.load = { try secondLibrary.parse(response, from: $0) }
        other.connect(using: OPDSServerStore())
        while other.isWorking { await Task.yield() }
        guard let secondClient = other.client else { preconditionFailure("second fixture did not connect") }
        precondition(workspace.consumePendingIngestURLs(for: secondClient).isEmpty)
        secondClient.access.finish(secondClient.access.begin(), summary: .init(series: 1, books: 2, changes: 19, token_scope: "read"))
        workspace.enqueueIngestURLs([secondFile])
        precondition(workspace.current === other && workspace.writableIngestSession == nil)
        workspace.show(session)
        precondition(workspace.consumePendingIngestURLs(for: client) == [fixture, secondFile])
        workspace.close()
        precondition(session.route.isEmpty && session.client == nil && !client.access.canWrite)
        print("Window search, paging, refresh failure, cancellation, grouping and navigation passed")
    }
}
#endif
