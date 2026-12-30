import CoreGraphics
import Foundation

@MainActor
final class OPDSClient {
    let access = ShioriLibraryAccess()
    private let origin: OPDSOrigin
    private let credentials: OPDSCredentials
    let library: ShioriServerLibrary?
    private let session: URLSession
    private let transferSession = OPDSClient.makeSession(resourceTimeout: 3660)
    private let delegate: OPDSRequestDelegate
    private let anonymousDelegate: OPDSRequestDelegate
    private var anonymousSession: URLSession?
    private let coverQueue = CoverLoadQueue()
    private lazy var covers = CommunityCoverLoading<CGImage>(byteLimit: 48 * 1024 * 1024) { [weak self] url in
        await self?.fetchCover(at: url)
    }
    private lazy var directoryPreviews = CommunityCoverLoading<OPDSDirectoryPreview>(byteLimit: 256 * 1024) { [weak self] url in
        guard let response = try? await self?.loadCatalogue(at: url) else { return nil }
        let preview = response.feed.directoryPreview
        let size = 128 + preview.artwork.urls.reduce(0) { $0 + $1.absoluteString.utf8.count }
        return .init(value: preview, byteCount: size, cacheControl: response.cacheControl)
    }

    init?(url: URL, credentials: OPDSCredentials) {
        guard let origin = OPDSOrigin(url) else { return nil }
        self.origin = origin
        self.credentials = credentials
        if case .bearer = credentials { library = ShioriServerLibrary(root: url) } else { library = nil }
        session = Self.makeSession()
        anonymousDelegate = OPDSRequestDelegate(origin: origin, username: "", password: "")
        if case .basic(let username, let password) = credentials {
            delegate = OPDSRequestDelegate(origin: origin, username: username, password: password)
        } else {
            delegate = anonymousDelegate
        }
    }

    private static func makeSession(resourceTimeout: TimeInterval = 600) -> URLSession {
        let configuration = URLSessionConfiguration.ephemeral
        configuration.httpShouldSetCookies = false
        configuration.httpCookieStorage = nil
        configuration.urlCredentialStorage = nil
        configuration.urlCache = nil
        configuration.timeoutIntervalForRequest = 25
        configuration.timeoutIntervalForResource = resourceTimeout
        return URLSession(configuration: configuration)
    }

    func disconnect() {
        access.disconnect()
        coverQueue.close()
        session.invalidateAndCancel()
        transferSession.invalidateAndCancel()
        anonymousSession?.invalidateAndCancel()
    }

    func catalogue(at url: URL) async throws -> OPDSCatalogue {
        try await loadCatalogue(at: url).feed
    }

    private func loadCatalogue(at url: URL) async throws -> (feed: OPDSCatalogue, cacheControl: String?) {
#if os(macOS) && DEBUG
        if CommunityShelfFixture.isActive {
            return (try OPDSAcceptance.catalogue(at: url, signedIn: delegate.isFixtureLogin), nil)
        }
#endif
        if let library {
            let request = try request(url, accepts: "application/json")
            let (data, response) = try await Self.read(request, session: session, delegate: delegate, limit: OPDSCatalogue.maxFeedBytes)
            return (try library.parse(data, from: url), response.value(forHTTPHeaderField: "Cache-Control"))
        }
        let request = try request(url, accepts: "application/atom+xml, application/xml;q=0.9, text/xml;q=0.8")
        let (data, response) = try await Self.read(request, session: session, delegate: delegate, limit: OPDSCatalogue.maxFeedBytes)
        guard let url = response.url else { throw Failure.address }
        return (try OPDSCatalogue.parse(data, from: url), response.value(forHTTPHeaderField: "Cache-Control"))
    }

    func librarySummary() async throws -> ShioriServerLibrary.Summary {
        guard let library else { throw Failure.address }
        let id = access.begin()
        do {
            let summary = try await library.summary(readLibraryJSON(library.summaryURL))
            try Task.checkCancellation()
            access.finish(id, summary: summary)
            return summary
        } catch {
            if !Task.isCancelled { access.finish(id, summary: nil) }
            throw error
        }
    }

