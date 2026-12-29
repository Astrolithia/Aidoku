import AidokuMacRunner
import Foundation

// Disposable storage & lightweight session stubs for standalone Mihon integration verification.
nonisolated enum CommunityMacStorage {
    static let folder = FileManager.default.temporaryDirectory
        .appendingPathComponent("shiori-mihon-checks-\(UUID().uuidString)", isDirectory: true)
    static func root() throws -> URL { folder }
}

enum CommunityZeroLogin {
    static let sourceID = "unused"
}

final class CommunitySourceSession {
    static func legacyOffline() -> CommunitySourceSession { .init() }
    static func forSource(_ id: String) -> CommunitySourceSession { .init() }
    static func discard(_ id: String) {}
    var interpreterConfiguration: AidokuMacRunner.InterpreterConfiguration { .init() }
    func prepareTokenSession(for source: AidokuMacRunner.Source) async {}
    func restoreZeroIfNeeded() async {}
}

@main
struct MihonChecks {
    private struct MockStats: Decodable {
        let normalChapterFetches: Int
        let opdsMetadataCalls: Int
        let prefs: [String: AnyCodable]
    }

    private struct AnyCodable: Decodable {
        let stringValue: String?
        let boolValue: Bool?
        let arrayValue: [String]?

        init(from decoder: Decoder) throws {
            let single = try decoder.singleValueContainer()
            if let b = try? single.decode(Bool.self) {
                boolValue = b
                stringValue = nil
                arrayValue = nil
            } else if let s = try? single.decode(String.self) {
                stringValue = s
                boolValue = nil
                arrayValue = nil
            } else if let arr = try? single.decode([String].self) {
                arrayValue = arr
                stringValue = nil
                boolValue = nil
            } else {
                stringValue = nil
                boolValue = nil
                arrayValue = nil
            }
        }
    }

