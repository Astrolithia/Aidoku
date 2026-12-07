import Foundation
import AidokuRunner
import ZIPFoundation

struct LoadedCommunitySource {
    let source: AidokuRunner.Source
}

struct InstalledCommunitySource: Identifiable {
    let id: String
    let name: String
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

    static func installedSources() throws -> [InstalledCommunitySource] {
        let manager = FileManager.default
        let root = try installedSourcesRoot()
        guard manager.fileExists(atPath: root.path) else { return [] }

        let keys: Set<URLResourceKey> = [.isDirectoryKey, .isSymbolicLinkKey]
        let folders = try manager.contentsOfDirectory(
            at: root,
            includingPropertiesForKeys: Array(keys),
            options: [.skipsHiddenFiles]
        )
        let decoder = JSONDecoder()

        return folders.compactMap { folder -> InstalledCommunitySource? in
            guard let values = try? folder.resourceValues(forKeys: keys),
                  values.isDirectory == true,
                  values.isSymbolicLink != true,
                  isInstalled(folder.lastPathComponent) else { return nil }

            let manifest = folder.appendingPathComponent("source.json")
            guard let data = try? Data(contentsOf: manifest),
                  let source = try? decoder.decode(AidokuRunner.SourceInfo.self, from: data),
                  source.info.id == folder.lastPathComponent else { return nil }

            return InstalledCommunitySource(id: source.info.id, name: source.info.name)
        }
        .sorted { $0.name.localizedStandardCompare($1.name) == .orderedAscending }
    }

    static func openInstalled(_ sourceID: String) async throws -> LoadedCommunitySource {
        let folder = try installedFolder(for: sourceID)
        let source = try await AidokuRunner.Source(url: folder)
        return LoadedCommunitySource(source: source)
    }

    static func uninstall(_ sourceID: String) throws {
        let folder = try installedFolder(for: sourceID)
        let manager = FileManager.default
        guard manager.fileExists(atPath: folder.path) else { return }
        try manager.removeItem(at: folder)
    }

    static func load(
        downloadPath: String,
        sourceID: String
    ) async throws -> LoadedCommunitySource {
        let destination = try installedFolder(for: sourceID)

        if isInstalled(sourceID) {
            return try await openInstalled(sourceID)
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
            return try await openInstalled(sourceID)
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

        return try installedSourcesRoot()
            .appendingPathComponent(sourceID, isDirectory: true)
    }

    private static func installedSourcesRoot() throws -> URL {
        let support = try FileManager.default.url(
            for: .applicationSupportDirectory,
            in: .userDomainMask,
            appropriateFor: nil,
            create: true
        )
        return support
            .appendingPathComponent("AidokuMac", isDirectory: true)
            .appendingPathComponent("CommunitySources", isDirectory: true)
    }
}
