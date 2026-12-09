import AppKit
import QuartzCore
import SwiftUI

/// Moves the native scroll view without replacing its lazy stack or ID-based resume position.
struct CommunityWebtoonScrollDriver: NSViewRepresentable {
    typealias WheelHandler = (CommunityWebtoonContinuation.WheelPhase, CGFloat, TimeInterval) -> Bool

    final class Controller {
        fileprivate weak var driver: Driver?
        private var grab = CommunityWebtoonGrab()

        var canInteract: Bool { driver?.activeScrollView != nil }
        var isAtBottom: Bool? { driver?.isAtBottom }

        func updateGrab(translation: CGSize, shouldAdvance: (CGFloat) -> Bool) -> Bool {
            guard let driver, canInteract, let delta = grab.scrollDelta(for: translation) else { return false }
            if !shouldAdvance(delta) { driver.moveForGrab(by: delta) }
            return true
        }

        func endGrab() { grab = CommunityWebtoonGrab() }
    }

    let controller: Controller
    let isRunning: Bool
    let speed: Int
    var onWheel: WheelHandler?
    let onNativeEnd: () -> Void

    func makeNSView(context: Context) -> Driver {
        let driver = Driver(frame: .zero)
        controller.driver = driver
        return driver
    }

    func updateNSView(_ view: Driver, context: Context) {
        controller.driver = view
        view.update(isRunning: isRunning, speed: speed, onWheel: onWheel, onNativeEnd: onNativeEnd)
    }

    static func dismantleNSView(_ view: Driver, coordinator: Void) { view.tearDown() }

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
        private var wheelMonitor: Any?
        private var onWheel: WheelHandler?
        private var onNativeEnd: (() -> Void)?
        private var didReportEnd = false

        override func hitTest(_ point: NSPoint) -> NSView? { nil }

        override func viewDidMoveToWindow() {
            super.viewDidMoveToWindow()
            stop()
            syncDisplayLink()
            syncWheelMonitor()
        }

        func update(
            isRunning: Bool, speed: Int,
            onWheel: WheelHandler?, onNativeEnd: @escaping () -> Void
        ) {
            self.isRunning = isRunning
            self.speed = speed
            self.onWheel = onWheel
            self.onNativeEnd = onNativeEnd
            syncDisplayLink()
            syncWheelMonitor()
        }

        func tearDown() {
            onWheel = nil
            onNativeEnd = nil
            removeWheelMonitor()
            stop()
        }

        private func syncWheelMonitor() {
            guard window != nil, onWheel != nil else { removeWheelMonitor(); return }
            guard wheelMonitor == nil else { return }
            wheelMonitor = NSEvent.addLocalMonitorForEvents(matching: .scrollWheel) { [weak self] event in
                guard let self else { return event }
                let consumed = MainActor.assumeIsolated { self.shouldConsumeWheel(event) }
                return consumed ? nil : event
            }
        }

        private func removeWheelMonitor() {
            if let wheelMonitor { NSEvent.removeMonitor(wheelMonitor) }
            wheelMonitor = nil
        }

        private func shouldConsumeWheel(_ event: NSEvent) -> Bool {
            guard let onWheel, let scroll = activeScrollView, event.window === window,
                  event.modifierFlags.intersection([.command, .option, .control, .shift]).isEmpty,
                  scroll.visibleRect.contains(scroll.convert(event.locationInWindow, from: nil)) else { return false }
            let phase: CommunityWebtoonContinuation.WheelPhase
            if !event.momentumPhase.isEmpty {
                phase = .momentum
            } else if event.phase.contains(.began) {
                phase = .began
            } else if event.phase.contains(.changed) {
                phase = .changed
            } else if event.phase.contains(.ended) || event.phase.contains(.cancelled) {
                phase = .ended
            } else if event.phase.isEmpty {
                phase = .discrete
            } else {
                return false
            }
            let down = -event.scrollingDeltaY
            // Preserve native wheel delivery unless this exact event commits a chapter change.
            return onWheel(phase, abs(event.scrollingDeltaX) > abs(down) ? 0 : down, event.timestamp)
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

        private func stop() {
            link?.invalidate()
            link = nil
            resetMotion()
        }

        private func resetMotion() {
            lastTimestamp = nil
            fraction = 0
            didReportEnd = false
        }

        private func advance(at timestamp: TimeInterval) {
            guard let scroll = activeScrollView else { resetMotion(); return }
            let previous = lastTimestamp
            lastTimestamp = timestamp
            guard let previous else { return }
            let amount = CommunityWebtoonAutoScroll.distance(elapsed: timestamp - previous, speed: speed)
            let distance = amount + fraction
            guard distance > 0 else { fraction = distance; return }

            // Carry subpixel rounding, but never build up distance at the bottom of the document.
            let moved = moveViewport(in: scroll, by: distance)
            fraction = min(max(distance - moved, -1), 1)
            if moved > 0 {
                didReportEnd = false
            } else if !didReportEnd, Self.isAtBottom(of: scroll.contentView) {
                didReportEnd = true
                onNativeEnd?()
            }
        }

        fileprivate var isAtBottom: Bool? {
            activeScrollView.map { Self.isAtBottom(of: $0.contentView) }
        }

        private static func isAtBottom(of clip: NSClipView) -> Bool {
            let bounds = clip.bounds
            guard bounds.height > 0 else { return false }
            let direction: CGFloat = clip.isFlipped ? 1 : -1
            var proposed = bounds
            proposed.origin.y += direction * (clip.documentRect.height + bounds.height)
            let limit = clip.constrainBoundsRect(proposed).origin.y
            return direction * (limit - bounds.origin.y) <= 2
        }

        fileprivate func moveForGrab(by distance: CGFloat) {
            guard let scroll = activeScrollView else { return }
            resetMotion()
            _ = moveViewport(in: scroll, by: distance)
        }

        fileprivate var activeScrollView: NSScrollView? {
            guard let window, window.isKeyWindow, window.attachedSheet == nil, NSApp.isActive,
                  !isHiddenOrHasHiddenAncestor, let scroll = enclosingScrollView,
                  scroll.documentView != nil else { return nil }
            return scroll
        }

        private func moveViewport(in scroll: NSScrollView, by distance: CGFloat) -> CGFloat {
            guard distance != 0 else { return 0 }
            let clip = scroll.contentView
            let direction: CGFloat = clip.isFlipped ? 1 : -1
            var proposed = clip.bounds
            let current = proposed.origin.y
            proposed.origin.y += direction * distance
            let target = clip.constrainBoundsRect(proposed).origin
            let proposedTravel = direction * (target.y - current)
            guard proposedTravel.sign == distance.sign, proposedTravel != 0 else { return 0 }
            clip.scroll(to: target)
            scroll.reflectScrolledClipView(clip)
            return direction * (clip.bounds.origin.y - current)
        }
    }
}
