import Foundation

private nonisolated final class KomgaTransport: NSObject, URLSessionTaskDelegate {
    func urlSession(_ session: URLSession, task: URLSessionTask, willPerformHTTPRedirection response: HTTPURLResponse,
                    newRequest request: URLRequest, completionHandler: @escaping (URLRequest?) -> Void) {
        completionHandler(nil)
    }
}

nonisolated struct KomgaClient: Sendable {
    enum Failure: LocalizedError {
        case address, insecure, login, access, redirect, connection, invalid, unavailable

        var errorDescription: String? {
            switch self {
            case .address: "请填写完整的 Komga 根地址，不要包含账号、密码、查询参数或片段。"
            case .insecure: "请使用 HTTPS。仅本机回环地址可使用 HTTP。"
            case .login: "认证失败，请检查邮箱和密码或 API 密钥。"
            case .access: "当前账户没有访问权限。"
            case .redirect: "为保护凭据，未跟随重定向。请填写最终的服务器地址。"
            case .connection: "无法连接 Komga，请检查地址、网络和证书。"
            case .invalid: "服务器返回了无法识别的数据，请确认地址和 Komga 版本。"
            case .unavailable: "服务器暂时无法提供此内容，请稍后重试。"
            }
        }
    }

    struct Account: Codable, Sendable {
        let address: String
        let email: String
        let secret: String
        let apiKey: Bool

        func root() throws -> URL {
            guard let parts = URLComponents(string: address.trimmingCharacters(in: .whitespacesAndNewlines)),
                  let host = parts.host?.lowercased(), !host.isEmpty,
                  parts.user == nil, parts.password == nil, parts.query == nil, parts.fragment == nil,
                  let scheme = parts.scheme?.lowercased(), ["https", "http"].contains(scheme),
                  let root = parts.url else { throw Failure.address }
            guard scheme == "https" || ["127.0.0.1", "[::1]", "::1"].contains(host) else { throw Failure.insecure }
            guard !secret.isEmpty, !secret.contains(where: \.isNewline),
                  apiKey || (!email.isEmpty && !email.contains(":")) else { throw Failure.login }
            return root
        }
    }

    struct Library: Decodable, Identifiable, Sendable {
        let id: String
        let name: String
    }

    struct Metadata: Decodable, Sendable {
        let title: String?
        let readingDirection: String?

        func displayTitle(fallback: String) -> String {
            guard let title, !title.isEmpty else { return fallback }
            return title
        }
    }

    struct Series: Decodable, Identifiable, Sendable {
        let id: String
        let name: String
        let metadata: Metadata
        let booksCount: Int
        let booksReadCount: Int?
        var title: String { metadata.displayTitle(fallback: name) }
    }

    struct Book: Decodable, Identifiable, Sendable {
        struct Media: Decodable, Sendable {
            let status: String
            let pagesCount: Int
            let mediaProfile: String?
            let epubDivinaCompatible: Bool?
        }
        struct Progress: Decodable, Sendable {
            let page: Int?
            let completed: Bool
        }
        let id: String
        let name: String
        let metadata: Metadata
        let media: Media
        let readProgress: Progress?
        var title: String { metadata.displayTitle(fallback: name) }
        var readable: Bool {
            media.status == "READY" && media.pagesCount > 0 &&
                (media.mediaProfile != "EPUB" || media.epubDivinaCompatible == true)
        }
        var completed: Bool { readProgress?.completed == true }
        var startPage: Int { completed ? 1 : max(1, min(readProgress?.page ?? 1, media.pagesCount)) }
        var status: String {
            if !readable { return "暂不可逐页阅读" }
            if completed { return "已读 · \(media.pagesCount) 页" }
            if let page = readProgress?.page { return "读至第 \(page) / \(media.pagesCount) 页" }
            return "未读 · \(media.pagesCount) 页"
        }
    }

    struct Page<Item: Decodable & Sendable>: Decodable, Sendable {
        let content: [Item]
        let last: Bool
        let number: Int
    }

    private let account: Account
    let root: URL
    private let session: URLSession

    init(account: Account) throws {
        root = try account.root()
        self.account = account
        let config = URLSessionConfiguration.ephemeral
        config.httpCookieStorage = nil
        config.urlCredentialStorage = nil
        config.urlCache = nil
        config.timeoutIntervalForRequest = 30
        config.httpMaximumConnectionsPerHost = 5
        session = URLSession(configuration: config)
    }

    private func request(_ path: [String], query: [URLQueryItem] = [], method: String = "GET",
                         body: Data? = nil, image: Bool = false) async throws -> Data {
        var url = root.appendingPathComponent("api/v1")
        for part in path {
            guard !part.isEmpty, part != ".", part != "..", !part.contains("/"), !part.contains("\\") else { throw Failure.invalid }
            url.appendPathComponent(part)
        }
        var request = URLRequest(url: url.appending(queryItems: query))
        request.httpMethod = method
        request.httpBody = body
        request.setValue(image ? "image/jpeg,image/png,image/webp" : "application/json", forHTTPHeaderField: "Accept")
        if body != nil { request.setValue("application/json", forHTTPHeaderField: "Content-Type") }
        if account.apiKey {
            request.setValue(account.secret, forHTTPHeaderField: "X-API-Key")
        } else {
            let encoded = Data("\(account.email):\(account.secret)".utf8).base64EncodedString()
            request.setValue("Basic " + encoded, forHTTPHeaderField: "Authorization")
        }
        do {
            let (data, response) = try await session.data(for: request, delegate: KomgaTransport())
            try Task.checkCancellation()
            guard let http = response as? HTTPURLResponse else { throw Failure.invalid }
            switch http.statusCode {
            case 200..<300: break
            case 300..<400: throw Failure.redirect
            case 401: throw Failure.login
            case 403: throw Failure.access
            default: throw Failure.unavailable
            }
            guard data.count <= (image ? 64 : 16) * 1024 * 1024 else { throw Failure.invalid }
            return data
        } catch let failure as Failure { throw failure }
        catch {
            try Task.checkCancellation()
            throw Failure.connection
        }
    }

    private func decode<T: Decodable>(_ data: Data) throws -> T {
        do { return try JSONDecoder().decode(T.self, from: data) }
        catch { throw Failure.invalid }
    }

    func libraries() async throws -> [Library] { try decode(await request(["libraries"])) }

    func series(library: String, search: String, page: Int) async throws -> Page<Series> {
        var filter: [String: Any] = ["condition": ["allOf": [
            ["libraryId": ["operator": "is", "value": library]], ["deleted": ["operator": "isFalse"]]
        ]]]
        if !search.isEmpty { filter["fullTextSearch"] = search }
        let query = [URLQueryItem(name: "page", value: String(page)), .init(name: "size", value: "36"),
                     .init(name: "sort", value: "metadata.titleSort,asc")]
        return try decode(await request(["series", "list"], query: query, method: "POST",
                                        body: JSONSerialization.data(withJSONObject: filter)))
    }

    func books(series: String, page: Int) async throws -> Page<Book> {
        let query = [URLQueryItem(name: "page", value: String(page)), .init(name: "size", value: "60"),
                     .init(name: "sort", value: "metadata.numberSort,asc"), .init(name: "deleted", value: "false")]
        return try decode(await request(["series", series, "books"], query: query))
    }

    func book(_ id: String) async throws -> Book { try decode(await request(["books", id])) }

    func cover(_ series: String) async throws -> Data {
        try await request(["series", series, "thumbnail"], image: true)
    }

    func image(_ id: String, page: Int) async throws -> Data {
        try await request(["books", id, "pages", String(page)], query: [.init(name: "convert", value: "png")], image: true)
    }

    /// Komga uses 1-based pages and infers completion on the last page.
    func record(_ book: Book, page: Int, policy: CommunityReadingPolicy) async throws {
        guard policy.recordsActivity, !book.completed else { return }
        guard book.readable, page >= 1, page <= book.media.pagesCount else { throw Failure.invalid }
        _ = try await request(["books", book.id, "read-progress"], method: "PATCH", body: JSONEncoder().encode(["page": page]))
    }
}

/// One saved connection. Keep the address and credential in the same Keychain item;
/// changing preferences or restoring a backup cannot redirect an existing secret.
nonisolated struct KomgaAccountStore: Sendable {
    private let vault: LocalKeychainStore
    private let id = UUID(uuidString: "B132E16C-2E37-4842-A088-48D6F7849753")!

    init(vault: LocalKeychainStore = LocalKeychainStore(service: CommunityAppIdentity.bundleIdentifier + ".komga.v1", label: "Shiori · Komga")) {
        self.vault = vault
    }

    func save(_ account: KomgaClient.Account) async throws {
        _ = try account.root()
        try await vault.save(String(decoding: JSONEncoder().encode(account), as: UTF8.self), for: id)
    }

    func load() async throws -> KomgaClient.Account? {
        guard let value = try await vault.value(for: id) else { return nil }
        guard let result = try? JSONDecoder().decode(KomgaClient.Account.self, from: Data(value.utf8)) else {
            throw KomgaClient.Failure.invalid
        }
        return result
    }

    func forget() async throws { try await vault.forget(id) }
}