    static func main() async throws {
        defer {
            MihonRuntimeActiveOrigin.clear()
            try? FileManager.default.removeItem(at: CommunityMacStorage.folder)
        }

        // 1. Validate source ID boundaries & macOS managed runtime deterministic templates
        precondition(MihonExtensionClient.isValidRawSourceID("2499283573021220255"))
        precondition(!MihonExtensionClient.isValidRawSourceID("0")) // LocalSource excluded
        precondition(!MihonExtensionClient.isValidRawSourceID("../escape"))
        precondition(MihonSourceStore.isMihonSourceID("mihon.2499283573021220255"))
        precondition(!MihonSourceStore.isMihonSourceID("mihon.0"))
        precondition(!MihonSourceStore.isMihonSourceID("multi.copymanga"))

        let conf = MihonManagedRuntime.renderServerConf(port: 4589, username: "shiori", password: "secret\"quote")
        precondition(conf.contains("server.ip = \"127.0.0.1\""))
        precondition(conf.contains("server.port = 4589"))
        precondition(conf.contains("server.authMode = \"basic_auth\""))
        precondition(conf.contains("server.authUsername = \"shiori\""))
        precondition(conf.contains("server.authPassword = \"secret\\\"quote\""))
        precondition(conf.contains("server.webUIEnabled = false"))
        precondition(conf.contains("server.systemTrayEnabled = false"))

        let launcher = MihonManagedRuntime.renderLauncherScript(port: 4589, jarFileName: "Suwayomi-Server-v2.4.2373.jar")
        precondition(launcher.contains("-Dapple.awt.UIElement=true"))
        precondition(launcher.contains("-Dsuwayomi.tachidesk.config.server.rootDir=\"$DATA_DIR\""))
        precondition(launcher.contains("Suwayomi-Server-v2.4.2373.jar"))

        let plistData = try MihonManagedRuntime.renderLaunchAgentPlistData(
            label: MihonManagedRuntime.launchAgentLabel,
            launcherPath: "/tmp/Start.command",
            workingDirectory: "/tmp",
            logPath: "/tmp/data/runtime.log"
        )
        let parsedPlist = try PropertyListSerialization.propertyList(from: plistData, format: nil) as? [String: Any]
        precondition(parsedPlist?["Label"] as? String == MihonManagedRuntime.launchAgentLabel)
        print("PASS: Mihon source ID validation & macOS managed runtime config/launcher/LaunchAgent templates")

        // 2. Keychain isolation & active-origin credential boundary checks
        let vault = LocalKeychainStore(service: "Tests.Mihon", label: "Tests.Mihon", inMemoryOnly: true)
        let store = MihonRuntimeAccountStore(vault: vault)
        guard let baseURL = ProcessInfo.processInfo.environment["SHIORI_MIHON_MOCK_URL"],
              let mockUser = ProcessInfo.processInfo.environment["SHIORI_MIHON_MOCK_USER"],
              let mockPass = ProcessInfo.processInfo.environment["SHIORI_MIHON_MOCK_PASS"] else {
            fatalError("SHIORI_MIHON_MOCK_URL missing")
        }

        let validAccount = ReadingServerClient.Account(address: baseURL, email: mockUser, secret: mockPass, apiKey: false)
        try await store.save(validAccount)
        let loadedAccount = try await store.load()
        precondition(loadedAccount?.address == baseURL)
        MihonRuntimeActiveOrigin.update(account: validAccount)

        // Same-origin gets Basic Auth; foreign host or different port NEVER receives Basic Auth!
        let sameOriginThumb = URL(string: "\(baseURL)/api/v1/manga/42/thumbnail")!
        let foreignThumb = URL(string: "https://cdn.foreign.example/cover.png")!
        let wrongPortThumb = URL(string: "http://127.0.0.1:9/api/v1/manga/42/thumbnail")!
        precondition(MihonRuntimeActiveOrigin.authenticatedRequest(for: sameOriginThumb)?.value(forHTTPHeaderField: "Authorization")?.hasPrefix("Basic ") == true)
        precondition(MihonRuntimeActiveOrigin.authenticatedRequest(for: foreignThumb) == nil)
        precondition(MihonRuntimeActiveOrigin.authenticatedRequest(for: wrongPortThumb) == nil)

        // Wrong credentials -> 401 login error
        let badClient = try MihonExtensionClient(
            account: .init(address: baseURL, email: mockUser, secret: "wrong-pass", apiKey: false)
        )
        do {
            _ = try await badClient.about()
            fatalError("Expected 401 login failure")
        } catch ReadingServerClient.Failure.login {}

        // Redirect trap -> blocked without leaking credentials
        let redirectClient = try MihonExtensionClient(
            account: .init(address: baseURL + "/redirect-trap", email: mockUser, secret: mockPass, apiKey: false)
        )
        do {
            _ = try await redirectClient.about()
            fatalError("Expected redirect refusal")
        } catch ReadingServerClient.Failure.redirect {}
        print("PASS: Same-origin Basic Auth isolation, 401 enforcement, and 302 redirect blocking")

        // 3. Repository GraphQL v2.4.2373 + legacy settings.extensionRepos fallback
        let client = try MihonExtensionClient(account: validAccount)
        let about = try await client.about()
        precondition(about.version == "v2.4.2373")

        var repos = try await client.addRepository(indexURL: MihonRuntimeConfig.keiyoushiRepoURL)
        precondition(repos.map(\.indexUrl) == [MihonRuntimeConfig.keiyoushiRepoURL])
        repos = try await client.removeRepository(indexURL: MihonRuntimeConfig.keiyoushiRepoURL)
        precondition(repos.isEmpty)

        // Flip mock server into legacy GraphQL mode and test automatic fallback
        var toggleReq = URLRequest(url: URL(string: "\(baseURL)/api/v1/test/toggle-legacy-repos?legacy=1")!)
        toggleReq.setValue(
            MihonRuntimeActiveOrigin.authenticatedRequest(for: sameOriginThumb)?.value(forHTTPHeaderField: "Authorization"),
            forHTTPHeaderField: "Authorization"
        )
        _ = try await URLSession.shared.data(for: toggleReq)
        repos = try await client.addRepository(indexURL: "https://legacy-repo.example/index.min.json")
        precondition(repos.map(\.indexUrl) == ["https://legacy-repo.example/index.min.json"])
        print("PASS: Extension repository CRUD across GraphQL v2.4.2373 extensionStores and legacy extensionRepos fallback")

        // 4. Marketplace install/update/uninstall + local .apk multipart upload + MihonSourceStore sync
        let listed = try await client.listExtensions()
        precondition(listed.count == 1 && !listed[0].installed)
        let pkgName = listed[0].pkgName

        try await client.installExtension(pkgName: pkgName)
        let afterInstall = try await client.listExtensions()
        precondition(afterInstall[0].installed && afterInstall[0].hasUpdate && afterInstall[0].versionCode == 12)

        try await client.updateExtension(pkgName: pkgName)
        let afterUpdate = try await client.listExtensions()
        precondition(afterUpdate[0].installed && !afterUpdate[0].hasUpdate && afterUpdate[0].versionCode == 13)

        // Sync with .all scope -> both ZH and FR sources installed, LocalSource ("0") skipped
        let syncedAll = try await MihonSourceStore.syncInstalledSources(using: client, languageScope: .all)
        precondition(syncedAll.count == 2)
        precondition(Set(syncedAll.map(\.shioriID)) == ["mihon.2499283573021220255", "mihon.7711223344556677889"])

        // Sync with .common (CJK + EN) scope -> FR automatically pruned, ZH retained!
        let syncedCommon = try await MihonSourceStore.syncInstalledSources(using: client, languageScope: .common)
        precondition(syncedCommon.map(\.shioriID) == ["mihon.2499283573021220255"])

        // Uninstall & reinstall via multipart local .apk upload (validates ZIP magic bytes)
        try await client.uninstallExtension(pkgName: pkgName)
        let pruned = try await MihonSourceStore.syncInstalledSources(using: client, languageScope: .all)
        precondition(pruned.isEmpty && !CommunitySourceLoader.isInstalled("mihon.2499283573021220255"))

        do {
            try await client.installAPKFile(data: Data("not-a-zip".utf8), filename: "bad.apk")
            fatalError("Accepted non-ZIP APK")
        } catch MihonExtensionClient.Failure.invalidAPKPackage {}

        let minimalAPK = Data([0x50, 0x4B, 0x03, 0x04] + [UInt8](repeating: 0, count: 26))
        try await client.installAPKFile(data: minimalAPK, filename: "shiori-test.apk")
        _ = try await MihonSourceStore.syncInstalledSources(using: client, languageScope: .common)
        let installedViaLoader = try CommunitySourceLoader.installedSources()
        precondition(installedViaLoader.count == 1 && installedViaLoader[0].isMihon && installedViaLoader[0].id == "mihon.2499283573021220255")
        print("PASS: .apk marketplace install/update/uninstall, multipart .apk upload, language-scoped sync, and CommunitySourceLoader fusion")

        // 5. Full AidokuMacRunner.Source bridge verification (listings, filters, search, preferences, cold-start GraphQL manga resolution, chapters, incognito pages)
        let loaded = try await MihonSourceStore.openInstalled("mihon.2499283573021220255", clientOverride: client)
        let source = loaded.source
        let listings = try await source.getListings()
        precondition(source.key == "mihon.2499283573021220255" && listings.count == 2)

        let popular = try await source.getMangaList(listing: listings[0], page: 1)
        precondition(popular.entries.count == 1 && popular.entries[0].title == "栞之编年史" && popular.entries[0].key == "/manga/shiori-chronicles")
        let latest = try await source.getMangaList(listing: listings[1], page: 1)
        precondition(latest.entries.count == 1 && latest.hasNextPage && latest.entries[0].title == "最新连载")

        let filters = try await source.getSearchFilters()
        // Header + Text + CheckBox + TriState + Select + Sort + Group (Separator omitted) = 7 Aidoku filters
        precondition(filters.count == 7)
        let filterValues: [FilterValue] = [
            .text(id: "f_2", value: "白川"),
            .check(id: "f_3", value: 1),
            .check(id: "f_4", value: 0), // TriState exclude -> "2"
            .select(id: "f_5", value: "1"),
            .multiselect(id: "g_7", included: ["0", "1"], excluded: [])
        ]
        let searchHits = try await source.getSearchMangaList(query: "编年史", page: 1, filters: filterValues)
        precondition(searchHits.entries.count == 1 && searchHits.entries[0].key == "/manga/shiori-chronicles")

        // Open a FRESH runner instance to simulate cold-start / WebDAV-synced book where integer mangaID isn't cached yet
        let coldSource = try await MihonSourceStore.openInstalled("mihon.2499283573021220255", clientOverride: client).source
        let savedManga = Manga(sourceKey: "mihon.2499283573021220255", key: "/manga/shiori-chronicles", title: "栞之编年史")
        let enriched = try await coldSource.getMangaUpdate(manga: savedManga, needsDetails: true, needsChapters: true)
        precondition(enriched.authors == ["白川"] && enriched.artists == ["星野", "雾岛"] && enriched.status == .ongoing)
        guard let chapters = enriched.chapters, chapters.count == 2 else {
            fatalError("Expected 2 chapters")
        }
        // Newest-first ordering: chapter 2 (index 2) first, chapter 1 (index 1) second!
        precondition(chapters[0].key == "/manga/shiori-chronicles/ch-2" && chapters[0].chapterNumber == 2.0)
        precondition(chapters[1].key == "/manga/shiori-chronicles/ch-1" && chapters[1].chapterNumber == 1.0)

        // Verify incognito / private reading mode uses OPDS metadata endpoint and NEVER calls normal chapter fetch
        UserDefaults.standard.set(true, forKey: CommunityReadingPolicy.key)
        defer { UserDefaults.standard.removeObject(forKey: CommunityReadingPolicy.key) }
        let incognitoPages = try await coldSource.getPageList(manga: enriched, chapter: chapters[0])
        precondition(incognitoPages.count == 3)
        for page in incognitoPages {
            guard case .url(let pageURL, _) = page.content else { fatalError("Expected URL page") }
            precondition(pageURL.query?.contains("updateProgress=false") == true)
            let imgReq = try await coldSource.getImageRequest(url: pageURL.absoluteString, context: nil)
            let (imgBytes, imgResp) = try await URLSession.shared.data(for: imgReq, delegate: MihonNoRedirectDelegate.shared)
            precondition((imgResp as? HTTPURLResponse)?.statusCode == 200 && MihonSourceStore.isValidImageData(imgBytes))
        }

        // Test all 4 preference categories (toggle + select via Aidoku settings notification, plus multiSelect + text via MihonExtensionClient)
        let settings = try await coldSource.getSettings()
        precondition(settings.count == 1)
        UserDefaults.standard.set(false, forKey: "mihon.2499283573021220255.pref_0")
        UserDefaults.standard.set("https://mirror-b.example", forKey: "mihon.2499283573021220255.pref_1")
        try await coldSource.handleNotification(notification: "mihon_pref:pref_0")
        try await coldSource.handleNotification(notification: "mihon_pref:pref_1")
        try await client.setPreference(sourceID: "2499283573021220255", position: 2, value: "[\"slice\"]")
        try await client.setPreference(sourceID: "2499283573021220255", position: 3, value: "ShioriCustomUA/2.5")

        var statsReq = URLRequest(url: URL(string: "\(baseURL)/api/v1/test/stats")!)
        statsReq.setValue(
            MihonRuntimeActiveOrigin.authenticatedRequest(for: sameOriginThumb)?.value(forHTTPHeaderField: "Authorization"),
            forHTTPHeaderField: "Authorization"
        )
        let (statsData, _) = try await URLSession.shared.data(for: statsReq)
        let stats = try JSONDecoder().decode(MockStats.self, from: statsData)
        precondition(stats.normalChapterFetches == 0 && stats.opdsMetadataCalls == 1)
        precondition(stats.prefs["hd_images"]?.boolValue == false)
        precondition(stats.prefs["mirror"]?.stringValue == "https://mirror-b.example")
        precondition(stats.prefs["tags"]?.arrayValue == ["slice"])
        precondition(stats.prefs["ua"]?.stringValue == "ShioriCustomUA/2.5")
        print("PASS: MihonSourceRunner listings, 7 filter types, cross-instance GraphQL manga resolution, newest-first chapters, incognito page loading, and all 4 preference categories")
    }
}
