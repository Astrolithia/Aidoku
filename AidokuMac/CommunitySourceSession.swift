import AidokuMacRunner
import Combine
import Foundation

@MainActor
final class CommunitySourceSession: ObservableObject {
    @Published private(set) var signedInSettingKey: String?
    @Published private(set) var isSigningIn = false
    @Published private(set) var zeroSessionNotice: String?
    @Published private(set) var remembersZeroSession = false
    var isSignedIn: Bool { signedInSettingKey != nil }

    private static var sessions: [String: CommunitySourceSession] = [:]
    private let zaimanhuaDefaults: CommunityZaimanhuaDefaults?
    private let usesZeroSession: Bool
    private var zeroSession: URLSession?
    private var zeroRestore: Task<Void, Never>?
    private var zeroRetryAfter = Date.distantPast
    private var session: URLSession
    private var pendingSignIn: URLSession?
    private var generation = 0

    private init(sourceID: String) {
        let usesToken = sourceID == CommunityZaimanhuaLogin.sourceID
        usesZeroSession = sourceID == CommunityZeroLogin.sourceID
        remembersZeroSession = usesZeroSession && CommunityZeroSessionVault.rememberedID != nil
        zaimanhuaDefaults = usesToken ? .init(preferences: .standard) : nil
        session = URLSession(configuration: Self.makeConfiguration(usesToken: usesToken))
    }

    static func forSource(_ id: String) -> CommunitySourceSession {
        if let existing = sessions[id] { return existing }
        let session = CommunitySourceSession(sourceID: id)
        sessions[id] = session
        return session
    }

    static func discard(_ id: String) {
        if let session = sessions.removeValue(forKey: id) { session.signOut() }
        else if id == CommunityZeroLogin.sourceID { CommunityZeroSessionVault.forget() }
    }

    var interpreterConfiguration: AidokuMacRunner.InterpreterConfiguration {
        .init(printHandler: { _ in }, requestHandler: { [self] request in
            try await data(for: request)
        }, defaultsStore: zaimanhuaDefaults)
    }

    func data(for request: URLRequest) async throws -> (Data, URLResponse) {
#if DEBUG
        if CommunityShelfFixture.isActive { return try CommunityShelfFixture.response(for: request) }
#endif
        if let zeroSession, CommunityZeroLogin.permits(request.url) {
            let active = generation
            let result = try await zeroSession.data(for: request)
            if generation == active, request.httpMethod == "GET", let url = request.url, CommunityZeroLogin.isHome(url),
               case .guest = CommunityZeroLogin.verify(result.0, response: result.1) {
                signOut()
                zeroSessionNotice = "Zero 登录已失效，请重新登录。"
            }
            return result
        }
        guard let zaimanhuaDefaults, request.value(forHTTPHeaderField: "Authorization") != nil else {
            return try await session.data(for: request)
        }
        guard CommunityZaimanhuaLogin.permitsSessionRequest(request, token: zaimanhuaDefaults.token) else {
            throw URLError(.userAuthenticationRequired)
        }
        let active = generation
        let (data, response) = try await session.data(for: request, delegate: NoLoginRedirects.shared)
        if generation == active, let response = response as? HTTPURLResponse,
           CommunityZaimanhuaLogin.isExpired(status: response.statusCode, data: data) {
            signOut()
        }
        return (data, response)
    }

