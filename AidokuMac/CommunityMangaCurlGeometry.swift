import Foundation
#if canImport(CoreGraphics)
import CoreGraphics
#endif

/// A side-to-side paper roll in artwork coordinates, mirrored for the opposite turn.
nonisolated struct CommunityMangaCurlGeometry {
    struct Grip {
        static let centered = Self(anchor: 0.5, pull: 0)
        let anchor: CGFloat
        let pull: CGFloat

        init(startY: CGFloat, translationY: CGFloat, in artwork: CGRect) {
            guard artwork.height > 0, startY.isFinite, translationY.isFinite else {
                self = .centered
                return
            }
            self.init(anchor: min(max((startY - artwork.minY) / artwork.height, 0), 1),
                      pull: min(max(translationY / artwork.height, -0.4), 0.4))
        }

        private init(anchor: CGFloat, pull: CGFloat) {
            self.anchor = anchor
            self.pull = pull
        }
    }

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

    init?(rect: CGRect, progress: CGFloat, curlsFromRight: Bool, grip: Grip = .centered) {
        guard rect.width.isFinite, rect.height.isFinite, rect.width >= 1, rect.height >= 1, progress.isFinite else { return nil }
        let phase = min(max(progress, 0), 1)
        let envelope = sin(.pi * phase)
        let reach = rect.width * (1 - 1.04 * phase)
        let width = min(rect.width, rect.height) * 0.18 * envelope
        // The crease is vertical for a centered pull. Hold it near the grabbed height as it tilts.
        let slope = min(max((0.5 - grip.anchor) * 0.42 + grip.pull * 1.4, -0.28), 0.28)
        let tilt = slope * rect.width * envelope
        let bow = width * 0.15
        let top = reach - tilt * grip.anchor
        let bottom = reach + tilt * (1 - grip.anchor)
        let middle = (top + bottom) / 2 - bow
        let taper = min(max((0.5 - grip.anchor) * 0.45 + grip.pull * 0.4, -0.3), 0.3)
        let startWidth = width * (1 + taper)
        let endWidth = width * (1 - taper)

        func point(_ x: CGFloat, _ y: CGFloat) -> CGPoint {
            CGPoint(x: rect.minX + (curlsFromRight ? x : rect.width - x), y: rect.minY + y)
        }

        self.rect = rect
        let length = hypot(rect.height, tilt)
        normal = CGPoint(x: (curlsFromRight ? 1 : -1) * rect.height / length, y: -tilt / length)
        crease = Curve(start: point(top, 0), control: point(middle, rect.height / 2), end: point(bottom, rect.height))
        paperEdge = Curve(start: point(top - startWidth, 0), control: point(middle - width * 1.15, rect.height / 2),
                          end: point(bottom - endWidth, rect.height))
        frontSide = [point(-rect.width, rect.height), point(-rect.width, 0)]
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
