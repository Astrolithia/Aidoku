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
        try verifyReconciliation(date: date)
        print("Community backup preview and reconciliation checks passed")
    }

    private static func verifyReconciliation(date: Date) throws {
        typealias Plan = CommunityBackupReconciliation
        func work(_ source: String, _ key: String) -> Plan.WorkID { .init(sourceID: source, mangaKey: key)! }
        func chapter(_ source: String, _ workKey: String, _ key: String) -> Plan.ChapterID {
            .init(work: work(source, workKey), chapterKey: key)!
        }
        func storage(_ chapter: Plan.ChapterID) -> CommunityChapterProgress {
            .init(sourceID: chapter.work.sourceID, mangaKey: chapter.work.mangaKey, chapterKey: chapter.chapterKey)
        }
        func book(_ source: String, _ key: String) -> [String: String] { ["sourceId": source, "mangaId": key] }
        func progress(_ source: String, _ workKey: String, _ key: String, _ page: Int) -> [String: Any] {
            ["sourceId": source, "mangaId": workKey, "chapterId": key, "progress": page]
        }
        let installed: Set = ["zh.left", "zh.right"]
        let local = Plan.LocalSnapshot(
            library: [work("zh.left", "shared"), work("zh.absent", "already-local")],
            history: [chapter("zh.left", "shared", "history-only")]
        )
        let suite = "aib-preview-checks.\(UUID().uuidString)"
        let defaults = UserDefaults(suiteName: suite)!
        defer { defaults.removePersistentDomain(forName: suite) }
        let pageZero = storage(chapter("zh.left", "shared", "1"))
        defaults.set(0, forKey: pageZero.pageKey)
        defaults.set(true, forKey: storage(chapter("zh.left", "shared", "read-flag")).completedKey)
        defaults.set(0, forKey: storage(chapter("zh.left", "shared", "text-offset")).pageKey + ".textOffset")
        let before = defaults.persistentDomain(forName: suite) as NSDictionary?

        let fixture: [String: Any] = [
            "date": date,
            "library": [
                book("zh.left", "shared"), book("zh.right", "shared"), book("zh.right", "shared"),
                book("zh.absent", "already-local"), book("zh.missing", "shared"), book("komga.server", "shared"),
                book("zh.left", "no-metadata"), book("zh.left", "  ")
            ],
            "manga": [
                ["sourceId": "zh.left", "id": "shared", "title": "Same Title"],
                ["sourceId": "zh.right", "id": "shared", "title": "Same Title"],
                ["sourceId": "zh.right", "id": "no-metadata", "title": "Other Source"]
            ],
            "history": [
                progress("zh.left", "shared", "1", 18), progress("zh.left", "shared", "read-flag", 12),
                progress("zh.left", "shared", "text-offset", 3), progress("zh.left", "shared", "history-only", 5),
                progress("zh.right", "shared", "1", 0), progress("zh.right", "shared", "1", 2),
                progress("zh.missing", "shared", "1", 4), progress("komga.server", "shared", "1", 6),
                progress("zh.left", "shared", "", 3), progress("zh.left", "shared", "not-started", -1),
                ["sourceId": "zh.left", "mangaId": "shared", "chapterId": "completed-only", "completed": true]
            ]
        ]
        let data = try PropertyListSerialization.data(fromPropertyList: fixture, format: .binary, options: 0)
        let check = try CommunityBackupPreview.decode(data, installedSourceIDs: installed, local: local) {
            storage($0).hasSavedProgress(in: defaults)
        }
        guard let plan = check.reconciliation else { throw Failure(reason: "missing reconciliation") }
        try expect(plan.library[.add] == 1 && plan.library[.keepLocal] == 2, "work identity includes source, never the title")
        try expect(plan.library.skipped == 5 && plan.library[.duplicate] == 1 && plan.library[.invalidIdentity] == 1, "library skips count each row once")
        try expect(plan.library[.missingSource] == 1 && plan.library[.unsupportedSource] == 1 && plan.library[.missingMetadata] == 1,
                   "unavailable source or metadata prevents a planned addition")
        try expect(plan.progress[.add] == 2 && plan.progress[.keepLocal] == 4, "chapter identity, page zero, manual read flag, novel offset and local history")
        try expect(plan.progress.skipped == 4 && plan.progress[.duplicate] == 1 && plan.progress[.invalidIdentity] == 1,
                   "unstarted history is excluded; invalid or duplicate progress is counted once")
        try expect(plan.progress[.missingSource] == 1 && plan.progress[.unsupportedSource] == 1, "chapter source blockers")
        try expect(before == defaults.persistentDomain(forName: suite) as NSDictionary?, "reconciliation does not change local defaults")

        let unknown = try CommunityBackupPreview.decode(data, installedSourceIDs: nil, local: local)
        try expect(unknown.reconciliation?.library[.add] == 0 && unknown.reconciliation?.library[.unknownSourceStatus] == 3,
                   "missing local source status is not an empty installation list")
        let unreadable = Plan.LocalSnapshot(library: nil, history: nil)
        let blocked = try CommunityBackupPreview.decode(data, installedSourceIDs: installed, local: unreadable) {
            storage($0).hasSavedProgress(in: defaults)
        }
        try expect(blocked.reconciliation?.library[.unknownLocalStatus] == 6 && blocked.reconciliation?.library[.add] == 0,
                   "unreadable library is not an empty library")
        try expect(blocked.reconciliation?.progress[.keepLocal] == 3 && blocked.reconciliation?.progress[.add] == 0,
                   "known progress is protected even when local history is unreadable")
    }

    private static func expect(_ matches: Bool, _ reason: String) throws {
        if !matches { throw Failure(reason: reason) }
    }

    private struct Failure: Error, CustomStringConvertible {
        let reason: String
        var description: String { reason }
    }
}
