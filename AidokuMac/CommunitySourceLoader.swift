import Foundation
import AidokuRunner
import ZIPFoundation

struct LoadedCommunitySource {
    let source: AidokuRunner.Source
}

enum CommunitySourceLoader {
    static let catalogURL = URL(string: "https://aidoku-community.github.io")!
        .appendingPathComponent("sources")
        .appendingPathComponent("index.min.json")

    static func isInstalled(_ sourceID: String) -> Bool {
        guard let folder = try? installedFolder(for: sourceID) else {
            return false
        }
        return FileManager.default.fileExists(
            atPath: folder.appendingPathComponent("main.wasm").path
        )
    }

    static func load(
        downloadPath: String,
        sourceID: String
    ) async throws -> LoadedCommunitySource {
        let destination = try installedFolder(for: sourceID)

        if isInstalled(sourceID) {
            let source = try await AidokuRunner.Source(url: destination)
            return LoadedCommunitySource(source: source)
        }

        guard let url = URL(
            string: downloadPath,
            relativeTo: catalogURL
        )?.absoluteURL,
            url.scheme == "https",
            url.host == catalogURL.host,
            url.path.hasPrefix("/sources/sources/"),
            url.pathExtension == "aix"
        else {
            throw URLError(.badURL)
        }

        let (data, response) = try await URLSession.shared.data(from: url)
        guard let http = response as? HTTPURLResponse,
              (200..<300).contains(http.statusCode) else {
            throw URLError(.badServerResponse)
        }

        let archive = try Archive(data: data, accessMode: .read)
        let manager = FileManager.default
        let parent = destination.deletingLastPathComponent()
        let staging = parent.appendingPathComponent(
            ".\(UUID().uuidString)",
            isDirectory: true
        )
        try manager.createDirectory(
            at: staging,
            withIntermediateDirectories: true
        )
        defer { try? manager.removeItem(at: staging) }

        let files = [
            "source.json", "main.wasm", "icon.png",
            "filters.json", "settings.json"
        ]
        for name in files {
            guard let entry = archive["Payload/\(name)"] else { continue }
            guard entry.type == .file,
                  entry.uncompressedSize <= 10_000_000 else {
                throw CocoaError(.fileReadCorruptFile)
            }

            let file = staging.appendingPathComponent(name)
            _ = try archive.extract(entry, to: file)
        }

        let manifest = staging.appendingPathComponent("source.json")
        let info = try JSONDecoder().decode(
            AidokuRunner.SourceInfo.self,
            from: Data(contentsOf: manifest)
        )
        guard info.info.id == sourceID else {
            throw CocoaError(.fileReadCorruptFile)
        }

        try manager.moveItem(at: staging, to: destination)
        do {
            let source = try await AidokuRunner.Source(url: destination)
            return LoadedCommunitySource(source: source)
        } catch {
            try? manager.removeItem(at: destination)
            throw error
        }
    }

    private static func installedFolder(for sourceID: String) throws -> URL {
        let allowed = CharacterSet(
            charactersIn: "abcdefghijklmnopqrstuvwxyz0123456789._-"
        )
        guard !sourceID.isEmpty,
              sourceID != ".", sourceID != "..",
              sourceID.utf8.count <= 128,
              sourceID.unicodeScalars.allSatisfy({ allowed.contains($0) }) else {
            throw URLError(.badURL)
        }

        let support = try FileManager.default.url(
            for: .applicationSupportDirectory,
            in: .userDomainMask,
            appropriateFor: nil,
            create: true
        )
        return support
            .appendingPathComponent("AidokuMac", isDirectory: true)
            .appendingPathComponent("CommunitySources", isDirectory: true)
            .appendingPathComponent(sourceID, isDirectory: true)
    }
}
