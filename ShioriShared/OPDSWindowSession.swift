import Foundation
import Observation

/// A sidebar route is temporary; the authenticated connection belongs to its window.
@MainActor @Observable
final class OPDSWindowSession: Identifiable {
    let id = UUID()

    struct Page: Identifiable {
        let id = UUID()
        let url: URL
        let feed: OPDSCatalogue
        let directory: OPDSDirectoryIdentity?
        let isCatalogueRoot: Bool
        var query = ""

        var visibleFeed: OPDSCatalogue { feed.matching(query) }
        var emptyMessage: String { feed.entries.isEmpty ? "此目录没有书目" : "本页没有匹配的书目" }
    }

    var searchText: String {
        get { route.last?.query ?? "" }
        set {
            guard let index = route.indices.last else { return }
            route[index].query = newValue
        }
    }

    var address = "" {
        didSet { if oldValue != address, authentication == .bearer { password = "" } }
    }
    var authentication: OPDSAuthentication = .standard {
        didSet {
            guard authentication != oldValue else { return }
            username = ""
            password = ""
        }
    }
    var usesSecret: Bool { authentication == .bearer || !username.isEmpty }
    var username = ""
    var password = ""
    var serverName = ""
    var savesServer = true
    var remembersPassword = true
    private(set) var selectedServerID: OPDSSavedServer.ID?
    private var connectedAccount = ""
    private var connectedAuthentication: OPDSAuthentication = .standard
    private var connectedAddress: URL?
    private var connectedName: String?
    private(set) var client: OPDSClient?
    private(set) var route: [Page] = []
    let downloads = OPDSDownloadQueue()
    private var work: Task<Void, Never>?
    private(set) var status: String?
    private(set) var failure: String?

    var isWorking: Bool { work != nil }

    var displayName: String {
        if let connectedName { return connectedName }
        let name = serverName.trimmingCharacters(in: .whitespacesAndNewlines)
        return name.isEmpty ? inputURL?.host ?? "新连接" : name
    }

    func isUsing(_ server: OPDSSavedServer) -> Bool {
        if let connectedAddress, client != nil { return server.matches(connectedAddress, username: connectedAccount, authentication: connectedAuthentication) }
        return isWorking && selectedServerID == server.id
    }

    var recognizedSeries: OPDSDirectoryIdentity? {
        guard let directory = route.last?.directory else { return nil }
        // Numbered volumes must be evidenced by acquisitions on pages of the exact same directory.
        var numbers: Set<Int> = []
        var links: Set<URL> = []
        for page in route.reversed() where page.directory?.key == directory.key {
            for entry in page.feed.entries {
                guard let archive = entry.archive, let volume = LocalComicVolumeTitle.number(in: entry.title, work: directory.title),
                      links.insert(archive).inserted else { continue }
                numbers.insert(volume)
                if numbers.count >= 2 { return directory }
            }
        }
        return nil
    }

    func goBack() {
        guard !isWorking, route.count > 1 else { return }
        _ = route.popLast()
        failure = nil
    }

    func selectServer(_ server: OPDSSavedServer) {
        guard !isWorking, client == nil else { return }
        selectedServerID = server.id
        address = server.address.absoluteString
        authentication = server.mode
        username = server.username
        serverName = server.name
        password = ""
        savesServer = true
        remembersPassword = server.remembersPassword
        failure = nil
    }

    func newServer() {
        guard !isWorking, client == nil else { return }
        clearForm()
        failure = nil
    }

    func canUsePassword(from server: OPDSSavedServer) -> Bool {
        guard server.id == selectedServerID, server.remembersPassword, let url = resolvedInputURL else { return false }
        return server.matches(url, username: username, authentication: authentication)
    }

