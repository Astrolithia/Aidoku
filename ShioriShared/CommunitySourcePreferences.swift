import AidokuMacRunner
import CoreFoundation
import Foundation

/// The subset of plugin settings supported by the Mac form. Login and protected settings are separate.
nonisolated struct CommunitySourcePreferences: Sendable {
    struct Scope: Sendable {
        let sourceID: String
        let installedIDs: Set<String>
        var activeLoginKey: String? = nil

        func key(_ setting: String) -> String? {
            let reserved = ["reader", "browse", "com.apple", "com.astrolithia"]
            guard installedIDs.contains(sourceID), Self.isPath(sourceID), Self.isPath(setting),
                  !reserved.contains(where: { sourceID == $0 || sourceID.hasPrefix($0 + ".") }) else { return nil }
            // This is the exact namespace used by the Runner's defaults.get/set imports.
            let fullKey = "\(sourceID).\(setting)"
            guard !installedIDs.contains(where: { $0 != sourceID && fullKey.hasPrefix($0 + ".") }) else { return nil }
            return fullKey
        }

        fileprivate static func isPath(_ value: String) -> Bool {
            let allowed = CharacterSet(charactersIn: "abcdefghijklmnopqrstuvwxyzABCDEFGHIJKLMNOPQRSTUVWXYZ0123456789._-")
            return !value.isEmpty && value.utf8.count <= 128
                && value.unicodeScalars.allSatisfy { allowed.contains($0) }
                && value.split(separator: ".", omittingEmptySubsequences: false).allSatisfy { !$0.isEmpty }
        }
    }

    enum Value: Equatable, Sendable {
        case toggle(Bool)
        case selection(String)
        case multiSelection([String])
    }

    struct Choice: Identifiable, Sendable {
        let id: String
        let title: String
    }

    struct Control: Identifiable, Sendable {
        enum Kind: Sendable {
            case toggle(defaultValue: Bool, subtitle: String?)
            case select(choices: [Choice], defaultValue: String)
            case multiSelect(choices: [Choice], defaultValue: [String])
        }

        let id: String
        let title: String
        let kind: Kind
        let notification: String?
        let refreshesSettings: Bool
        fileprivate let rules: [Rule]
    }

    struct Group: Identifiable, Sendable {
        let id: Int
        let title: String?
        var controls: [Control]
    }

    fileprivate struct Rule: Sendable {
        let requires: String?
        let requiresFalse: String?

        func isMet(in scope: Scope, defaults: UserDefaults) -> Bool {
            if let requires, Self.matches(requires, in: scope, defaults: defaults) != true { return false }
            if let requiresFalse, Self.matches(requiresFalse, in: scope, defaults: defaults) != false { return false }
            return true
        }

        /// Runner settings use `key`, `key == value`, and `&&`. Fail closed for unsupported expressions.
        private static func matches(_ expression: String, in scope: Scope, defaults: UserDefaults) -> Bool? {
            if expression.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty { return true }
            var result = true
            for clause in expression.components(separatedBy: "&&") {
                let parts = clause.components(separatedBy: "==").map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }
                guard parts.count <= 2, let name = parts.first, Scope.isPath(name) else { return nil }
                if name == "true" { continue }
                guard let key = scope.key(name) else { return nil }
                let value = name == scope.activeLoginKey ? "1" : defaults.string(forKey: key)
                let matches = parts.count == 2 ? value == parts[1] : value != nil && value != "0"
                result = result && matches
            }
            return result
        }
    }

    private struct Leaf {
        let setting: Setting
        let group: String?
        let rules: [Rule]
        let isProtected: Bool
    }

    let scope: Scope
    let groups: [Group]
    let hasUnsupportedSettings: Bool

    init(settings: [Setting], scope: Scope) {
        self.scope = scope
        let leaves = Self.leaves(in: settings)
        let counts = Dictionary(leaves.lazy.filter { !$0.setting.key.isEmpty }.map { ($0.setting.key, 1) }, uniquingKeysWith: +)
        var groups: [Group] = []
        var skipped = false
        for leaf in leaves {
            let setting = leaf.setting
            if case .login = setting.value { continue }
            guard !leaf.isProtected, counts[setting.key] == 1, Self.isOrdinaryKey(setting.key), scope.key(setting.key) != nil,
                  let kind = Self.kind(for: setting) else {
                skipped = true
                continue
            }
            let control = Control(
                id: setting.key, title: setting.title.isEmpty ? setting.key : setting.title, kind: kind,
                notification: setting.notification, refreshesSettings: setting.refreshes.contains("settings"), rules: leaf.rules
            )
            if let last = groups.indices.last, groups[last].title == leaf.group {
                groups[last].controls.append(control)
            } else {
                groups.append(.init(id: groups.count, title: leaf.group, controls: [control]))
            }
        }
        self.groups = groups
        hasUnsupportedSettings = skipped
    }

    func values(in defaults: UserDefaults = .standard) -> [String: Value] {
        Dictionary(uniqueKeysWithValues: groups.flatMap(\.controls).map { ($0.id, value(for: $0, in: defaults)) })
    }

    func isEnabled(_ control: Control, in defaults: UserDefaults = .standard) -> Bool {
        scope.key(control.id) != nil && control.rules.allSatisfy { $0.isMet(in: scope, defaults: defaults) }
    }

    @discardableResult
    func store(_ value: Value, for id: String, using liveScope: Scope? = nil, in defaults: UserDefaults = .standard) -> Bool {
        let currentScope = liveScope ?? scope
        guard currentScope.sourceID == scope.sourceID,
              let control = groups.lazy.flatMap(\.controls).first(where: { $0.id == id }),
              let key = currentScope.key(id), control.rules.allSatisfy({ $0.isMet(in: currentScope, defaults: defaults) }),
              value != self.value(for: control, in: defaults) else { return false }
        switch (control.kind, value) {
        case (.toggle, .toggle(let enabled)):
            defaults.set(enabled, forKey: key)
        case (.select(let choices, _), .selection(let id)) where choices.contains(where: { $0.id == id }):
            defaults.set(id, forKey: key)
        case (.multiSelect(let choices, _), .multiSelection(let ids)):
            let validSet = Set(choices.map(\.id))
            guard ids.allSatisfy({ validSet.contains($0) }) else { return false }
            let ordered = choices.map(\.id).filter { ids.contains($0) }
            defaults.set(ordered, forKey: key)
        default: return false
        }
        return true
    }

    private func value(for control: Control, in defaults: UserDefaults) -> Value {
        let stored = scope.key(control.id).flatMap { defaults.object(forKey: $0) }
        switch control.kind {
        case .toggle(let fallback, _):
            guard let bool = stored as? NSNumber, CFGetTypeID(bool) == CFBooleanGetTypeID() else { return .toggle(fallback) }
            return .toggle(bool.boolValue)
        case .select(let choices, let fallback):
            guard let id = stored as? String, choices.contains(where: { $0.id == id }) else { return .selection(fallback) }
            return .selection(id)
        case .multiSelect(let choices, let fallback):
            guard let arr = stored as? [String] else { return .multiSelection(fallback) }
            let validSet = Set(choices.map(\.id))
            let filtered = choices.map(\.id).filter { arr.contains($0) && validSet.contains($0) }
            return .multiSelection(filtered)
        }
    }

    private static func leaves(
        in settings: [Setting], path: [String] = [], rules: [Rule] = [], protected: Bool = false
    ) -> [Leaf] {
        settings.flatMap { setting -> [Leaf] in
            let nextRules = (setting.requires != nil || setting.requiresFalse != nil)
                ? rules + [Rule(requires: setting.requires, requiresFalse: setting.requiresFalse)] : rules
            let nextPath = setting.title.isEmpty ? path : path + [setting.title]
            switch setting.value {
            case .group(let group):
                return leaves(in: group.items, path: nextPath, rules: nextRules, protected: protected)
            case .page(let page):
                return leaves(in: page.items, path: nextPath, rules: nextRules, protected: protected || page.authToOpen == true)
            default:
                return [Leaf(setting: setting, group: path.isEmpty ? nil : path.joined(separator: " › "), rules: nextRules, isProtected: protected)]
            }
        }
    }

    private static func isOrdinaryKey(_ key: String) -> Bool {
        let reserved: Set<String> = [
            "true", "login", "logout", "password", "passwd", "username", "token", "cookie", "cookies", "auth", "secret",
            "session", "credential", "credentials", "apikey", "api_key", "accesstoken", "refreshtoken", "auth_token", "profile", "favstatemap"
        ]
        return !key.lowercased().split(separator: ".").contains { reserved.contains(String($0)) }
    }

    private static func kind(for setting: Setting) -> Control.Kind? {
        switch setting.value {
        case .toggle(let toggle) where toggle.authToDisable != true:
            return .toggle(defaultValue: toggle.defaultValue ?? false, subtitle: toggle.subtitle)
        case .select(let select) where select.authToOpen != true:
            var seen = Set<String>()
            let choices = select.values.enumerated().compactMap { offset, value -> Choice? in
                guard seen.insert(value).inserted else { return nil }
                let title = select.titles.flatMap { $0.indices.contains(offset) ? $0[offset] : nil }
                return Choice(id: value, title: title ?? (value.isEmpty ? "（空值）" : value))
            }
            guard let first = choices.first else { return nil }
            let fallback = select.defaultValue.flatMap { value in choices.contains { $0.id == value } ? value : nil } ?? first.id
            return .select(choices: choices, defaultValue: fallback)
        case .multiselect(let multi) where multi.authToOpen != true:
            var seen = Set<String>()
            let choices = multi.values.enumerated().compactMap { offset, value -> Choice? in
                guard seen.insert(value).inserted else { return nil }
                let title = multi.titles.flatMap { $0.indices.contains(offset) ? $0[offset] : nil }
                return Choice(id: value, title: title ?? (value.isEmpty ? "（空值）" : value))
            }
            guard !choices.isEmpty else { return nil }
            let declaredDefaults = Set(multi.defaultValue ?? [])
            let fallback = choices.map(\.id).filter { declaredDefaults.contains($0) }
            return .multiSelect(choices: choices, defaultValue: fallback)
        default: return nil
        }
    }
}
