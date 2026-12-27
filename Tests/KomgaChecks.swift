import AppKit
import Foundation

@main
struct KomgaChecks {
    static func main() async throws {
        typealias Account = ReadingServerClient.Account
        for bad in ["", "http://example.org", "http://127.0.0.1.other", "https://user:pass@example.org", "https://example.org/?key=x", "file:///tmp"] {
            do { _ = try Account(address: bad, email: "", secret: "example", apiKey: true).root(); fatalError("unsafe address") }
            catch is ReadingServerClient.Failure {}
        }
        let vault = LocalKeychainStore(service: "KomgaTests", label: "KomgaTests", inMemoryOnly: true)
        let store = ReadingServerAccountStore(vault: vault)
        let example = Account(address: "https://example.org/prefix", email: "", secret: "test", apiKey: true)
        try await store.save(example)
        let stored = try await store.load()
        precondition(stored?.address == example.address && stored?.secret == example.secret)
        try await store.forget()
        let empty = try await store.load()
        precondition(empty == nil)
        print("PASS: address restrictions and in-memory credential lifecycle")

        // Never exercise writes against a user's configured server. Only the opt-in,
        // disposable local fixture described in docs/komga.md can be used here.
        guard let folder = ProcessInfo.processInfo.environment["SHIORI_KOMGA_FIXTURE"] else { return }
        let address = try String(contentsOfFile: folder + "/address", encoding: .utf8)
        precondition(address.hasPrefix("http://127.0.0.1:") && address.hasSuffix("/fixture"))
        let password = try String(contentsOfFile: folder + "/pw", encoding: .utf8)
        let key = try String(contentsOfFile: folder + "/apikey", encoding: .utf8)
        let basic = try ReadingServerClient(account: Account(address: address, email: "fixture@example.invalid", secret: password, apiKey: false))
        let api = try ReadingServerClient(account: Account(address: address, email: "", secret: key, apiKey: true))
        let bad = try ReadingServerClient(account: Account(address: address, email: "", secret: "wrong-key", apiKey: true))
        do { _ = try await bad.libraries(); fatalError("bad login") }
        catch ReadingServerClient.Failure.login {} catch ReadingServerClient.Failure.access {}
        let libraries = try await basic.libraries()
        precondition(libraries.count == 1 && libraries[0].name == "Shiori Fixture")
        let all = try await api.series(library: libraries[0].id, search: "", page: 0)
        let result = try await api.series(library: libraries[0].id, search: "Orchard", page: 0)
        let none = try await api.series(library: libraries[0].id, search: "Banana", page: 0)
        precondition(result.content.count == 1 && result.last && all.content.count == 1 && none.content.isEmpty)
        let series = result.content[0]
        let cover = try await basic.cover(series.id)
        precondition(ReaderPlatformImage(imageData: cover) != nil)
        let books = try await api.books(series: series.id, page: 0)
        precondition(books.content.count == 2 && books.last)
        let book = try await basic.refresh(books.content[0])
        precondition(book.readable && book.media.pagesCount == 4 && book.name == "Volume 1" && !book.completed)
        for page in 1...4 {
            let data = try await api.image(book.id, page: page)
            precondition(ReaderPlatformImage(imageData: data)?.pixelSize.width == 600)
        }
        print("PASS: Basic + API key, rejected key, libraries, search, cover, books and 4 decoded pages")
        let name = UUID().uuidString
        let defaults = UserDefaults(suiteName: name)!
        defer { defaults.removePersistentDomain(forName: name) }
        defaults.set(true, forKey: CommunityReadingPolicy.key)
        let privacy = CommunityReadingPolicy(defaults: defaults)
        defaults.set(false, forKey: CommunityReadingPolicy.key)
        let normal = CommunityReadingPolicy(defaults: defaults)
        let writer = ReadingServerProgressWriter()
        for page in [1, 3, 2] { writer.show(page, book: book, client: api, policy: normal) }
        while writer.syncing { try await Task.sleep(for: .milliseconds(20)) }
        let resumed = try await basic.refresh(book)
        precondition(!writer.failed && resumed.startPage == 2 && !resumed.completed)
        try await api.record(resumed, page: 3, policy: privacy)
        let unchanged = try await basic.refresh(book)
        precondition(unchanged.startPage == 2)
        writer.show(4, book: resumed, client: api, policy: normal)
        while writer.syncing { try await Task.sleep(for: .milliseconds(20)) }
        let finished = try await basic.refresh(book)
        precondition(!writer.failed && finished.completed && finished.startPage == 1)
        try await api.record(finished, page: 1, policy: normal)
        let statuses = try await basic.books(series: series.id, page: 0)
        precondition(statuses.content[0].completed && statuses.content[1].readProgress == nil)
        print("PASS: PATCH → separate client GET page 2 → private page 3 kept 2 → page 4 completed → re-read preserved completion")
    }
}
