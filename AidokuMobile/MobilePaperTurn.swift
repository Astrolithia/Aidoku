import SwiftUI

struct MobilePaperTurn: Identifiable, Equatable {
    enum Phase { case tracking, waiting, returning, settling }
    let id = UUID()
    let from: Int
    let to: Int
    let grip: CGFloat
    var phase: Phase = .waiting
    var forward: Bool { to > from }
}

/// Both readers keep their live, zoomable/selectable content in place beneath
/// two inert faces. Only a successful landing changes the actual reading index.
struct MobilePaperInteraction<Face: View>: ViewModifier {
    @Binding var turn: MobilePaperTurn?
    let enabled: Bool
    var zoomed = false
    let index: Int
    let rtl: Bool
    let size: CGSize
    let insets: EdgeInsets
    let paper: Color
    let ready: Bool
    var failed = false
    let target: (Bool) -> Int?
    let navigate: (Bool) -> Void
    var slideChanged: (CGFloat) -> Void = { _ in }
    var slideEnded: () -> Void = {}
    @ViewBuilder let face: (Int) -> Face

    @GestureState private var dragging = false
    @State private var swipe = MobilePageSwipe()
    @State private var amount: CGFloat = 0
    @State private var pull: CGFloat = 0
    @State private var showWait = false
    @Environment(\.scenePhase) private var scenePhase

    private var landing: UUID? {
        guard let turn else { return nil }
        if turn.phase == .returning || (turn.phase == .waiting && (ready || failed)) { return turn.id }
        return nil
    }

    func body(content: Content) -> some View {
        content
            .contentShape(Rectangle())
            .overlay {
                if let turn, ready, !failed {
                    // Extend just the paper into the safe areas. Keep text, artwork and
                    // page numbers exactly where they were before lifting the edge.
                    let sheet = CGSize(width: size.width + insets.leading + insets.trailing,
                                       height: size.height + insets.top + insets.bottom)
                    ZStack {
                        leaf(turn.forward ? turn.to : turn.from)
                        MobileTurningLeaf(size: sheet, rtl: rtl, paper: paper,
                                          grip: turn.grip, pull: pull,
                                          progress: turn.forward ? amount : 1 - amount,
                                          content: leaf(turn.forward ? turn.from : turn.to))
                    }
                    .frame(width: sheet.width, height: sheet.height)
                    .clipped()
                    .offset(x: (insets.trailing - insets.leading) / 2, y: (insets.bottom - insets.top) / 2)
                    .allowsHitTesting(false)
                    .accessibilityHidden(true)
                } else if showWait && turn != nil {
                    ProgressView().padding().background(.regularMaterial, in: Circle()).allowsHitTesting(false)
                }
            }
            .highPriorityGesture(gesture, including: zoomed ? .subviews : .all)
            .task(id: ready || failed ? nil : turn?.id) {
                showWait = false
                guard turn != nil, !ready, !failed else { return }
                try? await Task.sleep(for: .milliseconds(250))
                if !Task.isCancelled { showWait = true }
            }
            .onChange(of: landing) { _, id in
                if let id, let turn, turn.id == id { settle(turn) }
            }
            .onChange(of: dragging) {
                guard !dragging else { return }
                if turn?.phase == .tracking { turn?.phase = .returning }
                swipe = MobilePageSwipe()
                slideEnded()
            }
            .onChange(of: turn?.id) { if turn == nil { amount = 0; pull = 0 } }
            .onChange(of: index) { cancelDrag() }
            .onChange(of: size) { cancelDrag() }
            .onChange(of: rtl) { cancelDrag() }
            .onChange(of: enabled) { cancelDrag() }
            .onChange(of: zoomed) { cancelDrag() }
            .onChange(of: scenePhase) { if scenePhase != .active { cancelDrag() } }
            .onDisappear { turn = nil; swipe = MobilePageSwipe() }
    }

    private func cancelDrag() {
        if dragging { swipe.cancel() }
        turn = nil
        slideEnded()
    }

    private func leaf(_ page: Int) -> some View {
        face(page)
            .frame(width: size.width, height: size.height)
            .padding(insets)
            .background(paper)
    }

