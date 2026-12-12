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
