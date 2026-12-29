import AppKit
import CoreGraphics
import SwiftUI

struct CommunityNovelEdgeDrag {
    let id = UUID()
    let side: CommunityMangaTurnInput.Side
    let turn: CommunityNovelPageTurn
    let target: CommunityNovelSpread
    var progress: CGFloat = 0
    var grip: CommunityMangaCurlGeometry.Grip = .centered
    var returning = false
}

struct CommunityNovelPageSurface: NSViewRepresentable {
    let text: NSAttributedString
    let spread: CommunityNovelSpread
    let book: CommunityNovelBookLayout
    let typography: CommunityNovelPreferences.Typography
    let theme: CommunityNovelPreferences.Theme
    let rightToLeft: Bool
    let pageCount: Int
    let showsTotals: Bool
    let animates: Bool
    let turn: CommunityNovelPageTurn?
    let edgeDrag: CommunityNovelEdgeDrag?
    let onDragFinished: (UUID) -> Void
    let onContentClick: () -> Void

    func makeNSView(context: Context) -> Surface { Surface(frame: .zero) }

    func updateNSView(_ view: Surface, context: Context) {
        view.onContentClick = onContentClick
        view.present(text, spread: spread, book: book, typography: typography, theme: theme, rightToLeft: rightToLeft,
                     pageCount: pageCount, showsTotals: showsTotals, turn: animates ? turn : nil, drag: animates ? edgeDrag : nil, onDragFinished: onDragFinished)
    }

    final class Surface: NSView {
        private struct Preview {
            var drag: CommunityNovelEdgeDrag
            let pages: CommunityPageCurlSurface.Pages
        }

        private struct Appearance: Equatable {
            let book: CommunityNovelBookLayout
            let typography: CommunityNovelPreferences.Typography
            let theme: CommunityNovelPreferences.Theme
            let rightToLeft: Bool
        }

        private struct PageNumbers: Equatable {
            let total: Int
            let showsTotal: Bool
        }

        var onContentClick: (() -> Void)? { didSet { paper.onContentClick = onContentClick } }
        private let paper = Paper(frame: .zero)
        private let overlay = CurlOverlay(rootView: CurlPlayback(turn: nil))
        private var activeTurnID: UUID?
        private var displayedSpread: CommunityNovelSpread?
        private var displayedAppearance: Appearance?
        private var preview: Preview?
        private var failedDragID: UUID?

        override init(frame: NSRect) {
            super.init(frame: frame)
            overlay.sizingOptions = []
            overlay.isHidden = true
            overlay.setAccessibilityElement(false)
            addSubview(paper)
            addSubview(overlay)
        }

        required init?(coder: NSCoder) { nil }

        override func layout() {
            super.layout()
            if paper.bounds.size != bounds.size { stopAnimation() }
            paper.frame = bounds
            overlay.frame = bounds
        }

        override func hitTest(_ point: NSPoint) -> NSView? {
            let hit = super.hitTest(point)
            return hit === self || hit === paper ? nil : hit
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
            _ text: NSAttributedString, spread: CommunityNovelSpread, book: CommunityNovelBookLayout,
            typography: CommunityNovelPreferences.Typography, theme: CommunityNovelPreferences.Theme, rightToLeft: Bool,
            pageCount: Int, showsTotals: Bool, turn: CommunityNovelPageTurn?,
            drag: CommunityNovelEdgeDrag?, onDragFinished: @escaping (UUID) -> Void
        ) {
            let appearance = Appearance(book: book, typography: typography, theme: theme, rightToLeft: rightToLeft)
            let numbers = PageNumbers(total: pageCount, showsTotal: showsTotals)
            if displayedSpread == spread, displayedAppearance == appearance {
                paper.updateNumbers(numbers, spread: spread)
                if let drag, drag.turn.from == spread.range {
                    showDrag(drag, text: text, appearance: appearance, numbers: numbers, onFinish: onDragFinished)
                } else if preview != nil || turn == nil {
                    stopAnimation()
                }
                return
            }

            let shouldAnimate = turn?.matches(displayed: displayedSpread?.range, incoming: spread.range) == true
                && displayedAppearance == appearance
            let prepared = shouldAnimate && preview?.drag.turn == turn && preview?.drag.returning == false ? preview : nil
            stopAnimation()
            layoutSubtreeIfNeeded()
            let outgoing = shouldAnimate && prepared == nil ? snapshot(of: paper) : nil

            displayedSpread = spread
            displayedAppearance = appearance
            paper.present(text, spread: spread, appearance: appearance, numbers: numbers)
            if let prepared, let turn {
                playCurl(pages: prepared.pages, turn: turn, theme: theme, grip: prepared.drag.grip, from: prepared.drag.progress)
            } else if let outgoing, let incoming = snapshot(of: paper), let turn {
                playCurl(pages: .init(outgoing: [outgoing], incoming: [incoming]), turn: turn, theme: theme)
            }
        }

        private func showDrag(
            _ drag: CommunityNovelEdgeDrag, text: NSAttributedString, appearance: Appearance, numbers: PageNumbers,
            onFinish: @escaping (UUID) -> Void
        ) {
            if preview?.drag.id != drag.id {
                stopAnimation()
                if failedDragID != drag.id {
                    layoutSubtreeIfNeeded()
                    if let outgoing = snapshot(of: paper),
                       let incoming = previewSnapshot(text, spread: drag.target, appearance: appearance, numbers: numbers) {
                        preview = Preview(drag: drag, pages: .init(outgoing: [outgoing], incoming: [incoming]))
                    } else {
                        failedDragID = drag.id
                    }
                }
            } else if preview?.drag.returning == true {
                return // Don't restart the release animation when SwiftUI updates unrelated state.
            }

            guard let pages = preview?.pages else {
                if drag.returning { Task { @MainActor in onFinish(drag.id) } }
                return
            }
            preview?.drag = drag
            if drag.returning {
                playCurl(pages: pages, turn: drag.turn, theme: appearance.theme, grip: drag.grip,
                         from: drag.progress, to: 0, duration: 0.24) {
                    onFinish(drag.id)
                }
            } else {
                showOverlay(CurlPlayback.Turn(id: drag.id, pages: pages, curlsFromRight: drag.turn.curlsFromRight,
                                              grip: drag.grip, theme: appearance.theme, presentation: .still(drag.progress)))
            }
        }

