import AppKit
import CoreGraphics
import SwiftUI

/// Draws the old face, the exposed new page, and the curved paper back in the fitted image area.
struct CommunityPageCurlSurface: View, Animatable {
    struct Pages {
        let outgoing: [NSImage]
        let incoming: [NSImage]
    }

    private struct Spread {
        let layout: CommunityMangaSpreadLayout
        let images: [GraphicsContext.ResolvedImage]

        init?(_ pages: [NSImage], in size: CGSize, displayScale: CGFloat, horizontalMargin: CGFloat, context: GraphicsContext) {
            guard let layout = CommunityMangaSpreadLayout(
                sizes: pages.map(\.size),
                viewport: size,
                displayScale: displayScale,
                horizontalMargin: horizontalMargin
            ) else { return nil }
            self.layout = layout
            images = pages.map { context.resolve(Image(nsImage: $0)) }
        }

        var artwork: Path {
            Path { path in
                for rect in layout.pageRects { path.addRect(rect) }
            }
        }

        func draw(in context: GraphicsContext) {
            for (image, rect) in zip(images, layout.pageRects) { context.draw(image, in: rect) }
        }
    }

    struct Palette {
        static let paper = Self(back: Color(white: 0.94), highlightOpacity: 0.52)
        static let darkPaper = Self(back: Color(white: 0.20), highlightOpacity: 0.12)

        let back: Color
        let highlightOpacity: Double
    }

    @Environment(\.displayScale) private var displayScale
    let pages: Pages
    let curlsFromRight: Bool
    let grip: CommunityMangaCurlGeometry.Grip
    var progress: CGFloat
    var palette: Palette = .paper
    var horizontalMargin: CGFloat = 0

    var animatableData: CGFloat {
        get { progress }
        set { progress = newValue }
    }

    var body: some View {
        Canvas { context, size in
            let oldSpread = Spread(pages.outgoing, in: size, displayScale: displayScale, horizontalMargin: horizontalMargin, context: context)
            let newSpread = Spread(pages.incoming, in: size, displayScale: displayScale, horizontalMargin: horizontalMargin, context: context)
            if progress <= 0 || newSpread == nil {
                oldSpread?.draw(in: context)
            } else if let newSpread {
                if progress < 1, let oldSpread,
                   let fold = CommunityMangaCurlGeometry(rect: oldSpread.layout.bounds, progress: progress,
                                                         curlsFromRight: curlsFromRight, grip: grip) {
                    drawFold(fold, outgoing: oldSpread, incoming: newSpread, size: size, in: context)
                } else {
                    newSpread.draw(in: context)
                }
            }
        }
    }

    private func drawFold(
        _ fold: CommunityMangaCurlGeometry,
        outgoing: Spread,
        incoming: Spread,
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
        if !fold.rect.contains(incoming.layout.bounds) {
            var outside = Path(CGRect(origin: .zero, size: size))
            outside.addRect(fold.rect)
            var gutter = context
            gutter.clip(to: outside, style: FillStyle(eoFill: true))
            gutter.opacity = Double(progress * progress * (3 - 2 * progress))
            incoming.draw(in: gutter)
        }

        var onSheet = context
        onSheet.clip(to: sheet)

        var exposed = onSheet
        exposed.clip(to: front, options: .inverse)
        exposed.clip(to: incoming.artwork)
        incoming.draw(in: exposed)
        exposed.fill(sheet, with: .linearGradient(
            Gradient(colors: [.black.opacity(0.20), .black.opacity(0.045), .clear]),
            startPoint: fold.alongNormal(from: center, distance: -lighting * 0.3),
            endPoint: fold.alongNormal(from: center, distance: lighting * 1.15)
        ))

        let artwork = outgoing.artwork
        var face = onSheet
        face.clip(to: artwork)
        face.clip(to: front)
        outgoing.draw(in: face)
        face.fill(sheet, with: .linearGradient(
            Gradient(colors: [.clear, .black.opacity(0.13)]),
            startPoint: fold.alongNormal(from: center, distance: -lighting * 1.35),
            endPoint: center
        ))

        var paper = onSheet
        paper.clip(to: artwork)
        paper.clip(to: back)
        paper.fill(sheet, with: .color(palette.back))
        var ink = paper
        ink.opacity = 0.10
        ink.concatenate(reflection(for: fold))
        outgoing.draw(in: ink)
        paper.fill(sheet, with: .linearGradient(
            Gradient(stops: [
                .init(color: .black.opacity(0.09), location: 0),
                .init(color: .clear, location: 0.25),
                .init(color: .white.opacity(palette.highlightOpacity), location: 0.48),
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
