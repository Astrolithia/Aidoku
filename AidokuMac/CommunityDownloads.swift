import AidokuRunner
import AppKit
import Combine
import Foundation

struct CommunityChapterDownload: Codable, Identifiable {
    enum PageKind: String, Codable {
        case png
        case txt

        func file(in folder: URL, at index: Int) -> URL {
            folder.appendingPathComponent("\(index).\(rawValue)")
        }

        func read(from file: URL) throws -> CommunityReaderPage {
            switch self {
            case .png:
                guard let image = NSImage(data: try Data(contentsOf: file)) else {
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
    let chapter: AidokuRunner.Chapter
    let pageKinds: [PageKind]
    let downloadedAt: Date

    var id: CommunityHistoryEntry.ID { .init(manga: manga.id, chapterKey: chapter.key) }
}

@MainActor
final class CommunityDownloads: ObservableObject {
    struct QueueItem: Identifiable {
        let id: CommunityHistoryEntry.ID
        let mangaTitle: String
        let chapterTitle: String
    }

    struct ActiveDownload {
        let item: QueueItem
        var savedPages = 0
        var totalPages: Int?
        var isCancelling = false
    }

    struct FailedDownload: Identifiable {
        fileprivate let job: Job
        let reason: String

        var item: QueueItem { job.item }
        var id: CommunityHistoryEntry.ID { item.id }
    }

    fileprivate struct Job {
        let source: AidokuRunner.Source
        let manga: AidokuRunner.Manga
        let chapter: AidokuRunner.Chapter
        let entry: CommunityLibraryEntry
        let item: QueueItem
    }

    @Published private(set) var entries: [CommunityChapterDownload] = []
    @Published private(set) var active: ActiveDownload?
    @Published private var jobs: [Job] = []
    @Published private(set) var failures: [FailedDownload] = []
    @Published private(set) var storageError: String?
    private var activeTask: Task<Void, Never>?

    var pending: [QueueItem] { jobs.map(\.item) }
    var scheduledIDs: Set<CommunityHistoryEntry.ID> {
        var ids = Set(jobs.map { $0.item.id })
        if let active { ids.insert(active.item.id) }
        return ids
    }

    init() {
        do {
            entries = try Self.readEntries()
        } catch {
            storageError = "读取下载列表失败：\(error.localizedDescription)"
        }
    }

    func enqueue(
        from source: AidokuRunner.Source,
        manga: AidokuRunner.Manga,
        chapters: [AidokuRunner.Chapter]
    ) {
        guard storageError == nil else { return }
        let entry = CommunityLibraryEntry(source: source, manga: manga)
        var known = scheduledIDs
        known.formUnion(entries.map(\.id))
        let added = chapters.compactMap { chapter -> Job? in
            let id = CommunityHistoryEntry.ID(manga: entry.id, chapterKey: chapter.key)
            guard !chapter.locked, known.insert(id).inserted else { return nil }
            let item = QueueItem(id: id, mangaTitle: manga.title, chapterTitle: chapter.communityDisplayTitle)
            return Job(source: source, manga: manga, chapter: chapter, entry: entry, item: item)
        }
        appendJobs(added)
    }

    func cancel(_ id: CommunityHistoryEntry.ID) {
        if active?.item.id == id {
            guard let activeTask, active?.isCancelling == false else { return }
            active?.isCancelling = true
            activeTask.cancel()
        } else {
            jobs.removeAll { $0.item.id == id }
        }
    }

    func retry(_ id: CommunityHistoryEntry.ID) {
        guard storageError == nil, !scheduledIDs.contains(id),
              !entries.contains(where: { $0.id == id }),
              let failure = failures.first(where: { $0.id == id }) else { return }
        appendJobs([failure.job])
    }

    func deleteDownload(folderID: UUID) throws {
        // Match the exact saved copy: an old confirmation must not delete a re-download.
        guard entries.contains(where: { $0.folderID == folderID }) else { return }
        let folder = try Self.folder(for: folderID)
        do {
            try FileManager.default.removeItem(at: folder)
        } catch let error as CocoaError where error.code == .fileNoSuchFile {
            // The files are already gone; discard the stale listing.
        }
        entries.removeAll { $0.folderID == folderID }
    }

    private func appendJobs(_ added: [Job]) {
        guard !added.isEmpty else { return }
        let addedIDs = Set(added.map { $0.item.id })
        failures.removeAll { addedIDs.contains($0.id) }
        jobs.append(contentsOf: added)
        startNextIfIdle()
    }

    private func startNextIfIdle() {
        guard activeTask == nil, !jobs.isEmpty else { return }
        let job = jobs.removeFirst()
        active = ActiveDownload(item: job.item)
        activeTask = Task { [weak self] in await self?.run(job) }
    }

    private func run(_ job: Job) async {
        defer {
            active = nil
            activeTask = nil
            startNextIfIdle()
        }
        do {
            try Task.checkCancellation()
            try await download(job)
        } catch {
            if !Task.isCancelled {
                failures.append(FailedDownload(job: job, reason: error.localizedDescription))
            }
        }
    }

    private func download(_ job: Job) async throws {
        let pages = try await job.source.getPageList(manga: job.manga, chapter: job.chapter)
        try Task.checkCancellation()
        guard !pages.isEmpty else { throw DownloadError.noPages }
        active?.totalPages = pages.count

        let folderID = UUID()
        let folder = try Self.folder(for: folderID)
        let staging = folder.deletingLastPathComponent()
            .appendingPathComponent(".partial-\(folderID.uuidString)", isDirectory: true)
        let manager = FileManager.default
        try manager.createDirectory(at: staging, withIntermediateDirectories: true)
        defer { try? manager.removeItem(at: staging) }

        var kinds: [CommunityChapterDownload.PageKind] = []
        for (index, page) in pages.enumerated() {
            try Task.checkCancellation()
            let content = try await CommunityPageLoader.load(page, source: job.source)
            try Task.checkCancellation()
            kinds.append(try Self.write(content, to: staging, at: index))
            active?.savedPages = kinds.count
        }

        let completed = CommunityChapterDownload(
            folderID: folderID,
            manga: job.entry,
            chapter: job.chapter,
            pageKinds: kinds,
            downloadedAt: Date()
        )
        let manifest = staging.appendingPathComponent("chapter.json")
        try JSONEncoder().encode(completed).write(to: manifest, options: .atomic)
        try Task.checkCancellation()
        try manager.moveItem(at: staging, to: folder)
        entries.insert(completed, at: 0)
    }

    private enum DownloadError: LocalizedError {
        case noPages
        case invalidImage

        var errorDescription: String? {
            switch self {
            case .noPages: "图源没有返回页面。"
            case .invalidImage: "无法将页面保存为图片。"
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
                guard let cgImage = image.cgImage(forProposedRect: nil, context: nil, hints: nil),
                      let data = NSBitmapImageRep(cgImage: cgImage).representation(using: .png, properties: [:]) else {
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

    private static func root() throws -> URL {
        try FileManager.default.url(
            for: .applicationSupportDirectory,
            in: .userDomainMask,
            appropriateFor: nil,
            create: true
        )
        .appendingPathComponent("AidokuMac", isDirectory: true)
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
                  id == entry.folderID, !entry.pageKinds.isEmpty else { return nil }
            return entry
        }
        var ids: Set<CommunityHistoryEntry.ID> = []
        return installed.sorted { $0.downloadedAt > $1.downloadedAt }.filter { ids.insert($0.id).inserted }
    }
}
