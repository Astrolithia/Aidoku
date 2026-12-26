import AidokuMacRunner
import Combine
import Foundation
#if os(iOS)
import UIKit
#endif

struct CommunityChapterDownload: Codable, Identifiable {
    nonisolated enum PageKind: String, Codable, Sendable {
        case png
        case txt

        nonisolated func file(in folder: URL, at index: Int) -> URL {
            folder.appendingPathComponent("\(index).\(rawValue)")
        }

        nonisolated func read(from file: URL) throws -> CommunityReaderPage {
            switch self {
            case .png:
                guard let image = ReaderPlatformImage(imageData: try Data(contentsOf: file)) else {
                    throw CocoaError(.fileReadCorruptFile)
                }
                return .image(image)
            case .txt:
                return .text(try String(contentsOf: file, encoding: .utf8))
            }
        }
    }

    let folderID: UUID
    let manga: CommunityLibraryEntry
    let chapter: AidokuMacRunner.Chapter
    let pageKinds: [PageKind]
    let downloadedAt: Date

    var id: CommunityHistoryEntry.ID { .init(manga: manga.id, chapterKey: chapter.key) }

    var isRead: Bool {
        CommunityChapterProgress(sourceID: manga.sourceID, mangaKey: manga.mangaKey, chapterKey: chapter.key).isCompleted
    }

    nonisolated func pageFiles(in folder: URL) -> [URL] {
        pageKinds.enumerated().map { $0.element.file(in: folder, at: $0.offset) }
    }
}

@MainActor
final class CommunityDownloads: ObservableObject {
    struct Chapters: Identifiable {
        let entry: CommunityLibraryEntry
        let chapters: [AidokuMacRunner.Chapter]
        var id: CommunityLibraryEntry.ID { entry.id }
    }

    struct CleanupReport {
        var removed = 0
        var skipped = 0
        var failed = 0
        var firstFailure: String?
        var retainedUnread = 0
        var retainedRead = 0

        var message: String {
            var result = "已删除 \(removed.formatted()) 话的离线副本。"
            if skipped > 0 { result += " 跳过 \(skipped.formatted()) 话（未读、正在使用或副本已变更）。" }
            if failed > 0 { result += " \(failed.formatted()) 话删除失败。" }
            result += " 仍保留 \(retainedUnread.formatted()) 话未读和 \(retainedRead.formatted()) 话已读副本。"
            return result
        }
    }

    struct QueueItem: Identifiable {
        let id: CommunityHistoryEntry.ID
        let mangaTitle: String
        let chapterTitle: String
        let cover: String?
    }

    struct ActiveDownload {
        let item: QueueItem
        var savedPages = 0
        var totalPages: Int?
        var isCancelling = false
    }

    struct FailedDownload: Codable, Identifiable {
        fileprivate let job: Job
        let reason: String

        var item: QueueItem { job.item }
        var id: CommunityHistoryEntry.ID { item.id }
    }

    fileprivate struct Job: Codable {
        let folderID: UUID
        let entry: CommunityLibraryEntry
        let chapter: AidokuMacRunner.Chapter

        var id: CommunityHistoryEntry.ID { .init(manga: entry.id, chapterKey: chapter.key) }
        var item: QueueItem {
            QueueItem(id: id, mangaTitle: entry.title, chapterTitle: chapter.communityDisplayTitle, cover: entry.cover)
        }
    }

    private struct QueueState: Codable {
        var jobs: [Job] = []
        var failures: [FailedDownload] = []
    }

    @Published private(set) var entries: [CommunityChapterDownload] = []
    @Published private(set) var active: ActiveDownload?
    @Published private(set) var storageError: String?
    @Published private(set) var queueError: String?
    @Published private(set) var isPaused = false
    @Published private(set) var isCleaningReadDownloads = false
    @Published private var openReaderCopies: [UUID: UUID] = [:]
    @Published private var queue = QueueState()
    private var activeTask: Task<Void, Never>?
    private(set) var pauseReason: String?
    private var queueLoadFailed = false
    private var hasUnsavedQueue = false

