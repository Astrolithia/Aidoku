import Combine
import CryptoKit
import Foundation

/// Store only a local image, separately from source metadata and backup records.
@MainActor
final class CommunityCoverOverrides: ObservableObject {
    private struct FileVersion: Equatable {
        let modified: Date
        let byteCount: Int
        var revision = UUID()
    }

    @Published private var files: [String: FileVersion] = [:]
    private let folder = try? CommunityMacStorage.root().appendingPathComponent("CommunityCoverOverrides", isDirectory: true)

    init() { reload() }

    func reload() {
        guard let folder else { return }
        let keys: Set<URLResourceKey> = [.isRegularFileKey, .isSymbolicLinkKey, .contentModificationDateKey, .fileSizeKey]
        let urls: [URL]
        do {
            urls = try FileManager.default.contentsOfDirectory(at: folder, includingPropertiesForKeys: Array(keys), options: [.skipsHiddenFiles])
        } catch let error as CocoaError where error.code == .fileNoSuchFile || error.code == .fileReadNoSuchFile {
            if !files.isEmpty { files = [:] }
            return
        } catch { return }
        var loaded: [String: FileVersion] = [:]
        for url in urls where url.pathExtension == "cover" {
            let key = url.deletingPathExtension().lastPathComponent
            guard key.utf8.count == 64, key.utf8.allSatisfy({ (48...57).contains($0) || (97...102).contains($0) }),
                  var current = Self.fileVersion(at: url) else { continue }
            if let previous = files[key], previous.modified == current.modified, previous.byteCount == current.byteCount {
                current.revision = previous.revision
            }
            loaded[key] = current
        }
        if loaded != files { files = loaded }
    }

    /// The thumbnail cache tolerates unreadable files. A backup must distinguish them from
    /// missing covers, including covers for works returning to the library during an import.
    /// A non-nil additions list requests a pre-write check of the resulting export budget.
    func backupFiles(
        for works: Set<CommunityMacBackup.Work>, adding additions: [CommunityMacBackup.Cover]? = nil
    ) throws -> [CommunityMacBackup.Work: URL] {
        typealias Backup = CommunityMacBackup
        guard !works.isEmpty else { return [:] }
        guard let folder else { throw Backup.Failure.invalidCover }
        let manager = FileManager.default
        let urls: [URL]
        do {
            let attributes = try manager.attributesOfItem(atPath: folder.path)
            guard attributes[.type] as? FileAttributeType == .typeDirectory else { throw Backup.Failure.invalidCover }
            urls = try manager.contentsOfDirectory(at: folder, includingPropertiesForKeys: [
                .isRegularFileKey, .isSymbolicLinkKey, .contentModificationDateKey, .fileSizeKey
            ])
        } catch let error as CocoaError where error.code == .fileNoSuchFile || error.code == .fileReadNoSuchFile {
            urls = []
        } catch { throw Backup.Failure.invalidCover }

        var local: [CommunityMacBackup.Work: URL] = [:]
        var count = 0
        var remaining = Backup.maxCoverBytes
        func include(_ size: Int) throws {
            guard count < Backup.maxCovers, size <= remaining else {
                throw additions == nil ? Backup.Failure.tooLarge : Backup.Failure.coverLimit
            }
            count += 1
            remaining -= size
        }
        if !urls.isEmpty {
            var byKey: [String: CommunityMacBackup.Work] = [:]
            for work in works {
                guard let key = Self.key(for: work) else { throw Backup.Failure.invalidCover }
                byKey[key] = work
            }
            for url in urls where url.pathExtension == "cover" {
                guard let work = byKey[url.deletingPathExtension().lastPathComponent] else { continue }
                guard let version = Self.fileVersion(at: url) else { throw Backup.Failure.invalidCover }
                try include(version.byteCount)
                // During a trial export also detect replacement at the same path. The reader
                // already strips query items when opening managed cover files.
                if additions != nil {
                    let stamp = "\(version.byteCount)-\(version.modified.timeIntervalSinceReferenceDate)"
                    local[work] = url.appending(queryItems: [.init(name: "snapshot", value: stamp)])
                } else { local[work] = url }
            }
        }
        if let additions {
            // Validated backups have at most one cover per work. Local edits since preview win.
            for cover in additions where works.contains(cover.work) && local[cover.work] == nil {
                try include(cover.bytes.count)
            }
        }
        return local
    }

