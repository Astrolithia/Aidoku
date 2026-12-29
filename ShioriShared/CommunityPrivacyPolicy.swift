import Foundation

/// Snapshot once per reader, never per chapter. A second window changing the
/// preference must not turn an already private session into a recorded one.
nonisolated struct CommunityReadingPolicy: Equatable, Sendable {
    static let key = "privacy.privateReading"
    let isPrivate: Bool
    init(defaults: UserDefaults = .standard) { isPrivate = defaults.bool(forKey: Self.key) }

    var recordsActivity: Bool { !isPrivate }
    func record(_ write: () -> Void) {
        if recordsActivity { write() }
    }
}

/// The persisted flag never grants access. Every process starts locked when
/// enabled, and authentication results belong to one foreground request only.
nonisolated struct CommunityLockState: Equatable {
    enum Action { case enable, disable, unlock }
    static let key = "privacy.applicationLock"
    static let previewKey = "privacy.hidePreview"
    private(set) var enabled: Bool
    private(set) var locked: Bool
    private(set) var pending: UUID?
    private(set) var action: Action?

    init(enabled: Bool) {
        self.enabled = enabled
        locked = enabled
    }

    mutating func begin(_ action: Action) -> UUID? {
        guard pending == nil else { return nil }
        switch action {
        case .enable: guard !enabled else { return nil }
        case .disable:
            guard enabled && !locked else { return nil }
            // The macOS authentication panel may take focus. Protect the root
            // while verifying rather than cancelling a legitimate disable request.
            locked = true
        case .unlock: guard enabled && locked else { return nil }
        }
        let id = UUID()
        self.action = action
        pending = id
        return id
    }

    @discardableResult
    mutating func finish(_ id: UUID, success: Bool) -> Bool {
        guard pending == id, let action else { return false }
        pending = nil
        self.action = nil
        guard success else { return true }
        switch action {
        case .enable: enabled = true
        case .disable:
            enabled = false
            locked = false
        case .unlock: locked = false
        }
        return true
    }

    mutating func lock() {
        pending = nil
        action = nil
        locked = enabled
    }
}
