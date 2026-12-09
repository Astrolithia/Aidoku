import AppKit
import CoreGraphics
import SwiftUI

struct CommunityNovelPageSurface: NSViewRepresentable {
    let text: NSAttributedString
    let range: NSRange
    let typography: CommunityNovelPreferences.Typography
    let animates: Bool
    let turn: CommunityNovelPageTurn?
    let onContentClick: () -> Void

    func makeNSView(context: Context) -> Surface { Surface(frame: .zero) }

    func updateNSView(_ view: Surface, context: Context) {
        view.reader.onContentClick = onContentClick
        view.present(text, range: range, typography: typography, turn: animates ? turn : nil)
    }

    final class Surface: NSView {
        let reader = CommunityNovelTextLayout.makeTextView(inset: .zero)
        private let overlay = CurlOverlay(rootView: CurlPlayback(turn: nil))
        private var activeTurnID: UUID?
        private var displayedRange: NSRange?
        private var typography: CommunityNovelPreferences.Typography?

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
            turn: CommunityNovelPageTurn?
        ) {
            if turn == nil { stopAnimation() }
            guard displayedRange != range || self.typography != typography else { return }
            stopAnimation()
            layoutSubtreeIfNeeded()

            let outgoing: NSImage? = if let turn, turn.matches(displayed: displayedRange, incoming: range),
                                        self.typography == typography {
                snapshot()
            } else {
                nil
            }

            displayedRange = range
            self.typography = typography
            reader.textStorage?.setAttributedString(text.attributedSubstring(from: range))
            if let outgoing, let incoming = snapshot(), let turn {
                playCurl(from: outgoing, to: incoming, curlsFromRight: turn.curlsFromRight)
            }
        }

        private func snapshot() -> NSImage? {
            let rect = reader.bounds
            guard window != nil, rect.width > 1, rect.height > 1,
                  let bitmap = reader.bitmapImageRepForCachingDisplay(in: rect) else { return nil }
            if let container = reader.textContainer {
                reader.layoutManager?.ensureLayout(for: container)
            }
            reader.cacheDisplay(in: rect, to: bitmap)
            return bitmap.cgImage.map { NSImage(cgImage: $0, size: rect.size) }
        }

        private func playCurl(from outgoing: NSImage, to incoming: NSImage, curlsFromRight: Bool) {
            let id = UUID()
            activeTurnID = id
            overlay.rootView = CurlPlayback(turn: CurlPlayback.Turn(
                id: id, pages: .init(outgoing: [outgoing], incoming: [incoming]), curlsFromRight: curlsFromRight
            ) { [weak self] in
                guard let self, activeTurnID == id else { return }
                stopAnimation()
            })
            overlay.isHidden = false
        }

        private func stopAnimation() {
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
            let id: UUID
            let pages: CommunityPageCurlSurface.Pages
            let curlsFromRight: Bool
            let onFinish: () -> Void
        }

        @Environment(\.colorScheme) private var colorScheme
        let turn: Turn?

        var body: some View {
            if let turn {
                CommunityPageTurnPlayback(from: 0, to: 1, duration: 0.42, onFinish: turn.onFinish) { fraction in
                    CommunityPageCurlSurface(
                        pages: turn.pages, curlsFromRight: turn.curlsFromRight, grip: .centered,
                        progress: fraction, palette: colorScheme == .dark ? .darkPaper : .paper
                    )
                }
                .id(turn.id)
                .accessibilityHidden(true)
            }
        }
    }
}
