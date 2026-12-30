import Foundation
#if canImport(CoreGraphics)
import CoreGraphics
#endif

/// Place decoded pages in their physical display order, aligned around the live reader’s spine with optional horizontal margins.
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

    /// Keep spacing symmetric and bounded so narrow windows never collapse a page.
    static func clampedHorizontalMargin(_ margin: CGFloat, forColumnWidth columnWidth: CGFloat) -> CGFloat {
        guard margin.isFinite, margin > 0, columnWidth.isFinite, columnWidth > 2 else { return 0 }
        return min(margin, floor(columnWidth * 0.35))
    }

    /// Keep the center spine crease inside the gutter so spaced pages retain crisp white clearance.
    static func spineShadowWidth(forHorizontalMargin margin: CGFloat) -> CGFloat {
        guard margin.isFinite, margin > 0 else { return 24 }
        return min(24, max(8, margin))
    }

    init?(sizes: [CGSize], viewport: CGSize, displayScale: CGFloat, horizontalMargin: CGFloat = 0) {
        guard (1...2).contains(sizes.count), viewport.width.isFinite, viewport.height.isFinite,
              viewport.width >= 1, viewport.height >= 1 else { return nil }
        let widths = Self.columnWidths(viewportWidth: viewport.width, pageCount: sizes.count, displayScale: displayScale)
        let inset = Self.clampedHorizontalMargin(horizontalMargin, forColumnWidth: widths.min() ?? viewport.width)
        var rects: [CGRect] = []
        for (index, size) in sizes.enumerated() {
            guard size.width.isFinite, size.height.isFinite, size.width > 0, size.height > 0 else { return nil }
            let column = widths[index]
            let innerWidth = max(1, column - 2 * inset)
            let fitted = CommunityMangaCurlGeometry.fittedRect(imageSize: size, in: CGSize(width: innerWidth, height: viewport.height))
            // Both images align toward the spine with `inset` clearance; a single image stays centered.
            let x = sizes.count == 1
                ? inset + fitted.minX
                : (index == 0 ? column - inset - fitted.width : widths[0] + inset)
            rects.append(CGRect(x: x, y: fitted.minY, width: fitted.width, height: fitted.height))
        }
        pageRects = rects
        bounds = rects.reduce(.null) { $0.union($1) }
    }
}
