import AidokuMacRunner
import Combine
import Foundation

/// One coordinator per process, including apps with multiple windows.
@MainActor
final class CommunityLocalBackups: ObservableObject {
    static let shared = CommunityLocalBackups()
    // Keep the starting point across all five selective upstream imports.
    static let safetyLimit = 5
    private enum Key {
        static let days = "backup.auto.intervalDays"
        static let keep = "backup.auto.keep"
        static let failure = "backup.auto.lastFailure"
    }
    enum Failure: LocalizedError {
        case busy, safety
        var errorDescription: String? {
            switch self {
            case .busy: "正在处理其他备份，请稍后再试。"
            case .safety: "恢复前副本创建失败，未开始导入。请检查本机数据和可用空间。"
            }
        }
    }

    @Published var days = UserDefaults.standard.integer(forKey: Key.days) {
        didSet { UserDefaults.standard.set(days, forKey: Key.days) }
    }
    @Published var keep = UserDefaults.standard.object(forKey: Key.keep) as? Int ?? 5 {
        didSet { UserDefaults.standard.set(keep, forKey: Key.keep) }
    }
    @Published private(set) var busy = false
    @Published private(set) var items: [CommunityBackupArchive.Item] = []
    @Published private(set) var failure = UserDefaults.standard.string(forKey: Key.failure) {
        didSet { UserDefaults.standard.set(failure, forKey: Key.failure) }
    }
    @Published private(set) var listError: String?
    @Published private(set) var notice: String?

    private var archive: CommunityBackupArchive {
        get throws {
            .init(folder: try CommunityMacStorage.root().appendingPathComponent("Backups", isDirectory: true))
        }
    }

    private init() {}

    func delete(_ item: CommunityBackupArchive.Item) async {
        guard !busy, items.contains(where: { $0.id == item.id }) else { return }
        do { try FileManager.default.removeItem(at: item.url) }
        catch { listError = "无法删除本地副本。"; return }
        await refresh()
    }

    func refresh() async {
        guard !busy else { return }
        do {
            let files = try await archive.list()
            guard !busy else { return }
            items = files
            listError = nil
        } catch { listError = "无法读取本地备份目录。" }
    }

    func check(library: CommunityLibrary, history: CommunityReadingHistory, covers: CommunityCoverOverrides, force: Bool = false) {
        guard !busy, days > 0 || force else { return }
        busy = true
        Task {
            defer { busy = false }
            do {
                let store = try archive
                items = try await store.list()
                listError = nil
                let last = items.first { $0.kind == .automatic }?.date
                guard force || CommunityBackupArchive.isDue(last: last, days: days) else { return }
                notice = nil
                let data = try await Self.encode(library: library, history: history, covers: covers)
                items = try await store.save(data, kind: .automatic, keep: keep)
                failure = nil
            } catch CommunityMacBackup.Failure.empty {
                notice = "书库和分类为空，已跳过备份。"
            } catch {
                failure = (error as? CommunityMacBackup.Failure)?.localizedDescription ?? "本地备份未完成，请检查可用空间后重试。"
            }
        }
    }

    /// Gate every write path (including individual upstream imports) behind a verified copy.
    func protect<T>(library: CommunityLibrary, history: CommunityReadingHistory, covers: CommunityCoverOverrides,
                    apply: @MainActor () async throws -> T) async throws -> T {
        guard !busy else { throw Failure.busy }
        busy = true
        defer { busy = false }
        do {
            let state = try library.macBackupState()
            guard history.storageError == nil else { throw Failure.safety }
            let before = history.entries
            let input = ExportInput(state: state, history: before)
            // An empty library needs no copy. Do not suspend before handing it to apply.
            if !input.books.isEmpty || !input.categories.isEmpty {
                let files = try covers.backupFiles(for: input.ids, adding: [])
                let progress = await Self.collectProgress(for: input.ids)
                let data = try await CommunityMacBackup.encode(books: input.books, categories: input.categories,
                    progress: progress, coverURLs: files, recent: input.recent, appVersion: input.appVersion)
                items = try await archive.save(data, kind: .safety, keep: Self.safetyLimit)
                listError = nil
                // The trial merge starts later and cannot detect edits made while saving this copy.
                guard await Self.collectProgress(for: input.ids) == progress, try library.macBackupState() == state,
                      history.entries == before, history.storageError == nil,
                      try covers.backupFiles(for: input.ids, adding: []) == files else {
                    throw CommunityMacBackup.Failure.changedDuringCheck
                }
            }
        } catch CommunityMacBackup.Failure.changedDuringCheck {
            throw CommunityMacBackup.Failure.changedDuringCheck
        } catch { throw Failure.safety }
        try Task.checkCancellation()
        return try await apply()
    }

