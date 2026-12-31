import Foundation

nonisolated enum MihonRuntimeConfig {
    static let sourcePrefix = "mihon."
    static let keiyoushiRepoURL = "https://raw.githubusercontent.com/keiyoushi/extensions/repo/index.pb"
    static let keiyoushiAliasURLs: Set<String> = [
        "https://raw.githubusercontent.com/keiyoushi/extensions/repo/index.pb",
        "https://github.com/keiyoushi/extensions/raw/repo/index.pb",
        "https://raw.githubusercontent.com/keiyoushi/extensions/repo/index.min.json",
        "https://github.com/keiyoushi/extensions/raw/repo/index.min.json",
        "https://raw.githubusercontent.com/keiyoushi/extensions/repo/repo.json"
    ]
    static let officialReleaseTag = "v2.4.2373"
    static let officialJarURL = URL(
        string: "https://github.com/Suwayomi/Suwayomi-Server/releases/download/v2.4.2373/Suwayomi-Server-v2.4.2373.jar"
    )!
    static let officialJarSHA256 = "dd05d523cc785b7acf90c9feac0bc84c53d5fb3af5ab2a33653646e2076e5217"
    static let maxAPKBytes = 64 * 1024 * 1024
    static var keychainService: String {
        CommunityAppIdentity.bundleIdentifier + ".mihon-runtime.v1"
    }
}

nonisolated struct MihonOrigin: Equatable, Hashable, Sendable {
    let scheme: String
    let host: String
    let port: Int

    init?(_ url: URL) {
        guard let comps = URLComponents(url: url, resolvingAgainstBaseURL: true),
              let rawScheme = comps.scheme?.lowercased(),
              rawScheme == "https" || rawScheme == "http",
              let rawHost = comps.host?.lowercased(), !rawHost.isEmpty else {
            return nil
        }
        scheme = rawScheme
        host = rawHost
        if let explicit = comps.port {
            port = explicit
        } else {
            port = rawScheme == "https" ? 443 : 80
        }
    }
}

/// Thread-safe in-memory snapshot of the active Mihon runtime origin and Basic Auth header
/// so cover and page loaders can authenticate same-origin image fetches without cross-host leaks.
nonisolated enum MihonRuntimeActiveOrigin {
    struct Snapshot: Equatable, Sendable {
        let root: URL
        let origin: MihonOrigin
        let authorizationHeader: String?
    }

    private final class Box: @unchecked Sendable {
        let lock = NSLock()
        var current: Snapshot?
    }

    private static let box = Box()

    static func update(account: ReadingServerClient.Account?) {
        box.lock.lock()
        defer { box.lock.unlock() }
        guard let account,
              let root = try? account.root(for: .suwayomi),
              let origin = MihonOrigin(root) else {
            box.current = nil
            return
        }
        let header: String?
        if !account.secret.isEmpty {
            let encoded = Data("\(account.email):\(account.secret)".utf8).base64EncodedString()
            header = "Basic " + encoded
        } else {
            header = nil
        }
        box.current = Snapshot(root: root, origin: origin, authorizationHeader: header)
    }

    static func snapshot() -> Snapshot? {
        box.lock.lock()
        defer { box.lock.unlock() }
        return box.current
    }

    static func clear() {
        update(account: nil)
    }

    static func authenticatedRequest(for url: URL) -> URLRequest? {
        guard let snap = snapshot(), MihonOrigin(url) == snap.origin else { return nil }
        let base = snap.root.standardized.path
        let path = url.standardized.path
        guard base.isEmpty || base == "/" || path == base || path.hasPrefix(base + "/") else { return nil }
        var req = URLRequest(url: url)
        if let auth = snap.authorizationHeader {
            req.setValue(auth, forHTTPHeaderField: "Authorization")
        }
        return req
    }
}

nonisolated final class MihonNoRedirectDelegate: NSObject, URLSessionTaskDelegate {
    static let shared = MihonNoRedirectDelegate()

    func urlSession(
        _ session: URLSession,
        task: URLSessionTask,
        willPerformHTTPRedirection response: HTTPURLResponse,
        newRequest request: URLRequest,
        completionHandler: @escaping @Sendable (URLRequest?) -> Void
    ) {
        completionHandler(nil)
    }
}

nonisolated struct MihonRuntimeAccountStore: Sendable {
    static let accountChanged = Notification.Name("MihonRuntimeAccountStore.accountChanged")

    private let vault: LocalKeychainStore
    private let itemID = UUID(uuidString: "7E8A1F34-5D92-4C1B-9A41-2C6F8B3E0D19")!

    init(vault: LocalKeychainStore? = nil) {
        self.vault = vault ?? LocalKeychainStore(
            service: MihonRuntimeConfig.keychainService,
            label: "Shiori · Mihon Runtime"
        )
    }

    func save(_ account: ReadingServerClient.Account) async throws {
        _ = try account.root(for: .suwayomi)
        let encoded = try JSONEncoder().encode(account)
        try await vault.save(String(decoding: encoded, as: UTF8.self), for: itemID)
    }

    func load() async throws -> ReadingServerClient.Account? {
        if let raw = try await vault.value(for: itemID) {
            guard let decoded = try? JSONDecoder().decode(ReadingServerClient.Account.self, from: Data(raw.utf8)) else {
                throw ReadingServerClient.Failure.invalid
            }
            return decoded
        }
        return nil
    }

    func forget() async throws {
        try await vault.forget(itemID)
    }
}

