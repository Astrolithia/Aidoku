import AppKit
import CoreGraphics
import SwiftUI

struct CommunityNovelEdgeDrag {
    let id = UUID()
    let side: CommunityMangaTurnInput.Side
    let turn: CommunityNovelPageTurn
    var progress: CGFloat = 0
    var grip: CommunityMangaCurlGeometry.Grip = .centered
    var returning = false
}

struct CommunityNovelPageSurface: NSViewRepresentable {
    let text: NSAttributedString
    let range: NSRange
    let typography: CommunityNovelPreferences.Typography
    let animates: Bool
    let turn: CommunityNovelPageTurn?
    let edgeDrag: CommunityNovelEdgeDrag?
    let onDragFinished: (UUID) -> Void
    let onContentClick: () -> Void

    func makeNSView(context: Context) -> Surface { Surface(frame: .zero) }

    func updateNSView(_ view: Surface, context: Context) {
        view.reader.onContentClick = onContentClick
        view.present(text, range: range, typography: typography, turn: animates ? turn : nil,
                     drag: animates ? edgeDrag : nil, onDragFinished: onDragFinished)
    }

    final class Surface: NSView {
        private struct Preview {
            var drag: CommunityNovelEdgeDrag
            let pages: CommunityPageCurlSurface.Pages
        }

        let reader = CommunityNovelTextLayout.makeTextView(inset: .zero)
        private let overlay = CurlOverlay(rootView: CurlPlayback(turn: nil))
        private var activeTurnID: UUID?
        private var displayedRange: NSRange?
        private var typography: CommunityNovelPreferences.Typography?
        private var preview: Preview?
        private var failedDragID: UUID?

        override init(frame: NSRect) {
            super.init(frame: frame)
            reader.drawsBackground = true
            reader.backgroundColor = .textBackgroundColor
            overlay.sizingOptions = []
            overlay.isHidden = true
            overlay.setAccessibilityElement(false)
            addSubview(reader)
            addSubview(overlay)
        }

        required init?(coder: NSCoder) { nil }

        override func layout() {
            super.layout()
            if reader.bounds.size != bounds.size { stopAnimation() }
            reader.frame = bounds
            overlay.frame = bounds
        }

        override func viewDidMoveToWindow() {
            super.viewDidMoveToWindow()
            if window == nil { stopAnimation() }
        }

        override func viewDidChangeEffectiveAppearance() {
            super.viewDidChangeEffectiveAppearance()
            stopAnimation()
        }

        func present(
            _ text: NSAttributedString,
            range: NSRange,
            typography: CommunityNovelPreferences.Typography,
            turn: CommunityNovelPageTurn?,
            drag: CommunityNovelEdgeDrag?,
            onDragFinished: @escaping (UUID) -> Void
        ) {
            if displayedRange == range, self.typography == typography {
                if let drag, drag.turn.from == range {
                    showDrag(drag, text: text, onFinish: onDragFinished)
                } else if preview != nil || turn == nil {
                    stopAnimation()
                }
                return
            }

            let shouldAnimate = turn?.matches(displayed: displayedRange, incoming: range) == true && self.typography == typography
            let prepared = shouldAnimate && preview?.drag.turn == turn && preview?.drag.returning == false ? preview : nil
            stopAnimation()
            layoutSubtreeIfNeeded()
            let outgoing = shouldAnimate && prepared == nil ? snapshot(of: reader) : nil

            displayedRange = range
            self.typography = typography
            reader.textStorage?.setAttributedString(text.attributedSubstring(from: range))
            if let prepared, let turn {
                playCurl(pages: prepared.pages, turn: turn, grip: prepared.drag.grip, from: prepared.drag.progress)
            } else if let outgoing, let incoming = snapshot(of: reader), let turn {
                playCurl(pages: .init(outgoing: [outgoing], incoming: [incoming]), turn: turn)
            }
        }

