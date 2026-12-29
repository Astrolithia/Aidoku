import Foundation

/// Credentials are sent only to the fixed API host, never to a redirect or subject URL.
private nonisolated final class BangumiNoRedirect: NSObject, URLSessionTaskDelegate {
    func urlSession(_ session: URLSession, task: URLSessionTask, willPerformHTTPRedirection response: HTTPURLResponse,
                    newRequest request: URLRequest, completionHandler: @escaping @Sendable (URLRequest?) -> Void) {
        completionHandler(nil)
    }
}

nonisolated struct BangumiClient: Sendable {
    struct User: Codable, Sendable {
        let id: Int
        let username: String
        let nickname: String
    }

    struct Collection: Decodable, Sendable {
        struct Subject: Decodable, Sendable {
            let id: Int
            let name: String
            let name_cn: String
            let eps: Int?

            var title: String { name_cn.isEmpty ? name : name_cn }
        }
        let subject_id: Int
        let subject_type: Int
        let ep_status: Int
        let subject: Subject?
    }

    enum Failure: LocalizedError {
        case authorization, missing, notBook, invalid, limited, network, busy, duplicate, account, paused, exceedsTotal
        var errorDescription: String? {
            switch self {
            case .authorization: "令牌无效、已过期或没有收藏写入权限，请更新令牌。"
            case .missing: "未找到收藏，请先在 Bangumi 收藏这本书，并核对条目 ID。"
            case .notBook: "只能绑定 Bangumi 的书籍条目。"
            case .invalid: "无法核实 Bangumi 返回的账号或书籍信息。"
            case .limited: "请求过于频繁，请稍后重试。"
            case .network: "未能连接 Bangumi，请检查网络后重试。"
            case .busy: "账号正在变更，请稍后重试。"
            case .duplicate: "这本书或该条目已有绑定，请先解绑。"
            case .account: "账号已变化，请重新核对。切换账号需先退出原账号。"
            case .paused: "无痕阅读期间暂停上报。"
            case .exceedsTotal: "章号超过条目总章节数，请核对绑定。"
            }
        }
    }

    typealias Send = @Sendable (URLRequest) async throws -> (Data, Int)
    private let send: Send
    init(send: @escaping Send = { try await BangumiClient.live($0) }) { self.send = send }

    private static func live(_ request: URLRequest) async throws -> (Data, Int) {
        let config = URLSessionConfiguration.ephemeral
        config.urlCache = nil
        config.urlCredentialStorage = nil
        config.httpCookieStorage = nil
        config.timeoutIntervalForResource = 25
        let session = URLSession(configuration: config)
        defer { session.invalidateAndCancel() }
        let (data, response) = try await session.data(for: request, delegate: BangumiNoRedirect())
        guard let http = response as? HTTPURLResponse, response.url == request.url else { throw Failure.invalid }
        return (data, http.statusCode)
    }

    private func request(_ path: String, token: String, chapter: Int? = nil) async throws -> Data {
        guard let url = URL(string: "https://api.bgm.tv/v0/" + path),
              !token.isEmpty, token.utf8.allSatisfy({ (33...126).contains($0) }) else { throw Failure.authorization }
        var request = URLRequest(url: url)
        request.setValue("Astrolithia/Shiori (https://github.com/Astrolithia/Aidoku)", forHTTPHeaderField: "User-Agent")
        request.setValue("Bearer " + token, forHTTPHeaderField: "Authorization")
        if let chapter {
            request.httpMethod = "PATCH"
            request.httpBody = try JSONEncoder().encode(["ep_status": chapter])
            request.setValue("application/json", forHTTPHeaderField: "Content-Type")
        }
        try Task.checkCancellation()
        let (data, status) = try await send(request)
        switch status {
        case 200: return data
        case 204 where chapter != nil: return data
        case 401, 403: throw Failure.authorization
        case 404: throw Failure.missing
        case 429: throw Failure.limited
        case 500...599: throw Failure.network
        default: throw Failure.invalid
        }
    }

    func me(token: String) async throws -> User {
        let data = try await request("me", token: token)
        guard let user = try? JSONDecoder().decode(User.self, from: data), user.id > 0, !user.username.isEmpty,
              user.username.allSatisfy({ $0.isASCII && ($0.isLetter || $0.isNumber || $0 == "_") }) else { throw Failure.invalid }
        return user
    }

    func collection(_ id: Int, user: User, token: String) async throws -> Collection {
        let data = try await request("users/\(user.username)/collections/\(id)", token: token)
        guard let item = try? JSONDecoder().decode(Collection.self, from: data), item.subject_id == id,
              item.ep_status >= 0 else { throw Failure.invalid }
        guard item.subject_type == 1 else { throw Failure.notBook }
        guard let subject = item.subject, subject.id == id, !subject.title.isEmpty else { throw Failure.invalid }
        return item
    }

    func update(_ id: Int, chapter: Int, token: String) async throws {
        _ = try await request("users/-/collections/\(id)", token: token, chapter: chapter)
    }
}
