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
        try verifyLibraryMerge(date: date)
        try verifyLibraryExport(date: date)
        try verifyReadMarkImport(date: date)
        try verifyResumeImport(date: date)
        try verifyProgressExport(date: date)
        try verifyHistoryMerge(date: date)
        try verifySourceListsRecovery(date: date)
        print("Community backup preview, library merge, progress import/export, history, and source lists checks passed")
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

    private static func verifyLibraryMerge(date: Date) throws {
        typealias WorkID = CommunityBackupReconciliation.WorkID
        struct Entry: Equatable {
            let id: WorkID
            let title: String
            let localNote: String?
        }
        func id(_ source: String, _ key: String) -> WorkID { .init(sourceID: source, mangaKey: key)! }
        func book(_ source: String, _ key: String) -> [String: String] { ["sourceId": source, "mangaId": key] }
        let kept = Entry(id: id("zh.library", "kept"), title: "Local title", localNote: "Keep local-only metadata")
        let installed: Set = ["zh.library", "zh.library-alt"]
        let fixture: [String: Any] = [
            "date": date,
            "library": [
                book("zh.library", "kept"), book("zh.library", "fresh"), book("zh.library", "fresh"),
                book("zh.library-alt", "fresh"), book("zh.missing", "fresh"), book("komga.server", "fresh"),
                book("zh.library", "blank")
            ],
            "manga": [
                ["sourceId": "zh.library", "id": "kept", "title": "Backup title"],
                ["sourceId": "zh.library", "id": "fresh", "title": "First usable title", "viewer": 4,
                 "url": "https://example.invalid/work", "cover": "http://example.invalid/cover.png"],
                ["sourceId": "zh.library", "id": "fresh", "title": "Later duplicate"],
                ["sourceId": "zh.library-alt", "id": "fresh", "title": "Other source", "viewer": "unknown legacy value",
                 "url": "https://example:example@example.invalid/work", "cover": "file:///tmp/cover.png"],
                ["sourceId": "zh.missing", "id": "fresh", "title": "Missing source"],
                ["sourceId": "komga.server", "id": "fresh", "title": "Unsupported source"],
                ["sourceId": "zh.library", "id": "blank", "title": "  "]
            ] as [[String: Any]],
            "history": [["sourceId": "zh.library", "mangaId": "progress-only", "chapterId": "1", "progress": 9]]
        ]
        let data = try PropertyListSerialization.data(fromPropertyList: fixture, format: .binary, options: 0)
        let preview = try CommunityBackupPreview.decode(
            data, installedSourceIDs: installed, local: .init(library: [kept.id], history: [])
        )
        guard let reconciliation = preview.reconciliation else { throw Failure(reason: "missing library merge plan") }
        let plan = reconciliation.libraryMerge
        try expect(plan.additions.map(\.id) == [id("zh.library", "fresh"), id("zh.library-alt", "fresh")],
                   "only planned library additions, in backup order and without duplicates or progress-only entries")
        try expect(reconciliation.library[.add] == plan.additions.count, "summary equals the concrete additions")
        let first = plan.additions[0], other = plan.additions[1]
        try expect(first.title == "First usable title" && first.viewer == .webtoon, "first metadata and original viewer mapping")
        try expect(first.url?.absoluteString == "https://example.invalid/work"
                   && first.cover?.absoluteString == "http://example.invalid/cover.png", "web metadata round-trips")
        try expect(other.url == nil && other.cover == nil && other.viewer == .unknown, "unsafe links and invalid viewer are omitted")

        func makeEntry(_ book: CommunityBackupLibraryMerge.Book) -> Entry {
            Entry(id: book.id, title: book.title, localNote: nil)
        }
        let expandedSources = installed.union(["zh.missing", "komga.server"])
        guard let merged = plan.merge(into: [kept], installedSources: expandedSources, identity: \.id, makeEntry: makeEntry)
        else { throw Failure(reason: "merge did not produce an in-memory result") }
        try expect(merged.entries == [kept, makeEntry(first), makeEntry(other)] && merged.added == 2,
                   "append only, keep local values and reject works not in the preview even if newly installed")
        let again = plan.merge(into: merged.entries, installedSources: installed, identity: \.id, makeEntry: makeEntry)
        try expect(again?.entries == merged.entries && again?.added == 0, "reapplying one plan is idempotent")
        let freshPreview = try CommunityBackupPreview.decode(
            data, installedSourceIDs: installed, local: .init(library: Set(merged.entries.map(\.id)), history: [])
        )
        try expect(freshPreview.reconciliation?.libraryMerge.additions.isEmpty == true, "reopening the same backup proposes no duplicates")

        let intervening = Entry(id: first.id, title: "Added locally after preview", localNote: "Keep")
        let changed = plan.merge(into: [kept, intervening], installedSources: ["zh.library"], identity: \.id, makeEntry: makeEntry)
        try expect(changed?.entries == [kept, intervening] && changed?.added == 0,
                   "recheck local identity and installed sources at merge time")
        try expect(plan.merge(into: nil, installedSources: installed, identity: \.id, makeEntry: makeEntry) == nil,
                   "refuse to merge when the current library cannot be read")
        try expect(plan.merge(into: [kept], installedSources: nil, identity: \.id, makeEntry: makeEntry) == nil,
                   "refuse to merge when current sources cannot be confirmed")
    }

    private static func verifyLibraryExport(date: Date) throws {
        // Independent projection of upstream's required fields. The Mac preview alone is lenient about these.
        struct OriginalBackup: Decodable {
            struct LibraryWork: Decodable {
                let lastOpened: Date
                let lastUpdated: Date
                let dateAdded: Date
                let sourceId: String
                let mangaId: String
            }
            struct Manga: Decodable {
                let sourceId: String
                let id: String
                let title: String
                let status: Int
                let nsfw: Int
                let viewer: Int
            }
            let library: [LibraryWork]
            let manga: [Manga]
            let sources: [String]
            let date: Date
            let version: String
        }

        typealias Book = CommunityBackupLibraryMerge.Book
        let first = Book(id: .init(sourceID: "zh.first", mangaKey: "shared")!, title: "第一部 📚",
                         url: "https://example.invalid/work", cover: "https://example.invalid/cover.png", viewer: 1)
        let second = Book(id: .init(sourceID: "zh.second", mangaKey: "shared")!, title: "Second",
                          url: nil, cover: nil, viewer: 4)
        let data = try CommunityBackupExport.encode(books: [first, second, first], date: date, version: "1.0")
        try expect(data.starts(with: Data("bplist00".utf8)), "export uses upstream binary plist, not renamed JSON")
        let upstream = try PropertyListDecoder().decode(OriginalBackup.self, from: data)
        try expect(upstream.library.count == 2 && upstream.manga.count == 2, "upstream required records and de-duplication")
        try expect(upstream.library.allSatisfy { $0.mangaId == "shared" && $0.dateAdded == date
                   && $0.lastOpened == .distantPast && $0.lastUpdated == .distantPast }, "upstream dates and canonical work keys")
        try expect(upstream.manga.map(\.sourceId) == ["zh.first", "zh.second"] && upstream.manga.map(\.viewer) == [1, 4],
                   "works from different sources remain distinct and keep their viewer values")
        try expect(upstream.manga.allSatisfy { $0.id == "shared" && $0.status == 0 && $0.nsfw == -1 }, "required unknown metadata")
        try expect(upstream.date == date && upstream.version == "1.0" && upstream.sources == ["zh.first", "zh.second"],
                   "backup metadata and source references")

        let plist = try PropertyListSerialization.propertyList(from: data, format: nil) as? [String: Any]
        try expect(Set(plist?.keys.map { $0 } ?? []) == ["library", "manga", "sources", "date", "version", "name", "automatic"],
                   "omits unexported sections rather than emitting empty replacements")
        let preview = try CommunityBackupPreview.decode(
            data, installedSourceIDs: ["zh.first", "zh.second"], local: .init(library: [], history: [])
        )
        try expect(preview.reconciliation?.libraryMerge.additions == [first, second], "exported works round-trip through the Mac importer")
        try expect(preview.counts.history == 0 && preview.counts.readingProgress == 0, "does not export history or progress")

        do {
            _ = try CommunityBackupExport.encode(books: [], date: date, version: nil)
            throw Failure(reason: "empty export was allowed")
        } catch CommunityBackupExport.ExportError.emptyLibrary { }
        do {
            let invalid = Book(id: first.id, title: "  ", url: nil, cover: nil, viewer: nil)
            _ = try CommunityBackupExport.encode(books: [invalid], date: date, version: nil)
            throw Failure(reason: "incomplete library was exported")
        } catch CommunityBackupExport.ExportError.invalidWork { }
    }

    private static func verifyReadMarkImport(date: Date) throws {
        typealias Plan = CommunityBackupReconciliation
        func chapter(_ key: String, source: String = "zh.ready") -> Plan.ChapterID {
            .init(work: .init(sourceID: source, mangaKey: "work"), chapterKey: key)!
        }
        func storage(_ id: Plan.ChapterID) -> CommunityChapterProgress {
            .init(sourceID: id.work.sourceID, mangaKey: id.work.mangaKey, chapterKey: id.chapterKey)
        }
        func row(_ id: Plan.ChapterID, page: Int? = nil, completed: Bool = true) -> [String: Any] {
            var result: [String: Any] = [
                "sourceId": id.work.sourceID, "mangaId": id.work.mangaKey, "chapterId": id.chapterKey,
                "completed": completed, "dateRead": date
            ]
            if let page { result["progress"] = page }
            return result
        }
        let fresh = chapter("fresh"), ongoing = chapter("ongoing"), duplicate = chapter("duplicate")
        let localPage = chapter("local-page"), localText = chapter("local-text"), localRead = chapter("local-read")
        let oldHistory = chapter("old-history"), newHistory = chapter("new-history"), newProgress = chapter("new-progress")
        let removedSource = chapter("fresh", source: "zh.removed-after-preview")
        let installed: Set = ["zh.ready", removedSource.work.sourceID]
        let suite = "aib-read-mark-checks.\(UUID().uuidString)"
        let defaults = UserDefaults(suiteName: suite)!
        defer { defaults.removePersistentDomain(forName: suite) }
        defaults.set(0, forKey: storage(localPage).pageKey)
        defaults.set(0, forKey: storage(localText).pageKey + ".textOffset")
        defaults.set(true, forKey: storage(localRead).completedKey)

        let fixture: [String: Any] = ["date": date, "history": [
            row(fresh), row(ongoing, page: 7, completed: false),
            row(duplicate, page: 3, completed: false), row(duplicate), row(duplicate),
            row(localPage), row(localText), row(localRead), row(oldHistory), row(newHistory), row(newProgress),
            row(chapter("missing", source: "zh.missing")), row(chapter("server", source: "komga.server")), row(removedSource),
            ["sourceId": "zh.ready", "mangaId": "work", "completed": true]
        ]]
        let data = try PropertyListSerialization.data(fromPropertyList: fixture, format: .binary, options: 0)
        let preview = try CommunityBackupPreview.decode(data, installedSourceIDs: installed, local: .init(library: [], history: [oldHistory])) {
            storage($0).hasSavedProgress(in: defaults)
        }
        guard let plan = preview.reconciliation else { throw Failure(reason: "missing read mark plan") }
        try expect(plan.readMarks.chapters == [fresh, duplicate, newHistory, newProgress, removedSource],
                   "only explicit completion flags, including one after a duplicate unfinished record")
        let summary = plan.readMarksSummary
        try expect(summary[.add] == 5 && summary[.keepLocal] == 4 && summary.skipped == 4,
                   "match estimated marks to actual candidates and local records")
        try expect(summary[.missingSource] == 1 && summary[.unsupportedSource] == 1 && summary[.invalidIdentity] == 1 && summary[.duplicate] == 1,
                   "report precisely why completed rows were skipped")

        // Simulate a reader writing progress and a source being removed after the preview.
        defaults.set(3, forKey: storage(newProgress).pageKey)
        let before = defaults.persistentDomain(forName: suite) ?? [:]
        do {
            _ = try plan.readMarks.apply(installedSources: installed, localHistory: nil, works: [.init(sourceID: "zh.ready", mangaKey: "work")], in: defaults)
            throw Failure(reason: "unreadable current history was treated as empty")
        } catch CommunityBackupReadMarks.ImportError.localHistoryUnavailable { }
        try expect(defaults.persistentDomain(forName: suite) as NSDictionary? == before as NSDictionary, "blocked import is read-only")

        let added = try plan.readMarks.apply(installedSources: ["zh.ready"], localHistory: [oldHistory, newHistory], works: [.init(sourceID: "zh.ready", mangaKey: "work")], in: defaults)
        try expect(added == 2, "recheck late local progress, late history and removed sources")
        var expected = before
        expected[storage(fresh).completedKey] = true
        expected[storage(duplicate).completedKey] = true
        try expect(defaults.persistentDomain(forName: suite) as NSDictionary? == expected as NSDictionary,
                   "write only the two completion flags; don't write resume pages, offsets, or history")
        try expect(try plan.readMarks.apply(installedSources: ["zh.ready"], localHistory: [oldHistory, newHistory], works: [.init(sourceID: "zh.ready", mangaKey: "work")], in: defaults) == 0,
                   "reapplying read marks is idempotent")
    }

    private static func verifyResumeImport(date: Date) throws {
        typealias Plan = CommunityBackupReconciliation
        func chapter(_ key: String, source: String = "zh.ready") -> Plan.ChapterID {
            .init(work: .init(sourceID: source, mangaKey: "work"), chapterKey: key)!
        }
        func storage(_ id: Plan.ChapterID) -> CommunityChapterProgress {
            .init(sourceID: id.work.sourceID, mangaKey: id.work.mangaKey, chapterKey: id.chapterKey)
        }
        func row(_ id: Plan.ChapterID, page: Int, total: Int? = 12, completed: Bool = false) -> [String: Any] {
            var result: [String: Any] = [
                "sourceId": id.work.sourceID, "mangaId": id.work.mangaKey, "chapterId": id.chapterKey,
                "progress": page, "completed": completed, "dateRead": date
            ]
            if let total { result["total"] = total }
            return result
        }
        let first = chapter("first"), middle = chapter("middle"), completed = chapter("completed")
        let localPage = chapter("local-page"), localHistory = chapter("local-history"), newProgress = chapter("new-progress")
        let removedSource = chapter("removed-source", source: "zh.removed")
        let suite = "aib-resume-checks.\(UUID().uuidString)"
        let defaults = UserDefaults(suiteName: suite)!
        defer { defaults.removePersistentDomain(forName: suite) }
        defaults.set(0, forKey: storage(localPage).pageKey)

        let fixture: [String: Any] = ["date": date, "history": [
            row(first, page: 1), row(middle, page: 8, total: nil), row(middle, page: 8), row(middle, page: 9),
            row(chapter("zero"), page: 0), row(chapter("out-of-range"), page: 13), row(chapter("overflow"), page: Int.max, total: Int.max),
            row(completed, page: 5), row(completed, page: 12, completed: true),
            row(localPage, page: 5), row(localHistory, page: 4), row(newProgress, page: 7), row(removedSource, page: 4),
            row(chapter("missing", source: "zh.missing"), page: 2)
        ]]
        let data = try PropertyListSerialization.data(fromPropertyList: fixture, format: .binary, options: 0)
        let installed: Set = ["zh.ready", "zh.removed"]
        let preview = try CommunityBackupPreview.decode(data, installedSourceIDs: installed, local: .init(library: [], history: [localHistory])) {
            storage($0).hasSavedProgress(in: defaults)
        }
        guard let reconciliation = preview.reconciliation else { throw Failure(reason: "missing resume plan") }
        let plan = reconciliation.resumePages
        try expect(plan.entries.map(\.chapter) == [first, middle, newProgress, removedSource],
                   "resume list excludes completed and unavailable chapters and keeps the first usable record")
        try expect(plan.entries.map(\.position.pageIndex) == [0, 7, 6, 3], "one-based pages convert exactly once")
        try expect(reconciliation.readMarks.chapters == [completed], "unfinished duplicates cannot block the read-mark plan")
        try expect(reconciliation.resumeSummary[.add] == 4 && reconciliation.resumeSummary[.keepLocal] == 2
                   && reconciliation.resumeSummary[.invalidPageRange] == 4 && reconciliation.resumeSummary[.duplicate] == 2
                   && reconciliation.resumeSummary[.missingSource] == 1, "explain invalid, repeated, protected and unavailable positions")

        defaults.set(2, forKey: storage(newProgress).pageKey)
        let before = defaults.persistentDomain(forName: suite) ?? [:]
        do {
            _ = try plan.apply(installedSources: installed, localHistory: nil, works: [.init(sourceID: "zh.ready", mangaKey: "work")], in: defaults)
            throw Failure(reason: "unknown history was treated as empty")
        } catch CommunityBackupResumePages.ImportError.localHistoryUnavailable { }
        try expect(defaults.persistentDomain(forName: suite) as NSDictionary? == before as NSDictionary, "blocked resume import writes nothing")
        let added = try plan.apply(installedSources: ["zh.ready"], localHistory: [localHistory], works: [.init(sourceID: "zh.ready", mangaKey: "work")], in: defaults)
        let after = defaults.persistentDomain(forName: suite) ?? [:]
        try expect(added == 2 && Set(after.keys).subtracting(before.keys) == [storage(first).importedResumeKey, storage(middle).importedResumeKey],
                   "recheck late progress and source removal, then write only pending hints")
        let pending = storage(middle)
        guard let stored = defaults.data(forKey: pending.importedResumeKey) else { throw Failure(reason: "no pending resume data") }
        let position = try PropertyListDecoder().decode(CommunityBackupResumePages.Position.self, from: stored)
        try expect(position.dateRead == date, "preserve backup read date for the unfinished chapter")
        try expect(pending.resumePageIndex(pageCount: 12, allowsImportedResume: true, in: defaults) == 7, "match actual image count")
        try expect(pending.resumePageIndex(pageCount: 13, allowsImportedResume: true, in: defaults) == 0, "changed count must not clamp to a different page")
        try expect(pending.resumePageIndex(pageCount: 12, allowsImportedResume: false, in: defaults) == 0, "ignore hints for non-image chapters")
        try expect(try plan.apply(installedSources: ["zh.ready"], localHistory: [localHistory], works: [.init(sourceID: "zh.ready", mangaKey: "work")], in: defaults) == 0,
                   "repeat import preserves existing pending and local progress")

        pending.recordDisplayedPage(8, pageCount: 12, in: defaults)
        try expect(defaults.data(forKey: pending.importedResumeKey) == nil && defaults.integer(forKey: pending.pageKey) == 8,
                   "first actual page display supersedes the imported hint")
        storage(first).markUnread(in: defaults)
        try expect(!storage(first).hasSavedProgress(in: defaults), "mark unread clears a pending imported hint")
    }

    private static func verifyProgressExport(date: Date) throws {
        struct OriginalHistory: Decodable {
            struct Chapter: Decodable {
                let sourceId: String
                let mangaId: String
                let chapterId: String
                let dateRead: Date
                let completed: Bool
                let progress: Int?
                let total: Int?
            }
            let history: [Chapter]
        }

        typealias Plan = CommunityBackupReconciliation
        let work = Plan.WorkID(sourceID: "zh.example", mangaKey: "作品.1")!
        let book = CommunityBackupLibraryMerge.Book(id: work, title: "Fixture", url: nil, cover: nil, viewer: nil)
        func chapter(_ key: String) -> Plan.ChapterID { .init(work: work, chapterKey: key)! }
        func storage(_ key: String, source: String = "zh.example") -> CommunityChapterProgress {
            .init(sourceID: source, mangaKey: work.mangaKey, chapterKey: key)
        }
        let suite = "aib-progress-export.\(UUID().uuidString)"
        let restoredSuite = "aib-progress-restored.\(UUID().uuidString)"
        let defaults = UserDefaults(suiteName: suite)!
        let restored = UserDefaults(suiteName: restoredSuite)!
        defer {
            defaults.removePersistentDomain(forName: suite)
            restored.removePersistentDomain(forName: restoredSuite)
        }

        let first = storage("first.页")
        first.recordDisplayedPage(0, pageCount: 12, isImageChapter: true, in: defaults)
        defaults.set(date, forKey: first.pageKey + ".lastRead")
        storage("middle").recordTextPosition(179, reachedEnd: false, in: defaults)
        storage("middle").recordDisplayedPage(7, pageCount: 12, isImageChapter: true, in: defaults)
        storage("last").recordDisplayedPage(11, pageCount: 12, isImageChapter: true, in: defaults)
        storage("manual").markRead(in: defaults)
        storage("old").recordDisplayedPage(5, pageCount: 12, in: defaults)
        storage("novel").recordTextPosition(120, reachedEnd: false, in: defaults)
        storage("novel-read").recordTextPosition(320, reachedEnd: true, in: defaults)
        storage("type-changed").recordDisplayedPage(1, pageCount: 12, isImageChapter: true, in: defaults)
        storage("type-changed").recordTextPosition(18, reachedEnd: false, in: defaults)
        storage("stale").recordDisplayedPage(5, pageCount: 12, isImageChapter: true, in: defaults)
        defaults.set(3, forKey: storage("stale").pageKey)
        storage("cleared").recordDisplayedPage(4, pageCount: 12, isImageChapter: true, in: defaults)
        storage("cleared").markUnread(in: defaults)
        storage("outside", source: "zh.other").recordDisplayedPage(5, pageCount: 12, isImageChapter: true, in: defaults)
        let hint = CommunityBackupResumePages.Position(pageNumber: 8, totalPages: 12, dateRead: date)!
        let waiting = CommunityBackupResumePages(entries: [.init(chapter: chapter("pending"), position: hint)])
        _ = try waiting.apply(installedSources: [work.sourceID], localHistory: [], works: [.init(sourceID: work.sourceID, mangaKey: work.mangaKey)], in: defaults)

        let before = defaults.persistentDomain(forName: suite) as NSDictionary?
        let records = CommunityChapterProgress.backupProgress(for: [work], in: defaults)
        let data = try CommunityBackupExport.encode(books: [book], date: date, version: "1.0", progress: records)
        try expect(before == defaults.persistentDomain(forName: suite) as NSDictionary?, "export never updates local progress")
        let upstream = try PropertyListDecoder().decode(OriginalHistory.self, from: data)
        try expect(upstream.history.count == 5, "include text → image, omit old or text positions, mismatched snapshots, and unverified hints")
        let byChapter = Dictionary(uniqueKeysWithValues: upstream.history.map { ($0.chapterId, $0) })
        try expect(byChapter["first.页"]?.progress == 1 && byChapter["first.页"]?.total == 12
                   && byChapter["first.页"]?.dateRead == date && byChapter["middle"]?.progress == 8, "export one-based pages with real total and date")
        try expect(["last", "manual", "novel-read"].allSatisfy {
            byChapter[$0]?.completed == true && byChapter[$0]?.progress == nil && byChapter[$0]?.total == nil
        }, "export only the read flag for completed works, never novel positions")
        try expect(upstream.history.allSatisfy { $0.sourceId == work.sourceID && $0.mangaId == work.mangaKey }, "scope progress to library work IDs")

        let preview = try CommunityBackupPreview.decode(data, installedSourceIDs: [work.sourceID], local: .init(library: [], history: []))
        guard let plan = preview.reconciliation else { throw Failure(reason: "exported data did not produce an import plan") }
        let marks = try plan.readMarks.apply(installedSources: [work.sourceID], localHistory: [], works: [.init(sourceID: work.sourceID, mangaKey: work.mangaKey)], in: restored)
        let positions = try plan.resumePages.apply(installedSources: [work.sourceID], localHistory: [], works: [.init(sourceID: work.sourceID, mangaKey: work.mangaKey)], in: restored)
        try expect(marks == 3 && positions == 2 && restored.bool(forKey: storage("manual").completedKey), "round-trip both supported progress types")
        try expect(storage("middle").resumePageIndex(pageCount: 12, allowsImportedResume: true, in: restored) == 7,
                   "round-trip resumes at the same physical page")
        try expect(storage("middle").resumePageIndex(pageCount: 13, allowsImportedResume: true, in: restored) == 0,
                   "a round-tripped position still requires the same actual page count")
    }

    private static func verifyHistoryMerge(date: Date) throws {
        typealias Plan = CommunityBackupReconciliation
        struct LocalEntry: Equatable {
            let id: Plan.ChapterID
            let title: String
            let date: Date
        }
        func chapter(_ key: String, source: String = "zh.ready", work: String = "work") -> Plan.ChapterID {
            .init(work: .init(sourceID: source, mangaKey: work), chapterKey: key)!
        }
        func row(_ id: Plan.ChapterID, _ readAt: Date?) -> [String: Any] {
            var result: [String: Any] = ["sourceId": id.work.sourceID, "mangaId": id.work.mangaKey, "chapterId": id.chapterKey]
            if let readAt { result["dateRead"] = readAt }
            return result
        }
        let local = chapter("local"), newest = chapter("newest"), second = chapter("second", work: "local-metadata")
        let overflow = chapter("overflow")
        let installed: Set = ["zh.ready"]
        let localBook = CommunityBackupLibraryMerge.Book(id: second.work, title: "Local title", url: nil, cover: nil, viewer: nil)
        let fixture: [String: Any] = [
            "date": date,
            "manga": [
                ["sourceId": newest.work.sourceID, "id": newest.work.mangaKey, "title": "Backup title"],
                ["sourceId": second.work.sourceID, "id": second.work.mangaKey, "title": "Outdated title"]
            ],
            "chapters": [
                ["sourceId": newest.work.sourceID, "mangaId": newest.work.mangaKey, "id": newest.chapterKey, "title": "From backup"],
                ["sourceId": second.work.sourceID, "mangaId": second.work.mangaKey, "id": second.chapterKey, "chapter": 7]
            ] as [[String: Any]],
            "history": [
                row(local, date.addingTimeInterval(100)), row(newest, date), row(overflow, date.addingTimeInterval(1)),
                row(chapter("no-date"), nil), row(chapter("no-real-date"), .distantPast),
                row(chapter("missing", source: "zh.missing"), date.addingTimeInterval(40)),
                row(chapter("built-in", source: "komga.server"), date.addingTimeInterval(50)),
                row(chapter("no-metadata", work: "unknown"), date.addingTimeInterval(60)),
                row(second, date.addingTimeInterval(8)), row(newest, date.addingTimeInterval(9)),
                ["sourceId": "zh.ready", "mangaId": "work", "dateRead": date]
            ]
        ]
        let data = try PropertyListSerialization.data(fromPropertyList: fixture, format: .binary, options: 0)
        let capacity = CommunityBackupHistoryMerge.capacity
        let snapshot = Plan.LocalSnapshot(
            library: [second.work], history: [local], historyCount: capacity - 2, libraryMetadata: [second.work: localBook]
        )
        let preview = try CommunityBackupPreview.decode(data, installedSourceIDs: installed, local: snapshot)
        guard let plan = preview.reconciliation else { throw Failure(reason: "missing history preview") }
        let additions = plan.historyMerge.additions
        try expect(additions.map(\.id) == [newest, second], "latest valid history fills only the two actual remaining slots")
        try expect(additions[0].dateRead == date.addingTimeInterval(9) && additions[0].chapterTitle == "From backup",
                   "choose the latest duplicate and preserve the original title and read date")
        try expect(additions[1].book.title == "Local title" && additions[1].chapterTitle == "第 7 话", "use local work metadata and fallback chapter number")
        let summary = plan.historySummary
        try expect(summary[.keepLocal] == 1 && summary[.add] == 2 && summary.skipped == 8, "account for every backup history row")
        try expect(summary[.historyCapacity] == 1 && summary[.invalidHistoryDate] == 2 && summary[.duplicate] == 1,
                   "count full history, missing date and duplicate separately")
        try expect(summary[.missingSource] == 1 && summary[.unsupportedSource] == 1 && summary[.missingMetadata] == 1
                   && summary[.invalidIdentity] == 1, "skip inaccessible sources and incomplete records")

        func makeEntry(_ candidate: CommunityBackupHistoryMerge.Entry) -> LocalEntry {
            .init(id: candidate.id, title: candidate.chapterTitle, date: candidate.dateRead)
        }
        let original = [LocalEntry(id: local, title: "Original", date: date.addingTimeInterval(10))]
            + (1..<(capacity - 2)).map { LocalEntry(id: chapter("existing-\($0)"), title: "Existing", date: date.addingTimeInterval(-Double($0))) }
        let originalIDs = Set(original.map(\.id))
        let merged = plan.historyMerge.merge(into: original, installedSources: installed, identity: \.id, dateRead: \.date, makeEntry: makeEntry)
        try expect(merged?.added == 2 && merged?.entries.count == capacity, "merge respects the hard cap")
        try expect(merged?.entries.filter { originalIDs.contains($0.id) } == original, "never replace, evict or reorder local history")
        try expect(merged?.entries.prefix(3).map(\.id) == [local, newest, second], "insert the additions in date order")
        let changed = original + [makeEntry(additions[0])]
        let updated = plan.historyMerge.merge(into: changed, installedSources: installed, identity: \.id, dateRead: \.date, makeEntry: makeEntry)
        try expect(updated?.added == 1 && updated?.entries.count == capacity, "recheck local chapter identity and live capacity")
        let full = changed + [LocalEntry(id: chapter("late-local"), title: "Late local", date: date)]
        let keptFull = plan.historyMerge.merge(into: full, installedSources: installed, identity: \.id, dateRead: \.date, makeEntry: makeEntry)
        try expect(keptFull?.entries == full && keptFull?.added == 0, "full local history remains untouched")
        let removedSource = plan.historyMerge.merge(into: original, installedSources: [], identity: \.id, dateRead: \.date, makeEntry: makeEntry)
        try expect(removedSource?.entries == original && removedSource?.added == 0, "a source removed after preview is skipped")
        try expect(plan.historyMerge.merge(into: nil, installedSources: installed, identity: \.id, dateRead: \.date, makeEntry: makeEntry) == nil,
                   "unreadable local history is not replaced")
        let unknown = try CommunityBackupPreview.decode(data, installedSourceIDs: installed, local: .init(library: [], history: nil))
        try expect(unknown.reconciliation?.historyMerge.additions.isEmpty == true && unknown.reconciliation?.historySummary[.unknownLocalStatus] == 7,
                   "unreadable history cannot produce additions")
    }

    private static func verifySourceListsRecovery(date: Date) throws {
        let suite = "aib-source-lists-checks.\(UUID().uuidString)"
        let defaults = UserDefaults(suiteName: suite)!
        defer { defaults.removePersistentDomain(forName: suite) }

        let existing = try CommunityCustomIndex.address("https://saved.example.org/index.json")
        try CommunityCustomIndex.set(existing, included: true, in: defaults)

        let alpha = try CommunityCustomIndex.address("https://alpha.example.org/index.json")
        let beta = try CommunityCustomIndex.address("https://beta.example.org/sub/index.json")
        let oversized = "https://long.example.org/" + String(repeating: "a", count: CommunityCustomIndex.maxAddressBytes)

        // Binary & XML plist with valid, uppercase/default-port duplicate, already-saved, credentialed, malformed, non-string, and oversized items.
        let plistFixture: [String: Any] = [
            "date": date,
            "sourceLists": [
                "  https://alpha.example.org/index.json  ",
                "https://ALPHA.EXAMPLE.ORG:443/index.json",
                "https://saved.example.org/index.json",
                "https://SAVED.EXAMPLE.ORG:443/index.json",
                "https://beta.example.org/sub/index.json",
                "https://user:secret-pass@evil.example.org/index.json",
                "https://token.example.org/index.json?token=secret123",
                "https://frag.example.org/index.json#secret",
                "http://insecure.example.org/index.json",
                "https://127.0.0.1/index.json",
                "https://printer.local/index.json",
                "https://altport.example.org:8443/index.json",
                "file:///etc/passwd",
                "",
                "   ",
                oversized,
                42,
                true,
                ["nested": "dict"]
            ] as [Any]
        ]

        for format in [PropertyListSerialization.PropertyListFormat.binary, .xml] {
            let data = try PropertyListSerialization.data(fromPropertyList: plistFixture, format: format, options: 0)
            let preview = try CommunityBackupPreview.decode(
                data, installedSourceIDs: [], savedSourceLists: CommunityCustomIndex.saved(in: defaults)
            )
            let lists = preview.sourceLists
            try expect(!preview.unsupportedSections.contains("图源列表订阅"), "sourceLists is no longer listed as unsupported")
            try expect(lists.available == [alpha, beta], "valid available source lists preserve order and normalize host/port")
            try expect(lists.alreadySaved == [existing], "already saved index is separated from available")
            try expect(lists.duplicateCount == 2, "both available and saved duplicates are counted")
            try expect(lists.invalidCount == 14, "credentialed, query, fragment, http, ip, local, port, file, blank, oversized and non-string entries are rejected")
            try expect(lists.overflowCount == 0 && !lists.malformedContainer, "within limit and valid array")
            let debugText = String(reflecting: lists)
            try expect(!debugText.contains("secret-pass") && !debugText.contains("secret123") && !debugText.contains("evil.example.org"),
                       "invalid or credentialed raw inputs are never retained in preview model")
        }

        // Legacy JSON format with null, mixed non-strings, credentials, and valid URLs.
        let jsonText = """
        {
            "date": 1700000000,
            "sourceLists": [
                "https://alpha.example.org/index.json",
                null,
                123,
                {"bad": true},
                ["nested"],
                "https://user:secret@bad.example.org/index.json",
                "https://saved.example.org/index.json"
            ]
        }
        """
        let jsonPreview = try CommunityBackupPreview.decode(
            Data(jsonText.utf8), installedSourceIDs: [], savedSourceLists: CommunityCustomIndex.saved(in: defaults)
        )
        try expect(jsonPreview.sourceLists.available == [alpha] && jsonPreview.sourceLists.alreadySaved == [existing]
                   && jsonPreview.sourceLists.invalidCount == 5 && !jsonPreview.sourceLists.malformedContainer,
                   "legacy JSON decodes mixed sourceLists safely")

        // Missing, empty, null, and malformed container cases.
        let missing = try CommunityBackupPreview.decode(Data(#"{"date":1700000000}"#.utf8), installedSourceIDs: [])
        try expect(missing.sourceLists.isEmpty, "missing sourceLists produces empty plan")
        let empty = try CommunityBackupPreview.decode(Data(#"{"date":1700000000,"sourceLists":[]}"#.utf8), installedSourceIDs: [])
        try expect(empty.sourceLists.isEmpty, "empty sourceLists produces empty plan")
        let nullField = try CommunityBackupPreview.decode(Data(#"{"date":1700000000,"sourceLists":null}"#.utf8), installedSourceIDs: [])
        try expect(nullField.sourceLists.isEmpty, "null sourceLists produces empty plan")
        let malformed = try CommunityBackupPreview.decode(Data(#"{"date":1700000000,"sourceLists":{"not":"array"}}"#.utf8), installedSourceIDs: [])
        try expect(malformed.sourceLists.malformedContainer && malformed.sourceLists.available.isEmpty && !malformed.sourceLists.isEmpty,
                   "malformed non-array sourceLists fails closed with explicit feedback")

        // Excessive input count bounded at maxInputEntries.
        let excessTotal = CommunityBackupSourceLists.maxInputEntries + 35
        let excessEntries = (0..<excessTotal).map { "https://idx\($0).example.org/index.json" }
        let excessData = try PropertyListSerialization.data(
            fromPropertyList: ["date": date, "sourceLists": excessEntries], format: .binary, options: 0
        )
        let excessPreview = try CommunityBackupPreview.decode(excessData, installedSourceIDs: [])
        try expect(excessPreview.sourceLists.available.count == CommunityBackupSourceLists.maxInputEntries
                   && excessPreview.sourceLists.overflowCount == 35,
                   "excessive sourceLists input is bounded with exact overflow count")

        // Selective opt-in import: unselected writes nothing; selected adds only chosen missing URLs; notification fires; persists across reload.
        var changeNotifications = 0
        let observer = NotificationCenter.default.addObserver(
            forName: CommunityCustomIndex.changed, object: nil, queue: nil
        ) { _ in changeNotifications += 1 }
        defer { NotificationCenter.default.removeObserver(observer) }

        let sampleData = try PropertyListSerialization.data(fromPropertyList: plistFixture, format: .binary, options: 0)
        let samplePreview = try CommunityBackupPreview.decode(
            sampleData, installedSourceIDs: [], savedSourceLists: CommunityCustomIndex.saved(in: defaults)
        )
        let emptyApply = try samplePreview.sourceLists.apply(selected: [], in: defaults)
        try expect(emptyApply.added.isEmpty && CommunityCustomIndex.saved(in: defaults) == [existing] && changeNotifications == 0,
                   "default empty selection writes nothing")

        // Attempting to pass an unlisted URL in selected is ignored.
        let unlisted = try CommunityCustomIndex.address("https://unlisted.example.org/index.json")
        let selective = try samplePreview.sourceLists.apply(selected: [alpha, unlisted], in: defaults)
        try expect(selective.added == [alpha] && selective.alreadySavedCount == 0 && changeNotifications == 1,
                   "only explicitly selected URLs from the preview are added")
        let reloadedDefaults = UserDefaults(suiteName: suite)!
        try expect(CommunityCustomIndex.saved(in: reloadedDefaults) == [existing, alpha],
                   "saved source list persists in isolated UserDefaults without overwriting existing")

        // Reconciling refreshes available vs alreadySaved.
        let refreshed = samplePreview.sourceLists.reconciled(with: CommunityCustomIndex.saved(in: reloadedDefaults))
        try expect(refreshed.available == [beta] && refreshed.alreadySaved == [alpha, existing],
                   "reconciled plan reflects newly saved URL")

        // Re-applying same selection is idempotent and does not duplicate or notify.
        let repeatApply = try samplePreview.sourceLists.apply(selected: [alpha], in: defaults)
        try expect(repeatApply.added.isEmpty && repeatApply.alreadySavedCount == 1
                   && CommunityCustomIndex.saved(in: defaults) == [existing, alpha] && changeNotifications == 1,
                   "re-applying already saved URL is idempotent")

        // Concurrent modification + capacity cap (max 20): all-or-nothing, zero partial writes!
        for i in 0..<(CommunityCustomIndex.maxCount - 3) {
            try CommunityCustomIndex.set(
                try CommunityCustomIndex.address("https://fill\(i).example.org/index.json"),
                included: true, in: defaults
            )
        }
        // Now 19 saved (existing, alpha, + 17 fill URLs); 1 slot left.
        try expect(CommunityCustomIndex.saved(in: defaults).count == CommunityCustomIndex.maxCount - 1, "19 saved before cap test")
        let gamma = try CommunityCustomIndex.address("https://gamma.example.org/index.json")
        let capData = try PropertyListSerialization.data(
            fromPropertyList: ["date": date, "sourceLists": [beta.absoluteString, gamma.absoluteString]],
            format: .binary, options: 0
        )
        let capPreview = try CommunityBackupPreview.decode(
            capData, installedSourceIDs: [], savedSourceLists: [existing] // stale snapshot from before concurrent fill
        )
        let beforeCap = CommunityCustomIndex.saved(in: defaults)
        do {
            _ = try capPreview.sourceLists.apply(selected: [beta, gamma], in: defaults)
            throw Failure(reason: "exceeding 20-index limit was allowed")
        } catch CommunityCustomIndex.Failure.limit { }
        try expect(CommunityCustomIndex.saved(in: defaults) == beforeCap,
                   "capacity overflow after concurrent modification performs zero partial writes")

        // Selecting 1 URL fits the exact 20th slot cleanly.
        let exactFit = try capPreview.sourceLists.apply(selected: [beta], in: defaults)
        try expect(exactFit.added == [beta] && CommunityCustomIndex.saved(in: defaults).count == CommunityCustomIndex.maxCount,
                   "exact 20th slot succeeds")
    }

    private static func expect(_ matches: Bool, _ reason: String) throws {
        if !matches { throw Failure(reason: reason) }
    }

    private struct Failure: Error, CustomStringConvertible {
        let reason: String
        var description: String { reason }
    }
}