    var canSchedule: Bool { storageError == nil && !queueLoadFailed }
    var showsResume: Bool { isPaused && (!queue.jobs.isEmpty || hasUnsavedQueue) }
    var pending: [QueueItem] {
        queue.jobs.filter { $0.id != active?.item.id }.map(\.item)
    }
    var failures: [FailedDownload] { queue.failures }
    var scheduledIDs: Set<CommunityHistoryEntry.ID> {
        var ids = Set(queue.jobs.map(\.id))
        if let active { ids.insert(active.item.id) }
        return ids
    }

    init() {
        do {
            entries = try Self.readEntries()
        } catch {
            storageError = "读取下载列表失败：\(error.localizedDescription)"
        }
        restoreQueue()
    }

    func completed(for work: CommunityLibraryEntry.ID) -> [CommunityChapterDownload] {
        entries.filter { $0.manga.id == work && !$0.chapter.key.isEmpty && !$0.chapter.locked }
    }

    func completed(for work: CommunityLibraryEntry.ID, chapterKey: String) -> CommunityChapterDownload? {
        guard !chapterKey.isEmpty else { return nil }
        return entries.first { $0.manga.id == work && $0.chapter.key == chapterKey && !$0.chapter.locked }
    }

    func enqueue(
        from source: AidokuMacRunner.Source,
        manga: AidokuMacRunner.Manga,
        chapters: [AidokuMacRunner.Chapter]
    ) {
        let entry = CommunityLibraryEntry(source: source, manga: manga)
        _ = enqueue([Chapters(entry: entry, chapters: chapters)])
    }

    /// Persist all selected works together; nil means the queue could not be saved or opened.
    func enqueue(_ batches: [Chapters]) -> Int? {
        guard canSchedule else { return nil }
        var known = scheduledIDs
        known.formUnion(entries.map(\.id))
        let added = batches.flatMap { batch in
            batch.chapters.compactMap { chapter -> Job? in
                let id = CommunityHistoryEntry.ID(manga: batch.entry.id, chapterKey: chapter.key)
                guard !chapter.locked, !chapter.key.isEmpty, known.insert(id).inserted else { return nil }
                return Job(folderID: UUID(), entry: batch.entry, chapter: chapter)
            }
        }
        return appendJobs(added) ? added.count : nil
    }

    func cancel(_ id: CommunityHistoryEntry.ID) {
        guard canSchedule, let job = queue.jobs.first(where: { $0.id == id }) else { return }
        var updated = queue
        updated.jobs.removeAll { $0.id == id }
        guard saveQueue(updated) else { return }
        if updated.jobs.isEmpty { isPaused = false; pauseReason = nil }

        if active?.item.id == id {
            active?.isCancelling = true
            activeTask?.cancel()
        } else {
            // A restored waiting item may have partial files from its prior run.
            if let partial = try? Self.stagingFolder(for: job.folderID) {
                try? FileManager.default.removeItem(at: partial)
            }
        }
    }

    func retry(_ id: CommunityHistoryEntry.ID) {
        guard canSchedule, !scheduledIDs.contains(id),
              !entries.contains(where: { $0.id == id }),
              let failure = failures.first(where: { $0.id == id }) else { return }
        appendJobs([failure.job])
    }

    func resume() {
        guard canSchedule, isPaused else { return }
        if hasUnsavedQueue, !saveQueue(queue) { return }
        pauseReason = nil
        isPaused = false
        startNextIfIdle()
    }

    func trackReader(_ id: UUID, folderID: UUID?) {
        if openReaderCopies[id] != folderID { openReaderCopies[id] = folderID }
    }

    func cleanableReadDownloads(in folderIDs: Set<UUID>? = nil) -> [CommunityChapterDownload] {
        let reading = Set(openReaderCopies.values)
        let scheduled = scheduledIDs
        return entries.filter { entry in
            (folderIDs?.contains(entry.folderID) ?? true) && !reading.contains(entry.folderID)
                && !scheduled.contains(entry.id) && !entry.chapter.key.isEmpty && entry.isRead
        }
    }

