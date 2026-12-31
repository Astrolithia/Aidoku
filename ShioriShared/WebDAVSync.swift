import Combine
import Foundation

@MainActor
final class WebDAVSync: ObservableObject {
    static let shared = WebDAVSync()
    struct Account: Codable {
        let id: UUID
        let endpoint: DAVEndpoint
        var automatic = false
        var lastSync: Date?
        var verification: DAVClient.Verification?
        var pendingSources: [String] = []

        init(
            id: UUID,
            endpoint: DAVEndpoint,
            automatic: Bool = false,
            lastSync: Date? = nil,
            verification: DAVClient.Verification? = nil,
            pendingSources: [String] = []
        ) {
            self.id = id
            self.endpoint = endpoint
            self.automatic = automatic
            self.lastSync = lastSync
            self.verification = verification
            self.pendingSources = pendingSources
        }

        enum CodingKeys: String, CodingKey {
            case id, endpoint, automatic, lastSync, verification, pendingSources
        }

        init(from decoder: Decoder) throws {
            let container = try decoder.container(keyedBy: CodingKeys.self)
            id = try container.decode(UUID.self, forKey: .id)
            endpoint = try container.decode(DAVEndpoint.self, forKey: .endpoint)
            automatic = try container.decodeIfPresent(Bool.self, forKey: .automatic) ?? false
            lastSync = try container.decodeIfPresent(Date.self, forKey: .lastSync)
            verification = try container.decodeIfPresent(DAVClient.Verification.self, forKey: .verification)
            pendingSources = try container.decodeIfPresent([String].self, forKey: .pendingSources) ?? []
        }
    }
    private struct Pending {
        let revision: DAVClient.Revision?
        let plan: DAVPlan
    }
    @Published private(set) var account: Account?
    @Published private(set) var busy = false
    @Published private(set) var installingSources = false
    @Published private(set) var sourceSyncProgress: (completed: Int, total: Int)?
    @Published private(set) var sourceSyncFailures: [String: String] = [:]
    @Published private(set) var message: String?
    @Published private(set) var diagnostics: String?
    @Published private(set) var failed = false
    @Published private(set) var offersInitialization = false
    @Published private var pending: Pending?
    var preview: DAVPlan? { pending?.plan }
    var missingSyncedSources: [String] {
        guard let account else { return [] }
        return account.pendingSources.filter { !CommunitySourceLoader.isInstalled($0) }
    }
    var canMigrate: Bool {
        readers.isEmpty && !busy && !installingSources && pending == nil && !CommunityLocalBackups.shared.busy
    }
    private var readers: Set<UUID> = []
    private var scheduled: Task<Void, Never>?
    private var sourceInstallTask: Task<Void, Never>?
    private let vault = LocalKeychainStore(service: CommunityAppIdentity.bundleIdentifier + ".webdav.v1", label: "Shiori WebDAV")
    private let accountKey = "community.webdav.account.v1"

    private init() {
        if let saved = UserDefaults.standard.data(forKey: accountKey) {
            account = try? PropertyListDecoder().decode(Account.self, from: saved)
        }
    }

    private func save(_ updated: Account) throws {
        let data = try PropertyListEncoder().encode(updated)
        UserDefaults.standard.set(data, forKey: accountKey)
        account = updated
    }

    private func baselineURL(_ account: Account) throws -> URL {
        try CommunityMacStorage.root().appendingPathComponent("WebDAV", isDirectory: true)
            .appendingPathComponent(account.id.uuidString + ".plist")
    }

    private func client(_ account: Account) async throws -> DAVClient {
        guard let secret = try await vault.value(for: account.id) else { throw DAVFailure.auth }
        let endpoint = try DAVEndpoint(address: account.endpoint.directory.absoluteString, username: account.endpoint.username)
        guard endpoint == account.endpoint else { throw DAVFailure.address }
        return try DAVClient(endpoint, password: secret)
    }

    func connect(address: String, username: String, password: String) {
        perform {
            let endpoint = try DAVEndpoint(address: address, username: username)
            if let current = self.account, current.endpoint != endpoint { throw DAVFailure.address }
            let previous = self.account
            var link = previous ?? Account(id: UUID(), endpoint: endpoint)
            let client: DAVClient
            if password.isEmpty { client = try await self.client(link) }
            else { client = try DAVClient(endpoint, password: password) }
            // Check credentials before replacing a working password. Keep the link if
            // only the write test fails, so diagnostics/manual initialization are available.
            let revision = try await client.test()
            if !password.isEmpty { try await self.vault.save(password, for: link.id) }
            link.verification = nil
            do { try self.save(link) }
            catch {
                if previous == nil { try? await self.vault.forget(link.id) }
                throw error
            }
            if endpoint.isJianguoyun { try await self.diagnose(client, account: link, after: revision) }
            else { self.message = "连接成功，已保存到钥匙串。测试未写入云端。" }
        }
    }

