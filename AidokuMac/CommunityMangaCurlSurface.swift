import AppKit
import CoreGraphics
import SwiftUI

/// Draws the old face, the exposed new page, and the curved paper back in the fitted image area.
struct CommunityMangaCurlSurface: View, Animatable {
    struct Pages {
        let outgoing: NSImage
        let incoming: NSImage
    }

    let pages: Pages
    let curlsFromRight: Bool
    let grip: CommunityMangaCurlGeometry.Grip
    var progress: CGFloat

    var animatableData: CGFloat {
        get { progress }
        set { progress = newValue }
    }

    var body: some View {
        Canvas { context, size in
            let oldImage = context.resolve(Image(nsImage: pages.outgoing))
            let newImage = context.resolve(Image(nsImage: pages.incoming))
            let oldRect = CommunityMangaCurlGeometry.fittedRect(imageSize: pages.outgoing.size, in: size)
            let newRect = CommunityMangaCurlGeometry.fittedRect(imageSize: pages.incoming.size, in: size)
            if progress <= 0 {
                context.draw(oldImage, in: oldRect)
            } else if progress >= 1 || oldRect.isEmpty || newRect.isEmpty {
                context.draw(newImage, in: newRect)
            } else if let fold = CommunityMangaCurlGeometry(rect: oldRect, progress: progress, curlsFromRight: curlsFromRight, grip: grip) {
                drawFold(fold, oldImage: oldImage, newImage: newImage, newRect: newRect, size: size, in: context)
            } else {
                context.draw(newImage, in: newRect)
            }
        }
    }

    private func drawFold(
        _ fold: CommunityMangaCurlGeometry,
        oldImage: GraphicsContext.ResolvedImage,
        newImage: GraphicsContext.ResolvedImage,
        newRect: CGRect,
        size: CGSize,
        in context: GraphicsContext
    ) {
        let sheet = Path(fold.rect)
        let front = Path { path in
            path.move(to: fold.crease.start)
            path.addQuadCurve(to: fold.crease.end, control: fold.crease.control)
            for point in fold.frontSide { path.addLine(to: point) }
            path.closeSubpath()
        }
        let back = Path { path in
            path.move(to: fold.crease.start)
            path.addQuadCurve(to: fold.crease.end, control: fold.crease.control)
            path.addLine(to: fold.paperEdge.end)
            path.addQuadCurve(to: fold.paperEdge.start, control: fold.paperEdge.control)
            path.closeSubpath()
        }
        let center = fold.crease.midpoint
        let lighting = max(1, fold.foldWidth)

        // A differently sized next page should not suddenly appear in the gutters on the first frame.
        if !fold.rect.contains(newRect) {
            var outside = Path(CGRect(origin: .zero, size: size))
            outside.addRect(fold.rect)
            var gutter = context
            gutter.clip(to: outside, style: FillStyle(eoFill: true))
            gutter.opacity = Double(progress * progress * (3 - 2 * progress))
            gutter.draw(newImage, in: newRect)
        }

        var onSheet = context
        onSheet.clip(to: sheet)
        onSheet.draw(newImage, in: newRect)

        var exposed = onSheet
        exposed.clip(to: front, options: .inverse)
        exposed.fill(sheet, with: .linearGradient(
            Gradient(colors: [.black.opacity(0.20), .black.opacity(0.045), .clear]),
            startPoint: fold.alongNormal(from: center, distance: -lighting * 0.3),
            endPoint: fold.alongNormal(from: center, distance: lighting * 1.15)
        ))

        var face = onSheet
        face.clip(to: front)
        face.draw(oldImage, in: fold.rect)
        face.fill(sheet, with: .linearGradient(
            Gradient(colors: [.clear, .black.opacity(0.13)]),
            startPoint: fold.alongNormal(from: center, distance: -lighting * 1.35),
            endPoint: center
        ))

        var paper = onSheet
        paper.clip(to: back)
        paper.fill(sheet, with: .color(Color(white: 0.94)))
        var ink = paper
        ink.opacity = 0.10
        ink.concatenate(reflection(for: fold))
        ink.draw(oldImage, in: fold.rect)
        paper.fill(sheet, with: .linearGradient(
            Gradient(stops: [
                .init(color: .black.opacity(0.09), location: 0),
                .init(color: .clear, location: 0.25),
                .init(color: .white.opacity(0.52), location: 0.48),
                .init(color: .black.opacity(0.13), location: 1)
            ]),
            startPoint: fold.paperEdge.midpoint,
            endPoint: center
        ))
    }

    private func reflection(for fold: CommunityMangaCurlGeometry) -> CGAffineTransform {
        let origin = fold.reflect(.zero)
        let x = fold.reflect(CGPoint(x: 1, y: 0))
        let y = fold.reflect(CGPoint(x: 0, y: 1))
        return CGAffineTransform(a: x.x - origin.x, b: x.y - origin.y, c: y.x - origin.x, d: y.y - origin.y, tx: origin.x, ty: origin.y)
    }
}