        private func showDrag(_ drag: CommunityNovelEdgeDrag, text: NSAttributedString, onFinish: @escaping (UUID) -> Void) {
            if preview?.drag.id != drag.id {
                stopAnimation()
                if failedDragID != drag.id {
                    layoutSubtreeIfNeeded()
                    if let outgoing = snapshot(of: reader), let incoming = previewSnapshot(text.attributedSubstring(from: drag.turn.to)) {
                        preview = Preview(drag: drag, pages: .init(outgoing: [outgoing], incoming: [incoming]))
                    } else {
                        failedDragID = drag.id
                    }
                }
            } else if preview?.drag.returning == true {
                return // Don't restart the release animation when SwiftUI updates unrelated state.
            }

            guard let pages = preview?.pages else {
                if drag.returning {
                    Task { @MainActor in onFinish(drag.id) }
                }
                return
            }
            preview?.drag = drag
            if drag.returning {
                playCurl(pages: pages, turn: drag.turn, grip: drag.grip, from: drag.progress, to: 0, duration: 0.24) {
                    onFinish(drag.id)
                }
            } else {
                showOverlay(CurlPlayback.Turn(id: drag.id, pages: pages, curlsFromRight: drag.turn.curlsFromRight,
                                              grip: drag.grip, presentation: .still(drag.progress)))
            }
        }

        private func snapshot(of view: CommunityNovelTextView) -> NSImage? {
            let rect = view.bounds
            guard view.window != nil, rect.width > 1, rect.height > 1,
                  let bitmap = view.bitmapImageRepForCachingDisplay(in: rect) else { return nil }
            if let container = view.textContainer {
                view.layoutManager?.ensureLayout(for: container)
            }
            view.cacheDisplay(in: rect, to: bitmap)
            return bitmap.cgImage.map { NSImage(cgImage: $0, size: rect.size) }
        }

        private func previewSnapshot(_ text: NSAttributedString) -> NSImage? {
            // Render the adjacent page behind the real text view without replacing its text or selection.
            let staging = CommunityNovelTextLayout.makeTextView(inset: .zero)
            staging.isSelectable = false
            staging.drawsBackground = true
            staging.backgroundColor = reader.backgroundColor
            staging.frame = reader.frame
            addSubview(staging, positioned: .below, relativeTo: reader)
            defer { staging.removeFromSuperview() }
            staging.textStorage?.setAttributedString(text)
            return snapshot(of: staging)
        }

        private func playCurl(
            pages: CommunityPageCurlSurface.Pages, turn: CommunityNovelPageTurn,
            grip: CommunityMangaCurlGeometry.Grip = .centered, from: CGFloat = 0,
            to: CGFloat = 1, duration: Double = 0.42, onFinish: @escaping () -> Void = {}
        ) {
            let id = UUID()
            showOverlay(CurlPlayback.Turn(id: id, pages: pages, curlsFromRight: turn.curlsFromRight, grip: grip,
                                          presentation: .moving(from: from, to: to, duration: duration) { [weak self] in
                guard let self, activeTurnID == id else { return }
                stopAnimation()
                onFinish()
            }))
        }

        private func showOverlay(_ turn: CurlPlayback.Turn) {
            activeTurnID = turn.id
            overlay.rootView = CurlPlayback(turn: turn)
            overlay.isHidden = false
        }

        private func stopAnimation() {
            preview = nil
            guard activeTurnID != nil else { return }
            activeTurnID = nil
            overlay.isHidden = true
            overlay.rootView = CurlPlayback(turn: nil)
        }
    }

    private final class CurlOverlay: NSHostingView<CurlPlayback> {
        // Snapshots are for drawing only: the actual NSTextView still owns selection and input.
        override func hitTest(_ point: NSPoint) -> NSView? { nil }
    }

    private struct CurlPlayback: View {
        struct Turn {
            enum Presentation {
                case still(CGFloat)
                case moving(from: CGFloat, to: CGFloat, duration: Double, onFinish: () -> Void)
            }

            let id: UUID
            let pages: CommunityPageCurlSurface.Pages
            let curlsFromRight: Bool
            let grip: CommunityMangaCurlGeometry.Grip
            let presentation: Presentation
        }

        @Environment(\.colorScheme) private var colorScheme
        let turn: Turn?

        var body: some View {
            if let turn {
                Group {
                    switch turn.presentation {
                    case .still(let fraction):
                        curl(turn, fraction: fraction)
                    case .moving(let from, let to, let duration, let onFinish):
                        CommunityPageTurnPlayback(from: from, to: to, duration: duration, onFinish: onFinish) { fraction in
                            curl(turn, fraction: fraction)
                        }
                    }
                }
                .id(turn.id)
                .accessibilityHidden(true)
            }
        }

        private func curl(_ turn: Turn, fraction: CGFloat) -> some View {
            CommunityPageCurlSurface(pages: turn.pages, curlsFromRight: turn.curlsFromRight, grip: turn.grip,
                                     progress: fraction, palette: colorScheme == .dark ? .darkPaper : .paper)
        }
    }
}
