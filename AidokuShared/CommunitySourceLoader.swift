import Foundation
import Darwin
import AidokuMacRunner
import ZIPFoundation

nonisolated struct LoadedCommunitySource: Sendable {
    let source: AidokuMacRunner.Source
    let session: CommunitySourceSession
}

nonisolated struct InstalledCommunitySource: Identifiable, Sendable {
    let id: String
    let name: String
    let version: Int
    let languages: [String]
    let iconURL: URL
}

enum CommunitySourceLoader {
    private struct StagedSource {
        let folder: URL
        let version: Int
    }

    private enum UpdateError: LocalizedError {
        case notInstalled
        case notNewer
        case versionMismatch

        var errorDescription: String? {
            switch self {
            case .notInstalled: "图源已不在已安装列表中。"
            case .notNewer: "已安装的是相同或更新的版本。"
            case .versionMismatch: "插件包的版本与社区索引不一致，请刷新图源列表。"
            }
        }
    }

    static let catalogURL = URL(string: "https://aidoku-community.github.io")!
        .appendingPathComponent("sources")
        .appendingPathComponent("index.min.json")

    static func isInstalled(_ sourceID: String) -> Bool {
#if os(macOS) && DEBUG
        if CommunityShelfFixture.isActive { return CommunityShelfFixture.Source(rawValue: sourceID) != nil }
#endif
        guard let folder = try? installedFolder(for: sourceID) else {
            return false
        }
        return FileManager.default.fileExists(
            atPath: folder.appendingPathComponent("main.wasm").path
        )
    }

    static func installedSources() throws -> [InstalledCommunitySource] {
#if os(macOS) && DEBUG
        if CommunityShelfFixture.isActive { return CommunityShelfAcceptance.sources }
#endif
        let manager = FileManager.default
        let root = try installedSourcesRoot()
        guard manager.fileExists(atPath: root.path) else { return [] }

        let keys: Set<URLResourceKey> = [.isDirectoryKey, .isSymbolicLinkKey]
        let folders = try manager.contentsOfDirectory(
            at: root,
            includingPropertiesForKeys: Array(keys),
            options: [.skipsHiddenFiles]
        )
        let decoder = JSONDecoder()

        return folders.compactMap { folder -> InstalledCommunitySource? in
            guard let values = try? folder.resourceValues(forKeys: keys),
                  values.isDirectory == true,
                  values.isSymbolicLink != true,
                  isInstalled(folder.lastPathComponent) else { return nil }

            let manifest = folder.appendingPathComponent("source.json")
            guard let data = try? Data(contentsOf: manifest),
                  let source = try? decoder.decode(AidokuMacRunner.SourceInfo.self, from: data),
                  source.info.id == folder.lastPathComponent else { return nil }

            return InstalledCommunitySource(
                id: source.info.id,
                name: source.info.name,
                version: source.info.version,
                languages: source.info.languages,
                iconURL: folder.appendingPathComponent("icon.png")
            )
        }
        .sorted { $0.name.localizedStandardCompare($1.name) == .orderedAscending }
    }

    static func openInstalled(_ sourceID: String) async throws -> LoadedCommunitySource {
#if os(macOS) && DEBUG
        if CommunityShelfFixture.isActive { return try CommunityShelfAcceptance.open(sourceID) }
#endif
        let folder = try installedFolder(for: sourceID)
        let session = CommunitySourceSession.forSource(sourceID)
        let source = try await AidokuMacRunner.Source(url: folder, interpreterConfig: session.interpreterConfiguration)
        if source.key == sourceID {
            await session.prepareTokenSession(for: source)
            if sourceID == CommunityZeroLogin.sourceID, source.features.handlesBasicLogin {
                await session.restoreZeroIfNeeded()
            }
            try Task.checkCancellation()
        }
        return LoadedCommunitySource(source: source, session: session)
    }

    static func uninstall(_ sourceID: String) throws {
#if os(macOS) && DEBUG
        if CommunityShelfFixture.isActive { throw CocoaError(.fileWriteNoPermission) }
#endif
        let folder = try installedFolder(for: sourceID)
        let manager = FileManager.default
        if manager.fileExists(atPath: folder.path) {
            try manager.removeItem(at: folder)
        }
        CommunitySourceSession.discard(sourceID)
    }

    static func load(
        downloadPath: String,
        sourceID: String
    ) async throws -> LoadedCommunitySource {
        if isInstalled(sourceID) {
            return try await openInstalled(sourceID)
        }

        let destination = try installedFolder(for: sourceID)
        let staged = try await stageSource(downloadPath: downloadPath, sourceID: sourceID)
        let manager = FileManager.default
        defer { try? manager.removeItem(at: staged.folder) }

        try manager.moveItem(at: staged.folder, to: destination)
        do {
            return try await openInstalled(sourceID)
        } catch {
            try? manager.removeItem(at: destination)
            throw error
        }
    }

