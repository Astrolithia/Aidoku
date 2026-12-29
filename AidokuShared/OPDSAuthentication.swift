import Foundation

nonisolated enum OPDSAuthentication: String, Codable, Sendable {
    case standard, bearer

    var secretLabel: String { self == .bearer ? "令牌" : "密码" }
}

/// Runtime credentials only. Never encode these or use the token as a local book identity.
nonisolated enum OPDSCredentials: Sendable {
    case anonymous
    case basic(String, String)
    case bearer(String)

    init(authentication: OPDSAuthentication, username: String, secret: String) throws {
        switch authentication {
        case .standard:
            self = username.isEmpty ? .anonymous : .basic(username, secret)
        case .bearer:
            let token = secret.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !token.isEmpty, token.utf8.allSatisfy({ (33...126).contains($0) }) else {
                throw InvalidToken()
            }
            self = .bearer(token)
        }
    }

    struct InvalidToken: LocalizedError {
        var errorDescription: String? { "请输入有效的只读令牌，不要加 Bearer 前缀，也不要包含空格或换行。" }
    }

    /// Always construct a fresh request, including on the return leg of a cross-origin redirect.
    func request(for url: URL, origin: OPDSOrigin, accepts: String, usesCredentials: Bool = true) -> URLRequest? {
        guard let destination = OPDSOrigin(url), !usesCredentials || destination == origin else { return nil }
        var request = URLRequest(url: url, cachePolicy: .reloadIgnoringLocalCacheData)
        request.setValue(accepts, forHTTPHeaderField: "Accept")
        if usesCredentials, case .bearer(let token) = self {
            request.setValue("Bearer " + token, forHTTPHeaderField: "Authorization")
        }
        return request
    }
}
