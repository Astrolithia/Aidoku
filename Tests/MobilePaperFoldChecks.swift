import Foundation

@main
struct MobilePaperFoldChecks {
    static func main() {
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
        precondition(MobilePaperFold.commits(distance: 165, predicted: 165, width: 400))
        precondition(MobilePaperFold.commits(distance: 44, predicted: 300, width: 400))
        precondition(!MobilePaperFold.commits(distance: 165, predicted: 40, width: 400))
        precondition(!MobilePaperFold.commits(distance: 68, predicted: 70, width: 400))
        precondition(!MobilePaperFold.commits(distance: -60, predicted: -120, width: 400))
        print("Paper fold checks passed: mirror, endpoints, crease, drag, flick and reversal")
    }
}