    func fetchCategories() async throws -> [ShioriServerLibrary.CategoryItem] {
        guard let library else { throw Failure.address }
        var req = try request(library.categoriesURL, accepts: "application/json")
        req.cachePolicy = .reloadIgnoringLocalCacheData
        let (data, _) = try await Self.read(req, session: session, delegate: delegate, limit: 256 * 1024)
        return try library.decodeCategories(data)
    }

    struct DeleteBookOutcome: Decodable, Equatable, Sendable {
        let deleted: Bool
        let book_id: String
        let series_id: String
        let series_deleted: Bool
        let files_deleted: Int
    }

    struct DeleteSeriesOutcome: Decodable, Equatable, Sendable {
        let deleted: Bool
        let series_id: String
        let books_deleted: Int
        let files_deleted: Int
    }

    func deleteBook(bookID: String, deleteFile: Bool) async throws -> DeleteBookOutcome {
        guard let library else { throw Failure.address }
        guard access.canWrite else { throw ShioriIngest.Failure.permission }
        let url = try library.deleteBookURL(bookID: bookID, deleteFile: deleteFile)
        var req = try request(url, accepts: "application/json")
        req.httpMethod = "DELETE"
        req.timeoutInterval = 120
        req.cachePolicy = .reloadIgnoringLocalCacheData
        req.setValue("no-store", forHTTPHeaderField: "Cache-Control")
        let (data, http) = try await Self.readRaw(req, session: session, delegate: delegate, limit: 64 * 1024)
        switch http.statusCode {
        case 200:
            guard let decoded = try? JSONDecoder().decode(DeleteBookOutcome.self, from: data), decoded.deleted else {
                throw ShioriIngest.Failure.invalidResponse
            }
            return decoded
        case 401:
            throw Failure.authentication
        case 403:
            throw ShioriIngest.Failure.permission
        case 404:
            throw ShioriIngest.Failure.invalidRequest("云端书库中已不存在该卷，请刷新目录。")
        case 501:
            throw ShioriIngest.Failure.invalidRequest("当前服务端存储后端不支持删除网盘文件。")
        case 502:
            throw ShioriIngest.Failure.invalidRequest("OpenList / 115 拒绝删除文件，请检查服务端令牌权限；云端书目未受影响。")
        case 503:
            throw ShioriIngest.Failure.storageUnavailable
        default:
            throw Failure.status(http.statusCode)
        }
    }

    func deleteSeries(seriesID: String, deleteFile: Bool) async throws -> DeleteSeriesOutcome {
        guard let library else { throw Failure.address }
        guard access.canWrite else { throw ShioriIngest.Failure.permission }
        let url = try library.deleteSeriesURL(seriesID: seriesID, deleteFile: deleteFile)
        var req = try request(url, accepts: "application/json")
        req.httpMethod = "DELETE"
        req.timeoutInterval = 300
        req.cachePolicy = .reloadIgnoringLocalCacheData
        req.setValue("no-store", forHTTPHeaderField: "Cache-Control")
        let (data, http) = try await Self.readRaw(req, session: session, delegate: delegate, limit: 64 * 1024)
        switch http.statusCode {
        case 200:
            guard let decoded = try? JSONDecoder().decode(DeleteSeriesOutcome.self, from: data), decoded.deleted else {
                throw ShioriIngest.Failure.invalidResponse
            }
            return decoded
        case 401:
            throw Failure.authentication
        case 403:
            throw ShioriIngest.Failure.permission
        case 404:
            throw ShioriIngest.Failure.invalidRequest("云端书库中已不存在该系列，请刷新书库。")
        case 501:
            throw ShioriIngest.Failure.invalidRequest("当前服务端存储后端不支持删除网盘文件。")
        case 502:
            throw ShioriIngest.Failure.invalidRequest("OpenList / 115 拒绝删除文件，请检查服务端令牌权限；云端书目未受影响。")
        case 503:
            throw ShioriIngest.Failure.storageUnavailable
        default:
            throw Failure.status(http.statusCode)
        }
    }

