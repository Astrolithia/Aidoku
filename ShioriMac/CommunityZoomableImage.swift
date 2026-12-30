import AppKit
import SwiftUI

/// An image-only zoom viewport. Its size never changes the reader's pagination or scroll position.
struct CommunityZoomableImage: View {
    let image: NSImage
    @Binding var zoom: CommunityImageZoom
    var alignment: Alignment = .center
    var horizontalMargin: CGFloat = 0
    var fillsViewport = false
    var onClick: (CGPoint) -> Void = { _ in }

    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.isEnabled) private var isEnabled
    @GestureState private var pan: CGSize = .zero

    var body: some View {
        GeometryReader { geometry in
            let size = geometry.size
            let frame = imageFrame(in: size)
            let rendered = zoom.panned(by: pan, frame: frame, viewport: size).transformedFrame(frame)
            ZStack(alignment: .topLeading) {
                Color.clear
                Image(nsImage: image)
                    .resizable()
                    .frame(width: rendered.width, height: rendered.height)
                    .position(x: rendered.midX, y: rendered.midY)
            }
            .clipped()
            .contentShape(Rectangle())
            .gesture(taps(frame: frame, viewport: size))
            .simultaneousGesture(panning(frame: frame, viewport: size), including: zoom.isZoomed ? .all : .subviews)
            .background {
                CommandWheelInput { point, delta, precise in
                    guard isEnabled, zoom.transformedFrame(frame).contains(point) else { return false }
                    zoom = zoom.wheeled(by: delta, precise: precise, at: point, frame: frame, viewport: size)
                    return true
                }
                .allowsHitTesting(false)
                .accessibilityHidden(true)
            }
            .onChange(of: size) { _, _ in zoom = CommunityImageZoom() }
            .onChange(of: horizontalMargin) { _, _ in zoom = CommunityImageZoom() }
        }
    }

    private func imageFrame(in size: CGSize) -> CGRect {
        if fillsViewport { return CGRect(origin: .zero, size: size) }
        let inset = horizontalMargin.isFinite && horizontalMargin > 0 && size.width > 2
            ? min(horizontalMargin, floor(size.width * 0.35))
            : 0
        let innerSize = CGSize(width: max(1, size.width - 2 * inset), height: size.height)
        var fitted = CommunityMangaCurlGeometry.fittedRect(imageSize: image.size, in: innerSize)
        switch alignment {
        case .leading:
            fitted.origin.x = inset
        case .trailing:
            fitted.origin.x = size.width - inset - fitted.width
        default:
            fitted.origin.x += inset
        }
        return fitted
    }

    private func taps(frame: CGRect, viewport: CGSize) -> some Gesture {
        SpatialTapGesture(count: 2).exclusively(before: SpatialTapGesture())
            .onEnded { value in
                switch value {
                case .first(let tap):
                    guard zoom.isZoomed || frame.contains(tap.location) else { return }
                    withAnimation(reduceMotion ? nil : .easeOut(duration: 0.16)) {
                        zoom = zoom.isZoomed ? CommunityImageZoom() : zoom.scaled(to: 2, at: tap.location, frame: frame, viewport: viewport)
                    }
                case .second(let tap):
                    onClick(tap.location)
                }
            }
    }

    private func panning(frame: CGRect, viewport: CGSize) -> some Gesture {
        DragGesture(minimumDistance: 5)
            .updating($pan) { value, delta, _ in
                if zoom.isZoomed { delta = value.translation }
            }
            .onEnded { value in
                if zoom.isZoomed { zoom = zoom.panned(by: value.translation, frame: frame, viewport: viewport) }
            }
    }
}

/// The pointer must be inside this image's visible rectangle in its own key window.
private struct CommandWheelInput: NSViewRepresentable {
    let onScroll: (CGPoint, CGFloat, Bool) -> Bool

    func makeNSView(context: Context) -> Receiver { Receiver() }

    func updateNSView(_ view: Receiver, context: Context) { view.onScroll = onScroll }

    static func dismantleNSView(_ view: Receiver, coordinator: Void) { view.stopMonitoring() }

    final class Receiver: NSView {
        var onScroll: ((CGPoint, CGFloat, Bool) -> Bool)?
        private var monitor: Any?

        override var isFlipped: Bool { true }
        override func hitTest(_ point: NSPoint) -> NSView? { nil }

        override func viewDidMoveToWindow() {
            super.viewDidMoveToWindow()
            stopMonitoring()
            guard window != nil else { return }
            monitor = NSEvent.addLocalMonitorForEvents(matching: .scrollWheel) { [weak self] event in
                guard let self else { return event }
                return self.handle(event)
            }
        }

        func stopMonitoring() {
            if let monitor { NSEvent.removeMonitor(monitor) }
            monitor = nil
        }

        private func handle(_ event: NSEvent) -> NSEvent? {
            guard event.modifierFlags.contains(.command), let window, window.isKeyWindow,
                  event.window === window, window.attachedSheet == nil, !isHiddenOrHasHiddenAncestor,
                  event.scrollingDeltaY != 0 else { return event }
            let point = convert(event.locationInWindow, from: nil)
            guard visibleRect.contains(point) else { return event }
            if !event.momentumPhase.isEmpty { return nil }
            return onScroll?(point, event.scrollingDeltaY, event.hasPreciseScrollingDeltas) == true ? nil : event
        }
    }
}
