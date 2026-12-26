import Foundation

nonisolated enum CommunityOfflineChapters {
    /// Do not substitute an older downloaded chapter for a newer position that is not offline.
    static func resumeKey(
        knownKeys: Set<String>, downloadedKeys: Set<String>, lastReadAt: (String) -> Date?, isCompleted: (String) -> Bool
    ) -> String? {
        guard case .chapter(let key) = latestReading(in: knownKeys.union(downloadedKeys), lastReadAt: lastReadAt),
              downloadedKeys.contains(key), !isCompleted(key) else { return nil }
        return key
    }

    enum LatestReading: Equatable, Sendable {
        case none, ambiguous, chapter(String)
    }

    /// Include all known reading positions, not only offline chapters. A missing newest position
    /// must never silently send the reader back to an older downloaded chapter.
    static func latestReading(in keys: Set<String>, lastReadAt: (String) -> Date?) -> LatestReading {
        var latest: (key: String, date: Date)?
        var ambiguous = false
        for key in keys where !key.isEmpty {
            guard let date = lastReadAt(key), date.timeIntervalSinceReferenceDate.isFinite else { continue }
            if let previous = latest {
                if date < previous.date { continue }
                if date == previous.date { ambiguous = true; continue }
            }
            latest = (key, date)
            ambiguous = false
        }
        guard let latest else { return .none }
        return ambiguous ? .ambiguous : .chapter(latest.key)
    }

    /// Pause only for queue-wide problems. A timeout or a bad URL can be source-specific.
    static func pauseReason(for error: Error) -> String? {
        var cause = error as NSError
        for _ in 0..<4 {
            if cause.domain == NSURLErrorDomain,
               [NSURLErrorNotConnectedToInternet, NSURLErrorNetworkConnectionLost, NSURLErrorDataNotAllowed].contains(cause.code) {
                return "网络连接中断，已保留队列。联网后请继续下载。"
            }
            if (cause.domain == NSCocoaErrorDomain && cause.code == CocoaError.fileWriteOutOfSpace.rawValue) ||
                (cause.domain == NSPOSIXErrorDomain && cause.code == POSIXErrorCode.ENOSPC.rawValue) {
                return "存储空间不足，已保留队列。请释放空间后继续下载。"
            }
            guard let next = cause.userInfo[NSUnderlyingErrorKey] as? NSError else { break }
            cause = next
        }
        return nil
    }

    /// A published manifest is not enough if the files were removed or only partly copied.
    static func containsEveryPage(_ files: [URL]) -> Bool {
        !files.isEmpty && files.allSatisfy { file in
            // URL resources can outlive the file they described (e.g. a replaced page).
            var file = file
            file.removeAllCachedResourceValues()
            guard file.isFileURL,
                  let values = try? file.resourceValues(forKeys: [.isRegularFileKey, .isReadableKey, .fileSizeKey, .isSymbolicLinkKey]),
                  values.isSymbolicLink == false,
                  values.isRegularFile == true, values.isReadable == true, let size = values.fileSize else { return false }
            // Empty text pages are supported; an empty PNG cannot be a saved image.
            return size > 0 || file.pathExtension == "txt"
        }
    }
}
