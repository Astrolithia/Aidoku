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

        override var acceptsFirstResponder: Bool { true }

        // Pointer events still belong to the page, its menus, and the scroll view.
        override func hitTest(_ point: NSPoint) -> NSView? { nil }

        override func viewDidMoveToWindow() {
            super.viewDidMoveToWindow()
            if window != nil { requestFocus() }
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
