import AppKit
import CoreImage
import CoreImage.CIFilterBuiltins
import SwiftUI

struct CommunityNovelPageTurn {
    let from: NSRange
    let to: NSRange
    let curlsFromRight: Bool
}

struct CommunityNovelPageSurface: NSViewRepresentable {
    let text: NSAttributedString
    let range: NSRange
    let typography: CommunityNovelPreferences.Typography
    let animates: Bool
    let turn: CommunityNovelPageTurn?

    func makeNSView(context: Context) -> Surface { Surface(frame: .zero) }

    func updateNSView(_ view: Surface, context: Context) {
        view.present(text, range: range, typography: typography, turn: animates ? turn : nil)
    }

    final class Surface: NSView {
        private static let renderer = CIContext(options: [.cacheIntermediates: false])
        private let reader = CommunityNovelTextLayout.makeTextView(inset: .zero)
        private let overlay = NSImageView()
        private var displayedRange: NSRange?
        private var typography: CommunityNovelPreferences.Typography?
        private var animationTask: Task<Void, Never>?

        override init(frame: NSRect) {
            super.init(frame: frame)
            reader.drawsBackground = true
            reader.backgroundColor = .textBackgroundColor
            overlay.imageScaling = .scaleAxesIndependently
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

            let outgoing: CGImage?
            if let turn, turn.from == displayedRange, turn.to == range, self.typography == typography {
                outgoing = snapshot()
            } else {
                outgoing = nil
            }

            displayedRange = range
            self.typography = typography
            reader.textStorage?.setAttributedString(text.attributedSubstring(from: range))
            if let outgoing, let incoming = snapshot(), let turn {
                animate(from: outgoing, to: incoming, curlsFromRight: turn.curlsFromRight)
            }
        }

        private func snapshot() -> CGImage? {
            let rect = reader.bounds
            guard window != nil, rect.width > 1, rect.height > 1,
                  let bitmap = reader.bitmapImageRepForCachingDisplay(in: rect) else { return nil }
            if let container = reader.textContainer {
                reader.layoutManager?.ensureLayout(for: container)
            }
            reader.cacheDisplay(in: rect, to: bitmap)
            return bitmap.cgImage
        }

        private func animate(from outgoing: CGImage, to incoming: CGImage, curlsFromRight: Bool) {
            let oldPage = CIImage(cgImage: outgoing)
            let newPage = CIImage(cgImage: incoming)
            let extent = oldPage.extent
            guard extent == newPage.extent else { return }

            let flip = CGAffineTransform(a: -1, b: 0, c: 0, d: 1, tx: extent.width, ty: 0)
            let filter = CIFilter.pageCurlWithShadowTransition()
            filter.inputImage = curlsFromRight ? oldPage : oldPage.transformed(by: flip)
            filter.targetImage = curlsFromRight ? newPage : newPage.transformed(by: flip)
            filter.backsideImage = CIImage(color: CIColor(cgColor: reader.backgroundColor.cgColor)).cropped(to: extent)
            filter.extent = extent
            filter.shadowExtent = extent
            filter.angle = -.pi / 8
            filter.radius = Float(min(extent.width, extent.height) * 0.12)
            filter.shadowSize = Float(min(extent.width, extent.height) * 0.11)
            filter.shadowAmount = 0.55

            overlay.image = NSImage(cgImage: outgoing, size: bounds.size)
            overlay.isHidden = false
            animationTask = Task { [weak self] in
                let start = ProcessInfo.processInfo.systemUptime
                let duration = 0.38
                // Keep the overlay short and cooperative with window resizing and quick key presses.
                while !Task.isCancelled {
                    let elapsed = (ProcessInfo.processInfo.systemUptime - start) / duration
                    if elapsed >= 1 { break }
                    filter.time = Float(elapsed * elapsed * (3 - 2 * elapsed))
                    guard let output = filter.outputImage else { break }
                    let oriented = curlsFromRight ? output : output.transformed(by: flip)
                    guard let frame = Self.renderer.createCGImage(oriented, from: extent) else { break }
                    self?.overlay.image = NSImage(cgImage: frame, size: self?.bounds.size ?? extent.size)
                    try? await Task.sleep(for: .milliseconds(32))
                }
                if !Task.isCancelled { self?.stopAnimation() }
            }
        }

        private func stopAnimation() {
            animationTask?.cancel()
            animationTask = nil
            overlay.isHidden = true
            overlay.image = nil
        }
    }
}
