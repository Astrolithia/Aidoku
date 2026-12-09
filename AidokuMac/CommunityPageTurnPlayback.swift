import SwiftUI

struct CommunityPageTurnPlayback<Surface: View>: View {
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
