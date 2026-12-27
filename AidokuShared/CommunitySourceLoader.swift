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
    var allowsCommunityUpdates = true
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

    static let sourcesChanged = Notification.Name("CommunitySourceLoader.sourcesChanged")
    static let fromSyncUserInfoKey = "fromSync"
    static let sourceIDUserInfoKey = "sourceID"

    static let catalogURL = URL(string: "https://aidoku-community.github.io")!
        .appendingPathComponent("sources")
        .appendingPathComponent("index.min.json")

    static func fetchCatalog(session: URLSession = .shared) async throws -> CommunitySourceCatalog {
#if os(macOS) && DEBUG
        if CommunityShelfFixture.isActive { throw URLError(.notConnectedToInternet) }
#endif
        let request = URLRequest(
            url: catalogURL,
            cachePolicy: .reloadIgnoringLocalCacheData
        )
        let (data, response) = try await session.data(for: request)
        guard let http = response as? HTTPURLResponse,
              (200..<300).contains(http.statusCode),
              http.url?.scheme == "https", http.url?.host == catalogURL.host else {
            throw URLError(.badServerResponse)
        }
        return try JSONDecoder().decode(CommunitySourceCatalog.self, from: data)
    }

    private static func notifySourcesChanged(_ sourceID: String, fromSync: Bool = false) {
        NotificationCenter.default.post(
            name: sourcesChanged,
            object: nil,
            userInfo: [
                sourceIDUserInfoKey: sourceID,
                fromSyncUserInfoKey: fromSync
            ]
        )
    }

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
                iconURL: folder.appendingPathComponent("icon.png"),
                allowsCommunityUpdates: !manager.fileExists(atPath: folder.appendingPathComponent(manualMarker).path)
            )
        }
        .sorted { $0.name.localizedStandardCompare($1.name) == .orderedAscending }
    }

    /// Physical installation remains visible to backups, WebDAV and the management UI.
    static func isAvailable(_ id: String) -> Bool {
        CommunitySourcePolicy.isEnabled(id) && isInstalled(id)
    }

    static func enabledSources() throws -> [InstalledCommunitySource] {
        CommunitySourcePolicy().ordered(try installedSources(), enabledOnly: true)
    }

    static func openInstalled(_ sourceID: String) async throws -> LoadedCommunitySource {
        try CommunitySourcePolicy.requireEnabled(sourceID)
#if os(macOS) && DEBUG
        if CommunityShelfFixture.isActive { return try CommunityShelfAcceptance.open(sourceID) }
#endif
        let folder = try installedFolder(for: sourceID)
        let session = CommunitySourceSession.forSource(sourceID)
        let source = try await AidokuMacRunner.Source(url: folder, interpreterConfig: session.interpreterConfiguration)
        guard source.key == sourceID else { throw CocoaError(.fileReadCorruptFile) }
        try CommunitySourcePolicy.requireEnabled(sourceID)
        await session.prepareTokenSession(for: source)
        if sourceID == CommunityZeroLogin.sourceID, source.features.handlesBasicLogin {
            await session.restoreZeroIfNeeded()
        }
        try Task.checkCancellation()
        try CommunitySourcePolicy.requireEnabled(sourceID)
        return LoadedCommunitySource(source: source, session: session)
    }

    static func uninstall(_ sourceID: String, fromSync: Bool = false) throws {
#if os(macOS) && DEBUG
        if CommunityShelfFixture.isActive { throw CocoaError(.fileWriteNoPermission) }
#endif
        let folder = try installedFolder(for: sourceID)
        let manager = FileManager.default
        if manager.fileExists(atPath: folder.path) {
            try manager.removeItem(at: folder)
        }
        CommunitySourceSession.discard(sourceID)
        CommunitySourcePolicy.apply(.uninstall, to: sourceID)
        notifySourcesChanged(sourceID, fromSync: fromSync)
    }

    /// Local files are explicit new installs only. Never replace an existing plugin or session.
    static func installLocal(_ package: CommunityLocalSourcePackage, customIndex: Bool = false) async throws {
#if os(macOS) && DEBUG
        if CommunityShelfFixture.isActive { throw CocoaError(.fileWriteNoPermission) }
#endif
        let manager = FileManager.default
        let destination = try installedFolder(for: package.id)
        func checkDestination() throws {
            try Task.checkCancellation()
            guard !manager.fileExists(atPath: destination.path) else { throw CommunityLocalSourcePackage.Failure.conflict }
        }
        try checkDestination()
        let staging = try installedSourcesRoot().appendingPathComponent(".\(UUID().uuidString)", isDirectory: true)
        try manager.createDirectory(at: staging, withIntermediateDirectories: true)
        defer { try? manager.removeItem(at: staging) }
        try package.write(to: staging)
        if customIndex { try Data().write(to: staging.appendingPathComponent(manualMarker)) }
        do {
            let source = try await AidokuMacRunner.Source(url: staging, interpreterConfig: .init(requestHandler: { _ in
                throw URLError(.notConnectedToInternet)
            }))
            guard source.key == package.id, source.version == package.version else { throw CommunityLocalSourcePackage.Failure.invalid }
        } catch is CancellationError { throw CancellationError() }
        catch { throw CommunityLocalSourcePackage.Failure.incompatible }
        try checkDestination()
        try manager.moveItem(at: staging, to: destination)
        notifySourcesChanged(package.id)
    }

    @discardableResult
    static func installIfNeeded(
        downloadPath: String,
        sourceID: String,
        fromSync: Bool = false
    ) async throws -> Bool {
        if isInstalled(sourceID) {
            return false
        }

        let destination = try installedFolder(for: sourceID)
        let staged = try await stageSource(downloadPath: downloadPath, sourceID: sourceID)
        let manager = FileManager.default
        defer { try? manager.removeItem(at: staged.folder) }

        _ = try await AidokuMacRunner.Source(url: staged.folder)
        try Task.checkCancellation()

        // Another window or manual action may have installed the same source while downloading.
        if isInstalled(sourceID) {
            return false
        }
        try manager.moveItem(at: staged.folder, to: destination)
        notifySourcesChanged(sourceID, fromSync: fromSync)
        return true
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
            let loaded = try await openInstalled(sourceID)
            notifySourcesChanged(sourceID, fromSync: false)
            return loaded
        } catch {
            try? manager.removeItem(at: destination)
            throw error
        }
    }

    static func update(
        downloadPath: String,
        sourceID: String,
        expectedVersion: Int,
        session: URLSession = .shared
    ) async throws {
        let destination = try installedFolder(for: sourceID)
        try CommunitySourcePolicy.requireEnabled(sourceID)
        guard try installedVersion(sourceID, at: destination) < expectedVersion else {
            throw UpdateError.notNewer
        }

        let staged = try await stageSource(downloadPath: downloadPath, sourceID: sourceID, session: session)
        // After a successful swap, the staging path contains the old plugin.
        defer { try? FileManager.default.removeItem(at: staged.folder) }
        try CommunitySourcePolicy.requireEnabled(sourceID)
        guard staged.version == expectedVersion else { throw UpdateError.versionMismatch }
        _ = try await AidokuMacRunner.Source(url: staged.folder)
        try Task.checkCancellation()

        // The installed version may have changed while downloading in another window.
        guard try installedVersion(sourceID, at: destination) < staged.version else {
            throw UpdateError.notNewer
        }
        try CommunitySourcePolicy.requireEnabled(sourceID)
        try swapDirectories(staged.folder, destination)
        notifySourcesChanged(sourceID, fromSync: false)
    }

    private static let manualMarker = ".custom-index"

    private static func installedVersion(_ sourceID: String, at folder: URL) throws -> Int {
        guard !FileManager.default.fileExists(atPath: folder.appendingPathComponent(manualMarker).path) else {
            throw CommunityLocalSourcePackage.Failure.conflict
        }
        guard isInstalled(sourceID) else { throw UpdateError.notInstalled }
        return try sourceInfo(in: folder, matching: sourceID).info.version
    }

    private static func stageSource(downloadPath: String, sourceID: String, session: URLSession = .shared) async throws -> StagedSource {
#if os(macOS) && DEBUG
        if CommunityShelfFixture.isActive { throw URLError(.notConnectedToInternet) }
#endif
        guard let url = URL(string: downloadPath, relativeTo: catalogURL)?.absoluteURL,
              url.scheme == "https", url.host == catalogURL.host,
              url.path.hasPrefix("/sources/sources/"), url.pathExtension == "aix" else {
            throw URLError(.badURL)
        }

        let (data, response) = try await session.data(from: url)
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

    nonisolated static func validSourceID(_ sourceID: String) -> Bool {
        let allowed = CharacterSet(
            charactersIn: "abcdefghijklmnopqrstuvwxyz0123456789._-"
        )
        return !sourceID.isEmpty && sourceID != "." && sourceID != ".." && sourceID.utf8.count <= 128
            && sourceID.unicodeScalars.allSatisfy { allowed.contains($0) }
    }

    private static func installedFolder(for sourceID: String) throws -> URL {
        guard validSourceID(sourceID) else { throw URLError(.badURL) }

        return try installedSourcesRoot()
            .appendingPathComponent(sourceID, isDirectory: true)
    }

    private static func installedSourcesRoot() throws -> URL {
        try CommunityMacStorage.root().appendingPathComponent("CommunitySources", isDirectory: true)
    }
}
