import Foundation

nonisolated enum CommunityLibraryStartupCheck {
    static let enabledKey = "library.community.checkOnLaunch"

    static var isEnabled: Bool { UserDefaults.standard.bool(forKey: enabledKey) }

    /// Claim the local calendar day before requesting anything. Even a failed or interrupted attempt
    /// must not start a new automatic retry loop on relaunch; manual checks are not restricted.
    @concurrent static func claimToday() async throws -> Bool {
        try Task.checkCancellation()
        let file = try markerURL()
        try FileManager.default.createDirectory(at: file.deletingLastPathComponent(), withIntermediateDirectories: true)
        var coordinationError: NSError?
        var result: Result<Bool, Error>?
        // Windows share a model; coordinate the marker too in case two app processes share a library.
        NSFileCoordinator().coordinate(writingItemAt: file, options: .forReplacing, error: &coordinationError) { url in
            result = Result {
                try Task.checkCancellation()
                guard isEnabled else { return false }
                let now = Date.now
                do {
                    let lastAttempt = try JSONDecoder().decode(Date.self, from: Data(contentsOf: url))
                    if Calendar.autoupdatingCurrent.isDate(lastAttempt, inSameDayAs: now) { return false }
                } catch let error as CocoaError where error.code == .fileReadNoSuchFile || error.code == .fileNoSuchFile {
                    // No automatic check yet.
                }
                try JSONEncoder().encode(now).write(to: url, options: .atomic)
                return true
            }
        }
        if let coordinationError { throw coordinationError }
        guard let result else { throw CocoaError(.fileWriteUnknown) }
        return try result.get()
    }

    private static func markerURL() throws -> URL {
#if os(macOS) && DEBUG
        // The fixture's books reset on restart. Give the date marker a separate persistent location
        // under the fixture sandbox so the same-day relaunch rule can be inspected without real data.
        if CommunityShelfFixture.isActive {
            return try FileManager.default.url(for: .applicationSupportDirectory, in: .userDomainMask,
                                               appropriateFor: nil, create: true)
                .appendingPathComponent("AidokuMacAcceptance", isDirectory: true)
                .appendingPathComponent("StartupShelfCheck.json")
        }
#endif
        return try CommunityMacStorage.root().appendingPathComponent("StartupShelfCheck.json")
    }

#if os(macOS) && DEBUG
    static func resetFixtureMarker() {
        guard CommunityShelfFixture.isActive, let file = try? markerURL() else { return }
        try? FileManager.default.removeItem(at: file)
    }
#endif
}
