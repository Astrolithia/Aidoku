import Foundation

@main
struct CommunityBackupArchiveChecks {
    typealias Archive = CommunityBackupArchive
    typealias Backup = CommunityMacBackup

    private static func verifyPortableImport() async throws {
        let source = "zh.sample"
        let boundary = String(repeating: "书", count: 1_365) + "a" // 4096 UTF-8 bytes
        let tooLong = boundary + "b"
        let date = Date(timeIntervalSince1970: 1_760_000_000)
        let ids = ["safe", "title", tooLong, "bad\0id"]
        let payload: [String: Any] = [
            "date": date,
            "library": ids.map { ["sourceId": source, "mangaId": $0] },
            "manga": ids.map { ["sourceId": source, "id": $0, "title": $0 == "title" ? tooLong : boundary] },
            "chapters": [["sourceId": source, "mangaId": "safe", "id": "ok", "title": tooLong]],
            "history": ["ok", tooLong, "bad\0chapter"].map { key -> [String: Any] in
                ["sourceId": source, "mangaId": "safe", "chapterId": key, "completed": true, "dateRead": date]
            }
        ]
        let data = try PropertyListSerialization.data(fromPropertyList: payload, format: .binary, options: 0)
        let preview = try CommunityBackupPreview.decode(data, installedSourceIDs: [source], local: .init(library: [], history: []))
        precondition(preview.unsupportedSections.contains { $0.contains("超长") })
        let plan = preview.reconciliation!
        let books = plan.libraryMerge.additions.map {
            Backup.Book(id: .init(sourceID: $0.id.sourceID, mangaKey: $0.id.mangaKey), title: $0.title,
                        sourceName: "示例", viewer: Backup.Book.swapHorizontalViewer($0.viewer.rawValue))
        }
        let recent = plan.historyMerge.additions.map {
            Backup.Recent(work: .init(sourceID: $0.id.work.sourceID, mangaKey: $0.id.work.mangaKey),
                          chapterKey: $0.id.chapterKey, title: $0.chapterTitle, date: $0.dateRead)
        }
        let suite = "portable-backup-" + UUID().uuidString
        let defaults = UserDefaults(suiteName: suite)!
        defer { defaults.removePersistentDomain(forName: suite) }
        let works = Set(books.map(\.id))
        let added = try plan.readMarks.apply(installedSources: [source], localHistory: [], works: works, in: defaults)
        let repeated = try plan.readMarks.apply(installedSources: [source], localHistory: [], works: works, in: defaults)
        precondition(added == 1 && repeated == 0)
        let progress = CommunityChapterProgress.macBackupProgress(for: Set(books.map(\.id)), in: defaults)
        let next = try await Backup.encode(books: books, categories: [], progress: progress, coverURLs: [:], recent: recent)
        let restored = try Backup.decodeIfSupported(next)!
        precondition(restored.books.count == 1 && restored.books.first?.title == boundary)
        precondition(restored.progress.count == 1 && restored.progress.first?.completed == true)
        precondition(restored.recent?.count == 1 && restored.recent?.first?.title == "未命名章节")
        precondition(plan.readMarks.chapters.map(\.chapterKey) == ["ok"])
        precondition(plan.library[.invalidIdentity] == 2 && plan.library[.missingMetadata] == 1)
        precondition(plan.historySummary[.invalidIdentity] == 2)
    }