    func export(
        library: CommunityLibrary, history: CommunityReadingHistory, covers: CommunityCoverOverrides,
        sourcePreferences: CommunityMacBackup.SourcePreferences? = nil
    ) async throws -> Data {
        guard !busy else { throw Failure.busy }
        busy = true
        defer { busy = false }
        return try await Self.encode(library: library, history: history, covers: covers, sourcePreferences: sourcePreferences)
    }

    private static func encode(
        library: CommunityLibrary, history: CommunityReadingHistory, covers: CommunityCoverOverrides,
        sourcePreferences: CommunityMacBackup.SourcePreferences? = nil
    ) async throws -> Data {
        let state = try library.macBackupState()
        guard history.storageError == nil else { throw CommunityMacBackup.Failure.unreadableLocalData }
        let input = ExportInput(state: state, history: history.entries)
        let customFiles = try covers.backupFiles(for: input.ids)
        let progress = await collectProgress(for: input.ids)
        return try await CommunityMacBackup.encode(books: input.books, categories: input.categories, progress: progress,
            coverURLs: customFiles, recent: input.recent, sourcePreferences: sourcePreferences, appVersion: input.appVersion)
    }

    /// Run after the safety snapshot, before any part of the proposed change has been written.
    static func validateMerge(
        state: CommunityLibrary.MacBackupState, history: CommunityReadingHistory, covers: CommunityCoverOverrides,
        mergedHistory: [CommunityHistoryEntry]? = nil, addingProgress: [CommunityMacBackup.Progress] = [],
        addingCovers: [CommunityMacBackup.Cover] = []
    ) async throws {
        typealias Backup = CommunityMacBackup
        guard let protected = history.backupChapterIDs else { throw Backup.Failure.unreadableLocalData }
        let before = history.entries
        let input = ExportInput(state: state, history: mergedHistory ?? before)
        let files = try covers.backupFiles(for: input.ids, adding: addingCovers)
        let local = await collectProgress(for: input.ids)
        let additions = addingProgress.filter { record in
            guard let id = record.chapterID else { return false }
            return !protected.contains(id)
        }
        try await Backup.validateMergedExport(books: input.books, categories: input.categories, progress: local,
            coverURLs: files, recent: input.recent, addingProgress: additions, addingCovers: addingCovers, appVersion: input.appVersion)
        try Task.checkCancellation()
        guard await collectProgress(for: input.ids) == local, history.entries == before, history.storageError == nil,
              try covers.backupFiles(for: input.ids, adding: addingCovers) == files else { throw Backup.Failure.changedDuringCheck }
        try Task.checkCancellation()
    }

    private struct ExportInput {
        let books: [CommunityMacBackup.Book]
        let ids: Set<CommunityMacBackup.Work>
        let categories: [CommunityMacBackup.Category]
        let recent: [CommunityMacBackup.Recent]
        let appVersion = Bundle.main.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String

        init(state: CommunityLibrary.MacBackupState, history: [CommunityHistoryEntry]) {
            books = state.entries.map {
                .init(id: $0.id, title: $0.title, sourceName: $0.sourceName, viewer: Int($0.viewer.rawValue))
            }
            let ids = Set(books.map(\.id))
            self.ids = ids
            categories = state.categories.categories.map {
                .init(id: $0.id, name: $0.name, members: Array($0.members.intersection(ids)))
            }
            recent = history.compactMap { entry in
                guard ids.contains(entry.manga.id) else { return nil }
                return .init(work: entry.manga.id, chapterKey: entry.chapterKey, title: entry.chapterTitle, date: entry.lastReadAt)
            }
        }
    }

    @concurrent private static func collectProgress(for ids: Set<CommunityMacBackup.Work>) async -> [CommunityMacBackup.Progress] {
        CommunityChapterProgress.macBackupProgress(for: ids)
    }
}
