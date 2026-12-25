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
    var lockToken: String? = nil

    // Only for a PUT expected to succeed, never for a negative precondition probe.
    var acceptedWrite: Bool { [200, 201, 204].contains(status) }

    func strongTag() throws -> String {
        guard let tag, tag.count > 2, tag.count <= 512, tag.first == "\"", tag.last == "\"",
              tag.dropFirst().dropLast().utf8.allSatisfy({ $0 == 33 || (35...126).contains($0) }) else {
            throw DAVFailure.unsafe(tag == nil ? "GET 未返回 ETag" : "GET 返回弱或无效的 ETag")
        }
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
        return .init(status: http.statusCode, tag: http.value(forHTTPHeaderField: "ETag"), data: data,
                     lockToken: http.value(forHTTPHeaderField: "Lock-Token"))
    }
}

nonisolated enum DAVWriteFailure: LocalizedError {
    case denied(String), rateLimit, locked, release(Int), empty, initialization(String)

    var errorDescription: String? {
        switch self {
        case .denied(let method): "服务器拒绝 \(method)（HTTP 403），请检查目录权限、应用授权和流量配额。"
        case .initialization(let reason): "已有文件的排他锁检测通过，但无法安全自动新建。\(reason)"
        case .empty: "云端同步文件为空，可能正在首次同步。请稍后重新预览；若仍为空，请先检查坚果云文件版本，切勿覆盖原记录。"
        case .rateLimit: "服务器限制请求频率（HTTP 429），请稍后重试。"
        case .locked: "文件正在被锁定（HTTP 423）。请等待其他设备完成或锁过期后重新预览。"
        case .release(let code): "释放锁失败（UNLOCK HTTP \(code)），可能已写入。请稍后重新预览。"
        }
    }
}

