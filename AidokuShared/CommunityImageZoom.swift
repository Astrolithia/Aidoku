import Foundation
#if canImport(CoreGraphics)
import CoreGraphics
#endif

nonisolated struct CommunityImageZoom: Equatable {
    let scale: CGFloat
    let offset: CGPoint

    init(scale: CGFloat = 1, offset: CGPoint = .zero) {
        self.scale = scale
        self.offset = offset
    }

    var isZoomed: Bool { scale > 1 }

    func transformedFrame(_ frame: CGRect) -> CGRect {
        CGRect(x: frame.midX + offset.x - frame.width * scale / 2,
               y: frame.midY + offset.y - frame.height * scale / 2,
               width: frame.width * scale, height: frame.height * scale)
    }

    func scaled(to requested: CGFloat, at point: CGPoint, frame: CGRect, viewport: CGSize) -> Self {
        guard requested.isFinite else { return self }
        let next = min(max(requested, 1), 4)
        guard next > 1 else { return Self() }
        guard next != scale else { return self }
        let ratio = next / scale
        let x = point.x + (frame.midX + offset.x - point.x) * ratio
        let y = point.y + (frame.midY + offset.y - point.y) * ratio
        return Self(scale: next, offset: CGPoint(x: x - frame.midX, y: y - frame.midY))
            .panned(by: .zero, frame: frame, viewport: viewport)
    }

    func wheeled(by delta: CGFloat, precise: Bool, at point: CGPoint, frame: CGRect, viewport: CGSize) -> Self {
        guard delta.isFinite, delta != 0 else { return self }
        let step = min(max(delta * (precise ? 0.012 : 0.16), -0.6), 0.6)
        let requested = scale * exp(step)
        return scaled(to: requested < 1.01 ? 1 : requested, at: point, frame: frame, viewport: viewport)
    }

    func panned(by translation: CGSize, frame: CGRect, viewport: CGSize) -> Self {
        guard isZoomed else { return Self() }
        func center(_ requested: CGFloat, extent: CGFloat, over length: CGFloat) -> CGFloat {
            let edge = extent / 2
            let opposite = length - edge
            return min(max(requested, min(edge, opposite)), max(edge, opposite))
        }
        let x = center(frame.midX + offset.x + translation.width, extent: frame.width * scale, over: viewport.width)
        let y = center(frame.midY + offset.y + translation.height, extent: frame.height * scale, over: viewport.height)
        return Self(scale: scale, offset: CGPoint(x: x - frame.midX, y: y - frame.midY))
    }
}