    func deleteReadDownloads(_ approved: [UUID]) async -> CleanupReport? {
        guard !isCleaningReadDownloads else { return nil }
        isCleaningReadDownloads = true
        defer { isCleaningReadDownloads = false }
        var report = CleanupReport()
        var processed: Set<UUID> = []
        // Validate and remove each chapter without suspension. Only yield between copies, so a chapter
        // marked unread or opened in another window since confirmation is protected at removal time.
        for id in approved where processed.insert(id).inserted {
            if Task.isCancelled { break }
            let copy = entries.first(where: { $0.folderID == id })
            if let copy, copy.isRead, !copy.chapter.key.isEmpty, !openReaderCopies.values.contains(id), !scheduledIDs.contains(copy.id) {
                do {
                    let removed = try removeCopy(copy)
                    entries.removeAll { $0.folderID == id }
                    if removed { report.removed += 1 } else { report.skipped += 1 }
                } catch {
                    report.failed += 1
                    if report.firstFailure == nil {
                        report.firstFailure = "\(copy.manga.title) · \(copy.chapter.communityDisplayTitle)：\(error.localizedDescription)"
                    }
                }
            } else {
                report.skipped += 1
            }
            await Task.yield()
        }
        report.retainedUnread = entries.filter { !$0.isRead }.count
        report.retainedRead = entries.count - report.retainedUnread
        return report
    }

    func readableCopy(folderID: UUID) throws -> CommunityChapterDownload {
        guard !isCleaningReadDownloads else { throw RemovalError.cleaning }
        guard let copy = entries.first(where: { $0.folderID == folderID }), !copy.chapter.locked, !copy.chapter.key.isEmpty,
              CommunityOfflineChapters.containsEveryPage(copy.pageFiles(in: try Self.folder(for: folderID))) else {
            throw CopyReadError.incomplete
        }
        return copy
    }

    private enum CopyReadError: LocalizedError {
        case incomplete
        var errorDescription: String? { "离线副本缺页或已损坏。请在下载页移除此话的副本后重新下载，阅读进度会保留。" }
    }

    func deleteDownload(folderID: UUID) throws {
        guard !isCleaningReadDownloads else { throw RemovalError.cleaning }
        guard let copy = entries.first(where: { $0.folderID == folderID }) else { return }
        guard !openReaderCopies.values.contains(folderID), !scheduledIDs.contains(copy.id) else { throw RemovalError.inUse }
        _ = try removeCopy(copy)
        entries.removeAll { $0.folderID == folderID }
    }

    private func removeCopy(_ copy: CommunityChapterDownload) throws -> Bool {
        let folder = try Self.folder(for: copy.folderID)
        let attributes: URLResourceValues
        do {
            attributes = try folder.resourceValues(forKeys: [.isDirectoryKey, .isSymbolicLinkKey])
        } catch let error as CocoaError where error.code == .fileNoSuchFile || error.code == .fileReadNoSuchFile {
            return false
        }
        let parent = try folder.deletingLastPathComponent().resourceValues(forKeys: [.isSymbolicLinkKey])
        guard parent.isSymbolicLink == false, attributes.isDirectory == true, attributes.isSymbolicLink == false else { throw RemovalError.changedCopy }
        let manifest = folder.appendingPathComponent("chapter.json")
        let manifestInfo = try? manifest.resourceValues(forKeys: [.isRegularFileKey, .isSymbolicLinkKey, .fileSizeKey])
        guard manifestInfo?.isRegularFile == true, manifestInfo?.isSymbolicLink == false,
              let bytes = manifestInfo?.fileSize, (1...4 * 1024 * 1024).contains(bytes),
              let data = try? Data(contentsOf: manifest),
              let saved = try? JSONDecoder().decode(CommunityChapterDownload.self, from: data),
              saved.folderID == copy.folderID, saved.id == copy.id else { throw RemovalError.changedCopy }
        try FileManager.default.removeItem(at: folder)
        return true
    }

    private enum RemovalError: LocalizedError {
        case cleaning, inUse, changedCopy

        var errorDescription: String? {
            switch self {
            case .cleaning: "正在清理已读下载，请稍后再试。"
            case .inUse: "此离线副本正在使用，请先关闭阅读或等待队列完成。"
            case .changedCopy: "无法确认这份离线副本，未删除。"
            }
        }
    }

