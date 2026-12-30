import Foundation

/// Official MyAnimeList v2 REST + OAuth2 PKCE (plain) public native client.
/// Never embeds a client secret or borrows another project's client ID.
nonisolated struct MyAnimeListClient: OAuthReadingTrackerClient, Sendable {
    typealias Send = @Sendable (URLRequest) async throws -> (Data, Int)

    let platformName = "MyAnimeList"
    let authorizeEndpoint = URL(string: "https://myanimelist.net/v1/oauth2/authorize")!
    let redirectURI = URL(string: "shiori://oauth/mal")!
    let scope: String? = nil
    let pkceMethod: ReadingTrackerPKCE.Method = .plain

    private static let tokenEndpoint = URL(string: "https://myanimelist.net/v1/oauth2/token")!
    private static let apiHost = "api.myanimelist.net"
    private static let userAgent = "Shiori/1.0 (https://github.com/Astrolithia/Shiori)"

    private let send: Send
    private let now: @Sendable () -> Date

    init(
        send: @escaping Send = { try await ReadingTrackerNoRedirect.liveSend($0) },
        now: @escaping @Sendable () -> Date = { .now }
    ) {
        self.send = send
        self.now = now
    }

    @MainActor static let shared = OAuthChapterTracker(
        client: MyAnimeListClient(),
        storageKey: "shiori.mal.account.v1",
        clientIDKey: "shiori.mal.clientID.v1",
        keychainService: "Shiori.MyAnimeList",
        keychainLabel: "Shiori · MyAnimeList"
    )

    private struct TokenDTO: Decodable {
        let token_type: String?
        let expires_in: Int?
        let access_token: String?
        let refresh_token: String?
    }

    private func postToken(params: [(String, String)]) async throws -> ReadingTrackerOAuthTokens {
        var request = URLRequest(url: Self.tokenEndpoint)
        request.httpMethod = "POST"
        request.setValue(Self.userAgent, forHTTPHeaderField: "User-Agent")
        request.setValue("application/x-www-form-urlencoded", forHTTPHeaderField: "Content-Type")
        request.setValue("application/json", forHTTPHeaderField: "Accept")
        request.httpBody = ReadingTrackerPKCE.formURLEncoded(params)
        try Task.checkCancellation()
        let (data, status) = try await send(request)
        switch status {
        case 200:
            guard let dto = try? JSONDecoder().decode(TokenDTO.self, from: data),
                  let rawAccess = dto.access_token,
                  let access = ReadingTrackerPKCE.validToken(rawAccess) else {
                throw ReadingTrackerError.invalid
            }
            if let tokenType = dto.token_type, tokenType.lowercased() != "bearer" {
                throw ReadingTrackerError.invalid
            }
            let refresh: String?
            if let rawRefresh = dto.refresh_token, !rawRefresh.isEmpty {
                guard let validRefresh = ReadingTrackerPKCE.validToken(rawRefresh) else {
                    throw ReadingTrackerError.invalid
                }
                refresh = validRefresh
            } else {
                refresh = nil
            }
            let expiresAt: Date? = dto.expires_in.flatMap { $0 > 0 ? now().addingTimeInterval(TimeInterval($0)) : nil }
            return ReadingTrackerOAuthTokens(accessToken: access, refreshToken: refresh, expiresAt: expiresAt)
        case 400, 401, 403: throw ReadingTrackerError.authorization
        case 429: throw ReadingTrackerError.limited
        case 500...599: throw ReadingTrackerError.network
        default: throw ReadingTrackerError.invalid
        }
    }

    func exchangeCode(_ code: String, session: ReadingTrackerPKCE.Session) async throws -> ReadingTrackerOAuthTokens {
        try await postToken(params: [
            ("client_id", session.clientID),
            ("grant_type", "authorization_code"),
            ("code", code),
            ("code_verifier", session.codeVerifier),
            ("redirect_uri", session.redirectURI.absoluteString),
        ])
    }

    func refreshTokens(_ refreshToken: String, clientID: String) async throws -> ReadingTrackerOAuthTokens {
        guard let validClientID = ReadingTrackerPKCE.validClientID(clientID) else {
            throw ReadingTrackerError.invalidClientID
        }
        guard let validRefresh = ReadingTrackerPKCE.validToken(refreshToken) else {
            throw ReadingTrackerError.authorization
        }
        return try await postToken(params: [
            ("client_id", validClientID),
            ("grant_type", "refresh_token"),
            ("refresh_token", validRefresh),
        ])
    }

    private func apiRequest(
        path: String,
        query: [URLQueryItem] = [],
        method: String = "GET",
        formBody: [(String, String)]? = nil,
        accessToken: String
    ) async throws -> Data {
        guard let token = ReadingTrackerPKCE.validToken(accessToken) else {
            throw ReadingTrackerError.authorization
        }
        var components = URLComponents()
        components.scheme = "https"
        components.host = Self.apiHost
        components.path = "/v2" + path
        if !query.isEmpty { components.queryItems = query }
        guard let url = components.url else { throw ReadingTrackerError.invalid }
        var request = URLRequest(url: url)
        request.httpMethod = method
        request.setValue(Self.userAgent, forHTTPHeaderField: "User-Agent")
        request.setValue("Bearer " + token, forHTTPHeaderField: "Authorization")
        request.setValue("application/json", forHTTPHeaderField: "Accept")
        if let formBody {
            request.setValue("application/x-www-form-urlencoded", forHTTPHeaderField: "Content-Type")
            request.httpBody = ReadingTrackerPKCE.formURLEncoded(formBody)
        }
        try Task.checkCancellation()
        let (data, status) = try await send(request)
        switch status {
        case 200: return data
        case 401, 403: throw ReadingTrackerError.authorization
        case 404: throw ReadingTrackerError.missing
        case 429: throw ReadingTrackerError.limited
        case 500...599: throw ReadingTrackerError.network
        default: throw ReadingTrackerError.invalid
        }
    }

    func viewer(accessToken: String) async throws -> ReadingTrackerUser {
        let data = try await apiRequest(path: "/users/@me", accessToken: accessToken)
        guard let user = try? JSONDecoder().decode(ReadingTrackerUser.self, from: data),
              user.id > 0, !user.name.isEmpty, user.name.utf8.count <= 128 else {
            throw ReadingTrackerError.invalid
        }
        return user
    }

    private struct MangaDTO: Decodable {
        struct ListStatus: Decodable {
            let num_chapters_read: Int?
        }
        let id: Int
        let title: String?
        let num_chapters: Int?
        let my_list_status: ListStatus?

        var resolved: ReadingTrackerMedia? {
            guard id > 0,
                  let name = title?.trimmingCharacters(in: .whitespacesAndNewlines),
                  !name.isEmpty else { return nil }
            let progress = my_list_status?.num_chapters_read ?? 0
            guard progress >= 0 else { return nil }
            let total = num_chapters.flatMap { $0 > 0 ? $0 : nil }
            return ReadingTrackerMedia(
                id: id,
                title: name,
                totalChapters: total,
                progress: progress,
                inList: my_list_status != nil
            )
        }
    }

    private struct SearchDTO: Decodable {
        struct Item: Decodable { let node: MangaDTO }
        let data: [Item]
    }

    func search(_ query: String, userID: Int, accessToken: String) async throws -> [ReadingTrackerMedia] {
        let trimmed = String(query.trimmingCharacters(in: .whitespacesAndNewlines).prefix(64))
        guard !trimmed.isEmpty else { return [] }
        let data = try await apiRequest(
            path: "/manga",
            query: [
                URLQueryItem(name: "q", value: trimmed),
                URLQueryItem(name: "limit", value: "8"),
                URLQueryItem(name: "nsfw", value: "true"),
                URLQueryItem(name: "fields", value: "id,title,num_chapters,my_list_status"),
            ],
            accessToken: accessToken
        )
        guard let decoded = try? JSONDecoder().decode(SearchDTO.self, from: data) else {
            throw ReadingTrackerError.invalid
        }
        return decoded.data.compactMap { $0.node.resolved }
    }

    func media(_ id: Int, userID: Int, accessToken: String) async throws -> ReadingTrackerMedia {
        guard id > 0 else { throw ReadingTrackerError.missing }
        let data = try await apiRequest(
            path: "/manga/\(id)",
            query: [URLQueryItem(name: "fields", value: "id,title,num_chapters,my_list_status")],
            accessToken: accessToken
        )
        guard let dto = try? JSONDecoder().decode(MangaDTO.self, from: data),
              dto.id == id,
              let resolved = dto.resolved else {
            throw ReadingTrackerError.invalid
        }
        return resolved
    }

    private struct UpdateResponseDTO: Decodable {
        let num_chapters_read: Int?
    }

    func update(_ id: Int, userID: Int, chapter: Int, accessToken: String) async throws -> Int {
        guard id > 0, chapter > 0 else { throw ReadingTrackerError.invalid }
        let data = try await apiRequest(
            path: "/manga/\(id)/my_list_status",
            method: "PATCH",
            formBody: [("num_chapters_read", String(chapter))],
            accessToken: accessToken
        )
        guard let dto = try? JSONDecoder().decode(UpdateResponseDTO.self, from: data),
              let saved = dto.num_chapters_read,
              saved >= chapter else {
            throw ReadingTrackerError.invalid
        }
        return saved
    }
}
