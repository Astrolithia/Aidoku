#if canImport(CoreImage)
import CoreGraphics
import CoreImage
import ImageIO
#endif

nonisolated enum CommunityPageRotation: Int, Sendable {
    case original, clockwise, upsideDown, counterclockwise

    var turnedClockwise: Self { Self(rawValue: (rawValue + 1) % 4)! }
    var turnedCounterclockwise: Self { Self(rawValue: (rawValue + 3) % 4)! }

    var swapsAxes: Bool { self == .clockwise || self == .counterclockwise }

#if canImport(CoreImage)
    private var orientation: CGImagePropertyOrientation {
        switch self {
        case .original: .up
        case .clockwise: .right
        case .upsideDown: .down
        case .counterclockwise: .left
        }
    }

    private static let context = CIContext()

    @concurrent func pixels(from original: CGImage) async -> CGImage? {
        if Task.isCancelled { return nil }
        if self == .original { return original }
        let page = CIImage(cgImage: original).oriented(orientation)
        return Self.context.createCGImage(page, from: page.extent)
    }
#endif
}