    private static func verifyCategoryNames() async throws {
        typealias Index = CommunityLibraryCategories
        let family = "👨🏽‍👩🏽‍👧🏽‍👦🏽"
        let stem = String(repeating: family, count: 24)
        let name = stem + String(repeating: "书", count: 13) + "a"
        precondition(name.count == 38 && name.utf8.count == 1_024)
        var local = Index()
        let original = try local.create(named: name)
        let actions = (0..<2).map { _ in Index.MissingCategory(id: UUID(), name: name, canCreate: true, members: []) }
        let merged = try Backup.mergingShelf(works: [], index: local, actions: actions)
        let rows = merged.index.categories
        precondition(rows.map(\.id) == [original] + actions.map(\.id) && rows.first?.name == name)
        for (index, row) in rows.dropFirst().enumerated() {
            precondition(row.name.hasPrefix(stem) && row.name.hasSuffix("（备份 \(index + 2)）"))
            precondition(row.name.count <= 40 && row.name.utf8.count <= 1_024)
        }
        let bytes = try await Backup.encode(books: [], categories: rows.map {
            .init(id: $0.id, name: $0.name, members: [])
        }, progress: [], coverURLs: [:])
        let decoded = try Backup.decodeIfSupported(bytes)!
        precondition(decoded.categories.map(\.name) == rows.map(\.name))
        let replay = try Backup.mergingShelf(works: [], index: merged.index, actions: actions)
        precondition(replay.index == merged.index)
        print("PASS: 1,024-byte category, duplicate names with intact graphemes, .aib round trip and replay")
    }

    static func verifyMergedShelfLimits() async throws {
        typealias Index = CommunityLibraryCategories
        func reject(_ works: Set<Backup.Work>, _ index: Index, _ actions: [Index.MissingCategory]) throws {
            do {
                _ = try Backup.mergingShelf(works: works, index: index, actions: actions)
                fatalError("accepted an unexportable merged shelf")
            } catch Backup.Failure.shelfLimit {}
        }

        // Both inputs are valid alone. The earlier merge wrote 1,001 categories and blocked
        // not only export, but also the mandatory safety snapshot on the next import.
        let names = (1...1_000).map { "分类\($0)" }
        let fixture = try PropertyListSerialization.data(fromPropertyList: ["date": Date(), "categories": names] as [String: Any],
                                                         format: .binary, options: 0)
        let incoming = try CommunityBackupPreview.decode(fixture, installedSourceIDs: []).categories
        var local = Index()
        let existing = try local.create(named: "本机")
        try reject([], local, local.upstreamActions(incoming, installedSourceIDs: []))
        precondition(local.categories.map(\.id) == [existing])
        try local.rename(existing, to: names[0])
        let full = try Backup.mergingShelf(works: [], index: local, actions: local.upstreamActions(incoming, installedSourceIDs: []))
        precondition(full.categories == 999 && full.index.categories.count == 1_000)
        let snapshot = try await Backup.encode(books: [], categories: full.index.categories.map {
            .init(id: $0.id, name: $0.name, members: [])
        }, progress: [], coverURLs: [:])
        let decoded = try Backup.decodeIfSupported(snapshot)!
        let replay = decoded.categories.map { Index.MissingCategory(id: $0.id, name: $0.name, canCreate: true, members: []) }
        let repeated = try Backup.mergingShelf(works: [], index: full.index, actions: replay)
        precondition(repeated.index == full.index && repeated.categories == 0)
        try reject([], full.index, [.init(id: UUID(), name: "新分类", canCreate: true, members: [])])

        let works = (0...20_000).map { Backup.Work(sourceID: "zh.test", mangaKey: String($0)) }
        _ = try Backup.mergingShelf(works: Set(works.dropLast()), index: Index(), actions: [])
        try reject(Set(works), Index(), [])
        let members = Set(works.prefix(100))
        let actions = replay.map { Index.MissingCategory(id: $0.id, name: $0.name, canCreate: false, members: members) }
        let filled = try Backup.mergingShelf(works: members, index: full.index, actions: actions)
        precondition(filled.memberships == 100_000)
        let extra = works[100]
        let oneMore = Index.MissingCategory(id: existing, name: names[0], canCreate: false, members: [extra])
        try reject(members.union([extra]), filled.index, [oneMore])
        // A stale membership does not count until its missing work returns to the shelf.
        var stale = filled.index
        try stale.assign([existing], to: extra)
        _ = try Backup.mergingShelf(works: members, index: stale, actions: [])
        try reject(members.union([extra]), stale, [])
        print("PASS: merged shelf limits, upstream overlap, unified replay, exact-limit re-export and restored memberships")
    }

