import AppKit
import CoreGraphics
import Foundation

@main
struct CommunityImageEnhancementChecks {
    typealias Recipe = CommunityImageEnhancement

    static func fixture(_ width: Int = 400, _ height: Int = 600, pixel: (Int, Int) -> UInt8?) -> CGImage {
        var bytes = [UInt8]()
        bytes.reserveCapacity(width * height * 4)
        for y in 0..<height {
            for x in 0..<width {
                let value = pixel(x, y)
                let gray = value ?? 0
                bytes.append(contentsOf: [gray, gray, gray, value == nil ? 0 : 255])
            }
        }
        return CGImage(width: width, height: height, bitsPerComponent: 8, bitsPerPixel: 32, bytesPerRow: width * 4,
                       space: CGColorSpace(name: CGColorSpace.sRGB)!,
                       bitmapInfo: CGBitmapInfo(rawValue: CGImageAlphaInfo.premultipliedLast.rawValue),
                       provider: CGDataProvider(data: Data(bytes) as CFData)!, decode: nil, shouldInterpolate: false, intent: .defaultIntent)!
    }

    static func sample(_ image: CGImage, x: Int, y: Int) -> Int {
        let bitmap = CGContext(data: nil, width: image.width, height: image.height, bitsPerComponent: 8, bytesPerRow: image.width * 4,
                               space: CGColorSpace(name: CGColorSpace.sRGB)!, bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)!
        bitmap.draw(image, in: CGRect(x: 0, y: 0, width: image.width, height: image.height))
        defer { withExtendedLifetime(bitmap) {} }
        return Int(bitmap.data!.assumingMemoryBound(to: UInt8.self)[4 * (image.width * y + x)])
    }

    @MainActor static func main() async {
        let processor = CommunityImageProcessor.shared
        let trim = Recipe(rawValue: "1:0:0")!
        let all = Recipe(rawValue: "1:3:3")!
        precondition(Recipe(rawValue: all.rawValue) == all && trim.webtoon == Recipe())
        for invalid in ["1:4:0", "1:-3:0", "2:0:0", "0:0:-1", "0:0:4", "", "0:1"] {
            precondition(Recipe(rawValue: invalid) == nil)
        }
        let source = UUID().uuidString
        let book = CommunityMangaOverrides(sourceID: source, mangaKey: "one")
        let other = CommunityMangaOverrides(sourceID: source, mangaKey: "two")
        let alternate = CommunityMangaOverrides(sourceID: source + ".mirror", mangaKey: "one")
        precondition(book.isEmpty)
        book.enhancement = all
        precondition(CommunityMangaOverrides(sourceID: source, mangaKey: "one").enhancement == all)
        precondition(other.enhancement == nil && alternate.enhancement == nil && !book.isEmpty)
        book.enhancement = Recipe()
        precondition(book.enhancement != nil)
        book.reset()
        precondition(book.isEmpty && CommunityMangaOverrides(sourceID: source, mangaKey: "one").enhancement == nil)
        precondition(CommunityMangaPreferences.clampedHorizontalSpacing(-8) == 0
                     && CommunityMangaPreferences.clampedHorizontalSpacing(24) == 24
                     && CommunityMangaPreferences.clampedHorizontalSpacing(999) == 64)
        precondition(CommunityMangaPreferences.horizontalSpacingLabel(0) == "无"
                     && CommunityMangaPreferences.horizontalSpacingLabel(24) == "24 pt")
        precondition(CommunityMangaPreferences.horizontalSpacingOptions(including: nil) == [0, 8, 16, 24, 32, 40, 48, 56, 64])
        precondition(CommunityMangaPreferences.horizontalSpacingOptions(including: 20).contains(20))
        book.horizontalSpacing = 24
        precondition(!book.isEmpty && CommunityMangaOverrides(sourceID: source, mangaKey: "one").horizontalSpacing == 24)
        precondition(other.horizontalSpacing == nil && alternate.horizontalSpacing == nil)
        book.horizontalSpacing = 0
        precondition(!book.isEmpty && CommunityMangaOverrides(sourceID: source, mangaKey: "one").horizontalSpacing == 0)
        book.reset()
        precondition(book.isEmpty && CommunityMangaOverrides(sourceID: source, mangaKey: "one").horizontalSpacing == nil)
        book.horizontalSpacing = 32
        CommunityMangaOverrides.removeSettings(sourceID: source, mangaKey: "one")
        let cleared = CommunityMangaOverrides(sourceID: source, mangaKey: "one")
        precondition(cleared.isEmpty && cleared.horizontalSpacing == nil)
        print("PASS: defaults, explicit original, per-source/per-title persistence, horizontal spacing overrides, reset, invalid ranges")

        let page = fixture { x, y in
            // Asymmetric margins with a single faint page-number pixel near the bottom.
            if x == 200 && y == 590 { return 254 }
            if (40..<370).contains(x), (60..<520).contains(y) { return x < 200 ? 92 : 166 }
            return 255
        }
        let unchanged = await processor.render(page, settings: .init())
        precondition(unchanged == nil)
        let cropped = await processor.render(page, settings: trim)!
        precondition(cropped.width == 338 && cropped.height == 539, "unexpected crop \(cropped.width) x \(cropped.height)")
        precondition(sample(cropped, x: 4, y: 4) == 92 && sample(cropped, x: 164, y: 534) == 254)
        precondition(sample(cropped, x: 333, y: 463) == 166 && sample(cropped, x: 334, y: 463) == 255)
        let transparent = fixture { x, y in (40..<370).contains(x) && (60..<520).contains(y) ? 0 : nil }
        for input in [transparent, fixture { _, _ in 255 }, fixture { _, _ in 2 },
                      fixture(150, 1200) { _, y in y < 50 ? 255 : 0 }, fixture { x, y in x == 200 && y == 300 ? 0 : 255 }] {
            let output = await processor.render(input, settings: trim)
            precondition(output == nil)
        }
        print("PASS: 338 × 539 asymmetric crop, faint marker, blank, full bleed, transparent and tall strips")

        let contrast = await processor.render(page, settings: Recipe(rawValue: "0:3:0")!)!
        let sharp = await processor.render(page, settings: Recipe(rawValue: "0:0:3")!)!
        let combined = await processor.render(page, settings: all)!
        precondition(sample(contrast, x: 100, y: 100) < 92)
        precondition(sample(sharp, x: 199, y: 150) < 92 && sample(sharp, x: 200, y: 150) > 166)
        precondition(combined.width == cropped.width && combined.height == cropped.height)
        let strip = await processor.render(page, settings: all.webtoon)!
        precondition(strip.width == 400 && strip.height == 600)
        precondition(sample(page, x: 199, y: 150) == 92 && sample(page, x: 200, y: 590) == 254)
        let original = NSImage(cgImage: page, size: NSSize(width: 200, height: 300))
        let presented = await trim.apply(to: original)
        precondition(presented.size == NSSize(width: 169, height: 269.5) && original.size.width == 200)
        let veryTall = fixture(8, 16_385) { _, _ in 100 }
        let oversizedResult = await processor.render(veryTall, settings: all)
        precondition(oversizedResult == nil)
        let cancelled = Task { await processor.render(page, settings: all) }
        cancelled.cancel()
        let result = await cancelled.value
        precondition(result == nil)
        print("PASS: contrast, sharpening, composition, stable webtoon geometry, original bytes, scale, cancellation")
    }
}
