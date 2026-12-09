import SwiftUI

/// The same drawing is used for automatic turns, live drag previews, and release animations.
struct CommunityMangaTurnSurface<Spread: View>: View {
    let turn: CommunityMangaTurn
    let hinge: UnitPoint
    let curlPages: CommunityMangaCurlSurface.Pages?
    let grip: CommunityMangaCurlGeometry.Grip
    let outgoing: Spread
    let incoming: Spread
    let progress: CGFloat

    var body: some View {
        GeometryReader { geometry in
            let movement: CGFloat = turn.travelsLeft ? -1 : 1
            ZStack {
                switch turn.style {
                case .slide:
                    outgoing
                        .offset(x: movement * progress * geometry.size.width)
                    incoming
                        .offset(x: movement * (progress - 1) * geometry.size.width)
                case .pageFlip:
                    if let curlPages {
                        CommunityMangaCurlSurface(pages: curlPages, curlsFromRight: turn.travelsLeft, grip: grip, progress: progress)
                    } else {
                        // A later pass will handle a curl across the spine of a double spread.
                        incoming
                        outgoing
                            .brightness(-0.18 * Double(progress))
                            .rotation3DEffect(
                                .degrees(90 * Double(movement * progress)),
                                axis: (x: 0, y: 1, z: 0),
                                anchor: hinge,
                                perspective: 0.55
                            )
                    }
                }
            }
            .frame(width: geometry.size.width, height: geometry.size.height)
            .background(.background)
            .clipped()
        }
        .allowsHitTesting(false)
        .accessibilityHidden(true)
    }
}

struct CommunityMangaTurnPlayback<Surface: View>: View {
    let from: CGFloat
    let to: CGFloat
    let duration: Double
    let onFinish: () -> Void
    @ViewBuilder let surface: (CGFloat) -> Surface

    @State private var fraction: CGFloat = 0

    var body: some View {
        surface(from + (to - from) * fraction)
            .task {
                await Task.yield()
                guard !Task.isCancelled else { return }
                let time = max(0.1, duration * abs(Double(to - from)))
                withAnimation(.easeInOut(duration: time), completionCriteria: .removed) {
                    fraction = 1
                } completion: {
                    onFinish()
                }
            }
    }
}