    func updateSeriesCategory(seriesID: String, category: String) async throws {
        guard let library else { throw Failure.address }
        guard access.canWrite else { throw ShioriIngest.Failure.permission }
        let url = try library.seriesCategoryURL(seriesID: seriesID)
        var req = try request(url, accepts: "application/json")
        req.httpMethod = "PATCH"
        req.cachePolicy = .reloadIgnoringLocalCacheData
        req.setValue("no-store", forHTTPHeaderField: "Cache-Control")
        req.setValue("application/json", forHTTPHeaderField: "Content-Type")
        let clean = category.trimmingCharacters(in: .whitespacesAndNewlines)
        req.httpBody = try JSONEncoder().encode(["category": clean])
        let (_, http) = try await Self.readRaw(req, session: session, delegate: delegate, limit: 64 * 1024)
        switch http.statusCode {
        case 200:
            return
        case 401:
            throw Failure.authentication
        case 403:
            throw ShioriIngest.Failure.permission
        default:
            throw Failure.status(http.statusCode)
        }
    }

    func listBookmarks(bookID: String) async throws -> [ShioriRemoteBookmarks.RemoteItem] {
        guard let library else { throw Failure.address }
        let url = try ShioriRemoteBookmarks.bookmarksURL(bookID: bookID, in: library)
        var req = try request(url, accepts: "application/json")
        req.cachePolicy = .reloadIgnoringLocalCacheData
        req.setValue("no-store", forHTTPHeaderField: "Cache-Control")
        let (data, _) = try await Self.read(req, session: session, delegate: delegate, limit: 256 * 1024)
        return try ShioriRemoteBookmarks.decodeList(data, expectedBookID: bookID)
    }

    func createBookmark(bookID: String, payload: ShioriRemoteBookmarks.CreatePayload) async throws -> ShioriRemoteBookmarks.RemoteItem {
        guard access.canWrite else { throw ShioriRemoteBookmarks.Failure.permission }
        guard let library else { throw Failure.address }
        guard !UserDefaults.standard.bool(forKey: CommunityReadingPolicy.key) else {
            throw ShioriRemoteBookmarks.Failure.privacy
        }
        let url = try ShioriRemoteBookmarks.bookmarksURL(bookID: bookID, in: library)
        var req = try request(url, accepts: "application/json")
        req.httpMethod = "POST"
        req.cachePolicy = .reloadIgnoringLocalCacheData
        req.setValue("no-store", forHTTPHeaderField: "Cache-Control")
        req.setValue("application/json", forHTTPHeaderField: "Content-Type")
        req.httpBody = try JSONEncoder().encode(payload)
        let (data, http) = try await Self.readRaw(req, session: session, delegate: delegate, limit: 64 * 1024)
        switch http.statusCode {
        case 200, 201:
            return try ShioriRemoteBookmarks.decodeSingle(data, expectedBookID: bookID)
        case 401:
            throw Failure.authentication
        case 403:
            throw ShioriRemoteBookmarks.Failure.permission
        case 409:
            throw ShioriRemoteBookmarks.Failure.versionConflict
        default:
            throw Failure.status(http.statusCode)
        }
    }

    func deleteBookmark(bookID: String, bookmarkID: String) async throws {
        guard access.canWrite else { throw ShioriRemoteBookmarks.Failure.permission }
        guard let library else { throw Failure.address }
        guard !UserDefaults.standard.bool(forKey: CommunityReadingPolicy.key) else {
            throw ShioriRemoteBookmarks.Failure.privacy
        }
        let url = try ShioriRemoteBookmarks.bookmarkURL(bookID: bookID, bookmarkID: bookmarkID, in: library)
        var req = try request(url, accepts: "application/json")
        req.httpMethod = "DELETE"
        req.cachePolicy = .reloadIgnoringLocalCacheData
        req.setValue("no-store", forHTTPHeaderField: "Cache-Control")
        let (_, http) = try await Self.readRaw(req, session: session, delegate: delegate, limit: 16 * 1024)
        switch http.statusCode {
        case 200, 204:
            return
        case 401:
            throw Failure.authentication
        case 403:
            throw ShioriRemoteBookmarks.Failure.permission
        default:
            throw Failure.status(http.statusCode)
        }
    }

    func libraryUpdates(after cursor: Int64) async throws -> ShioriServerLibrary.Updates {
        guard let library else { throw Failure.address }
        return try await library.updates(readLibraryJSON(library.changesURL(after: cursor)), after: cursor)
    }