    static func verifyMergedProgressLimits() throws {
        typealias State = CommunityChapterProgress
        typealias Chapter = CommunityBackupReconciliation.ChapterID
        let suite = "progress-limit-" + UUID().uuidString
        let defaults = UserDefaults(suiteName: suite)!
        defer { defaults.removePersistentDomain(forName: suite) }
        let work = Backup.Work(sourceID: "zh.test", mangaKey: "novel")
        let id = CommunityBackupReconciliation.WorkID(sourceID: work.sourceID, mangaKey: work.mangaKey)!
        let local = State(sourceID: work.sourceID, mangaKey: work.mangaKey, chapterKey: "local")
        local.recordTextPosition(42, reachedEnd: false, in: defaults)
        let before = defaults.persistentDomain(forName: suite)! as NSDictionary
        let ids = (1...Backup.maxProgress).map { Chapter(work: id, chapterKey: String($0))! }
        let duplicate = Chapter(work: id, chapterKey: "local")!
        let outside = Chapter(work: .init(sourceID: work.sourceID, mangaKey: "other"), chapterKey: "1")!
        // Exact limit, even when the preview includes duplicates, a newer local position
        // and a chapter of an unfavorited work. No 250,000 writes to UserDefaults.
        try State.validateBackupMerge(for: [work], adding: Array(ids.dropLast()) + [ids[0], duplicate, outside], in: defaults)
        let sources: Set<String> = [work.sourceID]
        do {
            _ = try CommunityBackupReadMarks(chapters: ids).apply(
                installedSources: sources, localHistory: [], works: [work], in: defaults
            )
            fatalError("accepted a read-mark merge above the export limit")
        } catch Backup.Failure.progressLimit {}
        let hint = CommunityBackupResumePages.Position(pageNumber: 2, totalPages: 10, dateRead: nil)!
        let resumes = CommunityBackupResumePages(entries: ids.map { .init(chapter: $0, position: hint) })
        do {
            _ = try resumes.apply(installedSources: sources, localHistory: [], works: [work], in: defaults)
            fatalError("accepted a resume merge above the export limit")
        } catch Backup.Failure.progressLimit {}
        precondition(defaults.persistentDomain(forName: suite)! as NSDictionary == before)
        let protected = try CommunityBackupReadMarks(chapters: [ids[0], ids[1], duplicate]).apply(
            installedSources: sources, localHistory: [ids[0]], works: [work], in: defaults
        )
        precondition(protected == 1)
        let records = State.macBackupProgress(for: [work], in: defaults)
        precondition(records.count == 2 && records.contains { $0.textOffset == 42 })
        print("PASS: merged progress limit, protected local novel, duplicates, read marks and resume rejection before writes")
    }

    static func verifyMergedFileSize() async throws {
        // Binary plists store mixed non-ASCII titles as UTF-16. Each half fits, while the
        // combined library exceeds 64 MiB despite using only half of the book budget.
        let padding = String(repeating: "x", count: 3_550)
        let books = (1...10_000).map { index in
            Backup.Book(id: .init(sourceID: "zh.test", mangaKey: String(index)), title: "书\(index)\(padding)", sourceName: "测试", viewer: 1)
        }
        for half in [books.prefix(5_000), books.suffix(5_000)] {
            let data = try await Backup.encode(books: Array(half), categories: [], progress: [], coverURLs: [:])
            let decoded = try Backup.decodeIfSupported(data)!
            precondition(decoded.books.count == 5_000)
        }
        _ = try Backup.mergingShelf(works: Set(books.map(\.id)), index: .init(), actions: [])
        do {
            try await Backup.validateMergedExport(books: books, categories: [], progress: [], coverURLs: [:], recent: [],
                                                  addingProgress: [], addingCovers: [], appVersion: nil)
            fatalError("accepted a merged file over 64 MiB")
        } catch Backup.Failure.mergedSize {}
        // Replaying the same half must not sum two file sizes. Local novel progress wins
        // over an incompatible incoming position and off-shelf rows do not enter the file.
        let local = Backup.Progress(work: books[0].id, chapterKey: "1", completed: false, pageIndex: nil,
                                    pageCount: nil, textOffset: 42, dateRead: nil)
        let hidden = [books[0], books.last!].map {
            Backup.Progress(work: $0.id, chapterKey: "1", completed: false, pageIndex: -1, pageCount: nil, textOffset: nil, dateRead: nil)
        }
        try await Backup.validateMergedExport(books: Array(books.prefix(5_000)), categories: [], progress: [local], coverURLs: [:],
                                              recent: [], addingProgress: hidden, addingCovers: [], appVersion: nil)
        do {
            try await Backup.validateMergedExport(books: [books[0]], categories: [], progress: [], coverURLs: [:], recent: [],
                                                  addingProgress: hidden, addingCovers: [], appVersion: nil)
            fatalError("trial export ignored a new position")
        } catch Backup.Failure.invalid {}
        print("PASS: individually valid 5,000-book backups, oversized trial export, overlap, local progress and off-shelf exclusions")
    }

