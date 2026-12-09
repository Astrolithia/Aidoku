import Foundation
#if canImport(CoreGraphics)
import CoreGraphics
#endif

/// Place decoded pages in their physical display order, with both inner edges touching at the live reader’s spine.
nonisolated struct CommunityMangaSpreadLayout {
    let pageRects: [CGRect]
    let bounds: CGRect

    static func columnWidths(viewportWidth: CGFloat, pageCount: Int, displayScale: CGFloat) -> [CGFloat] {
        let width = max(1, viewportWidth)
        guard pageCount == 2 else { return [width] }
        let midpoint = width / 2
        // A fractional-pixel spine can show through between independently composited images.
        let aligned = (midpoint * displayScale).rounded() / displayScale
        let spine = aligned.isFinite && aligned > 0 && aligned < width ? aligned : midpoint
        return [spine, width - spine]
    }

    init?(sizes: [CGSize], viewport: CGSize, displayScale: CGFloat) {
        guard (1...2).contains(sizes.count), viewport.width.isFinite, viewport.height.isFinite,
              viewport.width >= 1, viewport.height >= 1 else { return nil }
        let widths = Self.columnWidths(viewportWidth: viewport.width, pageCount: sizes.count, displayScale: displayScale)
        var rects: [CGRect] = []
        for (index, size) in sizes.enumerated() {
            guard size.width.isFinite, size.height.isFinite, size.width > 0, size.height > 0 else { return nil }
            let column = widths[index]
            let fitted = CommunityMangaCurlGeometry.fittedRect(imageSize: size, in: CGSize(width: column, height: viewport.height))
            // Both images hug the spine; a single image stays centered.
            let x = sizes.count == 1 ? fitted.minX : (index == 0 ? column - fitted.width : widths[0])
            rects.append(CGRect(x: x, y: fitted.minY, width: fitted.width, height: fitted.height))
        }
        pageRects = rects
        bounds = rects.reduce(.null) { $0.union($1) }
    }
}
