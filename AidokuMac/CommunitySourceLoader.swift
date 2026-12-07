import Foundation
import AidokuRunner
import ZIPFoundation

final class LoadedCommunitySource {
    let source: AidokuRunner.Source
    private let folder: URL

    init(source: AidokuRunner.Source, folder: URL) {
        self.source = source
        self.folder = folder
    }

    deinit {
        try? FileManager.default.removeItem(at: folder)
    }
}

enum CommunitySourceLoader {
    static let catalogURL = URL(string: "https://aidoku-community.github.io")!
        .appendingPathComponent("sources")
        .appendingPathComponent("index.min.json")

    static func load(downloadPath: String) async throws -> LoadedCommunitySource {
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
        let files = ["source.json", "main.wasm",
                     "icon.png", "filters.json", "settings.json"]

        let manager = FileManager.default
        let folder = manager.temporaryDirectory
            .appendingPathComponent(UUID().uuidString, isDirectory: true)
        try manager.createDirectory(at: folder, withIntermediateDirectories: true)
        var keepFolder = false
        defer {
            if !keepFolder {
                try? manager.removeItem(at: folder)
            }
        }

        for name in files {
            guard let entry = archive["Payload/\(name)"] else { continue }
            guard entry.type == .file,
                  entry.uncompressedSize <= 10_000_000 else {
                throw CocoaError(.fileReadCorruptFile)
            }

            let destination = folder.appendingPathComponent(name)
            _ = try archive.extract(entry, to: destination)
        }

        let source = try await AidokuRunner.Source(url: folder)
        keepFolder = true
        return LoadedCommunitySource(source: source, folder: folder)
    }
}
