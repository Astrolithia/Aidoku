import Foundation

@main
struct CommunityMigrationChecks {
    typealias Plan = CommunityMigrationPlan
    @MainActor static func main() throws {
        let suite = "migration.tests.\(UUID())"
        let defaults = UserDefaults(suiteName: suite)!
        defer { defaults.removePersistentDomain(forName: suite) }
        let a = Plan.Work(sourceID: "test.old", mangaKey: "a")
        let b = Plan.Work(sourceID: "test.new", mangaKey: "b")
        let now = Date()
        let saved = Plan.Progress(work: a, chapterKey: "old", completed: false, pageIndex: 4, pageCount: 12,
                                  textOffset: nil, dateRead: now)
        let recent = Plan.Recent(work: a, chapterKey: "old", title: "第 1 话", date: now)
        let one = Plan.Chapter(key: "new", title: "第 １ 话", number: 1)
        func snapshot(_ records: [Plan.Progress]) -> Plan.Snapshot {
            .init(original: a, target: b, targetExists: false, categories: [], targetCategories: [], progress: records, history: [recent])
        }
        let before = snapshot([saved])
        let plan = Plan(snapshot: before, original: [], target: [one])
        precondition(plan.canReplace && plan.additions.first?.chapterKey == "new")
        for chapters in [[one, one], [.init(key: "old", title: "第 2 话")], [.init(key: "new", title: "第 1 话", locked: true)],
                         [.init(key: "new", title: "第 1 话", volume: 2)], [one, .init(key: "other", title: "第 1 话")]] {
            precondition(!Plan(snapshot: before, original: [], target: chapters).canReplace)
        }
        let duplicate = Plan(snapshot: before, original: [.init(key: "old", title: one.title), .init(key: "other", title: one.title)], target: [one])
        precondition(duplicate.matched.isEmpty)
        let occupied = snapshot([saved] + plan.additions)
        precondition(Plan(snapshot: occupied, original: [], target: [one]).matched.isEmpty)
        do { try plan.validate(current: occupied, replacing: true); fatalError("stale preview") } catch Plan.Failure.stale {}
        let state = CommunityChapterProgress(sourceID: b.sourceID, mangaKey: b.mangaKey, chapterKey: "new")
        do { try plan.applyProgress(in: defaults) { throw CocoaError(.fileWriteUnknown) }; fatalError("save failed") } catch is CocoaError {}
        precondition(!state.hasSavedProgress(in: defaults))
        try plan.applyProgress(in: defaults) {}
        precondition(state.resumePageIndex(pageCount: 12, allowsImportedResume: true, in: defaults) == 4)
        precondition(state.resumePageIndex(pageCount: 11, allowsImportedResume: true, in: defaults) == 0)
        do { try plan.applyProgress(in: defaults) {}; fatalError("duplicate") } catch Plan.Failure.stale {}
        precondition(state.hasSavedProgress(in: defaults))
        let novel = Plan.Progress(work: a, chapterKey: "novel", completed: false, pageIndex: nil, pageCount: nil, textOffset: 702, dateRead: now)
        let read = Plan.Progress(work: a, chapterKey: "read", completed: true, pageIndex: nil, pageCount: nil, textOffset: nil, dateRead: now)
        let more = Plan(snapshot: snapshot([novel, read]), original: [.init(key: "novel", title: "序章"), .init(key: "read", title: "终章")],
                        target: [.init(key: "n", title: "序章"), .init(key: "r", title: "终章")])
        precondition(!more.canReplace && more.additions.count == 2)
        try more.applyProgress(in: defaults) {}
        let restored = CommunityChapterProgress.macBackupProgress(for: [b], in: defaults)
        precondition(restored.contains { $0.textOffset == 702 } && restored.contains { $0.completed })

        let category = UUID()
        func shelf(_ work: Plan.Work, progress: [Plan.Progress], history: [Plan.Recent]) -> DAVShelf {
            DAVShelf(books: [.init(id: work, title: "Example", sourceName: "Test", viewer: 0)],
                     categories: [.init(id: category, name: "Favorites", members: [work])], progress: progress, recent: history)
        }
        let old = shelf(a, progress: [saved], history: [recent])
        let base = try DAVPlan(local: old, base: nil, remote: nil).target
        let next = shelf(b, progress: plan.additions, history: [.init(work: b, chapterKey: "new", title: one.title, date: now)])
        let cloud = try DAVPlan(local: next, base: base, remote: base).target
        let pull = try DAVPlan(local: old, base: base, remote: cloud)
        precondition(pull.target.shelf == next && pull.target.removedBooks.contains(a))
        let replay = try DAVPlan(local: next, base: cloud, remote: cloud)
        precondition(!replay.uploads && !replay.downloads)
        print("PASS: offline fallback, ambiguous/locked matches, target protection, stale preview, rollback, manga, novel, read marks and WebDAV replay")
    }
}