    func readingProgress(_ local: ShioriReadingProgress, submitting change: ShioriReadingProgress.Submission? = nil) async throws -> ShioriReadingProgress.Remote {
        guard let library else { throw Failure.address }
        guard !UserDefaults.standard.bool(forKey: CommunityReadingPolicy.key) else { throw ShioriReadingProgress.Failure.privacy }
        try Task.checkCancellation()
        var request = try request(local.endpoint(in: library), accepts: "application/json")
        request.cachePolicy = .reloadIgnoringLocalCacheData
        request.setValue("no-store", forHTTPHeaderField: "Cache-Control")
        if let change {
            guard access.canWrite else { throw ShioriReadingProgress.Failure.permission }
            request.httpMethod = "PUT"
            request.setValue("application/json", forHTTPHeaderField: "Content-Type")
            request.httpBody = try JSONEncoder().encode(change)
        }
        do {
            let (data, _) = try await Self.read(request, session: session, delegate: delegate, limit: 64 * 1024)
            return try local.response(data, submitted: change)
        } catch Failure.status(409) {
            throw ShioriReadingProgress.Failure.changed
        } catch Failure.authentication where change != nil {
            throw ShioriReadingProgress.Failure.permission
        }
    }

    func importTargets(_ query: ShioriIngest.TargetQuery) async throws -> ShioriIngest.TargetLookup {
        guard access.canWrite else { throw ShioriIngest.Failure.permission }
        guard let library else { throw Failure.address }
        var req = try request(library.base.appendingPathComponent("api/v1/import-targets"), accepts: "application/json")
        req.httpMethod = "POST"
        req.timeoutInterval = 15
        req.cachePolicy = .reloadIgnoringLocalCacheData
        req.setValue("no-store", forHTTPHeaderField: "Cache-Control")
        req.setValue("application/json", forHTTPHeaderField: "Content-Type")
        req.httpBody = try JSONEncoder().encode(query)
        let (data, http) = try await Self.readRaw(req, session: session, delegate: delegate, limit: 512 * 1024)
        switch http.statusCode {
        case 200: return try ShioriIngest.TargetLookup.decode(data, library: library)
        case 404, 405: return .legacy
        case 409: return .incompatible
        case 401: throw Failure.authentication
        case 403: throw ShioriIngest.Failure.permission
        default: throw Failure.status(http.statusCode)
        }
    }

    func createIngestJob(_ payload: ShioriIngest.Request, idempotencyKey: String) async throws -> ShioriIngest.Job {
        guard access.canWrite else { throw ShioriIngest.Failure.permission }
        guard let library else { throw Failure.address }
        try payload.validate()
        let key = idempotencyKey.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !key.isEmpty, key.utf8.count <= 200 else {
            throw ShioriIngest.Failure.invalidRequest("幂等键无效。")
        }
        var req = try request(ShioriIngest.importsURL(in: library), accepts: "application/json")
        req.httpMethod = "POST"
        req.timeoutInterval = 60
        req.cachePolicy = .reloadIgnoringLocalCacheData
        req.setValue("no-store", forHTTPHeaderField: "Cache-Control")
        req.setValue("application/json", forHTTPHeaderField: "Content-Type")
        req.setValue(key, forHTTPHeaderField: "Idempotency-Key")
        req.httpBody = try JSONEncoder().encode(payload)
        let (data, http) = try await Self.readRaw(req, session: session, delegate: delegate, limit: 256 * 1024)
        switch http.statusCode {
        case 200, 202:
            return try ShioriIngest.decodeJob(data)
        case 400:
            throw ShioriIngest.Failure.invalidRequest("服务端拒绝了入库请求，请检查元数据、封面或目标相对路径。")
        case 401:
            throw Failure.authentication
        case 403:
            throw ShioriIngest.Failure.permission
        case 409:
            throw ShioriIngest.failureForConflict(data)
        case 501, 502, 503:
            throw ShioriIngest.Failure.storageUnavailable
        default:
            throw Failure.status(http.statusCode)
        }
    }