    private var gesture: some Gesture {
        DragGesture(minimumDistance: 8)
            .updating($dragging) { _, active, _ in active = true }
            .onChanged { value in
                guard !zoomed, scenePhase == .active, turn == nil || turn?.phase == .tracking else {
                    swipe.cancel()
                    return
                }
                guard let forward = swipe.track(value.translation, rtl: rtl) else { return }
                let dx = value.translation.width, dy = value.translation.height
                if turn == nil {
                    guard enabled else { slideChanged(dx); return }
                    guard let next = target(forward) else { return }
                    turn = MobilePaperTurn(from: index, to: next,
                                           grip: value.startLocation.y / max(1, size.height), phase: .tracking)
                }
                guard let turn, turn.phase == .tracking else { return }
                amount = MobilePaperFold.fraction(distance: turn.forward != rtl ? -dx : dx, width: size.width)
                pull = dy / max(1, size.height)
            }
            .onEnded { value in
                defer { swipe = MobilePageSwipe() }
                guard !zoomed, scenePhase == .active else { return }
                let direction = swipe.release(translation: value.translation, predicted: value.predictedEndTranslation,
                                              startX: value.startLocation.x, width: size.width, rtl: rtl)
                if let current = turn {
                    guard current.phase == .tracking else { return }
                    turn?.phase = direction == current.forward ? .waiting : .returning
                } else if let forward = direction {
                    // A very short flick can end before its first preview frame.
                    if enabled, let next = target(forward) {
                        turn = MobilePaperTurn(from: index, to: next, grip: value.startLocation.y / max(1, size.height))
                    } else {
                        navigate(forward)
                    }
                }
            }
    }

    private func settle(_ request: MobilePaperTurn) {
        let finish = request.phase == .waiting
        guard ready && !failed else {
            // A cancelled fetch is never a new page. A confirmed failure, on the
            // other hand, must expose the reader's normal retry controls.
            turn = nil
            if finish && failed { navigate(request.forward) }
            return
        }
        turn?.phase = .settling
        let distance = finish ? 1 - amount : amount
        let duration = finish ? 0.13 + 0.21 * distance : 0.12 + 0.15 * distance
        let animation: Animation = amount == 0 ? .timingCurve(0.28, 0.04, 0.26, 1, duration: duration)
                                                : .easeOut(duration: duration)
        withAnimation(animation, completionCriteria: .removed) {
            amount = finish ? 1 : 0
        } completion: {
            guard turn?.id == request.id else { return }
            turn = nil
            if finish { navigate(request.forward) }
        }
    }
}

/// Only the top leaf moves. Its back is a faint mirror of the same ink,
/// with a soft shadow on the lower sheet and a highlight along the roll.
private struct MobileTurningLeaf<Content: View>: View, Animatable {
    let size: CGSize
    let rtl: Bool
    let paper: Color
    let grip: CGFloat
    let pull: CGFloat
    var progress: CGFloat
    let content: Content
    @Environment(\.colorScheme) private var scheme

    var animatableData: CGFloat {
        get { progress }
        set { progress = newValue }
    }

    var body: some View {
        let fold = MobilePaperFold(size: size, progress: progress, rtl: rtl, grip: grip, pull: pull)
        let inside: CGFloat = rtl ? size.width : 0
        let front = Path { path in
            path.move(to: CGPoint(x: inside, y: 0))
            path.addLine(to: fold.top)
            path.addQuadCurve(to: fold.bottom, control: CGPoint(
                x: fold.middle.x + fold.normal.x * fold.width * 0.06, y: fold.middle.y
            ))
            path.addLine(to: CGPoint(x: inside, y: size.height))
            path.closeSubpath()
        }
        let edge = rtl ? size.width - fold.edge : fold.edge
        let back = Path { path in
            path.move(to: CGPoint(x: inside, y: 0))
            path.addLine(to: CGPoint(x: edge, y: 0))
            path.addQuadCurve(to: CGPoint(x: edge, y: size.height),
                              control: CGPoint(x: edge + fold.normal.x * fold.width * 0.14, y: size.height / 2))
            path.addLine(to: CGPoint(x: inside, y: size.height))
            path.closeSubpath()
        }.applying(fold.reflection)
        let dark = scheme == .dark
        let light = dark ? 0.10 : 0.34
        let shadow = dark ? 0.55 : 0.26
        let radius = max(1, fold.width * 0.24)
        ZStack {
            front.fill(.black)
                .shadow(color: .black.opacity(shadow * fold.lift), radius: radius,
                        x: fold.normal.x * radius * 0.55, y: fold.normal.y * radius * 0.55)
            content.clipShape(front)
            ZStack {
                back.fill(paper)
                    .shadow(color: .black.opacity(shadow * fold.lift), radius: radius * 0.77,
                            x: -fold.normal.x * radius * 0.4)
                content.transformEffect(fold.reflection).opacity(0.16).clipShape(back)
                back.fill(LinearGradient(colors: [.black.opacity(0.14), .white.opacity(light),
                                                  .white.opacity(light * 0.27), .clear],
                                         startPoint: point(fold, 0), endPoint: point(fold, -max(1, fold.width))))
            }
            .clipShape(front)
        }
        .frame(width: size.width, height: size.height)
    }

    private func point(_ fold: MobilePaperFold, _ distance: CGFloat) -> UnitPoint {
        UnitPoint(x: (fold.middle.x + fold.normal.x * distance) / max(1, size.width),
                  y: (fold.middle.y + fold.normal.y * distance) / max(1, size.height))
    }
}
