#if OPDS_SESSION_CHECKS
import Foundation

// Compile the production window session against in-memory peers only: no network, shelf or Keychain access.
@MainActor
final class OPDSClient {
    enum Failure: Error { case address, offline }
    static var load: (URL) async throws -> OPDSCatalogue = { _ in throw Failure.offline }
    let library: ShioriServerLibrary?
    init?(url: URL, credentials: OPDSCredentials) { library = ShioriServerLibrary(root: url) }
    func catalogue(at url: URL) async throws -> OPDSCatalogue { try await Self.load(url) }
    static func failureMessage(for error: Error) -> String { "offline" }
    func librarySummary() async throws -> ShioriServerLibrary.Summary { .init(series: 1, books: 2, changes: 7) }
    func disconnect() {}
}

enum LocalKeychainStore { enum Failure: Error {} }
struct OPDSServerStore {
    enum Failure: Error {}
    let servers: [OPDSSavedServer] = []
    let loadFailed = false
    func password(for server: OPDSSavedServer) async throws -> String? { fatalError() }
    func recordConnection(to url: URL, username: String, authentication: OPDSAuthentication) { fatalError() }
    func clearPreviousConnection(to url: URL, username: String, authentication: OPDSAuthentication) { fatalError() }
    func save(address: URL, username: String, authentication: OPDSAuthentication, name: String, rememberedPassword: String?) async throws { fatalError() }
    func forgetPassword(_ id: UUID) async throws { fatalError() }
    func remove(_ id: UUID) async throws { fatalError() }
}

enum LocalComicShelfIndex { struct Group { let id: UUID } }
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
        let session = OPDSWindowSession()
        let root = URL(string: "https://host.example/api/v1/series")!
        let library = ShioriServerLibrary(root: root)!
        let response = Data(#"{"items":[{"id":"s","title":"星"}],"next_cursor":"2"}"#.utf8)
        let volumes = Data(#"{"series":{"id":"s","title":"星"},"items":[{"id":"1","series_id":"s","legacy_id":"a","title":"星 第01卷","download_path":"/api/v1/books/1/download"},{"id":"2","series_id":"s","legacy_id":"b","title":"星 第02卷","download_path":"/api/v1/books/2/download"}]}"#.utf8)
        func finish() async { while session.isWorking { await Task.yield() } }
        OPDSClient.load = { try library.parse(response, from: $0) }
        session.address = root.absoluteString
        session.authentication = .bearer
        session.password = "fixture"
        session.savesServer = false
        session.connect(using: OPDSServerStore())
        await finish()
        precondition(session.canSearchLibrary && session.password.isEmpty)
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
        session.disconnect()
        precondition(session.route.isEmpty && session.client == nil)
        print("Window search, paging, refresh failure, cancellation, grouping and navigation passed")
    }
}
#endif
