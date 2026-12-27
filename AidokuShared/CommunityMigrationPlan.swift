import Foundation

/// A migration is keyed by work and chapter identities, never by the order of a catalogue.
nonisolated struct CommunityMigrationPlan {
    typealias Work = CommunityMacBackup.Work
    typealias Progress = CommunityMacBackup.Progress
    typealias Recent = CommunityMacBackup.Recent

    struct Chapter {
        let key: String
        let title: String
        var volume: Float? = nil
        var number: Float? = nil
        var locked = false

        var token: String? {
            let value = title.folding(options: [.caseInsensitive, .widthInsensitive], locale: Locale(identifier: "en_US_POSIX"))
                .split(whereSeparator: \.isWhitespace).joined(separator: " ")
            guard !value.isEmpty, value != "未命名章节" else { return nil }
            return value
        }
    }

    struct Snapshot: Equatable {
        let original: Work
        let target: Work
        let targetExists: Bool
        let categories: Set<UUID>
        let targetCategories: Set<UUID>
        let progress: [Progress]
        let history: [Recent]
    }

    struct Row: Identifiable {
        let id: String
        let title: String
        let destination: Chapter?
        let reason: String?
        let progress: Progress?
        let history: Recent?
    }

    let snapshot: Snapshot
    let rows: [Row]
    var matched: [Row] { rows.filter { $0.reason == nil } }
    var canReplace: Bool { rows.allSatisfy { $0.reason == nil } }

    init(snapshot: Snapshot, original: [Chapter], target: [Chapter]) {
        self.snapshot = snapshot
        let progress = Dictionary(grouping: snapshot.progress.filter { $0.work == snapshot.original }, by: \.chapterKey)
        let history = Dictionary(grouping: snapshot.history.filter { $0.work == snapshot.original }, by: \.chapterKey)
        let occupied = Set(snapshot.progress.filter { $0.work == snapshot.target }.map(\.chapterKey))
            .union(snapshot.history.filter { $0.work == snapshot.target }.map(\.chapterKey))
        let keys = Set(progress.keys).union(history.keys)
        let catalogue = Dictionary(grouping: original, by: \.key)
        // An offline source may have no catalogue. Only actual saved titles are evidence;
        // identical keys across providers, positions and guessed ordinal numbers are not.
        let fallback = keys.compactMap { key -> Chapter? in
            guard catalogue[key] == nil, let entry = history[key]?.first else { return nil }
            return Chapter(key: key, title: entry.title)
        }
        let all = original + fallback
        let byKey = Dictionary(grouping: all, by: \.key)
        let from = Dictionary(grouping: all, by: \.token)
        let to = Dictionary(grouping: target, by: \.token)
        let targetKeys = Dictionary(grouping: target, by: \.key)
        rows = keys.sorted().map { key in
            let saved = progress[key]?.first
            let recent = history[key]?.first
            let source = byKey[key]?.first
            let title = source?.title ?? recent?.title ?? "无标题记录（\(key)）"
            func skip(_ reason: String) -> Row {
                Row(id: key, title: title, destination: nil, reason: reason, progress: saved, history: recent)
            }
            guard snapshot.original.sourceID != snapshot.target.sourceID,
                  let source, let token = source.token else { return skip("缺少可靠的章节标题") }
            guard byKey[key]?.count == 1, from[token]?.count == 1,
                  (progress[key]?.count ?? 0) <= 1, (history[key]?.count ?? 0) <= 1 else { return skip("原章节重复") }
            if let recent, catalogue[key] != nil, Chapter(key: key, title: recent.title).token != token {
                return skip("原章节标题已变化")
            }
            guard let candidates = to[token], let chapter = candidates.first else { return skip("没有同名章节") }
            guard candidates.count == 1, !chapter.key.isEmpty, targetKeys[chapter.key]?.count == 1 else { return skip("目标章节重复") }
            guard !chapter.locked else { return skip("目标章节已锁定") }
            guard source.volume == chapter.volume, source.number == nil || source.number == chapter.number else {
                return skip("卷号或章节号无法确认")
            }
            guard !occupied.contains(chapter.key) else { return skip("保留目标已有进度和历史") }
            if let saved, !saved.completed, saved.pageIndex != nil, saved.pageCount == nil {
                return skip("缺少总页数，无法验证续读位置")
            }
            return Row(id: key, title: title, destination: chapter, reason: nil, progress: saved, history: recent)
        }
    }

    var additions: [Progress] {
        matched.compactMap { row in
            guard let chapter = row.destination, let saved = row.progress else { return nil }
            return Progress(work: snapshot.target, chapterKey: chapter.key, completed: saved.completed,
                            pageIndex: saved.pageIndex, pageCount: saved.pageCount,
                            textOffset: saved.textOffset, dateRead: saved.dateRead)
        }
    }

    enum Failure: LocalizedError {
        case stale, duplicate, empty, busy
        var errorDescription: String? {
            switch self {
            case .stale: "收藏、书源或阅读数据已变化，请重新预览。"
            case .duplicate: "同批作品不能迁入同一本书，请另选目标。"
            case .empty: "目标没有可用章节，请选择其他版本。"
            case .busy: "请先关闭阅读器并完成同步、备份或待确认的同步预览。"
            }
        }
    }

    func validate(current: Snapshot, replacing: Bool) throws {
        guard current == snapshot, current.original.sourceID != current.target.sourceID,
              !replacing || canReplace else { throw Failure.stale }
    }

    /// Restore only absent records. A failed store write rolls back just this attempt.
    @MainActor func applyProgress(in defaults: UserDefaults = .standard, save: () throws -> Void) throws {
        var inserted: [CommunityChapterProgress] = []
        do {
            for row in additions {
                let state = CommunityChapterProgress(sourceID: row.work.sourceID, mangaKey: row.work.mangaKey, chapterKey: row.chapterKey)
                guard try state.restoreMacProgress(row, in: defaults) else { throw Failure.stale }
                inserted.append(state)
            }
            try save()
        } catch {
            for state in inserted { state.markUnread(in: defaults) }
            throw error
        }
    }
}
