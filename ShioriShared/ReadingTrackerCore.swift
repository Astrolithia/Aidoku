import Combine
import CryptoKit
import Foundation
import Security

/// Shared redirect-blocking ephemeral transport for all reading trackers.
/// Never sends credentials across HTTP redirects, cookies, or caches.
nonisolated final class ReadingTrackerNoRedirect: NSObject, URLSessionTaskDelegate {
    func urlSession(_ session: URLSession, task: URLSessionTask, willPerformHTTPRedirection response: HTTPURLResponse,
                    newRequest request: URLRequest, completionHandler: @escaping @Sendable (URLRequest?) -> Void) {
        completionHandler(nil)
    }

    static func liveSend(_ request: URLRequest) async throws -> (Data, Int) {
        let config = URLSessionConfiguration.ephemeral
        config.urlCache = nil
        config.urlCredentialStorage = nil
        config.httpCookieStorage = nil
        config.httpShouldSetCookies = false
        config.timeoutIntervalForRequest = 20
        config.timeoutIntervalForResource = 25
        let session = URLSession(configuration: config)
        defer { session.invalidateAndCancel() }
        let (data, response) = try await session.data(for: request, delegate: ReadingTrackerNoRedirect())
        guard let http = response as? HTTPURLResponse, response.url == request.url else {
            throw ReadingTrackerError.invalid
        }
        return (data, http.statusCode)
    }
}