    func signIn(
        source: AidokuMacRunner.Source,
        setting: AidokuMacRunner.Setting,
        username: String,
        password: String,
        rememberZero: Bool = false
    ) async throws {
        guard !isSigningIn, source.features.handlesBasicLogin,
              case .login(let login) = setting.value, login.method == .basic,
              let folder = source.url else { throw SignInError.unavailable }

        let stage = zaimanhuaDefaults.map { _ in CommunityZaimanhuaDefaults() }
        let websitePolicy = HTTPSLoginPolicy(urls: source.urls, zeroOnly: usesZeroSession)
        guard stage != nil || !websitePolicy.hosts.isEmpty else { throw SignInError.noSecureHost }
        let config = Self.makeConfiguration(usesToken: stage != nil)
        let cookies = config.httpCookieStorage
        let delegate: any URLSessionTaskDelegate = stage != nil ? NoLoginRedirects.shared : websitePolicy
        let authSession = URLSession(configuration: config, delegate: delegate, delegateQueue: nil)
        let attempt = generation
        pendingSignIn = authSession
        isSigningIn = true
        if usesZeroSession { zeroSessionNotice = nil }
        defer {
            authSession.invalidateAndCancel()
            stage?.clear()
            pendingSignIn = nil
            isSigningIn = false
        }

        // Use a fresh interpreter so a rejected attempt cannot overwrite an existing session.
        let authSource = try await AidokuMacRunner.Source(
            url: folder,
            interpreterConfig: .init(printHandler: { _ in }, requestHandler: { request in
                let permitted = if let stage {
                    CommunityZaimanhuaLogin.permitsSignIn(request, token: stage.token)
                } else {
                    websitePolicy.permits(request.url)
                }
                guard permitted else { throw URLError(.unsupportedURL) }
                return try await authSession.data(for: request)
            }, defaultsStore: stage)
        )
        guard authSource.key == source.key, authSource.features.handlesBasicLogin else {
            throw SignInError.unavailable
        }
        let accepted = try await authSource.handleBasicLogin(key: setting.key, username: username, password: password)
        try Task.checkCancellation()
        guard generation == attempt else { throw CancellationError() }
        guard accepted else { throw SignInError.rejected }

        if let stage, let zaimanhuaDefaults {
            guard zaimanhuaDefaults.adopt(stage, username: username) else { throw SignInError.noSession }
            replaceSession(with: [])
        } else {
            let received = cookies?.cookies ?? []
            if usesZeroSession {
                let scoped = received.filter(CommunityZeroLogin.isCookieForWebsite)
                guard !scoped.isEmpty else { throw SignInError.noSession }
                zeroSession?.invalidateAndCancel()
                zeroSession = Self.makeZeroSession(scoped)
                forgetZeroSession()
                generation &+= 1
                signedInSettingKey = setting.key
                if rememberZero, setting.key == CommunityZeroLogin.settingKey { await saveZeroSession(scoped) }
                return
            }
            guard !received.isEmpty else { throw SignInError.noSession }
            replaceSession(with: received)
        }
        generation &+= 1
        signedInSettingKey = setting.key
    }

    func restoreZeroIfNeeded() async {
        guard usesZeroSession, !isSignedIn, !isSigningIn else { return }
        if let zeroRestore { await zeroRestore.value; return }
        guard Date.now >= zeroRetryAfter, let id = CommunityZeroSessionVault.rememberedID else { return }
        zeroRetryAfter = Date.now.addingTimeInterval(60)
        let task = Task { [weak self] in await self?.restoreZeroSession(id) ?? () }
        zeroRestore = task
        await task.value
        zeroRestore = nil
    }

    private func restoreZeroSession(_ id: UUID) async {
        let attempt = generation
        do {
            let cookies = try await CommunityZeroSessionVault.cookies(for: id)
            guard mayRestoreZero(id, generation: attempt) else { return }
            if cookies.isEmpty {
                forgetZeroSession(id)
                zeroSessionNotice = "没有可恢复的 Zero 登录，请重新登录。"
                return
            }
            let candidate = Self.makeZeroSession(cookies)
            var adopted = false
            defer { if !adopted { candidate.invalidateAndCancel() } }
            var request = URLRequest(url: CommunityZeroLogin.home, cachePolicy: .reloadIgnoringLocalCacheData, timeoutInterval: 10)
            request.setValue(CommunityWorkRecovery.zeroUserAgent, forHTTPHeaderField: "User-Agent")
            let (bytes, response) = try await candidate.bytes(for: request)
            defer { bytes.task.cancel() }
            let limit = 4 * 1024 * 1024
            guard response.expectedContentLength <= Int64(limit) else { return }
            var data = Data()
            for try await byte in bytes {
                guard data.count < limit else { return }
                data.append(byte)
            }
            guard mayRestoreZero(id, generation: attempt) else { return }
            switch CommunityZeroLogin.verify(data, response: response) {
            case .signedIn:
                zeroSession = candidate
                adopted = true
                signedInSettingKey = CommunityZeroLogin.settingKey
                remembersZeroSession = true
                zeroSessionNotice = nil
            case .guest:
                forgetZeroSession(id)
                zeroSessionNotice = "Zero 登录已失效，请重新登录。"
            case .inconclusive:
                zeroSessionNotice = "暂时无法确认 Zero 登录，已保留记住的会话。"
            }
        } catch {
            if mayRestoreZero(id, generation: attempt) {
                zeroSessionNotice = "暂时无法恢复 Zero 登录，已保留记住的会话。"
            }
        }
    }

    private func mayRestoreZero(_ id: UUID, generation attempt: Int) -> Bool {
        !Task.isCancelled && generation == attempt && !isSigningIn && !isSignedIn && CommunityZeroSessionVault.rememberedID == id
    }

