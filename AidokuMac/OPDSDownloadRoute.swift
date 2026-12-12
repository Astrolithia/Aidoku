import Foundation

/// Only explicit publication downloads may leave their catalogue origin, and credentials never follow them there.
nonisolated struct OPDSDownloadRoute {
    private static let redirectCodes: Set<Int> = [301, 302, 303, 307, 308]
    private static let maximumRedirects = 5
    private let origin: OPDSOrigin
    private var visited: Set<URL>
    private(set) var url: URL
    private(set) var usesCredentials = true

    init?(url: URL, origin: OPDSOrigin) {
        guard OPDSOrigin(url) == origin else { return nil }
        self.origin = origin
        self.url = url
        self.visited = [url]
    }

    func acceptsResponse(from finalURL: URL?) -> Bool {
        guard let finalURL, let currentOrigin = OPDSOrigin(url) else { return false }
        return OPDSOrigin(finalURL) == currentOrigin
    }

    mutating func follow(status: Int, location: String?) throws -> Bool {
        guard Self.redirectCodes.contains(status) else { return false }
        guard let location = location?.trimmingCharacters(in: .whitespacesAndNewlines), !location.isEmpty,
              let destination = URL(string: location, relativeTo: url)?.absoluteURL,
              let destinationOrigin = OPDSOrigin(destination) else { throw Failure.unsafeLocation }
        guard visited.count <= Self.maximumRedirects, visited.insert(destination).inserted else {
            throw Failure.tooManyRedirects
        }
        // Even if an external server points back to the catalogue, the rest of this chain stays anonymous.
        usesCredentials = usesCredentials && destinationOrigin == origin
        url = destination
        return true
    }

    enum Failure: LocalizedError {
        case unsafeLocation, tooManyRedirects

        var errorDescription: String? {
            switch self {
            case .unsafeLocation: "下载跳转缺少有效的 HTTPS 地址，或地址中包含账号密码。"
            case .tooManyRedirects: "下载跳转次数过多，或服务在循环跳转。"
            }
        }
    }
}
