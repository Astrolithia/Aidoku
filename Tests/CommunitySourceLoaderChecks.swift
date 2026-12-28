import AidokuMacRunner
import Foundation
import ZIPFoundation

// Standalone executable only. The real loader and interpreter use disposable storage, no app session.
enum CommunityMacStorage {
    nonisolated static let folder = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
    static func root() throws -> URL { folder }
}
enum CommunityZeroLogin { static let sourceID = "unused" }
final class CommunitySourceSession {
    static func legacyOffline() -> CommunitySourceSession { .init() }
    static func forSource(_ id: String) -> CommunitySourceSession {
        precondition(id != "en.old", "looked up a logged-in session for a legacy source")
        return .init()
    }
    static func discard(_ id: String) {}
    var interpreterConfiguration: AidokuMacRunner.InterpreterConfiguration { .init() }
    func prepareTokenSession(for source: AidokuMacRunner.Source) async { precondition(source.key != "en.old") }
    func restoreZeroIfNeeded() async {}
}

nonisolated private final class Fixture: URLProtocol, @unchecked Sendable {
    override class func canInit(with request: URLRequest) -> Bool { true }
    override class func canonicalRequest(for request: URLRequest) -> URLRequest { request }
    override func startLoading() {
        let url = request.url!
        precondition(request.value(forHTTPHeaderField: "Cookie") == nil && request.value(forHTTPHeaderField: "Authorization") == nil)
        precondition(!["example.invalid", "localhost", "192.168.1.1", "[::1]", "::1"].contains(url.host ?? ""), "legacy network request")
        do {
            let data = try Data(contentsOf: CommunityMacStorage.folder.appendingPathComponent(url.lastPathComponent))
            let status = url.lastPathComponent == "redirect.json" ? 302 : 200
            let response = HTTPURLResponse(url: url, statusCode: status, httpVersion: nil, headerFields: nil)!
            client?.urlProtocol(self, didReceive: response, cacheStoragePolicy: .notAllowed)
            client?.urlProtocol(self, didLoad: data)
            client?.urlProtocolDidFinishLoading(self)
        } catch { client?.urlProtocol(self, didFailWithError: error) }
    }
    override func stopLoading() {}
}

