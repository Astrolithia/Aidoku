import OSLog
import Photos
import UIKit

nonisolated enum MobilePagePhotoWriter {
    private static let logger = Logger(subsystem: "com.astrolithia.ShioriMobile", category: "PagePhotoWriter")

    @concurrent
    static func save(_ image: UIImage) async throws {
        let library = PHPhotoLibrary.shared()
        do {
            try await library.performChanges {
                PHAssetChangeRequest.creationRequestForAsset(from: image)
            }
        } catch {
            let failure = error as NSError
            logger.error("Photo write failed: \(failure.domain, privacy: .public) (\(failure.code))")
            // UIKit can display WebP even when Photos rejects the underlying resource.
            guard failure.domain == PHPhotosErrorDomain,
                  failure.code == PHPhotosError.Code.invalidResource.rawValue else { throw error }
            guard let png = image.pngData() else {
                logger.error("Could not encode page as PNG")
                throw error
            }
            do {
                try await library.performChanges {
                    PHAssetCreationRequest.forAsset().addResource(with: .photo, data: png, options: nil)
                }
            } catch {
                let retry = error as NSError
                logger.error("PNG write failed: \(retry.domain, privacy: .public) (\(retry.code))")
                throw error
            }
        }
    }
}
