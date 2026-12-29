import AidokuMacRunner
import CoreGraphics
import Foundation
import ImageIO
import UniformTypeIdentifiers

nonisolated struct MihonCachedSourceManifest: Codable, Equatable, Sendable {
    let shioriID: String
    let rawSourceID: String
    let name: String
    let displayName: String
    let lang: String
    let version: Int
    let isNsfw: Bool
    let supportsLatest: Bool
    let isConfigurable: Bool
    let baseUrl: String?
    let pkgName: String?
}

nonisolated enum MihonSourceStore {
    enum SyncLanguageScope: String, CaseIterable, Identifiable, Sendable {
        case all
        case common // zh*, ja*, en*, all/multi

        var id: String { rawValue }

        var title: String {
            switch self {
            case .all: "同步全部语言"
            case .common: "仅中 / 日 / 英"
            }
        }

        func includes(rawLang: String) -> Bool {
            switch self {
            case .all:
                return true
            case .common:
                let lower = rawLang.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
                return lower.isEmpty
                    || lower == "all"
                    || lower == "multi"
                    || lower == "other"
                    || lower == "zh" || lower.hasPrefix("zh-") || lower.hasPrefix("zh_")
                    || lower == "ja" || lower.hasPrefix("ja-") || lower.hasPrefix("ja_")
                    || lower == "en" || lower.hasPrefix("en-") || lower.hasPrefix("en_")
            }
        }
    }

    static let syncLanguageScopeDefaultsKey = "mihon.sync.languageScope"
    private static let excludedRawSourceIDsDefaultsKey = "mihon.sync.excludedRawSourceIDs"

    static func currentSyncLanguageScope(defaults: UserDefaults = .standard) -> SyncLanguageScope {
        guard let raw = defaults.string(forKey: syncLanguageScopeDefaultsKey),
              let scope = SyncLanguageScope(rawValue: raw) else {
            return .all
        }
        return scope
    }

    static func setSyncLanguageScope(_ scope: SyncLanguageScope, defaults: UserDefaults = .standard) {
        defaults.set(scope.rawValue, forKey: syncLanguageScopeDefaultsKey)
    }

    static func excludedRawSourceIDs(defaults: UserDefaults = .standard) -> Set<String> {
        Set(defaults.stringArray(forKey: excludedRawSourceIDsDefaultsKey) ?? [])
    }

    static func clearExcludedRawSourceIDs(defaults: UserDefaults = .standard) {
        defaults.removeObject(forKey: excludedRawSourceIDsDefaultsKey)
    }

    private static func addExcludedRawSourceID(_ rawID: String, defaults: UserDefaults = .standard) {
        var current = excludedRawSourceIDs(defaults: defaults)
        current.insert(rawID)
        defaults.set(Array(current).sorted(), forKey: excludedRawSourceIDsDefaultsKey)
    }

    static func isMihonSourceID(_ sourceID: String) -> Bool {
        guard sourceID.hasPrefix(MihonRuntimeConfig.sourcePrefix) else { return false }
        let raw = String(sourceID.dropFirst(MihonRuntimeConfig.sourcePrefix.count))
        return MihonExtensionClient.isValidRawSourceID(raw)
    }

    static func rawSourceID(from shioriID: String) -> String? {
        guard isMihonSourceID(shioriID) else { return nil }
        return String(shioriID.dropFirst(MihonRuntimeConfig.sourcePrefix.count))
    }

    static func rootDirectory(overrideRoot: URL? = nil) throws -> URL {
        if let overrideRoot { return overrideRoot }
        return try CommunityMacStorage.root().appendingPathComponent("MihonSources", isDirectory: true)
    }

    static func isInstalled(_ sourceID: String, overrideRoot: URL? = nil) -> Bool {
        guard isMihonSourceID(sourceID),
              let root = try? rootDirectory(overrideRoot: overrideRoot) else {
            return false
        }
        let folder = root.appendingPathComponent(sourceID, isDirectory: true)
        return FileManager.default.fileExists(atPath: folder.appendingPathComponent("mihon-source.json").path)
    }

    static func installedManifests(overrideRoot: URL? = nil) throws -> [MihonCachedSourceManifest] {
        let manager = FileManager.default
        let root = try rootDirectory(overrideRoot: overrideRoot)
        guard manager.fileExists(atPath: root.path) else { return [] }
        let keys: Set<URLResourceKey> = [.isDirectoryKey, .isSymbolicLinkKey]
        let folders = try manager.contentsOfDirectory(
            at: root,
            includingPropertiesForKeys: Array(keys),
            options: [.skipsHiddenFiles]
        )
        let decoder = JSONDecoder()
        return folders.compactMap { folder -> MihonCachedSourceManifest? in
            guard let values = try? folder.resourceValues(forKeys: keys),
                  values.isDirectory == true,
                  values.isSymbolicLink != true,
                  isMihonSourceID(folder.lastPathComponent) else {
                return nil
            }
            let file = folder.appendingPathComponent("mihon-source.json")
            guard let data = try? Data(contentsOf: file),
                  let manifest = try? decoder.decode(MihonCachedSourceManifest.self, from: data),
                  manifest.shioriID == folder.lastPathComponent,
                  MihonExtensionClient.isValidRawSourceID(manifest.rawSourceID) else {
                return nil
            }
            return manifest
        }
    }

    static func installedSources(overrideRoot: URL? = nil) throws -> [InstalledCommunitySource] {
        let root = try rootDirectory(overrideRoot: overrideRoot)
        return try installedManifests(overrideRoot: overrideRoot).map { manifest in
            let folder = root.appendingPathComponent(manifest.shioriID, isDirectory: true)
            let lang = normalizeLanguageCode(manifest.lang)
            return InstalledCommunitySource(
                id: manifest.shioriID,
                name: manifest.name,
                version: max(1, manifest.version),
                languages: lang.isEmpty ? ["multi"] : [lang],
                iconURL: folder.appendingPathComponent("icon.png"),
                defaultAdultRating: manifest.isNsfw ? .adultOnly : .safe,
                allowsCommunityUpdates: false,
                customReceipt: nil,
                isMihon: true
            )
        }
    }

    /// Synchronizes the runtime's installed `HttpSource` list into local Shiori cache folders,
    /// downloading source icons and pruning uninstalled Mihon sources so `Browse` stays accurate.
    @discardableResult
    static func syncInstalledSources(
        using client: MihonExtensionClient,
        extensions: [MihonExtensionClient.ExtensionItem]? = nil,
        overrideRoot: URL? = nil,
        languageScope: SyncLanguageScope? = nil,
        resetExclusions: Bool = false
    ) async throws -> [MihonCachedSourceManifest] {
        if resetExclusions && overrideRoot == nil {
            clearExcludedRawSourceIDs()
        }
        let activeScope = languageScope ?? (overrideRoot == nil ? currentSyncLanguageScope() : .all)
        let excludedIDs = overrideRoot == nil ? excludedRawSourceIDs() : []
        let liveSources = try await client.listSources()
        let extList: [MihonExtensionClient.ExtensionItem]
        if let extensions {
            extList = extensions
        } else {
            extList = (try? await client.listExtensions()) ?? []
        }

        let installedExts = extList.filter(\.installed)
        let manager = FileManager.default
        let root = try rootDirectory(overrideRoot: overrideRoot)
        try manager.createDirectory(at: root, withIntermediateDirectories: true)

        var synced: [MihonCachedSourceManifest] = []
        var liveIDs: Set<String> = []
        let encoder = JSONEncoder()

        for src in liveSources {
            try Task.checkCancellation()
            guard !excludedIDs.contains(src.id), activeScope.includes(rawLang: src.lang) else {
                continue
            }
            let shioriID = src.shioriSourceID
            guard isMihonSourceID(shioriID) else { continue }
            liveIDs.insert(shioriID)

            let matchedExt = matchExtension(for: src, in: installedExts)
            let manifest = MihonCachedSourceManifest(
                shioriID: shioriID,
                rawSourceID: src.id,
                name: src.name,
                displayName: src.displayName,
                lang: src.lang,
                version: max(1, matchedExt?.versionCode ?? 1),
                isNsfw: src.isNsfw || (matchedExt?.isNsfw == true),
                supportsLatest: src.supportsLatest,
                isConfigurable: src.isConfigurable,
                baseUrl: src.baseUrl,
                pkgName: matchedExt?.pkgName
            )

            let destFolder = root.appendingPathComponent(shioriID, isDirectory: true)
            let staging = root.appendingPathComponent(".\(UUID().uuidString)", isDirectory: true)
            try manager.createDirectory(at: staging, withIntermediateDirectories: true)
            defer { try? manager.removeItem(at: staging) }

            try encoder.encode(manifest).write(to: staging.appendingPathComponent("mihon-source.json"), options: .atomic)

            let iconTarget = staging.appendingPathComponent("icon.png")
            let existingIcon = destFolder.appendingPathComponent("icon.png")
            if !src.iconUrl.isEmpty,
               let iconBytes = try? await client.fetchIconData(iconPath: src.iconUrl),
               isValidImageData(iconBytes) {
                try iconBytes.write(to: iconTarget, options: .atomic)
            } else if manager.fileExists(atPath: existingIcon.path) {
                try? manager.copyItem(at: existingIcon, to: iconTarget)
            } else if let fallbackPNG = renderFallbackIconPNG() {
                try fallbackPNG.write(to: iconTarget, options: .atomic)
            }

            if manager.fileExists(atPath: destFolder.path) {
                try? manager.removeItem(at: destFolder)
            }
            try manager.moveItem(at: staging, to: destFolder)
            synced.append(manifest)
        }

        // Prune Mihon sources that were uninstalled on the runtime.
        if let existingFolders = try? manager.contentsOfDirectory(at: root, includingPropertiesForKeys: nil, options: [.skipsHiddenFiles]) {
            for folder in existingFolders {
                let id = folder.lastPathComponent
                if isMihonSourceID(id), !liveIDs.contains(id) {
                    try? manager.removeItem(at: folder)
                }
            }
        }

        await MainActor.run {
            NotificationCenter.default.post(
                name: CommunitySourceLoader.sourcesChanged,
                object: nil,
                userInfo: [CommunitySourceLoader.sourceIDUserInfoKey: "mihon.sync"]
            )
        }
        return synced
    }

    private static func matchExtension(
        for source: MihonExtensionClient.SourceItem,
        in extensions: [MihonExtensionClient.ExtensionItem]
    ) -> MihonExtensionClient.ExtensionItem? {
        if !source.iconUrl.isEmpty,
           let byIcon = extensions.first(where: { $0.iconUrl == source.iconUrl || source.iconUrl.contains($0.pkgName) }) {
            return byIcon
        }
        return extensions.first { ext in
            ext.name.localizedCaseInsensitiveContains(source.name)
                && (ext.lang == "all" || ext.lang.lowercased() == source.lang.lowercased())
        }
    }

    static func removeCached(_ sourceID: String, overrideRoot: URL? = nil) throws {
        guard isMihonSourceID(sourceID) else { throw MihonExtensionClient.Failure.invalidSourceID }
        let root = try rootDirectory(overrideRoot: overrideRoot)
        let folder = root.appendingPathComponent(sourceID, isDirectory: true)
        var removedManifest: MihonCachedSourceManifest?
        if let data = try? Data(contentsOf: folder.appendingPathComponent("mihon-source.json")) {
            removedManifest = try? JSONDecoder().decode(MihonCachedSourceManifest.self, from: data)
        }
        if FileManager.default.fileExists(atPath: folder.path) {
            try FileManager.default.removeItem(at: folder)
        }
        guard overrideRoot == nil, let removedManifest else { return }
        addExcludedRawSourceID(removedManifest.rawSourceID)
        if let pkg = removedManifest.pkgName, !pkg.isEmpty {
            let remainingSamePkg = ((try? installedManifests()) ?? []).contains { $0.pkgName == pkg }
            if !remainingSamePkg {
                Task.detached {
                    if let client = try? await resolveActiveClient() {
                        try? await client.uninstallExtension(pkgName: pkg)
                    }
                }
            }
        }
    }

    @MainActor
    static func bootstrapActiveOrigin(store: MihonRuntimeAccountStore = .init()) async {
        if MihonRuntimeActiveOrigin.snapshot() != nil { return }
        if let account = try? await store.load() {
            MihonRuntimeActiveOrigin.update(account: account)
            return
        }
        // Seamless fallback if the user already configured Suwayomi in ReadingServerAccountStore.
        if let fallback = try? await ReadingServerAccountStore(service: .suwayomi).load() {
            MihonRuntimeActiveOrigin.update(account: fallback)
        }
    }

    static func resolveActiveClient(
        accountStore: MihonRuntimeAccountStore = .init(),
        session: URLSession? = nil
    ) async throws -> MihonExtensionClient {
        if let saved = try await accountStore.load() {
            return try MihonExtensionClient(account: saved, session: session)
        }
        if let suwayomiAccount = try? await ReadingServerAccountStore(service: .suwayomi).load() {
            MihonRuntimeActiveOrigin.update(account: suwayomiAccount)
            return try MihonExtensionClient(account: suwayomiAccount, session: session)
        }
        throw MihonExtensionClient.Failure.runtimeUnconfigured
    }

    @MainActor
    static func openInstalled(
        _ sourceID: String,
        overrideRoot: URL? = nil,
        clientOverride: MihonExtensionClient? = nil
    ) async throws -> LoadedCommunitySource {
        guard isMihonSourceID(sourceID) else {
            throw MihonExtensionClient.Failure.invalidSourceID
        }
        let root = try rootDirectory(overrideRoot: overrideRoot)
        let folder = root.appendingPathComponent(sourceID, isDirectory: true)
        let manifestURL = folder.appendingPathComponent("mihon-source.json")
        guard let data = try? Data(contentsOf: manifestURL),
              let manifest = try? JSONDecoder().decode(MihonCachedSourceManifest.self, from: data),
              manifest.shioriID == sourceID else {
            throw CocoaError(.fileNoSuchFile)
        }
        let client: MihonExtensionClient
        if let clientOverride {
            client = clientOverride
        } else {
            client = try await resolveActiveClient()
        }

        let runner = MihonSourceRunner(manifest: manifest, client: client)
        let lang = normalizeLanguageCode(manifest.lang)
        var urls: [URL] = []
        if let rawBase = manifest.baseUrl, let parsed = URL(string: rawBase), parsed.scheme != nil {
            urls.append(parsed)
        }
        let rating: AidokuMacRunner.SourceContentRating = manifest.isNsfw ? .primarilyNsfw : .safe
        let source = AidokuMacRunner.Source(
            url: folder,
            key: manifest.shioriID,
            name: manifest.name,
            version: max(1, manifest.version),
            languages: lang.isEmpty ? ["multi"] : [lang],
            urls: urls,
            contentRating: rating,
            imageUrl: folder.appendingPathComponent("icon.png"),
            staticListings: runner.staticListings,
            runner: runner
        )
        let session = CommunitySourceSession.forSource(sourceID)
        return LoadedCommunitySource(source: source, session: session)
    }

    static func normalizeLanguageCode(_ raw: String) -> String {
        let lower = raw.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        if lower == "all" || lower == "other" || lower.isEmpty { return "multi" }
        return lower
    }

    static func isValidImageData(_ data: Data) -> Bool {
        guard !data.isEmpty,
              data.count <= 8 * 1024 * 1024,
              let src = CGImageSourceCreateWithData(data as CFData, nil) else {
            return false
        }
        return CGImageSourceGetCount(src) > 0
    }

    private static func renderFallbackIconPNG() -> Data? {
        let size = 128
        guard let colorSpace = CGColorSpace(name: CGColorSpace.sRGB),
              let ctx = CGContext(
                data: nil,
                width: size,
                height: size,
                bitsPerComponent: 8,
                bytesPerRow: 0,
                space: colorSpace,
                bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue
              ) else {
            return nil
        }
        ctx.setFillColor(red: 0.14, green: 0.36, blue: 0.58, alpha: 1.0)
        ctx.fill(CGRect(x: 0, y: 0, width: size, height: size))
        ctx.setFillColor(red: 0.94, green: 0.96, blue: 0.99, alpha: 0.92)
        // Simple geometric "M" monogram
        ctx.fill(CGRect(x: 28, y: 30, width: 14, height: 68))
        ctx.fill(CGRect(x: 86, y: 30, width: 14, height: 68))
        ctx.fill(CGRect(x: 42, y: 66, width: 18, height: 16))
        ctx.fill(CGRect(x: 68, y: 66, width: 18, height: 16))
        ctx.fill(CGRect(x: 56, y: 50, width: 16, height: 18))
        guard let cgImage = ctx.makeImage() else { return nil }
        let mutable = NSMutableData()
        guard let dest = CGImageDestinationCreateWithData(mutable, UTType.png.identifier as CFString, 1, nil) else {
            return nil
        }
        CGImageDestinationAddImage(dest, cgImage, nil)
        guard CGImageDestinationFinalize(dest) else { return nil }
        return mutable as Data
    }
}

