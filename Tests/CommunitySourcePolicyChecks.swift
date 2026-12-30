import Foundation

@main
struct CommunitySourcePolicyChecks {
    private struct Example: Identifiable {
        let id: String
        let name = "Same display name"
    }

    static func main() throws {
        typealias Policy = CommunitySourcePolicy
        let suite = "source-policy-" + UUID().uuidString
        let defaults = UserDefaults(suiteName: suite)!
        defer { defaults.removePersistentDomain(forName: suite) }
        let installed = ["en.c", "zh.a", "en.b"].map { Example(id: $0) }
        let before = Policy(in: defaults)
        precondition(before.ordered(installed, enabledOnly: true).map(\.id) == installed.map(\.id))
        let sentinel = "test.library"
        defaults.set(["zh.a", "en.b"], forKey: sentinel)
        Policy.apply(.pin(true), to: "en.b", in: defaults)
        Policy.apply(.pin(true), to: "zh.a", in: defaults)
        Policy.apply(.disable(true), to: "zh.a", in: defaults)
        let reopened = Policy(in: UserDefaults(suiteName: suite)!)
        precondition(reopened.ordered(installed).map(\.id) == ["zh.a", "en.b", "en.c"])
        precondition(reopened.ordered(installed, enabledOnly: true).map(\.id) == ["en.b", "en.c"])
        try Policy.requireEnabled("en.b", in: defaults)
        do { try Policy.requireEnabled("zh.a", in: defaults); fatalError("disabled source opened") }
        catch is Policy.Disabled {}
        Policy.apply(.disable(false), to: "zh.a", in: defaults)
        try Policy.requireEnabled("zh.a", in: defaults)
        precondition(Policy(in: defaults).pinned == ["en.b", "zh.a"])
        Policy.apply(.disable(true), to: "zh.a", in: defaults)
        Policy.apply(.uninstall, to: "zh.a", in: defaults)
        let after = Policy(in: defaults)
        precondition(after.disabled.isEmpty && after.pinned == ["en.b"])
        Policy.apply(.pin(false), to: "en.b", in: defaults)
        precondition(Policy(in: defaults).ordered(installed).map(\.id) == installed.map(\.id))
        precondition(defaults.stringArray(forKey: sentinel) == ["zh.a", "en.b"])

        // Portable opt-in restoreMissing: preserves local choices, rejects non-IDs/URLs, idempotent.
        Policy.apply(.pin(true), to: "zh.localpin", in: defaults)
        Policy.apply(.disable(true), to: "zh.localdis", in: defaults)
        let restored = Policy.restoreMissing(
            pinned: ["zh.localpin", "zh.localdis", "zh.newpin", "zh.newpin", "https://user:pass@example.org"],
            disabled: ["zh.localpin", "zh.localdis", "zh.newdis", "../bad"],
            in: defaults
        )
        precondition(restored.pinned == 1 && restored.disabled == 1)
        let migrated = Policy(in: defaults)
        precondition(migrated.pinned == ["zh.localpin", "zh.newpin"])
        precondition(migrated.disabled == ["zh.localdis", "zh.newdis"])
        let second = Policy.restoreMissing(pinned: ["zh.newpin"], disabled: ["zh.newdis"], in: defaults)
        precondition(second.pinned == 0 && second.disabled == 0)
        print("PASS: exact source IDs, stable pin order, persisted disable, search exclusion, open guard, re-enable, uninstall and portable preference restore")
    }
}
