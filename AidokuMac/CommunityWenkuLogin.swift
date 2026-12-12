import Foundation

/// The reviewed community extension logs in only at this exact HTTPS website.
/// Do not extend account cookies or challenge handling to cover CDNs or other sources.
nonisolated enum CommunityWenkuLogin {
    static let sourceID = "zh.wenku8"
    static let settingKey = "login"
    static let home = URL(string: "https://www.wenku8.net/")!

    static func permits(_ url: URL?) -> Bool {
        guard let url, let parts = URLComponents(url: url, resolvingAgainstBaseURL: false),
              parts.scheme?.lowercased() == "https", parts.host?.lowercased() == "www.wenku8.net",
              parts.user == nil, parts.password == nil, parts.fragment == nil,
              parts.port == nil || parts.port == 443 else { return false }
        return true
    }

    static func permitsLoginRequest(_ request: URLRequest) -> Bool {
        guard permits(request.url), let url = request.url, url.query == nil,
              request.value(forHTTPHeaderField: "Authorization") == nil,
              request.value(forHTTPHeaderField: "Cookie") == nil, request.httpBodyStream == nil else { return false }
        switch (request.httpMethod, url.path) {
        case ("GET", "/"), ("GET", "/login.php"): return true
        case ("POST", "/login.php"):
            return request.value(forHTTPHeaderField: "Content-Type")?.lowercased()
                .hasPrefix("application/x-www-form-urlencoded") == true && (request.httpBody?.count ?? 0) <= 64 * 1024
        default: return false
        }
    }

    static func requiresVerification(_ data: Data, response: URLResponse) -> Bool {
        guard let http = response as? HTTPURLResponse, permits(http.url) else { return false }
        if http.value(forHTTPHeaderField: "cf-mitigated")?.lowercased() == "challenge" { return true }
        guard [200, 403, 429, 503].contains(http.statusCode),
              http.value(forHTTPHeaderField: "Server")?.lowercased().contains("cloudflare") == true
                || http.value(forHTTPHeaderField: "cf-ray") != nil else { return false }
        // Challenge markers are ASCII, even when ordinary pages on this site are GBK encoded.
        let html = String(decoding: data.prefix(512 * 1024), as: UTF8.self).lowercased()
        return html.contains("__cf_chl_") || html.contains("/cdn-cgi/challenge-platform/")
            || html.contains("challenge-error-title") || html.contains("<title>just a moment")
    }

    static func isWebsiteCookie(_ cookie: HTTPCookie) -> Bool {
        let domain = cookie.domain.lowercased().trimmingCharacters(in: CharacterSet(charactersIn: "."))
        return ["www.wenku8.net", "wenku8.net"].contains(domain)
            && cookie.path.hasPrefix("/") && (cookie.expiresDate.map { $0 > .now } ?? true)
    }

    static func isClearance(_ cookie: HTTPCookie) -> Bool {
        isWebsiteCookie(cookie) && cookie.name == "cf_clearance" && cookie.isSecure && !cookie.value.isEmpty && cookie.path == "/"
    }
}
