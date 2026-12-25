import AidokuMacRunner
import Foundation
#if canImport(UIKit)
import UIKit
#endif
#if canImport(AppKit)
import AppKit
#endif

enum CommunityReaderPage {
    case image(ReaderPlatformImage)
    case text(String)
}

enum CommunityPageLoader {
    private enum PageLoadError: LocalizedError {
        case unsupportedArchive

        var errorDescription: String? { "这一版还不支持图源返回的压缩包页面。" }
    }

    static func load(_ page: AidokuMacRunner.Page, source: AidokuMacRunner.Source) async throws -> CommunityReaderPage {
        switch page.content {
        case .url(let url, let context):
            return .image(try await downloadImage(source: source, url: url, context: context))
        case .image(let pageImage):
            return .image(pageImage.image)
        case .text(let text):
            return .text(text)
        case .zipFile:
            throw PageLoadError.unsupportedArchive
        }
    }

    private static func downloadImage(
        source: AidokuMacRunner.Source,
        url: URL,
        context: PageContext?
    ) async throws -> ReaderPlatformImage {
        var request: URLRequest
        if source.features.providesImageRequests {
            request = try await source.getImageRequest(
                url: url.absoluteString,
                context: context
            )
        } else {
            request = URLRequest(url: url)
        }

        if let url = request.url {
            request.url = CommunityImageURL.upgradeKnownHTTPHost(url)
        }
        try Task.checkCancellation()
        let session = CommunitySourceSession.forSource(source.key)
        let (data, response) = try await session.data(for: request)
        try Task.checkCancellation()
        guard let http = response as? HTTPURLResponse,
              (200..<300).contains(http.statusCode) else {
            throw URLError(.badServerResponse)
        }

        let original = AidokuMacRunner.PlatformImage(data: data)
        if source.features.processesPages {
            let ref: Int32
            if let original {
                ref = try await source.store(value: original)
            } else {
                ref = try await source.store(value: data)
            }

            var headers: [String: String] = [:]
            for (key, value) in http.allHeaderFields {
                if let key = key as? String, let value = value as? String {
                    headers[key] = value
                }
            }

            let imageResponse = AidokuMacRunner.Response(
                code: http.statusCode,
                headers: headers,
                request: .init(
                    url: request.url,
                    headers: request.allHTTPHeaderFields ?? [:]
                ),
                image: ref
            )

            do {
                let processed = try await source.processPageImage(
                    response: imageResponse,
                    context: context
                )
                try? await source.remove(value: ref)
                if let processed { return processed.image }
            } catch {
                try? await source.remove(value: ref)
                throw error
            }
        }

        guard let original else {
            throw CocoaError(.fileReadCorruptFile)
        }
        return original.image
    }
}
