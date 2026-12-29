import AidokuMacRunner
import Foundation

nonisolated enum CommunityTokenLogin: String {
    case zaimanhua = "zh.zaimanhua"
    case copy = "zh.copymanga"
    case picacomic = "zh.picacomic"

    static let settingKey = "login"
    static let copyFavoritesListing = "f:fav"
    private static let copyHosts: Set<String> = [
        "www.copy5000.com", "www.copy4000.com", "www.copy3000.com", "copy3000.com", "www.2026copy.com", "2026copy.com",
        "www.2025copy.com", "2025copy.com", "www.copy20.com", "copy20.com"
    ]
    private static let collectList = "/api/v3/member/collect/comics"
    private static let collectWrite = "/api/v2/web/collect"
    private static let copyCollectHost = "api.copy4000.com"
    private static let zaimanhuaCheck = URL(string: "https://account-api.zaimanhua.com/v1/userInfo/get")!

    struct Saved: Codable, Sendable {
        let token: String
        let username: String
        let mirror: URL?
    }

    enum Verification { case accepted, expired, inconclusive }

    var name: String {
        switch self {
        case .copy: "拷贝漫画"
        case .zaimanhua: "再漫画"
        case .picacomic: "哔咔漫画"
        }
    }

    static func validToken(_ token: String) -> Bool {
        (1...4096).contains(token.utf8.count) && token.utf8.allSatisfy { (33...126).contains($0) && $0 != 44 && $0 != 59 }
    }

    static func copyMirror(_ address: String) -> URL? {
        guard let url = URL(string: address), let parts = secureParts(url), let host = parts.host?.lowercased(),
              copyHosts.contains(host), parts.query == nil, parts.path.isEmpty || parts.path == "/" else { return nil }
        return URL(string: "https://" + host)
    }

    private static func secureParts(_ url: URL?) -> URLComponents? {
        guard let url, let parts = URLComponents(url: url, resolvingAgainstBaseURL: false),
              parts.scheme?.lowercased() == "https", parts.user == nil, parts.password == nil, parts.fragment == nil,
              parts.port == nil || parts.port == 443 else { return nil }
        return parts
    }

    static func permitsCopySignIn(_ request: URLRequest, mirror: URL?) -> Bool {
        guard let mirror, let parts = secureParts(request.url), parts.host?.lowercased() == mirror.host,
              parts.percentEncodedPath == "/api/v1/login", parts.query == nil, request.httpMethod == "POST" else { return false }
        return request.value(forHTTPHeaderField: "Authorization") == nil && request.value(forHTTPHeaderField: "Cookie") == nil
    }

    static func permitsCopySession(_ request: URLRequest, token: String?, mirror: URL?) -> Bool {
        guard let token, let mirror, let parts = secureParts(request.url),
              request.value(forHTTPHeaderField: "Authorization") == "Token \(token)" else { return false }
        let host = parts.host?.lowercased()
        switch (request.httpMethod, parts.percentEncodedPath) {
        case ("GET", collectList):
            return host == mirror.host && request.value(forHTTPHeaderField: "Cookie") == nil
        case ("POST", collectWrite):
            // The extension declares this exact H5 API as a fallback only for its collection action.
            return (host == copyCollectHost || host == mirror.host) && parts.query == nil
                && request.value(forHTTPHeaderField: "Cookie") == "token=\(token)"
        default:
            return false
        }
    }

    func probe(for saved: Saved) -> URLRequest? {
        guard Self.validToken(saved.token), !saved.username.isEmpty, saved.username.utf8.count <= 512 else { return nil }
        switch self {
        case .zaimanhua:
            guard saved.mirror == nil else { return nil }
            var request = URLRequest(url: Self.zaimanhuaCheck, cachePolicy: .reloadIgnoringLocalCacheData, timeoutInterval: 10)
            request.setValue("Bearer \(saved.token)", forHTTPHeaderField: "Authorization")
            request.setValue("h5", forHTTPHeaderField: "Platform")
            return request
        case .copy:
            guard let address = saved.mirror?.absoluteString, let mirror = Self.copyMirror(address),
                  let url = URL(string: Self.collectList + "?limit=1&offset=0&ordering=-datetime_created", relativeTo: mirror)?.absoluteURL else {
                return nil
            }
            var request = URLRequest(url: url, cachePolicy: .reloadIgnoringLocalCacheData, timeoutInterval: 10)
            request.setValue("Token \(saved.token)", forHTTPHeaderField: "Authorization")
            request.setValue("application/json", forHTTPHeaderField: "Accept")
            return request
        case .picacomic:
            guard saved.mirror == nil else { return nil }
            return CommunityPicacomicLogin.profileProbeRequest(token: saved.token)
        }
    }

    func verify(_ data: Data, response: URLResponse, expected: URL) -> Verification {
        guard let http = response as? HTTPURLResponse, http.url == expected else { return .inconclusive }
        if http.statusCode == 401 { return .expired }
        guard http.statusCode == 200, data.count <= 128 * 1024, let json = (try? JSONSerialization.jsonObject(with: data)) as? [String: Any] else { return .inconclusive }
        switch self {
        case .zaimanhua:
            if json["errno"] as? Int == 99 { return .expired }
            if let payload = json["data"] as? [String: Any],
               let user = payload["userInfo"] as? [String: Any], user["nickname"] is String,
               (json["errno"] as? Int ?? 0) == 0 { return .accepted }
        case .copy:
            if json["code"] as? Int == 401 { return .expired }
            if let result = json["results"] as? [String: Any], result["list"] is [Any],
               (json["code"] as? Int ?? 200) == 200 { return .accepted }
        case .picacomic:
            if json["code"] as? Int == 401 { return .expired }
            if let payload = json["data"] as? [String: Any], payload["user"] is [String: Any],
               (json["code"] as? Int ?? 200) == 200 { return .accepted }
        }
        return .inconclusive
    }
}