    func connect(using store: OPDSServerStore, restoring: Bool = false) {
        guard work == nil, client == nil else { return }
        guard let url = resolvedInputURL, OPDSOrigin(url) != nil else {
            failure = OPDSClient.Failure.address.localizedDescription
            return
        }
        // Reconnect is a read-only use of the saved credential, not a save or overwrite.
        let save = savesServer && !restoring && !store.loadFailed && OPDSSavedServer.persistableAddress(url) != nil
        let mode = authentication
        let account = mode == .bearer ? "" : username
        let name = serverName.trimmingCharacters(in: .whitespacesAndNewlines)
        let typedPassword = password
        let remember = save && remembersPassword && usesSecret
        let selected = store.servers.first(where: canUsePassword(from:))
        if restoring, selected == nil, usesSecret { return }
        start(restoring ? "正在恢复 OPDS 连接…" : "正在连接…") { [weak self] in
            var secret = typedPassword
            if secret.isEmpty, let selected {
                guard let saved = try await store.password(for: selected) else { throw ServerConnectionFailure.passwordMissing }
                secret = saved
            }
            try Task.checkCancellation()
            let credentials = try OPDSCredentials(authentication: mode, username: account, secret: secret)
            guard let candidate = OPDSClient(url: url, credentials: credentials) else { throw OPDSClient.Failure.address }
            do {
                let feed = try await candidate.catalogue(at: url)
                try Task.checkCancellation()
                // Finder can target a connected library before its first view appears.
                if candidate.library != nil {
                    _ = try? await candidate.librarySummary()
                    try Task.checkCancellation()
                }
                guard let self else {
                    candidate.disconnect()
                    return
                }
                self.client = candidate
                self.connectedAccount = account
                self.connectedAuthentication = mode
                self.connectedAddress = url
                let title = name.isEmpty ? (feed.title == "OPDS" || candidate.library != nil ? url.host ?? feed.title : feed.title) : name
                self.connectedName = title
                let directory = OPDSDirectoryIdentity(url: url, account: account, title: feed.title, authentication: mode)
                self.route = [Page(url: url, feed: feed, directory: directory, isCatalogueRoot: true)]
                self.prefetchedAccessPage = self.route.first?.id
                self.password = ""
                if save {
                    // The metadata can already be saved even when permission to store the password is denied.
                    defer {
                        if !Task.isCancelled { store.recordConnection(to: url, username: account, authentication: mode) }
                    }
                    try await store.save(address: url, username: account, authentication: mode, name: title,
                                         rememberedPassword: remember ? secret : nil)
                } else if !restoring, selectedServerID != nil {
                    store.recordConnection(to: url, username: account, authentication: mode)
                }
            } catch {
                // Saving a profile is optional and must not disconnect an already verified session.
                if self?.client !== candidate { candidate.disconnect() }
                throw error
            }
        }
    }

    func forgetServerPassword(_ id: OPDSSavedServer.ID, using store: OPDSServerStore) {
        start("正在移除已保存的凭据…") { [weak self] in
            try await store.forgetPassword(id)
            if self?.selectedServerID == id { self?.remembersPassword = false }
        }
    }

    func removeServer(_ id: OPDSSavedServer.ID, using store: OPDSServerStore) {
        start("正在移除服务器…") { [weak self] in
            try await store.remove(id)
            if self?.selectedServerID == id { self?.clearForm() }
        }
    }

    var canSaveInputAddress: Bool {
        guard let url = resolvedInputURL, OPDSOrigin(url) != nil else { return true }
        return OPDSSavedServer.persistableAddress(url) != nil
    }

    private var inputURL: URL? { URL(string: address.trimmingCharacters(in: .whitespacesAndNewlines)) }

    private var resolvedInputURL: URL? {
        guard let url = inputURL else { return nil }
        if authentication == .bearer, let library = ShioriServerLibrary(root: url) {
            return library.root
        }
        return url
    }

    private func clearForm() {
        selectedServerID = nil
        address = ""
        authentication = .standard
        username = ""
        password = ""
        serverName = ""
        savesServer = true
        remembersPassword = true
    }

    private enum ServerConnectionFailure: LocalizedError {
        case passwordMissing
        var errorDescription: String? { "钥匙串里没有这台服务器的登录凭据。请手动输入后连接。" }
    }

    func browseDirectory(_ url: URL, title: String) {
        browse(url, directory: OPDSDirectoryIdentity(url: url, account: connectedAccount, title: title, authentication: connectedAuthentication), isCatalogueRoot: false)
    }

    func browseNext(_ url: URL) {
        // The OPDS `next` link is a page of the current directory, not a new grouping identity.
        browse(url, directory: route.last?.directory, isCatalogueRoot: route.last?.isCatalogueRoot ?? true, continuing: true)
    }

    var canSearchLibrary: Bool { client?.library != nil && route.last?.isCatalogueRoot == true }

