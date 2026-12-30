import Foundation

private actor MockMALServer {
    var expectedVerifier: String = ""
    var expectedClientID: String = "mal-public-client-1234"
    var currentAccessToken = "mal-access-v1"
    var currentRefreshToken = "mal-refresh-v1"
    var tokenVersion = 1
    var remote = 2
    var totalChapters: Int? = 20
    var writes: [Int] = []
    var refreshCalls = 0
    var apiStatus = 200
    var writeStatus = 200
    var refreshStatus = 200
    var overrideSavedProgress: Int? = nil
    var pauseAPI = false
    var pauseRefresh = false
    var apiWaiting: CheckedContinuation<Void, Never>?
    var refreshWaiting: CheckedContinuation<Void, Never>?
    var nextUser = (id: 501, name: "MalReaderOne")

    func setAuth(verifier: String, userID: Int = 501, name: String = "MalReaderOne") {
        expectedVerifier = verifier
        nextUser = (userID, name)
    }

    func configure(
        progress: Int,
        total: Int? = 20,
        apiStatus: Int = 200,
        writeStatus: Int = 200,
        refreshStatus: Int = 200,
        overrideSavedProgress: Int? = nil,
        pauseAPI: Bool = false,
        pauseRefresh: Bool = false
    ) {
        remote = progress
        totalChapters = total
        self.apiStatus = apiStatus
        self.writeStatus = writeStatus
        self.refreshStatus = refreshStatus
        self.overrideSavedProgress = overrideSavedProgress
        self.pauseAPI = pauseAPI
        self.pauseRefresh = pauseRefresh
    }

    func expireAccessToken() {
        currentAccessToken = "mal-access-expired"
    }

    func resumeAPI() { apiWaiting?.resume(); apiWaiting = nil; pauseAPI = false }
    func resumeRefresh() { refreshWaiting?.resume(); refreshWaiting = nil; pauseRefresh = false }

    func checkWrites(_ expected: [Int], refreshes: Int? = nil) {
        precondition(writes == expected, "expected writes \(expected), got \(writes)")
        if let refreshes { precondition(refreshCalls == refreshes, "expected refreshes \(refreshes), got \(refreshCalls)") }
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
        precondition(url.scheme == "https")
        if url.host == "myanimelist.net" {
            precondition(url.path == "/v1/oauth2/token" && request.httpMethod == "POST")
            precondition(request.value(forHTTPHeaderField: "Content-Type") == "application/x-www-form-urlencoded")
            let params = formParams(request.httpBody)
            precondition(params["client_secret"] == nil, "public native client must NEVER send client_secret")
            precondition(params["client_id"] == expectedClientID)
            if params["grant_type"] == "authorization_code" {
                precondition(params["code"] == "auth-code-once")
                precondition(params["code_verifier"] == expectedVerifier)
                precondition(params["redirect_uri"] == "shiori://oauth/mal")
                if nextUser.id != 501 {
                    let payload = """
                    {"token_type":"Bearer","expires_in":3600,"access_token":"other-user-access","refresh_token":"other-user-refresh"}
                    """
                    return (Data(payload.utf8), 200)
                }
                tokenVersion += 1
                currentAccessToken = "mal-access-v\(tokenVersion)"
                currentRefreshToken = "mal-refresh-v\(tokenVersion)"
                let payload = """
                {"token_type":"Bearer","expires_in":3600,"access_token":"\(currentAccessToken)","refresh_token":"\(currentRefreshToken)"}
                """
                return (Data(payload.utf8), 200)
            }
            if params["grant_type"] == "refresh_token" {
                precondition(params["refresh_token"] == currentRefreshToken)
                refreshCalls += 1
                if pauseRefresh {
                    await withCheckedContinuation { refreshWaiting = $0 }
                }
                if refreshStatus != 200 { return (Data(), refreshStatus) }
                tokenVersion += 1
                currentAccessToken = "mal-access-v\(tokenVersion)"
                currentRefreshToken = "mal-refresh-v\(tokenVersion)"
                let payload = """
                {"token_type":"Bearer","expires_in":3600,"access_token":"\(currentAccessToken)","refresh_token":"\(currentRefreshToken)"}
                """
                return (Data(payload.utf8), 200)
            }
            fatalError("unexpected OAuth grant_type")
        }

        precondition(url.host == "api.myanimelist.net")
        let auth = request.value(forHTTPHeaderField: "Authorization")
        if url.path == "/v2/users/@me" {
            if auth == "Bearer other-user-access" {
                return (Data("{\"id\":999,\"name\":\"OtherMalUser\"}".utf8), 200)
            }
            if auth != "Bearer \(currentAccessToken)" { return (Data(), 401) }
            return (Data("{\"id\":501,\"name\":\"MalReaderOne\"}".utf8), 200)
        }
        if auth != "Bearer \(currentAccessToken)" {
            return (Data(), 401)
        }

        if url.path == "/v2/manga" {
            let comps = URLComponents(url: url, resolvingAgainstBaseURL: false)!
            let q = comps.queryItems?.first(where: { $0.name == "q" })?.value ?? ""
            precondition(!q.isEmpty && q.count <= 64)
            let payload = """
            {"data":[{"node":{"id":2,"title":"Berserk","num_chapters":\(totalChapters ?? 0),"my_list_status":{"num_chapters_read":\(remote)}}}]}
            """
            return (Data(payload.utf8), 200)
        }

        if url.path == "/v2/manga/2" || url.path == "/v2/manga/3", request.httpMethod == "GET" {
            let mangaID = url.path == "/v2/manga/3" ? 3 : 2
            if apiStatus == 0 { throw URLError(.notConnectedToInternet) }
            if pauseAPI { await withCheckedContinuation { apiWaiting = $0 } }
            if apiStatus != 200 { return (Data(), apiStatus) }
            let payload = """
            {"id":\(mangaID),"title":"Manga \(mangaID)","num_chapters":\(totalChapters ?? 0),"my_list_status":{"num_chapters_read":\(remote)}}
            """
            return (Data(payload.utf8), 200)
        }

        if url.path == "/v2/manga/2/my_list_status" || url.path == "/v2/manga/3/my_list_status", request.httpMethod == "PATCH" {
            precondition(request.value(forHTTPHeaderField: "Content-Type") == "application/x-www-form-urlencoded")
            let params = formParams(request.httpBody)
            precondition(Set(params.keys) == ["num_chapters_read"], "only update num_chapters_read without overwriting status/score")
            let chapter = Int(params["num_chapters_read"]!)!
            precondition(chapter > remote || url.path == "/v2/manga/3/my_list_status")
            if writeStatus != 200 { return (Data(), writeStatus) }
            let returned = overrideSavedProgress ?? chapter
            if url.path == "/v2/manga/2/my_list_status", returned >= chapter {
                remote = returned
                writes.append(chapter)
            }
            return (Data("{\"num_chapters_read\":\(returned)}".utf8), 200)
        }

        fatalError("unexpected MAL route \(request.httpMethod ?? "?") \(url.absoluteString)")
    }
}

