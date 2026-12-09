import Foundation
#if canImport(CoreGraphics)
import CoreGraphics
#endif

@main
struct CommunityImageZoomChecks {
    static func main() throws {
        let frame = CGRect(x: 100, y: 0, width: 200, height: 400)
        let viewport = CGSize(width: 400, height: 400)
        let pointer = CGPoint(x: 200, y: 140)
        let base = CommunityImageZoom()
        let zoomed = base.scaled(to: 2, at: pointer, frame: frame, viewport: viewport)
        let image = zoomed.transformedFrame(frame)
        try expect(image == CGRect(x: 0, y: -140, width: 400, height: 800), "2x zoom keeps the same image point under the pointer")
        let clamped = zoomed.panned(by: CGSize(width: 800, height: -800), frame: frame, viewport: viewport).transformedFrame(frame)
        try expect(clamped.minX == 0 && clamped.maxY == viewport.height, "panning reaches the image edge but cannot go past it")
        let reverse = zoomed.panned(by: CGSize(width: -800, height: 800), frame: frame, viewport: viewport).transformedFrame(frame)
        try expect(reverse.minX == 0 && reverse.minY == 0, "panning clamps both directions")
        try expect(zoomed.scaled(to: 0.2, at: pointer, frame: frame, viewport: viewport) == base,
                   "reset returns to fit with no lingering offset")
        try expect(zoomed.scaled(to: 99, at: pointer, frame: frame, viewport: viewport).scale == 4,
                   "zoom caps at four times the fitted image")
        let precise = base.wheeled(by: 1, precise: true, at: pointer, frame: frame, viewport: viewport)
        let wheel = base.wheeled(by: 1, precise: false, at: pointer, frame: frame, viewport: viewport)
        try expect(precise.scale > 1 && wheel.scale > precise.scale, "smooth and stepped scrolling both zoom with suitable sensitivity")
        try expect(wheel.wheeled(by: -1, precise: false, at: pointer, frame: frame, viewport: viewport) == base,
                   "scrolling back down reverses zoom to the fitted image")
        try expect(base.wheeled(by: .nan, precise: true, at: pointer, frame: frame, viewport: viewport) == base,
                   "invalid wheel values do not change zoom")
        print("Community image zoom checks passed")
    }

    private static func expect(_ matches: Bool, _ reason: String) throws {
        if !matches { throw Failure(reason: reason) }
    }

    private struct Failure: Error, CustomStringConvertible {
        let reason: String
        var description: String { reason }
    }
}