    func ingestJob(id: String) async throws -> ShioriIngest.Job {
        guard let library else { throw Failure.address }
        let url = try ShioriIngest.importURL(id: id, in: library)
        var req = try request(url, accepts: "application/json")
        req.cachePolicy = .reloadIgnoringLocalCacheData
        req.setValue("no-store", forHTTPHeaderField: "Cache-Control")
        let (data, http) = try await Self.readRaw(req, session: session, delegate: delegate, limit: 256 * 1024)
        switch http.statusCode {
        case 200:
            return try ShioriIngest.decodeJob(data)
        case 401:
            throw Failure.authentication
        case 403:
            throw ShioriIngest.Failure.permission
        default:
            throw Failure.status(http.statusCode)
        }
    }

    var uploadProfileScope: String? {
        guard let library, case .bearer(let token) = credentials else { return nil }
        return OPDSLocalIdentity.directoryKey(url: library.root, account: token, authentication: .bearer)
    }

    func uploadIngestFile(id: String, file: URL, size: Int64, relativePath: String, direct: OpenListUpload?,
                          progress: @escaping @Sendable (Int64) -> Void) async throws {
        guard access.canWrite else { throw ShioriIngest.Failure.permission }
        guard let library else { throw Failure.address }
        let url = try ShioriIngest.uploadURL(id: id, in: library)
        var req = try request(url, accepts: "application/json")
        req.cachePolicy = .reloadIgnoringLocalCacheData
        req.setValue("no-store", forHTTPHeaderField: "Cache-Control")
        req.timeoutInterval = 60
        let (probe, response) = try await Self.readRaw(req, session: session, delegate: delegate, limit: 65536)
        guard try ShioriIngest.uploadNeeded(status: response.statusCode, data: probe) else { return }
        try Task.checkCancellation()
        guard access.canWrite else { throw ShioriIngest.Failure.permission }
        let scoped = file.startAccessingSecurityScopedResource()
        defer { if scoped { file.stopAccessingSecurityScopedResource() } }
        guard file.isFileURL, size > 0, let localSize = try? file.resourceValues(forKeys: [.fileSizeKey]).fileSize,
              Int64(localSize) == size else {
            throw ShioriIngest.Failure.invalidRequest("本地文件不可用或已变更，请在已保存的任务中重新选择原文件补传。")
        }
        // Keep the job-scoped GET probe, but never copy catalogue headers to OpenList.
        if let direct {
            req = try direct.request(relativePath: relativePath, size: size)
        } else {
            req.httpMethod = "PUT"
            req.setValue("application/octet-stream", forHTTPHeaderField: "Content-Type")
            req.setValue(String(size), forHTTPHeaderField: "Content-Length")
        }
        guard let destination = req.url, let uploadOrigin = OPDSOrigin(destination) else { throw Failure.address }
        req.timeoutInterval = 3660
        progress(0)
        let observer = OPDSRequestDelegate(origin: uploadOrigin, username: "", password: "", onUpload: progress)
        let data: Data, result: URLResponse
        do {
            (data, result) = try await transferSession.upload(for: req, fromFile: file, delegate: observer)
        } catch where direct != nil && !Task.isCancelled {
            throw ShioriIngest.Failure.invalidRequest("OpenList 直传未收到确认，未改走中转。请先点「核验并发布」，确认缺文件后再补传。")
        }
        try Task.checkCancellation()
        guard let http = result as? HTTPURLResponse, http.url == destination else { throw Failure.address }
        if direct != nil {
            try OpenListUpload.validate(status: http.statusCode, data: data)
            return
        }
        guard try !ShioriIngest.uploadNeeded(status: http.statusCode, data: data) else { throw ShioriIngest.Failure.invalidResponse }
    }

    func completeIngestJob(id: String) async throws -> (job: ShioriIngest.Job, awaitingObject: Bool) {
        guard access.canWrite else { throw ShioriIngest.Failure.permission }
        guard let library else { throw Failure.address }
        let url = try ShioriIngest.completeImportURL(id: id, in: library)
        var req = try request(url, accepts: "application/json")
        req.httpMethod = "POST"
        req.timeoutInterval = 600
        req.cachePolicy = .reloadIgnoringLocalCacheData
        req.setValue("no-store", forHTTPHeaderField: "Cache-Control")
        let (data, http) = try await Self.readRaw(req, session: session, delegate: delegate, limit: 256 * 1024)
        switch http.statusCode {
        case 200:
            return (try ShioriIngest.decodeJob(data), false)
        case 202:
            return (try ShioriIngest.decodeJob(data), true)
        case 401:
            throw Failure.authentication
        case 403:
            throw ShioriIngest.Failure.permission
        case 409:
            throw ShioriIngest.failureForConflict(data)
        case 501, 502, 503:
            throw ShioriIngest.Failure.storageUnavailable
        default:
            throw Failure.status(http.statusCode)
        }
    }