    private static func verifyChapterTypeChange() async throws {
        let suite = "backup-type-change-" + UUID().uuidString
        let defaults = UserDefaults(suiteName: suite)!
        defer { defaults.removePersistentDomain(forName: suite) }
        for chapter in ["local-pages", "local-\(UUID().uuidString)"] {
            let local = CommunityChapterProgress(sourceID: "aidoku.mac.local", mangaKey: "/test/volume.cbz", chapterKey: chapter)
            defaults.set([1], forKey: local.pageKey + ".singlePages")
            defaults.set(["1": 90], forKey: local.pageKey + ".rotations")
            local.recordDisplayedPage(1, pageCount: 3, isImageChapter: true, in: defaults)
            local.removeLocalReaderSettings(in: defaults)
            precondition(defaults.object(forKey: local.pageKey + ".singlePages") == nil)
            precondition(defaults.object(forKey: local.pageKey + ".rotations") == nil)
            precondition(!local.hasSavedProgress(in: defaults))
        }
        let work = Backup.Work(sourceID: "zh.test", mangaKey: "changing")
        let book = Backup.Book(id: work, title: "样例", sourceName: "测试", viewer: 1)
        let state = CommunityChapterProgress(sourceID: work.sourceID, mangaKey: work.mangaKey, chapterKey: "a")
        func snapshot() -> [Backup.Progress] {
            CommunityChapterProgress.macBackupProgress(for: [work], in: defaults)
        }
        state.recordTextPosition(179, reachedEnd: false, in: defaults)
        state.recordDisplayedPage(7, pageCount: 12, isImageChapter: true, in: defaults)
        let data = try await Backup.encode(books: [book], categories: [], progress: snapshot(), coverURLs: [:])
        let row = try Backup.decodeIfSupported(data)!.progress.first!
        state.markUnread(in: defaults)
        let restored = try state.restoreMacProgress(row, in: defaults)
        precondition(restored && state.resumePageIndex(pageCount: 12, allowsImportedResume: true, in: defaults) == 7,
                     "text → image: .aib lost page 8 of 12")
        precondition(state.resumePageIndex(pageCount: 13, allowsImportedResume: true, in: defaults) == 0)
        precondition(snapshot().first?.pageCount == 12 && snapshot().first?.textOffset == nil)

        state.recordDisplayedPage(7, pageCount: 12, isImageChapter: true, in: defaults)
        state.recordTextPosition(0, reachedEnd: false, in: defaults)
        precondition(snapshot().first?.textOffset == 0 && snapshot().first?.pageIndex == nil)
        // Existing installations can have both keys. A mismatched pair must not displace text.
        defaults.set([7, 12], forKey: state.pageKey + ".imagePosition")
        precondition(snapshot().first?.textOffset == 0)
        defaults.set([0, 12], forKey: state.pageKey + ".imagePosition")
        precondition(snapshot().first?.pageIndex == 0 && snapshot().first?.pageCount == 12)
        print("PASS: text ↔ image progress, .aib resume with matching total only, legacy mixed keys")
    }

