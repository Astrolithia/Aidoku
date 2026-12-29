import AppKit
import SwiftUI

enum CommunityReaderKeyboard {
    enum Motion {
        case left
        case right
        case up
        case down
        case screenUp
        case screenDown
    }

    static func motion(for event: NSEvent) -> Motion? {
        let modifiers = event.modifierFlags
        guard modifiers.intersection([.control, .command, .option]).isEmpty,
              let characters = event.charactersIgnoringModifiers else { return nil }

        let shifted = modifiers.contains(.shift)
        if characters == " " { return shifted ? .screenUp : .screenDown }
        guard !shifted, let scalar = characters.unicodeScalars.first else { return nil }

        switch scalar.value {
        case UInt32(NSLeftArrowFunctionKey): return .left
        case UInt32(NSRightArrowFunctionKey): return .right
        case UInt32(NSUpArrowFunctionKey): return .up
        case UInt32(NSDownArrowFunctionKey): return .down
        default: return nil
        }
    }
}

/// A new reading window may attach its content before becoming the key window.
@MainActor
final class CommunityReaderInitialFocus: NSObject {
    private weak var target: NSView?

    func install(on target: NSView?) {
        NotificationCenter.default.removeObserver(self)
        self.target = target
        guard let window = target?.window else { return }
        NotificationCenter.default.addObserver(
            self, selector: #selector(windowBecameKey(_:)), name: NSWindow.didBecomeKeyNotification, object: window
        )
        DispatchQueue.main.async { [weak self] in self?.focusIfPossible() }
    }

    @objc private func windowBecameKey(_ notification: Notification) { focusIfPossible() }

    private func focusIfPossible() {
        guard let target, let window = target.window, window.isKeyWindow,
              window.attachedSheet == nil, !target.isHiddenOrHasHiddenAncestor,
              window.makeFirstResponder(target) else { return }
        // Take focus only once per attachment; don't steal it from later tool interactions.
        install(on: nil)
    }
}

struct CommunityReaderKeyInput: NSViewRepresentable {
    let focusRequest: Int
    let onKeyDown: (NSEvent) -> Bool

    func makeNSView(context: Context) -> Receiver {
        let view = Receiver()
        view.focusRequest = focusRequest
        view.handler = onKeyDown
        return view
    }

    func updateNSView(_ view: Receiver, context: Context) {
        view.handler = onKeyDown
        if view.focusRequest != focusRequest {
            view.focusRequest = focusRequest
            view.requestFocus()
        }
    }

    final class Receiver: NSView {
        var focusRequest = 0
        var handler: ((NSEvent) -> Bool)?
        private let initialFocus = CommunityReaderInitialFocus()

        override var acceptsFirstResponder: Bool { true }

        // Pointer events still belong to the page, its menus, and the scroll view.
        override func hitTest(_ point: NSPoint) -> NSView? { nil }

        override func viewDidMoveToWindow() {
            super.viewDidMoveToWindow()
            initialFocus.install(on: window == nil ? nil : self)
        }

        func requestFocus() {
            DispatchQueue.main.async { [weak self] in
                guard let self, let window = self.window, window.isKeyWindow,
                      window.attachedSheet == nil, !self.isHiddenOrHasHiddenAncestor else { return }
                window.makeFirstResponder(self)
            }
        }

        override func keyDown(with event: NSEvent) {
            if let window, window.isKeyWindow, window.attachedSheet == nil,
               window.firstResponder === self, handler?(event) == true {
                return
            }
            super.keyDown(with: event)
        }
    }
}
