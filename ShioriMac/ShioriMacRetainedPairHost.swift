import AppKit
import SwiftUI

/// Tracks at most one hovered shelf tile or hero poster so scroll/page transitions
/// can dismiss hover lift and tooltips without invalidating any other tile.
@MainActor
final class ShioriMacShelfHoverCoordinator {
    private var clearActive: (() -> Void)?

    func setHovered(_ hovered: Bool, clear: @escaping () -> Void) {
        if hovered {
            clearActive?()
            clearActive = clear
        } else {
            clearActive = nil
        }
    }

    func clearAll() {
        let action = clearActive
        clearActive = nil
        action?()
    }
}

enum ShioriMacRetainedPane: Equatable {
    case none
    case primary
    case secondary
}

/// Retains two sibling NSHostingViews (Library and History) on macOS and toggles
/// them via `NSView.isHidden` rather than SwiftUI `.opacity(0)` / `.disabled(...)`.
/// Keeping both subviews attached avoids `DisplayList` pruning, `_AppKitAddSubview`,
/// and `_setDefaultKeyViewLoop` layout cascades on every sidebar switch.
struct ShioriMacRetainedPairHost<Primary: View, Secondary: View>: NSViewRepresentable {
    let active: ShioriMacRetainedPane
    let makePrimary: () -> Primary
    let makeSecondary: () -> Secondary

    final class ContainerView: NSView {
        var primaryHost: NSHostingView<Primary>?
        var secondaryHost: NSHostingView<Secondary>?

        override init(frame frameRect: NSRect) {
            super.init(frame: frameRect)
            autoresizingMask = [.width, .height]
        }

        @available(*, unavailable)
        required init?(coder: NSCoder) {
            fatalError("init(coder:) is not supported")
        }

        override func layout() {
            super.layout()
            if let primaryHost, !primaryHost.isHidden, primaryHost.frame != bounds {
                primaryHost.frame = bounds
            }
            if let secondaryHost, !secondaryHost.isHidden, secondaryHost.frame != bounds {
                secondaryHost.frame = bounds
            }
        }

        func show(_ active: ShioriMacRetainedPane, makePrimary: () -> Primary, makeSecondary: () -> Secondary) {
            if active == .primary, primaryHost == nil {
                let host = NSHostingView(rootView: makePrimary())
                host.sizingOptions = []
                host.frame = bounds
                host.autoresizingMask = [.width, .height]
                addSubview(host)
                primaryHost = host
            }
            if active == .secondary, secondaryHost == nil {
                let host = NSHostingView(rootView: makeSecondary())
                host.sizingOptions = []
                host.frame = bounds
                host.autoresizingMask = [.width, .height]
                addSubview(host)
                secondaryHost = host
            }
            let hidePrimary = active != .primary
            let hideSecondary = active != .secondary
            if let primaryHost {
                if !hidePrimary, primaryHost.frame != bounds {
                    primaryHost.frame = bounds
                }
                if primaryHost.isHidden != hidePrimary {
                    primaryHost.isHidden = hidePrimary
                }
            }
            if let secondaryHost {
                if !hideSecondary, secondaryHost.frame != bounds {
                    secondaryHost.frame = bounds
                }
                if secondaryHost.isHidden != hideSecondary {
                    secondaryHost.isHidden = hideSecondary
                }
            }
        }
    }

    func sizeThatFits(_ proposal: ProposedViewSize, nsView: ContainerView, context: Context) -> CGSize? {
        proposal.replacingUnspecifiedDimensions(by: CGSize(width: 900, height: 700))
    }

    func makeNSView(context: Context) -> ContainerView {
        let view = ContainerView(frame: .zero)
        view.show(active, makePrimary: makePrimary, makeSecondary: makeSecondary)
        return view
    }

    func updateNSView(_ nsView: ContainerView, context: Context) {
        nsView.show(active, makePrimary: makePrimary, makeSecondary: makeSecondary)
    }

    static func dismantleNSView(_ nsView: ContainerView, coordinator: ()) {
        nsView.primaryHost?.removeFromSuperview()
        nsView.secondaryHost?.removeFromSuperview()
        nsView.primaryHost = nil
        nsView.secondaryHost = nil
    }
}
