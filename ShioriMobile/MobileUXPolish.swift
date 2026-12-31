import Observation
import SwiftUI
import UIKit

@MainActor
enum MobileHaptics {
    static func selection() {
        let generator = UISelectionFeedbackGenerator()
        generator.selectionChanged()
    }

    static func light() {
        let generator = UIImpactFeedbackGenerator(style: .light)
        generator.impactOccurred()
    }

    static func medium() {
        let generator = UIImpactFeedbackGenerator(style: .medium)
        generator.impactOccurred()
    }

    static func success() {
        let generator = UINotificationFeedbackGenerator()
        generator.notificationOccurred(.success)
    }

    static func warning() {
        let generator = UINotificationFeedbackGenerator()
        generator.notificationOccurred(.warning)
    }
}

@MainActor
@Observable
final class MobileTabCoordinator {
    var scrollToTopRevision: [MobileRootView.Destination: Int] = [:]
    var searchFocusRevision: Int = 0

    private var lastReselectTime: CFTimeInterval = 0

    func handleReselect(of destination: MobileRootView.Destination) {
        let now = CACurrentMediaTime()
        let minimumInterval: CFTimeInterval = destination == .search ? 0.06 : 0.14
        guard now - lastReselectTime > minimumInterval else { return }
        lastReselectTime = now

        if destination == .search {
            searchFocusRevision &+= 1
        } else {
            scrollToTopRevision[destination, default: 0] &+= 1
        }
        MobileHaptics.light()
    }

    func requestSearchFocus() {
        searchFocusRevision &+= 1
        MobileHaptics.light()
    }
}

private final class ShioriTabBarTapGestureRecognizer: UITapGestureRecognizer {}
private final class ShioriSearchDoubleTapGestureRecognizer: UITapGestureRecognizer {}
private final class ShioriBlankTapDismissGestureRecognizer: UITapGestureRecognizer {}

/// Observes taps on the hosting `UITabBarController`'s tab bar without replacing its delegate,
/// so re-tapping an active tab (scroll to top) or double-tapping the Search orb / search bar
/// (summon keyboard) fires reliably on iOS 26+.
struct MobileTabBarReselectObserver: UIViewControllerRepresentable {
    let isSearchTabActive: () -> Bool
    let onReselectCurrentTab: () -> Void
    let onSearchDoubleTap: () -> Void

    func makeCoordinator() -> Coordinator {
        Coordinator(
            isSearchTabActive: isSearchTabActive,
            onReselectCurrentTab: onReselectCurrentTab,
            onSearchDoubleTap: onSearchDoubleTap
        )
    }

    func makeUIViewController(context: Context) -> ObserverController {
        let controller = ObserverController()
        controller.onAppearAttach = { [weak coordinator = context.coordinator] host in
            coordinator?.attachIfNeeded(from: host)
        }
        return controller
    }

    func updateUIViewController(_ uiViewController: ObserverController, context: Context) {
        context.coordinator.isSearchTabActive = isSearchTabActive
        context.coordinator.onReselectCurrentTab = onReselectCurrentTab
        context.coordinator.onSearchDoubleTap = onSearchDoubleTap
        context.coordinator.attachIfNeeded(from: uiViewController)
    }

    final class ObserverController: UIViewController {
        var onAppearAttach: ((UIViewController) -> Void)?

        override func viewDidAppear(_ animated: Bool) {
            super.viewDidAppear(animated)
            onAppearAttach?(self)
        }

        override func didMove(toParent parent: UIViewController?) {
            super.didMove(toParent: parent)
            if parent != nil {
                onAppearAttach?(self)
            }
        }
    }

    @MainActor
    final class Coordinator: NSObject, UIGestureRecognizerDelegate {
        var isSearchTabActive: () -> Bool
        var onReselectCurrentTab: () -> Void
        var onSearchDoubleTap: () -> Void
        private weak var observedTabBar: UITabBar?
        private weak var observedContainerView: UIView?
        private weak var tabBarController: UITabBarController?
        private var tapRecognizer: ShioriTabBarTapGestureRecognizer?
        private var searchDoubleTapRecognizer: ShioriSearchDoubleTapGestureRecognizer?
        private var preTapSelectedIndex: Int?
        private var preTapHadActiveTextInput = false
        private var preTapWasSearchButton = false
        private weak var lastSearchTouchView: UIView?

        init(
            isSearchTabActive: @escaping () -> Bool,
            onReselectCurrentTab: @escaping () -> Void,
            onSearchDoubleTap: @escaping () -> Void
        ) {
            self.isSearchTabActive = isSearchTabActive
            self.onReselectCurrentTab = onReselectCurrentTab
            self.onSearchDoubleTap = onSearchDoubleTap
        }