    private func restoreQueue() {
        do {
            let location = try Self.queueFile()
            let data: Data
            do {
                data = try Data(contentsOf: location)
            } catch let error as CocoaError where error.code == .fileReadNoSuchFile || error.code == .fileNoSuchFile {
                return
            }
            var restored = try JSONDecoder().decode(QueueState.self, from: data)

            // If the app quit just after the completed folder was published, the
            // chapter may still be in the queue file. Never download it again.
            var known = Set(entries.map(\.id))
            let jobCount = restored.jobs.count
            let failureCount = restored.failures.count
            restored.jobs = restored.jobs.filter { known.insert($0.id).inserted }
            restored.failures = restored.failures.filter { known.insert($0.id).inserted }
            queue = restored
            isPaused = !restored.jobs.isEmpty
            if restored.jobs.count != jobCount || restored.failures.count != failureCount {
                if !saveQueue(restored) {
                    hasUnsavedQueue = true
                    isPaused = true
                }
            }
        } catch {
            queueLoadFailed = true
            queueError = "读取下载队列失败：\(error.localizedDescription)"
        }
    }

    @discardableResult
    private func saveQueue(_ updated: QueueState) -> Bool {
        do {
            let file = try Self.queueFile()
            try FileManager.default.createDirectory(at: file.deletingLastPathComponent(), withIntermediateDirectories: true)
            try JSONEncoder().encode(updated).write(to: file, options: .atomic)
            queue = updated
            hasUnsavedQueue = false
            queueError = nil
            return true
        } catch {
            queueError = "保存下载队列失败：\(error.localizedDescription)"
            return false
        }
    }

    @discardableResult
    private func appendJobs(_ added: [Job]) -> Bool {
        guard !added.isEmpty else { return true }
        let addedIDs = Set(added.map(\.id))
        var updated = queue
        updated.failures.removeAll { addedIDs.contains($0.id) }
        updated.jobs.append(contentsOf: added)
        guard saveQueue(updated) else { return false }
        startNextIfIdle()
        return true
    }

    private func startNextIfIdle() {
        guard activeTask == nil, !isPaused, canSchedule, let job = queue.jobs.first else { return }
        // Keep the active job at the head of the on-disk queue until it finishes.
        active = ActiveDownload(item: job.item)
        activeTask = Task { [weak self] in await self?.run(job) }
    }

    private func run(_ job: Job) async {
#if os(iOS)
        var backgroundTaskID: UIBackgroundTaskIdentifier = .invalid
        backgroundTaskID = UIApplication.shared.beginBackgroundTask(withName: "AidokuMobile.DownloadChapter") {
            if backgroundTaskID != .invalid {
                UIApplication.shared.endBackgroundTask(backgroundTaskID)
                backgroundTaskID = .invalid
            }
        }
#endif
        defer {
#if os(iOS)
            if backgroundTaskID != .invalid {
                UIApplication.shared.endBackgroundTask(backgroundTaskID)
                backgroundTaskID = .invalid
            }
#endif
            active = nil
            activeTask = nil
            startNextIfIdle()
        }
        var failure: FailedDownload?
        do {
            try Task.checkCancellation()
            try await download(job)
        } catch {
            if !Task.isCancelled {
                if let reason = CommunityOfflineChapters.pauseReason(for: error) {
                    // The active job is still persisted at the head; do not drain the queue.
                    pauseReason = reason
                    isPaused = true
                    return
                }
                let message: String
                if let network = error as? URLError {
                    message = "网络请求失败：\(network.localizedDescription) 请检查网络或图源后重试。"
                } else {
                    message = error.localizedDescription
                }
                failure = FailedDownload(job: job, reason: message)
            }
        }
        // A cancelled job has already been removed and saved by cancel(_:).
        guard queue.jobs.contains(where: { $0.folderID == job.folderID }) else { return }
        var updated = queue
        updated.jobs.removeAll { $0.folderID == job.folderID }
        if let failure { updated.failures.append(failure) }
        if !saveQueue(updated) {
            queue = updated
            hasUnsavedQueue = true
            isPaused = true
        }
    }

