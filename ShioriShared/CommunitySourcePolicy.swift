import Foundation

/// Device preferences, independent of the set of installed plugins synced by WebDAV.
nonisolated struct CommunitySourcePolicy {
    static let changed = Notification.Name("CommunitySourcePolicy.changed")
    private static let pinnedKey = "community.sources.pinnedIDs"
    private static let disabledKey = "community.sources.disabledIDs"

    enum Change { case pin(Bool), disable(Bool), uninstall }
    struct Disabled: LocalizedError {
        var errorDescription: String? { "图源已停用，请在「浏览」中重新启用。" }
    }

    let pinned: Set<String>
    let disabled: Set<String>

    init(in defaults: UserDefaults = .standard) {
        pinned = Set(defaults.stringArray(forKey: Self.pinnedKey) ?? [])
        disabled = Set(defaults.stringArray(forKey: Self.disabledKey) ?? [])
    }

    /// Preserve the existing locale-aware ordering within each group.
    func ordered<T: Identifiable>(_ sources: [T], enabledOnly: Bool = false) -> [T] where T.ID == String {
        let visible = enabledOnly ? sources.filter { !disabled.contains($0.id) } : sources
        return visible.filter { pinned.contains($0.id) } + visible.filter { !pinned.contains($0.id) }
    }

    static func isEnabled(_ id: String, in defaults: UserDefaults = .standard) -> Bool {
        defaults.stringArray(forKey: disabledKey)?.contains(id) != true
    }

    static func requireEnabled(_ id: String, in defaults: UserDefaults = .standard) throws {
        guard isEnabled(id, in: defaults) else { throw Disabled() }
    }

    /// Always re-read the current preferences: a second window may have changed another source.
    @MainActor static func apply(_ change: Change, to id: String, in defaults: UserDefaults = .standard) {
        func set(_ key: String, _ value: Bool) {
            var ids = Set(defaults.stringArray(forKey: key) ?? [])
            if value { ids.insert(id) } else { ids.remove(id) }
            defaults.set(ids.sorted(), forKey: key)
        }
        switch change {
        case .pin(let value): set(pinnedKey, value)
        case .disable(let value): set(disabledKey, value)
        case .uninstall:
            set(pinnedKey, false)
            set(disabledKey, false)
        }
        NotificationCenter.default.post(name: changed, object: id)
    }
}