    func testWrite() {
        guard let account, pending == nil else { return }
        perform {
            let client = try await self.client(account)
            let revision = try await client.test()
            try await self.diagnose(client, account: account, after: revision)
        }
    }

    private func diagnose(_ client: DAVClient, account: Account, after revision: DAVClient.Revision?) async throws {
        var report = DAVClient.Diagnostics()
        defer { diagnostics = report.text }
        do {
            var updated = account
            updated.verification = try await client.diagnose(&report, after: revision)
            try save(updated)
            if updated.verification?.creation == false {
                message = "已有文件可用排他锁更新，自动首建未通过。未上传书库。"
            } else {
                message = "安全写入检测通过。未上传书库，请预览后确认同步。"
            }
        } catch {
            report.failure(error)
            throw error
        }
    }

    func disconnect() {
        guard let account else { return }
        sourceInstallTask?.cancel()
        sourceInstallTask = nil
        installingSources = false
        sourceSyncProgress = nil
        sourceSyncFailures = [:]
        perform {
            var paused = account
            paused.automatic = false
            paused.pendingSources = []
            try self.save(paused)
            let url = try self.baselineURL(account)
            try await self.vault.forget(account.id)
            if FileManager.default.fileExists(atPath: url.path) { try FileManager.default.removeItem(at: url) }
            UserDefaults.standard.removeObject(forKey: self.accountKey)
            self.account = nil
            self.message = "已断开并清除本机凭据。云端文件与本机书库均保留。"
        }
    }

    func setAutomatic(_ enabled: Bool) {
        guard !busy, var account, account.lastSync != nil else { return }
        scheduled?.cancel()
        account.automatic = enabled
        do { try save(account) } catch { report(error) }
    }

    func reader(_ id: UUID, active: Bool) {
        if active { readers.insert(id) } else { readers.remove(id) }
    }

    func handleLocalSourceChange(sourceID: String?) {
        guard let sourceID, let account, account.pendingSources.contains(sourceID),
              CommunitySourceLoader.isInstalled(sourceID) else { return }
        recordInstalledSource(sourceID, for: account, expectedLibraryID: nil)
    }

    func schedule(_ device: DAVDevice) {
        guard account?.automatic == true, pending == nil, readers.isEmpty, !busy, !installingSources else { return }
        scheduled?.cancel()
        scheduled = Task {
            do {
                try await Task.sleep(for: .seconds(2))
                for _ in 0..<30 where busy || installingSources || CommunityLocalBackups.shared.busy {
                    try await Task.sleep(for: .seconds(1))
                }
                try Task.checkCancellation()
                guard account?.automatic == true, !busy, !installingSources, pending == nil, readers.isEmpty else { return }
                sync(device, automatic: true)
            } catch { /* Superseded by a newer trigger. */ }
        }
    }

    func dismissPreview() {
        guard !busy else { return }
        pending = nil
        message = nil
    }

    func sync(_ device: DAVDevice, automatic: Bool = false) {
        guard let account else { return }
        device.updates.pauseBackgroundBackfill()
        perform {
            let connection = try await self.client(account)
            let revision = try await connection.read()
            let baseline: DAVDocument?
            if account.lastSync != nil {
                let url = try self.baselineURL(account)
                guard let data = try? Data(contentsOf: url), let stored = try? DAVDocument.decode(data) else { throw DAVFailure.localData }
                baseline = stored
            } else { baseline = nil }
            try self.checkIdle()
            let local = try device.capture()
            let plan = try DAVPlan(local: local, base: baseline, remote: revision?.document)
            let attempt = Pending(revision: revision, plan: plan)
            if !automatic || plan.needsReview {
                self.pending = attempt
                self.message = automatic ? "检测到冲突或清空操作，请先检查差异。" : nil
                return
            }
            try await self.commit(attempt, account: account, connection: connection, device: device)
        }
    }

    func confirm(_ device: DAVDevice) {
        guard let account, let attempt = pending else { return }
        device.updates.pauseBackgroundBackfill()
        perform {
            let connection = try await self.client(account)
            try await self.commit(attempt, account: account, connection: connection, device: device)
        }
    }