/// Conservative platform-agnostic chapter number parser.
/// Never infers from page indices, chapter order, manual marks, imports, or local history.
nonisolated enum ReadingTrackerChapter {
    static func number(_ number: Float?, volume: Float?, title: String?) -> Int? {
        guard volume == nil, let number, let chapter = Int(exactly: number), (1...99999).contains(chapter) else {
            return nil
        }
        guard let title else { return chapter }
        let special = #"番外|特[典別别]|外[傳传]|附[錄录]|短[篇編编]|加[筆笔更]|序[章話话]|後記|后记|插[圖图]|休刊|公告|分[卷冊册]|第\s*\d+\s*卷|\b(extra|special|bonus|omake|sp|prologue|volume|vol)\b|[（(]\s*[上中下]\s*[）)]|\d[.．]\d|\d\s*[-~～至]\s*\d"#
        guard title.range(of: special, options: [.regularExpression, .caseInsensitive]) == nil else { return nil }
        if let range = title.range(of: #"第\s*\d+\s*[话話章回]"#, options: .regularExpression),
           Int(title[range].filter(\.isNumber)) != chapter {
            return nil
        }
        return chapter
    }
}

nonisolated enum ReadingTrackerError: LocalizedError, Equatable, Sendable {
    case authorization
    case missing
    case notManga
    case invalid
    case limited
    case network
    case busy
    case duplicate
    case account
    case paused
    case exceedsTotal
    case cancelled
    case invalidClientID
    case invalidCallback

    var errorDescription: String? {
        localizedDescription(for: "追踪平台")
    }

    func localizedDescription(for platform: String) -> String {
        switch self {
        case .authorization: "\(platform) 授权无效、已过期或权限不足，请重新授权。"
        case .missing: "未找到对应的 \(platform) 漫画条目，请核对条目 ID。"
        case .notManga: "只能绑定 \(platform) 的漫画 / 轻小说条目。"
        case .invalid: "无法核实 \(platform) 返回的账号、令牌或条目信息。"
        case .limited: "\(platform) 请求过于频繁，请稍后重试。"
        case .network: "未能连接 \(platform)，请检查网络后重试。"
        case .busy: "账号正在变更，请稍后重试。"
        case .duplicate: "这本书或该 \(platform) 条目已有绑定，请先解绑。"
        case .account: "账号已变化，请重新核对。切换账号需先退出原账号。"
        case .paused: "无痕阅读期间暂停上报。"
        case .exceedsTotal: "章号超过条目总章节数，请核对绑定。"
        case .cancelled: "已取消系统浏览器授权。"
        case .invalidClientID: "请填写有效的公开 Client ID（8–256 位可见 ASCII 字符，不含空格）。"
        case .invalidCallback: "授权回调地址或一次性 state 校验失败，已中止登录。"
        }
    }
}

nonisolated struct ReadingTrackerUser: Codable, Equatable, Sendable {
    let id: Int
    let name: String
}

nonisolated struct ReadingTrackerMedia: Equatable, Sendable, Identifiable {
    let id: Int
    let title: String
    let totalChapters: Int?
    let progress: Int
    let inList: Bool
}

nonisolated struct ReadingTrackerBinding: Codable, Identifiable, Equatable, Sendable {
    let id: UUID
    let work: CommunityLibraryCategories.WorkID
    let book: String
    let remoteID: Int
    let title: String
    var confirmed: Int
    var pending: Int?
    var failure: String?
}

nonisolated struct ReadingTrackerOAuthTokens: Codable, Equatable, Sendable {
    let accessToken: String
    let refreshToken: String?
    let expiresAt: Date?

    func isExpired(at now: Date = .now, leeway: TimeInterval = 60) -> Bool {
        guard let expiresAt else { return false }
        return now.addingTimeInterval(leeway) >= expiresAt
    }
}

nonisolated enum ReadingTrackerPKCE {
    enum Method: String, Sendable, Equatable {
        case plain
        case s256 = "S256"
    }

    struct Session: Equatable, Sendable {
        let clientID: String
        let redirectURI: URL
        let state: String
        let codeVerifier: String
        let codeChallenge: String
        let method: Method
        let authorizeURL: URL
    }

    static func validClientID(_ raw: String) -> String? {
        let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        guard (8...256).contains(trimmed.utf8.count),
              trimmed.utf8.allSatisfy({ (33...126).contains($0) }) else {
            return nil
        }
        return trimmed
    }

    static func validToken(_ raw: String) -> String? {
        let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty, trimmed.utf8.count <= 4096,
              trimmed.utf8.allSatisfy({ (33...126).contains($0) }) else {
            return nil
        }
        return trimmed
    }

    static func randomBase64URL(byteCount: Int) -> String {
        var bytes = [UInt8](repeating: 0, count: byteCount)
        let status = SecRandomCopyBytes(kSecRandomDefault, bytes.count, &bytes)
        if status != errSecSuccess {
            for index in bytes.indices {
                bytes[index] = UInt8.random(in: 0...255)
            }
        }
        return base64URL(Data(bytes))
    }

    static func base64URL(_ data: Data) -> String {
        data.base64EncodedString()
            .replacingOccurrences(of: "+", with: "-")
            .replacingOccurrences(of: "/", with: "_")
            .replacingOccurrences(of: "=", with: "")
    }

    static func challenge(for verifier: String, method: Method) -> String {
        switch method {
        case .plain:
            return verifier
        case .s256:
            return base64URL(Data(SHA256.hash(data: Data(verifier.utf8))))
        }
    }

    static func begin(
        authorizeEndpoint: URL,
        clientID rawClientID: String,
        redirectURI: URL,
        scope: String?,
        method: Method,
        state providedState: String? = nil,
        codeVerifier providedVerifier: String? = nil
    ) throws -> Session {
        guard let clientID = validClientID(rawClientID) else {
            throw ReadingTrackerError.invalidClientID
        }
        let state = providedState ?? randomBase64URL(byteCount: 32)
        let verifier = providedVerifier ?? randomBase64URL(byteCount: 48)
        guard (43...128).contains(verifier.count), !state.isEmpty else {
            throw ReadingTrackerError.invalid
        }
        let codeChallenge = challenge(for: verifier, method: method)
        guard var components = URLComponents(url: authorizeEndpoint, resolvingAgainstBaseURL: false) else {
            throw ReadingTrackerError.invalid
        }
        var items = [
            URLQueryItem(name: "response_type", value: "code"),
            URLQueryItem(name: "client_id", value: clientID),
            URLQueryItem(name: "redirect_uri", value: redirectURI.absoluteString),
            URLQueryItem(name: "state", value: state),
            URLQueryItem(name: "code_challenge", value: codeChallenge),
            URLQueryItem(name: "code_challenge_method", value: method.rawValue),
        ]
        if let scope, !scope.isEmpty {
            items.append(URLQueryItem(name: "scope", value: scope))
        }
        components.queryItems = items
        guard let authorizeURL = components.url else {
            throw ReadingTrackerError.invalid
        }
        return Session(
            clientID: clientID,
            redirectURI: redirectURI,
            state: state,
            codeVerifier: verifier,
            codeChallenge: codeChallenge,
            method: method,
            authorizeURL: authorizeURL
        )
    }

    static func validateCallback(_ url: URL, expecting session: Session) throws -> String {
        guard url.scheme?.lowercased() == session.redirectURI.scheme?.lowercased(),
              (url.host ?? "").lowercased() == (session.redirectURI.host ?? "").lowercased(),
              url.path == session.redirectURI.path,
              url.user == nil, url.password == nil,
              let components = URLComponents(url: url, resolvingAgainstBaseURL: false) else {
            throw ReadingTrackerError.invalidCallback
        }
        let query = Dictionary(
            (components.queryItems ?? []).compactMap { item -> (String, String)? in
                guard let value = item.value else { return nil }
                return (item.name, value)
            },
            uniquingKeysWith: { first, _ in first }
        )
        if let error = query["error"], !error.isEmpty {
            throw error == "access_denied" ? ReadingTrackerError.cancelled : ReadingTrackerError.authorization
        }
        guard let returnedState = query["state"],
              returnedState == session.state,
              let code = query["code"]?.trimmingCharacters(in: .whitespacesAndNewlines),
              !code.isEmpty, code.utf8.count <= 2048,
              code.utf8.allSatisfy({ (33...126).contains($0) }) else {
            throw ReadingTrackerError.invalidCallback
        }
        return code
    }

    static func formURLEncoded(_ pairs: [(String, String)]) -> Data {
        var allowed = CharacterSet.alphanumerics
        allowed.insert(charactersIn: "-._~")
        let encoded = pairs.map { key, value in
            let k = key.addingPercentEncoding(withAllowedCharacters: allowed) ?? key
            let v = value.addingPercentEncoding(withAllowedCharacters: allowed) ?? value
            return "\(k)=\(v)"
        }.joined(separator: "&")
        return Data(encoded.utf8)
    }
}

nonisolated protocol OAuthReadingTrackerClient: Sendable {
    var platformName: String { get }
    var authorizeEndpoint: URL { get }
    var redirectURI: URL { get }
    var scope: String? { get }
    var pkceMethod: ReadingTrackerPKCE.Method { get }

    func exchangeCode(_ code: String, session: ReadingTrackerPKCE.Session) async throws -> ReadingTrackerOAuthTokens
    func refreshTokens(_ refreshToken: String, clientID: String) async throws -> ReadingTrackerOAuthTokens
    func viewer(accessToken: String) async throws -> ReadingTrackerUser
    func search(_ query: String, userID: Int, accessToken: String) async throws -> [ReadingTrackerMedia]
    func media(_ id: Int, userID: Int, accessToken: String) async throws -> ReadingTrackerMedia
    /// Updates remote chapter progress and returns the server-confirmed progress (>= `chapter`).
    func update(_ id: Int, userID: Int, chapter: Int, accessToken: String) async throws -> Int
}

/// Shared OAuth2 PKCE + serialized per-binding high-water-mark progress engine.
/// Handles one-time state, Keychain-only token storage, single-flight token refresh,
/// disconnect/account-switch race protection, incognito isolation, and durable retries.
@MainActor
final class OAuthChapterTracker: ObservableObject {
    typealias Work = CommunityLibraryCategories.WorkID
    typealias BindingRecord = ReadingTrackerBinding

    struct Account: Codable, Equatable {
        let key: UUID
        var clientID: String
        var user: ReadingTrackerUser
        var books: [BindingRecord] = []
    }

    struct Preview: Equatable {
        let key: UUID
        let media: ReadingTrackerMedia
    }

    let client: any OAuthReadingTrackerClient
    private let defaults: UserDefaults
    private let storageKey: String
    private let clientIDKey: String
    private let credentials: LocalKeychainStore
    private let now: @Sendable () -> Date

    @Published var savedClientID: String {
        didSet {
            let trimmed = savedClientID.trimmingCharacters(in: .whitespacesAndNewlines)
            if trimmed.isEmpty {
                defaults.removeObject(forKey: clientIDKey)
            } else {
                defaults.set(trimmed, forKey: clientIDKey)
            }
        }
    }
    @Published private(set) var account: Account? {
        didSet {
            if let account { defaults.set(try? JSONEncoder().encode(account), forKey: storageKey) }
            else { defaults.removeObject(forKey: storageKey) }
        }
    }
    @Published private(set) var changingAccount = false
    @Published private(set) var sending: Set<UUID> = []

    private var pendingAuthSession: ReadingTrackerPKCE.Session?
    private var tasks: [UUID: Task<Void, Never>] = [:]
    private var refreshTask: (key: UUID, task: Task<ReadingTrackerOAuthTokens, Error>)?

    init(
        client: any OAuthReadingTrackerClient,
        storageKey: String,
        clientIDKey: String,
        keychainService: String,
        keychainLabel: String,
        defaults: UserDefaults = .standard,
        credentials: LocalKeychainStore? = nil,
        now: @escaping @Sendable () -> Date = { .now }
    ) {
        self.client = client
        self.defaults = defaults
        self.storageKey = storageKey
        self.clientIDKey = clientIDKey
        self.credentials = credentials ?? LocalKeychainStore(service: keychainService, label: keychainLabel)
        self.now = now
        self.savedClientID = defaults.string(forKey: clientIDKey) ?? ""
        if let data = defaults.data(forKey: storageKey) {
            self.account = try? JSONDecoder().decode(Account.self, from: data)
        }
    }

    func message(_ error: Error) -> String {
        if let trackerError = error as? ReadingTrackerError {
            return trackerError.localizedDescription(for: client.platformName)
        }
        if error is LocalKeychainStore.Failure {
            return "无法访问钥匙串，请检查权限。"
        }
        return ReadingTrackerError.network.localizedDescription(for: client.platformName)
    }

    /// Creates a fresh one-time PKCE/state authorization session for the system browser.
    func beginAuthorization(clientID rawClientID: String? = nil) throws -> ReadingTrackerPKCE.Session {
        guard !changingAccount else { throw ReadingTrackerError.busy }
        let input = rawClientID ?? account?.clientID ?? savedClientID
        let session = try ReadingTrackerPKCE.begin(
            authorizeEndpoint: client.authorizeEndpoint,
            clientID: input,
            redirectURI: client.redirectURI,
            scope: client.scope,
            method: client.pkceMethod
        )
        savedClientID = session.clientID
        pendingAuthSession = session
        return session
    }

    func cancelPendingAuthorization() {
        pendingAuthSession = nil
    }

    /// Consumes the one-time state/PKCE session, validates the callback URL, exchanges tokens,
    /// verifies account identity, and stores tokens exclusively in Keychain.
    func completeAuthorization(callbackURL: URL) async throws {
        guard !changingAccount else { throw ReadingTrackerError.busy }
        guard let session = pendingAuthSession else { throw ReadingTrackerError.invalidCallback }
        // Consume one-time state immediately before any suspension so callbacks cannot be replayed.
        pendingAuthSession = nil
        let code = try ReadingTrackerPKCE.validateCallback(callbackURL, expecting: session)

        changingAccount = true
        defer { changingAccount = false }
        let tokens = try await client.exchangeCode(code, session: session)
        let user = try await client.viewer(accessToken: tokens.accessToken)
        if let existing = account, existing.user.id != user.id {
            throw ReadingTrackerError.account
        }
        let key = account?.key ?? UUID()
        try await saveTokens(tokens, for: key)
        savedClientID = session.clientID
        account = Account(key: key, clientID: session.clientID, user: user, books: account?.books ?? [])
    }

    func disconnect() async throws {
        guard !changingAccount, let key = account?.key else { throw ReadingTrackerError.busy }
        changingAccount = true
        defer { changingAccount = false }
        pendingAuthSession = nil
        refreshTask?.task.cancel()
        refreshTask = nil
        for task in tasks.values { task.cancel() }
        try await credentials.forget(key)
        account = nil
    }

    func search(_ query: String) async throws -> [Preview] {
        guard let account, !changingAccount else { throw ReadingTrackerError.account }
        let results = try await performAuthorized(for: account.key, userID: account.user.id) { token in
            try await client.search(query, userID: account.user.id, accessToken: token)
        }
        guard self.account?.key == account.key else { throw ReadingTrackerError.account }
        return results.map { Preview(key: account.key, media: $0) }
    }

    func preview(_ id: Int) async throws -> Preview {
        guard let account, !changingAccount, id > 0 else { throw ReadingTrackerError.account }
        let media = try await performAuthorized(for: account.key, userID: account.user.id) { token in
            try await client.media(id, userID: account.user.id, accessToken: token)
        }
        guard self.account?.key == account.key else { throw ReadingTrackerError.account }
        return Preview(key: account.key, media: media)
    }

    func bind(_ preview: Preview, work: Work, book: String) throws {
        guard !changingAccount, let account, account.key == preview.key else {
            throw ReadingTrackerError.account
        }
        guard !account.books.contains(where: { $0.work == work || $0.remoteID == preview.media.id }) else {
            throw ReadingTrackerError.duplicate
        }
        self.account?.books.append(.init(
            id: UUID(), work: work, book: book, remoteID: preview.media.id,
            title: preview.media.title, confirmed: preview.media.progress
        ))
    }

    func unbind(_ id: UUID) {
        tasks[id]?.cancel()
        account?.books.removeAll { $0.id == id }
    }

    func finished(work: Work, number: Float?, volume: Float?, title: String?, policy: CommunityReadingPolicy) {
        guard policy.recordsActivity, CommunityReadingPolicy(defaults: defaults).recordsActivity,
              let i = account?.books.firstIndex(where: { $0.work == work }), let book = account?.books[i],
              let chapter = ReadingTrackerChapter.number(number, volume: volume, title: title),
              chapter > (book.pending ?? book.confirmed) else { return }
        account?.books[i].pending = chapter
        retry(book.id)
    }

    func retry(_ id: UUID) {
        guard tasks[id] == nil, let i = index(id), account?.books[i].pending != nil else { return }
        account?.books[i].failure = nil
        sending.insert(id)
        tasks[id] = Task { [weak self] in await self?.drain(id) }
    }

    private func index(_ id: UUID) -> Int? { account?.books.firstIndex { $0.id == id } }

    private func loadTokens(for key: UUID) async throws -> ReadingTrackerOAuthTokens {
        guard let raw = try await credentials.value(for: key),
              let data = raw.data(using: .utf8),
              let bundle = try? JSONDecoder().decode(ReadingTrackerOAuthTokens.self, from: data),
              ReadingTrackerPKCE.validToken(bundle.accessToken) != nil else {
            throw ReadingTrackerError.authorization
        }
        return bundle
    }

    private func saveTokens(_ tokens: ReadingTrackerOAuthTokens, for key: UUID) async throws {
        let data = try JSONEncoder().encode(tokens)
        guard let raw = String(data: data, encoding: .utf8) else { throw ReadingTrackerError.invalid }
        try await credentials.save(raw, for: key)
    }

    /// Single-flight token refresh bound strictly to `accountKey`.
    /// Never overwrites Keychain if the account disconnected or switched during the network call.
    private func refresh(for accountKey: UUID, currentTokens: ReadingTrackerOAuthTokens) async throws -> ReadingTrackerOAuthTokens {
        if let active = refreshTask, active.key == accountKey {
            return try await active.task.value
        }
        guard let currentAccount = account, currentAccount.key == accountKey, !changingAccount else {
            throw ReadingTrackerError.account
        }
        guard let refreshToken = currentTokens.refreshToken,
              ReadingTrackerPKCE.validToken(refreshToken) != nil else {
            throw ReadingTrackerError.authorization
        }
        let clientID = currentAccount.clientID
        let client = self.client
        let task = Task<ReadingTrackerOAuthTokens, Error> {
            try await client.refreshTokens(refreshToken, clientID: clientID)
        }
        refreshTask = (key: accountKey, task: task)
        defer {
            if refreshTask?.key == accountKey { refreshTask = nil }
        }
        let refreshed = try await task.value
        try Task.checkCancellation()
        guard self.account?.key == accountKey, !changingAccount else {
            throw ReadingTrackerError.account
        }
        let merged = ReadingTrackerOAuthTokens(
            accessToken: refreshed.accessToken,
            refreshToken: refreshed.refreshToken ?? currentTokens.refreshToken,
            expiresAt: refreshed.expiresAt
        )
        try await saveTokens(merged, for: accountKey)
        return merged
    }

    private func performAuthorized<T>(
        for accountKey: UUID,
        userID: Int,
        operation: (String) async throws -> T
    ) async throws -> T {
        guard self.account?.key == accountKey, !changingAccount else {
            throw ReadingTrackerError.account
        }
        var tokens = try await loadTokens(for: accountKey)
        if tokens.isExpired(at: now()) {
            tokens = try await refresh(for: accountKey, currentTokens: tokens)
        }
        do {
            return try await operation(tokens.accessToken)
        } catch ReadingTrackerError.authorization {
            try Task.checkCancellation()
            guard self.account?.key == accountKey, !changingAccount else {
                throw ReadingTrackerError.account
            }
            guard tokens.refreshToken != nil else { throw ReadingTrackerError.authorization }
            let fresh = try await refresh(for: accountKey, currentTokens: tokens)
            try Task.checkCancellation()
            guard self.account?.key == accountKey, !changingAccount else {
                throw ReadingTrackerError.account
            }
            return try await operation(fresh.accessToken)
        }
    }

    private func checkAllowed(_ id: UUID, accountKey: UUID) throws {
        try Task.checkCancellation()
        guard index(id) != nil, account?.key == accountKey, !changingAccount else {
            throw ReadingTrackerError.busy
        }
        guard CommunityReadingPolicy(defaults: defaults).recordsActivity else {
            throw ReadingTrackerError.paused
        }
    }

    private func drain(_ id: UUID) async {
        defer { tasks[id] = nil; sending.remove(id) }
        do {
            while let i = index(id), let current = account, let target = current.books[i].pending {
                let accountKey = current.key
                let userID = current.user.id
                let remoteID = current.books[i].remoteID
                try checkAllowed(id, accountKey: accountKey)

                let remote = try await performAuthorized(for: accountKey, userID: userID) { token in
                    try await client.media(remoteID, userID: userID, accessToken: token)
                }
                try checkAllowed(id, accountKey: accountKey)

                var confirmedProgress = max(remote.progress, target)
                if remote.progress < target {
                    if let total = remote.totalChapters, total > 0, target > total {
                        if let row = index(id), account?.key == accountKey {
                            account?.books[row].pending = nil
                        }
                        throw ReadingTrackerError.exceedsTotal
                    }
                    let savedProgress = try await performAuthorized(for: accountKey, userID: userID) { token in
                        try await client.update(remoteID, userID: userID, chapter: target, accessToken: token)
                    }
                    confirmedProgress = max(confirmedProgress, savedProgress)
                }

                guard !Task.isCancelled, account?.key == accountKey,
                      let row = index(id), var book = account?.books[row] else { return }
                book.confirmed = max(book.confirmed, confirmedProgress)
                if (book.pending ?? 0) <= book.confirmed { book.pending = nil }
                account?.books[row] = book
            }
        } catch {
            if !Task.isCancelled, let i = index(id) {
                account?.books[i].failure = message(error)
            }
        }
    }
}
