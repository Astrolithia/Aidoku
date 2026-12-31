import AidokuMacRunner
import Foundation
import SQLite3
import ZIPFoundation
import zlib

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

    private static func verifyExtensionMarketSearch() {
        func item(_ name: String, _ lang: String, _ slug: String, installed: Bool = false,
                  update: Bool = false, nsfw: Bool = false) -> MihonExtensionMarket.Item {
            .init(repo: nil, apkName: "", iconUrl: "", name: name,
                  pkgName: "eu.kanade.tachiyomi.extension.\(lang).\(slug)",
                  versionName: "1", versionCode: 1, lang: lang, isNsfw: nsfw,
                  installed: installed, hasUpdate: update, obsolete: false)
        }
        let cubari = item("Cubari", "all", "cubari", installed: true)
        let d9 = item("D9 Comics", "zh", "d9comics")
        let titleMatch = item("Content", "en", "sample", installed: true, update: true, nsfw: true)
        let slugMatch = item("漫画", "zh", "tensource")
        let hidden = item("Ten", "zh", "hidden", nsfw: true)
        let catalog = [cubari, d9, titleMatch, slugMatch, hidden]
        func search(_ query: String, language: MihonExtensionMarket.LanguageBucket = .chinese,
                    includeNSFW: Bool = false) -> MihonExtensionMarket {
            MihonExtensionMarket(extensions: catalog, query: query, language: language, includeNSFW: includeNSFW)
        }

        let results = search("  TEN\n")
        precondition(results.sortedItems(in: .all) == [slugMatch])
        precondition(results.sortedItems(in: .installed) == [titleMatch])
        precondition(results.sortedItems(in: .updates) == [titleMatch])
        for scope in MihonExtensionMarket.InstallScope.allCases {
            precondition(results.count(in: scope) == results.sortedItems(in: scope).count)
        }
        precondition(search("ten", language: .all).sortedItems(in: .all) == [titleMatch, slugMatch])
        precondition(search("ten", includeNSFW: true).count(in: .all) == 2)
        precondition(search("extension").count(in: .all) == 0)
        precondition(search("zh").count(in: .all) == 0)
        precondition(search("d9comics").sortedItems(in: .all) == [d9])
        precondition(search(cubari.pkgName).sortedItems(in: .all) == [cubari])
        precondition(search("cubari").count(in: .updates) == 0)
        let empty = search("  ")
        precondition(!empty.isSearching && empty.count(in: .all) == catalog.count)
        precondition(empty.sortedItems(in: .all).count == 3)
        print("PASS: Mihon market search, package names, language, visibility and scope counts")
    }

    @MainActor
    private static func verifyLoginSharing(_ account: ReadingServerClient.Account) async throws {
        let name = "Tests.Mihon.\(UUID())"
        let defaults = UserDefaults(suiteName: name)!
        defer { defaults.removePersistentDomain(forName: name) }
        let vault = LocalKeychainStore(service: name, label: name, inMemoryOnly: true)
        let runtime = MihonRuntimeAccountStore(vault: vault)
        let library = ReadingServerAccountStore(service: .suwayomi, vault: vault)
        let state = SuwayomiConnections(runtimeStore: runtime, libraryStore: library, defaults: defaults)
        let other = ReadingServerClient.Account(address: "https://other.example/app", email: "", secret: "", apiKey: false)
        let client = try MihonExtensionClient(account: account)
        try await state.connectRuntime(client, remember: false)
        let temporary = try await state.savedLogin(for: .library)
        precondition(temporary == nil)
        try await state.connectRuntime(client, remember: true)
        let borrowed = try await state.savedLogin(for: .library)
        precondition(borrowed?.owner == .runtime && borrowed?.account.address == account.address)
        try await state.connectLibrary(other, remember: true)
        let independent = try await state.savedLogin(for: .library)
        precondition(independent?.owner == .library && independent?.account.address == other.address)
        precondition(state.runtime?.root == client.root)
        try await state.disconnect(.runtime, forget: true)
        let reopened = SuwayomiConnections(runtimeStore: runtime, libraryStore: library, defaults: defaults)
        let paused = try await reopened.restoreRuntime()
        precondition(paused == nil && reopened.isPaused(.runtime) && MihonRuntimeActiveOrigin.snapshot() == nil)
        guard let fallback = try await reopened.savedLogin(for: .runtime) else { fatalError("lost library") }
        precondition(fallback.owner == .library && fallback.account.address == other.address)
        let restored = try MihonExtensionClient(account: fallback.account)
        try await reopened.connectRuntime(restored, remember: false, owner: fallback.owner)
        reopened.update(.syncFailed, for: restored)
        reopened.update(.ready, for: client)
        precondition(reopened.status == .syncFailed)
        try await reopened.disconnect(.library)
        precondition(reopened.isPaused(.library) && reopened.runtime?.root == restored.root)
        try await reopened.disconnect(.runtime)
        print("PASS: temporary, borrowed, independent and paused Suwayomi sessions and stale responses")
    }

    static func main() async throws {
        verifyExtensionMarketSearch()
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

        // Verify Tachimanga / Keiyoushi index.pb normalization & legacy JSON upgrade
        precondition(MihonRuntimeConfig.keiyoushiRepoURL == "https://raw.githubusercontent.com/keiyoushi/extensions/repo/index.pb")
        let normalizedTachimangaPB = try MihonExtensionClient.validateRepositoryURL("https://github.com/keiyoushi/extensions/raw/repo/index.pb")
        let upgradedLegacyJSON = try MihonExtensionClient.validateRepositoryURL("https://raw.githubusercontent.com/keiyoushi/extensions/repo/index.min.json")
        let normalizedThirdParty = try MihonExtensionClient.validateRepositoryURL("https://github.com/dddinmx/MangaDock-extensions/raw/main/index.min.json")
        precondition(normalizedTachimangaPB == MihonRuntimeConfig.keiyoushiRepoURL)
        precondition(upgradedLegacyJSON == MihonRuntimeConfig.keiyoushiRepoURL)
        precondition(normalizedThirdParty == "https://raw.githubusercontent.com/dddinmx/MangaDock-extensions/main/index.min.json")
        precondition(MihonExtensionClient.isKeiyoushiRepository("https://github.com/keiyoushi/extensions/raw/repo/index.pb"))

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
        try await verifyLoginSharing(validAccount)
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

        let otherRuntime = try MihonExtensionClient(
            account: .init(address: "https://other.example", email: "", secret: "", apiKey: false)
        )
        do {
            _ = try await MihonSourceStore.openInstalled(syncedCommon[0].shioriID, clientOverride: otherRuntime)
            preconditionFailure("Cached sources should not open against a different server")
        } catch MihonExtensionClient.Failure.extensionOperationFailed { }

        // Neither a local removal nor WebDAV may uninstall a multilingual server package.
        let previousExclusions = MihonSourceStore.excludedRawSourceIDs()
        precondition(previousExclusions.isEmpty)
        defer { MihonSourceStore.clearExcludedRawSourceIDs() }
        for fromSync in [false, true] {
            try CommunitySourceLoader.uninstall(syncedCommon[0].shioriID, fromSync: fromSync)
            let cached = try await MihonSourceStore.syncInstalledSources(using: client, languageScope: .common)
            let serverSources = try await client.listSources()
            precondition(cached.isEmpty && serverSources.count == 2)
            do {
                _ = try await MihonSourceStore.syncInstalledSources(using: badClient, resetExclusions: true)
                preconditionFailure("Restoring without valid authentication must fail")
            } catch ReadingServerClient.Failure.login { }
            precondition(MihonSourceStore.excludedRawSourceIDs().contains(syncedCommon[0].rawSourceID))
            let restored = try await MihonSourceStore.syncInstalledSources(
                using: client, languageScope: .common, resetExclusions: true
            )
            precondition(restored.count == 1)
        }
        print("PASS: device and WebDAV removal leave the entire server package installed")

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

        // 6. Tachimanga (.tmb) & Mihon (.tachibk / .proto.gz) backup parsing + .aib round-trip
        for schema in TMBSchema.allCases {
            try verifyTachimangaTMBBackupImport(schema)
        }
        try verifyMihonProtoBackupImport()
        print("PASS: Tachimanga (.tmb SQLite) & Mihon (.tachibk Gzipped Protobuf) backup import, 64-bit source ID preservation, repo extraction, and .aib round-trip")
    }

    private enum TMBSchema: CaseIterable { case full, compact, libraryOnly, invalidChapter }

    private static func verifyTachimangaTMBBackupImport(_ schema: TMBSchema) throws {
        let dbFile = FileManager.default.temporaryDirectory
            .appendingPathComponent("fixture-tachimanga-\(UUID().uuidString).db")
        defer { try? FileManager.default.removeItem(at: dbFile) }

        var db: OpaquePointer?
        precondition(sqlite3_open(dbFile.path, &db) == SQLITE_OK)
        var statements = [
            #"CREATE TABLE Category (id INTEGER PRIMARY KEY, "name" TEXT NOT NULL, "order" INT DEFAULT 0 NOT NULL, is_default INT DEFAULT 0 NOT NULL);"#,
            #"INSERT INTO Category VALUES (1, 'Default', 0, 1), (2, '追更漫画', 1, 0);"#,
            #"CREATE TABLE "Source" (id BIGINT NOT NULL, "name" TEXT NOT NULL);"#,
            #"INSERT INTO "Source" VALUES (2499283573021220255, '栞漫画站');"#,
            #"CREATE TABLE Repo (id INTEGER PRIMARY KEY, meta_url TEXT NOT NULL, base_url TEXT NOT NULL, deleted INT DEFAULT 0 NOT NULL);"#,
            #"INSERT INTO Repo VALUES (1, 'https://github.com/keiyoushi/extensions/raw/repo/index.pb', 'https://raw.githubusercontent.com/keiyoushi/extensions/repo', 0);"#,
            #"CREATE TABLE Manga (id INTEGER PRIMARY KEY, url TEXT NOT NULL, real_url TEXT, title TEXT NOT NULL, in_library INT NOT NULL, "source" BIGINT NOT NULL);"#,
            #"INSERT INTO Manga VALUES (10, '/manga/shiori-tmb', 'https://example.org/manga/shiori-tmb', 'Tachimanga 迁移作品', 1, 2499283573021220255);"#,
            #"INSERT INTO Manga VALUES (11, '/manga/not-fav', NULL, '未收藏浏览记录', 0, 2499283573021220255);"#,
            #"INSERT INTO Manga VALUES (12, '/local/book', NULL, '本地源跳过', 1, 0);"#,
            #"CREATE TABLE Chapter (id INTEGER PRIMARY KEY, url TEXT NOT NULL, real_url TEXT, "name" TEXT NOT NULL, "read" INT NOT NULL, last_page_read INT NOT NULL, page_count INT NOT NULL, last_read_at BIGINT NOT NULL, fetched_at BIGINT NOT NULL, date_upload BIGINT NOT NULL, manga INT NOT NULL);"#,
            #"INSERT INTO Chapter VALUES (101, '/manga/shiori-tmb/ch-1', NULL, '第1话', 1, 18, 18, 1765000000, 1765000000, 1764000000, 10);"#,
            #"INSERT INTO Chapter VALUES (102, '/manga/shiori-tmb/ch-2', NULL, '第2话', 0, 5, 24, 1766000000, 1766000000, 1765500000, 10);"#,
            #"CREATE TABLE CategoryManga (id INTEGER PRIMARY KEY, category INT NOT NULL, manga INT NOT NULL);"#,
            #"INSERT INTO CategoryManga VALUES (1, 2, 10);"#,
            #"CREATE TABLE History (id INTEGER PRIMARY KEY, manga_id INT NOT NULL, last_chapter_id INT NOT NULL, last_read_at BIGINT NOT NULL, is_delete INT DEFAULT 0 NOT NULL);"#,
            #"INSERT INTO History VALUES (1, 10, 102, 1766000000, 0);"#
        ]
        switch schema {
        case .full:
            statements.append("INSERT INTO History VALUES (2, 10, 101, 1766100000, 1);")
        case .libraryOnly:
            statements += ["DROP TABLE Chapter;", "DROP TABLE History;"]
        case .invalidChapter:
            statements.append("ALTER TABLE Chapter DROP COLUMN manga;")
        case .compact:
            statements += [
                "ALTER TABLE Chapter DROP COLUMN page_count;",
                "ALTER TABLE Chapter DROP COLUMN real_url;",
                "ALTER TABLE Chapter DROP COLUMN last_read_at;",
                "ALTER TABLE History DROP COLUMN is_delete;",
                "ALTER TABLE Manga DROP COLUMN real_url;"
            ]
        }
        for sql in statements {
            precondition(sqlite3_exec(db, sql, nil, nil, nil) == SQLITE_OK)
        }
        sqlite3_close(db)
        let dbBytes = try Data(contentsOf: dbFile)

        let innerZip = try Archive(accessMode: .create, pathEncoding: nil)
        try innerZip.addEntry(with: "tachimanga.db", type: .file, uncompressedSize: Int64(dbBytes.count), provider: { pos, size in
            dbBytes.subdata(in: Int(pos)..<(Int(pos) + size))
        })
        guard let innerData = innerZip.data else { fatalError("missing inner zip data") }

        let metaData = Data(#"{"name":"Tachimanga Backup","createAt":1766000000,"version":1}"#.utf8)
        let outerZip = try Archive(accessMode: .create, pathEncoding: nil)
        try outerZip.addEntry(with: "meta.json", type: .file, uncompressedSize: Int64(metaData.count), provider: { pos, size in
            metaData.subdata(in: Int(pos)..<(Int(pos) + size))
        })
        try outerZip.addEntry(with: "contents.zip", type: .file, uncompressedSize: Int64(innerData.count), provider: { pos, size in
            innerData.subdata(in: Int(pos)..<(Int(pos) + size))
        })
        guard let tmbBytes = outerZip.data else { fatalError("missing outer tmb data") }

        if schema == .invalidChapter {
            do {
                _ = try MihonBackupImporter.parseIfSupported(tmbBytes)
                fatalError("Malformed chapter table silently discarded")
            } catch CommunityMacBackup.Failure.invalid { return }
        }
        guard let parsed = try MihonBackupImporter.parseIfSupported(tmbBytes) else {
            fatalError("Failed to recognize Tachimanga .tmb backup")
        }
        precondition(parsed.format == .tachimangaTMB)
        precondition(parsed.repositoryURLs == [MihonRuntimeConfig.keiyoushiRepoURL])
        precondition(parsed.snapshot.books.count == 1)
        let book = parsed.snapshot.books[0]
        precondition(book.id.sourceID == "mihon.2499283573021220255" && book.id.mangaKey == "/manga/shiori-tmb" && book.sourceName == "栞漫画站")
        precondition(parsed.snapshot.categories.count == 1 && parsed.snapshot.categories[0].name == "追更漫画" && parsed.snapshot.categories[0].members == [book.id])
        if schema == .libraryOnly {
            precondition(parsed.snapshot.progress.isEmpty && parsed.snapshot.recent == nil)
            return
        }
        precondition(parsed.snapshot.progress.count == 2)
        precondition(parsed.catalogues[book.id] == ["/manga/shiori-tmb/ch-1", "/manga/shiori-tmb/ch-2"])
        let resume = parsed.snapshot.progress.first { $0.chapterKey.hasSuffix("ch-2") }
        precondition(resume?.pageIndex == 5 && resume?.pageCount == (schema == .compact ? nil : 24))
        precondition(resume?.dateRead == Date(timeIntervalSince1970: 1766000000))
        precondition(parsed.snapshot.recent?.count == 1 && parsed.snapshot.recent?[0].chapterKey == "/manga/shiori-tmb/ch-2")

        // Confirm lossless Shiori .aib export/decode compatibility
        let aibBytes = try parsed.snapshot.encodeAIB(appVersion: "2.6.0")
        let decodedAIB = try CommunityMacBackup.decodeIfSupported(aibBytes)
        precondition(decodedAIB?.books == parsed.snapshot.books && decodedAIB?.progress.count == 2)
    }

    private static func verifyMihonProtoBackupImport() throws {
        func pbVarint(_ value: UInt64) -> Data {
            var v = value
            var out = Data()
            while v >= 0x80 {
                out.append(UInt8((v & 0x7F) | 0x80))
                v >>= 7
            }
            out.append(UInt8(v))
            return out
        }
        func pbTag(_ field: Int, _ wire: Int) -> Data { pbVarint(UInt64((field << 3) | wire)) }
        func pbBytes(_ field: Int, _ payload: Data) -> Data { pbTag(field, 2) + pbVarint(UInt64(payload.count)) + payload }
        func pbString(_ field: Int, _ str: String) -> Data { pbBytes(field, Data(str.utf8)) }
        func pbInt(_ field: Int, _ val: UInt64) -> Data { pbTag(field, 0) + pbVarint(val) }

        let ch1 = pbString(1, "/manga/proto-work/ch-1") + pbString(2, "第1话") + pbInt(4, 1) + pbInt(6, 12) + pbInt(11, 1766000000000)
        let ch2 = pbString(1, "/manga/proto-work/ch-2") + pbString(2, "第2话") + pbInt(4, 0) + pbInt(6, 7) + pbInt(11, 1766100000000)
        let ch3 = pbString(1, "/manga/proto-work/ch-3") + pbString(2, "第3话") + pbInt(4, 0) + pbInt(6, 0) + pbInt(11, 1766200000000)
        let hist = pbString(1, "/manga/proto-work/ch-2") + pbInt(2, 1766100000000)
        let manga = pbInt(1, 2499283573021220255)
            + pbString(2, "/manga/proto-work")
            + pbString(3, "Mihon Protobuf 作品")
            + pbBytes(16, ch1)
            + pbBytes(16, ch2)
            + pbBytes(16, ch3)
            + pbBytes(17, pbVarint(0)) // packed category index 0
            + pbInt(100, 1)
            + pbInt(103, 5) // Webtoon viewer_flags -> Shiori viewer 4
            + pbBytes(104, hist)
        let cat = pbString(1, "条漫精选") + pbInt(2, 0)
        let src = pbString(1, "栞漫画站") + pbInt(2, 2499283573021220255)
        let repo = pbString(1, "https://raw.githubusercontent.com/keiyoushi/extensions/repo") + pbString(2, "Keiyoushi")

        let rootProto = pbBytes(1, manga) + pbBytes(2, cat) + pbBytes(101, src) + pbBytes(106, repo)
        let gzBytes = try gzipCompress(rootProto)

        guard let parsed = try MihonBackupImporter.parseIfSupported(gzBytes) else {
            fatalError("Failed to recognize Mihon .tachibk backup")
        }
        precondition(parsed.format == .mihonProto)
        precondition(parsed.repositoryURLs == [MihonRuntimeConfig.keiyoushiRepoURL])
        precondition(parsed.snapshot.books.count == 1)
        let book = parsed.snapshot.books[0]
        precondition(book.id.sourceID == "mihon.2499283573021220255" && book.viewer == 4 && book.title == "Mihon Protobuf 作品")
        precondition(parsed.snapshot.categories.map(\.name) == ["条漫精选"])
        precondition(parsed.snapshot.progress.count == 2 && parsed.snapshot.recent?.count == 1)
        precondition(parsed.catalogues[book.id] == [
            "/manga/proto-work/ch-1",
            "/manga/proto-work/ch-2",
            "/manga/proto-work/ch-3"
        ])

        let aibBytes = try parsed.snapshot.encodeAIB(appVersion: "2.6.0")
        let decodedAIB = try CommunityMacBackup.decodeIfSupported(aibBytes)
        precondition(decodedAIB?.books == parsed.snapshot.books && decodedAIB?.progress.count == 2)

        func snapshot(_ proto: Data) throws -> CommunityMacBackup {
            guard let result = try MihonBackupImporter.parseIfSupported(gzipCompress(proto)) else {
                fatalError("Expected a Mihon backup")
            }
            return result.snapshot
        }
        let identity = pbInt(1, 2499283573021220255) + pbString(2, "/manga/proto-work")
        let sparse = pbString(1, "Reading") + pbInt(2, 7)
        let single = try snapshot(pbBytes(1, identity + pbInt(17, 7)) + pbBytes(2, sparse))
        precondition(single.categories.first?.members == [book.id], "Single category lost its explicit order")
        let renamedOrder = pbString(1, "ＲＥＡＤＩＮＧ") + pbInt(2, 42)
        let replay = try snapshot(pbBytes(1, identity + pbInt(17, 42)) + pbBytes(2, renamedOrder))
        var shelf = CommunityLibraryCategories()
        for (index, backup) in [single, replay].enumerated() {
            let actions = backup.categories.map {
                CommunityLibraryCategories.MissingCategory(id: $0.id, name: $0.name, canCreate: true, members: Set($0.members))
            }
            let result = try CommunityMacBackup.mergingShelf(works: [book.id], index: shelf, actions: actions)
            precondition(result.categories == (index == 0 ? 1 : 0), "Replay created a duplicate category")
            precondition(result.memberships == (index == 0 ? 1 : 0))
            shelf = result.index
        }
        precondition(shelf.categories.map(\.name) == ["Reading"])

        let emptySlot = pbBytes(2, Data())
        let fallback = try snapshot(pbBytes(1, identity + pbInt(17, 1)) + emptySlot + pbBytes(2, cat))
        precondition(fallback.categories.first?.members == [book.id])
        var oversized = Data()
        for idx in 0...CommunityMacBackup.maxCategories {
            oversized.append(pbBytes(2, pbString(1, "Shelf \(idx)")))
        }
        do {
            _ = try snapshot(oversized)
            fatalError("Oversized backup was silently truncated")
        } catch CommunityMacBackup.Failure.tooLarge {}

        // One work split across records: chapter details and history need not be in the same row.
        let later = pbString(1, "/manga/proto-work/ch-2") + pbInt(2, 1766200000000)
        let finished = pbString(1, "/manga/proto-work/ch-2") + pbInt(4, 1)
        let split = identity + pbInt(17, 7) + pbBytes(16, finished) + pbBytes(104, later)
        let other = pbInt(1, 2499283573021220255) + pbString(2, "/other") + pbBytes(17, pbVarint(8))
        let alias = pbString(1, "ＲＥＡＤＩＮＧ") + pbInt(2, 8)
        let categories = pbBytes(2, alias) + pbBytes(2, cat) + pbBytes(2, sparse)
        let rows = pbBytes(1, split) + pbBytes(1, other) + pbBytes(1, split)
        for payload in [pbBytes(1, manga) + rows, rows + pbBytes(1, manga)] {
            let merged = try snapshot(payload + categories)
            precondition(merged.books.count == 2 && merged.progress.count == 2)
            precondition(merged.categories.map(\.name) == ["条漫精选", "Reading"])
            precondition(merged.categories[0].members == [book.id])
            precondition(merged.categories[1].members == merged.books.map(\.id))
            let latest = Date(timeIntervalSince1970: 1766200000)
            precondition(merged.recent?.count == 1 && merged.recent?.first?.date == latest)
            precondition(merged.recent?.first?.title == "第2话")
            let progress = merged.progress.first { $0.chapterKey.hasSuffix("ch-2") }
            precondition(progress?.completed == true && progress?.dateRead == latest)
            let roundTrip = try CommunityMacBackup.decodeIfSupported(merged.encodeAIB(appVersion: "2.6.1"))
            precondition(roundTrip?.categories == merged.categories)
        }
        print("PASS: sparse category order, normalized memberships and split work progress/history")
    }

    private static func gzipCompress(_ input: Data) throws -> Data {
        var stream = z_stream()
        guard deflateInit2_(&stream, Z_DEFAULT_COMPRESSION, Z_DEFLATED, 15 + 16, 8, Z_DEFAULT_STRATEGY, ZLIB_VERSION, Int32(MemoryLayout<z_stream>.size)) == Z_OK else {
            fatalError("deflateInit2 failed")
        }
        defer { deflateEnd(&stream) }
        var out = Data()
        let chunkSize = 16 * 1024
        var buf = [UInt8](repeating: 0, count: chunkSize)
        input.withUnsafeBytes { rawIn in
            stream.next_in = UnsafeMutablePointer(mutating: rawIn.bindMemory(to: Bytef.self).baseAddress!)
            stream.avail_in = uInt(input.count)
            while true {
                let rc: Int32 = buf.withUnsafeMutableBufferPointer { bp in
                    stream.next_out = bp.baseAddress
                    stream.avail_out = uInt(chunkSize)
                    return deflate(&stream, Z_FINISH)
                }
                let have = chunkSize - Int(stream.avail_out)
                if have > 0 { out.append(buf, count: have) }
                if rc == Z_STREAM_END { break }
                precondition(rc == Z_OK)
            }
        }
        return out
    }
}
