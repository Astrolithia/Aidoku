import Foundation

nonisolated struct OPDSSavedServer: Codable, Equatable, Identifiable, Sendable {
    let id: UUID
    var name: String
    let address: URL
    let username: String
    var remembersPassword = false

    /// A query can carry a bearer token or a signed URL. Those endpoints still work as temporary connections.
    static func persistableAddress(_ url: URL) -> URL? {
        guard let origin = OPDSOrigin(url), var parts = URLComponents(url: url, resolvingAgainstBaseURL: true),
              parts.percentEncodedQuery == nil else { return nil }
        parts.scheme = "https"
        parts.host = origin.host
        parts.port = origin.port == 443 ? nil : origin.port
        if parts.percentEncodedPath.isEmpty { parts.percentEncodedPath = "/" }
        return parts.url
    }

    func matches(_ url: URL, username: String) -> Bool {
        Self.persistableAddress(url) == address && self.username == username
    }
}
