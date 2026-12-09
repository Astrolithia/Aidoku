import Foundation

nonisolated struct CommunitySourceCatalog: Decodable {
    let name: String
    let sources: [Entry]

    struct Entry: Decodable, Identifiable {
        let id: String
        let name: String
        let downloadURL: String
        let version: Int
        let iconURL: String?
        let languages: [String]?

        func iconAddress(relativeTo indexURL: URL) -> URL? {
            guard let iconURL, !iconURL.isEmpty,
                  let resolved = URL(string: iconURL, relativeTo: indexURL)?.absoluteURL,
                  resolved.scheme == "https", resolved.host == indexURL.host,
                  resolved.user == nil, resolved.password == nil else { return nil }
            return resolved
        }
    }
}
