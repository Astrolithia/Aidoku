import SwiftUI

/// Renders two decoded spreads without taking focus or changing the interactive reader underneath.
struct CommunityMangaTurnOverlay<Spread: View>: View {
    let turn: CommunityMangaTurn
    let hinge: UnitPoint
    let outgoing: Spread
    let incoming: Spread
    let onFinish: () -> Void

    @State private var progress: CGFloat = 0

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
            .frame(width: geometry.size.width, height: geometry.size.height)
            .background(.background)
            .clipped()
        }
        .allowsHitTesting(false)
        .accessibilityHidden(true)
        .task {
            await Task.yield()
            guard !Task.isCancelled else { return }
            let duration = turn.style == .slide ? 0.22 : 0.36
            withAnimation(.easeInOut(duration: duration), completionCriteria: .removed) {
                progress = 1
            } completion: {
                onFinish()
            }
        }
    }
}
