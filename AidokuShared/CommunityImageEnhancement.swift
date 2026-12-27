import CoreGraphics
import CoreImage
import Foundation

/// A single override is a snapshot of all three controls. Missing means inherit, not disabled.
nonisolated struct CommunityImageEnhancement: Equatable, Sendable, RawRepresentable {
    var trim = false
    var contrast = 0
    var sharpness = 0

    init() {}

    init?(rawValue: String) {
        let parts = rawValue.split(separator: ":", omittingEmptySubsequences: false)
        guard parts.count == 3, parts[0] == "0" || parts[0] == "1",
              let contrast = Int(parts[1]), (-2...3).contains(contrast),
              let sharpness = Int(parts[2]), (0...3).contains(sharpness) else { return nil }
        trim = parts[0] == "1"
        self.contrast = contrast
        self.sharpness = sharpness
    }

    var rawValue: String { "\(trim ? 1 : 0):\(contrast):\(sharpness)" }
    var webtoon: Self {
        var result = self
        result.trim = false // Keep adjacent strips flush and preserve their scroll anchors.
        return result
    }
}

/// Serialize allocations independently of the main actor. Never write into the decoded page cache.
actor CommunityImageProcessor {
    static let shared = CommunityImageProcessor()
    private let context = CIContext(options: [.cacheIntermediates: false])

    func render(_ original: CGImage, settings: CommunityImageEnhancement) -> CGImage? {
        guard !Task.isCancelled, settings != .init(), original.width > 0, original.height > 0,
              max(original.width, original.height) <= 16_384, original.width <= 10_000_000 / original.height else { return nil }
        return autoreleasepool {
            let page = settings.trim ? trimmed(original) ?? original : original
            guard !Task.isCancelled else { return nil }
            guard settings.contrast != 0 || settings.sharpness != 0 else { return page === original ? nil : page }
            let source = CIImage(cgImage: page)
            var image = source.clampedToExtent()
            if settings.contrast != 0 {
                image = image.applyingFilter("CIColorControls", parameters: [kCIInputContrastKey: 1 + Double(settings.contrast) * 0.1])
            }
            if settings.sharpness != 0 {
                image = image.applyingFilter("CISharpenLuminance", parameters: [kCIInputSharpnessKey: Double(settings.sharpness) * 0.25])
            }
            return context.createCGImage(image, from: source.extent)
        }
    }

    /// Inspect every pixel at native resolution so a small page number can stop an edge.
    /// A margin extending beyond the search window is ambiguous (e.g. a splash page).
    private func trimmed(_ image: CGImage) -> CGImage? {
        let w = image.width, h = image.height
        guard min(w, h) >= 128, max(w, h) <= 4 * min(w, h),
              let space = CGColorSpace(name: CGColorSpace.sRGB),
              let bitmap = CGContext(data: nil, width: w, height: h, bitsPerComponent: 8, bytesPerRow: w * 4,
                                     space: space, bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue | CGBitmapInfo.byteOrder32Big.rawValue),
              let bytes = bitmap.data?.assumingMemoryBound(to: UInt8.self) else { return nil }
        // Keep the owner of bitmap.data alive through the last pointer access in optimized builds.
        defer { withExtendedLifetime(bitmap) {} }
        bitmap.setBlendMode(.copy)
        bitmap.draw(image, in: CGRect(x: 0, y: 0, width: w, height: h))
        guard !Task.isCancelled else { return nil }
        func inset(start: Int, step: Int, stride: Int, length: Int, depth: Int) -> Int {
            let padding = max(4, depth / 150)
            for line in 0..<(depth / 6) {
                if Task.isCancelled { return 0 }
                var p = start + step * line
                for _ in 0..<length {
                    if bytes[p + 3] != 255 { return 0 }
                    if bytes[p] != 255 || bytes[p + 1] != 255 || bytes[p + 2] != 255 {
                        return line >= padding * 2 ? line - padding : 0
                    }
                    p += stride
                }
            }
            return 0
        }
        let left = inset(start: 0, step: 4, stride: w * 4, length: h, depth: w)
        let right = inset(start: (w - 1) * 4, step: -4, stride: w * 4, length: h, depth: w)
        let top = inset(start: 0, step: w * 4, stride: 4, length: w, depth: h)
        let bottom = inset(start: (h - 1) * w * 4, step: -w * 4, stride: 4, length: w, depth: h)
        guard left + right + top + bottom > 0, !Task.isCancelled else { return nil }
        return image.cropping(to: CGRect(x: left, y: top, width: w - left - right, height: h - top - bottom))
    }
}