        func attachIfNeeded(from controller: UIViewController) {
            guard let tbc = controller.tabBarController else { return }
            tabBarController = tbc

            let tabBar = tbc.tabBar
            if observedTabBar !== tabBar || tapRecognizer?.view !== tabBar {
                if let existing = tapRecognizer, let oldBar = observedTabBar {
                    oldBar.removeGestureRecognizer(existing)
                }
                for recognizer in tabBar.gestureRecognizers ?? [] where recognizer is ShioriTabBarTapGestureRecognizer {
                    tabBar.removeGestureRecognizer(recognizer)
                }

                let tap = ShioriTabBarTapGestureRecognizer(target: self, action: #selector(handleTabBarTap(_:)))
                tap.cancelsTouchesInView = false
                tap.delaysTouchesBegan = false
                tap.delaysTouchesEnded = false
                tap.delegate = self
                tabBar.addGestureRecognizer(tap)

                observedTabBar = tabBar
                tapRecognizer = tap
            }

            if let container = tbc.view,
               observedContainerView !== container || searchDoubleTapRecognizer?.view !== container {
                if let existing = searchDoubleTapRecognizer, let oldContainer = observedContainerView {
                    oldContainer.removeGestureRecognizer(existing)
                }
                for recognizer in container.gestureRecognizers ?? [] where recognizer is ShioriSearchDoubleTapGestureRecognizer {
                    container.removeGestureRecognizer(recognizer)
                }

                let doubleTap = ShioriSearchDoubleTapGestureRecognizer(
                    target: self,
                    action: #selector(handleSearchBarDoubleTap(_:))
                )
                doubleTap.numberOfTapsRequired = 2
                doubleTap.cancelsTouchesInView = false
                doubleTap.delaysTouchesBegan = false
                doubleTap.delaysTouchesEnded = false
                doubleTap.delegate = self
                container.addGestureRecognizer(doubleTap)

                observedContainerView = container
                searchDoubleTapRecognizer = doubleTap
            }
        }

        nonisolated func gestureRecognizer(
            _ gestureRecognizer: UIGestureRecognizer,
            shouldRecognizeSimultaneouslyWith otherGestureRecognizer: UIGestureRecognizer
        ) -> Bool {
            true
        }

        func gestureRecognizer(_ gestureRecognizer: UIGestureRecognizer, shouldReceive touch: UITouch) -> Bool {
            if gestureRecognizer === tapRecognizer {
                preTapSelectedIndex = tabBarController?.selectedIndex
                preTapHadActiveTextInput = MobileKeyboard.hasActiveTextInput(in: tabBarController?.view.window)
                preTapWasSearchButton = isInsideButtonInSearchBar(touch.view)
                return true
            }
            if gestureRecognizer === searchDoubleTapRecognizer {
                guard !MobileKeyboard.hasActiveTextInput(in: tabBarController?.view.window),
                      !isInsideButtonInSearchBar(touch.view) else {
                    return false
                }
                let inSearchChrome = MobileKeyboard.isSearchBarArea(touch.view)
                    || (isSearchTabActive() && touch.view?.isDescendant(of: tabBarController?.tabBar ?? UIView()) == true)
                if inSearchChrome {
                    lastSearchTouchView = touch.view
                }
                return inSearchChrome
            }
            return true
        }

        private func isInsideButtonInSearchBar(_ view: UIView?) -> Bool {
            guard MobileKeyboard.isSearchBarArea(view) else { return false }
            var cursor = view
            while let current = cursor {
                if current is UIButton { return true }
                if current is UISearchBar { return false }
                cursor = current.superview
            }
            return false
        }

        @objc private func handleTabBarTap(_ recognizer: UITapGestureRecognizer) {
            guard recognizer.state == .ended else { return }
            let initialIndex = preTapSelectedIndex
            let hadActiveTextInput = preTapHadActiveTextInput
            let wasSearchButton = preTapWasSearchButton
            DispatchQueue.main.async { [weak self] in
                guard let self, let tbc = self.tabBarController else { return }
                if let initialIndex, tbc.selectedIndex == initialIndex {
                    if self.isSearchTabActive(), (hadActiveTextInput || wasSearchButton) {
                        return
                    }
                    self.onReselectCurrentTab()
                    if self.isSearchTabActive() {
                        _ = MobileKeyboard.focusVisibleSearchField(in: tbc.view.window)
                    }
                }
            }
        }

        @objc private func handleSearchBarDoubleTap(_ recognizer: UITapGestureRecognizer) {
            guard recognizer.state == .ended else { return }
            let window = tabBarController?.view.window
            let preferred = lastSearchTouchView
            guard !MobileKeyboard.hasActiveTextInput(in: window) else { return }
            _ = MobileKeyboard.focusVisibleSearchField(in: window, preferredView: preferred)
            if isSearchTabActive() {
                onSearchDoubleTap()
            } else {
                MobileHaptics.light()
            }
        }
    }
}

// MARK: - Tap Blank Space to Dismiss Keyboard

extension View {
    /// Dismisses the active software keyboard when tapping blank space inside this view's bounds,
    /// without interfering with taps on search bars, text fields, or the tab bar.
    func mobileTapBlankToDismissKeyboard(onDismiss: (() -> Void)? = nil) -> some View {
        background {
            MobileTapBlankToDismissBridge(onDismiss: onDismiss)
                .frame(maxWidth: .infinity, maxHeight: .infinity)
        }
    }
}

private struct MobileTapBlankToDismissBridge: UIViewRepresentable {
    let onDismiss: (() -> Void)?