nonisolated struct DAVClient: Sendable {
    struct Revision: Equatable, Sendable {
        let document: DAVDocument
        let tag: String?
    }
    private var supportsLockFallback: Bool { endpoint.directory.host?.lowercased() == "dav.jianguoyun.com" }
    private let endpoint: DAVEndpoint
    private let authorization: String
    private let transport: any DAVTransport

    init(_ endpoint: DAVEndpoint, password: String, transport: any DAVTransport = DAVHTTP()) throws {
        guard !password.isEmpty else { throw DAVFailure.address }
        self.endpoint = endpoint
        self.transport = transport
        authorization = "Basic " + Data("\(endpoint.username):\(password)".utf8).base64EncodedString()
    }

    private func request(_ method: String, _ file: String? = nil, body: Data? = nil, condition: String? = nil,
                         token: String? = nil, moveTo destination: String? = nil) async throws -> DAVResponse {
        let url = file.map { endpoint.directory.appendingPathComponent($0, isDirectory: false) } ?? endpoint.directory
        guard url.scheme?.lowercased() == "https" else { throw DAVFailure.address }
        var request = URLRequest(url: url, cachePolicy: .reloadIgnoringLocalCacheData)
        request.httpMethod = method
        if let destination {
            // Only caller-generated file names within the same authenticated directory.
            let target = endpoint.directory.appendingPathComponent(destination, isDirectory: false)
            request.setValue(target.absoluteString, forHTTPHeaderField: "Destination")
            request.setValue("F", forHTTPHeaderField: "Overwrite")
        }
        request.setValue(authorization, forHTTPHeaderField: "Authorization")
        request.setValue("no-cache, no-store", forHTTPHeaderField: "Cache-Control")
        if method == "PROPFIND" || method == "LOCK" { request.setValue("0", forHTTPHeaderField: "Depth") }
        if method == "LOCK" { request.setValue("Second-120", forHTTPHeaderField: "Timeout") }
        if let token {
            if method == "UNLOCK" { request.setValue(token, forHTTPHeaderField: "Lock-Token") }
            else { request.setValue("(\(token))", forHTTPHeaderField: "If") }
        }
        if let condition { request.setValue(condition, forHTTPHeaderField: condition == "*" ? "If-None-Match" : "If-Match") }
        if let body {
            request.httpBody = body
            request.setValue(method == "LOCK" ? "application/xml; charset=utf-8" : "application/octet-stream",
                             forHTTPHeaderField: "Content-Type")
        }
        let response = try await transport.send(request)
        switch response.status {
        case 300..<400: throw DAVFailure.redirect
        case 401: throw DAVFailure.auth
        case 403 where supportsLockFallback && condition != nil && file?.hasPrefix("AidokuProbe-") == true:
            return response
        case 403: throw DAVWriteFailure.denied(method)
        case 429: throw DAVWriteFailure.rateLimit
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
        if result.data.isEmpty && supportsLockFallback { throw DAVWriteFailure.empty }
        let document = try DAVDocument.decode(result.data)
        // A GET without a validator is usable only for a read or a subsequent locked comparison.
        let tag = try supportsLockFallback ? (try? result.strongTag()) : result.strongTag()
        return Revision(document: document, tag: tag)
    }

    /// Never switch strategies after sending user data. A late failure can mean a committed PUT.
    enum Method: Sendable { case conditions, lock, conditionalCreate, moveCreate }
    private struct MissingLockTarget: Error {}

    /// Explicit diagnostics use only a fresh random probe. Never write to the sync document.
    @concurrent func testWrite() async throws -> Method {
        let current = try await read()
        return try await verifyConditions(for: current)
    }

    private func verifyConditions(for revision: Revision?) async throws -> Method {
        let name = "AidokuProbe-\(UUID().uuidString).tmp"
        let nonce = Data(UUID().uuidString.utf8)
        let replacement = Data(UUID().uuidString.utf8)
        var create = try await request("PUT", name, body: nonce, condition: "*")
        let refusedConditional = supportsLockFallback && [400, 403, 501].contains(create.status)
        if refusedConditional {
            // A plain PUT here targets only the fresh random probe, never a shared path.
            create = try await request("PUT", name, body: nonce)
        }
        guard create.acceptedWrite else {
            throw DAVFailure.unsafe("创建测试文件 PUT 返回 HTTP \(create.status)")
        }
        do {
            let copy = try await request("GET", name)
            guard copy.status == 200, copy.data == nonce else {
                throw DAVFailure.unsafe("测试文件回读不一致（GET HTTP \(copy.status)）")
            }
            let method: Method
            var canCreate = false
            do {
                if refusedConditional { throw DAVFailure.unsafe("服务器拒绝带 If-None-Match 的测试写入") }
                guard create.status == 201 else { throw DAVFailure.unsafe("新建测试文件返回 HTTP \(create.status)，预期 201") }
                let duplicate = try await request("PUT", name, body: nonce, condition: "*")
                guard duplicate.status == 412 else {
                    throw DAVFailure.unsafe("If-None-Match 防重复创建检查返回 HTTP \(duplicate.status)，预期 412")
                }
                canCreate = true
                let tag = try copy.strongTag()
                if let revision, revision.tag == nil { throw DAVFailure.unsafe("同步文件缺少强 ETag") }
                let stale = try await request("PUT", name, body: nonce, condition: "\"\(UUID().uuidString)\"")
                guard stale.status == 412 else {
                    throw DAVFailure.unsafe("If-Match 旧版本检查返回 HTTP \(stale.status)，预期 412")
                }
                let delete = try await request("DELETE", name, condition: tag)
                guard [200, 204].contains(delete.status) else {
                    throw DAVFailure.unsafe("删除测试文件 DELETE 返回 HTTP \(delete.status)")
                }
                return .conditions
            } catch DAVFailure.unsafe(let detail) where supportsLockFallback {
                do {
                    try await verifyLock(name, nonce: nonce, replacement: replacement)
                    method = canCreate && revision == nil ? .conditionalCreate : .lock
                } catch DAVFailure.unsafe(let reason) {
                    throw DAVFailure.unsafe("\(detail)；坚果云排他锁检查：\(reason)")
                }
            }
            try await deleteProbe(name)
            if case .lock = method, revision == nil {
                do {
                    try await verifyLockedCreation(name, nonce: nonce)
                } catch is MissingLockTarget {
                    // We already proved exclusive locks on existing resources. Only
                    // the initial create needs an alternative to locking an absent URL.
                    do {
                        try await verifyMoveCreation()
                        return .moveCreate
                    } catch DAVFailure.unsafe(let reason) {
                        throw DAVWriteFailure.initialization(reason)
                    } catch DAVWriteFailure.denied("MOVE") {
                        throw DAVWriteFailure.initialization("服务器拒绝 MOVE（HTTP 403）。")
                    }
                }
            }
            return method
        } catch {
            // Only clean up the random probe when it still contains one of our test values.
            if let copy = try? await request("GET", name), copy.status == 200,
               copy.data == nonce || copy.data == replacement {
                if let tag = try? copy.strongTag() { _ = try? await request("DELETE", name, condition: tag) }
                else if supportsLockFallback { _ = try? await request("DELETE", name) }
            }
            throw error
        }
    }

    private static let lockBody = Data("""
    <?xml version="1.0" encoding="utf-8"?>
    <D:lockinfo xmlns:D="DAV:"><D:lockscope><D:exclusive/></D:lockscope>
    <D:locktype><D:write/></D:locktype><D:owner>Aidoku</D:owner></D:lockinfo>
    """.utf8)

    /// RFC 4918 §9.10. The token is an opaque URI, never a URL to visit or a string to log.
    private func withLock(_ name: String, newFileProbe: Bool = false,
                          operation: (String, Bool) async throws -> Void) async throws {
        let response = try await request("LOCK", name, body: Self.lockBody)
        if response.status == 423 { throw DAVWriteFailure.locked }
        if response.status == 404 {
            if newFileProbe { throw MissingLockTarget() }
            if name == DAVEndpoint.filename { throw DAVFailure.changed }
            throw DAVFailure.unsafe("已有测试文件 LOCK 返回 HTTP 404")
        }
        guard [200, 201].contains(response.status) else {
            throw DAVFailure.unsafe("LOCK 返回 HTTP \(response.status)")
        }
        guard let token = response.lockToken, token.first == "<", token.last == ">", token.utf8.count <= 1024,
              token.contains(":"), token.dropFirst().dropLast().utf8.allSatisfy({
                  (33...126).contains($0) && ![34, 40, 41, 60, 62].contains($0)
              }) else { throw DAVFailure.unsafe("LOCK 未返回有效 Lock-Token") }
        do {
            try await operation(token, response.status == 201)
        } catch {
            _ = try? await request("UNLOCK", name, token: token)
            throw error
        }
        let release = try await request("UNLOCK", name, token: token)
        guard [200, 204].contains(release.status) else { throw DAVWriteFailure.release(release.status) }
    }

    private func verifyLock(_ name: String, nonce: Data, replacement: Data) async throws {
        var expired = ""
        try await withLock(name) { token, created in
            guard !created else { throw DAVFailure.unsafe("已有测试文件被当作新文件") }
            expired = token
            let unguarded = try await request("PUT", name, body: nonce)
            guard [412, 423].contains(unguarded.status) else {
                throw DAVFailure.unsafe("未带锁的 PUT 返回 HTTP \(unguarded.status)，预期 412 或 423")
            }
            let wrong = try await request("PUT", name, body: nonce, token: "<urn:uuid:\(UUID().uuidString)>")
            guard [412, 423].contains(wrong.status) else {
                throw DAVFailure.unsafe("错误锁令牌 PUT 返回 HTTP \(wrong.status)，预期 412 或 423")
            }
            // Some servers report 201 even for an update. Prove it replaced the
            // contents without breaking the lock, rather than trusting any 2xx alone.
            let valid = try await request("PUT", name, body: replacement, token: token)
            guard valid.acceptedWrite else {
                throw DAVFailure.unsafe("带锁 PUT 返回 HTTP \(valid.status)")
            }
            let bypass = try await request("PUT", name, body: nonce)
            guard [412, 423].contains(bypass.status) else {
                throw DAVFailure.unsafe("写入后未带锁的 PUT 返回 HTTP \(bypass.status)，预期 412 或 423")
            }
            let updated = try await request("GET", name)
            guard updated.status == 200, updated.data == replacement else {
                throw DAVFailure.unsafe("带锁写入回读不一致（PUT HTTP \(valid.status)，GET HTTP \(updated.status)）")
            }
        }
        // Reject a server that only checks whether a lock currently exists. A lock can
        // expire between the comparison GET and PUT; the old token must then fail too.
        let replay = try await request("PUT", name, body: nonce, token: expired)
        guard replay.status == 412 else {
            throw DAVFailure.unsafe("已释放锁的 PUT 返回 HTTP \(replay.status)，预期 412")
        }
        let check = try await request("GET", name)
        guard check.status == 200, check.data == replacement else { throw DAVFailure.unsafe("释放锁后回读不一致") }
    }

    /// A successful LOCK on a missing URL must provide RFC 4918 creation semantics.
    /// This is still the same random probe, already deleted by the previous test.
    private func verifyLockedCreation(_ name: String, nonce: Data) async throws {
        try await withLock(name, newFileProbe: true) { token, created in
            guard created else { throw DAVFailure.unsafe("锁定新测试文件未返回 HTTP 201") }
            let empty = try await request("GET", name)
            guard empty.status == 200, empty.data.isEmpty else {
                throw DAVFailure.unsafe("锁定新文件后未读到空文件（HTTP \(empty.status)）")
            }
            let write = try await request("PUT", name, body: nonce, token: token)
            guard write.acceptedWrite else { throw DAVFailure.unsafe("锁定新建 PUT 返回 HTTP \(write.status)") }
        }
        let check = try await request("GET", name)
        guard check.status == 200, check.data == nonce else { throw DAVFailure.unsafe("锁定新建回读不一致") }
        let delete = try await request("DELETE", name)
        guard [200, 204].contains(delete.status) else { throw DAVFailure.unsafe("清理新建测试文件返回 HTTP \(delete.status)") }
    }

    /// RFC 4918 §10.6: test both directions. A successful rename alone says nothing
    /// about a server's behaviour if another device creates the destination first.
    private func verifyMoveCreation() async throws {
        let source = "AidokuProbe-\(UUID().uuidString).tmp"
        let target = "AidokuProbe-\(UUID().uuidString).tmp"
        let a = Data(UUID().uuidString.utf8)
        let b = Data(UUID().uuidString.utf8)
        do {
            for (name, value) in [(source, a), (target, b)] {
                let put = try await request("PUT", name, body: value)
                guard put.acceptedWrite else { throw DAVFailure.unsafe("准备改名测试文件返回 HTTP \(put.status)") }
            }
            let collision = try await request("MOVE", source, moveTo: target)
            guard collision.status == 412 else {
                throw DAVFailure.unsafe("新文件 LOCK 返回 404；MOVE 防覆盖检查返回 HTTP \(collision.status)，预期 412")
            }
            let kept = try await request("GET", target)
            let original = try await request("GET", source)
            guard kept.status == 200, kept.data == b, original.status == 200, original.data == a else {
                throw DAVFailure.unsafe("MOVE 请求被拒绝，但测试文件内容发生变化")
            }
            try await deleteProbe(target)
            let created = try await request("MOVE", source, moveTo: target)
            guard created.status == 201 else { throw DAVFailure.unsafe("MOVE 首次创建返回 HTTP \(created.status)，预期 201") }
            let moved = try await request("GET", target)
            let old = try await request("GET", source)
            guard moved.status == 200, moved.data == a, old.status == 404 else {
                throw DAVFailure.unsafe("MOVE 首次创建回读不一致")
            }
            try await deleteProbe(target)
        } catch {
            for name in [source, target] {
                if let copy = try? await request("GET", name), copy.status == 200, copy.data == a || copy.data == b {
                    try? await deleteProbe(name)
                }
            }
            throw error
        }
    }

    private func deleteProbe(_ name: String) async throws {
        guard name.hasPrefix("AidokuProbe-") else { throw DAVFailure.invalid }
        let deleted = try await request("DELETE", name)
        guard [200, 204].contains(deleted.status) else {
            throw DAVFailure.unsafe("清理临时文件返回 HTTP \(deleted.status)")
        }
    }

    /// Upload only after explicit confirmation. Never PUT or DELETE the live path.
    /// There is no retry or fallback after a MOVE with an ambiguous outcome.
    private func createByMove(_ data: Data, document: DAVDocument) async throws {
        guard try await read() == nil else { throw DAVFailure.changed }
        let stage = "AidokuStage-\(UUID().uuidString).plist"
        do {
            let upload = try await request("PUT", stage, body: data)
            guard upload.acceptedWrite else { throw DAVFailure.status(upload.status) }
            let copy = try await request("GET", stage)
            guard copy.status == 200, copy.data == data else { throw DAVFailure.unsafe("首次同步暂存文件回读不一致") }
            try Task.checkCancellation()
            let moved = try await request("MOVE", stage, moveTo: DAVEndpoint.filename)
            if [409, 412, 423].contains(moved.status) { throw DAVFailure.changed }
            guard moved.status == 201 else { throw DAVFailure.status(moved.status) }
            guard try await read()?.document == document else { throw DAVFailure.changed }
        } catch {
            if let copy = try? await request("GET", stage), copy.status == 200, copy.data == data {
                _ = try? await request("DELETE", stage)
            }
            throw error
        }
    }

    private func lockedPublish(_ data: Data, document: DAVDocument, against revision: Revision?) async throws {
        let name = DAVEndpoint.filename
        guard try await read()?.document == revision?.document else { throw DAVFailure.changed }
        try await withLock(name) { token, created in
            let current = try await request("GET", name)
            if let revision {
                guard !created, current.status == 200, try DAVDocument.decode(current.data) == revision.document else {
                    throw DAVFailure.changed
                }
            } else {
                // On first creation accept only our own new empty resource, never an
                // existing (even empty) file from a different client or a failed restore.
                guard created, current.status == 200, current.data.isEmpty else { throw DAVFailure.changed }
            }
            try Task.checkCancellation()
            let result = try await request("PUT", name, body: data, token: token)
            guard result.acceptedWrite else {
                if [409, 412, 423].contains(result.status) { throw DAVFailure.changed }
                throw DAVFailure.status(result.status)
            }
            guard try await read()?.document == document else { throw DAVFailure.changed }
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
        let method = try await verifyConditions(for: revision)
        try Task.checkCancellation()
        if case .moveCreate = method {
            guard revision == nil else { throw DAVFailure.changed }
            try await createByMove(data, document: plan.target)
            return
        }
        if case .lock = method {
            try await lockedPublish(data, document: plan.target, against: revision)
            return
        }
        if let revision, revision.tag == nil { throw DAVFailure.unsafe("原文件缺少强 ETag") }
        let result = try await request("PUT", DAVEndpoint.filename, body: data, condition: revision?.tag ?? "*")
        if result.status == 412 || result.status == 409 { throw DAVFailure.changed }
        guard result.acceptedWrite else { throw DAVFailure.status(result.status) }
        guard let stored = try await read(), stored.document == plan.target else { throw DAVFailure.changed }
        if let revision, stored.tag == revision.tag { throw DAVFailure.changed }
    }
}
