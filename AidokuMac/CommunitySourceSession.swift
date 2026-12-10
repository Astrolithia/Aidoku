import AidokuMacRunner
import Combine
import Foundation

@MainActor
final class CommunitySourceSession: ObservableObject {
    @Published private(set) var signedInSettingKey: String?
    @Published private(set) var isSigningIn = false
    var isSignedIn: Bool { signedInSettingKey != nil }

    private static var sessions: [String: CommunitySourceSession] = [:]
    private let zaimanhuaDefaults: CommunityZaimanhuaDefaults?
    private var session: URLSession
    private var pendingSignIn: URLSession?
    private var generation = 0

    private init(sourceID: String) {
        let usesToken = sourceID == CommunityZaimanhuaLogin.sourceID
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
        sessions.removeValue(forKey: id)?.signOut()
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
        password: String
    ) async throws {
        guard !isSigningIn, source.features.handlesBasicLogin,
              case .login(let login) = setting.value, login.method == .basic,
              let folder = source.url else { throw SignInError.unavailable }

        let stage = zaimanhuaDefaults.map { _ in CommunityZaimanhuaDefaults() }
        let websitePolicy = HTTPSLoginPolicy(urls: source.urls)
        guard stage != nil || !websitePolicy.hosts.isEmpty else { throw SignInError.noSecureHost }
        let config = Self.makeConfiguration(usesToken: stage != nil)
        let cookies = config.httpCookieStorage
        let delegate: any URLSessionTaskDelegate = stage != nil ? NoLoginRedirects.shared : websitePolicy
        let authSession = URLSession(configuration: config, delegate: delegate, delegateQueue: nil)
        let attempt = generation
        pendingSignIn = authSession
        isSigningIn = true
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
            guard !received.isEmpty else { throw SignInError.noSession }
            replaceSession(with: received)
        }
        generation &+= 1
        signedInSettingKey = setting.key
    }

    func signOut() {
        generation &+= 1
        pendingSignIn?.invalidateAndCancel()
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

    init(urls: [URL]) {
        hosts = Set(urls.compactMap { url in
            url.scheme?.lowercased() == "https" ? url.host?.lowercased() : nil
        })
    }

    nonisolated func permits(_ url: URL?) -> Bool {
        guard let url, url.scheme?.lowercased() == "https", let host = url.host?.lowercased(),
              url.user == nil, url.password == nil else { return false }
        return hosts.contains(host)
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
