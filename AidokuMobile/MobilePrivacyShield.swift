import UIKit

/// SwiftUI overlays on the tab root sit below presented sheets and full-screen
/// readers. Cover each deactivating scene in its own non-key window instead.
@MainActor
final class MobilePrivacyShield: NSObject {
    static let shared = MobilePrivacyShield()
    private var covers: [ObjectIdentifier: UIWindow] = [:]

    private override init() {
        super.init()
        let center = NotificationCenter.default
        for name in [UIScene.willDeactivateNotification, UIScene.didEnterBackgroundNotification] {
            center.addObserver(self, selector: #selector(cover(_:)), name: name, object: nil)
        }
        for name in [UIScene.didActivateNotification, UIScene.didDisconnectNotification] {
            center.addObserver(self, selector: #selector(uncover(_:)), name: name, object: nil)
        }
    }

    @objc private func cover(_ notification: Notification) {
        guard let scene = notification.object as? UIWindowScene,
              CommunityPrivacy.shared.state.enabled || UserDefaults.standard.bool(forKey: CommunityLockState.previewKey),
              covers[ObjectIdentifier(scene)] == nil else { return }
        let window = UIWindow(windowScene: scene)
        window.windowLevel = .alert + 1
        window.isUserInteractionEnabled = false
        window.accessibilityElementsHidden = true
        let controller = UIViewController()
        controller.view.backgroundColor = .systemBackground
        let symbol = UIImageView(image: UIImage(systemName: "lock.fill", withConfiguration: UIImage.SymbolConfiguration(pointSize: 42)))
        symbol.tintColor = .secondaryLabel
        symbol.translatesAutoresizingMaskIntoConstraints = false
        controller.view.addSubview(symbol)
        NSLayoutConstraint.activate([
            symbol.centerXAnchor.constraint(equalTo: controller.view.centerXAnchor),
            symbol.centerYAnchor.constraint(equalTo: controller.view.centerYAnchor)
        ])
        window.rootViewController = controller
        covers[ObjectIdentifier(scene)] = window
        window.isHidden = false
    }

    @objc private func uncover(_ notification: Notification) {
        guard let scene = notification.object as? UIWindowScene else { return }
        covers.removeValue(forKey: ObjectIdentifier(scene))?.isHidden = true
    }
}