    func customURL(for work: CommunityLibraryEntry.ID) -> URL? {
        guard let key = Self.key(for: work), let version = files[key], let folder else { return nil }
        let file = Self.fileURL(key, in: folder)
        return file.appending(queryItems: [.init(name: "revision", value: version.revision.uuidString)])
    }

    func replace(_ work: CommunityLibraryEntry.ID, with image: CommunityCoverAsset) throws {
        guard let key = Self.key(for: work), let folder else { throw CommunityCoverAsset.Failure.invalidWork }
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        let file = Self.fileURL(key, in: folder)
        try image.data.write(to: file, options: .atomic)
        files[key] = Self.fileVersion(at: file) ?? .init(modified: .now, byteCount: image.data.count)
    }

    func restore(_ work: CommunityLibraryEntry.ID) throws {
        guard let key = Self.key(for: work), let folder else { throw CommunityCoverAsset.Failure.invalidWork }
        do { try FileManager.default.removeItem(at: Self.fileURL(key, in: folder)) }
        catch let error as CocoaError where error.code == .fileNoSuchFile || error.code == .fileReadNoSuchFile { }
        files.removeValue(forKey: key)
    }

    func hasCoverFile(for work: CommunityLibraryEntry.ID) -> Bool {
        guard let key = Self.key(for: work), let folder else { return true }
        if files[key] != nil { return true }
        do {
            _ = try FileManager.default.attributesOfItem(atPath: Self.fileURL(key, in: folder).path)
            return true
        } catch let error as CocoaError where error.code == .fileNoSuchFile || error.code == .fileReadNoSuchFile {
            return false
        } catch { return true }
    }

    func restoreMissingCover(_ cover: CommunityMacBackup.Cover) throws -> Bool {
        guard let key = Self.key(for: cover.work), let folder else { throw CommunityCoverAsset.Failure.invalidWork }
        guard !hasCoverFile(for: cover.work) else { return false }
        let files = FileManager.default
        try files.createDirectory(at: folder, withIntermediateDirectories: true)
        let file = Self.fileURL(key, in: folder)
        let staged = folder.appendingPathComponent(".restore-\(UUID().uuidString)")
        // Publish the already validated bytes atomically, but do not replace even an out-of-process edit.
        defer { try? files.removeItem(at: staged) }
        try cover.bytes.write(to: staged, options: .atomic)
        do { try files.linkItem(at: staged, to: file) }
        catch let error as CocoaError where error.code == .fileWriteFileExists { return false }
        self.files[key] = Self.fileVersion(at: file) ?? .init(modified: .now, byteCount: cover.bytes.count)
        return true
    }

    private static func fileURL(_ key: String, in folder: URL) -> URL {
        folder.appendingPathComponent(key).appendingPathExtension("cover")
    }

    private static func fileVersion(at url: URL) -> FileVersion? {
        guard let info = try? url.resourceValues(forKeys: [.isRegularFileKey, .isSymbolicLinkKey, .contentModificationDateKey, .fileSizeKey]),
              info.isRegularFile == true, info.isSymbolicLink == false, let modified = info.contentModificationDate,
              let byteCount = info.fileSize, (1...CommunityCoverAsset.maxBytes).contains(byteCount) else { return nil }
        return .init(modified: modified, byteCount: byteCount)
    }

    private static func key(for work: CommunityLibraryEntry.ID) -> String? {
        guard !work.sourceID.isEmpty, !work.mangaKey.isEmpty else { return nil }
        let value = "\(work.sourceID.utf8.count):\(work.sourceID)\(work.mangaKey)"
        return SHA256.hash(data: Data(value.utf8)).map { String(format: "%02x", $0) }.joined()
    }
}
