import Foundation

private actor MockShikimoriServer {
    var expectedVerifier = ""
    var expectedClientID = "shiki-public-client-5678"
    var currentAccessToken = "shiki-access-v1"
    var currentRefreshToken = "shiki-refresh-v1"
    var tokenVersion = 1
    var hasExistingRate = false
    var rateID = 8801
    var remote = 0
    var totalChapters: Int? = 25
    var writes: [(method: String, chapter: Int)] = []
    var refreshCalls = 0
    var writeStatus = 200
    var overrideSavedTargetID: Int? = nil
    var overrideSavedChapters: Int? = nil

    func setVerifier(_ v: String) { expectedVerifier = v }

    func configure(
        hasRate: Bool,
        progress: Int,
        total: Int? = 25,
        writeStatus: Int = 200,
        overrideSavedTargetID: Int? = nil,
        overrideSavedChapters: Int? = nil
    ) {
        hasExistingRate = hasRate
        remote = progress
        totalChapters = total
        self.writeStatus = writeStatus
        self.overrideSavedTargetID = overrideSavedTargetID
        self.overrideSavedChapters = overrideSavedChapters
    }

    func expireAccess() { currentAccessToken = "shiki-expired" }

    func check(_ expected: [(String, Int)], refreshes: Int) {
        precondition(writes.count == expected.count, "expected \(expected), got \(writes)")
        for (a, b) in zip(writes, expected) {
            precondition(a.method == b.0 && a.chapter == b.1, "mismatch \(a) vs \(b)")
        }
        precondition(refreshCalls == refreshes, "expected refreshes \(refreshes), got \(refreshCalls)")
    }

    private func formParams(_ body: Data?) -> [String: String] {
        guard let body, let text = String(data: body, encoding: .utf8) else { return [:] }
        var result: [String: String] = [:]
        for pair in text.split(separator: "&") {
            let parts = pair.split(separator: "=", maxSplits: 1)
            guard parts.count == 2 else { continue }
            let k = String(parts[0]).removingPercentEncoding ?? String(parts[0])
            let v = String(parts[1]).removingPercentEncoding ?? String(parts[1])
            result[k] = v
        }
        return result
    }

    func send(_ request: URLRequest) async throws -> (Data, Int) {
        let url = request.url!
        precondition(url.scheme == "https" && url.host == "shikimori.one")
        let ua = request.value(forHTTPHeaderField: "User-Agent") ?? ""
        precondition(ua.contains("Shiori") && !ua.isEmpty, "Shikimori requires non-generic User-Agent")

        if url.path == "/oauth/token" {
            precondition(request.httpMethod == "POST")
            let params = formParams(request.httpBody)
            precondition(params["client_secret"] == nil, "public Shikimori client must NEVER send client_secret")
            precondition(params["client_id"] == expectedClientID)
            if params["grant_type"] == "authorization_code" {
                precondition(params["code"] == "shiki-code-1" && params["code_verifier"] == expectedVerifier)
                precondition(params["redirect_uri"] == "com.astrolithia.shiori://oauth/shikimori")
            } else if params["grant_type"] == "refresh_token" {
                precondition(params["refresh_token"] == currentRefreshToken)
                refreshCalls += 1
            } else {
                fatalError("bad grant_type")
            }
            tokenVersion += 1
            currentAccessToken = "shiki-access-v\(tokenVersion)"
            currentRefreshToken = "shiki-refresh-v\(tokenVersion)"
            let body = """
            {"token_type":"Bearer","expires_in":86400,"access_token":"\(currentAccessToken)","refresh_token":"\(currentRefreshToken)"}
            """
            return (Data(body.utf8), 200)
        }

        if request.value(forHTTPHeaderField: "Authorization") != "Bearer \(currentAccessToken)" {
            return (Data(), 401)
        }

        if url.path == "/api/users/whoami" {
            return (Data(#"{"id":701,"nickname":"ShikiReader"}"#.utf8), 200)
        }

        if url.path == "/api/mangas" {
            let payload = #"[{"id":4042,"name":"Yotsuba to!","russian":"Ёцуба!","chapters":25}]"#
            return (Data(payload.utf8), 200)
        }

        if url.path == "/api/mangas/4042" {
            let payload = "{\"id\":4042,\"name\":\"Yotsuba to!\",\"russian\":\"Ёцуба!\",\"chapters\":\(totalChapters ?? 0)}"
            return (Data(payload.utf8), 200)
        }

        if url.path == "/api/v2/user_rates", request.httpMethod == "GET" {
            let comps = URLComponents(url: url, resolvingAgainstBaseURL: false)!
            let q = Dictionary(uniqueKeysWithValues: (comps.queryItems ?? []).map { ($0.name, $0.value ?? "") })
            precondition(q["user_id"] == "701" && q["target_id"] == "4042" && q["target_type"] == "Manga")
            if !hasExistingRate {
                return (Data("[]".utf8), 200)
            }
            let payload = """
            [{"id":\(rateID),"user_id":701,"target_id":4042,"target_type":"Manga","chapters":\(remote)}]
            """
            return (Data(payload.utf8), 200)
        }

        if url.path == "/api/v2/user_rates", request.httpMethod == "POST" {
            precondition(!hasExistingRate)
            if writeStatus != 200 { return (Data(), writeStatus) }
            let json = try JSONSerialization.jsonObject(with: request.httpBody!) as! [String: Any]
            let rate = json["user_rate"] as! [String: Any]
            let chapter = rate["chapters"] as! Int
            precondition(rate["user_id"] as? Int == 701 && rate["target_id"] as? Int == 4042 && rate["target_type"] as? String == "Manga")
            let targetOut = overrideSavedTargetID ?? 4042
            let chaptersOut = overrideSavedChapters ?? chapter
            if targetOut == 4042 && chaptersOut >= chapter {
                hasExistingRate = true
                remote = chaptersOut
                writes.append(("POST", chapter))
            }
            let payload = """
            {"id":\(rateID),"user_id":701,"target_id":\(targetOut),"target_type":"Manga","chapters":\(chaptersOut)}
            """
            return (Data(payload.utf8), 201)
        }

        if url.path == "/api/v2/user_rates/\(rateID)", request.httpMethod == "PATCH" {
            precondition(hasExistingRate)
            if writeStatus != 200 { return (Data(), writeStatus) }
            let json = try JSONSerialization.jsonObject(with: request.httpBody!) as! [String: Any]
            let rate = json["user_rate"] as! [String: Any]
            precondition(Set(rate.keys) == ["chapters"], "PATCH only updates chapters")
            let chapter = rate["chapters"] as! Int
            let targetOut = overrideSavedTargetID ?? 4042
            let chaptersOut = overrideSavedChapters ?? chapter
            if targetOut == 4042 && chaptersOut >= chapter {
                remote = chaptersOut
                writes.append(("PATCH", chapter))
            }
            let payload = """
            {"id":\(rateID),"user_id":701,"target_id":\(targetOut),"target_type":"Manga","chapters":\(chaptersOut)}
            """
            return (Data(payload.utf8), 200)
        }

        fatalError("unexpected Shikimori route \(request.httpMethod ?? "?") \(url.absoluteString)")
    }
}

@main
struct ShikimoriChecks {
    @MainActor static func wait(_ condition: () async -> Bool) async throws {
        for _ in 0..<500 {
            if await condition() { return }
            try await Task.sleep(for: .milliseconds(5))
        }
        fatalError("Timed out waiting for Shikimori tracker")
    }

    @MainActor static func main() async throws {
        let suite = "ShikimoriChecks.\(UUID())"
        let defaults = UserDefaults(suiteName: suite)!
        defer { defaults.removePersistentDomain(forName: suite) }

        let server = MockShikimoriServer()
        let keys = LocalKeychainStore(service: suite, label: suite, inMemoryOnly: true)
        let client = ShikimoriClient(send: { try await server.send($0) })
        let tracker = OAuthChapterTracker(
            client: client,
            storageKey: "test.shikimori.account.v1",
            clientIDKey: "test.shikimori.clientID.v1",
            keychainService: suite,
            keychainLabel: suite,
            defaults: defaults,
            credentials: keys
        )
        let work = OAuthChapterTracker.Work(sourceID: "ja.sample", mangaKey: "yotsuba")
        let normal = CommunityReadingPolicy(defaults: defaults)

        // Verify S256 PKCE challenge and reverse-domain redirect URI + scope=user_rates.
        let session = try tracker.beginAuthorization(clientID: "shiki-public-client-5678")
        precondition(session.method == .s256 && session.codeChallenge != session.codeVerifier)
        let comps = URLComponents(url: session.authorizeURL, resolvingAgainstBaseURL: false)!
        let q = Dictionary(uniqueKeysWithValues: (comps.queryItems ?? []).map { ($0.name, $0.value ?? "") })
        precondition(q["code_challenge_method"] == "S256" && q["scope"] == "user_rates")
        precondition(q["redirect_uri"] == "com.astrolithia.shiori://oauth/shikimori")

        await server.setVerifier(session.codeVerifier)
        try await tracker.completeAuthorization(
            callbackURL: URL(string: "com.astrolithia.shiori://oauth/shikimori?code=shiki-code-1&state=\(session.state)")!
        )
        precondition(tracker.account?.user == .init(id: 701, name: "ShikiReader"))

        // Search, preview (not yet in list), bind.
        let hits = try await tracker.search("Yotsuba")
        precondition(hits.count == 1 && hits[0].media.id == 4042)
        let preview = try await tracker.preview(4042)
        precondition(!preview.media.inList && preview.media.progress == 0)
        try tracker.bind(preview, work: work, book: "四叶妹妹")
        let id = tracker.account!.books[0].id

        // First chapter creates user_rate via POST.
        tracker.finished(work: work, number: 3, volume: nil, title: "第3话", policy: normal)
        try await wait { tracker.sending.isEmpty }
        await server.check([("POST", 3)], refreshes: 0)
        precondition(tracker.account!.books[0].confirmed == 3)

        // Second chapter updates existing user_rate via PATCH + 401 refresh + higher confirmed progress adoption.
        await server.expireAccess()
        await server.configure(hasRate: true, progress: 3, overrideSavedChapters: 8)
        tracker.finished(work: work, number: 5, volume: nil, title: "第5话", policy: normal)
        try await wait { tracker.sending.isEmpty }
        await server.check([("POST", 3), ("PATCH", 5)], refreshes: 1)
        precondition(tracker.account!.books[0].confirmed == 8 && tracker.account!.books[0].pending == nil)

        // Abnormal response (mismatched target_id) fails cleanly and retains pending.
        await server.configure(hasRate: true, progress: 8, overrideSavedTargetID: 9999)
        tracker.finished(work: work, number: 9, volume: nil, title: "第9话", policy: normal)
        try await wait { tracker.sending.isEmpty }
        precondition(tracker.account!.books[0].pending == 9 && tracker.account!.books[0].confirmed == 8 && tracker.account!.books[0].failure != nil)

        // Incognito blocks retry.
        defaults.set(true, forKey: CommunityReadingPolicy.key)
        tracker.retry(id)
        try await wait { tracker.sending.isEmpty }
        precondition(tracker.account!.books[0].pending == 9)
        defaults.set(false, forKey: CommunityReadingPolicy.key)

        // Valid retry succeeds.
        await server.configure(hasRate: true, progress: 8)
        tracker.retry(id)
        try await wait { tracker.sending.isEmpty }
        await server.check([("POST", 3), ("PATCH", 5), ("PATCH", 9)], refreshes: 1)
        precondition(tracker.account!.books[0].confirmed == 9 && tracker.account!.books[0].pending == nil)

        try await tracker.disconnect()
        precondition(tracker.account == nil)
        print("PASS Shikimori: PKCE S256 OAuth, User-Agent, POST/PATCH user_rates, target_id check, 401 refresh, incognito, disconnect")
    }
}
