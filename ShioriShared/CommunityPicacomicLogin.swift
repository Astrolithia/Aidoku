import AidokuMacRunner
import CryptoKit
import Foundation

/// Authentication policy, signed session probe, and isolated defaults storage for `zh.picacomic` ("嗶咔漫畫").
///
/// Upstream `zh.picacomic` declares `manhuabika.com` / `manhuapica.com` in `source.json`, while its
/// authenticated API lives at `https://picaapi.picacomic.com`. During `handle_basic_login`, the Wasm
/// plugin writes `username` and `password` via `defaults.set`, posts JSON credentials to `/auth/sign-in`
/// (with an empty `Authorization: ""` header), and stores the returned JWT under `token`.
nonisolated enum CommunityPicacomicLogin {
    static let sourceID = "zh.picacomic"
    static let tokenKey = "token"
    static let usernameKey = "username"
    static let passwordKey = "password"

    private static let apiHost = "picaapi.picacomic.com"
    private static let apiKey = "C69BAF41DA5ABD1FFEDC6D2FEA56B"
    private static let hmacSecret = Data(#"~d}$Q7$eIni=V)9\RK/P.RM4;9[7|@/CA}b~OW!3?EV`:<>M7pddUBL5n|0/*Cn"#.utf8)

    static func permitsSignIn(_ request: URLRequest) -> Bool {
        guard let parts = secureOrigin(request),
              parts.host?.lowercased() == apiHost,
              parts.query == nil,
              request.httpMethod == "POST",
              parts.percentEncodedPath == "/auth/sign-in" else {
            return false
        }
        let auth = request.value(forHTTPHeaderField: "Authorization") ?? ""
        return auth.isEmpty && request.value(forHTTPHeaderField: "Cookie") == nil
    }

    static func permitsSessionRequest(_ request: URLRequest, token: String?) -> Bool {
        guard let token, !token.isEmpty,
              let parts = secureOrigin(request),
              parts.host?.lowercased() == apiHost else {
            return false
        }
        return request.value(forHTTPHeaderField: "Authorization") == token
            && request.value(forHTTPHeaderField: "Cookie") == nil
    }

    static func isExpired(status: Int, data: Data) -> Bool {
        if status == 401 { return true }
        guard data.count <= 16 * 1024,
              let json = (try? JSONSerialization.jsonObject(with: data)) as? [String: Any] else {
            return false
        }
        return json["code"] as? Int == 401
    }

    static func profileProbeRequest(token: String) -> URLRequest? {
        guard CommunityTokenLogin.validToken(token),
              let url = URL(string: "https://\(apiHost)/users/profile") else {
            return nil
        }
        let time = String(Int(Date.now.timeIntervalSince1970))
        let nonceDigest = Insecure.MD5.hash(data: Data(time.utf8))
        let nonce = nonceDigest.map { String(format: "%02x", $0) }.joined()
        let rawToSign = ("users/profile" + time + nonce + "GET" + apiKey).lowercased()
        let mac = HMAC<SHA256>.authenticationCode(
            for: Data(rawToSign.utf8),
            using: SymmetricKey(data: hmacSecret)
        )
        let signature = mac.map { String(format: "%02x", $0) }.joined()

        var request = URLRequest(url: url, cachePolicy: .reloadIgnoringLocalCacheData, timeoutInterval: 12)
        request.httpMethod = "GET"
        request.setValue(apiKey, forHTTPHeaderField: "api-key")
        request.setValue("45", forHTTPHeaderField: "app-build-version")
        request.setValue("3", forHTTPHeaderField: "app-channel")
        request.setValue("android", forHTTPHeaderField: "app-platform")
        request.setValue("defaultUuid", forHTTPHeaderField: "app-uuid")
        request.setValue("2.2.1.3.3.4", forHTTPHeaderField: "app-version")
        request.setValue("original", forHTTPHeaderField: "image-quality")
        request.setValue(time, forHTTPHeaderField: "time")
        request.setValue(nonce, forHTTPHeaderField: "nonce")
        request.setValue(signature, forHTTPHeaderField: "signature")
        request.setValue("application/vnd.picacomic.com.v1+json", forHTTPHeaderField: "Accept")
        request.setValue(token, forHTTPHeaderField: "Authorization")
        request.setValue("application/json; charset=UTF-8", forHTTPHeaderField: "Content-Type")
        request.setValue("okhttp/3.8.1", forHTTPHeaderField: "User-Agent")
        return request
    }

    private static func secureOrigin(_ request: URLRequest) -> URLComponents? {
        guard let url = request.url,
              let parts = URLComponents(url: url, resolvingAgainstBaseURL: false),
              parts.scheme?.lowercased() == "https",
              parts.user == nil,
              parts.password == nil,
              parts.fragment == nil,
              parts.port == nil || parts.port == 443 else {
            return nil
        }
        return parts
    }
}

/// Isolates Picacomic's JWT token in memory while delegating ordinary preferences to `UserDefaults`.
/// During staged `signIn`, `username` and `password` exist only in transient RAM so the Wasm plugin's
/// `net::login()` can read them back, and are wiped immediately when `signIn` completes.
nonisolated final class CommunityPicacomicDefaults: SourceDefaultsStore, @unchecked Sendable {
    private static let ordinaryBooleans: Set<String> = ["isListView"]
    private static let ordinaryStrings: Set<String> = ["appChannel", "imageQuality"]
    private static let ordinaryStringArrays: Set<String> = ["blockGenres"]

    private let live: Bool
    private let preferences: UserDefaults?
    private let lock = NSLock()
    private var values: [String: Any] = [:]

    init(live: Bool, preferences: UserDefaults? = .standard) {
        self.live = live
        self.preferences = preferences
    }

    func object(forKey key: String) -> Any? {
        if let preferences {
            let namespaced = "\(CommunityPicacomicLogin.sourceID).\(key)"
            if Self.ordinaryBooleans.contains(key) {
                return preferences.object(forKey: namespaced) as? Bool
            }
            if Self.ordinaryStrings.contains(key) {
                return preferences.string(forKey: namespaced)
            }
            if Self.ordinaryStringArrays.contains(key) {
                return preferences.stringArray(forKey: namespaced)
            }
        }
        return lock.withLock { values[key] }
    }

    func setValue(_ value: Any?, forKey key: String) {
        if live, let preferences {
            let namespaced = "\(CommunityPicacomicLogin.sourceID).\(key)"
            if Self.ordinaryBooleans.contains(key) {
                if let value, !(value is Bool) { return }
                preferences.set(value, forKey: namespaced)
                return
            }
            if Self.ordinaryStrings.contains(key) {
                if let value, !(value is String) { return }
                preferences.set(value, forKey: namespaced)
                return
            }
            if Self.ordinaryStringArrays.contains(key) {
                if let value, !(value is [String]) { return }
                preferences.set(value, forKey: namespaced)
                return
            }
        }
        guard !live else {
            // In live mode, token updates only occur via explicit session adoption, never password writes.
            return
        }
        if key == CommunityPicacomicLogin.tokenKey,
           let token = value as? String,
           CommunityTokenLogin.validToken(token) {
            lock.withLock { values[key] = token }
        } else if key == CommunityPicacomicLogin.usernameKey || key == CommunityPicacomicLogin.passwordKey,
                  let text = value as? String {
            lock.withLock { values[key] = text }
        }
    }

    var token: String? {
        guard let raw = lock.withLock({ values[CommunityPicacomicLogin.tokenKey] as? String }),
              CommunityTokenLogin.validToken(raw) else {
            return nil
        }
        return raw
    }

    func adopt(_ stage: CommunityPicacomicDefaults, username: String) -> Bool {
        guard let stagedToken = stage.token else { return false }
        adopt(token: stagedToken, username: username)
        return true
    }

    func adopt(token: String, username: String) {
        lock.withLock {
            values = [
                CommunityPicacomicLogin.tokenKey: token,
                CommunityPicacomicLogin.usernameKey: username
            ]
        }
    }

    func clear() {
        lock.withLock { values.removeAll() }
    }

    static func removeLegacyAuthentication(in defaults: UserDefaults = .standard) {
        for key in [CommunityPicacomicLogin.tokenKey, CommunityPicacomicLogin.usernameKey, CommunityPicacomicLogin.passwordKey] {
            defaults.removeObject(forKey: "\(CommunityPicacomicLogin.sourceID).\(key)")
        }
    }
}
