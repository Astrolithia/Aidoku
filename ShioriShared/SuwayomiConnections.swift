import Foundation
import Observation

/// A saved login belongs to one entry. The other entry can use it without copying
/// it to another keychain item. Pausing either entry never deletes the other's login.
@MainActor @Observable
final class SuwayomiConnections {
    static let shared = SuwayomiConnections()
    typealias Account = ReadingServerClient.Account
    enum Entry: String { case runtime, library }
    enum Status: String {
        case unknown = "Mihon"
        case disconnected = "未连接"
        case unavailable = "服务器不可达"
        case authentication = "请重新登录"
        case syncFailed = "同步失败"
        case ready = "在线"
    }
    struct Login {
        let account: Account
        let owner: Entry
    }

    private let runtimeStore: MihonRuntimeAccountStore
    private let libraryStore: ReadingServerAccountStore
    private let defaults: UserDefaults
    private(set) var status: Status = .unknown
    private(set) var runtime: MihonExtensionClient?
    private(set) var librarySession: Account?
    private(set) var runtimeOwner: Entry?
    private(set) var revision = 0

    init(runtimeStore: MihonRuntimeAccountStore = .init(),
         libraryStore: ReadingServerAccountStore = .init(service: .suwayomi),
         defaults: UserDefaults = .standard) {
        self.runtimeStore = runtimeStore
        self.libraryStore = libraryStore
        self.defaults = defaults
    }

    private func key(_ entry: Entry) -> String { "suwayomi.paused.\(entry.rawValue)" }
    func isPaused(_ entry: Entry) -> Bool { defaults.bool(forKey: key(entry)) }

    func savedLogin(for entry: Entry) async throws -> Login? {
        let other: Entry = entry == .runtime ? .library : .runtime
        for owner in [entry, other] {
            let saved: Account?
            switch owner {
            case .runtime: saved = try await runtimeStore.load()
            case .library: saved = try await libraryStore.load()
            }
            if let saved {
                _ = try saved.root(for: .suwayomi)
                return Login(account: saved, owner: owner)
            }
        }
        return nil
    }

    func restoreRuntime() async throws -> MihonExtensionClient? {
        if let runtime { return runtime }
        guard !isPaused(.runtime) else { status = .disconnected; return nil }
        let before = revision
        let login = try await savedLogin(for: .runtime)
        guard before == revision, !isPaused(.runtime) else { return runtime }
        guard let login else { status = .disconnected; return nil }
        let client = try MihonExtensionClient(account: login.account)
        activate(client, owner: login.owner)
        return client
    }

    private func activate(_ client: MihonExtensionClient, owner: Entry?) {
        runtime = client
        runtimeOwner = owner
        status = .unknown
        MihonRuntimeActiveOrigin.update(account: client.account)
        revision += 1
    }

    func connectRuntime(_ client: MihonExtensionClient, remember: Bool, owner: Entry? = nil) async throws {
        if remember { try await runtimeStore.save(client.account) }
        defaults.removeObject(forKey: key(.runtime))
        activate(client, owner: remember ? .runtime : owner)
    }

    func connectLibrary(_ account: Account, remember: Bool) async throws {
        if remember { try await libraryStore.save(account) }
        defaults.removeObject(forKey: key(.library))
        librarySession = account
        if remember, runtime == nil, !isPaused(.runtime) {
            _ = try? await restoreRuntime()
        }
    }

    func disconnect(_ entry: Entry, forget: Bool = false) async throws {
        if forget {
            switch entry {
            case .runtime: try await runtimeStore.forget()
            case .library: try await libraryStore.forget()
            }
        }
        defaults.set(true, forKey: key(entry))
        revision += 1
        switch entry {
        case .runtime:
            runtime = nil
            runtimeOwner = nil
            status = .disconnected
            MihonRuntimeActiveOrigin.clear()
        case .library:
            librarySession = nil
        }
    }

    func update(_ newStatus: Status, for client: MihonExtensionClient) {
        guard runtime?.connectionID == client.connectionID else { return }
        status = newStatus
    }

    var browseLabel: String {
        switch status {
        case .ready, .unknown: "Mihon"
        default: status.rawValue
        }
    }
    var needsAttention: Bool { status != .ready && status != .unknown }
}