/// Copy uses the selected mirror and normal app settings, but never shares token/password keys with UserDefaults.
nonisolated final class CommunityCopyDefaults: SourceDefaultsStore, @unchecked Sendable {
    private static let ordinaryBooleans = ["favButtons.inDetail", "commentButtons.inDetail"]
    private static let ordinaryStrings = ["image.quality", "image.format"]
    private let live: Bool
    private let lock = NSLock()
    private var values: [String: Any] = [:]
    private let stagedMirror: URL?
    private var declaredMirrors: [URL] = []

    init(live: Bool = false, mirror: URL? = nil) {
        self.live = live
        stagedMirror = mirror
    }

    func configure(urls: [URL]) {
        guard live else { return }
        let supported = urls.compactMap { CommunityTokenLogin.copyMirror($0.absoluteString) }
        lock.withLock { declaredMirrors = supported }
    }

    var mirror: URL? {
        guard live else { return stagedMirror }
        let declared = lock.withLock { declaredMirrors }
        if let value = UserDefaults.standard.string(forKey: "zh.copymanga.url"),
           let mirror = CommunityTokenLogin.copyMirror(value), declared.contains(mirror) { return mirror }
        return declared.first
    }

    func object(forKey key: String) -> Any? {
        if key == "url" { return mirror?.absoluteString }
        if live, Self.ordinaryBooleans.contains(key) { return UserDefaults.standard.object(forKey: "zh.copymanga.\(key)") as? Bool }
        if live, Self.ordinaryStrings.contains(key) { return UserDefaults.standard.string(forKey: "zh.copymanga.\(key)") }
        return lock.withLock { values[key] }
    }

    func setValue(_ value: Any?, forKey key: String) {
        if !live, key == "auth.token", let token = value as? String, CommunityTokenLogin.validToken(token) {
            lock.withLock { values[key] = token }
        } else if key == "favStateMap", let state = value as? String, state.utf8.count <= 512 * 1024 {
            lock.withLock { values[key] = state }
        }
        // The app owns the account name and live token; there is no login.password fallback.
    }

    static func removeLegacyAuthentication() {
        for key in ["auth.token", "auth.justLoggedIn", "login.username", "login.password", "favStateMap"] {
            UserDefaults.standard.removeObject(forKey: "zh.copymanga.\(key)")
        }
    }

    var token: String? { object(forKey: "auth.token") as? String }

    func adopt(token: String, username: String) {
        lock.withLock { values = ["auth.token": token, "login.username": username] }
    }

    func clear() { lock.withLock { values.removeAll() } }
}

@MainActor
struct CommunityTokenVault {
    let kind: CommunityTokenLogin
    private let keychain: LocalKeychainStore
    private let key: String
    private let disabled: Bool

    init(_ kind: CommunityTokenLogin) {
        self.kind = kind
        let bundle = CommunityAppIdentity.bundleIdentifier
        key = "community.rememberedToken.\(kind.rawValue)"
        keychain = LocalKeychainStore(
            service: bundle + ".source.\(kind.rawValue).session",
            label: "\(CommunityAppIdentity.displayName) · \(kind.name)"
        )
#if os(macOS) && DEBUG
        disabled = CommunityShelfFixture.isActive
#else
        disabled = false
#endif
    }

    var id: UUID? {
        guard !disabled else { return nil }
        return UserDefaults.standard.string(forKey: key).flatMap(UUID.init(uuidString:))
    }

    func load(_ id: UUID) async throws -> CommunityTokenLogin.Saved? {
        guard !disabled, self.id == id, let encoded = try await keychain.value(for: id), encoded.utf8.count <= 16 * 1024,
              let data = Data(base64Encoded: encoded) else { return nil }
        return try JSONDecoder().decode(CommunityTokenLogin.Saved.self, from: data)
    }

    func stage(_ session: CommunityTokenLogin.Saved) async throws -> UUID {
        guard !disabled else { throw LocalKeychainStore.Failure.unavailable }
        let id = UUID()
        let data = try JSONEncoder().encode(session)
        try await keychain.save(data.base64EncodedString(), for: id)
        return id
    }

    func use(_ saved: UUID) {
        guard !disabled else { return }
        let previous = id
        UserDefaults.standard.set(saved.uuidString, forKey: key)
        if let previous, previous != saved { discard(previous) }
    }

    func forget(expected: UUID? = nil) {
        guard let id, expected == nil || expected == id else { return }
        UserDefaults.standard.removeObject(forKey: key)
        discard(id)
    }

    func discard(_ id: UUID) { if !disabled { Task { try? await keychain.forget(id) } } }
}
