import CoreGraphics
import Foundation

@main
struct MobilePaperFoldChecks {
    static func main() {
        checkEdgeDrag()
        for size in [CGSize(width: 402, height: 874), CGSize(width: 932, height: 430)] {
            for p in stride(from: CGFloat(0), through: 1, by: 0.05) {
                for grip in [CGFloat(0), 0.2, 0.5, 0.9, 1] {
                    let left = MobilePaperFold(size: size, progress: p, rtl: false, grip: grip, pull: 0.12)
                    let right = MobilePaperFold(size: size, progress: p, rtl: true, grip: grip, pull: 0.12)
                    precondition(abs(left.top.x + right.top.x - size.width) < 0.001)
                    precondition(abs(left.bottom.x + right.bottom.x - size.width) < 0.001)
                    for fold in [left, right] {
                        for point in [fold.top, fold.middle, fold.bottom] {
                            let fixed = point.applying(fold.reflection)
                            precondition(hypot(fixed.x - point.x, fixed.y - point.y) < 0.001)
                        }
                        let original = CGPoint(x: 125, y: 220)
                        let twice = original.applying(fold.reflection).applying(fold.reflection)
                        precondition(hypot(twice.x - original.x, twice.y - original.y) < 0.001)
                        precondition((0...size.width).contains(fold.edge))
                    }
                }
            }
            for p in [CGFloat(0), 1] {
                let fold = MobilePaperFold(size: size, progress: p, rtl: false, grip: 0.9, pull: -0.26)
                precondition(abs(fold.top.x - size.width * (1 - p)) < 0.001 && fold.width < 0.001)
            }
        }
        for width: CGFloat in [375, 400, 590, 834, 1194, 1376] {
            for rtl in [false, true] {
                for start in [width * 0.18, width / 2, width * 0.82] {
                    for sign: CGFloat in [-1, 1] {
                        let expected = (sign < 0) != rtl
                        func result(_ dx: CGFloat, _ predicted: CGFloat, dy: CGFloat = 0,
                                    peak: CGFloat = 10, cancel: Bool = false) -> Bool? {
                            var swipe = MobilePageSwipe()
                            precondition(swipe.track(CGSize(width: sign * peak, height: 4), rtl: rtl) == expected)
                            if cancel { swipe.cancel() }
                            return swipe.release(translation: CGSize(width: sign * dx, height: dy),
                                                 predicted: CGSize(width: sign * predicted, height: dy),
                                                 startX: start, width: width, rtl: rtl)
                        }
                        // Both hands, both directions, with identical physical gestures on wide iPads.
                        precondition(result(44, 44, dy: 38) == expected)
                        precondition(result(18, 85, dy: 12) == expected)
                        precondition(result(68, 70) == expected) // formerly rejected by the width-based rule
                        precondition(result(12, 300) == nil && result(22, 23) == nil)
                        precondition(result(52, 130, dy: 92) == nil)
                        precondition(result(60, 60, peak: 110) == nil)
                        precondition(result(65, 10, peak: 65) == nil)
                        precondition(result(-60, -120) == nil)
                        precondition(result(55, 95, cancel: true) == nil)
                    }
                }
                var vertical = MobilePageSwipe()
                precondition(vertical.track(CGSize(width: 6, height: 35), rtl: rtl) == nil)
                precondition(vertical.release(translation: CGSize(width: 60, height: 42), predicted: CGSize(width: 180, height: 42),
                                              startX: width / 2, width: width, rtl: rtl) == nil)
                for sign: CGFloat in [-1, 1] {
                    var nearEdge = MobilePageSwipe()
                    let short = CGSize(width: sign * 26, height: 6)
                    precondition(nearEdge.release(translation: short, predicted: short, startX: sign < 0 ? 48 : width - 48,
                                                  width: width, rtl: rtl) == ((sign < 0) != rtl))
                }
            }
            var last: CGFloat = 0
            for step in 0...100 {
                let fraction = MobilePaperFold.fraction(distance: CGFloat(step) * width / 100, width: width)
                precondition(fraction >= last && fraction < 1)
                last = fraction
            }
        }
        print("Paper fold checks passed: geometry, both hands, LTR/RTL, short drags, flicks, vertical veto and cancellation")
    }

    static func checkEdgeDrag() {
        for size in [CGSize(width: 1194, height: 834), CGSize(width: 834, height: 1194),
                     CGSize(width: 507, height: 768), CGSize(width: 1366, height: 1024)] {
            let w = size.width, h = size.height
            for rtl in [false, true] {
                for fromLeft in [false, true] {
                    let forward = fromLeft == rtl
                    let start: CGFloat = fromLeft ? 32 : w - 32
                    let sign: CGFloat = fromLeft ? 1 : -1
                    let edge = MobileEdgeDrag(startX: start, width: w, forward: forward, rtl: rtl)!
                    precondition(edge.fromLeft == fromLeft && edge.inset == 32)
                    precondition(MobileEdgeDrag(startX: start, width: w, forward: !forward, rtl: rtl) == nil)
                    precondition(MobileEdgeDrag(startX: w / 2, width: w, forward: forward, rtl: rtl) == nil)
                    precondition(edge.progress(dx: -sign * 12, width: w) == 0)
                    var last: CGFloat = 0
                    for distance in 0...Int(w) {
                        let p = edge.progress(dx: sign * CGFloat(distance), width: w)
                        precondition(p >= last && p <= 0.5)
                        last = p
                    }
                    let p = edge.progress(dx: sign * 140, width: w)
                    let fold = MobilePaperFold(size: size, progress: p, rtl: fromLeft, grip: 0.5, pull: 0, edgeDrag: true)
                    let freeEdge = CGPoint(x: fromLeft ? 0 : w, y: h / 2).applying(fold.reflection)
                    precondition(abs(freeEdge.x - (start + sign * 140)) < 0.001)
                    for y: CGFloat in [0, 0.2, 0.8, 1] {
                        let corner = MobilePaperFold(size: size, progress: p, rtl: fromLeft, grip: y, pull: 0, edgeDrag: true)
                        let crease = corner.top.x + (corner.bottom.x - corner.top.x) * y
                        precondition(abs(crease - fold.middle.x) < 0.001 && corner.edge == w)
                        precondition(abs(corner.top.x - corner.bottom.x) > 1)
                    }
                    var swipe = MobilePageSwipe()
                    precondition(swipe.track(CGSize(width: sign * 140, height: 10), rtl: rtl) == forward)
                    let returned = CGSize(width: sign * 76, height: 2)
                    precondition(swipe.release(translation: returned, predicted: returned, startX: start, width: w, rtl: rtl) == nil)
                    precondition(edge.progress(dx: 0, width: w) == 0)
                }
            }
        }
        print("iPad edge curls passed: left/right grip, free-edge tracking, corner folds, RTL, split view and pullback")
    }
}
