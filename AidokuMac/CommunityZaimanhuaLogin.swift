import Foundation
#if canImport(FoundationNetworking)
import FoundationNetworking
#endif

nonisolated enum CommunityZaimanhuaLogin {
    static let sourceID = "zh.zaimanhua"
    static let tokenKey = "auth_token"
    static let usernameKey = "login.username"
    static let profileKey = "profile"

    private static let accountHost = "account-api.zaimanhua.com"
    private static let contentHost = "v4api.zaimanhua.com"

    static func permitsSignIn(_ request: URLRequest, token: String?) -> Bool {
        guard let url = secureOrigin(request), url.host?.lowercased() == accountHost, url.query == nil else { return false }
        switch (request.httpMethod, url.percentEncodedPath) {
        case ("POST", "/v1/login/passwd"):
            return request.value(forHTTPHeaderField: "Authorization") == nil
        case ("GET", "/v1/userInfo/get"):
            return authenticates(request, token: token)
        default:
            return false
        }
    }

    static func permitsSessionRequest(_ request: URLRequest, token: String?) -> Bool {
        guard let host = secureOrigin(request)?.host?.lowercased(), host == accountHost || host == contentHost else { return false }
        return authenticates(request, token: token)
    }

    static func isExpired(status: Int, data: Data) -> Bool {
        struct APIError: Decodable { let errno: Int }
        if status == 401 { return true }
        guard status == 200, data.count <= 16 * 1024 else { return false }
        return (try? JSONDecoder().decode(APIError.self, from: data))?.errno == 99
    }

    private static func secureOrigin(_ request: URLRequest) -> URLComponents? {
        guard let url = request.url, let parts = URLComponents(url: url, resolvingAgainstBaseURL: false),
              parts.scheme?.lowercased() == "https", parts.user == nil, parts.password == nil, parts.fragment == nil,
              parts.port == nil || parts.port == 443 else { return nil }
        return parts
    }

    private static func authenticates(_ request: URLRequest, token: String?) -> Bool {
        guard let token else { return false }
        return request.value(forHTTPHeaderField: "Authorization") == "Bearer \(token)"
    }
}

/// The sign-in interpreter writes here first. A live store adopts only the successful session.
nonisolated final class CommunityZaimanhuaDefaults: @unchecked Sendable {
    private static let preferenceKeys: Set<String> = ["chapterComments", "autoCheckin"]
    private let preferences: UserDefaults?
    private let lock = NSLock()
    private var values: [String: Any] = [:]

    /// A staged store cannot see or edit the live session or any on-disk settings.
    init(preferences: UserDefaults? = nil) { self.preferences = preferences }

    func object(forKey key: String) -> Any? {
        if let preferences, Self.preferenceKeys.contains(key) {
            return preferences.object(forKey: "\(CommunityZaimanhuaLogin.sourceID).\(key)") as? Bool
        }
        return lock.withLock { values[key] }
    }

    func setValue(_ value: Any?, forKey key: String) {
        if let preferences, Self.preferenceKeys.contains(key) {
            if let value, !(value is Bool) { return }
            preferences.set(value, forKey: "\(CommunityZaimanhuaLogin.sourceID).\(key)")
        } else if preferences == nil, key != "login.password" {
            lock.withLock { values[key] = value }
        } else if preferences != nil, key == CommunityZaimanhuaLogin.profileKey {
            // A stale interpreter cannot repopulate the account after sign-out.
            lock.withLock {
                if values[CommunityZaimanhuaLogin.tokenKey] != nil { values[key] = value as? Data }
            }
        }
    }

    var token: String? {
        guard let token = object(forKey: CommunityZaimanhuaLogin.tokenKey) as? String,
              !token.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty,
              token.rangeOfCharacter(from: .whitespacesAndNewlines) == nil else { return nil }
        return token
    }

    func adopt(_ stage: CommunityZaimanhuaDefaults, username: String) -> Bool {
        guard let token = stage.token else { return false }
        adopt(token: token, username: username, profile: stage.object(forKey: CommunityZaimanhuaLogin.profileKey) as? Data)
        return true
    }

    func adopt(token: String, username: String, profile: Data? = nil) {
        lock.withLock {
            values = [CommunityZaimanhuaLogin.tokenKey: token, CommunityZaimanhuaLogin.usernameKey: username]
            values[CommunityZaimanhuaLogin.profileKey] = profile
        }
    }

    func clear() { lock.withLock { values.removeAll() } }
}
