import Foundation

/// Credentials are sent only to the fixed AniList GraphQL API host, never to redirects.
private nonisolated final class AniListNoRedirect: NSObject, URLSessionTaskDelegate {
    func urlSession(_ session: URLSession, task: URLSessionTask, willPerformHTTPRedirection response: HTTPURLResponse,
                    newRequest request: URLRequest, completionHandler: @escaping @Sendable (URLRequest?) -> Void) {
        completionHandler(nil)
    }
}

nonisolated struct AniListClient: Sendable {
    struct User: Codable, Equatable, Sendable {
        let id: Int
        let name: String
    }

    struct Media: Equatable, Sendable, Identifiable {
        let id: Int
        let title: String
        let chapters: Int?
        let progress: Int
        let inList: Bool
    }

    enum Failure: LocalizedError, Equatable {
        case authorization, missing, notManga, invalid, limited, network, busy, duplicate, account, paused, exceedsTotal
        var errorDescription: String? {
            switch self {
            case .authorization: "AniList 访问令牌无效、已过期或权限不足，请更新令牌。"
            case .missing: "未找到对应的 AniList 漫画条目，请核对条目 ID。"
            case .notManga: "只能绑定 AniList 的漫画 / 轻小说（MANGA）条目。"
            case .invalid: "无法核实 AniList 返回的账号或条目信息。"
            case .limited: "AniList 请求过于频繁，请稍后重试。"
            case .network: "未能连接 AniList，请检查网络后重试。"
            case .busy: "账号正在变更，请稍后重试。"
            case .duplicate: "这本书或该 AniList 条目已有绑定，请先解绑。"
            case .account: "账号已变化，请重新核对。切换账号需先退出原账号。"
            case .paused: "无痕阅读期间暂停上报。"
            case .exceedsTotal: "章号超过条目总章节数，请核对绑定。"
            }
        }
    }

    typealias Send = @Sendable (URLRequest) async throws -> (Data, Int)
    private let send: Send
    init(send: @escaping Send = { try await AniListClient.live($0) }) { self.send = send }

    private static let endpoint = URL(string: "https://graphql.anilist.co")!

    private static func live(_ request: URLRequest) async throws -> (Data, Int) {
        let config = URLSessionConfiguration.ephemeral
        config.urlCache = nil
        config.urlCredentialStorage = nil
        config.httpCookieStorage = nil
        config.httpShouldSetCookies = false
        config.timeoutIntervalForRequest = 20
        config.timeoutIntervalForResource = 25
        let session = URLSession(configuration: config)
        defer { session.invalidateAndCancel() }
        let (data, response) = try await session.data(for: request, delegate: AniListNoRedirect())
        guard let http = response as? HTTPURLResponse, response.url == request.url else { throw Failure.invalid }
        return (data, http.statusCode)
    }

    private struct GraphQLRequest<Variables: Encodable>: Encodable {
        let query: String
        let variables: Variables
    }

    private struct EmptyVariables: Encodable {}

    private struct GraphQLErrorItem: Decodable {
        let status: Int?
        let message: String?
    }

    private struct GraphQLResponse<Payload: Decodable>: Decodable {
        let data: Payload?
        let errors: [GraphQLErrorItem]?
    }

    private func execute<Variables: Encodable, Payload: Decodable>(
        query: String, variables: Variables, token: String
    ) async throws -> Payload {
        guard !token.isEmpty, token.utf8.count <= 4096,
              token.utf8.allSatisfy({ (33...126).contains($0) }) else { throw Failure.authorization }
        var request = URLRequest(url: Self.endpoint)
        request.httpMethod = "POST"
        request.setValue("Astrolithia/Shiori (https://github.com/Astrolithia/Shiori)", forHTTPHeaderField: "User-Agent")
        request.setValue("Bearer " + token, forHTTPHeaderField: "Authorization")
        request.setValue("application/json", forHTTPHeaderField: "Content-Type")
        request.setValue("application/json", forHTTPHeaderField: "Accept")
        request.httpBody = try JSONEncoder().encode(GraphQLRequest(query: query, variables: variables))
        try Task.checkCancellation()
        let (data, status) = try await send(request)
        switch status {
        case 200:
            guard let decoded = try? JSONDecoder().decode(GraphQLResponse<Payload>.self, from: data) else {
                throw Failure.invalid
            }
            if let errors = decoded.errors, !errors.isEmpty {
                if errors.contains(where: { $0.status == 401 || $0.status == 403 }) { throw Failure.authorization }
                if errors.contains(where: { $0.status == 404 }) { throw Failure.missing }
                if errors.contains(where: { $0.status == 429 }) { throw Failure.limited }
                if decoded.data == nil { throw Failure.invalid }
            }
            guard let payload = decoded.data else { throw Failure.invalid }
            return payload
        case 401, 403: throw Failure.authorization
        case 404: throw Failure.missing
        case 429: throw Failure.limited
        case 500...599: throw Failure.network
        default: throw Failure.invalid
        }
    }

    private struct ViewerPayload: Decodable {
        let Viewer: User?
    }

    func viewer(token: String) async throws -> User {
        let query = "query { Viewer { id name } }"
        let payload: ViewerPayload = try await execute(query: query, variables: EmptyVariables(), token: token)
        guard let user = payload.Viewer, user.id > 0, !user.name.isEmpty, user.name.utf8.count <= 128 else {
            throw Failure.invalid
        }
        return user
    }

    private struct MediaDTO: Decodable {
        struct Title: Decodable {
            let userPreferred: String?
            let romaji: String?
            let english: String?
            let native: String?

            var display: String {
                for candidate in [userPreferred, native, english, romaji] {
                    if let text = candidate?.trimmingCharacters(in: .whitespacesAndNewlines), !text.isEmpty {
                        return text
                    }
                }
                return ""
            }
        }
        struct Entry: Decodable {
            let id: Int?
            let progress: Int?
        }

        let id: Int
        let type: String?
        let chapters: Int?
        let title: Title?
        let mediaListEntry: Entry?

        var resolved: Media? {
            guard id > 0, let name = title?.display, !name.isEmpty else { return nil }
            let progress = mediaListEntry?.progress ?? 0
            guard progress >= 0 else { return nil }
            return Media(id: id, title: name, chapters: chapters, progress: progress, inList: mediaListEntry != nil)
        }
    }

    private struct MediaPayload: Decodable {
        let Media: MediaDTO?
    }

    private struct MediaVariables: Encodable {
        let id: Int
    }

    func media(_ id: Int, token: String) async throws -> Media {
        guard id > 0 else { throw Failure.missing }
        let query = """
        query ($id: Int!) {
          Media(id: $id) {
            id
            type
            chapters
            title { userPreferred romaji english native }
            mediaListEntry { id progress }
          }
        }
        """
        let payload: MediaPayload = try await execute(query: query, variables: MediaVariables(id: id), token: token)
        guard let dto = payload.Media else { throw Failure.missing }
        guard dto.id == id else { throw Failure.invalid }
        guard dto.type == "MANGA" else { throw Failure.notManga }
        guard let media = dto.resolved else { throw Failure.invalid }
        return media
    }

    private struct SearchPayload: Decodable {
        struct Page: Decodable {
            let media: [MediaDTO]?
        }
        let Page: Page?
    }

    private struct SearchVariables: Encodable {
        let search: String
    }

    func search(_ queryText: String, token: String) async throws -> [Media] {
        let trimmed = queryText.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty, trimmed.utf8.count <= 200 else { return [] }
        let query = """
        query ($search: String!) {
          Page(page: 1, perPage: 8) {
            media(search: $search, type: MANGA) {
              id
              type
              chapters
              title { userPreferred romaji english native }
              mediaListEntry { id progress }
            }
          }
        }
        """
        let payload: SearchPayload = try await execute(
            query: query, variables: SearchVariables(search: trimmed), token: token
        )
        return (payload.Page?.media ?? [])
            .filter { $0.type == "MANGA" }
            .compactMap(\.resolved)
    }

    private struct SaveVariables: Encodable {
        let mediaId: Int
        let progress: Int
    }

    private struct SavePayload: Decodable {
        struct Saved: Decodable {
            let id: Int?
            let mediaId: Int?
            let progress: Int?
        }
        let SaveMediaListEntry: Saved?
    }

    /// Updates remote progress and returns the server-confirmed progress (always >= `chapter`),
    /// verifying that the returned entry belongs to `id`.
    func update(_ id: Int, chapter: Int, token: String) async throws -> Int {
        guard id > 0, chapter > 0 else { throw Failure.invalid }
        let query = """
        mutation ($mediaId: Int!, $progress: Int!) {
          SaveMediaListEntry(mediaId: $mediaId, progress: $progress) {
            id
            mediaId
            progress
          }
        }
        """
        let payload: SavePayload = try await execute(
            query: query, variables: SaveVariables(mediaId: id, progress: chapter), token: token
        )
        guard let saved = payload.SaveMediaListEntry,
              saved.mediaId == id,
              let savedProgress = saved.progress,
              savedProgress >= chapter else {
            throw Failure.invalid
        }
        return savedProgress
    }
}
