import SwiftUI

/// Keep the old page on top until the new image or text is ready. Changing the
/// contents of a UIKit view in place doesn't itself create a SwiftUI transition.
struct MobilePageTransition<Previous: View>: ViewModifier {
    @Binding var turn: CommunityMangaTurn?
    let ready: Bool
    let paper: Color
    var dragOffset: CGFloat = 0
    @ViewBuilder let previous: (ClosedRange<Int>) -> Previous

    @State private var playback: UUID?
    @State private var showProgress = false

    func body(content: Content) -> some View {
        let left = turn?.travelsLeft == true
        let sliding = turn?.style == .slide
        let playing = playback != nil
        let edge = UnitPoint(x: left ? 0 : 1, y: 0.5)
        let drag = playing ? 0 : dragOffset
        let sign: CGFloat = left ? -1 : 1

        GeometryReader { proxy in
            content
                .frame(width: proxy.size.width, height: proxy.size.height)
                .offset(x: sliding && !playing ? drag - sign * proxy.size.width : drag)
                .overlay {
                    if let turn {
                        previous(turn.from)
                            .frame(width: proxy.size.width, height: proxy.size.height)
                            .background(paper)
                            .overlay(Color.black.opacity(!sliding && playing ? 0.28 : 0))
                            .rotation3DEffect(
                                .degrees(!sliding && playing ? (left ? 90 : -90) : 0),
                                axis: (x: 0, y: 1, z: 0), anchor: edge, perspective: 0.65
                            )
                            .offset(x: sliding && playing ? sign * proxy.size.width : drag)
                            .allowsHitTesting(false)
                            .accessibilityHidden(true)
                        if !ready && showProgress {
                            ProgressView().padding().background(.regularMaterial, in: Circle())
                        }
                    }
                }
                .clipped()
                .task(id: ready ? nil : turn) {
                    showProgress = false
                    guard turn != nil, !ready else { return }
                    try? await Task.sleep(for: .milliseconds(250))
                    if !Task.isCancelled { showProgress = true }
                }
                .onChange(of: ready ? turn : nil) { _, next in
                    playback = nil
                    guard let next else { return }
                    let id = UUID()
                    withAnimation(.easeInOut(duration: next.style == .slide ? 0.28 : 0.4), completionCriteria: .removed) {
                        playback = id
                    } completion: {
                        guard playback == id, turn == next else { return }
                        playback = nil
                        turn = nil
                    }
                }
        }
    }
}
