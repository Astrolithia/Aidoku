import Foundation

nonisolated struct DAVEndpoint: Codable, Equatable, Sendable {
    let directory: URL
    let username: String
    static let filename = "AidokuSync-v1.plist"

    init(address: String, username: String) throws {
        let text = address.trimmingCharacters(in: .whitespacesAndNewlines)
        let account = username.trimmingCharacters(in: .whitespacesAndNewlines)
        guard let parts = URLComponents(string: text), parts.scheme?.lowercased() == "https",
              let host = parts.host, !host.isEmpty, parts.user == nil, parts.password == nil,
              parts.query == nil, parts.fragment == nil, !parts.path.contains("\\"),
              !parts.path.split(separator: "/").contains(".."),
              !account.isEmpty, !account.contains(":"), !account.contains(where: \.isNewline),
              let url = parts.url else { throw DAVFailure.address }
        directory = url.hasDirectoryPath ? url : url.appendingPathComponent("", isDirectory: true)
        self.username = account
    }
}

nonisolated struct DAVResponse: Sendable {
    let status: Int
    let tag: String?
    let data: Data

    func strongTag() throws -> String {
        guard let tag, tag.count > 2, tag.count <= 512, tag.first == "\"", tag.last == "\"",
              tag.dropFirst().dropLast().utf8.allSatisfy({ $0 == 33 || (35...126).contains($0) }) else { throw DAVFailure.unsafe }
        return tag
    }
}

nonisolated protocol DAVTransport: Sendable {
    func send(_ request: URLRequest) async throws -> DAVResponse
}

private nonisolated final class DAVNoRedirect: NSObject, URLSessionTaskDelegate {
    func urlSession(_ session: URLSession, task: URLSessionTask, willPerformHTTPRedirection response: HTTPURLResponse,
                    newRequest request: URLRequest, completionHandler: @escaping @Sendable (URLRequest?) -> Void) {
        completionHandler(nil)
    }
}

nonisolated struct DAVHTTP: DAVTransport {
    @concurrent func send(_ request: URLRequest) async throws -> DAVResponse {
        let configuration = URLSessionConfiguration.ephemeral
        configuration.urlCache = nil
        configuration.urlCredentialStorage = nil
        configuration.httpCookieStorage = nil
        configuration.httpShouldSetCookies = false
        configuration.timeoutIntervalForRequest = 25
        configuration.timeoutIntervalForResource = 90
        let session = URLSession(configuration: configuration)
        defer { session.invalidateAndCancel() }
        let (bytes, response) = try await session.bytes(for: request, delegate: DAVNoRedirect())
        guard let http = response as? HTTPURLResponse, response.url == request.url else { throw DAVFailure.redirect }
        var data = Data()
        if (200..<300).contains(http.statusCode) && (request.httpMethod == "GET" || request.httpMethod == "PROPFIND") {
            guard http.expectedContentLength <= DAVDocument.limit else { throw DAVFailure.tooLarge }
            for try await byte in bytes {
                guard data.count < DAVDocument.limit else { throw DAVFailure.tooLarge }
                data.append(byte)
            }
        }
        return .init(status: http.statusCode, tag: http.value(forHTTPHeaderField: "ETag"), data: data)
    }
}

nonisolated struct DAVClient: Sendable {
    struct Revision: Equatable, Sendable {
        let document: DAVDocument
        let tag: String
    }
    private let endpoint: DAVEndpoint
    private let authorization: String
    private let transport: any DAVTransport

    init(_ endpoint: DAVEndpoint, password: String, transport: any DAVTransport = DAVHTTP()) throws {
        guard !password.isEmpty else { throw DAVFailure.address }
        self.endpoint = endpoint
        self.transport = transport
        authorization = "Basic " + Data("\(endpoint.username):\(password)".utf8).base64EncodedString()
    }

    private func request(_ method: String, _ file: String? = nil, body: Data? = nil, condition: String? = nil) async throws -> DAVResponse {
        let url = file.map { endpoint.directory.appendingPathComponent($0, isDirectory: false) } ?? endpoint.directory
        guard url.scheme?.lowercased() == "https" else { throw DAVFailure.address }
        var request = URLRequest(url: url, cachePolicy: .reloadIgnoringLocalCacheData)
        request.httpMethod = method
        request.setValue(authorization, forHTTPHeaderField: "Authorization")
        request.setValue("no-cache, no-store", forHTTPHeaderField: "Cache-Control")
        if method == "PROPFIND" { request.setValue("0", forHTTPHeaderField: "Depth") }
        if let condition { request.setValue(condition, forHTTPHeaderField: condition == "*" ? "If-None-Match" : "If-Match") }
        if let body {
            request.httpBody = body
            request.setValue("application/octet-stream", forHTTPHeaderField: "Content-Type")
        }
        let response = try await transport.send(request)
        switch response.status {
        case 300..<400: throw DAVFailure.redirect
        case 401, 403: throw DAVFailure.auth
        default: return response
        }
    }

    func test() async throws {
        let response = try await request("PROPFIND")
        guard response.status == 207 else { throw DAVFailure.status(response.status) }
        _ = try await read()
    }

    @concurrent func read() async throws -> Revision? {
        let result = try await request("GET", DAVEndpoint.filename)
        if result.status == 404 { return nil }
        guard result.status == 200 else { throw DAVFailure.status(result.status) }
        return try Revision(document: DAVDocument.decode(result.data), tag: result.strongTag())
    }

    /// Exercise both preconditions against a disposable random file, never the user's library.
    /// A server returning 2xx for stale writes must not receive the real payload.
    private func verifyConditions() async throws {
        let name = "AidokuProbe-\(UUID().uuidString).tmp"
        let nonce = Data(UUID().uuidString.utf8)
        let create = try await request("PUT", name, body: nonce, condition: "*")
        guard create.status == 201 else { throw DAVFailure.unsafe }
        do {
            let copy = try await request("GET", name)
            guard copy.status == 200, copy.data == nonce else { throw DAVFailure.unsafe }
            let tag = try copy.strongTag()
            let duplicate = try await request("PUT", name, body: nonce, condition: "*")
            guard duplicate.status == 412 else { throw DAVFailure.unsafe }
            let stale = try await request("PUT", name, body: nonce, condition: "\"\(UUID().uuidString)\"")
            guard stale.status == 412 else { throw DAVFailure.unsafe }
            let delete = try await request("DELETE", name, condition: tag)
            guard [200, 204].contains(delete.status) else { throw DAVFailure.unsafe }
        } catch {
            if let copy = try? await request("GET", name), copy.data == nonce, let tag = try? copy.strongTag() {
                _ = try? await request("DELETE", name, condition: tag)
            }
            throw error
        }
    }

    @concurrent func publish(_ plan: DAVPlan, against revision: Revision?) async throws {
        guard revision?.document == plan.remote else { throw DAVFailure.changed }
        guard plan.uploads else {
            guard try await read() == revision else { throw DAVFailure.changed }
            return
        }
        let data = try plan.target.encoded()
        guard try DAVDocument.decode(data) == plan.target else { throw DAVFailure.invalid }
        try await verifyConditions()
        try Task.checkCancellation()
        let result = try await request("PUT", DAVEndpoint.filename, body: data, condition: revision?.tag ?? "*")
        if result.status == 412 || result.status == 409 { throw DAVFailure.changed }
        guard [200, 201, 204].contains(result.status) else { throw DAVFailure.status(result.status) }
        guard let stored = try await read(), stored.document == plan.target, stored.tag != revision?.tag else { throw DAVFailure.changed }
    }
}
