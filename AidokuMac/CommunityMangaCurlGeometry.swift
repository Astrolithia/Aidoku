import Foundation
#if canImport(CoreGraphics)
import CoreGraphics
#endif

/// A curved fold in page coordinates, mirrored around the sheet for the opposite turn.
nonisolated struct CommunityMangaCurlGeometry {
    struct Curve {
        let start: CGPoint
        let control: CGPoint
        let end: CGPoint

        var midpoint: CGPoint {
            CGPoint(x: (start.x + 2 * control.x + end.x) / 4,
                    y: (start.y + 2 * control.y + end.y) / 4)
        }
    }

    let rect: CGRect
    let normal: CGPoint
    let crease: Curve
    let paperEdge: Curve
    let frontSide: [CGPoint]
    let foldWidth: CGFloat

    init?(rect: CGRect, progress: CGFloat, curlsFromRight: Bool) {
        guard rect.width >= 1, rect.height >= 1, progress.isFinite else { return nil }
        let phase = min(max(progress, 0), 1)
        let shortSide = min(rect.width, rect.height)
        let angle = (36 - 18 * phase) * .pi / 180
        let nx = cos(angle)
        let ny = sin(angle)
        let corner = nx * rect.width + ny * rect.height
        let reach = corner * (1 - phase) - shortSide * 0.12 * phase
        let curveWeight = sin(.pi * phase)
        let bow = shortSide * 0.052 * curveWeight
        let width = shortSide * 0.12 * curveWeight
        // Tangent range spans the sheet with a small overscan; only the sheet itself is painted.
        let start = -ny * rect.width - shortSide * 0.18
        let end = nx * rect.height + shortSide * 0.18
        let mid = (start + end) / 2

        func point(_ distance: CGFloat, _ tangent: CGFloat) -> CGPoint {
            let x = nx * distance - ny * tangent
            let y = ny * distance + nx * tangent
            return CGPoint(x: rect.minX + (curlsFromRight ? x : rect.width - x), y: rect.minY + y)
        }

        self.rect = rect
        normal = CGPoint(x: curlsFromRight ? nx : -nx, y: ny)
        crease = Curve(start: point(reach, start), control: point(reach + 2 * bow, mid), end: point(reach, end))
        paperEdge = Curve(start: crease.start, control: point(reach + 2 * (bow - width), mid), end: crease.end)
        frontSide = [point(-shortSide, end), point(-shortSide, start)]
        foldWidth = width
    }

    func alongNormal(from point: CGPoint, distance: CGFloat) -> CGPoint {
        CGPoint(x: point.x + normal.x * distance, y: point.y + normal.y * distance)
    }

    func reflect(_ point: CGPoint) -> CGPoint {
        let origin = crease.midpoint
        let distance = (point.x - origin.x) * normal.x + (point.y - origin.y) * normal.y
        return alongNormal(from: point, distance: -2 * distance)
    }

    static func fittedRect(imageSize: CGSize, in viewport: CGSize) -> CGRect {
        guard imageSize.width > 0, imageSize.height > 0, viewport.width > 0, viewport.height > 0 else { return .zero }
        let scale = min(viewport.width / imageSize.width, viewport.height / imageSize.height)
        let width = imageSize.width * scale
        let height = imageSize.height * scale
        return CGRect(x: (viewport.width - width) / 2, y: (viewport.height - height) / 2, width: width, height: height)
    }
}
