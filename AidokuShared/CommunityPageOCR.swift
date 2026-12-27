import CoreGraphics
import Foundation
import ImageIO
import Vision

nonisolated enum CommunityPageOCR {
    enum Language: String, CaseIterable, Sendable {
        case automatic = "自动"
        case japanese = "日文"
        case simplified = "简体中文"
        case traditional = "繁體中文"
        case english = "英文"

        private var prefix: String {
            switch self {
            case .automatic: ""
            case .japanese: "ja-"
            case .simplified: "zh-Hans-"
            case .traditional: "zh-Hant-"
            case .english: "en-"
            }
        }

        func languages(in supported: [Locale.Language]) throws -> [Locale.Language] {
            let order: [Language] = self == .automatic ? [.japanese, .simplified, .traditional, .english] : [self]
            let matches = order.compactMap { language in
                supported.first { $0.maximalIdentifier.hasPrefix(language.prefix) }
            }
            guard !matches.isEmpty else { throw Failure.unsupported }
            return matches
        }
    }

    enum Failure: Error {
        case unsupported, invalidImage
    }

    // Limit the working raster without altering the source or applying the reader's display filters.
    static func prepared(_ image: CGImage) throws -> CGImage {
        let w = image.width, h = image.height
        guard min(w, h) > 0, max(w, h) <= 65_536, w <= 64_000_000 / h else { throw Failure.invalidImage }
        let scale = min(1, 4096 / Double(max(w, h)), (8_000_000 / (Double(w) * Double(h))).squareRoot())
        guard scale < 1 else { return image }
        let width = Int(Double(w) * scale), height = Int(Double(h) * scale)
        guard min(width, height) >= 32, let context = CGContext(
            data: nil, width: width, height: height, bitsPerComponent: 8, bytesPerRow: 0,
            space: CGColorSpaceCreateDeviceRGB(), bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue
        ) else { throw Failure.invalidImage }
        context.interpolationQuality = .high
        context.draw(image, in: CGRect(x: 0, y: 0, width: width, height: height))
        guard let page = context.makeImage() else { throw Failure.invalidImage }
        return page
    }

    @concurrent static func recognize(
        _ image: CGImage, orientation: CGImagePropertyOrientation = .up, language: Language
    ) async throws -> String {
        try Task.checkCancellation()
        var request = RecognizeTextRequest()
        request.recognitionLevel = .accurate
        request.recognitionLanguages = try language.languages(in: request.supportedRecognitionLanguages)
        request.automaticallyDetectsLanguage = language == .automatic
        request.usesLanguageCorrection = true
        let page = try prepared(image)
        try Task.checkCancellation()
        let observations = try await request.perform(on: page, orientation: orientation)
        try Task.checkCancellation()
        return observations.compactMap { $0.topCandidates(1).first?.string.trimmingCharacters(in: .whitespacesAndNewlines) }
            .filter { !$0.isEmpty }.joined(separator: "\n")
    }
}