    static func main() async throws {
        try await verifyChapterTypeChange()
        try await verifyCategoryNames()
        try await verifyMergedFileSize()
        try verifyMergedProgressLimits()
        try await verifyMergedShelfLimits()
        try await verifyPortableImport()
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString, isDirectory: true)
        let archive = Archive(folder: root)
        defer { try? FileManager.default.removeItem(at: root) }
        let date = Date(timeIntervalSince1970: 1_780_000_000)
        let empty = try await archive.list()
        precondition(empty.isEmpty)
        precondition(!Archive.isDue(last: nil, days: 0, now: date))
        precondition(Archive.isDue(last: nil, days: 7, now: date))
        precondition(!Archive.isDue(last: date, days: 1, now: date.addingTimeInterval(86_399)))
        precondition(Archive.isDue(last: date, days: 1, now: date.addingTimeInterval(86_400)))

        let work = Backup.Work(sourceID: "zh.test", mangaKey: "one")
        let book = Backup.Book(id: work, title: "样例", sourceName: "测试", viewer: 1)
        let category = Backup.Category(id: UUID(), name: "待读", members: [work])
        let chapter = Backup.Progress(work: work, chapterKey: "a", completed: false, pageIndex: 4,
                                      pageCount: 12, textOffset: nil, dateRead: date)
        let text = Backup.Progress(work: work, chapterKey: "b", completed: false, pageIndex: nil,
                                   pageCount: nil, textOffset: 179, dateRead: date)
        let recent = Backup.Recent(work: work, chapterKey: "a", title: "第一话", date: date)
        let data = try await Backup.encode(books: [book], categories: [category], progress: [chapter, text],
                                           coverURLs: [:], recent: [recent])
        let original = try CommunityBackupPreview.decode(data, installedSourceIDs: [work.sourceID])
        precondition(original.counts.library == 1 && original.counts.history == 1)
        var portable = try PropertyListSerialization.propertyList(from: data, format: nil) as! [String: Any]
        var extensionFields = portable.removeValue(forKey: "aidokuMac") as! [String: Any]
        let stripped = try PropertyListSerialization.data(fromPropertyList: portable, format: .binary, options: 0)
        let standard = try CommunityBackupPreview.decode(stripped, installedSourceIDs: [work.sourceID],
                                                         local: .init(library: [], history: []))
        precondition(standard.reconciliation?.libraryMerge.additions.first?.viewer == .leftToRight)
        let roundTrip = try Backup.decodeIfSupported(data)
        precondition(roundTrip?.books == [book])
        extensionFields["viewerEncoding"] = "future"
        portable["aidokuMac"] = extensionFields
        let unsupported = try PropertyListSerialization.data(fromPropertyList: portable, format: .binary, options: 0)
        do { _ = try Backup.decodeIfSupported(unsupported); fatalError("unknown viewer encoding") }
        catch Backup.Failure.invalid {}
        print("PASS: portable reader direction after stripping the extension, native round trip and unknown encoding rejection")
        let upstream: [String: Any] = [
            "date": date,
            "categories": ["Shelf", ["title": "待读"], ["title": "智能", "group": true], "SHELF"] as [Any],
            "library": [["sourceId": work.sourceID, "mangaId": work.mangaKey, "categories": ["shelf", "待读"]],
                        ["sourceId": "zh.missing", "mangaId": "two", "categories": ["Shelf"]]]
        ]
        let fixture = try PropertyListSerialization.data(fromPropertyList: upstream, format: .binary, options: 0)
        let preview = try CommunityBackupPreview.decode(fixture, installedSourceIDs: [work.sourceID])
        precondition(preview.categories.count == 2 && preview.categories.allSatisfy { $0.members == [work] })
        var index = CommunityLibraryCategories()
        let existing = try index.create(named: "SHELF")
        let removed = index.upstreamActions(preview.categories, installedSourceIDs: ["zh.missing"])
        precondition(removed.allSatisfy { $0.members.isEmpty }) // Removed after preview; never expand the approved set.
        let applied = index.restoreMissingCategories(index.upstreamActions(preview.categories, installedSourceIDs: [work.sourceID]), allowing: [work])
        precondition(applied.categories == 1 && applied.memberships == 2 && index.categoryIDs(for: work).contains(existing))
        try index.assign([existing], to: work)
        let replay = index.restoreMissingCategories(index.upstreamActions(preview.categories, installedSourceIDs: [work.sourceID]), allowing: [work])
        precondition(replay.categories == 0 && replay.memberships == 0 && index.categoryIDs(for: work) == [existing])