    private func checkIdle() throws {
        guard readers.isEmpty, !CommunityLocalBackups.shared.busy else { throw DAVFailure.busy }
    }

    private func commit(_ attempt: Pending, account: Account, connection: DAVClient, device: DAVDevice) async throws {
        try checkIdle()
        let plan = attempt.plan
        let archive = try baselineURL(account)
        try FileManager.default.createDirectory(at: archive.deletingLastPathComponent(), withIntermediateDirectories: true)
        let apply: @MainActor () async throws -> Void = {
            guard self.readers.isEmpty, try device.capture() == plan.local else { throw DAVFailure.localChanged }
            let verification: DAVClient.Verification?
            do {
                verification = try await connection.publish(plan, against: attempt.revision, verified: account.verification)
            } catch DAVFailure.changed where account.endpoint.isJianguoyun && attempt.revision == nil && account.lastSync == nil {
                // Another device may have won the initial MOVE. Never replay the
                // previous confirmation against a newly discovered library.
                guard let latest = try await connection.read() else { throw DAVFailure.changed }
                guard self.readers.isEmpty, try device.capture() == plan.local else { throw DAVFailure.localChanged }
                let merged = try DAVPlan(local: plan.local, base: nil, remote: latest.document)
                self.pending = Pending(revision: latest, plan: merged)
                self.message = "云端已有新的同步文件，已重新合并。请检查最新预览并再次确认。"
                return
            }
            // While PUT was in flight the reader, another window, or an import could have changed the device.
            guard self.readers.isEmpty, try device.capture() == plan.local else { throw DAVFailure.localChanged }
            if plan.downloads { try device.install(plan) }
            let installed = try device.capture()
            let baseline = plan.target.projectedBaseline(for: installed)
            let installedSources = installed.sourceIDs
            try baseline.encoded().write(to: archive, options: .atomic)
            let remainingSources = plan.target.shelf.sources.filter { !installedSources.contains($0) }
            var saved = account
            saved.verification = verification
            saved.lastSync = .now
            saved.pendingSources = remainingSources
            try self.save(saved)
            self.sourceSyncFailures = [:]
            // Also retry missing artwork and chapter catalogues on a no-op sync, not during preview or a failed commit.
            device.library.refreshMissingCovers(overrides: device.covers)
            device.updates.scheduleMissingCataloguesBackfill(in: device.library)
            if remainingSources.isEmpty {
                self.message = "同步完成 · \(plan.target.shelf.books.count) 部作品，\(plan.target.shelf.categories.count) 个分类，\(plan.target.shelf.sources.count) 个书源。"
            } else {
                self.message = "同步完成 · \(plan.target.shelf.books.count) 部作品，正在补装 \(remainingSources.count) 个同步书源…"
                self.startSourceInstall(device: device, account: saved, expectedLibraryID: baseline.libraryID)
            }
        }
        if plan.downloadsCoreData {
            try await CommunityLocalBackups.shared.protect(library: device.library, history: device.history, covers: device.covers, apply: apply)
        } else {
            try await apply()
        }
    }

    func installMissingSources(_ device: DAVDevice) {
        guard !busy, !installingSources, let account else { return }
        // Reconcile any sources the user already installed manually before fetching the catalog.
        for sourceID in account.pendingSources where CommunitySourceLoader.isInstalled(sourceID) {
            recordInstalledSource(sourceID, for: account, expectedLibraryID: nil)
        }
        guard let current = self.account, !current.pendingSources.isEmpty else {
            sourceSyncFailures = [:]
            message = "同步清单中的书源已全部安装。"
            failed = false
            device.library.refreshMissingCovers(overrides: device.covers)
            device.updates.scheduleMissingCataloguesBackfill(in: device.library)
            return
        }
        startSourceInstall(device: device, account: current, expectedLibraryID: nil)
    }

