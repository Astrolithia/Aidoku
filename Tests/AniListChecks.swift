import Foundation

private actor MockAniListServer {
    var remote = 2
    var totalChapters: Int? = 20
    var inList = true
    var writes: [Int] = []
    var reads = 0
    var status = 200
    var writeStatus = 200
    var overrideSaveMediaId: Int? = nil
    var overrideSaveProgress: Int? = nil
    var pause = false
    var waiting: CheckedContinuation<Void, Never>?

    func configure(
        progress: Int, total: Int? = 20, inList: Bool = true, status: Int = 200,
        writeStatus: Int = 200, overrideSaveMediaId: Int? = nil, overrideSaveProgress: Int? = nil, pause: Bool = false
    ) {
        remote = progress
        totalChapters = total
        self.inList = inList
        self.status = status
        self.writeStatus = writeStatus
        self.overrideSaveMediaId = overrideSaveMediaId
        self.overrideSaveProgress = overrideSaveProgress
        self.pause = pause
    }

    func resume() { waiting?.resume(); waiting = nil; pause = false }

    func check(_ expected: [Int], reads count: Int? = nil) {
        precondition(writes == expected, "expected writes \(expected), got \(writes)")
        if let count { precondition(reads == count, "expected reads \(count), got \(reads)") }
    }

    private struct Body: Decodable {
        let query: String
        let variables: [String: Value]?
        enum Value: Decodable {
            case int(Int), string(String)
            init(from decoder: any Decoder) throws {
                let single = try decoder.singleValueContainer()
                if let i = try? single.decode(Int.self) { self = .int(i) }
                else { self = .string(try single.decode(String.self)) }
            }
        }
    }

    func send(_ request: URLRequest) async throws -> (Data, Int) {
        let url = request.url!
        precondition(url.host == "graphql.anilist.co" && url.scheme == "https" && url.query == nil && request.httpMethod == "POST")
        let auth = request.value(forHTTPHeaderField: "Authorization")
        precondition(auth == "Bearer valid-token" || auth == "Bearer second-token")
        let body = try JSONDecoder().decode(Body.self, from: request.httpBody!)

        if body.query.contains("Viewer") {
            let userID = auth == "Bearer valid-token" ? 101 : 202
            let name = auth == "Bearer valid-token" ? "ReaderOne" : "ReaderTwo"
            return (Data("{\"data\":{\"Viewer\":{\"id\":\(userID),\"name\":\"\(name)\"}}}".utf8), 200)
        }

        if body.query.contains("SaveMediaListEntry") {
            precondition(body.query.contains("mediaId"), "mutation must request returned mediaId for verification")
            guard case .int(let mediaId) = body.variables?["mediaId"],
                  case .int(let progress) = body.variables?["progress"] else { fatalError("missing mutation vars") }
            precondition(mediaId == 30002 && progress > remote)
            if writeStatus != 200 { return (Data(), writeStatus) }
            let returnedMediaId = overrideSaveMediaId ?? mediaId
            let returnedProgress = overrideSaveProgress ?? progress
            if returnedMediaId == mediaId && returnedProgress >= progress {
                remote = returnedProgress
                inList = true
                writes.append(progress)
            }
            let data = "{\"data\":{\"SaveMediaListEntry\":{\"id\":9001,\"mediaId\":\(returnedMediaId),\"progress\":\(returnedProgress)}}}"
            return (Data(data.utf8), 200)
        }

        if body.query.contains("Page(page: 1") {
            guard case .string(let term) = body.variables?["search"], !term.isEmpty else { fatalError("missing search") }
            let data = """
            {"data":{"Page":{"media":[
              {"id":30002,"type":"MANGA","chapters":20,"title":{"userPreferred":"Berserk"},"mediaListEntry":{"id":9001,"progress":\(remote)}},
              {"id":99999,"type":"ANIME","chapters":12,"title":{"userPreferred":"Anime Entry"},"mediaListEntry":null}
            ]}}}
            """
            return (Data(data.utf8), 200)
        }

        guard case .int(let id) = body.variables?["id"] else { fatalError("missing media id") }
        if id == 99999 {
            let data = #"{"data":{"Media":{"id":99999,"type":"ANIME","chapters":12,"title":{"userPreferred":"Not Manga"},"mediaListEntry":null}}}"#
            return (Data(data.utf8), 200)
        }
        precondition(id == 30002)
        reads += 1
        if status == 0 { throw URLError(.notConnectedToInternet) }
        if pause { await withCheckedContinuation { waiting = $0 } }
        let entryJSON = inList ? "{\"id\":9001,\"progress\":\(remote)}" : "null"
        let chaptersJSON = totalChapters.map(String.init) ?? "null"
        let data = """
        {"data":{"Media":{"id":30002,"type":"MANGA","chapters":\(chaptersJSON),"title":{"userPreferred":"Berserk"},"mediaListEntry":\(entryJSON)}}}
        """
        return (Data(data.utf8), status)
    }
}