/// Bridges a Mihon `HttpSource` running in Suwayomi directly into `AidokuMacRunner.Runner`
/// so all Shiori views, readers, bookmarks, global search, update checks, and offline downloads
/// work identically to native `.aix` sources.
actor MihonSourceRunner: AidokuMacRunner.Runner {
    private struct FilterSpec: Sendable {
        enum Mapping: Sendable {
            case text(position: Int)
            case checkBox(position: Int)
            case triState(position: Int)
            case select(position: Int)
            case sort(position: Int)
            case group(position: Int, childKinds: [Int: Bool]) // childPos -> isTriState
        }

        let id: String
        let mapping: Mapping
    }

    private struct PreferenceBinding: Sendable {
        let position: Int
        let settingKey: String
        let kind: MihonExtensionClient.PreferenceItem.Kind
    }

    private struct ChapterLocator: Sendable {
        let id: Int
        let index: Int
    }

    nonisolated let features: SourceFeatures
    nonisolated let staticListings: [Listing]

    private let manifest: MihonCachedSourceManifest
    private let client: MihonExtensionClient
    private var mangaIDByKey: [String: Int] = [:]
    private var chapterByKey: [Int: [String: ChapterLocator]] = [:]
    private var filterSpecs: [String: FilterSpec] = [:]
    private var preferenceBindings: [String: PreferenceBinding] = [:]

    init(manifest: MihonCachedSourceManifest, client: MihonExtensionClient) {
        self.manifest = manifest
        self.client = client
        var listings = [Listing(id: "popular", name: "热门")]
        if manifest.supportsLatest {
            listings.append(Listing(id: "latest", name: "最新"))
        }
        self.staticListings = listings
        self.features = SourceFeatures(
            providesListings: true,
            providesHome: false,
            dynamicFilters: true,
            dynamicSettings: manifest.isConfigurable,
            dynamicListings: false,
            processesPages: false,
            processesCovers: false,
            providesImageRequests: true,
            providesBaseUrl: manifest.baseUrl != nil,
            handlesNotifications: manifest.isConfigurable
        )
    }

    func getBaseUrl() async throws -> URL? {
        guard let raw = manifest.baseUrl else { return nil }
        return URL(string: raw)
    }

    func getImageRequest(url: String, context: PageContext?) async throws -> URLRequest {
        guard let resolved = client.sameOriginURL(for: url) ?? URL(string: url) else {
            throw URLError(.badURL)
        }
        return client.authenticatedImageRequest(for: resolved)
    }

    func getMangaList(listing: Listing, page: Int) async throws -> MangaPageResult {
        guard page >= 1 else { throw SourceError.message("无效页码") }
        let paged: MihonExtensionClient.PagedMangaList
        switch listing.id {
        case "latest" where manifest.supportsLatest:
            paged = try await client.latest(sourceID: manifest.rawSourceID, page: page)
        default:
            paged = try await client.popular(sourceID: manifest.rawSourceID, page: page)
        }
        let entries = paged.mangaList.map(convertManga)
        return MangaPageResult(entries: entries, hasNextPage: paged.hasNextPage)
    }

    func getSearchMangaList(query: String?, page: Int, filters: [FilterValue]) async throws -> MangaPageResult {
        guard page >= 1 else { throw SourceError.message("无效页码") }
        if !filters.isEmpty && filterSpecs.isEmpty {
            _ = try? await getSearchFilters()
        }
        let changes = buildFilterChanges(from: filters)
        let trimmed = query?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        if trimmed.isEmpty && changes.isEmpty {
            let paged = try await client.popular(sourceID: manifest.rawSourceID, page: page)
            return MangaPageResult(entries: paged.mangaList.map(convertManga), hasNextPage: paged.hasNextPage)
        }
        let paged = try await client.search(
            sourceID: manifest.rawSourceID,
            query: trimmed,
            page: page,
            filterChanges: changes
        )
        return MangaPageResult(entries: paged.mangaList.map(convertManga), hasNextPage: paged.hasNextPage)
    }

    func getMangaUpdate(manga: Manga, needsDetails: Bool, needsChapters: Bool) async throws -> Manga {
        let mangaID = try await resolveServerMangaID(for: manga)
        var updated = manga

        if needsDetails {
            let details = try await client.mangaDetails(mangaID: mangaID, onlineFetch: true)
            let converted = convertManga(details)
            updated = manga.copy(from: converted)
        }

        if needsChapters {
            let rawChapters = try await client.chapters(mangaID: mangaID, onlineFetch: true)
            var locators: [String: ChapterLocator] = [:]
            // Aidoku expects newest-first order; Suwayomi index 1 is oldest and index N is newest.
            let sorted = rawChapters.sorted { lhs, rhs in
                if lhs.index != rhs.index { return lhs.index > rhs.index }
                return lhs.id > rhs.id
            }
            var chapters: [Chapter] = []
            var seenKeys: Set<String> = []
            for item in sorted {
                let key = item.url.isEmpty ? "chapter-\(item.id)" : item.url
                guard seenKeys.insert(key).inserted else { continue }
                locators[key] = ChapterLocator(id: item.id, index: item.index)
                let uploadDate: Date? = item.uploadDate.flatMap { ms in
                    ms > 0 ? Date(timeIntervalSince1970: TimeInterval(ms) / 1000.0) : nil
                }
                let scanlators: [String]? = {
                    guard let raw = item.scanlator?.trimmingCharacters(in: .whitespacesAndNewlines), !raw.isEmpty else {
                        return nil
                    }
                    return [raw]
                }()
                let chapNum: Float? = item.chapterNumber.flatMap { $0 >= 0 ? $0 : nil }
                let realURL = item.realUrl.flatMap(URL.init(string:))
                chapters.append(
                    Chapter(
                        key: key,
                        title: item.name,
                        chapterNumber: chapNum,
                        volumeNumber: nil,
                        dateUploaded: uploadDate,
                        scanlators: scanlators,
                        url: realURL,
                        language: MihonSourceStore.normalizeLanguageCode(manifest.lang),
                        locked: false
                    )
                )
            }
            chapterByKey[mangaID] = locators
            updated.chapters = chapters
        }

        return updated
    }

    func getPageList(manga: Manga, chapter: Chapter) async throws -> [Page] {
        let mangaID = try await resolveServerMangaID(for: manga)
        let locator: ChapterLocator
        if let cached = chapterByKey[mangaID]?[chapter.key] {
            locator = cached
        } else {
            let fetched = try await client.chapters(mangaID: mangaID, onlineFetch: false)
            var locators: [String: ChapterLocator] = [:]
            for item in fetched {
                let key = item.url.isEmpty ? "chapter-\(item.id)" : item.url
                locators[key] = ChapterLocator(id: item.id, index: item.index)
            }
            chapterByKey[mangaID] = locators
            if let hit = locators[chapter.key] {
                locator = hit
            } else {
                // Retry once with onlineFetch=true in case the server database hasn't populated chapters yet.
                let online = try await client.chapters(mangaID: mangaID, onlineFetch: true)
                for item in online {
                    let key = item.url.isEmpty ? "chapter-\(item.id)" : item.url
                    locators[key] = ChapterLocator(id: item.id, index: item.index)
                }
                chapterByKey[mangaID] = locators
                guard let onlineHit = locators[chapter.key] else {
                    throw ReadingServerClient.Failure.unavailable
                }
                locator = onlineHit
            }
        }

        let isPrivate = await MainActor.run {
            UserDefaults.standard.bool(forKey: CommunityReadingPolicy.key)
        }
        let policy: CommunityReadingPolicy = await MainActor.run {
            let suiteName = "shiori.mihon.policy." + UUID().uuidString
            if let tempDefaults = UserDefaults(suiteName: suiteName) {
                defer { tempDefaults.removePersistentDomain(forName: suiteName) }
                tempDefaults.set(isPrivate, forKey: CommunityReadingPolicy.key)
                return CommunityReadingPolicy(defaults: tempDefaults)
            }
            return CommunityReadingPolicy()
        }

        let pageCount = try await client.prepareChapterPages(
            mangaID: mangaID,
            chapterIndex: locator.index,
            expectedChapterID: locator.id,
            policy: policy
        )
        return try (0..<pageCount).map { idx in
            let url = try client.pageURL(mangaID: mangaID, chapterIndex: locator.index, pageZeroBased: idx)
            return Page(content: .url(url: url, context: nil))
        }
    }

    func getSearchFilters() async throws -> [Filter] {
        let nodes = try await client.filters(sourceID: manifest.rawSourceID, reset: false)
        var specs: [String: FilterSpec] = [:]
        var converted: [Filter] = []

        for node in nodes {
            switch node {
            case .header(let pos, let name):
                let trimmed = name.trimmingCharacters(in: .whitespacesAndNewlines)
                guard !trimmed.isEmpty else { continue }
                converted.append(Filter(id: "hdr_\(pos)", title: nil, hideFromHeader: true, value: .note(trimmed)))
            case .separator:
                continue
            case .text(let pos, let name, _):
                let id = "f_\(pos)"
                specs[id] = FilterSpec(id: id, mapping: .text(position: pos))
                converted.append(Filter(id: id, title: name, value: .text(placeholder: name)))
            case .checkBox(let pos, let name, let def):
                let id = "f_\(pos)"
                specs[id] = FilterSpec(id: id, mapping: .checkBox(position: pos))
                converted.append(Filter(id: id, title: name, value: .check(name: name, canExclude: false, defaultValue: def)))
            case .triState(let pos, let name, let def):
                let id = "f_\(pos)"
                specs[id] = FilterSpec(id: id, mapping: .triState(position: pos))
                let defBool: Bool? = def == 1 ? true : nil
                converted.append(Filter(id: id, title: name, value: .check(name: name, canExclude: true, defaultValue: defBool)))
            case .select(let pos, let name, let options, let defIdx):
                guard !options.isEmpty else { continue }
                let id = "f_\(pos)"
                let ids = (0..<options.count).map(String.init)
                let safeDef = options.indices.contains(defIdx) ? String(defIdx) : "0"
                specs[id] = FilterSpec(id: id, mapping: .select(position: pos))
                converted.append(Filter(
                    id: id,
                    title: name,
                    value: .select(SelectFilter(options: options, ids: ids, defaultValue: safeDef))
                ))
            case .sort(let pos, let name, let options, let selection):
                guard !options.isEmpty else { continue }
                let id = "f_\(pos)"
                specs[id] = FilterSpec(id: id, mapping: .sort(position: pos))
                let sortDef = selection.map { Filter.SortDefault(index: $0.index, ascending: $0.ascending) }
                converted.append(Filter(
                    id: id,
                    title: name,
                    value: .sort(canAscend: true, options: options, defaultValue: sortDef)
                ))
            case .group(let pos, let name, let children):
                var multiOptions: [String] = []
                var multiIDs: [String] = []
                var defaultIncluded: [String] = []
                var defaultExcluded: [String] = []
                var childKinds: [Int: Bool] = [:]
                var anyTriState = false

                for child in children {
                    switch child {
                    case .checkBox(let cPos, let cName, let cDef):
                        multiOptions.append(cName)
                        multiIDs.append(String(cPos))
                        childKinds[cPos] = false
                        if cDef { defaultIncluded.append(String(cPos)) }
                    case .triState(let cPos, let cName, let cDef):
                        multiOptions.append(cName)
                        multiIDs.append(String(cPos))
                        childKinds[cPos] = true
                        anyTriState = true
                        if cDef == 1 { defaultIncluded.append(String(cPos)) }
                        else if cDef == 2 { defaultExcluded.append(String(cPos)) }
                    default:
                        continue
                    }
                }
                guard !multiOptions.isEmpty else { continue }
                let id = "g_\(pos)"
                specs[id] = FilterSpec(id: id, mapping: .group(position: pos, childKinds: childKinds))
                converted.append(Filter(
                    id: id,
                    title: name,
                    value: .multiselect(MultiSelectFilter(
                        isGenre: true,
                        canExclude: anyTriState,
                        usesTagStyle: true,
                        options: multiOptions,
                        ids: multiIDs,
                        defaultIncluded: defaultIncluded.isEmpty ? nil : defaultIncluded,
                        defaultExcluded: defaultExcluded.isEmpty ? nil : defaultExcluded
                    ))
                ))
            }
        }
        filterSpecs = specs
        return converted
    }

    func getSettings() async throws -> [Setting] {
        guard manifest.isConfigurable else { return [] }
        let prefs = try await client.preferences(sourceID: manifest.rawSourceID)
        var bindings: [String: PreferenceBinding] = [:]
        var items: [Setting] = []

        for pref in prefs where pref.visible && pref.enabled {
            let safeKey = sanitizeSettingKey("pref_\(pref.position)")
            let notif = "mihon_pref:\(safeKey)"
            let fullDefaultsKey = "\(manifest.shioriID).\(safeKey)"

            switch pref.kind {
            case .toggle(let current, _):
                await MainActor.run {
                    UserDefaults.standard.set(current, forKey: fullDefaultsKey)
                }
                bindings[notif] = PreferenceBinding(position: pref.position, settingKey: safeKey, kind: pref.kind)
                items.append(Setting(
                    key: safeKey,
                    title: pref.title,
                    notification: notif,
                    value: .toggle(ToggleSetting(subtitle: pref.summary, defaultValue: current))
                ))
            case .select(let entries, let values, let current):
                guard !values.isEmpty else { continue }
                await MainActor.run {
                    UserDefaults.standard.set(current, forKey: fullDefaultsKey)
                }
                bindings[notif] = PreferenceBinding(position: pref.position, settingKey: safeKey, kind: pref.kind)
                items.append(Setting(
                    key: safeKey,
                    title: pref.title,
                    notification: notif,
                    value: .select(SelectSetting(values: values, titles: entries, defaultValue: current))
                ))
            case .multiSelect, .text:
                // Exposed in the full Mihon source preferences sheet in MihonExtensionsView.
                continue
            }
        }

        preferenceBindings = bindings
        guard !items.isEmpty else { return [] }
        return [Setting(title: "Mihon 扩展偏好", value: .group(GroupSetting(items: items)))]
    }

    func handleNotification(notification: String) async throws {
        guard let binding = preferenceBindings[notification] else { return }
        let fullDefaultsKey = "\(manifest.shioriID).\(binding.settingKey)"
        switch binding.kind {
        case .toggle:
            let newBool = await MainActor.run {
                UserDefaults.standard.bool(forKey: fullDefaultsKey)
            }
            try await client.setPreference(
                sourceID: manifest.rawSourceID,
                position: binding.position,
                value: newBool ? "true" : "false"
            )
        case .select:
            let newVal = await MainActor.run {
                UserDefaults.standard.string(forKey: fullDefaultsKey)
            }
            guard let newVal else { return }
            try await client.setPreference(
                sourceID: manifest.rawSourceID,
                position: binding.position,
                value: newVal
            )
        case .multiSelect, .text:
            return
        }
    }

    // MARK: - Helpers

    private func sanitizeSettingKey(_ raw: String) -> String {
        let allowed = CharacterSet(charactersIn: "abcdefghijklmnopqrstuvwxyzABCDEFGHIJKLMNOPQRSTUVWXYZ0123456789_-")
        let filtered = String(raw.unicodeScalars.map { allowed.contains($0) ? Character($0) : "_" })
        return filtered.isEmpty ? "pref" : String(filtered.prefix(64))
    }

    private func resolveServerMangaID(for manga: Manga) async throws -> Int {
        if let cached = mangaIDByKey[manga.key] {
            return cached
        }
        let resolved = try await client.resolveMangaID(
            sourceID: manifest.rawSourceID,
            mangaURL: manga.key,
            fallbackTitle: manga.title
        )
        mangaIDByKey[manga.key] = resolved
        return resolved
    }

    private func convertManga(_ item: MihonExtensionClient.MangaItem) -> Manga {
        let canonicalKey = item.url.isEmpty ? "id-\(item.id)" : item.url
        mangaIDByKey[canonicalKey] = item.id

        let coverURLString: String? = {
            if let thumb = item.thumbnailUrl, let resolved = client.sameOriginURL(for: thumb) {
                return resolved.absoluteString
            }
            return client.sameOriginURL(for: "/api/v1/manga/\(item.id)/thumbnail")?.absoluteString
        }()

        let authors = item.author?
            .split(separator: ",")
            .map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }
            .filter { !$0.isEmpty }
        let artists = item.artist?
            .split(separator: ",")
            .map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }
            .filter { !$0.isEmpty }
        let tags = item.genre?.map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }.filter { !$0.isEmpty }
        let webURL = item.realUrl.flatMap(URL.init(string:))

        return Manga(
            sourceKey: manifest.shioriID,
            key: canonicalKey,
            title: item.title,
            cover: coverURLString,
            artists: (artists?.isEmpty == false) ? artists : nil,
            authors: (authors?.isEmpty == false) ? authors : nil,
            description: item.description,
            url: webURL,
            tags: (tags?.isEmpty == false) ? tags : nil,
            status: mapStatus(item.status),
            contentRating: manifest.isNsfw ? .nsfw : .safe
        )
    }

    private func mapStatus(_ raw: String?) -> PublishingStatus {
        switch raw?.uppercased() {
        case "ONGOING", "PUBLISHING_FINISHED":
            return .ongoing
        case "COMPLETED":
            return .completed
        case "CANCELLED":
            return .cancelled
        case "ON_HIATUS":
            return .hiatus
        default:
            return .unknown
        }
    }

    private func buildFilterChanges(from values: [FilterValue]) -> [MihonExtensionClient.FilterChangePayload] {
        var changes: [MihonExtensionClient.FilterChangePayload] = []
        let encoder = JSONEncoder()

        for val in values {
            guard let spec = filterSpecs[val.id] else { continue }
            switch (spec.mapping, val) {
            case (.text(let pos), .text(_, let text)):
                changes.append(.init(position: pos, state: text))
            case (.checkBox(let pos), .check(_, let intVal)):
                changes.append(.init(position: pos, state: intVal > 0 ? "true" : "false"))
            case (.triState(let pos), .check(_, let intVal)):
                // Aidoku check: 1 = included, 0 = excluded
                let tri = intVal == 1 ? "1" : "2"
                changes.append(.init(position: pos, state: tri))
            case (.select(let pos), .select(_, let selectedIdx)):
                if Int(selectedIdx) != nil {
                    changes.append(.init(position: pos, state: selectedIdx))
                }
            case (.sort(let pos), .sort(let sortVal)):
                let sel = MihonExtensionClient.SortSelection(index: Int(sortVal.index), ascending: sortVal.ascending)
                if let encoded = try? encoder.encode(sel),
                   let jsonStr = String(data: encoded, encoding: .utf8) {
                    changes.append(.init(position: pos, state: jsonStr))
                }
            case (.group(let groupPos, let childKinds), .multiselect(_, let included, let excluded)):
                for inc in included {
                    guard let cPos = Int(inc), let isTri = childKinds[cPos] else { continue }
                    let childPayload = MihonExtensionClient.FilterChangePayload(
                        position: cPos,
                        state: isTri ? "1" : "true"
                    )
                    if let data = try? encoder.encode(childPayload),
                       let str = String(data: data, encoding: .utf8) {
                        changes.append(.init(position: groupPos, state: str))
                    }
                }
                for exc in excluded {
                    guard let cPos = Int(exc), childKinds[cPos] == true else { continue }
                    let childPayload = MihonExtensionClient.FilterChangePayload(position: cPos, state: "2")
                    if let data = try? encoder.encode(childPayload),
                       let str = String(data: data, encoding: .utf8) {
                        changes.append(.init(position: groupPos, state: str))
                    }
                }
            default:
                continue
            }
        }
        return changes
    }
}