    private func saveZeroSession(_ cookies: [HTTPCookie]) async {
        let snapshot = CommunityZeroLogin.snapshot(from: cookies)
        guard !snapshot.isEmpty else {
            zeroSessionNotice = "登录成功，但网站未提供可保存的会话。"
            return
        }
        let attempt = generation
        do {
            let id = try await CommunityZeroSessionVault.stage(snapshot)
            guard generation == attempt, !Task.isCancelled, isSignedIn else {
                CommunityZeroSessionVault.delete(id)
                return
            }
            CommunityZeroSessionVault.use(id)
            remembersZeroSession = true
        } catch {
            if generation == attempt { zeroSessionNotice = "登录成功，但无法将会话存入钥匙串。" }
        }
    }

    func forgetZeroSession(_ id: UUID? = nil) {
        guard usesZeroSession else { return }
        CommunityZeroSessionVault.forget(ifMatching: id)
        remembersZeroSession = CommunityZeroSessionVault.rememberedID != nil
    }

    private static func makeZeroSession(_ cookies: [HTTPCookie]) -> URLSession {
        let config = URLSessionConfiguration.ephemeral
        config.urlCredentialStorage = nil
        config.urlCache = nil
        config.waitsForConnectivity = false
        for cookie in cookies { config.httpCookieStorage?.setCookie(cookie) }
        return URLSession(configuration: config, delegate: HTTPSLoginPolicy(urls: [CommunityZeroLogin.home], zeroOnly: true), delegateQueue: nil)
    }

    func signOut() {
        generation &+= 1
        pendingSignIn?.invalidateAndCancel()
        zeroRestore?.cancel()
        zeroSession?.invalidateAndCancel()
        zeroSession = nil
        zeroSessionNotice = nil
        forgetZeroSession()
        zaimanhuaDefaults?.clear()
        replaceSession(with: [])
        signedInSettingKey = nil
    }

    private func replaceSession(with cookies: [HTTPCookie]) {
        let config = Self.makeConfiguration(usesToken: zaimanhuaDefaults != nil)
        for cookie in cookies { config.httpCookieStorage?.setCookie(cookie) }
        let old = session
        session = URLSession(configuration: config)
        old.invalidateAndCancel()
    }

    private static func makeConfiguration(usesToken: Bool) -> URLSessionConfiguration {
        let config = URLSessionConfiguration.ephemeral
        config.urlCredentialStorage = nil
        if usesToken {
            config.urlCache = nil
            config.httpShouldSetCookies = false
            config.httpCookieStorage = nil
        }
        return config
    }

    enum SignInError: LocalizedError {
        case unavailable, noSecureHost, rejected, noSession

        var errorDescription: String? {
            switch self {
            case .unavailable: "此扩展暂时无法使用账号密码登录。"
            case .noSecureHost: "扩展没有声明可安全登录的 HTTPS 网站。"
            case .rejected: "网站未确认登录成功，请检查账号密码，或稍后重试。"
            case .noSession: "网站没有返回可供 App 使用的登录会话。"
            }
        }
    }
}

extension CommunityZaimanhuaDefaults: SourceDefaultsStore {}

private final class NoLoginRedirects: NSObject, URLSessionTaskDelegate, Sendable {
    static let shared = NoLoginRedirects()

    nonisolated func urlSession(
        _ session: URLSession,
        task: URLSessionTask,
        willPerformHTTPRedirection response: HTTPURLResponse,
        newRequest request: URLRequest,
        completionHandler: @escaping @Sendable (URLRequest?) -> Void
    ) {
        completionHandler(nil)
    }
}

private final class HTTPSLoginPolicy: NSObject, URLSessionTaskDelegate, Sendable {
    nonisolated let hosts: Set<String>
    nonisolated let zeroOnly: Bool

    init(urls: [URL], zeroOnly: Bool = false) {
        self.zeroOnly = zeroOnly
        hosts = Set(urls.compactMap { url in
            url.scheme?.lowercased() == "https" ? url.host?.lowercased() : nil
        })
    }

    nonisolated func permits(_ url: URL?) -> Bool {
        guard let url, url.scheme?.lowercased() == "https", let host = url.host?.lowercased(),
              url.user == nil, url.password == nil else { return false }
        return zeroOnly ? CommunityZeroLogin.permits(url) : hosts.contains(host)
    }

    nonisolated func urlSession(
        _ session: URLSession,
        task: URLSessionTask,
        willPerformHTTPRedirection response: HTTPURLResponse,
        newRequest request: URLRequest,
        completionHandler: @escaping @Sendable (URLRequest?) -> Void
    ) {
        completionHandler(permits(request.url) ? request : nil)
    }
}
