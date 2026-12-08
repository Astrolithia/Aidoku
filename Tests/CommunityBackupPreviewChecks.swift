import Foundation

/// Portable fixture checks for the Foundation-only preview decoder (no SwiftUI or user data).
@main
struct CommunityBackupPreviewChecks {
    static func main() async throws {
        let date = Date(timeIntervalSince1970: 1_700_000_000)
        let backup: [String: Any] = [
            "date": date,
            "name": "Fixture",
            "version": "0.9.1",
            "library": [["sourceId": "zh.installed"], ["sourceId": "zh.missing"]],
            "manga": [["sourceId": "zh.metadata"]],
            "chapters": [["sourceId": "zh.chapter"]],
            "categories": ["Old category", ["title": "New category", "sort": 1]] as [Any],
            "history": [
                ["sourceId": "zh.history", "progress": 0, "completed": false],
                ["sourceId": "zh.installed", "progress": -1, "completed": true],
                ["sourceId": "zh.installed", "progress": -1, "completed": false]
            ],
            "sources": ["zh.installed", ["id": "custom.example", "config": Data([0])], "local", "komga.example"] as [Any],
            "settings": ["fixture.setting": "fixture value"],
            "trackItems": [],
            "readingSessions": [["pagesRead": 1]],
            "newerBackupField": [1]
        ]

        for format in [PropertyListSerialization.PropertyListFormat.binary, .xml] {
            let data = try PropertyListSerialization.data(fromPropertyList: backup, format: format, options: 0)
            let result = try CommunityBackupPreview.decode(data, installedSourceIDs: ["zh.installed"])
            try expect(result.date == date && result.name == "Fixture" && result.version == "0.9.1", "backup metadata")
            try expect(result.counts.library == 2 && result.counts.categories == 2, "library and legacy/current categories")
            try expect(result.counts.history == 3 && result.counts.readingProgress == 2, "first page and completed history")
            try expect(result.counts.completed == 1 && result.counts.chapterMetadata == 1, "completed and chapter counts")
            try expect(result.sourceCount == 8, "deduplicated source references")
            try expect(result.missingSourceIDs == ["zh.chapter", "zh.history", "zh.metadata", "zh.missing"], "missing external sources")
            try expect(result.unsupportedSourceIDs == ["custom.example", "komga.example", "local"], "built-in and configured sources")
            try expect(result.unsupportedSections == ["阅读时段", "App／图源设置", "其他未知字段（1 项）"], "present, nonempty unsupported sections")
        }

        let json = Data(#"{"date":1700000000,"categories":["Legacy"],"history":[{"sourceId":"zh.legacy","progress":-1}],"settings":{}}"#.utf8)
        let legacy = try CommunityBackupPreview.decode(json, installedSourceIDs: nil)
        try expect(legacy.date == date && legacy.counts.categories == 1, "legacy JSON and Unix date")
        try expect(legacy.counts.readingProgress == 0 && legacy.unsupportedSections.isEmpty, "empty settings and unread sentinel")
        try expect(legacy.missingSourceIDs == nil && legacy.sourceCount == 1, "unknown local installation status")

        for invalid in ["not a backup", "{}", #"{"date":1700000000,"history":{}}"#] {
            do {
                _ = try CommunityBackupPreview.decode(Data(invalid.utf8), installedSourceIDs: [])
                throw Failure(reason: "invalid backup was accepted")
            } catch CommunityBackupPreview.ReadError.invalidBackup { }
        }

        let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: false)
        defer { try? FileManager.default.removeItem(at: directory) }
        let fileURL = directory.appendingPathComponent("fixture.aib")
        try json.write(to: fileURL)
        let filePreview = try await CommunityBackupPreview.read(from: fileURL, installedSourceIDs: [])
        try expect(filePreview.missingSourceIDs == ["zh.legacy"], "selected file read")
        try expect(try Data(contentsOf: fileURL) == json, "read-only preview")
        do {
            _ = try await CommunityBackupPreview.read(from: directory, installedSourceIDs: [])
            throw Failure(reason: "directory was accepted")
        } catch CommunityBackupPreview.ReadError.notAFile { }

        let file = try FileHandle(forWritingTo: fileURL)
        try file.truncate(atOffset: UInt64(CommunityBackupPreview.maximumFileSize + 1))
        try file.close()
        do {
            _ = try await CommunityBackupPreview.read(from: fileURL, installedSourceIDs: [])
            throw Failure(reason: "oversized backup was accepted")
        } catch CommunityBackupPreview.ReadError.tooLarge { }
        print("Community backup preview checks passed")
    }

    private static func expect(_ matches: Bool, _ reason: String) throws {
        if !matches { throw Failure(reason: reason) }
    }

    private struct Failure: Error, CustomStringConvertible {
        let reason: String
        var description: String { reason }
    }
}
