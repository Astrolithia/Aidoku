import AppKit
import QuartzCore
import SwiftUI

/// Advances the existing native scroll view without replacing its lazy stack or ID-based resume position.
struct CommunityWebtoonScrollDriver: NSViewRepresentable {
    let isRunning: Bool
    let speed: Int

    func makeNSView(context: Context) -> Driver { Driver(frame: .zero) }

    func updateNSView(_ view: Driver, context: Context) {
        view.update(isRunning: isRunning, speed: speed)
    }

    static func dismantleNSView(_ view: Driver, coordinator: Void) { view.stop() }

    final class Driver: NSView {
        private final class FrameTarget: NSObject {
            weak var driver: Driver?

            @objc func tick(_ link: CADisplayLink) {
                if let driver { driver.advance(at: link.timestamp) } else { link.invalidate() }
            }
        }

        private var link: CADisplayLink?
        private var isRunning = false
        private var speed = CommunityWebtoonAutoScroll.defaultSpeed
        private var lastTimestamp: TimeInterval?
        private var fraction: CGFloat = 0

        override func hitTest(_ point: NSPoint) -> NSView? { nil }

        override func viewDidMoveToWindow() {
            super.viewDidMoveToWindow()
            stop()
            syncDisplayLink()
        }

        func update(isRunning: Bool, speed: Int) {
            self.isRunning = isRunning
            self.speed = speed
            syncDisplayLink()
        }

        private func syncDisplayLink() {
            guard isRunning, let window else { stop(); return }
            guard link == nil else { return }
            let target = FrameTarget()
            target.driver = self
            let link = window.displayLink(target: target, selector: #selector(FrameTarget.tick(_:)))
            // Menus and native tracking loops should not scroll the chapter behind the controls.
            link.add(to: .main, forMode: .default)
            self.link = link
        }

        func stop() {
            link?.invalidate()
            link = nil
            resetMotion()
        }

        private func resetMotion() {
            lastTimestamp = nil
            fraction = 0
        }

        private func advance(at timestamp: TimeInterval) {
            guard let window, window.isKeyWindow, window.attachedSheet == nil, NSApp.isActive,
                  !isHiddenOrHasHiddenAncestor, let scroll = enclosingScrollView,
                  scroll.documentView != nil else { resetMotion(); return }
            let previous = lastTimestamp
            lastTimestamp = timestamp
            guard let previous else { return }
            let amount = CommunityWebtoonAutoScroll.distance(elapsed: timestamp - previous, speed: speed)
            let distance = amount + fraction
            guard distance > 0 else { fraction = distance; return }

            let clip = scroll.contentView
            let direction: CGFloat = clip.isFlipped ? 1 : -1
            var proposed = clip.bounds
            let current = proposed.origin.y
            proposed.origin.y += direction * distance
            let target = clip.constrainBoundsRect(proposed).origin
            if direction * (target.y - current) > 0 {
                clip.scroll(to: target)
                scroll.reflectScrolledClipView(clip)
            }
            // Carry subpixel rounding, but never build up distance at the bottom of the document.
            let moved = direction * (clip.bounds.origin.y - current)
            fraction = min(max(distance - moved, -1), 1)
        }
    }
}