    func searchLibrary(_ query: String, category: String? = nil, format: OPDSAcquisition.Format? = nil) {
        guard canSearchLibrary, let client, let library = client.library, let root = route.first else { return }
        start("正在读取系列…") { [weak self] in
            let url = try library.series(matching: query, category: category, format: format)
            let feed = try await client.catalogue(at: url)
            try Task.checkCancellation()
            guard let self else { return }
            // A new search discards stale cursor history only after a valid response.
            route = [Page(url: url, feed: feed, directory: root.directory, isCatalogueRoot: true)]
        }
    }

    func openUpdatedSeries(_ item: ShioriServerLibrary.Updates.Item) {
        guard canSearchLibrary, let client else { return }
        let url = item.directory
        start("正在读取更新的系列…") { [weak self] in
            let feed = try await client.catalogue(at: url)
            try Task.checkCancellation()
            guard let self else { return }
            let directory = OPDSDirectoryIdentity(url: url, account: connectedAccount, title: feed.title,
                                                  authentication: connectedAuthentication)
            route.append(Page(url: url, feed: feed, directory: directory, isCatalogueRoot: false))
        }
    }

    func reloadLibrary(after previous: Int64, bookmark: ShioriUpdateBookmark) {
        guard canSearchLibrary, let client, let library = client.library, let root = route.first,
              bookmark.key == ShioriUpdateBookmark(library: library)?.key, bookmark.cursor == previous else { return }
        start("正在重新载入书库…") { [weak self] in
            let summary = try await client.librarySummary()
            let feed = try await client.catalogue(at: library.root)
            try Task.checkCancellation()
            guard let self else { return }
            route = [Page(url: library.root, feed: feed, directory: root.directory, isCatalogueRoot: true)]
            bookmark.reset(from: previous, to: summary)
        }
    }

    func saveCategory(_ category: String, for seriesID: String) {
        guard let client, client.access.canWrite, route.last?.feed.seriesID == seriesID else { return }
        refresh(saving: (seriesID, category))
    }

    func deleteBook(bookID: String, deleteFile: Bool) {
        guard let client, client.access.canWrite, let rootPage = route.first else { return }
        start(deleteFile ? "正在删除云端单卷与网盘文件…" : "正在删除云端单卷…") { [weak self] in
            let outcome = try await client.deleteBook(bookID: bookID, deleteFile: deleteFile)
            try Task.checkCancellation()
            if let library = client.library, let store = ShioriIngestStore(library: library) {
                for record in store.records where record.bookID == bookID {
                    store.remove(id: record.id)
                }
            }
            guard let self else { return }
            if outcome.series_deleted {
                let feed = try await client.catalogue(at: rootPage.url)
                try Task.checkCancellation()
                self.route = [Page(url: rootPage.url, feed: feed, directory: rootPage.directory, isCatalogueRoot: true)]
            } else if let current = self.route.last {
                let feed = try await client.catalogue(at: current.url)
                try Task.checkCancellation()
                if let index = self.route.indices.last, self.route[index].id == current.id {
                    self.route[index] = Page(url: current.url, feed: feed, directory: current.directory,
                                             isCatalogueRoot: current.isCatalogueRoot, query: self.searchText)
                }
            }
        }
    }

    func deleteSeries(seriesID: String, deleteFile: Bool) {
        guard let client, client.access.canWrite, let rootPage = route.first else { return }
        start(deleteFile ? "正在删除云端系列与网盘文件…" : "正在删除云端系列…") { [weak self] in
            _ = try await client.deleteSeries(seriesID: seriesID, deleteFile: deleteFile)
            try Task.checkCancellation()
            let feed = try await client.catalogue(at: rootPage.url)
            try Task.checkCancellation()
            guard let self else { return }
            self.route = [Page(url: rootPage.url, feed: feed, directory: rootPage.directory, isCatalogueRoot: true)]
        }
    }

    private var prefetchedAccessPage: UUID?

    func refreshAccess(for page: Page, client: OPDSClient) async {
        guard self.client === client, route.last?.id == page.id else { return }
        let prefetched = prefetchedAccessPage == page.id
        prefetchedAccessPage = nil
        if !prefetched { _ = try? await client.librarySummary() }
    }

