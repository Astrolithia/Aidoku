import Foundation

/// Read-only preview and selective opt-in recovery plan for upstream Aidoku `sourceLists`.
/// Never performs network requests, never installs plugins, and never retains raw invalid strings.
nonisolated struct CommunityBackupSourceLists: Equatable, Sendable {
    static let maxInputEntries = 200

    let available: [URL]
    let alreadySaved: [URL]
    let duplicateCount: Int
    let invalidCount: Int
    let overflowCount: Int
    let malformedContainer: Bool

    var totalScanned: Int {
        available.count + alreadySaved.count + duplicateCount + invalidCount + overflowCount
    }

    var isEmpty: Bool {
        totalScanned == 0 && !malformedContainer
    }

    var hasSkippedItems: Bool {
        duplicateCount > 0 || invalidCount > 0 || overflowCount > 0 || malformedContainer
    }

    static let empty = Self(
        available: [], alreadySaved: [], duplicateCount: 0,
        invalidCount: 0, overflowCount: 0, malformedContainer: false
    )

    /// Classifies pre-validated entries (`nil` denotes an invalid or oversized raw input already discarded).
    static func make(
        validatedEntries: [URL?],
        overflowCount: Int = 0,
        malformedContainer: Bool = false,
        saved: [URL]
    ) -> Self {
        let savedSet = Set(saved.compactMap { try? CommunityCustomIndex.address($0.absoluteString) })
        var seen: Set<URL> = []
        var available: [URL] = []
        var alreadySaved: [URL] = []
        var duplicates = 0
        var invalid = 0
        for entry in validatedEntries {
            guard let url = entry, let valid = try? CommunityCustomIndex.address(url.absoluteString) else {
                invalid += 1
                continue
            }
            guard seen.insert(valid).inserted else {
                duplicates += 1
                continue
            }
            if savedSet.contains(valid) {
                alreadySaved.append(valid)
            } else {
                available.append(valid)
            }
        }
        return Self(
            available: available,
            alreadySaved: alreadySaved,
            duplicateCount: duplicates,
            invalidCount: invalid,
            overflowCount: max(0, overflowCount),
            malformedContainer: malformedContainer
        )
    }

    /// Re-evaluates available vs alreadySaved against the latest saved local indexes.
    func reconciled(with saved: [URL]) -> Self {
        let savedSet = Set(saved.compactMap { try? CommunityCustomIndex.address($0.absoluteString) })
        let allValid = available + alreadySaved
        var nextAvailable: [URL] = []
        var nextSaved: [URL] = []
        for url in allValid {
            if savedSet.contains(url) {
                nextSaved.append(url)
            } else {
                nextAvailable.append(url)
            }
        }
        return Self(
            available: nextAvailable,
            alreadySaved: nextSaved,
            duplicateCount: duplicateCount,
            invalidCount: invalidCount,
            overflowCount: overflowCount,
            malformedContainer: malformedContainer
        )
    }

    /// Saves only the explicitly selected subset that belongs to `available`.
    /// Re-checks live capacity atomically and never partially writes.
    @MainActor
    func apply(selected: Set<URL>, in defaults: UserDefaults = .standard) throws -> CommunityCustomIndex.ImportResult {
        let ordered = available.filter { selected.contains($0) }
        guard !ordered.isEmpty else {
            return .init(added: [], alreadySavedCount: 0)
        }
        return try CommunityCustomIndex.addMissing(ordered, in: defaults)
    }
}
