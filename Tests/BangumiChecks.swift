import Foundation

private actor Server {
    var remote = 2
    var writes: [Int] = []
    var reads = 0
    var status = 200
    var patchStatus = 204
    var pause = false
    var waiting: CheckedContinuation<Void, Never>?

    func configure(progress: Int, status: Int = 200, patchStatus: Int = 204, pause: Bool = false) {
        remote = progress
        self.patchStatus = patchStatus
        self.status = status
        self.pause = pause
    }
    func resume() { waiting?.resume(); waiting = nil; pause = false }
    func check(_ expected: [Int], reads count: Int? = nil) {
        precondition(writes == expected)
        if let count { precondition(reads == count) }
    }

    func send(_ request: URLRequest) async throws -> (Data, Int) {
        let url = request.url!
        precondition(url.host == "api.bgm.tv" && url.scheme == "https" && url.query == nil)
        let auth = request.value(forHTTPHeaderField: "Authorization")
        precondition(auth == "Bearer test-token" || auth == "Bearer other-token")
        if url.path == "/v0/me" {
            let user = auth == "Bearer test-token" ? 1 : 2
            return (Data("{\"id\":\(user),\"username\":\"user_\(user)\",\"nickname\":\"Test\"}".utf8), 200)
        }
        if request.httpMethod == "PATCH" {
            precondition(url.path == "/v0/users/-/collections/42")
            let payload = try JSONDecoder().decode([String: Int].self, from: request.httpBody!)
            precondition(payload.count == 1 && payload["ep_status"]! > remote)
            if patchStatus != 204 { return (Data(), patchStatus) }
            remote = payload["ep_status"]!
            writes.append(remote)
            return (Data(), 204)
        }
        precondition(url.path == "/v0/users/user_1/collections/42")
        reads += 1
        if status == 0 { throw URLError(.notConnectedToInternet) }
        if pause { await withCheckedContinuation { waiting = $0 } }
        let data = #"{"subject_id":42,"subject_type":1,"ep_status":\#(remote),"subject":{"id":42,"name_cn":"书","name":"Book","eps":20}}"#
        return (Data(data.utf8), status)
    }
}

@main
struct BangumiChecks {
    @MainActor static func wait(_ condition: () async -> Bool) async throws {
        for _ in 0..<500 {
            if await condition() { return }
            try await Task.sleep(for: .milliseconds(5))
        }
        fatalError("Timed out")
    }

    @MainActor static func main() async throws {
        let suite = "BangumiChecks.\(UUID())"
        let defaults = UserDefaults(suiteName: suite)!
        defer { defaults.removePersistentDomain(forName: suite) }
        let server = Server()
        let keys = LocalKeychainStore(service: suite, label: suite, inMemoryOnly: true)
        let client = BangumiClient { try await server.send($0) }
        func make() -> BangumiTracker { .init(defaults: defaults, client: client, credentials: keys) }
        var tracker = make()
        let work = BangumiTracker.Work(sourceID: "source", mangaKey: "a")
        let normal = CommunityReadingPolicy(defaults: defaults)
        func read(_ chapter: Float, _ title: String? = nil, volume: Float? = nil, policy: CommunityReadingPolicy? = nil) {
            tracker.finished(work: work, number: chapter, volume: volume, title: title, policy: policy ?? normal)
        }
        read(4)
        precondition(tracker.account == nil)
        try await tracker.connect(" test-token ")
        let preview = try await tracker.preview(42)
        try tracker.bind(preview, work: work, book: "Local")
        let id = tracker.account!.books[0].id
        let key = tracker.account!.key
        do { try tracker.bind(preview, work: work, book: "Duplicate"); fatalError() } catch BangumiClient.Failure.duplicate {}
        do { try await tracker.connect("other-token"); fatalError() } catch BangumiClient.Failure.account {}
        precondition(!String(decoding: defaults.data(forKey: "shiori.bangumi.account.v1")!, as: UTF8.self).contains("test-token"))
        defaults.set(true, forKey: CommunityReadingPolicy.key)
        let privateSession = CommunityReadingPolicy(defaults: defaults)
        read(5)
        defaults.set(false, forKey: CommunityReadingPolicy.key)
        read(6, policy: privateSession)
        read(7, "番外"); read(7, volume: 1); read(7.5); read(.nan); read(.infinity); read(0); read(2)
        read(7, "第6话"); read(7, "第7.5话"); read(7, "第7-8话"); read(7, "第7话（下）")
        precondition(tracker.account!.books[0].pending == nil)
        await server.check([], reads: 1)
        await server.configure(progress: 2, pause: true)
        read(3)
        try await wait { await server.waiting != nil }
        read(5); read(4); read(5)
        await server.resume()
        try await wait { tracker.sending.isEmpty }
        await server.check([3, 5])
        await server.configure(progress: 10)
        read(6)
        try await wait { tracker.sending.isEmpty }
        precondition(tracker.account!.books[0].confirmed == 10)
        await server.check([3, 5])
        await server.configure(progress: 10)
        read(21)
        try await wait { tracker.sending.isEmpty }
        precondition(tracker.account!.books[0].pending == nil && tracker.account!.books[0].failure != nil)
        await server.configure(progress: 10, status: 0)
        read(11, "第11话")
        try await wait { tracker.sending.isEmpty }
        tracker = make()
        precondition(tracker.account!.books[0].pending == 11 && tracker.account!.books[0].failure != nil)
        for status in [401, 429] {
            await server.configure(progress: 10, patchStatus: status)
            tracker.retry(id)
            try await wait { tracker.sending.isEmpty }
            precondition(tracker.account!.books[0].pending == 11 && tracker.account!.books[0].failure != nil)
            await server.check([3, 5])
        }
        try await tracker.connect("test-token")
        await server.configure(progress: 10)
        tracker.retry(id)
        try await wait { tracker.sending.isEmpty }
        await server.check([3, 5, 11])
        await server.configure(progress: 11, pause: true)
        read(12)
        try await wait { await server.waiting != nil }
        defaults.set(true, forKey: CommunityReadingPolicy.key)
        await server.resume()
        try await wait { tracker.sending.isEmpty }
        await server.check([3, 5, 11])
        defaults.set(false, forKey: CommunityReadingPolicy.key)
        await server.configure(progress: 11, pause: true)
        tracker.retry(id)
        try await wait { await server.waiting != nil }
        tracker.unbind(id)
        await server.resume()
        try await wait { tracker.sending.isEmpty }
        await server.check([3, 5, 11])
        try await tracker.disconnect()
        let removed = try await keys.value(for: key)
        precondition(removed == nil && make().account == nil)
        try await tracker.connect("other-token")
        do { try tracker.bind(preview, work: work, book: "Old"); fatalError() } catch BangumiClient.Failure.account {}
        print("PASS Bangumi: authorization, binding, privacy, numeric chapters, serialization, remote progress, retry, unlink, logout")
    }
}