@main
struct CommunitySourceLoaderChecks {
    static func checkLegacy(root: URL, sources: URL, session: URLSession) async throws {
        typealias Loader = CommunitySourceLoader
        typealias Package = CommunityLocalSourcePackage
        let fixtures = URL(fileURLWithPath: CommandLine.arguments[2])
        let fm = FileManager.default
        func file(_ variant: String) -> URL { fixtures.appendingPathComponent(variant + ".aix") }
        for variant in ["network", "defaults", "export", "oversize", "trap", "signature", "listingSignature"] {
            do {
                let preview = try await Package.read(file(variant))
                precondition(variant == "trap" || variant == "signature")
                try await Loader.installLocal(preview)
                fatalError("accepted \(variant)")
            } catch Package.Failure.legacy {} catch Package.Failure.invalid {}
            let leftovers = try fm.contentsOfDirectory(atPath: sources.path)
            precondition(leftovers.isEmpty)
        }
        for variant in ["bounds", "descriptor", "nan"] {
            let preview = try await Package.read(file(variant))
            try await Loader.installLocal(preview)
            let source = try await Loader.openInstalled(preview.id).source
            do {
                let result = try await source.getSearchMangaList(query: "Lantern", page: 1, filters: [])
                guard variant == "nan", let hit = result.entries.first else { fatalError("missing error: \(variant)") }
                _ = try await source.getMangaUpdate(manga: hit, needsDetails: true, needsChapters: true)
                fatalError("invalid chapter number")
            } catch { precondition(error.localizedDescription.contains("旧版图源")) }
            try fm.removeItem(at: sources.appendingPathComponent(preview.id))
        }
        print("PASS: legacy import/export signatures, forbidden network and defaults, oversized memory, trap cleanup, invalid descriptor, bounds and NaN")
        for variant in ["remote", "private", "loopback", "userinfo", "redirect", "badimage", "wide"] {
            let preview = try await Package.read(file(variant))
            try await Loader.installLocal(preview)
            let source = try await Loader.openInstalled(preview.id).source
            let hits = try await source.getSearchMangaList(query: "Lantern", page: 1, filters: [])
            guard let book = hits.entries.first, book.cover == nil, book.url == nil else { fatalError("remote cover or link") }
            let details = try await source.getMangaUpdate(manga: book, needsDetails: true, needsChapters: true)
            guard let chapter = details.chapters?.first, chapter.url == nil else { fatalError("remote chapter link") }
            do {
                _ = try await source.getPageList(manga: details, chapter: chapter)
                fatalError("accepted page: \(variant)")
            } catch {
                let reason = ["badimage", "wide"].contains(variant) ? "无效数据" : "远程图片"
                precondition(error.localizedDescription.contains(reason))
            }
            try fm.removeItem(at: sources.appendingPathComponent(preview.id))
        }
        print("PASS: legacy offline only; no token/session lookup, no remote covers, links, private, loopback, userinfo or redirect pages; malformed/oversize inline images rejected")
        for variant in ["richDetails", "noDetails", "wrongDetails"] {
            let preview = try await Package.read(file(variant))
            try await Loader.installLocal(preview)
            let source = try await Loader.openInstalled(preview.id).source
            let hits = try await source.getSearchMangaList(query: "Lantern", page: 1, filters: [])
            let saved = hits.entries[0]
            if variant == "wrongDetails" {
                do {
                    _ = try await source.getMangaUpdate(manga: saved, needsDetails: false, needsChapters: true)
                    fatalError("accepted details for a different book")
                } catch { precondition(error.localizedDescription.contains("旧版图源")) }
            } else {
                if variant == "richDetails" {
                    let full = try await source.getMangaUpdate(manga: saved, needsDetails: true, needsChapters: true)
                    precondition(full.title == "Full title" && full.authors == ["Author"] && full.chapters?.first?.key == "one")
                }
                // Mac and mobile history pass a saved book, asking only for its current chapters.
                let reopened = try await Loader.openInstalled(preview.id).source
                let refreshed = try await reopened.getMangaUpdate(manga: saved, needsDetails: false, needsChapters: true)
                guard refreshed.title == "Lantern", refreshed.authors == saved.authors,
                      refreshed.cover == nil, refreshed.url == nil, let chapter = refreshed.chapters?.first,
                      chapter.key == "one" else { fatalError("legacy history refresh") }
                let pages = try await reopened.getPageList(manga: saved, chapter: chapter)
                guard case .text("Hello") = pages.first?.content else { fatalError("legacy history page") }
            }
            try fm.removeItem(at: sources.appendingPathComponent(preview.id))
        }
        print("PASS: legacy history → chapters → first page, required detail fields, missing export and wrong identity")
        for variant in ["listing", "listingDescriptor", "listingNoNames", "text"] {
            let preview = try await Package.read(file(variant))
            try await Loader.installLocal(preview)
            let source = try await Loader.openInstalled(preview.id).source
            let listings = try await source.getListings()
            let available = variant == "listing" || variant == "listingDescriptor"
            precondition(source.hasListings == available && source.features.providesListings == available)
            precondition(listings.map(\.name) == (available ? ["热门", "New"] : []))
            if available {
                for (listing, page) in [(listings[0], 0), (listings[1], Int.max), (.init(id: "New", name: "other"), 1)] {
                    do {
                        _ = try await source.getMangaList(listing: listing, page: page)
                        fatalError("accepted invalid listing request")
                    } catch { precondition(error.localizedDescription.contains("旧版图源")) }
                }
                if variant == "listingDescriptor" {
                    do {
                        _ = try await source.getMangaList(listing: listings[0], page: 1)
                        fatalError("accepted invalid listing result")
                    } catch { precondition(error.localizedDescription.contains("旧版图源")) }
                } else {
                    for listing in listings {
                        for page in 1...2 {
                            let result = try await source.getMangaList(listing: listing, page: page)
                            guard let book = result.entries.first, book.title == listing.name, book.sourceKey == preview.id,
                                  book.key == (page == 1 ? "book" : "next"), result.hasNextPage == (page == 1),
                                  book.cover == nil, book.url == nil else { fatalError("legacy listing") }
                            let details = try await source.getMangaUpdate(manga: book, needsDetails: true, needsChapters: true)
                            guard let chapter = details.chapters?.first, chapter.url == nil else { fatalError("listing chapter") }
                            let pages = try await source.getPageList(manga: details, chapter: chapter)
                            guard case .text("Hello") = pages.first?.content else { fatalError("listing page") }
                        }
                    }
                }
            }
            let search = try await source.getSearchMangaList(query: "Lantern", page: 1, filters: [])
            precondition(search.entries.first?.title == "Lantern")
            try fm.removeItem(at: sources.appendingPathComponent(preview.id))
        }
        print("PASS: legacy UTF-8 listings, distinct pages, chapters, offline reading, optional export, bad signature/result and search fallback")
        let preview = try await Package.read(file("text"))
        precondition(preview.legacy && preview.id == "en.old" && !Loader.isInstalled(preview.id))
        try await Loader.installLocal(preview)
        let installed = try Loader.installedSources()
        precondition(installed.map(\.id) == [preview.id] && installed.first?.languages == ["en"])
        for variant in ["trap", "image"] {
            try fm.copyItem(at: file(variant), to: root.appendingPathComponent(variant + ".aix"))
            do {
                try await Loader.update(downloadPath: "sources/" + variant + ".aix", sourceID: preview.id,
                                        expectedVersion: 2, session: session)
                precondition(variant == "image")
            } catch { if variant != "trap" { throw error } }
            let source = try await Loader.openInstalled(preview.id).source
            precondition(source.version == (variant == "trap" ? 1 : 2))
            let empty = try await source.getSearchMangaList(query: nil, page: 1, filters: [])
            precondition(empty.entries.isEmpty)
            for (page, title) in ["Lantern", "灯笼"].enumerated() {
                let result = try await source.getSearchMangaList(query: title, page: page + 1, filters: [])
                guard let book = result.entries.first, book.title == title, book.sourceKey == preview.id,
                      book.viewer == .rightToLeft, result.hasNextPage == (page == 0) else { fatalError("legacy search") }
                let details = try await source.getMangaUpdate(manga: book, needsDetails: true, needsChapters: true)
                guard let chapter = details.chapters?.first, chapter.key == "one", chapter.title == "Light",
                      chapter.volumeNumber == 2, chapter.chapterNumber == 1 else { fatalError("legacy chapters") }
                let pages = try await source.getPageList(manga: details, chapter: chapter)
                switch pages.first?.content {
                case .text("Hello") where variant == "trap": break
                case .image(let value) where variant == "image" && value.size.width == 2 && value.size.height == 1: break
                default: fatalError("legacy first page")
                }
            }
        }
        try fm.removeItem(at: sources.appendingPathComponent(preview.id))
        print("PASS: legacy .aix → reopen → UTF-8 query, pagination → details → Light → Hello / inline PNG; trap rollback and valid update")
    }

