import Foundation
#if canImport(CoreGraphics)
import CoreGraphics
#endif

/// Place decoded pages in their physical display order, using the same spine gap as the live reader.
nonisolated struct CommunityMangaSpreadLayout {
    let pageRects: [CGRect]
    let bounds: CGRect

    static func gap(pageCount: Int) -> CGFloat { pageCount == 2 ? 1 : 0 }

    static func columnWidth(viewportWidth: CGFloat, pageCount: Int) -> CGFloat {
        max(1, (viewportWidth - gap(pageCount: pageCount)) / CGFloat(max(1, pageCount)))
    }

    init?(sizes: [CGSize], viewport: CGSize) {
        guard (1...2).contains(sizes.count), viewport.width.isFinite, viewport.height.isFinite,
              viewport.width >= 1, viewport.height >= 1 else { return nil }
        let column = Self.columnWidth(viewportWidth: viewport.width, pageCount: sizes.count)
        let gap = Self.gap(pageCount: sizes.count)
        var rects: [CGRect] = []
        for (index, size) in sizes.enumerated() {
            guard size.width.isFinite, size.height.isFinite, size.width > 0, size.height > 0 else { return nil }
            let fitted = CommunityMangaCurlGeometry.fittedRect(imageSize: size, in: CGSize(width: column, height: viewport.height))
            // Both images hug the spine; a single image stays centered.
            let x = sizes.count == 1 ? fitted.minX : (index == 0 ? column - fitted.width : column + gap)
            rects.append(CGRect(x: x, y: fitted.minY, width: fitted.width, height: fitted.height))
        }
        pageRects = rects
        bounds = rects.reduce(.null) { $0.union($1) }
    }
}
