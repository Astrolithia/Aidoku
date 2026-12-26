import CoreGraphics
import Foundation

/// Physical sheet coordinates: progress is the fraction of the *earlier* page
/// that has rolled away. Going back runs the same sheet in reverse, not a
/// different sheet hinged on the other side of the display.
nonisolated struct MobilePaperFold {
    let top: CGPoint
    let bottom: CGPoint
    let edge: CGFloat
    let reflection: CGAffineTransform
    let width: CGFloat
    let normal: CGPoint
    let middle: CGPoint
    let lift: CGFloat

    init(size: CGSize, progress: CGFloat, rtl: Bool, grip: CGFloat, pull: CGFloat) {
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
        let cx = w * (1 - p) + (0.5 - y) * dx * 0.48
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
        edge = min(w, max(0, cx + width))
        lift = min(1, envelope * 3)
    }

    static func fraction(distance: CGFloat, width: CGFloat) -> CGFloat {
        min(max(distance / max(1, width), 0), 0.995)
    }

    static func commits(distance: CGFloat, predicted: CGFloat, width: CGFloat) -> Bool {
        guard width > 0, distance > 10 else { return false }
        // A flick can finish a short turn, but a deliberate pull back takes
        // precedence over the distance reached earlier in the gesture.
        if predicted < distance - width * 0.18 && distance < width * 0.72 { return false }
        return distance >= width * 0.34 || (distance >= 22 && predicted >= width * 0.54)
    }
}