    static func main() async throws {
        typealias Loader = CommunitySourceLoader
        if CommandLine.arguments.count == 4 {
            let arguments = CommandLine.arguments
            let suite = arguments[3]
            precondition(suite.hasPrefix("test.shiori.indexes.") && UUID(uuidString: String(suite.dropFirst("test.shiori.indexes.".count))) != nil)
            let isolated = UserDefaults(suiteName: suite)!
            let urls = try ["https://a.example.org/i.json", "https://b.example.org/i.json"].map(CommunityCustomIndex.address)
            if arguments[2] == "save" {
                for url in urls { try CommunityCustomIndex.set(url, included: true, in: isolated) }
                precondition(isolated.synchronize())
            } else {
                defer { isolated.removePersistentDomain(forName: suite) }
                precondition(arguments[2] == "load" && CommunityCustomIndex.saved(in: isolated) == urls)
                print("PASS: two saved index URLs survived a separate process launch")
            }
            return
        }
        let fm = FileManager.default, root = CommunityMacStorage.folder
        let config = URLSessionConfiguration.ephemeral
        config.protocolClasses = [Fixture.self]
        let session = URLSession(configuration: config)
        defer { session.invalidateAndCancel(); try? fm.removeItem(at: root) }
        let id = "en.fixture"
        let sources = root.appendingPathComponent("CommunitySources")
        let original = sources.appendingPathComponent(id)
        let wasm = try Data(contentsOf: URL(fileURLWithPath: CommandLine.arguments[1]))
        func prepare(_ folder: URL, key: String, version: Int, binary: Data) throws {
            try fm.createDirectory(at: folder, withIntermediateDirectories: true)
            let info = ["info": ["id": key, "version": version, "languages": ["en"], "name": "Fixture"] as [String: Any]]
            try JSONSerialization.data(withJSONObject: info).write(to: folder.appendingPathComponent("source.json"))
            try binary.write(to: folder.appendingPathComponent("main.wasm"))
        }
        let archive = root.appendingPathComponent("Payload")
        func localFile(_ name: String, key: String = "en.local", version: Int = 8, module: Data? = nil) throws -> URL {
            try prepare(archive, key: key, version: version, binary: module ?? wasm)
            let zip = root.appendingPathComponent(name + ".aix")
            try fm.zipItem(at: archive, to: zip)
            return zip
        }
        typealias Package = CommunityLocalSourcePackage
        func reject(_ url: URL, _ expected: Package.Failure) async throws {
            do {
                _ = try await Package.read(url)
                fatalError("accepted \(url.lastPathComponent)")
            } catch let error as Package.Failure { precondition(error == expected, "unexpected failure: \(error)") }
        }
        try await reject(localFile("invalid-id", key: "../escape"), .invalid)
        try await reject(localFile("hidden-id", key: ".hidden"), .invalid)
        try await reject(localFile("broken", module: Data([1, 2, 3])), .invalid)
        let header = Data([0, 97, 115, 109, 1, 0, 0, 0])
        try await reject(localFile("no-exports", module: header), .incompatible)
        try await reject(localFile("bad-length", module: header + Data([7, 255, 255, 255, 255, 255])), .invalid)
        try await reject(localFile("truncated", module: header + Data([7, 2, 1, 4])), .invalid)
        try await reject(localFile("oversize", module: Data(repeating: 0, count: 10_000_001)), .tooLarge)
        let old = root.appendingPathComponent("legacy.aix")
        try Data(#"{"info":{"lang":"en","id":"legacy","name":"Old","version":1}}"#.utf8)
            .write(to: archive.appendingPathComponent("source.json"))
        try wasm.write(to: archive.appendingPathComponent("main.wasm"))
        try fm.zipItem(at: archive, to: old)
        try await reject(old, .legacy)
        let bad = root.appendingPathComponent("bad.aix")
        try Data("not a package".utf8).write(to: bad)
        try await reject(bad, .invalid)
        try await reject(archive.appendingPathComponent("main.wasm"), .file)
        precondition(!fm.fileExists(atPath: sources.path))
        print("PASS: rejected invalid IDs, bad ZIP, oversized member, wrong file type, mismatched ABI and missing or malformed WASM exports")

        let settings = archive.appendingPathComponent("settings.json")
        try Data("not-json".utf8).write(to: settings)
        let invalid = try await Package.read(localFile("bad-settings"))
        do { try await Loader.installLocal(invalid); fatalError("accepted invalid settings") }
        catch Package.Failure.incompatible {}
        let leftovers = try fm.contentsOfDirectory(atPath: sources.path)
        precondition(leftovers.isEmpty)
        try fm.removeItem(at: settings)
        let unrelated = archive.appendingPathComponent("extra.txt")
        try Data("ignore".utf8).write(to: unrelated)
        let file = try localFile("new-source", module: CommunitySourceFixture.module())
        let first = try await Package.read(file)
        let second = try await Package.read(file)
        precondition(first.id == "en.local" && first.name == "Fixture" && first.version == 8 && !Loader.isInstalled(first.id))
        try Data("different file after preview".utf8).write(to: file)
        try await Loader.installLocal(first)
        do { try await Loader.installLocal(second); fatalError("overwrote a source installed after preview") }
        catch Package.Failure.conflict {}
        let reopened = try await Loader.openInstalled(first.id)
        let installedFiles = try fm.contentsOfDirectory(atPath: sources.appendingPathComponent(first.id).path)
        precondition(reopened.source.version == 8 && installedFiles.sorted() == ["main.wasm", "source.json"])
        print("PASS: no preview side effects, interpreter failure cleanup, immutable local import, conflict protection and real runner reopen")
        let source = reopened.source
        let results = try await source.getSearchMangaList(query: "Lantern", page: 1, filters: [])
        guard let hit = results.entries.first, hit.title == "Lantern", hit.sourceKey == first.id else { fatalError("search") }
        let details = try await source.getMangaUpdate(manga: hit, needsDetails: true, needsChapters: true)
        guard let chapter = details.chapters?.first, chapter.key == "one", chapter.title == "Light" else { fatalError("chapter") }
        let pages = try await source.getPageList(manga: details, chapter: chapter)
        guard case .text("Hello") = pages.first?.content else { fatalError("first page") }
        print("PASS: local .aix → real interpreter → search Lantern → chapter Light → first text page Hello")
        try fm.removeItem(at: sources.appendingPathComponent(first.id))
        try fm.removeItem(at: unrelated)

        try await checkLegacy(root: root, sources: sources, session: session)

        // Two independent catalogs; all transport is intercepted by Fixture, including failed requests.
        typealias Index = CommunityCustomIndex
        let suite = "source-index-" + UUID().uuidString
        let defaults = UserDefaults(suiteName: suite)!
        defer { defaults.removePersistentDomain(forName: suite) }
        for invalid in ["http://example.org/a", "https://user@example.org/a", "https://example.org/a?x=1",
                        "https://example.org/a#b", "https://example.org:7443/a", "file:///tmp/a", "https://127.0.0.1/a"] {
            precondition((try? Index.address(invalid)) == nil)
        }
        let a = try Index.address("https://a.example.org/first.json")
        let b = try Index.address("https://b.example.org/plugins/second.json")
        for path in ["//a.example.org/test.aix", "https://b.example.org:1234/test.aix", "http://b.example.org/test.aix",
                     "file:///tmp/test.aix", "test.zip", "test.aix?secret=1", "https://user@b.example.org/test.aix"] {
            precondition((try? Index.download(path, from: b)) == nil)
        }
        let expected = try Index.download("payload/custom.aix", from: b)
        precondition(expected.absoluteString == "https://b.example.org/plugins/payload/custom.aix")
        let row = #"{"id":"en.remote","name":"Test","version":8,"downloadURL":"payload/custom.aix"}"#
        func indexFile(_ name: String, entries: String) throws {
            let body = "{\"name\":\"Custom\",\"sources\":[\(entries)]}"
            try Data(body.utf8).write(to: root.appendingPathComponent(name))
        }
        try indexFile("first.json", entries: "")
        try indexFile("second.json", entries: row)
        try indexFile("redirect.json", entries: row)
        try indexFile("duplicates.json", entries: row + "," + row)
        for name in ["redirect.json", "duplicates.json"] {
            let badURL = b.deletingLastPathComponent().appendingPathComponent(name)
            let rejected = try? await Index.catalog(badURL, session: session)
            precondition(rejected == nil)
        }
        for url in [a, b, b] {
            _ = try await Index.catalog(url, session: session)
            try Index.set(url, included: true, in: defaults)
        }
        let reloaded = Index.saved(in: UserDefaults(suiteName: suite)!)
        precondition(reloaded == [a, b])
        let secondCatalog = try await Index.catalog(reloaded[1], session: session)
        let entry = secondCatalog.sources[0]
        let custom = try localFile("custom", key: entry.id, module: CommunitySourceFixture.module())
        for mismatch in [row.replacingOccurrences(of: "en.remote", with: "en.other"), row.replacingOccurrences(of: "8", with: "9")] {
            try indexFile("first.json", entries: mismatch)
            let wrong = try await Index.catalog(a, session: session)
            do { _ = try await Index.package(wrong.sources[0], from: a, session: session); fatalError("index mismatch") }
            catch Index.Failure.mismatch {}
        }
        let remote = try await Index.package(entry, from: b, session: session)
        try await Loader.installLocal(remote, in: defaults)
        try Index.set(b, included: false, in: defaults)
        precondition(Index.saved(in: defaults) == [a])
        let indexed = try Loader.installedSources()
        precondition(indexed.count == 1 && indexed[0].id == entry.id && !indexed[0].allowsCommunityUpdates)
        do {
            try await Loader.update(downloadPath: "sources/custom.aix", sourceID: entry.id, expectedVersion: 9, session: session)
            fatalError("default catalog replaced a custom source")
        } catch Package.Failure.conflict {}
        guard let receipt = indexed[0].customReceipt else { fatalError("missing origin") }
        let folder = sources.appendingPathComponent(entry.id)
        let marker = folder.appendingPathComponent(".custom-index")
        let originalReceipt = try Data(contentsOf: marker)
        let previousBytes = try Data(contentsOf: folder.appendingPathComponent("main.wasm"))
        precondition(originalReceipt.range(of: Data(b.absoluteString.utf8)) == nil)
        let updateRow = row.replacingOccurrences(of: "8", with: "9").replacingOccurrences(of: "custom.aix", with: "upgrade.aix")
        try indexFile("second.json", entries: updateRow)
        let update = try await Index.catalog(b, session: session).sources[0]
        let upgrade = try localFile("upgrade", key: entry.id, version: 9, module: CommunitySourceFixture.module())
        let pending = try await Index.package(update, from: b, session: session)
        func rejectUpdate(_ candidate: Package) async throws {
            do {
                try await Loader.installLocal(candidate, replacing: receipt, in: defaults)
                fatalError("untrusted or stale update")
            } catch Index.Failure.changed {} catch Index.Failure.removed {} catch is CommunitySourcePolicy.Disabled {}
        }
        try await rejectUpdate(pending) // Removed after preview.
        try Index.set(b, included: true, in: defaults)
        let sibling = try Index.address("https://b.example.org/plugins/other.json")
        try Index.set(sibling, included: true, in: defaults)
        for other in [a, sibling] {
            let otherPackage = try await Index.package(update, from: other, session: session)
            try await rejectUpdate(otherPackage)
        }
        try await rejectUpdate(Package.read(upgrade))
        try await rejectUpdate(remote) // Same version.
        let older = try localFile("downgrade", key: entry.id, version: 7, module: CommunitySourceFixture.module())
        try await rejectUpdate(Package.inspect(Data(contentsOf: older), from: b))
        CommunitySourcePolicy.apply(.disable(true), to: entry.id, in: defaults)
        try await rejectUpdate(pending)
        CommunitySourcePolicy.apply(.disable(false), to: entry.id, in: defaults)
        try Data().write(to: marker)
        let unverified = try Loader.installedSources()
        precondition(unverified.first?.customReceipt == nil && unverified.first?.allowsCommunityUpdates == false)
        try await rejectUpdate(pending)
        try Data("bad receipt".utf8).write(to: marker)
        try await rejectUpdate(pending)
        try originalReceipt.write(to: marker)
        try Data("not-json".utf8).write(to: settings)
        try fm.removeItem(at: upgrade)
        _ = try localFile("upgrade", key: entry.id, version: 9)
        try fm.removeItem(at: settings)
        let broken = try await Index.package(update, from: b, session: session)
        do {
            try await Loader.installLocal(broken, replacing: receipt, in: defaults)
            fatalError("replaced plugin with invalid settings")
        } catch Package.Failure.incompatible {}
        let retained = try await Loader.openInstalled(entry.id)
        let retainedReceipt = try Data(contentsOf: marker)
        let retainedBytes = try Data(contentsOf: folder.appendingPathComponent("main.wasm"))
        precondition(retained.source.version == 8 && retainedReceipt == originalReceipt && retainedBytes == previousBytes)
        let afterFailure = try fm.contentsOfDirectory(atPath: sources.path)
        precondition(afterFailure == [entry.id])
        try fm.removeItem(at: folder)
        try await Loader.installLocal(remote, in: defaults)
        try await rejectUpdate(pending) // Same origin and version but a new installation.
        let reinstalled = try Loader.installedSources().first!.customReceipt!
        precondition(reinstalled != receipt)
        try await Loader.installLocal(pending, replacing: reinstalled, in: defaults)
        let upgraded = try Loader.installedSources()
        precondition(upgraded.first?.version == 9 && upgraded.first?.customReceipt?.version == 9 && upgraded.first?.allowsCommunityUpdates == false)
        try await rejectUpdate(pending)
        try Index.set(b, included: false, in: defaults)
        print("PASS: exact index updates only, removed/disabled/local/legacy markers and stale previews blocked, invalid runtime rollback and atomic upgrade")
        let stillInstalled = try await Loader.openInstalled(entry.id)
        let search = try await stillInstalled.source.getSearchMangaList(query: "Lantern", page: 1, filters: [])
        precondition(search.entries.first?.title == "Lantern")
        try fm.removeItem(at: sources.appendingPathComponent(entry.id))
        try fm.removeItem(at: custom)
        print("PASS: persisted two indexes, validated origin/status, rejected ID and version mismatches, installed from second, removed URL, blocked default update, reopened and searched")
        try prepare(original, key: id, version: 1, binary: wasm)
        let previous = try Data(contentsOf: original.appendingPathComponent("source.json"))
        func check(_ v: Int) async throws {
            let loaded = try await Loader.openInstalled(id)
            let installed = try Loader.installedSources()
            let files = try fm.contentsOfDirectory(atPath: sources.path)
            let bytes = try Data(contentsOf: original.appendingPathComponent("main.wasm"))
            precondition(loaded.source.version == v && installed.map(\.version) == [v] && files == [id] && bytes == wasm)
            if v == 1 {
                let current = try Data(contentsOf: original.appendingPathComponent("source.json"))
                precondition(current == previous)
            }
        }
        try await check(1)
        for name in ["broken-zip", "wrong-source", "wrong-version", "broken-wasm", "valid"] {
            let zip = root.appendingPathComponent(name + ".aix")
            if name == "broken-zip" { try Data("invalid".utf8).write(to: zip) }
            else {
                try prepare(archive, key: name == "wrong-source" ? "other" : id,
                            version: name == "wrong-version" ? 3 : 2, binary: name == "broken-wasm" ? Data([1, 2, 3]) : wasm)
                try fm.zipItem(at: archive, to: zip)
            }
            do {
                try await Loader.update(downloadPath: "sources/" + name + ".aix", sourceID: id, expectedVersion: 2, session: session)
                precondition(name == "valid", "accepted \(name)")
            } catch {
                if name == "valid" { throw error }
            }
            try await check(name == "valid" ? 2 : 1)
            print("PASS: \(name) — reopened expected version, verified bytes and staging cleanup")
        }
    }
}