        private func snapshot(of view: Paper) -> NSImage? {
            let rect = view.bounds
            guard view.window != nil, rect.width > 1, rect.height > 1,
                  let bitmap = view.bitmapImageRepForCachingDisplay(in: rect) else { return nil }
            view.prepareForCapture()
            view.cacheDisplay(in: rect, to: bitmap)
            return bitmap.cgImage.map { NSImage(cgImage: $0, size: rect.size) }
        }

        private func previewSnapshot(
            _ text: NSAttributedString, spread: CommunityNovelSpread, appearance: Appearance, numbers: PageNumbers
        ) -> NSImage? {
            // The live columns keep their text and selection until a drag is committed.
            let staging = Paper(frame: paper.frame)
            staging.setAccessibilityElement(false)
            addSubview(staging, positioned: .below, relativeTo: paper)
            defer { staging.removeFromSuperview() }
            staging.present(text, spread: spread, appearance: appearance, numbers: numbers)
            return snapshot(of: staging)
        }

        private func playCurl(
            pages: CommunityPageCurlSurface.Pages, turn: CommunityNovelPageTurn, theme: CommunityNovelPreferences.Theme,
            grip: CommunityMangaCurlGeometry.Grip = .centered, from: CGFloat = 0,
            to: CGFloat = 1, duration: Double = 0.42, onFinish: @escaping () -> Void = {}
        ) {
            let id = UUID()
            showOverlay(CurlPlayback.Turn(id: id, pages: pages, curlsFromRight: turn.curlsFromRight, grip: grip, theme: theme,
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

        private final class Paper: NSView {
            private let textViews = (0..<2).map { _ in CommunityNovelTextLayout.makeTextView(inset: .zero) }
            private let footerLabels: [NSTextField] = (0..<2).map { _ in
                let label = NSTextField(labelWithString: "")
                label.font = .monospacedDigitSystemFont(ofSize: 10, weight: .regular)
                label.alignment = .center
                return label
            }
            private var pageAppearance: Appearance?
            var onContentClick: (() -> Void)? {
                didSet { for reader in textViews { reader.onContentClick = onContentClick } }
            }

            override var isOpaque: Bool { true }
            override var isFlipped: Bool { true }

            override init(frame: NSRect) {
                super.init(frame: frame)
                for reader in textViews { addSubview(reader) }
                for label in footerLabels { addSubview(label) }
            }

            required init?(coder: NSCoder) { nil }

            override func draw(_ dirtyRect: NSRect) {
                (pageAppearance?.theme ?? .system).paperColor.setFill()
                NSBezierPath(rect: dirtyRect).fill()
            }

            override func hitTest(_ point: NSPoint) -> NSView? {
                let hit = super.hitTest(point)
                return footerLabels.contains { $0 === hit } ? nil : hit
            }

            override func layout() {
                super.layout()
                guard let appearance = pageAppearance else { return }
                for slot in 0..<appearance.book.columns {
                    textViews[slot].frame = appearance.book.textFrame(for: slot, in: bounds.size, rightToLeft: appearance.rightToLeft)
                    let footer = appearance.book.footerFrame(for: slot, in: bounds.size, rightToLeft: appearance.rightToLeft)
                    footerLabels[slot].frame = CGRect(x: footer.minX, y: footer.midY - 8, width: footer.width, height: 16)
                }
            }

            func present(_ text: NSAttributedString, spread: CommunityNovelSpread, appearance: Appearance, numbers: PageNumbers) {
                pageAppearance = appearance
                for (logical, reader) in textViews.enumerated() {
                    guard spread.pages.indices.contains(logical), logical < appearance.book.columns else {
                        reader.isHidden = true
                        continue
                    }
                    reader.textStorage?.setAttributedString(
                        CommunityNovelPageSlice.slice(text, range: spread.pages[logical])
                    )
                    reader.isHidden = false
                }
                updateNumbers(numbers, spread: spread)
                needsLayout = true
                needsDisplay = true
            }

            func updateNumbers(_ numbers: PageNumbers, spread: CommunityNovelSpread) {
                guard let appearance = pageAppearance else { return }
                for (logical, label) in footerLabels.enumerated() {
                    guard spread.pages.indices.contains(logical), logical < appearance.book.columns else {
                        label.isHidden = true
                        continue
                    }
                    let number = spread.firstPage + logical + 1
                    let title = numbers.showsTotal ? "\(number) / \(numbers.total)" : "\(number)"
                    if label.stringValue != title { label.stringValue = title }
                    label.textColor = appearance.theme.inkColor.withAlphaComponent(0.63)
                    label.isHidden = false
                }
            }

            func prepareForCapture() {
                layoutSubtreeIfNeeded()
                for reader in textViews where !reader.isHidden {
                    if let container = reader.textContainer { reader.layoutManager?.ensureLayout(for: container) }
                }
            }
        }
    }

    private final class CurlOverlay: NSHostingView<CurlPlayback> {
        // Snapshots are for drawing only: the text views still own selection and input.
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
            let theme: CommunityNovelPreferences.Theme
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
                                     progress: fraction, palette: turn.theme.curlPalette(systemScheme: colorScheme))
        }
    }
}