    static func update(
        downloadPath: String,
        sourceID: String,
        expectedVersion: Int
    ) async throws {
        let destination = try installedFolder(for: sourceID)
        guard try installedVersion(sourceID, at: destination) < expectedVersion else {
            throw UpdateError.notNewer
        }

        let staged = try await stageSource(downloadPath: downloadPath, sourceID: sourceID)
        // After a successful swap, the staging path contains the old plugin.
        defer { try? FileManager.default.removeItem(at: staged.folder) }
        guard staged.version == expectedVersion else { throw UpdateError.versionMismatch }
        _ = try await AidokuMacRunner.Source(url: staged.folder)
        try Task.checkCancellation()

        // The installed version may have changed while downloading in another window.
        guard try installedVersion(sourceID, at: destination) < staged.version else {
            throw UpdateError.notNewer
        }
        try swapDirectories(staged.folder, destination)
    }

    private static func installedVersion(_ sourceID: String, at folder: URL) throws -> Int {
        guard isInstalled(sourceID) else { throw UpdateError.notInstalled }
        return try sourceInfo(in: folder, matching: sourceID).info.version
    }

    private static func stageSource(downloadPath: String, sourceID: String) async throws -> StagedSource {
#if os(macOS) && DEBUG
        if CommunityShelfFixture.isActive { throw URLError(.notConnectedToInternet) }
#endif
        guard let url = URL(string: downloadPath, relativeTo: catalogURL)?.absoluteURL,
              url.scheme == "https", url.host == catalogURL.host,
              url.path.hasPrefix("/sources/sources/"), url.pathExtension == "aix" else {
            throw URLError(.badURL)
        }

        let (data, response) = try await URLSession.shared.data(from: url)
        guard let http = response as? HTTPURLResponse,
              (200..<300).contains(http.statusCode),
              http.url?.scheme == "https", http.url?.host == catalogURL.host else {
            throw URLError(.badServerResponse)
        }

        let archive = try Archive(data: data, accessMode: .read)
        let manager = FileManager.default
        let staging = try installedSourcesRoot().appendingPathComponent(
            ".\(UUID().uuidString)",
            isDirectory: true
        )
        try manager.createDirectory(at: staging, withIntermediateDirectories: true)

        do {
            let files = ["source.json", "main.wasm", "icon.png", "filters.json", "settings.json"]
            for name in files {
                guard let entry = archive["Payload/\(name)"] else { continue }
                guard entry.type == .file, entry.uncompressedSize <= 10_000_000 else {
                    throw CocoaError(.fileReadCorruptFile)
                }

                let file = staging.appendingPathComponent(name)
                _ = try archive.extract(entry, to: file)
            }

            let info = try sourceInfo(in: staging, matching: sourceID)
            return StagedSource(folder: staging, version: info.info.version)
        } catch {
            try? manager.removeItem(at: staging)
            throw error
        }
    }

    private static func sourceInfo(in folder: URL, matching sourceID: String) throws -> AidokuMacRunner.SourceInfo {
        let manifest = folder.appendingPathComponent("source.json")
        let info = try JSONDecoder().decode(
            AidokuMacRunner.SourceInfo.self,
            from: Data(contentsOf: manifest)
        )
        guard info.info.id == sourceID else { throw CocoaError(.fileReadCorruptFile) }
        return info
    }

    private static func swapDirectories(_ staging: URL, _ destination: URL) throws {
        // Both folders share a parent. The exchange is atomic, with no interval
        // in which the old installed path is missing or partially updated.
        let code: Int32 = staging.withUnsafeFileSystemRepresentation { from in
            destination.withUnsafeFileSystemRepresentation { to in
                guard let from, let to else { return EINVAL }
                guard renamex_np(from, to, UInt32(RENAME_SWAP)) == 0 else { return errno }
                return 0
            }
        }
        guard code == 0 else {
            throw NSError(domain: NSPOSIXErrorDomain, code: Int(code))
        }
    }

    private static func installedFolder(for sourceID: String) throws -> URL {
        let allowed = CharacterSet(
            charactersIn: "abcdefghijklmnopqrstuvwxyz0123456789._-"
        )
        guard !sourceID.isEmpty,
              sourceID != ".", sourceID != "..",
              sourceID.utf8.count <= 128,
              sourceID.unicodeScalars.allSatisfy({ allowed.contains($0) }) else {
            throw URLError(.badURL)
        }

        return try installedSourcesRoot()
            .appendingPathComponent(sourceID, isDirectory: true)
    }

    private static func installedSourcesRoot() throws -> URL {
        try CommunityMacStorage.root().appendingPathComponent("CommunitySources", isDirectory: true)
    }
}
