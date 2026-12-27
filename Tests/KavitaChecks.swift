import AppKit
import Foundation

@main
struct KavitaChecks {
    typealias Client = ReadingServerClient

    static func main() async throws {
        precondition(ReadingServer.komga.keychainService.hasSuffix(".komga.v1"))
        precondition(ReadingServer.kavita.keychainService != ReadingServer.komga.keychainService)
        do {
            _ = try Client(service: .kavita, account: .init(address: "https://example.org", email: "name", secret: "password", apiKey: false))
            fatalError("Kavita should not accept Komga passwords")
        } catch Client.Failure.login {}
        let account = Client.Account(address: "https://example.org/prefix", email: "", secret: "sample-key", apiKey: true)
        let vault = LocalKeychainStore(service: "Tests", label: "Tests", inMemoryOnly: true)
        let store = ReadingServerAccountStore(service: .kavita, vault: vault)
        try await store.save(account)
        let restored = try await store.load()
        precondition(restored?.secret == account.secret && restored?.address == account.address)
        try await store.forget()
        let empty = try await store.load()
        precondition(empty == nil)
        print("PASS: independent service namespaces, credential types and storage")

        guard let folder = ProcessInfo.processInfo.environment["SHIORI_KAVITA_FIXTURE"] else { return }
        let address = try String(contentsOfFile: folder + "/address", encoding: .utf8)
        precondition(address.hasPrefix("http://127.0.0.1:") && address.hasSuffix("/fixture"))
        let key = try String(contentsOfFile: folder + "/key", encoding: .utf8)
        func client(_ secret: String) throws -> Client {
            try Client(service: .kavita, account: .init(address: address, email: "", secret: secret, apiKey: true))
        }
        let first = try client(key)
        let second = try client(key)
        do { _ = try await client("wrong-key").libraries(); fatalError("bad auth") }
        catch Client.Failure.login {} catch Client.Failure.access {}
        let libraries = try await first.libraries()
        precondition(libraries.count == 1 && libraries.first?.name == "Kavita Fixture")
        let library = libraries[0].id
        let all = try await first.series(library: library, search: "", page: 0)
        let search = try await first.series(library: library, search: "Orch", page: 0)
        let none = try await first.series(library: library, search: "Banana", page: 0)
        precondition(all.content.count == 1 && all.last && search.content.count == 1 && none.content.isEmpty)
        let series = search.content[0]
        precondition(series.title == "Orchard")
        let cover = try await first.cover(series.id)
        precondition(ReaderPlatformImage(imageData: cover) != nil)
        let list = try await first.books(series: series.id, page: 0)
        precondition(list.content.count == 2 && list.last && list.content.allSatisfy(\.readable))
        let book = try await first.refresh(list.content[1])
        precondition(book.title == "第 2 卷" && book.media.pagesCount == 4 && book.startPage == 1 && !book.completed)
        for page in 1...4 {
            let bytes = try await first.image(book.id, page: page)
            guard let pixels = NSBitmapImageRep(data: bytes), let color = pixels.colorAt(x: 0, y: 0) else { fatalError("missing pixels") }
            precondition(pixels.pixelsWide == 600 && abs(Double(color.redComponent) * 255 - Double(page * 50)) < 2)
        }
        print("PASS: Auth Key, rejection, subpath, search, covers, volumes, exact page images 1–4")

        let name = UUID().uuidString
        let defaults = UserDefaults(suiteName: name)!
        defer { defaults.removePersistentDomain(forName: name) }
        defaults.set(true, forKey: CommunityReadingPolicy.key)
        let privacy = CommunityReadingPolicy(defaults: defaults)
        defaults.set(false, forKey: CommunityReadingPolicy.key)
        let normal = CommunityReadingPolicy(defaults: defaults)
        let writer = ReadingServerProgressWriter()
        for page in [1, 3, 2] { writer.show(page, book: book, client: first, policy: normal) }
        while writer.syncing { try await Task.sleep(for: .milliseconds(20)) }
        let resumed = try await second.refresh(book)
        precondition(!writer.failed && resumed.startPage == 2 && !resumed.completed)
        try await first.record(resumed, page: 3, policy: privacy)
        let check = try await second.books(series: series.id, page: 0)
        precondition(check.content[1].startPage == 2 && !check.content[1].completed)
        try await first.record(resumed, page: 4, policy: normal)
        let finished = try await second.refresh(book)
        precondition(finished.completed && finished.startPage == 1)
        try await first.record(finished, page: 1, policy: normal)
        let after = try await second.books(series: series.id, page: 0)
        precondition(after.content[1].completed && after.content[0].readProgress?.page == list.content[0].readProgress?.page)
        print("PASS: page 2 resumed by another client, private page 3 skipped, page 4 completed, re-read preserved")
    }
}
