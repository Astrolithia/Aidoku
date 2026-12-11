import Foundation

@MainActor
final class OPDSClient {
    private let origin: OPDSOrigin
    private let session: URLSession
    private let delegate: OPDSRequestDelegate

    init?(url: URL, username: String, password: String) {
        guard let origin = OPDSOrigin(url) else { return nil }
        let configuration = URLSessionConfiguration.ephemeral
        configuration.httpShouldSetCookies = false
        configuration.httpCookieStorage = nil
        configuration.urlCredentialStorage = nil
        configuration.urlCache = nil
        configuration.timeoutIntervalForRequest = 25
        configuration.timeoutIntervalForResource = 600
        self.origin = origin
        session = URLSession(configuration: configuration)
        delegate = OPDSRequestDelegate(origin: origin, username: username, password: password)
    }

    func disconnect() { session.invalidateAndCancel() }

    func catalogue(at url: URL) async throws -> OPDSCatalogue {
#if DEBUG
        if CommunityShelfFixture.isActive { return try OPDSAcceptance.catalogue(at: url, signedIn: delegate.isFixtureLogin) }
#endif
        let request = try request(url, accepts: "application/atom+xml, application/xml;q=0.9, text/xml;q=0.8")
        let (bytes, response) = try await session.bytes(for: request, delegate: delegate)
        let final = try check(response)
        let limit = OPDSCatalogue.maxFeedBytes
        guard response.expectedContentLength <= Int64(limit) else { throw OPDSCatalogue.Failure.tooLarge }
        var data = Data()
        for try await byte in bytes {
            guard data.count < limit else { throw OPDSCatalogue.Failure.tooLarge }
            data.append(byte)
        }
        try Task.checkCancellation()
        return try OPDSCatalogue.parse(data, from: final)
    }

    func download(_ url: URL) async throws -> URL {
#if DEBUG
        if CommunityShelfFixture.isActive { return try OPDSAcceptance.download(at: url, signedIn: delegate.isFixtureLogin) }
#endif
        let request = try request(url, accepts: "application/vnd.comicbook+zip, application/x-cbz, application/zip, application/octet-stream")
        let (file, response) = try await session.download(for: request, delegate: delegate)
        do {
            _ = try check(response)
            try Task.checkCancellation()
            let values = try file.resourceValues(forKeys: [.fileSizeKey])
            guard let size = values.fileSize, size > 0, size <= OPDSRequestDelegate.maxArchiveBytes else { throw Failure.archiveSize }
            return file
        } catch {
            try? FileManager.default.removeItem(at: file)
            throw error
        }
    }

    private func request(_ url: URL, accepts: String) throws -> URLRequest {
        guard OPDSOrigin(url) == origin else { throw Failure.address }
        var request = URLRequest(url: url, cachePolicy: .reloadIgnoringLocalCacheData)
        request.setValue(accepts, forHTTPHeaderField: "Accept")
        return request
    }

    private func check(_ response: URLResponse) throws -> URL {
        guard let http = response as? HTTPURLResponse, let url = http.url, OPDSOrigin(url) == origin else { throw Failure.address }
        if http.statusCode == 401 || http.statusCode == 403 { throw Failure.authentication }
        guard http.statusCode == 200 else { throw Failure.status(http.statusCode) }
        return url
    }

    enum Failure: LocalizedError {
        case address, authentication, status(Int), archiveSize, unreadableArchive

        var errorDescription: String? {
            switch self {
            case .address: "请输入有效的 HTTPS 目录地址；地址中不要包含账号或密码。"
            case .authentication: "无法登录。请核对账号和密码；目前仅支持 HTTP Basic。"
            case .status(let code): "OPDS 服务返回 HTTP \(code)。目前不跟随重定向。"
            case .archiveSize: "下载为空或超过 512 MiB。"
            case .unreadableArchive: "下载内容不是可读取的 CBZ 漫画。"
            }
        }
    }
}

private nonisolated final class OPDSRequestDelegate: NSObject, URLSessionDownloadDelegate {
    static let maxArchiveBytes = 512 * 1024 * 1024
    let origin: OPDSOrigin
    private let username: String
    private let password: String

    init(origin: OPDSOrigin, username: String, password: String) {
        self.origin = origin
        self.username = username
        self.password = password
    }

#if DEBUG
    var isFixtureLogin: Bool { username == "demo" && password == "demo" }
#endif

    func urlSession(_ session: URLSession, task: URLSessionTask, willPerformHTTPRedirection response: HTTPURLResponse,
                    newRequest request: URLRequest, completionHandler: @escaping @Sendable (URLRequest?) -> Void) {
        completionHandler(nil)
    }

    func urlSession(_ session: URLSession, task: URLSessionTask, didReceive challenge: URLAuthenticationChallenge,
                    completionHandler: @escaping @Sendable (URLSession.AuthChallengeDisposition, URLCredential?) -> Void) {
        let space = challenge.protectionSpace
        guard space.authenticationMethod == NSURLAuthenticationMethodHTTPBasic else {
            completionHandler(.performDefaultHandling, nil)
            return
        }
        guard !username.isEmpty, origin.permitsBasicCredentials(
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