    func refresh() { refresh(saving: nil) }

    private func refresh(saving update: (seriesID: String, category: String)?) {
        guard let client, let page = route.last else { return }
        start(update == nil ? "正在刷新目录…" : "正在保存分类…") { [weak self] in
            if let update {
                try Task.checkCancellation()
                try await client.updateSeriesCategory(seriesID: update.seriesID, category: update.category)
                try Task.checkCancellation()
            }
            let feed = try await client.catalogue(at: page.url)
            try Task.checkCancellation()
            guard let self, let index = route.indices.last, route[index].id == page.id else { return }
            let replacement = Page(url: page.url, feed: feed, directory: page.directory,
                                   isCatalogueRoot: page.isCatalogueRoot, query: searchText)
            route[index] = replacement
        }
    }

    func pullToRefresh() async {
        guard !isWorking else { return }
        refresh()
        await work?.value
    }

    private func browse(_ url: URL, directory: OPDSDirectoryIdentity?, isCatalogueRoot: Bool, continuing: Bool = false) {
        guard let client else { return }
        start("正在读取目录…") { [weak self] in
            let feed = try await client.catalogue(at: url)
            try Task.checkCancellation()
            guard let self else { return }
            let query = continuing ? searchText : ""
            route.append(Page(url: url, feed: feed, directory: directory, isCatalogueRoot: isCatalogueRoot, query: query))
        }
    }

    func classifyExistingDownloads(in shelf: LocalComicShelf) {
        guard let series = recognizedSeries else { return }
        do { try shelf.inferOPDSGroup(series) }
        catch { failure = "未能整理本地作品：\(error.localizedDescription)" }
    }

    func group(_ directory: OPDSDirectoryIdentity, into shelf: LocalComicShelf) {
        do { try shelf.groupOPDSDirectory(directory) }
        catch { failure = "未能归组：\(error.localizedDescription)" }
    }

    func dissolve(_ group: LocalComicShelfIndex.Group, in shelf: LocalComicShelf) {
        do { try shelf.dissolveGroup(group.id) }
        catch { failure = "未能解散归组：\(error.localizedDescription)" }
    }

    func acquisitionKey(for acquisition: OPDSAcquisition) -> String? {
        OPDSLocalIdentity.acquisitionKey(url: acquisition.identityURL, account: connectedAccount, format: acquisition.format,
                                         authentication: connectedAuthentication)
    }

    func download(_ acquisition: OPDSAcquisition, title: String, into shelf: LocalComicShelf) {
        guard let client, let key = acquisitionKey(for: acquisition) else { return }
        let comic = acquisition.format == .cbz
        downloads.enqueue(acquisition, acquisitionKey: key, title: title, directoryKey: comic ? route.last?.directory?.key : nil,
                          inferredSeries: comic ? recognizedSeries : nil, client: client, shelf: shelf)
    }

    func retryDownload(_ id: OPDSDownloadQueue.Failed.ID, into shelf: LocalComicShelf) {
        guard let client else { return }
        downloads.retry(id, client: client, shelf: shelf)
    }

    private func start(_ message: String, action: @escaping @MainActor () async throws -> Void) {
        guard work == nil else { return }
        failure = nil
        status = message
        work = Task { @MainActor [weak self] in
            defer {
                self?.status = nil
                self?.work = nil
            }
            do { try await action() }
            catch {
                if !Task.isCancelled {
                    if error is OPDSServerStore.Failure || error is LocalKeychainStore.Failure || error is ServerConnectionFailure
                        || error is OPDSCredentials.InvalidToken {
                        self?.failure = error.localizedDescription
                    } else {
                        self?.failure = OPDSClient.failureMessage(for: error)
                    }
                }
            }
        }
    }

    func cancelWork() { work?.cancel() }

    func disconnect(using store: OPDSServerStore? = nil) {
        // A window close ends the live session but still allows opted-in reconnection next time.
        if let store, let connectedAddress { store.clearPreviousConnection(to: connectedAddress, username: connectedAccount, authentication: connectedAuthentication) }
        cancelWork()
        downloads.reset()
        client?.disconnect()
        client = nil
        route = []
        connectedAccount = ""
        connectedAuthentication = .standard
        connectedAddress = nil
        connectedName = nil
        clearForm()
        failure = nil
    }
}
