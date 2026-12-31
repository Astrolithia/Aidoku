import Foundation
import Darwin
import AidokuMacRunner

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
    var defaultAdultRating: CommunitySourceAdultRating = .safe
    var allowsCommunityUpdates = true
    var customReceipt: CommunityCustomIndex.Receipt? = nil
    var isMihon = false

    var localRemovalMessage: String {
        "将从本机浏览页移除「\(name)」。保留收藏、历史、进度和下载，不卸载服务器扩展。可在「已装图源」中恢复。"
    }
}

extension CommunitySourceCatalog.Entry {
    nonisolated var defaultAdultRating: CommunitySourceAdultRating {
        CommunitySourceAdultRating(rawCode: rawContentRating)
    }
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
        if MihonSourceStore.isMihonSourceID(sourceID) {
            return MihonSourceStore.isInstalled(sourceID)
        }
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
        let mihonInstalled = (try? MihonSourceStore.installedSources()) ?? []
        let manager = FileManager.default
        let root = try installedSourcesRoot()
        guard manager.fileExists(atPath: root.path) else {
            return mihonInstalled.sorted { $0.name.localizedStandardCompare($1.name) == .orderedAscending }
        }

        let keys: Set<URLResourceKey> = [.isDirectoryKey, .isSymbolicLinkKey]
        let folders = try manager.contentsOfDirectory(
            at: root,
            includingPropertiesForKeys: Array(keys),
            options: [.skipsHiddenFiles]
        )


