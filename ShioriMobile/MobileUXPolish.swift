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
        guard now - lastReselectTime > 0.14 else { return }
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

/// Observes taps on the hosting `UITabBarController`'s tab bar without replacing its delegate,
/// so re-tapping an active tab (scroll to top) or double-tapping the standalone Search orb
/// (summon keyboard) fires reliably on iOS 26+.
struct MobileTabBarReselectObserver: UIViewControllerRepresentable {
    let onReselectCurrentTab: () -> Void

    func makeCoordinator() -> Coordinator {
        Coordinator(onReselectCurrentTab: onReselectCurrentTab)
    }

    func makeUIViewController(context: Context) -> ObserverController {
        let controller = ObserverController()
        controller.onAppearAttach = { [weak coordinator = context.coordinator] host in
            coordinator?.attachIfNeeded(from: host)
        }
        return controller
    }

    func updateUIViewController(_ uiViewController: ObserverController, context: Context) {
        context.coordinator.onReselectCurrentTab = onReselectCurrentTab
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
        var onReselectCurrentTab: () -> Void
        private weak var observedTabBar: UITabBar?
        private weak var tabBarController: UITabBarController?
        private var tapRecognizer: UITapGestureRecognizer?
        private var preTapSelectedIndex: Int?

        init(onReselectCurrentTab: @escaping () -> Void) {
            self.onReselectCurrentTab = onReselectCurrentTab
        }

        func attachIfNeeded(from controller: UIViewController) {
            guard let tbc = controller.tabBarController else { return }
            tabBarController = tbc
            let tabBar = tbc.tabBar
            guard observedTabBar !== tabBar else { return }

            if let existing = tapRecognizer, let oldBar = observedTabBar {
                oldBar.removeGestureRecognizer(existing)
            }

            let tap = UITapGestureRecognizer(target: self, action: #selector(handleTabBarTap(_:)))
            tap.cancelsTouchesInView = false
            tap.delaysTouchesBegan = false
            tap.delaysTouchesEnded = false
            tap.delegate = self
            tabBar.addGestureRecognizer(tap)

            observedTabBar = tabBar
            tapRecognizer = tap
        }

        nonisolated func gestureRecognizer(
            _ gestureRecognizer: UIGestureRecognizer,
            shouldRecognizeSimultaneouslyWith otherGestureRecognizer: UIGestureRecognizer
        ) -> Bool {
            true
        }

        func gestureRecognizer(_ gestureRecognizer: UIGestureRecognizer, shouldReceive touch: UITouch) -> Bool {
            preTapSelectedIndex = tabBarController?.selectedIndex
            return true
        }

        @objc private func handleTabBarTap(_ recognizer: UITapGestureRecognizer) {
            guard recognizer.state == .ended else { return }
            let initialIndex = preTapSelectedIndex
            DispatchQueue.main.async { [weak self] in
                guard let self, let tbc = self.tabBarController else { return }
                if let initialIndex, tbc.selectedIndex == initialIndex {
                    self.onReselectCurrentTab()
                }
            }
        }
    }
}
