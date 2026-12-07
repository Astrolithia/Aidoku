import AidokuRunner
import Combine
import Foundation

@MainActor
final class CommunitySourceSession: ObservableObject {
    @Published private(set) var isSignedIn = false
    @Published private(set) var isSigningIn = false

    private static var sessions: [String: CommunitySourceSession] = [:]
    private var session = URLSession(configuration: CommunitySourceSession.makeConfiguration())
    private var generation = 0

    static func forSource(_ id: String) -> CommunitySourceSession {
        if let existing = sessions[id] { return existing }
        let session = CommunitySourceSession()
        sessions[id] = session
        return session
    }

    static func discard(_ id: String) {
        sessions.removeValue(forKey: id)?.signOut()
    }

    var interpreterConfiguration: AidokuRunner.InterpreterConfiguration {
        .init(printHandler: { _ in }, requestHandler: { [self] request in
            try await data(for: request)
        })
    }

    func data(for request: URLRequest) async throws -> (Data, URLResponse) {
        try await session.data(for: request)
    }

    func signIn(
        source: AidokuRunner.Source,
        setting: AidokuRunner.Setting,
        username: String,
        password: String
    ) async throws {
        guard !isSigningIn, source.features.handlesBasicLogin,
              case .login(let login) = setting.value, login.method == .basic,
              let folder = source.url else { throw SignInError.unavailable }

        let policy = HTTPSLoginPolicy(urls: source.urls)
        guard !policy.hosts.isEmpty else { throw SignInError.noSecureHost }
        let config = Self.makeConfiguration()
        guard let cookies = config.httpCookieStorage else { throw SignInError.noSession }
        let authSession = URLSession(configuration: config, delegate: policy, delegateQueue: nil)
        let attempt = generation
        isSigningIn = true
        defer {
            authSession.invalidateAndCancel()
            isSigningIn = false
        }

        // Use a fresh runtime and cookie jar so a failed attempt does not replace
        // the working session or give unrelated source requests the login cookies.
        let authSource = try await AidokuRunner.Source(
            url: folder,
            interpreterConfig: .init(printHandler: { _ in }, requestHandler: { request in
                guard policy.permits(request.url) else { throw URLError(.unsupportedURL) }
                return try await authSession.data(for: request)
            })
        )
        guard authSource.key == source.key, authSource.features.handlesBasicLogin else {
            throw SignInError.unavailable
        }
        let accepted = try await authSource.handleBasicLogin(key: setting.key, username: username, password: password)
        try Task.checkCancellation()
        guard generation == attempt else { throw CancellationError() }
        guard accepted else { throw SignInError.rejected }
        let received = cookies.cookies ?? []
        guard !received.isEmpty else { throw SignInError.noSession }

        replaceSession(with: received)
        isSignedIn = true
    }

    func signOut() {
        generation &+= 1
        replaceSession(with: [])
        isSignedIn = false
    }

    private func replaceSession(with cookies: [HTTPCookie]) {
        let config = Self.makeConfiguration()
        for cookie in cookies { config.httpCookieStorage?.setCookie(cookie) }
        let old = session
        session = URLSession(configuration: config)
        old.invalidateAndCancel()
    }

    private static func makeConfiguration() -> URLSessionConfiguration {
        // Ephemeral configurations have a private in-memory cookie store.
        let config = URLSessionConfiguration.ephemeral
        config.urlCredentialStorage = nil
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
