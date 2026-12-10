import Foundation

nonisolated enum CommunityOfflineChapters {
    /// Do not substitute an older downloaded chapter for a newer position that is not offline.
    static func resumeKey(
        knownKeys: Set<String>, downloadedKeys: Set<String>, lastReadAt: (String) -> Date?, isCompleted: (String) -> Bool
    ) -> String? {
        var latest: (key: String, date: Date)?
        var ambiguous = false
        for key in knownKeys.union(downloadedKeys) where !key.isEmpty {
            guard let date = lastReadAt(key) else { continue }
            if let previous = latest {
                if date < previous.date { continue }
                if date == previous.date {
                    ambiguous = true
                    continue
                }
            }
            latest = (key, date)
            ambiguous = false
        }
        guard !ambiguous, let latest, downloadedKeys.contains(latest.key), !isCompleted(latest.key) else { return nil }
        return latest.key
    }

    /// A published manifest is not enough if the files were removed or only partly copied.
    static func containsEveryPage(_ files: [URL]) -> Bool {
        !files.isEmpty && files.allSatisfy { file in
            guard let values = try? file.resourceValues(forKeys: [.isRegularFileKey, .isReadableKey, .fileSizeKey]),
                  values.isRegularFile == true, values.isReadable == true, let size = values.fileSize else { return false }
            // Empty text pages are supported; an empty PNG cannot be a saved image.
            return size > 0 || file.pathExtension == "txt"
        }
    }
}
