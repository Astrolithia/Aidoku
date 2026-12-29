import AidokuMacRunner
import Foundation

/// Authentication policy, Keychain cookie vault, and defaults bridge for `zh.noyacg` ("NoyAcg").
///
/// Upstream `zh.noyacg` declares `https://noymanga.com` in `source.json`, while routing all API and
/// login calls to `https://api.<server>` (`noymanga.com`, `noyteam.online`, or `noy.asia`) and checking
/// `defaults.get("login.username")` to determine login state (`auth::is_logged_in()`).
nonisolated enum CommunityNoyAcgLogin {
    static let sourceID = "zh.noyacg"
    static let settingKey = "login"
    static let usernameKey = "login.username"
    static let passwordKey = "login.password"
    static let defaultDomain = "noymanga.com"
    static let allowedDomains: Set<String> = ["noymanga.com", "noyteam.online", "noy.asia"]

    struct SavedCookie: Codable, Equatable, Sendable {
        let name: String
        let value: String
        let domain: String
        let path: String
        let expires: Date?
    }

    struct SavedSession: Codable, Equatable, Sendable {
        let username: String
        let serverDomain: String
        let cookies: [SavedCookie]
    }

    enum Verification {
        case signedIn
        case guest
        case inconclusive
    }

    static func activeDomain(in defaults: UserDefaults = .standard) -> String {
        if let configured = defaults.string(forKey: "\(sourceID).server")?.lowercased(),
           allowedDomains.contains(configured) {
            return configured
        }
        return defaultDomain
    }

    static func apiHost(for domain: String) -> String {
        "api.\(domain.lowercased())"
    }

    static func permitsAPI(_ url: URL?, domain: String) -> Bool {
        let normalizedDomain = domain.lowercased()
        guard allowedDomains.contains(normalizedDomain),
              let url,
              let parts = URLComponents(url: url, resolvingAgainstBaseURL: false),
              parts.scheme?.lowercased() == "https",
              parts.host?.lowercased() == apiHost(for: normalizedDomain),
              parts.user == nil,
              parts.password == nil,
              parts.fragment == nil,
              parts.port == nil || parts.port == 443 else {
            return false
        }
        return true
    }

    static func permitsSignIn(_ request: URLRequest, domain: String) -> Bool {
        guard permitsAPI(request.url, domain: domain),
              let url = request.url,
              url.query == nil,
              request.httpMethod == "POST",
              url.path == "/api/login" else {
            return false
        }
        return request.value(forHTTPHeaderField: "Authorization") == nil
    }

    static func isCookieForDomain(_ cookie: HTTPCookie, domain: String) -> Bool {
        let normalized = domain.lowercased()
        guard allowedDomains.contains(normalized) else { return false }
        let cookieDomain = cookie.domain.lowercased().trimmingCharacters(in: CharacterSet(charactersIn: "."))
        guard cookieDomain == normalized || cookieDomain == apiHost(for: normalized) else { return false }
        return cookie.path.hasPrefix("/") && (cookie.expiresDate.map { $0 > .now } ?? true)
    }

    static func isExpiredPayload(_ data: Data) -> Bool {
        guard data.count <= 256 else { return false }
        let trimmed = String(decoding: data, as: UTF8.self).trimmingCharacters(in: .whitespacesAndNewlines)
        return trimmed == #"{"status":"login"}"#
    }

    static func snapshot(from cookies: [HTTPCookie], domain: String, now: Date = .now) -> [SavedCookie] {
        let normalized = domain.lowercased()
        return Array(
            cookies.filter { isCookieForDomain($0, domain: normalized) }
                .compactMap { cookie -> SavedCookie? in
                    guard (1...120).contains(cookie.name.utf8.count),
                          (1...4096).contains(cookie.value.utf8.count),
                          cookie.value.utf8.allSatisfy({ (33...126).contains($0) && $0 != 59 }),
                          cookie.path.hasPrefix("/"),
                          cookie.path.utf8.count <= 512 else {
                        return nil
                    }
                    if let exp = cookie.expiresDate, exp <= now { return nil }
                    let targetDomain = cookie.domain.lowercased().trimmingCharacters(in: CharacterSet(charactersIn: "."))
                    return SavedCookie(
                        name: cookie.name,
                        value: cookie.value,
                        domain: targetDomain.isEmpty ? apiHost(for: normalized) : targetDomain,
                        path: cookie.path,
                        expires: cookie.expiresDate
                    )
                }
                .prefix(16)
        )
    }

    static func restore(_ records: [SavedCookie], domain: String, now: Date = .now) -> [HTTPCookie] {
        let normalized = domain.lowercased()
        guard allowedDomains.contains(normalized) else { return [] }
        return records.compactMap { record in
            if let exp = record.expires, exp <= now { return nil }
            let cleanDomain = record.domain.lowercased().trimmingCharacters(in: CharacterSet(charactersIn: "."))
            guard cleanDomain == normalized || cleanDomain == apiHost(for: normalized) else { return nil }
            var props: [HTTPCookiePropertyKey: Any] = [
                .name: record.name,
                .value: record.value,
                .domain: cleanDomain == normalized ? ".\(normalized)" : cleanDomain,
                .path: record.path,
                .secure: "TRUE"
            ]
            if let exp = record.expires {
                props[.expires] = exp
            } else {
                // Keep session cookies valid across restarts for up to 30 days until server expiry.
                props[.expires] = now.addingTimeInterval(30 * 24 * 3600)
            }
            return HTTPCookie(properties: props)
        }
    }

    static func probeRequest(domain: String) -> URLRequest? {
        let normalized = domain.lowercased()
        guard allowedDomains.contains(normalized),
              let url = URL(string: "https://\(apiHost(for: normalized))/api/v4/favorites/get") else {
            return nil
        }
        var request = URLRequest(url: url, cachePolicy: .reloadIgnoringLocalCacheData, timeoutInterval: 10)
        request.httpMethod = "POST"
        request.setValue("NoyAcg/3.0", forHTTPHeaderField: "User-Agent")
        request.setValue("application/x-www-form-urlencoded", forHTTPHeaderField: "Content-Type")
        request.setValue("false", forHTTPHeaderField: "allow-adult")
        request.httpBody = Data("page=1".utf8)
        return request
    }

    static func verifyProbe(_ data: Data, response: URLResponse, domain: String) -> Verification {
        guard let http = response as? HTTPURLResponse,
              permitsAPI(http.url, domain: domain) else {
            return .inconclusive
        }
        if http.statusCode == 401 || http.statusCode == 403 || isExpiredPayload(data) {
            return .guest
        }
        guard http.statusCode == 200,
              data.count <= 256 * 1024,
              let json = (try? JSONSerialization.jsonObject(with: data)) as? [String: Any] else {
            return .inconclusive
        }
        if json["status"] as? String == "login" { return .guest }
        if json["info"] != nil || json["len"] != nil || json["status"] as? String == "ok" {
            return .signedIn
        }
        return .inconclusive
    }
}

