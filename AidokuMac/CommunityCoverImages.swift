import CoreGraphics
import Foundation
import ImageIO

@MainActor
enum CommunityCoverImages {
    static let shared = CommunityCoverLoading<CGImage>(byteLimit: 96 * 1024 * 1024) { url in
        await fetch(url, using: session)
    }

    private static let session: URLSession = {
        let configuration = URLSessionConfiguration.default
        let directory = URL.cachesDirectory.appending(path: "AidokuMac/CommunityCovers", directoryHint: .isDirectory)
        configuration.urlCache = URLCache(memoryCapacity: 8 * 1024 * 1024, diskCapacity: 150 * 1024 * 1024, directory: directory)
        configuration.requestCachePolicy = .useProtocolCachePolicy
        configuration.httpShouldSetCookies = false
        configuration.httpCookieStorage = nil
        configuration.urlCredentialStorage = nil
        configuration.timeoutIntervalForRequest = 18
        configuration.timeoutIntervalForResource = 40
        return URLSession(configuration: configuration)
    }()

    @concurrent
    private static func fetch(_ url: URL, using session: URLSession) async -> CommunityCoverLoading<CGImage>.Loaded? {
        let request = URLRequest(url: url)
        guard let (data, response) = try? await response(for: request, using: session), let response = response as? HTTPURLResponse,
              (200..<300).contains(response.statusCode) else { return nil }
        guard let image = thumbnail(from: data) else {
            session.configuration.urlCache?.removeCachedResponse(for: request)
            return nil
        }
        return .init(value: image, byteCount: image.bytesPerRow * image.height,
                     cacheControl: response.value(forHTTPHeaderField: "Cache-Control"))
    }

    nonisolated static func thumbnail(from data: Data) -> CGImage? {
        let options: [CFString: Any] = [
            kCGImageSourceCreateThumbnailFromImageAlways: true,
            kCGImageSourceCreateThumbnailWithTransform: true,
            kCGImageSourceShouldCacheImmediately: true,
            kCGImageSourceThumbnailMaxPixelSize: 720
        ]
        guard data.count <= 16 * 1024 * 1024, let source = CGImageSourceCreateWithData(data as CFData, nil) else { return nil }
        return CGImageSourceCreateThumbnailAtIndex(source, 0, options as CFDictionary)
    }

    @concurrent
    private static func response(for request: URLRequest, using session: URLSession) async throws -> (Data, URLResponse) {
#if DEBUG
        if CommunityShelfFixture.isActive { return try CommunityShelfFixture.response(for: request) }
#endif
        return try await session.data(for: request)
    }
}
