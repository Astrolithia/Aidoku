import Foundation

private nonisolated final class ReadingServerTransport: NSObject, URLSessionTaskDelegate {
    func urlSession(_ session: URLSession, task: URLSessionTask, willPerformHTTPRedirection response: HTTPURLResponse,
                    newRequest request: URLRequest, completionHandler: @escaping (URLRequest?) -> Void) {
        completionHandler(nil)
    }
}

nonisolated enum ReadingServer: String, Sendable {
    case komga = "Komga"
    case kavita = "Kavita"
    case suwayomi = "Suwayomi"

    var identifier: String { rawValue.lowercased() }
    var keychainService: String { CommunityAppIdentity.bundleIdentifier + "." + identifier + ".v1" }
}

nonisolated struct ReadingServerClient: Sendable {
    enum Failure: LocalizedError {
        case address, insecure, login, access, redirect, connection, invalid, unavailable

        var errorDescription: String? {
            switch self {
            case .address: "请填写完整的服务器根地址，不要包含账号、密码、查询参数或片段。"
            case .insecure: "请使用 HTTPS。仅本机回环地址可使用 HTTP。"
            case .login: "认证失败，请检查登录方式、账号和密码或密钥。"
            case .access: "当前账户没有访问权限。"
            case .redirect: "为保护凭据，未跟随重定向。请填写最终的服务器地址。"
            case .connection: "无法连接阅读服务器，请检查地址、网络和证书。"
            case .invalid: "服务器返回了无法识别的数据，请确认地址和服务器版本。"
            case .unavailable: "服务器暂时无法提供此内容，请稍后重试。"
            }
        }
    }

    struct Account: Codable, Sendable {
        let address: String
        let email: String
        let secret: String
        let apiKey: Bool

        func root(for service: ReadingServer = .komga) throws -> URL {
            guard let parts = URLComponents(string: address.trimmingCharacters(in: .whitespacesAndNewlines)),
                  let host = parts.host?.lowercased(), !host.isEmpty,
                  parts.user == nil, parts.password == nil, parts.query == nil, parts.fragment == nil,
                  let scheme = parts.scheme?.lowercased(), ["https", "http"].contains(scheme),
                  let root = parts.url else { throw Failure.address }
            guard scheme == "https" || ["127.0.0.1", "[::1]", "::1"].contains(host) else { throw Failure.insecure }
            if service == .suwayomi {
                guard !apiKey else { throw Failure.login }
                if email.isEmpty && secret.isEmpty { return root } // Explicit anonymous connection
            }
            guard !secret.isEmpty, !secret.contains(where: \.isNewline),
                  apiKey || (!email.isEmpty && !email.contains(":") && !email.contains(where: \.isNewline)) else { throw Failure.login }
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
        var pageSummary: String? = nil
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
        var readProgress: Progress?
        var kavita: KavitaChapterReference? = nil
        var suwayomi: SuwayomiChapterReference? = nil
        var title: String { metadata.displayTitle(fallback: name) }
        var readable: Bool {
            media.status == "READY" && media.pagesCount > 0 &&
                (media.mediaProfile != "EPUB" || media.epubDivinaCompatible == true)
        }
        var canOpen: Bool { readable || (suwayomi != nil && media.status == "PENDING") }
        var completed: Bool { readProgress?.completed == true }
        var startPage: Int { completed ? 1 : max(1, min(readProgress?.page ?? 1, media.pagesCount)) }
        var status: String {
            if !readable {
                guard canOpen else { return "暂不可逐页阅读" }
                return completed ? "已读" : "打开时加载页数"
            }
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

    let service: ReadingServer
    private let account: Account
    let root: URL
    private let session: URLSession

    init(service: ReadingServer = .komga, account: Account) throws {
        guard service != .kavita || account.apiKey else { throw Failure.login }
        self.service = service
        root = try account.root(for: service)
        self.account = account
        let config = URLSessionConfiguration.ephemeral
        config.httpCookieStorage = nil
        config.urlCredentialStorage = nil
        config.urlCache = nil
        config.timeoutIntervalForRequest = 30
        config.httpMaximumConnectionsPerHost = 5
        session = URLSession(configuration: config)
    }

    func request(_ path: [String], query: [URLQueryItem] = [], method: String = "GET",
                 body: Data? = nil, image: Bool = false) async throws -> Data {
        try await response(path, query: query, method: method, body: body, image: image).data
    }

    func response(_ path: [String], query: [URLQueryItem], method: String, body: Data?,
                  image: Bool = false) async throws -> (data: Data, pagination: String?) {
        var url = root.appendingPathComponent(service == .komga ? "api/v1" : "api")
        for part in path {
            guard !part.isEmpty, part != ".", part != "..", !part.contains("/"), !part.contains("\\") else { throw Failure.invalid }
            url.appendPathComponent(part)
        }
        var items = query
        // Kavita 0.9.2 requires the real key on this route even with a valid header.
        // Keep it out of reusable URLs, redirects, caches and surfaced errors.
        if service == .kavita, path == ["Reader", "image"] {
            items.append(.init(name: "apiKey", value: account.secret))
        }
        var request = URLRequest(url: url.appending(queryItems: items))
        request.httpMethod = method
        request.httpBody = body
        request.setValue(image ? "image/jpeg,image/png,image/webp" : "application/json", forHTTPHeaderField: "Accept")
        if body != nil { request.setValue("application/json", forHTTPHeaderField: "Content-Type") }
        if account.apiKey {
            request.setValue(account.secret, forHTTPHeaderField: "X-API-Key")
        } else if !account.secret.isEmpty {
            let encoded = Data("\(account.email):\(account.secret)".utf8).base64EncodedString()
            request.setValue("Basic " + encoded, forHTTPHeaderField: "Authorization")
        }
        do {
            let (data, response) = try await session.data(for: request, delegate: ReadingServerTransport())
            try Task.checkCancellation()
            guard let http = response as? HTTPURLResponse else { throw Failure.invalid }
            switch http.statusCode {
            case 200..<300: break
            case 300..<400: throw Failure.redirect
            case 401: throw Failure.login
            // Suwayomi with its WebUI disabled can return 404 with a Basic challenge.
            case 404 where service == .suwayomi && http.value(forHTTPHeaderField: "WWW-Authenticate") != nil:
                throw Failure.login
            case 403: throw Failure.access
            default: throw Failure.unavailable
            }
            guard data.count <= (image ? 64 : 16) * 1024 * 1024 else { throw Failure.invalid }
            return (data, http.value(forHTTPHeaderField: "Pagination"))
        } catch let failure as Failure { throw failure }
        catch {
            try Task.checkCancellation()
            throw Failure.connection
        }
    }

    func decode<T: Decodable>(_ data: Data) throws -> T {
        do { return try JSONDecoder().decode(T.self, from: data) }
        catch { throw Failure.invalid }
    }

    func libraries() async throws -> [Library] {
        if service == .suwayomi { return try await suwayomiLibraries() }
        if service == .kavita { return try await kavitaLibraries() }
        return try decode(await request(["libraries"]))
    }

    func series(library: String, search: String, page: Int) async throws -> Page<Series> {
        if service == .suwayomi { return try await suwayomiSeries(library: library, search: search, page: page) }
        if service == .kavita { return try await kavitaSeries(library: library, search: search, page: page) }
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
        if service == .suwayomi { return try await suwayomiBooks(series: series, page: page) }
        if service == .kavita { return try await kavitaBooks(series: series, page: page) }
        let query = [URLQueryItem(name: "page", value: String(page)), .init(name: "size", value: "60"),
                     .init(name: "sort", value: "metadata.numberSort,asc"), .init(name: "deleted", value: "false")]
        return try decode(await request(["series", series, "books"], query: query))
    }

    func refresh(_ book: Book, policy: CommunityReadingPolicy = .init()) async throws -> Book {
        if service == .suwayomi { return try await suwayomiRefresh(book, policy: policy) }
        if service == .kavita { return try await kavitaRefresh(book) }
        return try decode(await request(["books", book.id]))
    }

    func cover(_ series: String) async throws -> Data {
        if service == .suwayomi { return try await request(["v1", "manga", series, "thumbnail"], image: true) }
        if service == .kavita {
            return try await request(["Image", "series-cover"], query: [.init(name: "seriesId", value: series)], image: true)
        }
        return try await request(["series", series, "thumbnail"], image: true)
    }

    func image(_ book: Book, page: Int) async throws -> Data {
        guard book.readable, page > 0, page <= book.media.pagesCount else { throw Failure.invalid }
        if service == .suwayomi { return try await suwayomiImage(book, page: page) }
        return try await image(book.id, page: page)
    }

    func image(_ id: String, page: Int) async throws -> Data {
        guard service != .suwayomi, page > 0 else { throw Failure.invalid }
        if service == .kavita {
            return try await request(["Reader", "image"], query: [
                .init(name: "chapterId", value: id), .init(name: "page", value: String(page - 1))
            ], image: true)
        }
        return try await request(["books", id, "pages", String(page)], query: [.init(name: "convert", value: "png")], image: true)
    }

    /// Komga uses 1-based pages and infers completion on the last page.
    func record(_ book: Book, page: Int, policy: CommunityReadingPolicy) async throws {
        guard policy.recordsActivity, !book.completed else { return }
        guard book.readable, page >= 1, page <= book.media.pagesCount else { throw Failure.invalid }
        if service == .suwayomi { return try await suwayomiRecord(book, page: page) }
        if service == .kavita { return try await kavitaRecord(book, page: page) }
        _ = try await request(["books", book.id, "read-progress"], method: "PATCH", body: JSONEncoder().encode(["page": page]))
    }
}

/// One saved connection. Keep the address and credential in the same Keychain item;
/// changing preferences or restoring a backup cannot redirect an existing secret.
nonisolated struct ReadingServerAccountStore: Sendable {
    private let service: ReadingServer
    private let vault: LocalKeychainStore
    private let id = UUID(uuidString: "B132E16C-2E37-4842-A088-48D6F7849753")!

    init(service: ReadingServer = .komga, vault: LocalKeychainStore? = nil) {
        self.service = service
        self.vault = vault ?? LocalKeychainStore(service: service.keychainService, label: "Shiori · " + service.rawValue)
    }

    func save(_ account: ReadingServerClient.Account) async throws {
        _ = try account.root(for: service)
        try await vault.save(String(decoding: JSONEncoder().encode(account), as: UTF8.self), for: id)
    }

    func load() async throws -> ReadingServerClient.Account? {
        guard let value = try await vault.value(for: id) else { return nil }
        guard let result = try? JSONDecoder().decode(ReadingServerClient.Account.self, from: Data(value.utf8)) else {
            throw ReadingServerClient.Failure.invalid
        }
        return result
    }

    func forget() async throws { try await vault.forget(id) }
}
