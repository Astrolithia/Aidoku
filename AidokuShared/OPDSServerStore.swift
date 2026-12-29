import Combine
import Foundation

@MainActor
final class OPDSServerStore: ObservableObject {
    @Published private(set) var servers: [OPDSSavedServer] = []
    @Published private(set) var isUpdating = false
    private(set) var loadFailed = false
    private let passwords: LocalKeychainStore
    private let isFixture: Bool
    private var fixtureLastServer: String?
    private static let lastServerKey = "opds.lastConnectedServerID"

    init() {
        var fixture = false
#if os(macOS) && DEBUG
        fixture = CommunityShelfFixture.isActive
#endif
        isFixture = fixture
        let bundleID = CommunityAppIdentity.bundleIdentifier
        passwords = LocalKeychainStore(
            service: bundleID + ".opds-password",
            label: "\(CommunityAppIdentity.displayName) · OPDS",
            inMemoryOnly: fixture
        )
        do {
            servers = try JSONDecoder().decode([OPDSSavedServer].self, from: Data(contentsOf: Self.location()))
        } catch let error as CocoaError where error.code == .fileReadNoSuchFile || error.code == .fileNoSuchFile {
            // A clean install has no saved servers.
        } catch {
            loadFailed = true
        }
    }

    var previousServer: OPDSSavedServer? {
        // Users updating from the first saved-server version have no last-server selection yet.
        guard let lastServer else { return servers.count == 1 ? servers.first : nil }
        return servers.first { $0.id.uuidString == lastServer }
    }

    func recordConnection(to url: URL, username: String, authentication: OPDSAuthentication) {
        guard let match = servers.first(where: { $0.matches(url, username: username, authentication: authentication) }) else { return }
        lastServer = match.id.uuidString
    }

    func clearPreviousConnection(to url: URL, username: String, authentication: OPDSAuthentication) {
        guard previousServer?.matches(url, username: username, authentication: authentication) == true else { return }
        lastServer = "" // A deliberate disconnect is different from a first upgrade.
    }

    private var lastServer: String? {
        get { isFixture ? fixtureLastServer : UserDefaults.standard.string(forKey: Self.lastServerKey) }
        set {
            if isFixture { fixtureLastServer = newValue }
            else { UserDefaults.standard.set(newValue, forKey: Self.lastServerKey) }
        }
    }

    func password(for server: OPDSSavedServer) async throws -> String? {
        guard servers.contains(server), server.remembersPassword else { return nil }
        return try await passwords.value(for: server.id)
    }

    /// Save metadata even if the opted-in keychain operation is denied. The caller keeps its live connection.
    func save(address: URL, username: String, authentication: OPDSAuthentication, name: String, rememberedPassword: String?) async throws {
        guard let address = OPDSSavedServer.persistableAddress(address) else { throw Failure.unsafeAddress }
        try beginUpdate()
        defer { isUpdating = false }
        var next = servers
        let index = next.firstIndex { $0.matches(address, username: username, authentication: authentication) } ?? next.endIndex
        if index == next.endIndex {
            next.append(OPDSSavedServer(id: UUID(), name: name, address: address, username: username, authentication: authentication))
        } else { next[index].name = name }
        try write(next)

        let server = next[index]
        if let rememberedPassword, !rememberedPassword.isEmpty {
            try await passwords.save(rememberedPassword, for: server.id)
            if !server.remembersPassword {
                next[index].remembersPassword = true
                do { try write(next) }
                catch {
                    try? await passwords.forget(server.id)
                    throw error
                }
            }
        } else if server.remembersPassword {
            try await passwords.forget(server.id)
            next[index].remembersPassword = false
            try write(next)
        }
    }

    func forgetPassword(_ id: UUID) async throws {
        try beginUpdate()
        defer { isUpdating = false }
        guard let index = servers.firstIndex(where: { $0.id == id }) else { return }
        try await passwords.forget(id)
        var next = servers
        next[index].remembersPassword = false
        try write(next)
    }

    func remove(_ id: UUID) async throws {
        try beginUpdate()
        defer { isUpdating = false }
        guard servers.contains(where: { $0.id == id }) else { return }
        try await passwords.forget(id)
        let wasPrevious = previousServer?.id == id
        try write(servers.filter { $0.id != id })
        if wasPrevious { lastServer = "" }
    }

    private func beginUpdate() throws {
        guard !loadFailed else { throw Failure.storage }
        guard !isUpdating else { throw Failure.busy }
        isUpdating = true
    }

    private static func location() throws -> URL {
        try CommunityMacStorage.root().appendingPathComponent("OPDSServers.json")
    }

    private func write(_ next: [OPDSSavedServer]) throws {
        guard next != servers else { return }
        do {
            let file = try Self.location()
            try FileManager.default.createDirectory(at: file.deletingLastPathComponent(), withIntermediateDirectories: true)
            try JSONEncoder().encode(next).write(to: file, options: .atomic)
            servers = next
        } catch { throw Failure.storage }
    }

    enum Failure: LocalizedError {
        case unsafeAddress, storage, busy
        var errorDescription: String? {
            switch self {
            case .unsafeAddress: "含查询参数的地址不能保存，避免把访问令牌写入磁盘。取消「保存服务器」即可临时连接。"
            case .storage: "无法读取或保存服务器列表。现有记录没有被覆盖。"
            case .busy: "正在更新已保存的服务器，请稍后重试。"
            }
        }
    }
}