    private func readLibraryJSON(_ url: URL) async throws -> Data {
        let request = try request(url, accepts: "application/json")
        return try await Self.read(request, session: session, delegate: delegate, limit: OPDSCatalogue.maxFeedBytes).0
    }

    func cachedPreview(for entry: OPDSCatalogue.Entry) -> OPDSDirectoryPreview? {
        entry.directory.flatMap { directoryPreviews.cached($0) }
    }

    func cachedCover(for entry: OPDSCatalogue.Entry) -> CGImage? {
        let links = entry.artwork.urls
        let candidates = links.isEmpty ? cachedPreview(for: entry)?.artwork.urls ?? [] : links
        return candidates.lazy.compactMap { self.covers.cached($0) }.first
    }

    func loadCard(for entry: OPDSCatalogue.Entry, report: (OPDSDirectoryPreview?, CGImage?) -> Void) async {
        var preview = cachedPreview(for: entry)
        var image = cachedCover(for: entry)
        if preview != nil || image != nil { report(preview, image) }
        let linkedArt = entry.artwork.urls
        let needsPreview = library == nil && preview == nil && entry.directory != nil
        let needsImage = image == nil && !(linkedArt.isEmpty && entry.directory == nil)
        guard needsPreview || needsImage, await coverQueue.acquire() else { return }
        defer { coverQueue.release() }
        guard !Task.isCancelled else { return }

        // The explicit cover need not wait for a directory request just to show its image.
        if image == nil, !linkedArt.isEmpty {
            image = await loadFirstCover(in: linkedArt)
            if !Task.isCancelled { report(preview, image) }
        }
        if needsPreview, let directory = entry.directory, !Task.isCancelled {
            preview = await directoryPreviews.load(directory)
            if !Task.isCancelled { report(preview, image) }
        }
        if image == nil, linkedArt.isEmpty, let preview {
            image = await loadFirstCover(in: preview.artwork.urls)
            if !Task.isCancelled { report(preview, image) }
        }
    }

    private func loadFirstCover(in links: [URL]) async -> CGImage? {
        for link in links where !Task.isCancelled {
            if let image = await covers.load(link) { return image }
        }
        return nil
    }

    private func fetchCover(at url: URL) async -> CommunityCoverLoading<CGImage>.Loaded? {
#if os(macOS) && DEBUG
        if CommunityShelfFixture.isActive {
            guard let data = try? OPDSAcceptance.cover(at: url, signedIn: delegate.isFixtureLogin),
                  let image = await Self.decodeCover(data) else { return nil }
            return .init(value: image, byteCount: image.bytesPerRow * image.height)
        }
#endif
        guard let request = try? request(url, accepts: "image/*"),
              let (data, response) = try? await Self.read(request, session: session, delegate: delegate, limit: 8 * 1024 * 1024),
              let image = await Self.decodeCover(data) else { return nil }
        return .init(value: image, byteCount: image.bytesPerRow * image.height,
                     cacheControl: response.value(forHTTPHeaderField: "Cache-Control"))
    }

    @concurrent private static func decodeCover(_ data: Data) async -> CGImage? {
        CommunityCoverImages.thumbnail(from: data)
    }

    @concurrent private static func readRaw(
        _ request: URLRequest, session: URLSession, delegate: OPDSRequestDelegate, limit: Int
    ) async throws -> (Data, HTTPURLResponse) {
        let (bytes, response) = try await session.bytes(for: request, delegate: delegate)
        defer { bytes.task.cancel() }
        guard let http = response as? HTTPURLResponse, let url = http.url, OPDSOrigin(url) == delegate.origin else {
            throw Failure.address
        }
        guard response.expectedContentLength <= Int64(limit) else { throw OPDSCatalogue.Failure.tooLarge }
        var data = Data()
        for try await byte in bytes {
            guard data.count < limit else { throw OPDSCatalogue.Failure.tooLarge }
            data.append(byte)
        }
        try Task.checkCancellation()
        return (data, http)
    }

