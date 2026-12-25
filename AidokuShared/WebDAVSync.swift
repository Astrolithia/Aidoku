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
    }
    private struct Pending {
        let revision: DAVClient.Revision?
        let plan: DAVPlan
    }
    @Published private(set) var account: Account?
    @Published private(set) var busy = false
    @Published private(set) var message: String?
    @Published private(set) var failed = false
    @Published private(set) var offersInitialization = false
    @Published private var pending: Pending?
    var preview: DAVPlan? { pending?.plan }
    private var readers: Set<UUID> = []
    private var scheduled: Task<Void, Never>?
    private let vault = LocalKeychainStore(service: CommunityAppIdentity.bundleIdentifier + ".webdav.v1", label: "Aidoku WebDAV")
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
            // Editing the server or user always requires disconnecting and re-entering credentials.
            if let current = self.account {
                guard endpoint == current.endpoint else { throw DAVFailure.address }
                if password.isEmpty {
                    try await self.client(current).test()
                } else {
                    try await DAVClient(endpoint, password: password).test()
                    try await self.vault.save(password, for: current.id)
                }
            } else {
                try await DAVClient(endpoint, password: password).test()
                let link = Account(id: UUID(), endpoint: endpoint)
                try await self.vault.save(password, for: link.id)
                do { try self.save(link) }
                catch { try? await self.vault.forget(link.id); throw error }
            }
            self.message = "连接成功，已保存到钥匙串。测试未写入云端。"
        }
    }

    func testWrite() {
        guard let account else { return }
        perform {
            let client = try await self.client(account)
            let method = try await client.testWrite()
            let label = switch method {
            case .conditions: "强 ETag 和条件写入"
            case .lock: "WebDAV 排他锁"
            case .conditionalCreate: "条件新建和排他锁更新"
            case .moveCreate: "防覆盖改名新建和排他锁更新"
            }
            self.message = "临时文件测试通过：\(label)。未上传书库，请预览后确认同步。"
        }
    }

    func disconnect() {
        guard let account else { return }
        perform {
            var paused = account
            paused.automatic = false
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

    func schedule(_ device: DAVDevice) {
        guard account?.automatic == true, pending == nil, readers.isEmpty, !busy else { return }
        scheduled?.cancel()
        scheduled = Task {
            do {
                try await Task.sleep(for: .seconds(2))
                for _ in 0..<30 where busy || CommunityLocalBackups.shared.busy {
                    try await Task.sleep(for: .seconds(1))
                }
                try Task.checkCancellation()
                guard account?.automatic == true, !busy, pending == nil, readers.isEmpty else { return }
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
            try await connection.publish(plan, against: attempt.revision)
            // While PUT was in flight the reader, another window, or an import could have changed the device.
            guard self.readers.isEmpty, try device.capture() == plan.local else { throw DAVFailure.localChanged }
            if plan.downloads { try device.install(plan) }
            var baseline = plan.target
            // The local history can have fewer free slots because non-library rows stay private.
            let installed = try device.capture()
            let visible = Set(installed.recent.map(\.syncID))
            baseline.shelf.recent.removeAll { !visible.contains($0.syncID) }
            try baseline.encoded().write(to: archive, options: .atomic)
            var saved = account
            saved.lastSync = .now
            try self.save(saved)
            self.message = "同步完成 · \(plan.target.shelf.books.count) 部作品，\(plan.target.shelf.categories.count) 个分类。"
        }
        if plan.downloads {
            try await CommunityLocalBackups.shared.protect(library: device.library, history: device.history, covers: device.covers, apply: apply)
        } else {
            try await apply()
        }
    }

    private func perform(_ operation: @escaping @MainActor () async throws -> Void) {
        guard !busy else { return }
        scheduled?.cancel()
        pending = nil
        busy = true
        message = nil
        failed = false
        offersInitialization = false
        Task {
            defer { busy = false }
            do { try await operation() } catch { report(error) }
        }
    }

    private func report(_ error: Error) {
        failed = true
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
