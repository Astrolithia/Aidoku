import Foundation

@main
struct CommunityBackupArchiveChecks {
    typealias Archive = CommunityBackupArchive
    typealias Backup = CommunityMacBackup

    static func main() async throws {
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
        let applied = index.restoreMissingCategories(index.upstreamActions(preview.categories), allowing: [work])
        precondition(applied.categories == 1 && applied.memberships == 2 && index.categoryIDs(for: work).contains(existing))
        try index.assign([existing], to: work)
        let replay = index.restoreMissingCategories(index.upstreamActions(preview.categories), allowing: [work])
        precondition(replay.categories == 0 && replay.memberships == 0 && index.categoryIDs(for: work) == [existing])

        let first = try await archive.save(data, kind: .automatic, keep: 1, now: date)
        let backup = try await Backup.openIfSupported(first[0].url)!
        precondition(backup.categories.first?.id == category.id && backup.books.first?.id == work)
        precondition(backup.recent?.first?.title == recent.title && backup.recent?.first?.date == date)
        precondition(backup.progress.first(where: { $0.chapterKey == "b" })?.textOffset == 179)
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
        print("Archive checks passed: scheduling, round trip, legacy, corruption, rotation, write failure, progress replay")
    }
}
