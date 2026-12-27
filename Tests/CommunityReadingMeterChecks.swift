import Foundation

// Standalone check only: do not link the real application storage provider.
nonisolated enum CommunityMacStorage {
    static let folder = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
    static func root() throws -> URL { folder }
}

@main
struct CommunityReadingMeterChecks {
    @MainActor static func main() async throws {
        let root = CommunityMacStorage.folder
        defer { try? FileManager.default.removeItem(at: root) }
        let url = root.appendingPathComponent("ReadingTime-v1.json")
        if CommandLine.arguments.contains("--corrupt") {
            try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
            let sample = Data("not a reading log".utf8)
            try sample.write(to: url)
            let meter = CommunityReadingMeter.shared
            let token = UUID()
            meter.update(token, work: .init(sourceID: "test", mangaKey: "book"), title: "test")
            meter.update(token, work: nil, title: "")
            let preserved = try Data(contentsOf: url)
            precondition(meter.error != nil && preserved == sample)
            print("Reading meter: damaged file preserved")
            return
        }
        let meter = CommunityReadingMeter.shared
        let token = UUID()
        let privatePath = "/private/test-shelf/reading-key.epub"
        meter.update(token, work: .init(sourceID: "local", mangaKey: privatePath), title: "Book")
        try await Task.sleep(for: .milliseconds(100))
        meter.update(token, work: nil, title: "")
        let data = try Data(contentsOf: url)
        let restored = try JSONDecoder().decode(CommunityReadingLog.self, from: data)
        precondition(restored.total > 0 && restored == meter.log)
        precondition(restored.days.values.allSatisfy { $0.keys.allSatisfy { $0.mangaKey != privatePath } })
        meter.clear()
        let cleared = try JSONDecoder().decode(CommunityReadingLog.self, from: Data(contentsOf: url))
        precondition(cleared == CommunityReadingLog() && meter.log == cleared)
        print("Reading meter: stop, persist, private path and clear passed")
    }
}
