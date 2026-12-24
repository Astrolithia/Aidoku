import Foundation

/// Zero's Discuz account session is confined to its exact HTTPS website, not the image CDN.
nonisolated enum CommunityZeroLogin {
    static let sourceID = "zh.zerobyw"
    static let settingKey = "login"
    static let host = "www.zerobyw33.com"
    static let home = URL(string: "https://www.zerobyw33.com/pc/pc/")!

    struct SavedCookie: Codable {
        let name: String
        let value: String
        let path: String
        let expires: Date
    }

    enum Verification { case signedIn, guest, inconclusive }

    static func permits(_ url: URL?) -> Bool {
        guard let url, let parts = URLComponents(url: url, resolvingAgainstBaseURL: false) else { return false }
        return parts.scheme?.lowercased() == "https" && parts.host?.lowercased() == host
            && (parts.port == nil || parts.port == 443) && parts.user == nil && parts.password == nil
    }

    static func isCookieForWebsite(_ cookie: HTTPCookie) -> Bool {
        let domain = cookie.domain.lowercased()
        return [host, "." + host, "zerobyw33.com", ".zerobyw33.com"].contains(domain)
    }

    static func snapshot(from cookies: [HTTPCookie], now: Date = .now) -> [SavedCookie] {
        candidates(cookies.compactMap { cookie in
            guard isCookieForWebsite(cookie), !cookie.isSessionOnly, let expires = cookie.expiresDate else { return nil }
            return .init(name: cookie.name, value: cookie.value, path: cookie.path, expires: expires)
        }, now: now)
    }

    static func restore(_ records: [SavedCookie], now: Date = .now) -> [HTTPCookie] {
        candidates(records, now: now).compactMap { cookie in
            HTTPCookie(properties: [.name: cookie.name, .value: cookie.value, .path: cookie.path,
                                    .domain: host, .expires: cookie.expires, .secure: "TRUE"])
        }
    }

    private static func candidates(_ records: [SavedCookie], now: Date) -> [SavedCookie] {
        let valid = records.filter { cookie in
            cookie.expires > now && (1...120).contains(cookie.name.utf8.count) && (1...4096).contains(cookie.value.utf8.count)
                && cookie.name.utf8.allSatisfy { (48...57).contains($0) || (65...90).contains($0) || (97...122).contains($0) || $0 == 95 }
                && cookie.value.utf8.allSatisfy { (33...126).contains($0) && $0 != 59 }
                && cookie.path.hasPrefix("/") && cookie.path.utf8.count <= 512
                && cookie.path.utf8.allSatisfy { (33...126).contains($0) && $0 != 59 }
        }
        let prefixes = Set(valid.filter { $0.name.hasSuffix("_auth") }.map { String($0.name.dropLast(5)) })
        guard !prefixes.isEmpty else { return [] }
        return Array(valid.filter { cookie in
            prefixes.contains { prefix in ["_auth", "_saltkey", "_sid"].contains { cookie.name == prefix + $0 } }
        }.prefix(16))
    }

    static func verify(_ data: Data, response: URLResponse) -> Verification {
        guard let http = response as? HTTPURLResponse, let url = http.url, isHome(url), http.statusCode == 200,
              http.mimeType == "text/html", data.count <= 4 * 1024 * 1024,
              let html = String(data: data, encoding: .utf8) else { return .inconclusive }
        if html.range(of: #"<a\b[^>]*\bclass\s*=\s*["'][^"']*\buser-logout-btn\b"#, options: .regularExpression) != nil {
            return .signedIn
        }
        if html.range(of: #"<a\b[^>]*\bhref\s*=\s*["'][^"']*/?member\.php\?mod=logging&(?:amp;)?action=login(?:[&"'])"#,
                      options: .regularExpression) != nil { return .guest }
        return .inconclusive
    }

    static func isHome(_ url: URL) -> Bool { permits(url) && url.path == home.path && url.query == nil }
}

/// Sharing the local keychain implementation does not share a key or service with OPDS.
@MainActor
enum CommunityZeroSessionVault {
    private static let idKey = "community.zero.rememberedSessionID"
    private static let vault: LocalKeychainStore = {
        let bundle = CommunityAppIdentity.bundleIdentifier
        return LocalKeychainStore(
            service: bundle + ".source.zero.session",
            label: "\(CommunityAppIdentity.displayName) · Zero 搬运网"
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

    static func cookies(for id: UUID) async throws -> [HTTPCookie] {
        guard rememberedID == id, let value = try await vault.value(for: id), value.utf8.count <= 128 * 1024,
              let data = Data(base64Encoded: value) else { return [] }
        let records = try JSONDecoder().decode([CommunityZeroLogin.SavedCookie].self, from: data)
        return CommunityZeroLogin.restore(records)
    }

    static func stage(_ records: [CommunityZeroLogin.SavedCookie]) async throws -> UUID {
        guard canUseVault else { throw LocalKeychainStore.Failure.unavailable }
        let data = try JSONEncoder().encode(records)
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

    static func delete(_ id: UUID) { Task { try? await vault.forget(id) } }
}
