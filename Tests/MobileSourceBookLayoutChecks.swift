import CoreGraphics

@main
struct MobileSourceBookLayoutChecks {
    static func main() {
        let cases: [(CGFloat, Int)] = [
            (320, 2), (507, 2), (599, 2), (600, 3), (744, 3), (799, 3),
            (800, 4), (834, 4), (1024, 4), (1079, 4), (1080, 5), (1194, 5), (1366, 5)
        ]
        for (width, expected) in cases {
            let pad = MobileSourceBookLayout(width: width, isPad: true)
            precondition(pad.columns == expected)
            let phone = MobileSourceBookLayout(width: width, isPad: false)
            precondition(phone.columns == 2 && phone.shelfCardWidth == 152)
            precondition(phone.spacing == 12 && phone.rowSpacing == 14 && phone.sideMargin == 16)
        }
        for width in 320...1440 {
            let pad = MobileSourceBookLayout(width: CGFloat(width), isPad: true)
            let occupied = CGFloat(pad.columns) * pad.shelfCardWidth + CGFloat(pad.columns - 1) * pad.spacing
            precondition(abs(occupied + 2 * pad.sideMargin - CGFloat(width)) < 0.001)
            precondition((2...5).contains(pad.columns))
            if width >= 600 { precondition(pad.shelfCardWidth - 16 >= 160) }
        }
        // 11-inch landscape: same 8 pt padding inside each side of the card.
        let landscape = MobileSourceBookLayout(width: 1194, isPad: true)
        let previousCover: CGFloat = (1194 - 32 - 6 * 22) / 7 - 16
        let newCover = landscape.shelfCardWidth - 16
        precondition(newCover > previousCover * 1.5)
        print("Source book layout passed: 1194 pt, 7 → \(landscape.columns) columns, cover \(previousCover) → \(newCover) pt; split widths and phone defaults checked")
    }
}