nonisolated struct MihonExtensionClient: Sendable {
    enum Failure: LocalizedError, Equatable {
        case invalidRepositoryURL
        case invalidAPKPackage(String)
        case invalidSourceID
        case graphQLError(String)
        case extensionOperationFailed(String)
        case runtimeUnconfigured

        var errorDescription: String? {
            switch self {
            case .invalidRepositoryURL:
                return "请输入有效的 HTTPS 扩展仓库索引地址（如 index.min.json、repo.json 或 index.pb），不要包含账号密码或片段。"
            case .invalidAPKPackage(let reason):
                return reason
            case .invalidSourceID:
                return "无效的 Mihon 图源标识。"
            case .graphQLError(let msg):
                return "Mihon 运行时返回错误：\(msg)"
            case .extensionOperationFailed(let msg):
                return msg
            case .runtimeUnconfigured:
                return "尚未配置 Mihon 运行时。请先在「浏览 → Mihon 图源扩展」中启动本机托管运行时或连接远端服务。"
            }
        }
    }

    struct ServerAbout: Decodable, Equatable, Sendable {
        let name: String
        let version: String
        let revision: String?
        let buildType: String?
    }

    struct Repository: Codable, Equatable, Hashable, Identifiable, Sendable {
        let name: String
        let badgeLabel: String
        let indexUrl: String
        let isLegacy: Bool
        let contactWebsite: String?

        var id: String { indexUrl }
    }

    struct ExtensionItem: Codable, Equatable, Identifiable, Sendable {
        let repo: String?
        let apkName: String
        let iconUrl: String
        let name: String
        let pkgName: String
        let versionName: String
        let versionCode: Int
        let lang: String
        let isNsfw: Bool
        let installed: Bool
        let hasUpdate: Bool
        let obsolete: Bool

        var id: String { pkgName }
    }

    struct SourceItem: Codable, Equatable, Identifiable, Sendable {
        let id: String
        let name: String
        let lang: String
        let iconUrl: String
        let supportsLatest: Bool
        let isConfigurable: Bool
        let isNsfw: Bool
        let displayName: String
        let baseUrl: String?

        var shioriSourceID: String { MihonRuntimeConfig.sourcePrefix + id }
    }

    struct MangaItem: Decodable, Equatable, Sendable {
        let id: Int
        let sourceId: String?
        let url: String
        let title: String
        let thumbnailUrl: String?
        let initialized: Bool?
        let artist: String?
        let author: String?
        let description: String?
        let genre: [String]?
        let status: String?
        let inLibrary: Bool?
        let realUrl: String?
    }

    struct PagedMangaList: Decodable, Equatable, Sendable {
        let mangaList: [MangaItem]
        let hasNextPage: Bool
    }

    struct ChapterItem: Decodable, Equatable, Sendable {
        let id: Int
        let url: String
        let name: String
        let uploadDate: Int64?
        let chapterNumber: Float?
        let scanlator: String?
        let mangaId: Int
        let read: Bool
        let bookmarked: Bool?
        let lastPageRead: Int
        let lastReadAt: Int64
        let index: Int
        let pageCount: Int?
        let realUrl: String?
    }

    struct FilterChangePayload: Encodable, Equatable, Sendable {
        let position: Int
        let state: String
    }

    struct FilterDataPayload: Encodable, Equatable, Sendable {
        let searchTerm: String?
        let filter: [FilterChangePayload]?
    }

    struct SortSelection: Codable, Equatable, Sendable {
        let index: Int
        let ascending: Bool
    }

    indirect enum FilterNode: Equatable, Sendable {
        case header(position: Int, name: String)
        case separator(position: Int)
        case text(position: Int, name: String, defaultState: String)
        case checkBox(position: Int, name: String, defaultState: Bool)
        case triState(position: Int, name: String, defaultState: Int)
        case select(position: Int, name: String, options: [String], defaultIndex: Int)
        case sort(position: Int, name: String, options: [String], defaultSelection: SortSelection?)
        case group(position: Int, name: String, children: [FilterNode])
    }

    struct PreferenceItem: Equatable, Identifiable, Sendable {
        enum Kind: Equatable, Sendable {
            case toggle(current: Bool, defaultValue: Bool)
            case select(entries: [String], values: [String], current: String)
            case multiSelect(entries: [String], values: [String], current: [String])
            case text(current: String, defaultValue: String)
        }

        let position: Int
        let key: String
        let title: String
        let summary: String?
        let enabled: Bool
        let visible: Bool
        let kind: Kind

        var id: String { "\(position):\(key)" }
    }

    let connectionID = UUID()
    let account: ReadingServerClient.Account
    let root: URL
    let origin: MihonOrigin
    private let session: URLSession
    private let authorizationHeader: String?

    init(account: ReadingServerClient.Account, session: URLSession? = nil) throws {
        let validatedRoot = try account.root(for: .suwayomi)
        guard let parsedOrigin = MihonOrigin(validatedRoot) else {
            throw ReadingServerClient.Failure.address
        }
        self.account = account
        self.root = validatedRoot
        self.origin = parsedOrigin
        if !account.secret.isEmpty {
            let encoded = Data("\(account.email):\(account.secret)".utf8).base64EncodedString()
            self.authorizationHeader = "Basic " + encoded
        } else {
            self.authorizationHeader = nil
        }
        if let session {
            self.session = session
        } else {
            let config = URLSessionConfiguration.ephemeral
            config.httpShouldSetCookies = false
            config.httpCookieStorage = nil
            config.urlCredentialStorage = nil
            config.urlCache = nil
            config.timeoutIntervalForRequest = 45
            config.timeoutIntervalForResource = 180
            config.httpMaximumConnectionsPerHost = 6
            self.session = URLSession(configuration: config)
        }
    }

    static func isKeiyoushiRepository(_ urlString: String) -> Bool {
        let lower = urlString.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        return MihonRuntimeConfig.keiyoushiAliasURLs.contains(lower)
            || lower.contains("keiyoushi/extensions/repo/index.")
            || lower.contains("keiyoushi/extensions/raw/repo/index.")
    }

    static func validateRepositoryURL(_ raw: String) throws -> String {
        let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty, trimmed.utf8.count <= 1024,
              var comps = URLComponents(string: trimmed),
              comps.scheme?.lowercased() == "https",
              let host = comps.host?.lowercased(), !host.isEmpty,
              comps.user == nil, comps.password == nil,
              comps.fragment == nil else {
            throw Failure.invalidRepositoryURL
        }
        // Normalize Tachimanga-style github.com/<owner>/<repo>/raw/<branch>/<path> links and retired Keiyoushi JSON links.
        if host == "github.com" {
            let parts = comps.path.split(separator: "/", omittingEmptySubsequences: true).map(String.init)
            if parts.count >= 5, parts[2] == "raw" {
                let owner = parts[0]
                let repo = parts[1]
                let rest = parts.dropFirst(3).joined(separator: "/")
                comps.host = "raw.githubusercontent.com"
                comps.path = "/\(owner)/\(repo)/\(rest)"
            }
        }
        if let candidate = comps.url?.absoluteString {
            let lower = candidate.lowercased()
            if lower == "https://raw.githubusercontent.com/keiyoushi/extensions/repo/index.min.json"
                || lower == "https://raw.githubusercontent.com/keiyoushi/extensions/repo/repo.json"
                || lower == "https://raw.githubusercontent.com/keiyoushi/extensions/repo" {
                return MihonRuntimeConfig.keiyoushiRepoURL
            }
            return candidate
        }
        throw Failure.invalidRepositoryURL
    }

    static func isValidRawSourceID(_ raw: String) -> Bool {
        !raw.isEmpty && raw.utf8.count <= 32 && raw != "0" && raw.utf8.allSatisfy { (48...57).contains($0) || $0 == 45 }
    }

    static func isValidPackageName(_ pkg: String) -> Bool {
        !pkg.isEmpty && pkg.utf8.count <= 160 && pkg.utf8.allSatisfy {
            (48...57).contains($0) || (65...90).contains($0) || (97...122).contains($0) || $0 == 46 || $0 == 95 || $0 == 45
        }
    }

    func sameOriginURL(for relativeOrAbsolute: String) -> URL? {
        let clean = relativeOrAbsolute.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !clean.isEmpty else { return nil }
        if let direct = URL(string: clean), direct.scheme != nil {
            guard MihonOrigin(direct) == origin else { return nil }
            return direct
        }
        guard let comps = URLComponents(string: clean), comps.scheme == nil, comps.host == nil else {
            return nil
        }
        var baseComps = URLComponents(url: root, resolvingAgainstBaseURL: true)
        let rootPath = (baseComps?.percentEncodedPath ?? "").replacingOccurrences(of: "/+$", with: "", options: .regularExpression)
        let relPath = comps.percentEncodedPath.hasPrefix("/") ? comps.percentEncodedPath : "/" + comps.percentEncodedPath
        if !rootPath.isEmpty && relPath.hasPrefix(rootPath + "/") {
            baseComps?.percentEncodedPath = relPath
        } else {
            baseComps?.percentEncodedPath = rootPath + relPath
        }
        baseComps?.percentEncodedQuery = comps.percentEncodedQuery
        guard let built = baseComps?.url, MihonOrigin(built) == origin else { return nil }
        return built
    }

    func authenticatedImageRequest(for url: URL) -> URLRequest {
        var req = URLRequest(url: url)
        req.setValue("image/avif,image/webp,image/png,image/jpeg,*/*;q=0.8", forHTTPHeaderField: "Accept")
        if MihonOrigin(url) == origin, let auth = authorizationHeader {
            req.setValue(auth, forHTTPHeaderField: "Authorization")
        }
        return req
    }

    // MARK: - About & Health

    func about() async throws -> ServerAbout {
        let data = try await sendREST(["v1", "settings", "about"])
        return try decodeJSON(data)
    }

    // MARK: - Repositories (Extension Stores via GraphQL with legacy settings fallback)

    func listRepositories() async throws -> [Repository] {
        struct StoresResponse: Decodable {
            struct DataField: Decodable {
                struct NodeList: Decodable { let nodes: [Repository] }
                let extensionStores: NodeList?
            }
            struct GraphQLErr: Decodable { let message: String }
            let data: DataField?
            let errors: [GraphQLErr]?
        }
        let query = """
        query {
          extensionStores {
            nodes {
              name
              badgeLabel
              indexUrl
              isLegacy
              contactWebsite
            }
          }
        }
        """
        let raw = try await sendGraphQL(query: query, variables: nil)
        if let parsed = try? JSONDecoder().decode(StoresResponse.self, from: raw),
           let nodes = parsed.data?.extensionStores?.nodes {
            return nodes
        }
        return try await listLegacyRepositories()
    }

    private func listLegacyRepositories() async throws -> [Repository] {
        struct LegacySettingsResponse: Decodable {
            struct DataField: Decodable {
                struct SettingsNode: Decodable { let extensionRepos: [String]? }
                let settings: SettingsNode?
            }
            let data: DataField?
        }
        let raw = try await sendGraphQL(query: "query { settings { extensionRepos } }", variables: nil)
        let parsed: LegacySettingsResponse = try decodeJSON(raw)
        let urls = parsed.data?.settings?.extensionRepos ?? []
        return urls.map { url in
            let host = URL(string: url)?.host ?? "扩展仓库"
            return Repository(name: host, badgeLabel: "REPO", indexUrl: url, isLegacy: true, contactWebsite: nil)
        }
    }

    @discardableResult
    func addRepository(indexURL: String) async throws -> [Repository] {
        let cleanURL = try Self.validateRepositoryURL(indexURL)
        struct AddResponse: Decodable {
            struct DataField: Decodable {
                struct Payload: Decodable { let extensionStore: Repository? }
                let addExtensionStore: Payload?
            }
            struct GraphQLErr: Decodable { let message: String }
            let data: DataField?
            let errors: [GraphQLErr]?
        }
        let mutation = """
        mutation($url: String!) {
          addExtensionStore(input: { indexUrl: $url }) {
            extensionStore {
              name
              badgeLabel
              indexUrl
              isLegacy
              contactWebsite
            }
          }
        }
        """
        let raw = try await sendGraphQL(query: mutation, variables: ["url": cleanURL])
        if let decoded = try? JSONDecoder().decode(AddResponse.self, from: raw) {
            if decoded.data?.addExtensionStore?.extensionStore != nil {
                _ = try? await refreshRemoteExtensions()
                return try await listRepositories()
            }
            if let firstError = decoded.errors?.first?.message {
                if firstError.localizedStandardContains("Cannot query field") || firstError.localizedStandardContains("Unknown field") {
                    return try await updateLegacyRepositories { existing in
                        existing.contains(cleanURL) ? existing : existing + [cleanURL]
                    }
                }
                throw Failure.graphQLError(firstError)
            }
        }
        return try await listRepositories()
    }

    @discardableResult
    func removeRepository(indexURL: String) async throws -> [Repository] {
        let trimmed = indexURL.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return try await listRepositories() }
        struct RemoveResponse: Decodable {
            struct DataField: Decodable {
                struct Payload: Decodable { let clientMutationId: String? }
                let removeExtensionStore: Payload?
            }
            struct GraphQLErr: Decodable { let message: String }
            let data: DataField?
            let errors: [GraphQLErr]?
        }
        let mutation = """
        mutation($url: String!) {
          removeExtensionStore(input: { indexUrl: $url }) {
            clientMutationId
          }
        }
        """
        let raw = try await sendGraphQL(query: mutation, variables: ["url": trimmed])
        if let decoded = try? JSONDecoder().decode(RemoveResponse.self, from: raw),
           let firstError = decoded.errors?.first?.message {
            if firstError.localizedStandardContains("Cannot query field") || firstError.localizedStandardContains("Unknown field") {
                return try await updateLegacyRepositories { existing in
                    existing.filter { $0 != trimmed }
                }
            }
            throw Failure.graphQLError(firstError)
        }
        _ = try? await refreshRemoteExtensions()
        return try await listRepositories()
    }

    private func updateLegacyRepositories(transform: ([String]) -> [String]) async throws -> [Repository] {
        let current = try await listLegacyRepositories().map(\.indexUrl)
        let updated = transform(current)
        let mutation = """
        mutation($repos: [String!]) {
          setSettings(input: { settings: { extensionRepos: $repos } }) {
            settings { extensionRepos }
          }
        }
        """
        _ = try await sendGraphQL(query: mutation, variables: ["repos": updated])
        _ = try? await refreshRemoteExtensions()
        return try await listLegacyRepositories()
    }

    @discardableResult
    func refreshRemoteExtensions() async throws -> [ExtensionItem] {
        let mutation = """
        mutation {
          fetchExtensions(input: {}) {
            clientMutationId
          }
        }
        """
        _ = try? await sendGraphQL(query: mutation, variables: nil)
        return try await listExtensions()
    }

    // MARK: - Extensions (.apk)

    func listExtensions() async throws -> [ExtensionItem] {
        let data = try await sendREST(["v1", "extension", "list"], timeout: 60)
        return try decodeJSON(data)
    }

    func installExtension(pkgName: String) async throws {
        guard Self.isValidPackageName(pkgName) else {
            throw Failure.invalidAPKPackage("扩展包名格式无效。")
        }
        _ = try await sendREST(["v1", "extension", "install", pkgName], timeout: 120)
    }

    func updateExtension(pkgName: String) async throws {
        guard Self.isValidPackageName(pkgName) else {
            throw Failure.invalidAPKPackage("扩展包名格式无效。")
        }
        _ = try await sendREST(["v1", "extension", "update", pkgName], timeout: 120)
    }

    func uninstallExtension(pkgName: String) async throws {
        guard Self.isValidPackageName(pkgName) else {
            throw Failure.invalidAPKPackage("扩展包名格式无效。")
        }
        _ = try await sendREST(["v1", "extension", "uninstall", pkgName], timeout: 60)
    }

    func installAPKFile(data: Data, filename: String) async throws {
        guard data.count >= 22 else {
            throw Failure.invalidAPKPackage("APK 文件为空或已损坏。")
        }
        guard data.count <= MihonRuntimeConfig.maxAPKBytes else {
            throw Failure.invalidAPKPackage("APK 文件超过 64 MiB 安全上限。")
        }
        // Standard APK / ZIP local file header magic PK\x03\x04
        guard data.starts(with: [0x50, 0x4B, 0x03, 0x04]) else {
            throw Failure.invalidAPKPackage("所选文件不是有效的 Android APK 扩展包。")
        }
        let cleanName = sanitizeAPKFilename(filename)
        let boundary = "ShioriAPKBoundary-" + UUID().uuidString.replacingOccurrences(of: "-", with: "")
        var body = Data()
        body.append("--\(boundary)\r\n".data(using: .utf8)!)
        body.append("Content-Disposition: form-data; name=\"file\"; filename=\"\(cleanName)\"\r\n".data(using: .utf8)!)
        body.append("Content-Type: application/vnd.android.package-archive\r\n\r\n".data(using: .utf8)!)
        body.append(data)
        body.append("\r\n--\(boundary)--\r\n".data(using: .utf8)!)

        _ = try await sendREST(
            ["v1", "extension", "install"],
            method: "POST",
            body: body,
            contentType: "multipart/form-data; boundary=\(boundary)",
            timeout: 120
        )
    }

    private func sanitizeAPKFilename(_ raw: String) -> String {
        let base = URL(fileURLWithPath: raw).lastPathComponent
            .replacingOccurrences(of: "\"", with: "")
            .replacingOccurrences(of: "\r", with: "")
            .replacingOccurrences(of: "\n", with: "")
            .trimmingCharacters(in: .whitespacesAndNewlines)
        if base.isEmpty { return "extension.apk" }
        return base.lowercased().hasSuffix(".apk") ? base : base + ".apk"
    }

    func fetchIconData(iconPath: String) async throws -> Data {
        guard let url = sameOriginURL(for: iconPath) else {
            throw ReadingServerClient.Failure.invalid
        }
        var req = authenticatedImageRequest(for: url)
        req.timeoutInterval = 20
        let (data, response) = try await session.data(for: req, delegate: MihonNoRedirectDelegate.shared)
        try Task.checkCancellation()
        guard let http = response as? HTTPURLResponse, (200..<300).contains(http.statusCode),
              data.count <= 4 * 1024 * 1024 else {
            throw ReadingServerClient.Failure.unavailable
        }
        return data
    }

    // MARK: - Sources, Listings, Search, Filters & Preferences

    func listSources() async throws -> [SourceItem] {
        let data = try await sendREST(["v1", "source", "list"])
        let decoded: [SourceItem] = try decodeJSON(data)
        return decoded.filter { Self.isValidRawSourceID($0.id) }
    }

    func popular(sourceID: String, page: Int) async throws -> PagedMangaList {
        guard Self.isValidRawSourceID(sourceID), page >= 1 else { throw Failure.invalidSourceID }
        let data = try await sendREST(["v1", "source", sourceID, "popular", String(page)])
        return try decodeJSON(data)
    }

    func latest(sourceID: String, page: Int) async throws -> PagedMangaList {
        guard Self.isValidRawSourceID(sourceID), page >= 1 else { throw Failure.invalidSourceID }
        let data = try await sendREST(["v1", "source", sourceID, "latest", String(page)])
        return try decodeJSON(data)
    }

    func search(sourceID: String, query: String?, page: Int, filterChanges: [FilterChangePayload]) async throws -> PagedMangaList {
        guard Self.isValidRawSourceID(sourceID), page >= 1 else { throw Failure.invalidSourceID }
        let trimmed = query?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        if filterChanges.isEmpty {
            let data = try await sendREST(
                ["v1", "source", sourceID, "search"],
                query: [
                    URLQueryItem(name: "searchTerm", value: trimmed),
                    URLQueryItem(name: "pageNum", value: String(page))
                ]
            )
            return try decodeJSON(data)
        }
        let payload = FilterDataPayload(searchTerm: trimmed.isEmpty ? nil : trimmed, filter: filterChanges)
        let body = try JSONEncoder().encode(payload)
        let data = try await sendREST(
            ["v1", "source", sourceID, "quick-search"],
            query: [URLQueryItem(name: "pageNum", value: String(page))],
            method: "POST",
            body: body
        )
        return try decodeJSON(data)
    }

    func filters(sourceID: String, reset: Bool = false) async throws -> [FilterNode] {
        guard Self.isValidRawSourceID(sourceID) else { throw Failure.invalidSourceID }
        let data = try await sendREST(
            ["v1", "source", sourceID, "filters"],
            query: reset ? [URLQueryItem(name: "reset", value: "true")] : []
        )
        guard let rawArray = try? JSONSerialization.jsonObject(with: data) as? [[String: Any]] else {
            throw ReadingServerClient.Failure.invalid
        }
        return rawArray.enumerated().compactMap { index, obj in
            Self.parseFilterNode(obj, position: index)
        }
    }

    private static func parseFilterNode(_ raw: [String: Any], position: Int) -> FilterNode? {
        guard let type = raw["type"] as? String,
              let filterDict = raw["filter"] as? [String: Any] else {
            return nil
        }
        let name = (filterDict["name"] as? String) ?? ""
        switch type {
        case "Header":
            return .header(position: position, name: name)
        case "Separator":
            return .separator(position: position)
        case "Text":
            let state = (filterDict["state"] as? String) ?? ""
            return .text(position: position, name: name, defaultState: state)
        case "CheckBox":
            let state = (filterDict["state"] as? Bool) ?? false
            return .checkBox(position: position, name: name, defaultState: state)
        case "TriState":
            let state = (filterDict["state"] as? Int) ?? 0
            return .triState(position: position, name: name, defaultState: state)
        case "Select":
            let options = stringList(from: filterDict["displayValues"] ?? filterDict["values"])
            let state = (filterDict["state"] as? Int) ?? 0
            return .select(position: position, name: name, options: options, defaultIndex: max(0, state))
        case "Sort":
            let options = stringList(from: filterDict["values"])
            var selection: SortSelection?
            if let stateDict = filterDict["state"] as? [String: Any],
               let idx = stateDict["index"] as? Int {
                let asc = (stateDict["ascending"] as? Bool) ?? false
                selection = SortSelection(index: max(0, idx), ascending: asc)
            }
            return .sort(position: position, name: name, options: options, defaultSelection: selection)
        case "Group":
            let childArray = (filterDict["state"] as? [[String: Any]]) ?? []
            let children = childArray.enumerated().compactMap { childIdx, childObj in
                parseFilterNode(childObj, position: childIdx)
            }
            return .group(position: position, name: name, children: children)
        default:
            return nil
        }
    }

    private static func stringList(from anyValue: Any?) -> [String] {
        if let strings = anyValue as? [String] { return strings }
        if let items = anyValue as? [Any] {
            return items.map { item in
                if let str = item as? String { return str }
                if let dict = item as? [String: Any], let name = dict["name"] as? String { return name }
                return String(describing: item)
            }
        }
        return []
    }

    func preferences(sourceID: String) async throws -> [PreferenceItem] {
        guard Self.isValidRawSourceID(sourceID) else { throw Failure.invalidSourceID }
        let data = try await sendREST(["v1", "source", sourceID, "preferences"])
        guard let rawArray = try? JSONSerialization.jsonObject(with: data) as? [[String: Any]] else {
            throw ReadingServerClient.Failure.invalid
        }
        return rawArray.enumerated().compactMap { index, obj in
            Self.parsePreferenceItem(obj, position: index)
        }
    }

    private static func parsePreferenceItem(_ raw: [String: Any], position: Int) -> PreferenceItem? {
        guard let type = raw["type"] as? String,
              let props = (raw["props"] as? [String: Any]) ?? (raw["SourcePreference"] as? [String: Any]) else {
            return nil
        }
        let key = ((props["key"] as? String) ?? "pref_\(position)").trimmingCharacters(in: .whitespacesAndNewlines)
        let title = ((props["title"] as? String) ?? key).trimmingCharacters(in: .whitespacesAndNewlines)
        let summary = (props["summary"] as? String)?.trimmingCharacters(in: .whitespacesAndNewlines)
        let visible = (props["visible"] as? Bool) ?? true
        let enabled = (props["enabled"] as? Bool) ?? true

        switch type {
        case "SwitchPreferenceCompat", "CheckBoxPreference":
            let fallback = (props["defaultValue"] as? Bool) ?? false
            let current = (props["currentValue"] as? Bool) ?? fallback
            return PreferenceItem(
                position: position, key: key, title: title.isEmpty ? key : title,
                summary: summary, enabled: enabled, visible: visible,
                kind: .toggle(current: current, defaultValue: fallback)
            )
        case "ListPreference":
            let entries = (props["entries"] as? [String]) ?? []
            let values = (props["entryValues"] as? [String]) ?? entries
            guard !values.isEmpty else { return nil }
            let fallback = (props["defaultValue"] as? String) ?? values[0]
            let current = (props["currentValue"] as? String) ?? fallback
            return PreferenceItem(
                position: position, key: key, title: title.isEmpty ? key : title,
                summary: summary, enabled: enabled, visible: visible,
                kind: .select(entries: entries.count == values.count ? entries : values, values: values, current: current)
            )
        case "MultiSelectListPreference":
            let entries = (props["entries"] as? [String]) ?? []
            let values = (props["entryValues"] as? [String]) ?? entries
            guard !values.isEmpty else { return nil }
            let fallback = (props["defaultValue"] as? [String]) ?? []
            let current = (props["currentValue"] as? [String]) ?? fallback
            return PreferenceItem(
                position: position, key: key, title: title.isEmpty ? key : title,
                summary: summary, enabled: enabled, visible: visible,
                kind: .multiSelect(entries: entries.count == values.count ? entries : values, values: values, current: current)
            )
        case "EditTextPreference":
            let fallback = (props["defaultValue"] as? String) ?? ""
            let current = (props["currentValue"] as? String) ?? fallback
            return PreferenceItem(
                position: position, key: key, title: title.isEmpty ? key : title,
                summary: summary, enabled: enabled, visible: visible,
                kind: .text(current: current, defaultValue: fallback)
            )
        default:
            return nil
        }
    }

    func setPreference(sourceID: String, position: Int, value: String) async throws {
        guard Self.isValidRawSourceID(sourceID), position >= 0 else { throw Failure.invalidSourceID }
        struct Payload: Encodable {
            let position: Int
            let value: String
        }
        let body = try JSONEncoder().encode(Payload(position: position, value: value))
        _ = try await sendREST(["v1", "source", sourceID, "preferences"], method: "POST", body: body)
    }

    // MARK: - Manga, Chapters, Pages & Cross-Server Canonical Key Resolution

    func resolveMangaID(sourceID: String, mangaURL: String, fallbackTitle: String?) async throws -> Int {
        guard Self.isValidRawSourceID(sourceID), !mangaURL.isEmpty else { throw Failure.invalidSourceID }
        struct LookupResponse: Decodable {
            struct DataField: Decodable {
                struct NodeList: Decodable {
                    struct Node: Decodable { let id: Int; let url: String }
                    let nodes: [Node]
                }
                let mangas: NodeList?
            }
            let data: DataField?
        }
        let query = """
        query($sourceId: LongString!, $url: String!) {
          mangas(condition: { sourceId: $sourceId, url: $url }) {
            nodes { id url }
          }
        }
        """
        if let raw = try? await sendGraphQL(query: query, variables: ["sourceId": sourceID, "url": mangaURL]),
           let parsed = try? JSONDecoder().decode(LookupResponse.self, from: raw),
           let hit = parsed.data?.mangas?.nodes.first(where: { $0.url == mangaURL }) {
            return hit.id
        }
        // Fallback for GraphQL schemas typing Long as `Long` instead of `LongString`
        let urlOnlyQuery = """
        query($url: String!) {
          mangas(condition: { url: $url }) {
            nodes { id url sourceId }
          }
        }
        """
        struct URLOnlyLookup: Decodable {
            struct DataField: Decodable {
                struct NodeList: Decodable {
                    struct Node: Decodable { let id: Int; let url: String; let sourceId: String? }
                    let nodes: [Node]
                }
                let mangas: NodeList?
            }
            let data: DataField?
        }
        if let raw = try? await sendGraphQL(query: urlOnlyQuery, variables: ["url": mangaURL]),
           let parsed = try? JSONDecoder().decode(URLOnlyLookup.self, from: raw),
           let hit = parsed.data?.mangas?.nodes.first(where: { $0.url == mangaURL && ($0.sourceId == nil || $0.sourceId == sourceID) }) {
            return hit.id
        }

        // Cold recovery across instances (e.g. synced via WebDAV): search by title on the source to materialize the manga row.
        if let title = fallbackTitle?.trimmingCharacters(in: .whitespacesAndNewlines), !title.isEmpty {
            let searched = try await search(sourceID: sourceID, query: title, page: 1, filterChanges: [])
            if let matched = searched.mangaList.first(where: { $0.url == mangaURL }) {
                return matched.id
            }
        }
        let popularPage = try await popular(sourceID: sourceID, page: 1)
        if let matched = popularPage.mangaList.first(where: { $0.url == mangaURL }) {
            return matched.id
        }
        throw ReadingServerClient.Failure.unavailable
    }

    func mangaDetails(mangaID: Int, onlineFetch: Bool) async throws -> MangaItem {
        let data = try await sendREST(
            ["v1", "manga", String(mangaID), "full"],
            query: onlineFetch ? [URLQueryItem(name: "onlineFetch", value: "true")] : []
        )
        return try decodeJSON(data)
    }

    func chapters(mangaID: Int, onlineFetch: Bool) async throws -> [ChapterItem] {
        let data = try await sendREST(
            ["v1", "manga", String(mangaID), "chapters"],
            query: onlineFetch ? [URLQueryItem(name: "onlineFetch", value: "true")] : []
        )
        let items: [ChapterItem] = try decodeJSON(data)
        guard items.allSatisfy({ $0.mangaId == mangaID }) else {
            throw ReadingServerClient.Failure.invalid
        }
        return items
    }

    func prepareChapterPages(mangaID: Int, chapterIndex: Int, expectedChapterID: Int, policy: CommunityReadingPolicy) async throws -> Int {
        let chapter: ChapterItem
        if policy.recordsActivity {
            let data = try await sendREST(["v1", "manga", String(mangaID), "chapter", String(chapterIndex)], timeout: 90)
            chapter = try decodeJSON(data)
        } else {
            // Private reading prepares page metadata without triggering server-side KOReader progress side effects.
            _ = try await sendREST(["opds", "v1.2", "series", String(mangaID), "chapter", String(chapterIndex), "metadata"], timeout: 90)
            let all = try await chapters(mangaID: mangaID, onlineFetch: false)
            guard let matched = all.first(where: { $0.index == chapterIndex }) else {
                throw ReadingServerClient.Failure.unavailable
            }
            chapter = matched
        }
        guard chapter.id == expectedChapterID, chapter.mangaId == mangaID, chapter.index == chapterIndex,
              let count = chapter.pageCount, count > 0, count <= 10_000 else {
            throw ReadingServerClient.Failure.unavailable
        }
        return count
    }

    func pageURL(mangaID: Int, chapterIndex: Int, pageZeroBased: Int) throws -> URL {
        var url = root.appendingPathComponent("api")
        for part in ["v1", "manga", String(mangaID), "chapter", String(chapterIndex), "page", String(pageZeroBased)] {
            url.appendPathComponent(part)
        }
        return url.appending(queryItems: [URLQueryItem(name: "updateProgress", value: "false")])
    }

    // MARK: - Transport

    private func sendGraphQL(query: String, variables: [String: Any]?) async throws -> Data {
        var payload: [String: Any] = ["query": query]
        if let variables { payload["variables"] = variables }
        let body = try JSONSerialization.data(withJSONObject: payload)
        return try await sendREST(["graphql"], method: "POST", body: body, timeout: 60)
    }

    private func sendREST(
        _ path: [String],
        query: [URLQueryItem] = [],
        method: String = "GET",
        body: Data? = nil,
        contentType: String = "application/json",
        timeout: TimeInterval = 45
    ) async throws -> Data {
        var url = root.appendingPathComponent("api")
        for part in path {
            guard !part.isEmpty, part != ".", part != "..", !part.contains("/"), !part.contains("\\") else {
                throw ReadingServerClient.Failure.invalid
            }
            url.appendPathComponent(part)
        }
        if !query.isEmpty {
            url = url.appending(queryItems: query)
        }
        var req = URLRequest(url: url)
        req.httpMethod = method
        req.httpBody = body
        req.timeoutInterval = timeout
        req.cachePolicy = .reloadIgnoringLocalCacheData
        req.setValue("application/json", forHTTPHeaderField: "Accept")
        if body != nil {
            req.setValue(contentType, forHTTPHeaderField: "Content-Type")
        }
        if let auth = authorizationHeader {
            req.setValue(auth, forHTTPHeaderField: "Authorization")
        }
        do {
            let (data, response) = try await session.data(for: req, delegate: MihonNoRedirectDelegate.shared)
            try Task.checkCancellation()
            guard let http = response as? HTTPURLResponse,
                  let finalURL = http.url,
                  MihonOrigin(finalURL) == origin else {
                throw ReadingServerClient.Failure.invalid
            }
            switch http.statusCode {
            case 200..<300:
                guard data.count <= 32 * 1024 * 1024 else { throw ReadingServerClient.Failure.invalid }
                return data
            case 300..<400:
                throw ReadingServerClient.Failure.redirect
            case 401:
                throw ReadingServerClient.Failure.login
            case 404 where http.value(forHTTPHeaderField: "WWW-Authenticate") != nil:
                throw ReadingServerClient.Failure.login
            case 403:
                throw ReadingServerClient.Failure.access
            default:
                throw ReadingServerClient.Failure.unavailable
            }
        } catch let failure as ReadingServerClient.Failure {
            throw failure
        } catch let failure as Failure {
            throw failure
        } catch {
            try Task.checkCancellation()
            throw ReadingServerClient.Failure.connection
        }
    }

    private func decodeJSON<T: Decodable>(_ data: Data) throws -> T {
        do {
            return try JSONDecoder().decode(T.self, from: data)
        } catch {
            throw ReadingServerClient.Failure.invalid
        }
    }
}
