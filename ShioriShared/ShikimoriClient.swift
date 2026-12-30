import Foundation

/// Official Shikimori REST v1/v2 + OAuth2 PKCE (S256) public client.
/// Never embeds a client secret or borrows another project's client ID.
/// Always sends a non-generic User-Agent as required by Shikimori API policy.
nonisolated struct ShikimoriClient: OAuthReadingTrackerClient, Sendable {
    typealias Send = @Sendable (URLRequest) async throws -> (Data, Int)

    let platformName = "Shikimori"
    let authorizeEndpoint = URL(string: "https://shikimori.one/oauth/authorize")!
    let redirectURI = URL(string: "com.astrolithia.shiori://oauth/shikimori")!
    let scope: String? = "user_rates"
    let pkceMethod: ReadingTrackerPKCE.Method = .s256

    private static let host = "shikimori.one"
    private static let tokenEndpoint = URL(string: "https://shikimori.one/oauth/token")!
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
        client: ShikimoriClient(),
        storageKey: "shiori.shikimori.account.v1",
        clientIDKey: "shiori.shikimori.clientID.v1",
        keychainService: "Shiori.Shikimori",
        keychainLabel: "Shiori · Shikimori"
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
            ("grant_type", "authorization_code"),
            ("client_id", session.clientID),
            ("code", code),
            ("redirect_uri", session.redirectURI.absoluteString),
            ("code_verifier", session.codeVerifier),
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
            ("grant_type", "refresh_token"),
            ("client_id", validClientID),
            ("refresh_token", validRefresh),
        ])
    }

    private func apiRequest(
        path: String,
        query: [URLQueryItem] = [],
        method: String = "GET",
        jsonBody: Data? = nil,
        accessToken: String
    ) async throws -> Data {
        guard let token = ReadingTrackerPKCE.validToken(accessToken) else {
            throw ReadingTrackerError.authorization
        }
        var components = URLComponents()
        components.scheme = "https"
        components.host = Self.host
        components.path = path
        if !query.isEmpty { components.queryItems = query }
        guard let url = components.url else { throw ReadingTrackerError.invalid }
        var request = URLRequest(url: url)
        request.httpMethod = method
        request.setValue(Self.userAgent, forHTTPHeaderField: "User-Agent")
        request.setValue("Bearer " + token, forHTTPHeaderField: "Authorization")
        request.setValue("application/json", forHTTPHeaderField: "Accept")
        if let jsonBody {
            request.setValue("application/json", forHTTPHeaderField: "Content-Type")
            request.httpBody = jsonBody
        }
        try Task.checkCancellation()
        let (data, status) = try await send(request)
        switch status {
        case 200, 201: return data
        case 401, 403: throw ReadingTrackerError.authorization
        case 404: throw ReadingTrackerError.missing
        case 429: throw ReadingTrackerError.limited
        case 500...599: throw ReadingTrackerError.network
        default: throw ReadingTrackerError.invalid
        }
    }

    private struct WhoAmIDTO: Decodable {
        let id: Int
        let nickname: String?
    }

    func viewer(accessToken: String) async throws -> ReadingTrackerUser {
        let data = try await apiRequest(path: "/api/users/whoami", accessToken: accessToken)
        guard let dto = try? JSONDecoder().decode(WhoAmIDTO.self, from: data),
              dto.id > 0,
              let name = dto.nickname?.trimmingCharacters(in: .whitespacesAndNewlines),
              !name.isEmpty, name.utf8.count <= 128 else {
            throw ReadingTrackerError.invalid
        }
        return ReadingTrackerUser(id: dto.id, name: name)
    }

    private struct MangaDTO: Decodable {
        let id: Int
        let name: String?
        let russian: String?
        let chapters: Int?

        var displayTitle: String? {
            for candidate in [name, russian] {
                if let trimmed = candidate?.trimmingCharacters(in: .whitespacesAndNewlines), !trimmed.isEmpty {
                    return trimmed
                }
            }
            return nil
        }

        var totalChapters: Int? { chapters.flatMap { $0 > 0 ? $0 : nil } }
    }

    private struct UserRateDTO: Decodable {
        let id: Int
        let user_id: Int
        let target_id: Int
        let target_type: String
        let chapters: Int
    }

    private func fetchUserRate(mangaID: Int, userID: Int, accessToken: String) async throws -> UserRateDTO? {
        let data = try await apiRequest(
            path: "/api/v2/user_rates",
            query: [
                URLQueryItem(name: "user_id", value: String(userID)),
                URLQueryItem(name: "target_id", value: String(mangaID)),
                URLQueryItem(name: "target_type", value: "Manga"),
            ],
            accessToken: accessToken
        )
        guard let rates = try? JSONDecoder().decode([UserRateDTO].self, from: data) else {
            throw ReadingTrackerError.invalid
        }
        return rates.first { $0.user_id == userID && $0.target_id == mangaID && $0.target_type == "Manga" }
    }

    func search(_ query: String, userID: Int, accessToken: String) async throws -> [ReadingTrackerMedia] {
        let trimmed = String(query.trimmingCharacters(in: .whitespacesAndNewlines).prefix(128))
        guard !trimmed.isEmpty else { return [] }
        let data = try await apiRequest(
            path: "/api/mangas",
            query: [
                URLQueryItem(name: "search", value: trimmed),
                URLQueryItem(name: "limit", value: "8"),
                URLQueryItem(name: "censored", value: "false"),
            ],
            accessToken: accessToken
        )
        guard let items = try? JSONDecoder().decode([MangaDTO].self, from: data) else {
            throw ReadingTrackerError.invalid
        }
        return items.compactMap { dto in
            guard dto.id > 0, let title = dto.displayTitle else { return nil }
            return ReadingTrackerMedia(
                id: dto.id,
                title: title,
                totalChapters: dto.totalChapters,
                progress: 0,
                inList: false
            )
        }
    }

    func media(_ id: Int, userID: Int, accessToken: String) async throws -> ReadingTrackerMedia {
        guard id > 0, userID > 0 else { throw ReadingTrackerError.missing }
        let mangaData = try await apiRequest(path: "/api/mangas/\(id)", accessToken: accessToken)
        guard let manga = try? JSONDecoder().decode(MangaDTO.self, from: mangaData),
              manga.id == id,
              let title = manga.displayTitle else {
            throw ReadingTrackerError.invalid
        }
        let rate = try await fetchUserRate(mangaID: id, userID: userID, accessToken: accessToken)
        if let rate, rate.chapters < 0 { throw ReadingTrackerError.invalid }
        return ReadingTrackerMedia(
            id: manga.id,
            title: title,
            totalChapters: manga.totalChapters,
            progress: rate?.chapters ?? 0,
            inList: rate != nil
        )
    }

    private struct PatchPayload: Encodable {
        struct Rate: Encodable { let chapters: Int }
        let user_rate: Rate
    }

    private struct CreatePayload: Encodable {
        struct Rate: Encodable {
            let user_id: Int
            let target_id: Int
            let target_type: String
            let status: String
            let chapters: Int
        }
        let user_rate: Rate
    }

    func update(_ id: Int, userID: Int, chapter: Int, accessToken: String) async throws -> Int {
        guard id > 0, userID > 0, chapter > 0 else { throw ReadingTrackerError.invalid }
        let existing = try await fetchUserRate(mangaID: id, userID: userID, accessToken: accessToken)
        if let existing, existing.chapters >= chapter {
            return existing.chapters
        }
        let data: Data
        if let existing {
            let body = try JSONEncoder().encode(PatchPayload(user_rate: .init(chapters: chapter)))
            data = try await apiRequest(
                path: "/api/v2/user_rates/\(existing.id)",
                method: "PATCH",
                jsonBody: body,
                accessToken: accessToken
            )
        } else {
            let body = try JSONEncoder().encode(CreatePayload(user_rate: .init(
                user_id: userID,
                target_id: id,
                target_type: "Manga",
                status: "watching",
                chapters: chapter
            )))
            data = try await apiRequest(
                path: "/api/v2/user_rates",
                method: "POST",
                jsonBody: body,
                accessToken: accessToken
            )
        }
        guard let saved = try? JSONDecoder().decode(UserRateDTO.self, from: data),
              saved.user_id == userID,
              saved.target_id == id,
              saved.target_type == "Manga",
              saved.chapters >= chapter else {
            throw ReadingTrackerError.invalid
        }
        return saved.chapters
    }
}