    @concurrent private static func read(
        _ request: URLRequest, session: URLSession, delegate: OPDSRequestDelegate, limit: Int
    ) async throws -> (Data, HTTPURLResponse) {
        let (bytes, response) = try await session.bytes(for: request, delegate: delegate)
        defer { bytes.task.cancel() }
        let http = try check(response, origin: delegate.origin)
        guard response.expectedContentLength <= Int64(limit) else { throw OPDSCatalogue.Failure.tooLarge }
        var data = Data()
        for try await byte in bytes {
            guard data.count < limit else { throw OPDSCatalogue.Failure.tooLarge }
            data.append(byte)
        }
        try Task.checkCancellation()
        return (data, http)
    }

    func download(_ acquisition: OPDSAcquisition) async throws -> URL {
        guard var route = OPDSDownloadRoute(url: acquisition.url, origin: origin) else { throw Failure.address }
#if os(macOS) && DEBUG
        if CommunityShelfFixture.isActive { try await Task.sleep(for: .seconds(3)) }
#endif
        while true {
            try Task.checkCancellation()
            let (file, response) = try await downloadStep(route, format: acquisition.format)
            var keepFile = false
            defer { if !keepFile, let file { try? FileManager.default.removeItem(at: file) } }
            try Task.checkCancellation()
            guard route.acceptsResponse(from: response.url) else { throw Failure.address }
            if try route.follow(status: response.statusCode, location: response.value(forHTTPHeaderField: "Location")) {
                continue
            }
            if route.usesCredentials, response.statusCode == 401 || response.statusCode == 403 { throw Failure.authentication }
            guard response.statusCode == 200 else { throw Failure.status(response.statusCode) }
            guard let file, let size = try file.resourceValues(forKeys: [.fileSizeKey]).fileSize,
                  size > 0, size <= OPDSRequestDelegate.maxArchiveBytes else { throw Failure.archiveSize }
            keepFile = true
            return file
        }
    }

    private func downloadStep(_ route: OPDSDownloadRoute, format: OPDSAcquisition.Format) async throws -> (URL?, HTTPURLResponse) {
#if os(macOS) && DEBUG
        if CommunityShelfFixture.isActive {
            return try OPDSAcceptance.downloadStep(at: route.url, format: format, signedIn: route.usesCredentials && delegate.isFixtureLogin)
        }
#endif
        // A new request and a distinct session ensure no Authorization or cookies from the catalogue are forwarded.
        guard var request = credentials.request(for: route.url, origin: origin, accepts: format.acceptHeader,
                                                usesCredentials: route.usesCredentials) else { throw Failure.address }
        request.timeoutInterval = 600
        let transport: URLSession
        if route.usesCredentials {
            transport = session
        } else if let anonymousSession {
            transport = anonymousSession
        } else {
            transport = Self.makeSession()
            anonymousSession = transport
        }
        let (file, response) = try await transport.download(for: request, delegate: route.usesCredentials ? delegate : anonymousDelegate)
        guard let http = response as? HTTPURLResponse else {
            try? FileManager.default.removeItem(at: file)
            throw Failure.address
        }
        return (file, http)
    }

    private func request(_ url: URL, accepts: String) throws -> URLRequest {
        guard let request = credentials.request(for: url, origin: origin, accepts: accepts) else { throw Failure.address }
        return request
    }

    private nonisolated static func check(_ response: URLResponse, origin: OPDSOrigin) throws -> HTTPURLResponse {
        guard let http = response as? HTTPURLResponse, let url = http.url, OPDSOrigin(url) == origin else { throw Failure.address }
        if http.statusCode == 401 || http.statusCode == 403 { throw Failure.authentication }
        guard http.statusCode == 200 else { throw Failure.status(http.statusCode) }
        return http
    }

