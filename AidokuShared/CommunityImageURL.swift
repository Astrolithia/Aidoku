import Foundation

nonisolated enum CommunityImageURL {
    static func coverAddress(_ cover: String?) -> URL? {
        guard let cover, let url = URL(string: cover),
              let scheme = url.scheme?.lowercased(), ["https", "http"].contains(scheme),
              let host = url.host, !host.isEmpty, url.user == nil, url.password == nil else { return nil }
        return upgradeKnownHTTPHost(url)
    }

    static func upgradeKnownHTTPHost(_ url: URL) -> URL {
        // These reviewed image hosts serve the same paths over HTTPS. Wenku's detail-derived
        // carousel covers can still use HTTP while its other shelves already return HTTPS.
        // Keep ATS enabled; do not upgrade arbitrary hosts or change an image path/query.
        guard var components = URLComponents(url: url, resolvingAgainstBaseURL: true),
              components.scheme?.lowercased() == "http",
              let host = components.host?.lowercased(), ["tupa.zerobyw33.com", "img.wenku8.com"].contains(host),
              components.user == nil, components.password == nil,
              components.port == nil || components.port == 80 else { return url }

        components.scheme = "https"
        components.port = nil
        return components.url ?? url
    }
}
