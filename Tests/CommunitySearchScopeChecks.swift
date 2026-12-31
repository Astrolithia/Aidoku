import Foundation

@main
struct CommunitySearchScopeChecks {
    private nonisolated struct Source: Identifiable, Sendable {
        let id: String
        let rating: CommunitySourceAdultRating
    }

    private actor Requests {
        var sent: Set<String> = []
        func search(_ id: String, query: String) -> String {
            precondition(query == "海贼王")
            precondition(sent.insert(id).inserted)
            return id
        }
    }

    @MainActor static func main() async {
        typealias Scope = CommunitySearchScope
        typealias Policy = CommunitySourcePolicy
        let suite = "shiori.search.tests.\(UUID().uuidString)"
        let defaults = UserDefaults(suiteName: suite)!
        defer { defaults.removePersistentDomain(forName: suite) }
        let installed = [Source(id: "safe", rating: .safe), Source(id: "mixed", rating: .partial),
                         Source(id: "adult", rating: .adultOnly), Source(id: "mihon.123", rating: .adultOnly),
                         Source(id: "other", rating: .safe)]

        func edit(_ update: (inout Scope) -> Void) {
            let original = Scope(in: defaults)
            var draft = original
            update(&draft)
            draft.save(comparedTo: original, in: defaults)
        }

        func verify(_ expected: [String], line: UInt = #line) async {
            let reopened = UserDefaults(suiteName: suite)!
            let scope = Scope(in: reopened)
            let selected = scope.sources(from: installed, policy: Policy(in: reopened), ratingKeyPath: \.rating)
            precondition(selected.map(\.id) == expected, "unexpected search order at line \(line)")
            let requests = Requests()
            var received: Set<String> = []
            await CommunitySearchBatch.run(selected) { source in
                await requests.search(source.id, query: "海贼王")
            } receive: { _, id in
                received.insert(id)
            }
            let sent = await requests.sent
            precondition(sent == Set(expected) && received == sent, "unexpected fan-out at line \(line)")
        }

        await verify(["safe", "mixed", "other"])
        edit { $0.pinnedOnly = true }
        await verify([]) // Never fall back to all sources.
        Policy.apply(.pin(true), to: "adult", in: defaults)
        Policy.apply(.pin(true), to: "mihon.123", in: defaults)
        await verify([])
        Policy.apply(.pin(true), to: "mixed", in: defaults)
        Policy.apply(.pin(true), to: "other", in: defaults)
        await verify(["mixed", "other"])
        edit { $0.excluded.insert("mixed") }
        await verify(["other"])
        Policy.apply(.disable(true), to: "other", in: defaults)
        await verify([])
        Policy.apply(.disable(false), to: "other", in: defaults)
        Policy.apply(.contentRating(.adultOnly), to: "other", in: defaults)
        await verify([])
        Policy.apply(.contentRating(nil), to: "other", in: defaults)
        edit { $0.pinnedOnly = false }
        await verify(["other", "safe"])
        edit { $0.rating = .all }
        await verify(["adult", "mihon.123", "other", "safe"])
        edit { $0.rating = .adultOnly }
        await verify(["adult", "mihon.123"])
        edit { $0.rating = .partial }
        await verify([])
        Policy.apply(.uninstall, to: "mixed", in: defaults)
        await verify(["mixed"]) // Reinstalled source has no stale exclusion or pin.
        edit { $0.rating = .safe }
        await verify(["other", "safe"])
        let stale = Scope(in: defaults)
        edit { $0.excluded.insert("safe") }
        var second = stale
        second.excluded.insert("other")
        second.save(comparedTo: stale, in: defaults)
        await verify([])
        defaults.set("unknown", forKey: "community.search.rating")
        await verify(["mixed"])
        precondition(Policy(in: defaults).ordered(installed, enabledOnly: true).count == installed.count)
        print("PASS: cross-source request sets, persisted scope, pin intersection, ratings, disable, overrides, exclusions, uninstall, concurrent edits and empty scope")
    }
}