/// Keeps `login.username` in memory for `zh.noyacg`'s `auth::is_logged_in()` check while routing
/// ordinary preferences (`server`, `auto_signin`, `adult_mode`, `blocked_tags`) to `UserDefaults`.
nonisolated final class CommunityNoyAcgDefaults: SourceDefaultsStore, @unchecked Sendable {
    private static let ordinaryBooleans: Set<String> = ["auto_signin"]
    private static let ordinaryStrings: Set<String> = ["server", "lastSigninDay"]
    private static let ordinaryStringArrays: Set<String> = ["adult_mode", "blocked_tags"]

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
            let namespaced = "\(CommunityNoyAcgLogin.sourceID).\(key)"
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
        if let preferences {
            let namespaced = "\(CommunityNoyAcgLogin.sourceID).\(key)"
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
        // Never persist login.password to disk or accept external credential writes in live mode.
    }

    func adopt(username: String) {
        lock.withLock {
            values = [CommunityNoyAcgLogin.usernameKey: username]
        }
    }

    func clear() {
        lock.withLock { values.removeAll() }
    }

    static func removeLegacyAuthentication(in defaults: UserDefaults = .standard) {
        for key in [CommunityNoyAcgLogin.usernameKey, CommunityNoyAcgLogin.passwordKey] {
            defaults.removeObject(forKey: "\(CommunityNoyAcgLogin.sourceID).\(key)")
        }
    }
}

@MainActor
enum CommunityNoyAcgSessionVault {
    private static let idKey = "community.noyacg.rememberedSessionID"
    private static let vault: LocalKeychainStore = {
        let bundle = CommunityAppIdentity.bundleIdentifier
        return LocalKeychainStore(
            service: bundle + ".source.noyacg.session",
            label: "\(CommunityAppIdentity.displayName) · NoyAcg"
        )
    }()

    private static var canUseVault: Bool {
#if os(macOS) && DEBUG
        if CommunityShelfFixture.isActive { return false }
#endif
        return true
    }

    static var rememberedID: UUID? {
        guard canUseVault else { return nil }
        return UserDefaults.standard.string(forKey: idKey).flatMap(UUID.init(uuidString:))
    }

    static func load(for id: UUID) async throws -> CommunityNoyAcgLogin.SavedSession? {
        guard rememberedID == id,
              let value = try await vault.value(for: id),
              value.utf8.count <= 128 * 1024,
              let data = Data(base64Encoded: value) else {
            return nil
        }
        return try JSONDecoder().decode(CommunityNoyAcgLogin.SavedSession.self, from: data)
    }

    static func stage(_ session: CommunityNoyAcgLogin.SavedSession) async throws -> UUID {
        guard canUseVault else { throw LocalKeychainStore.Failure.unavailable }
        let data = try JSONEncoder().encode(session)
        let id = UUID()
        try await vault.save(data.base64EncodedString(), for: id)
        return id
    }

    static func use(_ id: UUID) {
        guard canUseVault else { return }
        let previous = rememberedID
        UserDefaults.standard.set(id.uuidString, forKey: idKey)
        if let previous, previous != id { delete(previous) }
    }

    static func forget(ifMatching expected: UUID? = nil) {
        guard let id = rememberedID, expected == nil || expected == id else { return }
        UserDefaults.standard.removeObject(forKey: idKey)
        delete(id)
    }

    static func delete(_ id: UUID) {
        Task { try? await vault.forget(id) }
    }
}