    func makeCoordinator() -> Coordinator {
        Coordinator(onDismiss: onDismiss)
    }

    func makeUIView(context: Context) -> BridgeView {
        let view = BridgeView()
        view.isUserInteractionEnabled = false
        view.backgroundColor = .clear
        view.onAttachHost = { [weak coordinator = context.coordinator] bridge in
            coordinator?.attachIfNeeded(for: bridge)
        }
        view.onDetachHost = { [weak coordinator = context.coordinator] in
            coordinator?.detach()
        }
        return view
    }

    func updateUIView(_ uiView: BridgeView, context: Context) {
        context.coordinator.onDismiss = onDismiss
        context.coordinator.attachIfNeeded(for: uiView)
    }

    static func dismantleUIView(_ uiView: BridgeView, coordinator: Coordinator) {
        coordinator.detach()
    }

    final class BridgeView: UIView {
        var onAttachHost: ((UIView) -> Void)?
        var onDetachHost: (() -> Void)?

        override func didMoveToWindow() {
            super.didMoveToWindow()
            if window != nil {
                onAttachHost?(self)
            } else {
                onDetachHost?()
            }
        }

        override func layoutSubviews() {
            super.layoutSubviews()
            if window != nil {
                onAttachHost?(self)
            }
        }
    }

    @MainActor
    final class Coordinator: NSObject, UIGestureRecognizerDelegate {
        var onDismiss: (() -> Void)?
        private weak var bridgeView: UIView?
        private weak var hostView: UIView?
        private var tapRecognizer: ShioriBlankTapDismissGestureRecognizer?

        init(onDismiss: (() -> Void)?) {
            self.onDismiss = onDismiss
        }

        func attachIfNeeded(for bridge: UIView) {
            bridgeView = bridge
            guard let host = resolveHostView(for: bridge) else { return }
            guard hostView !== host else { return }
            detach()

            let tap = ShioriBlankTapDismissGestureRecognizer(target: self, action: #selector(handleTap(_:)))
            tap.cancelsTouchesInView = false
            tap.delaysTouchesBegan = false
            tap.delaysTouchesEnded = false
            tap.delegate = self
            host.addGestureRecognizer(tap)

            hostView = host
            tapRecognizer = tap
        }

        func detach() {
            if let tap = tapRecognizer, let host = hostView {
                host.removeGestureRecognizer(tap)
            }
            tapRecognizer = nil
            hostView = nil
        }

        private func resolveHostView(for view: UIView) -> UIView? {
            var responder: UIResponder? = view.next
            while let current = responder {
                if let vc = current as? UIViewController {
                    return vc.view
                }
                responder = current.next
            }
            return view.superview
        }

        nonisolated func gestureRecognizer(
            _ gestureRecognizer: UIGestureRecognizer,
            shouldRecognizeSimultaneouslyWith otherGestureRecognizer: UIGestureRecognizer
        ) -> Bool {
            true
        }

        func gestureRecognizer(_ gestureRecognizer: UIGestureRecognizer, shouldReceive touch: UITouch) -> Bool {
            guard let bridge = bridgeView,
                  let window = bridge.window,
                  !bridge.isHidden,
                  bridge.alpha > 0.01,
                  MobileKeyboard.hasActiveTextInput(in: window) else {
                return false
            }

            let location = touch.location(in: bridge)
            guard bridge.bounds.contains(location) else { return false }
            guard !MobileKeyboard.isTextInputOrSearchChrome(touch.view) else { return false }
            return true
        }

        @objc private func handleTap(_ recognizer: UITapGestureRecognizer) {
            guard recognizer.state == .ended else { return }
            guard MobileKeyboard.hasActiveTextInput(in: bridgeView?.window) else { return }
            onDismiss?()
            MobileKeyboard.dismiss()
        }
    }
}

