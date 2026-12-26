import Foundation

@main
struct MobileBannerLayoutChecks {
    static func main() {
        for width: CGFloat in [320, 375, 393, 430, 510, 600, 639, 640, 744, 834, 930, 1024, 1194, 1210, 1366, 1600] {
            for aspect: CGFloat in [1.5, 1.9, 2, 2.25] {
                for count in [0, 1, 2, 3, 7, 15] {
                    let pad = MobileBannerLayout(width: width, aspect: aspect, count: count, isPad: true)
                    precondition(pad.imageHeight > 0 && pad.imageHeight <= 224)
                    precondition(abs(pad.imageWidth / aspect - pad.imageHeight) <= 0.5)
                    precondition(pad.sideMargin >= 16 && (0...count).contains(pad.positions))
                    if count > 0 {
                        let visible = count - pad.positions + 1
                        let strip = CGFloat(visible) * pad.cardWidth + CGFloat(visible - 1) * MobileBannerLayout.spacing
                        precondition(abs(strip + pad.sideMargin * 2 - width) < 0.001)
                        if width >= 744 && count >= 2 { precondition(visible >= 2) }
                        if width >= 1194 && count >= 3 { precondition(visible >= 3) }
                        if width <= 430 { precondition(visible == 1) }
                    }
                    let phone = MobileBannerLayout(width: width, aspect: aspect, count: count, isPad: false)
                    precondition(phone.positions == count && phone.sideMargin == 16)
                    precondition(phone.cardWidth == width - 32 - (count > 1 ? 24 : 0))
                    precondition(phone.imageHeight == ((phone.cardWidth - 12) / aspect).rounded())
                }
            }
        }
        print("PASS: banner bounds, aspect, complete rows, reachable scroll positions and iPhone sizing")
    }
}