private nonisolated final class TestClock: @unchecked Sendable {
    var now: Date
    init(_ now: Date) { self.now = now }
}

@main
struct MyAnimeListChecks {
    @MainActor static func wait(_ condition: () async -> Bool) async throws {
        for _ in 0..<500 {
            if await condition() { return }
            try await Task.sleep(for: .milliseconds(5))
        }
        fatalError("Timed out waiting for MAL tracker")
    }

    @MainActor static func main() async throws {
        let suite = "MyAnimeListChecks.\(UUID())"
        let defaults = UserDefaults(suiteName: suite)!
        defer { defaults.removePersistentDomain(forName: suite) }

        let server = MockMALServer()
        let keys = LocalKeychainStore(service: suite, label: suite, inMemoryOnly: true)
        let clock = TestClock(Date(timeIntervalSince1970: 1_800_000_000))
        let client = MyAnimeListClient(send: { try await server.send($0) }, now: { clock.now })
        func makeTracker() -> OAuthChapterTracker {
            OAuthChapterTracker(
                client: client,
                storageKey: "test.mal.account.v1",
                clientIDKey: "test.mal.clientID.v1",
                keychainService: suite,
                keychainLabel: suite,
                defaults: defaults,
                credentials: keys,
                now: { clock.now }
            )
        }

        var tracker = makeTracker()
        let work = OAuthChapterTracker.Work(sourceID: "en.sample", mangaKey: "berserk")
        let normal = CommunityReadingPolicy(defaults: defaults)
        func read(_ chapter: Float, _ title: String? = nil, volume: Float? = nil, policy: CommunityReadingPolicy? = nil) {
            tracker.finished(work: work, number: chapter, volume: volume, title: title, policy: policy ?? normal)
        }

        // Invalid client IDs rejected before browser auth.
        for bad in ["", "short", "bad client id", "bad\nclientid123"] {
            do { _ = try tracker.beginAuthorization(clientID: bad); fatalError("accepted invalid clientID") }
            catch ReadingTrackerError.invalidClientID {}
        }

        // Begin PKCE plain OAuth session and assert official authorize URL parameters.
        let session = try tracker.beginAuthorization(clientID: "  mal-public-client-1234  ")
        precondition(session.method == .plain && session.codeChallenge == session.codeVerifier)
        precondition((43...128).contains(session.codeVerifier.count))
        let comps = URLComponents(url: session.authorizeURL, resolvingAgainstBaseURL: false)!
        let q = Dictionary(uniqueKeysWithValues: (comps.queryItems ?? []).map { ($0.name, $0.value ?? "") })
        precondition(comps.scheme == "https" && comps.host == "myanimelist.net" && comps.path == "/v1/oauth2/authorize")
        precondition(q["response_type"] == "code" && q["client_id"] == "mal-public-client-1234")
        precondition(q["code_challenge_method"] == "plain" && q["code_challenge"] == session.codeVerifier)
        precondition(q["redirect_uri"] == "shiori://oauth/mal" && q["state"] == session.state)

        // Reject bad callback scheme/host/path/state; verify one-time state cannot be replayed.
        do {
            try await tracker.completeAuthorization(callbackURL: URL(string: "https://evil.example/oauth/mal?code=x&state=\(session.state)")!)
            fatalError("accepted wrong callback scheme")
        } catch ReadingTrackerError.invalidCallback {}
        // State was consumed on first attempt — replay must fail even with valid URL!
        do {
            try await tracker.completeAuthorization(callbackURL: URL(string: "shiori://oauth/mal?code=auth-code-once&state=\(session.state)")!)
            fatalError("replayed consumed one-time state")
        } catch ReadingTrackerError.invalidCallback {}

        // User access_denied callback maps to .cancelled.
        let cancelSession = try tracker.beginAuthorization()
        do {
            try await tracker.completeAuthorization(callbackURL: URL(string: "shiori://oauth/mal?error=access_denied&state=\(cancelSession.state)")!)
            fatalError("access_denied not mapped to cancelled")
        } catch ReadingTrackerError.cancelled {}

        // Complete valid OAuth authorization.
        let okSession = try tracker.beginAuthorization()
        await server.setAuth(verifier: okSession.codeVerifier, userID: 501, name: "MalReaderOne")
        try await tracker.completeAuthorization(callbackURL: URL(string: "shiori://oauth/mal?code=auth-code-once&state=\(okSession.state)")!)
        precondition(tracker.account?.user == .init(id: 501, name: "MalReaderOne"))
        let storedJSON = String(decoding: defaults.data(forKey: "test.mal.account.v1")!, as: UTF8.self)
        precondition(!storedJSON.contains("mal-access") && !storedJSON.contains("mal-refresh"), "tokens must NEVER be stored in UserDefaults")

        // Attempting to re-authorize under a DIFFERENT MAL account must fail without overwriting current account.
        let switchSession = try tracker.beginAuthorization()
        await server.setAuth(verifier: switchSession.codeVerifier, userID: 999, name: "OtherMalUser")
        do {
            try await tracker.completeAuthorization(callbackURL: URL(string: "shiori://oauth/mal?code=auth-code-once&state=\(switchSession.state)")!)
            fatalError("switched MAL account without disconnecting")
        } catch ReadingTrackerError.account {}
        precondition(tracker.account?.user.id == 501)

        // Search (truncating >64 char queries safely) + Preview + Bind + Duplicate rejection.
        let longQuery = "Berserk " + String(repeating: "x", count: 80)
        let hits = try await tracker.search(longQuery)
        precondition(hits.count == 1 && hits[0].media.id == 2 && hits[0].media.progress == 2)
        let preview = try await tracker.preview(2)
        try tracker.bind(preview, work: work, book: "Berserk")
        let bindingID = tracker.account!.books[0].id
        let accountKey = tracker.account!.key
        do { try tracker.bind(preview, work: work, book: "Dup"); fatalError("duplicate bind") }
        catch ReadingTrackerError.duplicate {}

        // Incognito isolation + chapter number filtering.
        defaults.set(true, forKey: CommunityReadingPolicy.key)
        let privateSession = CommunityReadingPolicy(defaults: defaults)
        read(4)
        defaults.set(false, forKey: CommunityReadingPolicy.key)
        read(5, policy: privateSession)
        read(6, "番外"); read(6, volume: 1); read(6.5); read(0); read(2)
        precondition(tracker.account!.books[0].pending == nil)
        await server.checkWrites([], refreshes: 0)

        // Concurrent completions coalesce cleanly without dropping progress.
        await server.configure(progress: 2, pauseAPI: true)
        read(3)
        try await wait { await server.apiWaiting != nil }
        read(6); read(4); read(5)
        await server.resumeAPI()
        try await wait { tracker.sending.isEmpty }
        await server.checkWrites([3, 6], refreshes: 0)
        precondition(tracker.account!.books[0].confirmed == 6 && tracker.account!.books[0].pending == nil)

        // Automatic refresh on expired access token (401 -> single-flight refresh -> retry succeeds) + higher saved watermark adoption.
        await server.expireAccessToken()
        await server.configure(progress: 6, overrideSavedProgress: 9)
        read(7)
        try await wait { tracker.sending.isEmpty }
        await server.checkWrites([3, 6, 7], refreshes: 1)
        precondition(tracker.account!.books[0].confirmed == 9 && tracker.account!.books[0].pending == nil)

        // Proactive refresh when local clock passes expiresAt.
        clock.now = clock.now.addingTimeInterval(3700)
        await server.configure(progress: 9)
        read(10)
        try await wait { tracker.sending.isEmpty }
        await server.checkWrites([3, 6, 7, 10], refreshes: 2)

        // 429 rate limit & offline network preserve pending across restart; retry succeeds.
        await server.configure(progress: 10, writeStatus: 429)
        read(11)
        try await wait { tracker.sending.isEmpty }
        tracker = makeTracker()
        precondition(tracker.account!.books[0].pending == 11 && tracker.account!.books[0].failure != nil)
        await server.configure(progress: 10, writeStatus: 200)
        tracker.retry(bindingID)
        try await wait { tracker.sending.isEmpty }
        await server.checkWrites([3, 6, 7, 10, 11], refreshes: 2)

        // Unbind isolation: binding a second work and unbinding it must not affect the first binding or its progress.
        let workB = OAuthChapterTracker.Work(sourceID: "en.sample", mangaKey: "second-work")
        let previewB = try await tracker.preview(3)
        try tracker.bind(previewB, work: workB, book: "Second")
        let bindingBID = tracker.account!.books.first(where: { $0.work == workB })!.id
        tracker.unbind(bindingBID)
        precondition(tracker.account!.books.count == 1 && tracker.account!.books[0].id == bindingID && tracker.account!.books[0].confirmed == 11)

        // Revoked refresh token surfaces authorization error without losing pending progress.
        await server.expireAccessToken()
        await server.configure(progress: 11, refreshStatus: 401)
        read(12)
        try await wait { tracker.sending.isEmpty }
        precondition(tracker.account!.books[0].pending == 12 && tracker.account!.books[0].failure != nil)

        // Disconnect race during in-flight refresh: stale refresh result must NOT re-populate Keychain!
        await server.configure(progress: 11, refreshStatus: 200, pauseRefresh: true)
        tracker.retry(bindingID)
        try await wait { await server.refreshWaiting != nil }
        try await tracker.disconnect()
        await server.resumeRefresh()
        try await Task.sleep(for: .milliseconds(30))
        precondition(tracker.account == nil)
        let leakedToken = try await keys.value(for: accountKey)
        precondition(leakedToken == nil, "stale refresh wrote token back to Keychain after disconnect")
        precondition(makeTracker().account == nil)

        print("PASS MyAnimeList: PKCE plain OAuth, one-time state, Keychain isolation, concurrent coalescing, 401 refresh, 429 retry, disconnect race")
    }
}
