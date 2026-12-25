import Foundation

nonisolated struct DAVEndpoint: Codable, Equatable, Sendable {
    let directory: URL
    let username: String
    var isJianguoyun: Bool { directory.host?.lowercased() == "dav.jianguoyun.com" }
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
        case 403: throw DAVWriteFailure.denied(method)
        case 429: throw DAVWriteFailure.rateLimit
        default: return response
        }
    }

    @discardableResult
    func test() async throws -> Revision? {
        let response = try await request("PROPFIND")
        guard response.status == 207 else { throw DAVFailure.status(response.status) }
        return try await read()
    }

    @concurrent func read() async throws -> Revision? {
        let result = try await request("GET", DAVEndpoint.filename)
        if result.status == 404 { return nil }
        guard result.status == 200 else { throw DAVFailure.status(result.status) }
        if result.data.isEmpty && endpoint.isJianguoyun { throw DAVWriteFailure.empty }
        let document = try DAVDocument.decode(result.data)
        // A GET without a validator is usable only for a read or a subsequent locked comparison.
        let tag = try endpoint.isJianguoyun ? (try? result.strongTag()) : result.strongTag()
        return Revision(document: document, tag: tag)
    }

    // Stored inside a single connection, never shared between devices or users.
    struct Verification: Codable, Sendable {
        let endpoint: DAVEndpoint
        let checked: Date
        let creation: Bool

        func valid(for target: DAVEndpoint, creating: Bool, now: Date = .now) -> Bool {
            target.isJianguoyun && target == endpoint && (!creating || creation)
                && (0..<86_400).contains(now.timeIntervalSince(checked))
        }
    }

    struct Diagnostics: Sendable {
        var lines: [String] = []
        var text: String { lines.joined(separator: "\n") }

        mutating func failure(_ error: Error) {
            // Do not include transport errors, response bodies, account data or lock tokens.
            switch error {
            case DAVFailure.unsafe(let reason): lines.append("未通过：" + reason)
            case let known as DAVFailure: lines.append(known.localizedDescription)
            case let known as DAVWriteFailure: lines.append(known.localizedDescription)
            default: lines.append("检测中断，请检查网络后重试。")
            }
        }
    }

    func diagnose(_ report: inout Diagnostics) async throws -> Verification? {
        let revision = try await test()
        return try await diagnose(&report, after: revision)
    }

    func diagnose(_ report: inout Diagnostics, after revision: Revision?) async throws -> Verification? {
        report.lines.append(endpoint.isJianguoyun ? "坚果云 · 安全写入检测" : "标准 WebDAV · 安全写入检测")
        report.lines.append("目录访问通过 · " + (revision == nil ? "尚未初始化" : "同步文件可读"))
        if !endpoint.isJianguoyun {
            try await verifyConditions()
            report.lines.append("强 ETag、条件新建和旧版本保护通过")
            return nil
        }
        return try await verifyCompatibility(creating: revision == nil, full: true, report: &report)
    }

    private func verifyCompatibility(creating: Bool, full: Bool, report: inout Diagnostics) async throws -> Verification {
        report.lines.append("不使用条件新建或裸 ETag 更新")
        var lockError: Error?
        do {
            try await verifyUpdate()
            report.lines.append("排他锁通过 · 无令牌、错误令牌和释放后重放均被拒绝")
            report.lines.append("带锁更新、写后回读与解锁通过")
        } catch DAVFailure.unsafe(let reason) {
            let failure = DAVFailure.unsafe("排他锁：" + reason)
            lockError = failure
        } catch DAVWriteFailure.denied("LOCK") {
            lockError = DAVWriteFailure.denied("LOCK")
        }
        // A failed lock probe must not hide independent MOVE results. Stop on
        // transport/auth/rate errors rather than issuing more diagnostic traffic.
        var creation = false
        if full || (creating && lockError == nil) {
            do {
                try await verifyMoveCreation(report: &report)
                creation = true
            } catch DAVFailure.unsafe(let reason) {
                if creating && lockError == nil { throw DAVWriteFailure.initialization(reason) }
                report.lines.append("首建未通过：" + reason)
            } catch DAVWriteFailure.denied("MOVE") {
                if creating && lockError == nil { throw DAVWriteFailure.initialization("服务器拒绝 MOVE（HTTP 403）。") }
                report.lines.append("首建未通过：MOVE 被拒绝（HTTP 403）")
            }
        }
        if let lockError { throw lockError }
        return Verification(endpoint: endpoint, checked: .now, creation: creation)
    }

    private func verifyUpdate() async throws {
        let name = "AidokuProbe-\(UUID().uuidString).tmp"
        let nonce = Data(UUID().uuidString.utf8)
        let replacement = Data(UUID().uuidString.utf8)
        do {
            let create = try await request("PUT", name, body: nonce)
            guard create.acceptedWrite else { throw DAVFailure.unsafe("临时文件 PUT 返回 HTTP \(create.status)") }
            try await checkProbe(name, expected: nonce)
            try await verifyLock(name, nonce: nonce, replacement: replacement)
            try await deleteProbe(name)
        } catch {
            await cleanProbe(name, values: [nonce, replacement])
            throw error
        }
    }

    private func checkProbe(_ name: String, expected: Data) async throws {
        let copy = try await request("GET", name)
        guard copy.status == 200, copy.data == expected else { throw DAVFailure.unsafe("临时文件回读不一致") }
    }

    private func cleanProbe(_ name: String, values: [Data]) async {
        if let copy = try? await request("GET", name), copy.status == 200, values.contains(copy.data) {
            try? await deleteProbe(name)
        }
    }

    private func verifyConditions() async throws {
        let name = "AidokuProbe-\(UUID().uuidString).tmp"
        let nonce = Data(UUID().uuidString.utf8)
        let create = try await request("PUT", name, body: nonce, condition: "*")
        guard create.status == 201 else { throw DAVFailure.unsafe("新建测试文件返回 HTTP \(create.status)，预期 201") }
        do {
            let copy = try await request("GET", name)
            guard copy.status == 200, copy.data == nonce else { throw DAVFailure.unsafe("测试文件回读不一致") }
            let tag = try copy.strongTag()
            let duplicate = try await request("PUT", name, body: nonce, condition: "*")
            guard duplicate.status == 412 else {
                throw DAVFailure.unsafe("If-None-Match 防重复创建检查返回 HTTP \(duplicate.status)，预期 412")
            }
            let stale = try await request("PUT", name, body: nonce, condition: "\"\(UUID().uuidString)\"")
            guard stale.status == 412 else { throw DAVFailure.unsafe("If-Match 旧版本检查返回 HTTP \(stale.status)，预期 412") }
            let delete = try await request("DELETE", name, condition: tag)
            guard [200, 204].contains(delete.status) else { throw DAVFailure.unsafe("删除测试文件 DELETE 返回 HTTP \(delete.status)") }
        } catch {
            if let copy = try? await request("GET", name), copy.status == 200, copy.data == nonce,
               let tag = try? copy.strongTag() { _ = try? await request("DELETE", name, condition: tag) }
            throw error
        }
    }

    private static let lockBody = Data("""
    <?xml version="1.0" encoding="utf-8"?>
    <D:lockinfo xmlns:D="DAV:"><D:lockscope><D:exclusive/></D:lockscope>
    <D:locktype><D:write/></D:locktype><D:owner>Aidoku</D:owner></D:lockinfo>
    """.utf8)

    /// RFC 4918 §9.10. The token is an opaque URI, never a URL to visit or a string to log.
    private func withLock(_ name: String,
                          operation: (String, Bool) async throws -> Void) async throws {
        let response = try await request("LOCK", name, body: Self.lockBody)
        if response.status == 423 { throw DAVWriteFailure.locked }
        if response.status == 404 {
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
            let unguarded = try await request("PUT", name, body: replacement)
            guard [412, 423].contains(unguarded.status) else {
                throw DAVFailure.unsafe("未带锁的 PUT 返回 HTTP \(unguarded.status)，预期 412 或 423")
            }
            try await checkProbe(name, expected: nonce)
            let wrong = try await request("PUT", name, body: replacement, token: "<urn:uuid:\(UUID().uuidString)>")
            guard [412, 423].contains(wrong.status) else {
                throw DAVFailure.unsafe("错误锁令牌 PUT 返回 HTTP \(wrong.status)，预期 412 或 423")
            }
            try await checkProbe(name, expected: nonce)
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

    // Jianguoyun uses 409 for an occupied destination. Prove both postconditions,
    // then race two independent source files against a fresh third name.
    private func verifyMoveCreation(report: inout Diagnostics) async throws {
        let source = "AidokuProbe-\(UUID().uuidString).tmp"
        let target = "AidokuProbe-\(UUID().uuidString).tmp"
        let destination = "AidokuProbe-\(UUID().uuidString).tmp"
        let a = Data(UUID().uuidString.utf8)
        let b = Data(UUID().uuidString.utf8)
        do {
            for (name, value) in [(source, a), (target, b)] {
                let put = try await request("PUT", name, body: value)
                guard put.acceptedWrite else { throw DAVFailure.unsafe("准备 MOVE 测试文件返回 HTTP \(put.status)") }
                try await checkProbe(name, expected: value)
            }
            let collision = try await request("MOVE", source, moveTo: target)
            guard [409, 412].contains(collision.status) else {
                throw DAVFailure.unsafe("MOVE 防覆盖返回 HTTP \(collision.status)，预期 409 或 412")
            }
            try await checkProbe(target, expected: b)
            try await checkProbe(source, expected: a)
            report.lines.append("防覆盖通过 · MOVE \(collision.status)，两份原文均保留")
            async let first = request("MOVE", source, moveTo: destination)
            async let second = request("MOVE", target, moveTo: destination)
            let (left, right) = try await (first.status, second.status)
            let won = left == 201
            let rejected = won ? right : left
            guard (won || right == 201), [409, 412].contains(rejected) else {
                throw DAVFailure.unsafe("MOVE 并发首建返回 HTTP \(left) / \(right)，应只有一方成功")
            }
            try await checkProbe(destination, expected: won ? a : b)
            try await checkProbe(won ? target : source, expected: won ? b : a)
            guard try await request("GET", won ? source : target).status == 404 else {
                throw DAVFailure.unsafe("MOVE 后源文件未消失")
            }
            report.lines.append("并发首建通过 · 201 / \(rejected)，胜者内容正确，另一份暂存仍在")
            try await deleteProbe(destination)
            try await deleteProbe(won ? target : source)
        } catch {
            for name in [source, target, destination] { await cleanProbe(name, values: [a, b]) }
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
            if moved.status == 423 { throw DAVWriteFailure.locked }
            if [409, 412].contains(moved.status) {
                guard try await read() != nil else { throw DAVFailure.status(moved.status) }
                throw DAVFailure.changed
            }
            guard moved.status == 201 else { throw DAVFailure.status(moved.status) }
            guard try await read()?.document == document else { throw DAVFailure.changed }
        } catch {
            if let copy = try? await request("GET", stage), copy.status == 200, copy.data == data {
                _ = try? await request("DELETE", stage)
            }
            throw error
        }
    }

    private func lockedPublish(_ data: Data, document: DAVDocument, against revision: Revision) async throws {
        let name = DAVEndpoint.filename
        guard try await read()?.document == revision.document else { throw DAVFailure.changed }
        try await withLock(name) { token, created in
            guard !created, try await read()?.document == revision.document else { throw DAVFailure.changed }
            try Task.checkCancellation()
            let result = try await request("PUT", name, body: data, token: token)
            guard result.acceptedWrite else {
                if [409, 412, 423].contains(result.status) { throw DAVFailure.changed }
                throw DAVFailure.status(result.status)
            }
            guard try await read()?.document == document else { throw DAVFailure.changed }
        }
    }

    @discardableResult
    @concurrent func publish(_ plan: DAVPlan, against revision: Revision?, verified: Verification? = nil) async throws -> Verification? {
        guard revision?.document == plan.remote else { throw DAVFailure.changed }
        guard plan.uploads else {
            guard try await read() == revision else { throw DAVFailure.changed }
            return verified
        }
        let data = try plan.target.encoded()
        guard try DAVDocument.decode(data) == plan.target else { throw DAVFailure.invalid }
        if endpoint.isJianguoyun {
            let proof: Verification
            if let verified, verified.valid(for: endpoint, creating: revision == nil) {
                proof = verified
            } else {
                var report = Diagnostics()
                proof = try await verifyCompatibility(creating: revision == nil, full: false, report: &report)
            }
            try Task.checkCancellation()
            if let revision { try await lockedPublish(data, document: plan.target, against: revision) }
            else { try await createByMove(data, document: plan.target) }
            return proof
        }
        try await verifyConditions()
        try Task.checkCancellation()
        if let revision, revision.tag == nil { throw DAVFailure.unsafe("原文件缺少强 ETag") }
        let result = try await request("PUT", DAVEndpoint.filename, body: data, condition: revision?.tag ?? "*")
        if result.status == 412 || result.status == 409 { throw DAVFailure.changed }
        guard result.acceptedWrite else { throw DAVFailure.status(result.status) }
        guard let stored = try await read(), stored.document == plan.target else { throw DAVFailure.changed }
        if let revision, stored.tag == revision.tag { throw DAVFailure.changed }
        return nil
    }
}