        let first = try await archive.save(data, kind: .automatic, keep: 1, now: date)
        let backup = try await Backup.openIfSupported(first[0].url)!
        precondition(backup.categories.first?.id == category.id && backup.books.first?.id == work)
        precondition(backup.recent?.first?.title == recent.title && backup.recent?.first?.date == date)
        precondition(backup.progress.first(where: { $0.chapterKey == "b" })?.textOffset == 179)
        precondition(backup.missingSources(installedIDs: nil) == nil)
        precondition(backup.missingSources(installedIDs: [work.sourceID]) == [])
        let more = ["zh.other", "zh.test", "zh.alpha"].enumerated().map { index, id in
            Backup.Book(id: .init(sourceID: id, mangaKey: "extra-\(index)"), title: "同名样本", sourceName: "测试", viewer: 1)
        }
        let many = try await Backup.encode(books: [book] + more, categories: [category], progress: [text], coverURLs: [:])
        let unified = try Backup.decodeIfSupported(many)!
        let missing = unified.missingSources(installedIDs: ["zh.other"])
        precondition(missing?.map(\.id) == ["zh.alpha", "zh.test"] && missing?.map(\.bookCount) == [1, 2])
        precondition(unified.books.count == 4 && unified.progress.first?.textOffset == 179)
        let legacy = try await Backup.encode(books: [book], categories: [], progress: [], coverURLs: [:])
        let old = try Backup.decodeIfSupported(legacy)
        precondition(old != nil && old?.recent == nil)
        var broken = backup
        broken.recent = [recent, recent]
        do { _ = try broken.encodeAIB(appVersion: nil); fatalError("duplicate recent identity accepted") }
        catch Backup.Failure.invalid {}

        let manual = root.appendingPathComponent("automatic_invalid.aib")
        try legacy.write(to: manual)
        for n in 1...5 {
            _ = try await archive.save(data, kind: .safety, keep: 3, now: date.addingTimeInterval(Double(n)))
        }
        do { _ = try await archive.save(Data([0, 1, 2]), kind: .automatic, keep: 1); fatalError("corrupt file accepted") }
        catch Backup.Failure.invalid {}
        let kept = try await archive.list()
        precondition(kept.count == 4 && kept.contains { $0.id == first[0].id })
        let rotated = try await archive.save(data, kind: .automatic, keep: 1, now: date.addingTimeInterval(8))
        precondition(rotated.count == 4 && rotated.first?.kind == .automatic)
        precondition(!FileManager.default.fileExists(atPath: first[0].url.path))
        let unchanged = try Data(contentsOf: manual)
        precondition(unchanged == legacy)
        let files = try FileManager.default.contentsOfDirectory(atPath: root.path)
        precondition(files.count == 5 && files.allSatisfy { $0.hasSuffix(".aib") })
        let blocked = Archive(folder: manual)
        do { _ = try await blocked.save(data, kind: .safety, keep: 1); fatalError("wrote to a non-directory") }
        catch is CocoaError {}

