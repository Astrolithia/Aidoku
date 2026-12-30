import SwiftUI

/// The same drawing is used for automatic turns, live drag previews, and release animations.
struct CommunityMangaTurnSurface<Spread: View>: View {
    let turn: CommunityMangaTurn
    let curlPages: CommunityPageCurlSurface.Pages?
    let grip: CommunityMangaCurlGeometry.Grip
    let outgoing: Spread
    let incoming: Spread
    let progress: CGFloat
    let paperColor: Color
    var horizontalMargin: CGFloat = 0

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
                        CommunityPageCurlSurface(
                            pages: curlPages,
                            curlsFromRight: turn.travelsLeft,
                            grip: grip,
                            progress: progress,
                            horizontalMargin: horizontalMargin
                        )
                    } else {
                        incoming
                    }
                }
            }
            .frame(width: geometry.size.width, height: geometry.size.height)
            .background(paperColor)
            .clipped()
        }
        .allowsHitTesting(false)
        .accessibilityHidden(true)
    }
}
