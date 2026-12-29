import CoreGraphics
import Foundation

/// A physical edge drag always lifts the current sheet from the touched side.
/// Ordinary page-flip transitions run the earlier sheet backwards on return.
nonisolated struct MobilePaperFold {
    let top: CGPoint
    let bottom: CGPoint
    let edge: CGFloat
    let reflection: CGAffineTransform
    let width: CGFloat
    let normal: CGPoint
    let middle: CGPoint
    let lift: CGFloat

    init(size: CGSize, progress: CGFloat, rtl: Bool, grip: CGFloat, pull: CGFloat, edgeDrag: Bool = false) {
        let w = max(1, size.width), h = max(1, size.height)
        let p = min(max(progress, 0), 1)
        let side: CGFloat = rtl ? -1 : 1
        let y = min(max(grip, 0), 1)
        let envelope = sin(CGFloat.pi * p)
        let span = min(w, h)
        // Pulling near a corner fans the fold out into a wedge. At mid-height
        // even a nearly horizontal drag leaves a narrow strip of visible paper.
        let lean = min(max((0.5 - y) * 1.10 + pull * 1.85, -0.74), 0.74)
        let dx = span * lean * envelope
        // Pin the crease at the grip height for a direct edge manipulation.
        let cx = w * (1 - p) + (0.5 - y) * dx * (edgeDrag ? 1 : 0.48)
        let x = rtl ? w - cx : cx
        let length = hypot(h, dx)
        let nx = side * h / length, ny = -dx / length
        let d = nx * x + ny * h / 2
        top = CGPoint(x: x - side * dx / 2, y: 0)
        bottom = CGPoint(x: x + side * dx / 2, y: h)
        middle = CGPoint(x: x, y: h / 2)
        normal = CGPoint(x: nx, y: ny)
        reflection = CGAffineTransform(a: 1 - 2 * nx * nx, b: -2 * nx * ny,
                                       c: -2 * nx * ny, d: 1 - 2 * ny * ny,
                                       tx: 2 * nx * d, ty: 2 * ny * d)
        width = span * (0.162 + abs(lean) * 0.075) * envelope
        // Reflect the entire lifted portion, not just the narrow decorative roll.
        edge = edgeDrag ? w : min(w, max(0, cx + width))
        lift = min(1, envelope * 3)
    }

    static func fraction(distance: CGFloat, width: CGFloat) -> CGFloat {
        let p = min(max(distance / max(1, width), 0), 1)
        // A short thumb drag should visibly lift a wide sheet, without snapping
        // to a fully turned page at the (much shorter) release threshold.
        let boost = min(1, max(0, width / 600 - 1))
        return min(p + boost * p * (1 - p), 0.995)
    }
}

/// Only an inward drag from the outer margin gets the iPad edge animation.
/// `forward` is a reading direction; the physical side need not match it.
nonisolated struct MobileEdgeDrag: Equatable {
    static let preferenceKey = "reader.mobile.padEdgeCurl"
    let fromLeft: Bool
    let inset: CGFloat

    init?(startX: CGFloat, width: CGFloat, forward: Bool, rtl: Bool) {
        guard width > 0 else { return nil }
        fromLeft = forward == rtl
        inset = fromLeft ? startX : width - startX
        let margin = min(width / 4, min(96, max(44, width * 0.08)))
        guard inset >= 0, inset <= margin else { return nil }
    }

    func progress(dx: CGFloat, width: CGFloat) -> CGFloat {
        guard width > 0 else { return 0 }
        let travel = max(0, fromLeft ? dx : -dx)
        // The reflected free edge moves twice as far as the crease. Ease in the
        // initial finger inset so the sheet doesn't jump on the first sample.
        let reach = travel + inset * min(1, travel / 48)
        return min(0.5, reach / (2 * width))
    }
}

/// One physical drag, shared by paper, slide and instant navigation. The start
/// side can shorten the available travel, but never determines page direction.
nonisolated struct MobilePageSwipe {
    private var leftward: Bool?
    private var peak: CGFloat = 0
    private var cancelled = false

    mutating func cancel() { cancelled = true }

    mutating func track(_ translation: CGSize, rtl: Bool) -> Bool? {
        guard !cancelled else { return nil }
        let dx = translation.width, dy = translation.height
        if leftward == nil {
            // Allow a thumb's curved path; don't turn a vertical drag into a
            // page change just because it hooks sideways near the end.
            if abs(dy) >= 28 && abs(dy) > abs(dx) * 2 { cancel(); return nil }
            guard abs(dx) >= 8, abs(dx) >= abs(dy) * 0.85 else { return nil }
            leftward = dx < 0
        }
        guard let leftward else { return nil }
        peak = max(peak, leftward ? -dx : dx)
        return leftward != rtl
    }

    mutating func release(translation: CGSize, predicted: CGSize, startX: CGFloat, width: CGFloat, rtl: Bool) -> Bool? {
        guard width > 0, let forward = track(translation, rtl: rtl), let leftward else { return nil }
        let distance = leftward ? -translation.width : translation.width
        let projected = leftward ? -predicted.width : predicted.width
        guard distance >= 16, distance >= abs(translation.height) * 0.85 else { return nil }

        // Pulling back cancels even after a pause (zero release velocity).
        let retreat = min(48, max(16, peak * 0.3))
        if peak - distance >= retreat || projected < distance - 32 { return nil }

        let room = leftward ? startX : width - startX
        let threshold = min(44, max(24, room * 0.45))
        let flick = projected >= 64 && projected >= abs(predicted.height) * 0.75
        return distance >= threshold || flick ? forward : nil
    }
}
