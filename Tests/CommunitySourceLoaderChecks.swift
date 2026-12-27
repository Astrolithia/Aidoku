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
    static func forSource(_ id: String) -> CommunitySourceSession { .init() }
    static func discard(_ id: String) {}
    var interpreterConfiguration: AidokuMacRunner.InterpreterConfiguration { .init() }
    func prepareTokenSession(for source: AidokuMacRunner.Source) async {}
    func restoreZeroIfNeeded() async {}
}

nonisolated private final class Fixture: URLProtocol, @unchecked Sendable {
    override class func canInit(with request: URLRequest) -> Bool { true }
    override class func canonicalRequest(for request: URLRequest) -> URLRequest { request }
    override func startLoading() {
        let url = request.url!
        do {
            let data = try Data(contentsOf: CommunityMacStorage.folder.appendingPathComponent(url.lastPathComponent))
            let response = HTTPURLResponse(url: url, statusCode: 200, httpVersion: nil, headerFields: nil)!
            client?.urlProtocol(self, didReceive: response, cacheStoragePolicy: .notAllowed)
            client?.urlProtocol(self, didLoad: data)
            client?.urlProtocolDidFinishLoading(self)
        } catch { client?.urlProtocol(self, didFailWithError: error) }
    }
    override func stopLoading() {}
}

@main
struct CommunitySourceLoaderChecks {
    static func main() async throws {
        typealias Loader = CommunitySourceLoader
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
        func localFile(_ name: String, key: String = "en.local", module: Data? = nil) throws -> URL {
            try prepare(archive, key: key, version: 8, binary: module ?? wasm)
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
        print("PASS: rejected invalid IDs, bad ZIP, oversized member, wrong file type, legacy manifest and missing or malformed WASM exports")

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
