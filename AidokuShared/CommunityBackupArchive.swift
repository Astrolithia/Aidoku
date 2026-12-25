import Foundation

/// Only files created by this archive are eligible for rotation. User exports live elsewhere.
nonisolated struct CommunityBackupArchive: Sendable {
    enum Kind: String, Sendable { case automatic, safety }

    struct Item: Identifiable, Sendable {
        let url: URL
        let kind: Kind
        let date: Date
        let bytes: Int64
        var id: URL { url }
    }

    let folder: URL

    static func isDue(last: Date?, days: Int, now: Date = .now) -> Bool {
        guard days > 0 else { return false }
        guard let last, last <= now else { return true }
        return now.timeIntervalSince(last) >= Double(days) * 86_400
    }

    @concurrent func list() async throws -> [Item] {
        let keys: Set<URLResourceKey> = [.isRegularFileKey, .isSymbolicLinkKey, .fileSizeKey]
        let urls: [URL]
        do {
            urls = try FileManager.default.contentsOfDirectory(at: folder, includingPropertiesForKeys: Array(keys))
        } catch let error as CocoaError where error.code == .fileReadNoSuchFile || error.code == .fileNoSuchFile {
            return []
        }
        return try urls.compactMap { url -> Item? in
            guard url.pathExtension == "aib" else { return nil }
            let parts = url.deletingPathExtension().lastPathComponent.split(separator: "_", omittingEmptySubsequences: false)
            guard parts.count == 3, let kind = Kind(rawValue: String(parts[0])), let milliseconds = Int64(parts[1]),
                  UUID(uuidString: String(parts[2])) != nil else { return nil }
            let info = try url.resourceValues(forKeys: keys)
            guard info.isRegularFile == true, info.isSymbolicLink != true else { return nil }
            return Item(url: url, kind: kind, date: Date(timeIntervalSince1970: Double(milliseconds) / 1000),
                        bytes: Int64(info.fileSize ?? 0))
        }.sorted { $0.date > $1.date }
    }

    @concurrent func save(_ data: Data, kind: Kind, keep: Int, now: Date = .now) async throws -> [Item] {
        let fm = FileManager.default
        try fm.createDirectory(at: folder, withIntermediateDirectories: true)
        let name = "\(kind.rawValue)_\(Int64(now.timeIntervalSince1970 * 1000))_\(UUID().uuidString)"
        let temporary = folder.appendingPathComponent(".\(name).tmp")
        let destination = folder.appendingPathComponent(name + ".aib")
        defer { try? fm.removeItem(at: temporary) }
        try data.write(to: temporary, options: .withoutOverwriting)
        let saved = try Data(contentsOf: temporary, options: .mappedIfSafe)
        guard saved == data, try CommunityMacBackup.decodeIfSupported(saved) != nil else {
            throw CommunityMacBackup.Failure.invalid
        }
        try Task.checkCancellation()
        try fm.moveItem(at: temporary, to: destination)
        // Keep the newly verified file even if the system clock moved backwards.
        let older = try await list().filter { $0.kind == kind && $0.url.lastPathComponent != destination.lastPathComponent }
        for item in older.dropFirst(max(1, keep) - 1) {
            try fm.removeItem(at: item.url)
        }
        return try await list()
    }
}
