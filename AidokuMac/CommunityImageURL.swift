import Foundation

nonisolated enum CommunityImageURL {
    static func coverAddress(_ cover: String?) -> URL? {
        guard let cover, let url = URL(string: cover),
              let scheme = url.scheme?.lowercased(), ["https", "http"].contains(scheme),
              let host = url.host, !host.isEmpty, url.user == nil, url.password == nil else { return nil }
        return upgradeKnownHTTPHost(url)
    }

    static func upgradeKnownHTTPHost(_ url: URL) -> URL {
        // Zero's plugin emits HTTP image links, but its image host also serves HTTPS.
        // Keep ATS enabled and leave all unrelated URLs unchanged.
        guard var components = URLComponents(url: url, resolvingAgainstBaseURL: true),
              components.scheme?.lowercased() == "http",
              components.host?.lowercased() == "tupa.zerobyw33.com",
              components.user == nil, components.password == nil,
              components.port == nil || components.port == 80 else { return url }

        components.scheme = "https"
        components.port = nil
        return components.url ?? url
    }
}
