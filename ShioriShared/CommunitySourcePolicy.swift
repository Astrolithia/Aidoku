import Foundation

/// Three-tier adult content classification for community sources (auto-read from manifest, user-overridable per source).
nonisolated enum CommunitySourceAdultRating: Int, CaseIterable, Codable, Sendable, Hashable, Identifiable {
    case safe = 0
    case partial = 1
    case adultOnly = 2

    var id: Int { rawValue }

    init(rawCode: Int) {
        switch rawCode {
        case ...0: self = .safe
        case 1: self = .partial
        default: self = .adultOnly
        }
    }

    var title: String {
        switch self {
        case .safe: "无成人内容"
        case .partial: "部分含成人内容"
        case .adultOnly: "全是成人"
        }
    }

    var shortTitle: String {
        switch self {
        case .safe: "无成人"
        case .partial: "含成人"
        case .adultOnly: "全成人"
        }
    }

    var systemImage: String {
        switch self {
        case .safe: "checkmark.shield"
        case .partial: "exclamationmark.shield"
        case .adultOnly: "18.circle"
        }
    }
}

/// Device preferences, independent of the set of installed plugins synced by WebDAV.
nonisolated struct CommunitySourcePolicy {
    static let changed = Notification.Name("CommunitySourcePolicy.changed")
    private static let pinnedKey = "community.sources.pinnedIDs"
    private static let disabledKey = "community.sources.disabledIDs"
    private static let contentRatingsKey = "community.sources.contentRatings"

    enum Change { case pin(Bool), disable(Bool), contentRating(CommunitySourceAdultRating?), uninstall }
    struct Disabled: LocalizedError {
        var errorDescription: String? { "图源已停用，请在「浏览」中重新启用。" }
    }

    let pinned: Set<String>
    let disabled: Set<String>
    let contentRatings: [String: CommunitySourceAdultRating]

    init(in defaults: UserDefaults = .standard) {
        pinned = Set(defaults.stringArray(forKey: Self.pinnedKey) ?? [])
        disabled = Set(defaults.stringArray(forKey: Self.disabledKey) ?? [])
        let rawMap = defaults.dictionary(forKey: Self.contentRatingsKey) as? [String: Int] ?? [:]
        var parsed: [String: CommunitySourceAdultRating] = [:]
        for (key, value) in rawMap {
            parsed[key] = CommunitySourceAdultRating(rawCode: value)
        }
        contentRatings = parsed
    }

    func overrideRating(for id: String) -> CommunitySourceAdultRating? {
        contentRatings[id]
    }

    func effectiveRating(for id: String, defaultRating: CommunitySourceAdultRating) -> CommunitySourceAdultRating {
        contentRatings[id] ?? defaultRating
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
        func setRating(_ rating: CommunitySourceAdultRating?) {
            var map = defaults.dictionary(forKey: contentRatingsKey) as? [String: Int] ?? [:]
            if let rating {
                map[id] = rating.rawValue
            } else {
                map.removeValue(forKey: id)
            }
            defaults.set(map, forKey: contentRatingsKey)
        }
        switch change {
        case .pin(let value): set(pinnedKey, value)
        case .disable(let value): set(disabledKey, value)
        case .contentRating(let rating): setRating(rating)
        case .uninstall:
            set(pinnedKey, false)
            set(disabledKey, false)
            setRating(nil)
        }
        NotificationCenter.default.post(name: changed, object: id)
    }

    /// Appends missing portable pin/disable preferences by stable source ID without overriding local choices.
    /// Re-reads the live preferences to respect concurrent edits across windows.
    @MainActor static func restoreMissing(
        pinned incomingPinned: [String], disabled incomingDisabled: [String], in defaults: UserDefaults = .standard
    ) -> (pinned: Int, disabled: Int) {
        let initialPinned = Set(defaults.stringArray(forKey: pinnedKey) ?? [])
        let initialDisabled = Set(defaults.stringArray(forKey: disabledKey) ?? [])
        var nextPinned = initialPinned
        var nextDisabled = initialDisabled
        var addedPinned = 0
        var addedDisabled = 0
        for id in incomingPinned where isPortableSourceID(id) {
            guard !initialPinned.contains(id), !initialDisabled.contains(id), nextPinned.insert(id).inserted else { continue }
            addedPinned += 1
        }
        for id in incomingDisabled where isPortableSourceID(id) {
            guard !initialDisabled.contains(id), !initialPinned.contains(id), nextDisabled.insert(id).inserted else { continue }
            addedDisabled += 1
        }
        if addedPinned > 0 { defaults.set(nextPinned.sorted(), forKey: pinnedKey) }
        if addedDisabled > 0 { defaults.set(nextDisabled.sorted(), forKey: disabledKey) }
        if addedPinned > 0 || addedDisabled > 0 {
            NotificationCenter.default.post(name: changed, object: nil)
        }
        return (addedPinned, addedDisabled)
    }

    private static func isPortableSourceID(_ id: String) -> Bool {
        !id.isEmpty && id != "." && id != ".." && id.utf8.count <= 128
            && id.utf8.allSatisfy { (97...122).contains($0) || (48...57).contains($0) || [45, 46, 95].contains($0) }
    }
}
