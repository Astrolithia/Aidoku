import Foundation

/// Safe classifier for Finder-opened files, drag-and-drop URLs, and `shiori://` deep links.
/// Never opens network resources or executes untrusted commands; only routes to explicit user-confirmed sheets or navigation destinations.
nonisolated enum ShioriIncomingURL: Equatable, Sendable {
    enum DeepLink: Equatable, Sendable {
        case library(local: Bool)
        case history
        case vocabulary
        case downloads
        case browse(search: String?)
        case statistics
        case settings
        case opds
        case komga
        case kavita
        case suwayomi
    }

    case backup(URL)
    case sourcePackage(URL)
    case localMedia(URL)
    case deepLink(DeepLink)

    private static let backupExtensions: Set<String> = ["aib", "aidokumacbackup", "tmb", "tachibk"]
    private static let localMediaExtensions: Set<String> = ["cbz", "zip", "epub"]
    private static let maxSearchBytes = 200

    static func parse(_ url: URL) -> Self? {
        if url.isFileURL {
            let lowerName = url.lastPathComponent.lowercased()
            let ext = url.pathExtension.lowercased()
            if ext == "aix" {
                return .sourcePackage(url)
            }
            if backupExtensions.contains(ext) || lowerName.hasSuffix(".proto.gz") {
                return .backup(url)
            }
            if localMediaExtensions.contains(ext) || url.hasDirectoryPath {
                return .localMedia(url)
            }
            // Allow extensionless directories (when URL lacks trailing slash) to fall through safely as local media candidates.
            if ext.isEmpty {
                return .localMedia(url)
            }
            return nil
        }

        guard url.scheme?.lowercased() == "shiori",
              url.user == nil, url.password == nil,
              let components = URLComponents(url: url, resolvingAgainstBaseURL: false) else {
            return nil
        }
        let host = (components.host ?? "").lowercased()
        let query = Dictionary(
            (components.queryItems ?? []).compactMap { item -> (String, String)? in
                guard let value = item.value else { return nil }
                return (item.name.lowercased(), value)
            },
            uniquingKeysWith: { first, _ in first }
        )

        switch host {
        case "library":
            let scope = query["scope"]?.lowercased()
            return .deepLink(.library(local: scope == "local"))
        case "history":
            return .deepLink(.history)
        case "vocabulary":
            return .deepLink(.vocabulary)
        case "downloads":
            return .deepLink(.downloads)
        case "browse", "search":
            if let raw = query["search"] ?? query["q"] {
                let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
                guard !trimmed.isEmpty,
                      trimmed.utf8.count <= maxSearchBytes,
                      !trimmed.unicodeScalars.contains(where: { CharacterSet.controlCharacters.contains($0) }) else {
                    return host == "search" ? nil : .deepLink(.browse(search: nil))
                }
                return .deepLink(.browse(search: trimmed))
            }
            return .deepLink(.browse(search: nil))
        case "statistics", "stats":
            return .deepLink(.statistics)
        case "settings":
            return .deepLink(.settings)
        case "opds":
            return .deepLink(.opds)
        case "komga":
            return .deepLink(.komga)
        case "kavita":
            return .deepLink(.kavita)
        case "suwayomi":
            return .deepLink(.suwayomi)
        default:
            return nil
        }
    }
}