    private func startSourceInstall(device: DAVDevice, account: Account, expectedLibraryID: UUID?) {
        let targets = account.pendingSources.filter { !CommunitySourceLoader.isInstalled($0) }
        guard !targets.isEmpty else { return }
        sourceInstallTask?.cancel()
        installingSources = true
        sourceSyncProgress = (0, targets.count)
        sourceSyncFailures = [:]
        failed = false
        let accountID = account.id
        sourceInstallTask = Task {
            defer {
                installingSources = false
                sourceSyncProgress = nil
                sourceInstallTask = nil
            }
            let catalog: CommunitySourceCatalog
            do {
                catalog = try await CommunitySourceLoader.fetchCatalog()
            } catch {
                guard !Task.isCancelled, self.account?.id == accountID else { return }
                failed = true
                message = "无法获取社区书源目录，请联网后点击「补装缺失书源」重试。"
                return
            }
            let entries = Dictionary(catalog.sources.map { ($0.id, $0) }, uniquingKeysWith: { first, _ in first })
            var installedCount = 0
            for (index, sourceID) in targets.enumerated() {
                guard !Task.isCancelled, let currentAccount = self.account, currentAccount.id == accountID else { return }
                if CommunitySourceLoader.isInstalled(sourceID) {
                    recordInstalledSource(sourceID, for: currentAccount, expectedLibraryID: expectedLibraryID)
                    device.library.refreshMissingCovers(overrides: device.covers, installedSource: sourceID)
                    device.updates.scheduleMissingCataloguesBackfill(in: device.library, sourceID: sourceID, clearFailures: true)
                    installedCount += 1
                } else if let entry = entries[sourceID] {
                    do {
                        _ = try await CommunitySourceLoader.installIfNeeded(
                            downloadPath: entry.downloadURL,
                            sourceID: sourceID,
                            fromSync: true
                        )
                        guard !Task.isCancelled, let latestAccount = self.account, latestAccount.id == accountID else { return }
                        recordInstalledSource(sourceID, for: latestAccount, expectedLibraryID: expectedLibraryID)
                        device.library.refreshMissingCovers(overrides: device.covers, installedSource: sourceID)
                        device.updates.scheduleMissingCataloguesBackfill(in: device.library, sourceID: sourceID, clearFailures: true)
                        installedCount += 1
                    } catch {
                        if !Task.isCancelled {
                            sourceSyncFailures[sourceID] = "下载或校验失败，可重试"
                        }
                    }
                } else {
                    sourceSyncFailures[sourceID] = "社区目录未收录，请手动安装"
                }
                sourceSyncProgress = (index + 1, targets.count)
            }
            guard !Task.isCancelled, self.account?.id == accountID else { return }
            let remaining = missingSyncedSources
            if remaining.isEmpty {
                failed = false
                message = installedCount > 0
                    ? "已补装 \(installedCount) 个同步书源，并开始补全作品封面。"
                    : "同步清单中的书源已全部就绪。"
            } else {
                failed = true
                message = installedCount > 0
                    ? "已补装 \(installedCount) 个书源，另有 \(remaining.count) 个待补装。"
                    : "有 \(remaining.count) 个同步书源未能自动安装，请在下方查看原因或重试。"
            }
        }
    }

    private func recordInstalledSource(_ sourceID: String, for account: Account, expectedLibraryID: UUID?) {
        if let url = try? baselineURL(account),
           let data = try? Data(contentsOf: url),
           var baseline = try? DAVDocument.decode(data),
           expectedLibraryID == nil || baseline.libraryID == expectedLibraryID {
            if !baseline.shelf.sourceIDs.contains(sourceID) {
                baseline.shelf.sources.append(sourceID)
                baseline.removedSources.remove(sourceID)
                if (try? baseline.shelf.normalize()) != nil,
                   let encoded = try? baseline.encoded() {
                    try? encoded.write(to: url, options: .atomic)
                }
            }
        }
        if var latest = self.account, latest.id == account.id {
            latest.pendingSources.removeAll { $0 == sourceID }
            try? save(latest)
        }
        sourceSyncFailures[sourceID] = nil
    }

    private func perform(_ operation: @escaping @MainActor () async throws -> Void) {
        guard !busy, !installingSources else { return }
        scheduled?.cancel()
        pending = nil
        busy = true
        message = nil
        failed = false
        offersInitialization = false
        diagnostics = nil
        Task {
            defer { busy = false }
            do { try await operation() } catch { report(error) }
        }
    }

    private func report(_ error: Error) {
        failed = true
        if var updated = account, updated.verification != nil {
            updated.verification = nil
            try? save(updated)
        }
        // Never display transport errors verbatim: they can contain a private server address.
        switch error {
        case let known as DAVFailure: message = known.localizedDescription
        case let known as DAVWriteFailure:
            if case .initialization = known, let account, account.lastSync == nil { offersInitialization = true }
            message = known.localizedDescription
        case let known as LocalKeychainStore.Failure: message = known.localizedDescription
        case let known as CommunityLocalBackups.Failure: message = known.localizedDescription
        case is URLError: message = "无法连接 WebDAV，请检查网络、证书和服务器地址后重试。"
        default: message = "未完成同步。请检查同步文件、本机数据和存储空间后重试。"
        }
    }
}