        let suite = "backup-check-" + UUID().uuidString
        let defaults = UserDefaults(suiteName: suite)!
        defer { defaults.removePersistentDomain(forName: suite) }
        let state = CommunityChapterProgress(sourceID: work.sourceID, mangaKey: work.mangaKey, chapterKey: "a")
        let added = try state.restoreMacProgress(chapter, in: defaults)
        let duplicate = try state.restoreMacProgress(chapter, in: defaults)
        precondition(added && !duplicate)
        precondition(state.resumePageIndex(pageCount: 12, allowsImportedResume: true, in: defaults) == 4)
        let snapshot = CommunityChapterProgress.macBackupProgress(for: [work], in: defaults)
        precondition(snapshot.first?.pageIndex == 4 && snapshot.first?.pageCount == 12)
        // Imported hints are not verified image snapshots yet.
        precondition(state.displayedImagePage(in: defaults) == nil)
        state.recordDisplayedPage(11, pageCount: 19, isImageChapter: true, in: defaults)
        let page = state.displayedImagePage(in: defaults)
        precondition(page?.number == 12 && page?.total == 19)
        defaults.set(10, forKey: state.pageKey)
        precondition(state.displayedImagePage(in: defaults) == nil)
        state.recordTextPosition(8, reachedEnd: false, in: defaults)
        precondition(state.displayedImagePage(in: defaults) == nil)
        state.markUnread(in: defaults)
        precondition(state.displayedImagePage(in: defaults) == nil)

        // Portable opt-in source preferences round-trip, validation, local choice protection, and old-format compatibility.
        let validPrefs = Backup.SourcePreferences.sanitized(
            pinned: ["zh.alpha", "en.beta", "https://secret:pass@bad.example/index.json"],
            disabled: ["zh.gamma", "../escape"]
        )!
        precondition(validPrefs.pinned == ["en.beta", "zh.alpha"] && validPrefs.disabled == ["zh.gamma"])
        let withPrefsData = try await Backup.encode(
            books: [book], categories: [], progress: [], coverURLs: [:], sourcePreferences: validPrefs
        )
        let decodedPrefsBackup = try Backup.decodeIfSupported(withPrefsData)!
        precondition(decodedPrefsBackup.sourcePreferences == validPrefs)
        let mergePlan = decodedPrefsBackup.sourcePreferences!.mergePlan(
            localPinned: ["zh.alpha", "zh.gamma"], // local pinned zh.gamma must NOT be overridden by backup disabled
            localDisabled: ["en.beta"] // local disabled en.beta must NOT be overridden by backup pinned
        )
        precondition(mergePlan.addPinned.isEmpty && mergePlan.addDisabled.isEmpty && mergePlan.keptLocalCount == 3)
        let freshPlan = decodedPrefsBackup.sourcePreferences!.mergePlan(localPinned: [], localDisabled: [])
        precondition(freshPlan.addPinned == ["en.beta", "zh.alpha"] && freshPlan.addDisabled == ["zh.gamma"] && freshPlan.keptLocalCount == 0)
        // Old format without sourcePreferences still decodes with nil.
        precondition(old?.sourcePreferences == nil)
        // Invalid or duplicate source preference IDs are rejected.
        var invalidPrefsBackup = decodedPrefsBackup
        invalidPrefsBackup.sourcePreferences = .init(pinned: ["https://evil.example"], disabled: [])
        do { _ = try invalidPrefsBackup.encodeAIB(appVersion: nil); fatalError("invalid source preference ID accepted") }
        catch Backup.Failure.invalid {}
        invalidPrefsBackup.sourcePreferences = .init(pinned: ["zh.alpha", "zh.alpha"], disabled: [])
        do { _ = try invalidPrefsBackup.encodeAIB(appVersion: nil); fatalError("duplicate source preference ID accepted") }
        catch Backup.Failure.invalid {}
        print("PASS: portable source preferences round-trip, local choice preservation, old-format compatibility and invalid ID rejection")
        print("Archive checks passed: portable imports, source availability, scheduling, round trip, legacy, corruption, rotation, write failure, progress replay")
    }
}