        let aixInstalled = folders.compactMap { folder -> InstalledCommunitySource? in
            guard let values = try? folder.resourceValues(forKeys: keys),
                  values.isDirectory == true,
                  values.isSymbolicLink != true,
                  !MihonSourceStore.isMihonSourceID(folder.lastPathComponent),
                  isInstalled(folder.lastPathComponent) else { return nil }

            let manifest = folder.appendingPathComponent("source.json")
            guard let data = try? Data(contentsOf: manifest),
                  let source = try? CommunitySourceManifest(data),
                  source.info.id == folder.lastPathComponent else { return nil }

            let custom = manager.fileExists(atPath: folder.appendingPathComponent(manualMarker).path)
            return InstalledCommunitySource(
                id: source.info.id,
                name: source.info.name,
                version: source.info.version,
                languages: source.info.languages,
                iconURL: folder.appendingPathComponent("icon.png"),
                defaultAdultRating: Self.adultRating(from: source.info.contentRating),
                allowsCommunityUpdates: !custom,
                customReceipt: custom ? receipt(in: folder, manifest: source) : nil
            )
        }
        return (aixInstalled + mihonInstalled)
            .sorted { $0.name.localizedStandardCompare($1.name) == .orderedAscending }
    }

    nonisolated static func adultRating(from rating: AidokuMacRunner.SourceContentRating?) -> CommunitySourceAdultRating {
        switch rating {
        case .primarilyNsfw: .adultOnly
        case .containsNsfw: .partial
        case .safe, .none: .safe
        @unknown default: .safe
        }
    }

    /// Physical installation remains visible to backups, WebDAV and the management UI.
    static func isAvailable(_ id: String) -> Bool {
        CommunitySourcePolicy.isEnabled(id) && isInstalled(id)
    }

    struct GlobalSearchPlan {
        let sources: [InstalledCommunitySource]
        let emptyTitle: String
        let emptyMessage: String

        init() throws {
            let installed = try CommunitySourceLoader.installedSources()
            let policy = CommunitySourcePolicy()
            let scope = CommunitySearchScope()
            sources = scope.sources(from: installed, policy: policy, ratingKeyPath: \.defaultAdultRating)
            if installed.allSatisfy({ policy.disabled.contains($0.id) }) {
                emptyTitle = "暂无已启用的图源"
                emptyMessage = "请先在「浏览」安装或启用图源，再进行跨图源搜索。"
            } else if scope.pinnedOnly && !installed.contains(where: { policy.pinned.contains($0.id) && !policy.disabled.contains($0.id) }) {
                emptyTitle = "暂无已启用的置顶图源"
                emptyMessage = "请在「浏览」置顶图源，或在「搜索范围」关闭「仅搜索置顶图源」。"
            } else {
                emptyTitle = "没有符合条件的图源"
                emptyMessage = "请在「搜索范围」检查内容分级和勾选的图源。"
            }
        }
    }

    static func enabledSources() throws -> [InstalledCommunitySource] {
        CommunitySourcePolicy().ordered(try installedSources(), enabledOnly: true)
    }

    static func openInstalled(_ sourceID: String) async throws -> LoadedCommunitySource {
        try CommunitySourcePolicy.requireEnabled(sourceID)
#if os(macOS) && DEBUG
        if CommunityShelfFixture.isActive { return try CommunityShelfAcceptance.open(sourceID) }
#endif
        if MihonSourceStore.isMihonSourceID(sourceID) {
            let loaded = try await MihonSourceStore.openInstalled(sourceID)
            try Task.checkCancellation()
            try CommunitySourcePolicy.requireEnabled(sourceID)
            return loaded
        }
        let folder = try installedFolder(for: sourceID)
        let manifest = try sourceInfo(in: folder, matching: sourceID)
        if manifest.legacy {
            let source = try await openLegacy(folder, manifest: manifest)
            try Task.checkCancellation()
            try CommunitySourcePolicy.requireEnabled(sourceID)
            return LoadedCommunitySource(source: source, session: .legacyOffline())
        }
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
        if MihonSourceStore.isMihonSourceID(sourceID) {
            try MihonSourceStore.removeCached(sourceID)
            CommunitySourceSession.discard(sourceID)
            CommunitySourcePolicy.apply(.uninstall, to: sourceID)
            notifySourcesChanged(sourceID, fromSync: fromSync)
            return
        }
        let folder = try installedFolder(for: sourceID)
        let manager = FileManager.default
        if manager.fileExists(atPath: folder.path) {
            try manager.removeItem(at: folder)
        }
        CommunitySourceSession.discard(sourceID)
        CommunitySourcePolicy.apply(.uninstall, to: sourceID)
        notifySourcesChanged(sourceID, fromSync: fromSync)
    }

    private static func receipt(in folder: URL, manifest: CommunitySourceManifest) -> CommunityCustomIndex.Receipt? {
        let file = folder.appendingPathComponent(manualMarker)
        guard let info = try? file.resourceValues(forKeys: [.isRegularFileKey, .isSymbolicLinkKey, .fileSizeKey]),
              info.isRegularFile == true, info.isSymbolicLink == false, let size = info.fileSize, (1...2048).contains(size),
              let data = try? Data(contentsOf: file),
              let value = try? JSONDecoder().decode(CommunityCustomIndex.Receipt.self, from: data),
              value.id == manifest.info.id, value.version == manifest.info.version, value.legacy == manifest.legacy else { return nil }
        return value
    }

    /// A local file can only install. An index update must match the exact installation the user reviewed.
    static func installLocal(_ package: CommunityLocalSourcePackage, replacing previous: CommunityCustomIndex.Receipt? = nil,
                             in defaults: UserDefaults = .standard) async throws {
#if os(macOS) && DEBUG
        if CommunityShelfFixture.isActive { throw CocoaError(.fileWriteNoPermission) }
#endif
        let manager = FileManager.default
        let destination = try installedFolder(for: package.id)
        func checkDestination() throws {
            try Task.checkCancellation()
            if let index = package.indexURL, !CommunityCustomIndex.saved(in: defaults).contains(index) {
                throw CommunityCustomIndex.Failure.removed
            }
            guard let previous else {
                guard !manager.fileExists(atPath: destination.path) else { throw CommunityLocalSourcePackage.Failure.conflict }
                return
            }
            try CommunitySourcePolicy.requireEnabled(package.id, in: defaults)
            guard let index = package.indexURL, previous.permits(index: index, id: package.id, version: package.version),
                  previous.legacy == package.legacy,
                  let info = try? destination.resourceValues(forKeys: [.isDirectoryKey, .isSymbolicLinkKey]),
                  info.isDirectory == true, info.isSymbolicLink == false, isInstalled(package.id),
                  let manifest = try? sourceInfo(in: destination, matching: package.id),
                  receipt(in: destination, manifest: manifest) == previous else { throw CommunityCustomIndex.Failure.changed }
        }
        try checkDestination()
        let staging = try installedSourcesRoot().appendingPathComponent(".\(UUID().uuidString)", isDirectory: true)
        try manager.createDirectory(at: staging, withIntermediateDirectories: true)
        defer { try? manager.removeItem(at: staging) }
        try package.write(to: staging)
        if let index = package.indexURL {
            let receipt = CommunityCustomIndex.Receipt(index: index, package: package)
            try JSONEncoder().encode(receipt).write(to: staging.appendingPathComponent(manualMarker), options: .withoutOverwriting)
        }
        do {
            let source = try await validateStaged(staging)
            guard source.key == package.id, source.version == package.version else { throw CommunityLocalSourcePackage.Failure.invalid }
        } catch is CancellationError { throw CancellationError() }
        catch { throw package.legacy ? CommunityLocalSourcePackage.Failure.legacy : CommunityLocalSourcePackage.Failure.incompatible }
        try checkDestination()
        if previous != nil { try swapDirectories(staging, destination) }
        else { try manager.moveItem(at: staging, to: destination) }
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

        _ = try await validateStaged(staged.folder)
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
        _ = try await validateStaged(staged.folder)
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

        let package = try CommunityLocalSourcePackage.inspect(data)
        guard package.id == sourceID else { throw CocoaError(.fileReadCorruptFile) }
        let manager = FileManager.default
        let staging = try installedSourcesRoot().appendingPathComponent(
            ".\(UUID().uuidString)",
            isDirectory: true
        )
        try manager.createDirectory(at: staging, withIntermediateDirectories: true)

        do {
            try package.write(to: staging)
            return StagedSource(folder: staging, version: package.version)
        } catch {
            try? manager.removeItem(at: staging)
            throw error
        }
    }

    private static func validateStaged(_ folder: URL) async throws -> AidokuMacRunner.Source {
        let manifest = try CommunitySourceManifest(Data(contentsOf: folder.appendingPathComponent("source.json")))
        if !manifest.legacy {
            let config = AidokuMacRunner.InterpreterConfiguration(printHandler: { _ in }, requestHandler: { _ in
                throw URLError(.notConnectedToInternet)
            })
            return try await AidokuMacRunner.Source(url: folder, interpreterConfig: config)
        }
        return try await openLegacy(folder, manifest: manifest)
    }

    @concurrent private static func openLegacy(_ folder: URL, manifest: CommunitySourceManifest) async throws -> AidokuMacRunner.Source {
        try Task.checkCancellation()
        do {
            let module = try CommunityLegacyModule(Data(contentsOf: folder.appendingPathComponent("main.wasm")))
            let info = manifest.info
            let runner = try CommunityLegacyRunner(module, listingNames: manifest.legacyListings)
            return AidokuMacRunner.Source(url: folder, key: info.id, name: info.name, version: info.version,
                                         languages: info.languages, contentRating: info.contentRating ?? .safe,
                                         imageUrl: folder.appendingPathComponent("icon.png"),
                                         staticListings: runner.listings, runner: runner)
        } catch { throw CommunityLocalSourcePackage.Failure.legacy }
    }

    private static func sourceInfo(in folder: URL, matching sourceID: String) throws -> CommunitySourceManifest {
        let manifest = folder.appendingPathComponent("source.json")
        let info = try CommunitySourceManifest(Data(contentsOf: manifest))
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
