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
        let archive = root.appendingPathComponent("Payload")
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
