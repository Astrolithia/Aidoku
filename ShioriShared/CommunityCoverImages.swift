import CoreGraphics
import Foundation
import ImageIO

@MainActor
enum CommunityCoverImages {
#if os(iOS)
    static let shared = CommunityCoverLoading<CGImage>(byteLimit: 48 * 1024 * 1024) { url in
        await fetch(url, using: session)
    }
#else
    static let shared = CommunityCoverLoading<CGImage>(byteLimit: 96 * 1024 * 1024) { url in
        await fetch(url, using: session)
    }
#endif

    private static let session: URLSession = {
        let configuration = URLSessionConfiguration.default
        let directory = CommunityAppStorage.coverCacheDirectory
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
        if url.isFileURL {
            guard let data = try? CommunityCoverAsset.readFile(url),
                  let asset = try? CommunityCoverAsset(data: data, previewLimit: 720) else { return nil }
            return .init(value: asset.preview, byteCount: asset.preview.bytesPerRow * asset.preview.height)
        }
        let mihonReq = MihonRuntimeActiveOrigin.authenticatedRequest(for: url)
        let request = mihonReq ?? URLRequest(url: url)
        guard let (data, response) = try? await response(for: request, using: session, noRedirect: mihonReq != nil),
              let response = response as? HTTPURLResponse,
              (200..<300).contains(response.statusCode) else { return nil }
        guard let image = thumbnail(from: data) else {
            session.configuration.urlCache?.removeCachedResponse(for: request)
            return nil
        }
        return .init(value: image, byteCount: image.bytesPerRow * image.height,
                     cacheControl: response.value(forHTTPHeaderField: "Cache-Control"))
    }

    static func original(at url: URL) async throws -> CommunityCoverAsset {
        try await fetchOriginal(url, using: session)
    }

    @concurrent private static func fetchOriginal(_ url: URL, using session: URLSession) async throws -> CommunityCoverAsset {
        try Task.checkCancellation()
        if url.isFileURL { return try CommunityCoverAsset(data: CommunityCoverAsset.readFile(url)) }
        guard CommunityImageURL.coverAddress(url.absoluteString) != nil else { throw CommunityCoverAsset.Failure.unavailable }
        let mihonReq = MihonRuntimeActiveOrigin.authenticatedRequest(for: url)
        let request = mihonReq ?? URLRequest(url: url)
#if os(macOS) && DEBUG
        if CommunityShelfFixture.isActive {
            let (data, _) = try CommunityShelfFixture.response(for: request)
            return try CommunityCoverAsset(data: data)
        }
#endif
        let (bytes, response) = mihonReq != nil
            ? try await session.bytes(for: request, delegate: MihonNoRedirectDelegate.shared)
            : try await session.bytes(for: request)
        defer { bytes.task.cancel() }
        guard let http = response as? HTTPURLResponse, http.statusCode == 200,
              CommunityImageURL.coverAddress(http.url?.absoluteString) != nil else { throw CommunityCoverAsset.Failure.unavailable }
        let limit = CommunityCoverAsset.maxBytes
        guard response.expectedContentLength <= Int64(limit) else { throw CommunityCoverAsset.Failure.tooLarge }
        var data = Data()
        for try await byte in bytes {
            guard data.count < limit else { throw CommunityCoverAsset.Failure.tooLarge }
            data.append(byte)
        }
        try Task.checkCancellation()
        return try CommunityCoverAsset(data: data)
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
    private static func response(
        for request: URLRequest,
        using session: URLSession,
        noRedirect: Bool = false
    ) async throws -> (Data, URLResponse) {
#if os(macOS) && DEBUG
        if CommunityShelfFixture.isActive { return try CommunityShelfFixture.response(for: request) }
#endif
        if noRedirect {
            return try await session.data(for: request, delegate: MihonNoRedirectDelegate.shared)
        }
        return try await session.data(for: request)
    }
}
