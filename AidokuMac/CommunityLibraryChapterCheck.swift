/// One manual shelf check can span multiple attempts. A retry replaces failures, not successful observations.
nonisolated struct CommunityLibraryChapterCheck<Work: Hashable & Sendable>: Sendable {
    struct Failure: Identifiable, Equatable, Sendable {
        let id: Work
        let message: String
    }

    struct Observation: Sendable {
        let work: Work
        let change: CommunityLibraryChapterSnapshot.BadgeCheck
    }

    private(set) var report = CommunityLibraryUpdateReport<Work>()
    private(set) var failures: [Failure] = []

    /// Use the live library records, not possibly deleted or stale copies from the failed attempt.
    func retryTargets<Entry>(in library: [Entry], id: (Entry) -> Work) -> [Entry] {
        var pending = Set(failures.map(\.id))
        return library.filter { pending.remove(id($0)) != nil }
    }

    mutating func finishAttempt(_ successes: [Observation], failures: [Failure]) {
        for observation in successes { report.record(observation.change, for: observation.work) }
        var seen = Set<Work>()
        self.failures = failures.filter { !report.didCheck($0.id) && seen.insert($0.id).inserted }
    }
}
