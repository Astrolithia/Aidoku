import AppKit
import Foundation

@main
struct SuwayomiChecks {
    typealias Client = ReadingServerClient

    static func main() async throws {
        let service = ReadingServer.suwayomi
        precondition(service.keychainService != ReadingServer.komga.keychainService)
        precondition(service.keychainService != ReadingServer.kavita.keychainService)
        let address = "https://example.invalid/prefix"
        let account = Client.Account(address: address, email: "reader", secret: "test", apiKey: false)
        for bad in [Client.Account(address: address, email: "", secret: "key", apiKey: true),
                    .init(address: address, email: "reader", secret: "", apiKey: false),
                    .init(address: address, email: "bad:name", secret: "test", apiKey: false),
                    .init(address: "https://reader@example.invalid/", email: "", secret: "", apiKey: false),
                    .init(address: "http://example.invalid", email: "", secret: "", apiKey: false)] {
            do { _ = try Client(service: service, account: bad); fatalError("unsafe connection") }
            catch is Client.Failure {}
        }
        let vault = LocalKeychainStore(service: "Tests", label: "Tests", inMemoryOnly: true)
        let store = ReadingServerAccountStore(service: service, vault: vault)
        try await store.save(account)
        let saved = try await store.load()
        precondition(saved?.address == address && saved?.secret == account.secret && saved?.email == account.email)
        try await store.forget()
        let empty = try await store.load()
        precondition(empty == nil)
        print("PASS: Suwayomi address and credential boundaries, separate Keychain storage (in memory)")

        guard let root = ProcessInfo.processInfo.environment["SHIORI_SUWAYOMI_FIXTURE"] else { return }
        let url = try String(contentsOfFile: root + "/address", encoding: .utf8)
        precondition(url.hasPrefix("http://127.0.0.1:") && UInt16(url.dropFirst("http://127.0.0.1:".count)) != nil)
        let password = try String(contentsOfFile: root + "/password", encoding: .utf8)
        func client(_ secret: String) throws -> Client {
            try Client(service: service, account: .init(address: url, email: secret.isEmpty ? "" : "fixture", secret: secret, apiKey: false))
        }
        for bad in ["", "wrong"] {
            do { _ = try await client(bad).libraries(); fatalError("missing authentication") }
            catch Client.Failure.login {}
        }
        let first = try client(password)
        let second = try client(password)
        let libraries = try await first.libraries()
        precondition(libraries.count == 1 && libraries[0].id == "0")
        let library = libraries[0].id
        let all = try await first.series(library: library, search: "", page: 0)
        let hits = try await first.series(library: library, search: "CHar", page: 0)
        let noHits = try await first.series(library: library, search: "missing", page: 0)
        precondition(all.last && all.content.count == 1 && hits.content.count == 1 && noHits.content.isEmpty)
        let series = hits.content[0]
        precondition(series.title == "Orchard" && series.booksCount == 2 && series.booksReadCount == 0)
        let cover = try await first.cover(series.id)
        precondition(ReaderPlatformImage(imageData: cover) != nil)
        let list = try await first.books(series: series.id, page: 0)
        precondition(list.last && list.content.map(\.title) == ["Volume 1", "Volume 2"])
        precondition(list.content.allSatisfy { $0.canOpen && !$0.readable && !$0.completed && $0.readProgress?.page == nil })

        let name = UUID().uuidString
        let defaults = UserDefaults(suiteName: name)!
        defer { defaults.removePersistentDomain(forName: name) }
        defaults.set(true, forKey: CommunityReadingPolicy.key)
        let privacy = CommunityReadingPolicy(defaults: defaults)
        defaults.set(false, forKey: CommunityReadingPolicy.key)
        let normal = CommunityReadingPolicy(defaults: defaults)
        for (index, item) in list.content.enumerated() {
            let policy = index == 0 ? privacy : normal
            let book = try await first.refresh(item, policy: policy)
            precondition(book.readable && book.media.pagesCount == 4 && book.startPage == 1)
            for page in 1...4 {
                let bytes = try await first.image(book, page: page)
                guard let bitmap = NSBitmapImageRep(data: bytes), let color = bitmap.colorAt(x: 0, y: 0) else { fatalError("no pixels") }
                precondition(bitmap.pixelsWide == 600 && abs(Double(color.redComponent) * 255 - Double(page * 50)) < 2)
                precondition(abs(Double(color.blueComponent) * 255 - Double((index + 1) * 70)) < 2)
                if policy.isPrivate { try await first.record(book, page: page, policy: policy) }
            }
        }
        let afterImages = try await second.books(series: series.id, page: 0)
        precondition(afterImages.content.allSatisfy { $0.readProgress?.page == nil && !$0.completed })
        let book = afterImages.content[1]
        try await first.record(book, page: 1, policy: normal)
        let started = try await second.refresh(book, policy: normal)
        precondition(started.readProgress?.page == 1 && !started.completed)
        let writer = ReadingServerProgressWriter()
        for page in [1, 3, 2] { writer.show(page, book: book, client: first, policy: normal) }
        while writer.syncing { try await Task.sleep(for: .milliseconds(20)) }
        let resumed = try await second.refresh(book, policy: privacy)
        precondition(!writer.failed && resumed.startPage == 2 && !resumed.completed)
        try await second.record(resumed, page: 4, policy: privacy)
        let unchanged = try await first.refresh(book, policy: normal)
        precondition(unchanged.startPage == 2 && !unchanged.completed)
        try await second.record(resumed, page: 4, policy: normal)
        let finished = try await first.refresh(book, policy: normal)
        precondition(finished.completed && finished.startPage == 1 && finished.readProgress?.page == 4)
        try await first.record(finished, page: 1, policy: normal)
        let final = try await second.books(series: series.id, page: 0)
        precondition(final.content[1].completed && final.content[1].readProgress?.page == 4)
        precondition(!final.content[0].completed && final.content[0].readProgress?.page == nil)
        print("PASS: Suwayomi Basic Auth, category search, cover, 2 chapters × 4 pages (pixel checks), private reads and cross-client progress")
    }
}