    static func failureMessage(for error: Error) -> String {
        // Foundation transport errors may embed a signed download URL.
        if let error = error as? Failure { return error.localizedDescription }
        if let error = error as? ShioriReadingProgress.Failure { return error.localizedDescription }
        if let error = error as? ShioriRemoteBookmarks.Failure { return error.localizedDescription }
        if let error = error as? ShioriIngest.Failure { return error.localizedDescription }
        if let error = error as? ShioriServerLibrary.InvalidPage { return error.localizedDescription }
        if let error = error as? OPDSCatalogue.Failure { return error.localizedDescription }
        if let error = error as? OPDSDownloadRoute.Failure { return error.localizedDescription }
        return "操作失败。请检查网络、目录地址或本地存储后重试。"
    }

    nonisolated enum Failure: LocalizedError {
        case address, authentication, status(Int), archiveSize, unreadableArchive(OPDSAcquisition.Format)

        var errorDescription: String? {
            switch self {
            case .address: "请输入有效的 HTTPS 目录地址；地址中不要包含账号或密码。"
            case .authentication: "无法登录。请核对认证方式、账号密码或设备令牌，以及目录访问权限。"
            case .status(300..<400): "OPDS 服务返回了不支持的跳转响应。"
            case .status(let code): "OPDS 服务返回 HTTP \(code)。"
            case .archiveSize: "下载为空或超过 512 MiB。"
            case .unreadableArchive(.cbz): "下载内容不是可读取的 CBZ 漫画。"
            case .unreadableArchive(.epub): "下载内容不是可读取的 EPUB，可能已损坏、超出限制或受 DRM 保护。"
            }
        }
    }
}

private nonisolated final class OPDSRequestDelegate: NSObject, URLSessionDownloadDelegate {
    static let maxArchiveBytes = 512 * 1024 * 1024
    let origin: OPDSOrigin
    private let username: String
    private let password: String
    private let onUpload: (@Sendable (Int64) -> Void)?

    init(origin: OPDSOrigin, username: String, password: String, onUpload: (@Sendable (Int64) -> Void)? = nil) {
        self.onUpload = onUpload
        self.origin = origin
        self.username = username
        self.password = password
    }

#if os(macOS) && DEBUG
    var isFixtureLogin: Bool { username == "demo" && password == "demo" }
#endif

    func urlSession(_ session: URLSession, task: URLSessionTask, didSendBodyData bytesSent: Int64,
                    totalBytesSent: Int64, totalBytesExpectedToSend: Int64) {
        onUpload?(totalBytesSent)
    }

    func urlSession(_ session: URLSession, task: URLSessionTask, willPerformHTTPRedirection response: HTTPURLResponse,
                    newRequest request: URLRequest, completionHandler: @escaping @Sendable (URLRequest?) -> Void) {
        completionHandler(nil)
    }

    func urlSession(_ session: URLSession, task: URLSessionTask, didReceive challenge: URLAuthenticationChallenge,
                    completionHandler: @escaping @Sendable (URLSession.AuthChallengeDisposition, URLCredential?) -> Void) {
        let space = challenge.protectionSpace
        if space.authenticationMethod == NSURLAuthenticationMethodServerTrust {
            completionHandler(.performDefaultHandling, nil)
            return
        }
        guard space.authenticationMethod == NSURLAuthenticationMethodHTTPBasic,
              !username.isEmpty, origin.permitsBasicCredentials(
            host: space.host, port: space.port, scheme: space.protocol,
            isProxy: space.isProxy(), failureCount: challenge.previousFailureCount
        ) else {
            completionHandler(.rejectProtectionSpace, nil)
            return
        }
        completionHandler(.useCredential, URLCredential(user: username, password: password, persistence: .none))
    }

    func urlSession(_ session: URLSession, downloadTask: URLSessionDownloadTask, didFinishDownloadingTo location: URL) {}

    func urlSession(_ session: URLSession, downloadTask: URLSessionDownloadTask, didWriteData bytesWritten: Int64,
                    totalBytesWritten: Int64, totalBytesExpectedToWrite: Int64) {
        let limit = Int64(Self.maxArchiveBytes)
        if totalBytesWritten > limit || totalBytesExpectedToWrite > limit { downloadTask.cancel() }
    }
}