    private func download(_ job: Job) async throws {
        let folder = try Self.folder(for: job.folderID)
        let staging = try Self.stagingFolder(for: job.folderID)
        let manager = FileManager.default
        // This first version restores the job, not the partially downloaded pages.
        if manager.fileExists(atPath: staging.path) { try manager.removeItem(at: staging) }
        try manager.createDirectory(at: staging, withIntermediateDirectories: true)
        defer { try? manager.removeItem(at: staging) }

        guard CommunitySourceLoader.isInstalled(job.entry.sourceID) else { throw DownloadError.missingSource }
        let source = try await CommunitySourceLoader.openInstalled(job.entry.sourceID).source
        try Task.checkCancellation()
        let pages = try await source.getPageList(manga: job.entry.manga, chapter: job.chapter)
        try Task.checkCancellation()
        guard !pages.isEmpty else { throw DownloadError.noPages }
        active?.totalPages = pages.count

        var kinds: [CommunityChapterDownload.PageKind] = []
        for (index, page) in pages.enumerated() {
            try Task.checkCancellation()
            let content = try await CommunityPageLoader.load(page, source: source)
            try Task.checkCancellation()
            kinds.append(try Self.write(content, to: staging, at: index))
            active?.savedPages = kinds.count
        }

        let completed = CommunityChapterDownload(
            folderID: job.folderID,
            manga: job.entry,
            chapter: job.chapter,
            pageKinds: kinds,
            downloadedAt: Date()
        )
        guard CommunityOfflineChapters.containsEveryPage(completed.pageFiles(in: staging)) else {
            throw CopyReadError.incomplete
        }
        let manifest = staging.appendingPathComponent("chapter.json")
        try JSONEncoder().encode(completed).write(to: manifest, options: .atomic)
        try Task.checkCancellation()
        try manager.moveItem(at: staging, to: folder)
        entries.insert(completed, at: 0)
    }

    private enum DownloadError: LocalizedError {
        case noPages
        case invalidImage
        case missingSource

        var errorDescription: String? {
            switch self {
            case .noPages: "图源没有返回页面。"
            case .invalidImage: "无法将页面保存为图片。"
            case .missingSource: "图源未安装，请安装后重试。"
            }
        }
    }

    private static func write(
        _ page: CommunityReaderPage,
        to folder: URL,
        at index: Int
    ) throws -> CommunityChapterDownload.PageKind {
        switch page {
        case .image(let image):
            return try autoreleasepool {
                guard let data = image.pngEncodedData(), !data.isEmpty else {
                    throw DownloadError.invalidImage
                }
                let kind = CommunityChapterDownload.PageKind.png
                try data.write(to: kind.file(in: folder, at: index))
                return kind
            }
        case .text(let text):
            let kind = CommunityChapterDownload.PageKind.txt
            try Data(text.utf8).write(to: kind.file(in: folder, at: index))
            return kind
        }
    }

    static func folder(for id: UUID) throws -> URL {
        try root().appendingPathComponent(id.uuidString, isDirectory: true)
    }

    private static func queueFile() throws -> URL {
        try root().appendingPathComponent("queue-v1.json")
    }

    private static func stagingFolder(for id: UUID) throws -> URL {
        try root().appendingPathComponent(".partial-\(id.uuidString)", isDirectory: true)
    }

    private static func root() throws -> URL {
        try CommunityMacStorage.root()
        .appendingPathComponent("CommunityDownloads", isDirectory: true)
    }

    private static func readEntries() throws -> [CommunityChapterDownload] {
        let folder = try root()
        let manager = FileManager.default
        guard manager.fileExists(atPath: folder.path) else { return [] }
        let directories = try manager.contentsOfDirectory(at: folder, includingPropertiesForKeys: nil,
                                                          options: [.skipsHiddenFiles])
        let decoder = JSONDecoder()
        let installed = directories.compactMap { directory -> CommunityChapterDownload? in
            guard let id = UUID(uuidString: directory.lastPathComponent),
                  let data = try? Data(contentsOf: directory.appendingPathComponent("chapter.json")),
                  let entry = try? decoder.decode(CommunityChapterDownload.self, from: data),
                  id == entry.folderID, CommunityOfflineChapters.containsEveryPage(entry.pageFiles(in: directory)) else { return nil }
            return entry
        }
        var ids: Set<CommunityHistoryEntry.ID> = []
        return installed.sorted { $0.downloadedAt > $1.downloadedAt }.filter { ids.insert($0.id).inserted }
    }
}