@main
struct AniListChecks {
    @MainActor static func wait(_ condition: () async -> Bool) async throws {
        for _ in 0..<500 {
            if await condition() { return }
            try await Task.sleep(for: .milliseconds(5))
        }
        fatalError("Timed out waiting for AniList tracker")
    }

    @MainActor static func main() async throws {
        let suite = "AniListChecks.\(UUID())"
        let defaults = UserDefaults(suiteName: suite)!
        defer { defaults.removePersistentDomain(forName: suite) }
        let server = MockAniListServer()
        let keys = LocalKeychainStore(service: suite, label: suite, inMemoryOnly: true)
        let client = AniListClient { try await server.send($0) }
        func make() -> AniListTracker { .init(defaults: defaults, client: client, credentials: keys) }
        var tracker = make()
        let work = AniListTracker.Work(sourceID: "en.sample", mangaKey: "berserk")
        let normal = CommunityReadingPolicy(defaults: defaults)
        func read(_ chapter: Float, _ title: String? = nil, volume: Float? = nil, policy: CommunityReadingPolicy? = nil) {
            tracker.finished(work: work, number: chapter, volume: volume, title: title, policy: policy ?? normal)
        }

        // Unconnected reading never writes or crashes.
        read(4)
        precondition(tracker.account == nil)

        // Reject invalid whitespace/control token before network.
        do { try await tracker.connect("bad\ntoken"); fatalError("accepted invalid token") }
        catch AniListClient.Failure.authorization {}

        // Connect, verify Keychain isolation, search filters out ANIME, non-manga preview rejected.
        try await tracker.connect(" valid-token ")
        precondition(tracker.account?.user == .init(id: 101, name: "ReaderOne"))
        precondition(!String(decoding: defaults.data(forKey: "shiori.anilist.account.v1")!, as: UTF8.self).contains("valid-token"))
        let searchHits = try await tracker.search("Berserk")
        precondition(searchHits.count == 1 && searchHits[0].media.id == 30002)
        do { _ = try await tracker.preview(99999); fatalError("accepted ANIME entry") }
        catch AniListClient.Failure.notManga {}

        // Bind, duplicate check, account switch check.
        let preview = try await tracker.preview(30002)
        try tracker.bind(preview, work: work, book: "Berserk")
        let bindingID = tracker.account!.books[0].id
        let accountKey = tracker.account!.key
        do { try tracker.bind(preview, work: work, book: "Dup"); fatalError("duplicate bind") }
        catch AniListClient.Failure.duplicate {}
        do { try await tracker.connect("second-token"); fatalError("switched account without logout") }
        catch AniListClient.Failure.account {}

        // Incognito isolation and conservative chapter number filtering.
        defaults.set(true, forKey: CommunityReadingPolicy.key)
        let privateSession = CommunityReadingPolicy(defaults: defaults)
        read(5)
        defaults.set(false, forKey: CommunityReadingPolicy.key)
        read(6, policy: privateSession)
        read(7, "番外"); read(7, volume: 1); read(7.5); read(.nan); read(.infinity); read(0); read(2)
        read(7, "第6话"); read(7, "第7.5话"); read(7, "第7-8话"); read(7, "第7话（下）")
        precondition(tracker.account!.books[0].pending == nil)
        await server.check([], reads: 1)

        // Serialized high-water mark coalescing.
        await server.configure(progress: 2, pause: true)
        read(3)
        try await wait { await server.waiting != nil }
        read(5); read(4); read(5)
        await server.resume()
        try await wait { tracker.sending.isEmpty }
        await server.check([3, 5])

        // Remote ahead skips write and advances confirmed.
        await server.configure(progress: 10)
        read(6)
        try await wait { tracker.sending.isEmpty }
        precondition(tracker.account!.books[0].confirmed == 10)
        await server.check([3, 5])

        // Chapter exceeding total chapters is rejected cleanly without blocking future valid chapters.
        await server.configure(progress: 10, total: 20)
        read(21)
        try await wait { tracker.sending.isEmpty }
        precondition(tracker.account!.books[0].pending == nil && tracker.account!.books[0].failure != nil)

        // Offline failure persists pending mark across restart; 401/429 retry keeps pending; token refresh + retry succeeds.
        await server.configure(progress: 10, status: 0)
        read(11, "第11话")
        try await wait { tracker.sending.isEmpty }
        tracker = make()
        precondition(tracker.account!.books[0].pending == 11 && tracker.account!.books[0].failure != nil)
        for code in [401, 429] {
            await server.configure(progress: 10, writeStatus: code)
            tracker.retry(bindingID)
            try await wait { tracker.sending.isEmpty }
            precondition(tracker.account!.books[0].pending == 11 && tracker.account!.books[0].failure != nil)
            await server.check([3, 5])
        }
        try await tracker.connect("valid-token")
        await server.configure(progress: 10)
        tracker.retry(bindingID)
        try await wait { tracker.sending.isEmpty }
        await server.check([3, 5, 11])

        // Write-back anomaly checks: mismatched returned mediaId or lower progress must fail and preserve pending.
        await server.configure(progress: 11, overrideSaveMediaId: 99999)
        read(12)
        try await wait { tracker.sending.isEmpty }
        precondition(tracker.account!.books[0].pending == 12 && tracker.account!.books[0].confirmed == 11 && tracker.account!.books[0].failure != nil)

        await server.configure(progress: 11, overrideSaveProgress: 11)
        tracker.retry(bindingID)
        try await wait { tracker.sending.isEmpty }
        precondition(tracker.account!.books[0].pending == 12 && tracker.account!.books[0].confirmed == 11 && tracker.account!.books[0].failure != nil)

        // Write-back higher watermark: if server confirms a higher saved.progress (15), drain adopts 15 cleanly.
        await server.configure(progress: 11, overrideSaveProgress: 15)
        tracker.retry(bindingID)
        try await wait { tracker.sending.isEmpty }
        precondition(tracker.account!.books[0].pending == nil && tracker.account!.books[0].confirmed == 15 && tracker.account!.books[0].failure == nil)
        await server.check([3, 5, 11, 12])

        // Turning on incognito mid-flight pauses write before mutation.
        await server.configure(progress: 15, pause: true)
        read(16)
        try await wait { await server.waiting != nil }
        defaults.set(true, forKey: CommunityReadingPolicy.key)
        await server.resume()
        try await wait { tracker.sending.isEmpty }
        await server.check([3, 5, 11, 12])

        // Unbind cancels in-flight write.
        defaults.set(false, forKey: CommunityReadingPolicy.key)
        await server.configure(progress: 15, pause: true)
        tracker.retry(bindingID)
        try await wait { await server.waiting != nil }
        tracker.unbind(bindingID)
        await server.resume()
        try await wait { tracker.sending.isEmpty }
        await server.check([3, 5, 11, 12])

        // Disconnect deletes Keychain token and invalidates stale previews.
        try await tracker.disconnect()
        let removed = try await keys.value(for: accountKey)
        precondition(removed == nil && make().account == nil)
        try await tracker.connect("second-token")
        do { try tracker.bind(preview, work: work, book: "Stale"); fatalError("stale preview accepted") }
        catch AniListClient.Failure.account {}
        print("PASS AniList: authorization, search, binding, privacy, numeric chapters, serialization, remote ahead, retry, unbind, logout")
    }
}
