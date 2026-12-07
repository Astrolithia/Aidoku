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
    struct ActiveDownload {
        let id: CommunityHistoryEntry.ID
        let mangaTitle: String
        let chapterTitle: String
        var savedPages = 0
        var totalPages: Int?
    }

    @Published private(set) var entries: [CommunityChapterDownload] = []
    @Published private(set) var active: ActiveDownload?
    @Published private(set) var errorMessage: String?
    @Published private(set) var storageError: String?

    init() {
        do {
            entries = try Self.readEntries()
        } catch {
            storageError = "读取下载列表失败：\(error.localizedDescription)"
        }
    }

    func download(
        from source: AidokuRunner.Source,
        manga: AidokuRunner.Manga,
        chapter: AidokuRunner.Chapter
    ) async {
        guard active == nil, !chapter.locked, storageError == nil else { return }
        let entry = CommunityLibraryEntry(source: source, manga: manga)
        let id = CommunityHistoryEntry.ID(manga: entry.id, chapterKey: chapter.key)
        guard !entries.contains(where: { $0.id == id }) else { return }

        errorMessage = nil
        active = ActiveDownload(id: id, mangaTitle: manga.title, chapterTitle: chapter.communityDisplayTitle)
        defer { active = nil }

        do {
            let pages = try await source.getPageList(manga: manga, chapter: chapter)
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
                let content = try await CommunityPageLoader.load(page, source: source)
                try Task.checkCancellation()
                kinds.append(try Self.write(content, to: staging, at: index))
                active?.savedPages = kinds.count
            }

            let completed = CommunityChapterDownload(
                folderID: folderID,
                manga: entry,
                chapter: chapter,
                pageKinds: kinds,
                downloadedAt: Date()
            )
            let manifest = staging.appendingPathComponent("chapter.json")
            try JSONEncoder().encode(completed).write(to: manifest, options: .atomic)
            try manager.moveItem(at: staging, to: folder)
            entries.insert(completed, at: 0)
        } catch is CancellationError {
            return
        } catch {
            errorMessage = "下载「\(manga.title) · \(chapter.communityDisplayTitle)」失败：\(error.localizedDescription)"
        }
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
