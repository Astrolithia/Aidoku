import Foundation

/// Writes upstream Aidoku fields. Optional Mac-only data lives under one namespaced extension.
nonisolated enum CommunityBackupExport {
    enum ExportError: LocalizedError {
        case emptyLibrary
        case invalidWork
        case tooLarge

        var errorDescription: String? {
            switch self {
            case .emptyLibrary: "书库目前没有可导出的作品。"
            case .invalidWork: "书库中有作品缺少必要资料，无法生成完整的书库备份。"
            case .tooLarge: "书库备份超过 64 MB，无法导出为可重新导入的文件。"
            }
        }
    }

    struct ReadingProgress: Encodable, Sendable {
        enum Kind: Sendable {
            case completed
            case resume(pageNumber: Int, totalPages: Int)
        }

        let chapter: CommunityBackupReconciliation.ChapterID
        let dateRead: Date
        let kind: Kind

        private enum Key: String, CodingKey { case sourceId, mangaId, chapterId, dateRead, completed, progress, total }

        func encode(to encoder: any Encoder) throws {
            var row = encoder.container(keyedBy: Key.self)
            try row.encode(chapter.work.sourceID, forKey: .sourceId)
            try row.encode(chapter.work.mangaKey, forKey: .mangaId)
            try row.encode(chapter.chapterKey, forKey: .chapterId)
            try row.encode(dateRead, forKey: .dateRead)
            switch kind {
            case .completed:
                try row.encode(true, forKey: .completed)
            case .resume(let pageNumber, let totalPages):
                try row.encode(false, forKey: .completed)
                try row.encode(pageNumber, forKey: .progress)
                try row.encode(totalPages, forKey: .total)
            }
        }
    }

    struct Category: Encodable, Sendable {
        let title: String
        let sort: Int
        let group = false
    }

    static func encode(
        books: [CommunityBackupLibraryMerge.Book], date: Date, version: String?, progress: [ReadingProgress] = [],
        categories: [Category] = [], membership: [CommunityBackupReconciliation.WorkID: [String]] = [:],
        macExtension: CommunityMacBackup.AIBExtension? = nil
    ) throws -> Data {
        guard !books.isEmpty || !categories.isEmpty else { throw ExportError.emptyLibrary }
        var seen = Set<CommunityBackupReconciliation.WorkID>()
        var library: [LibraryWork] = []
        var manga: [WorkDetails] = []
        for book in books where seen.insert(book.id).inserted {
            guard !book.title.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else {
                throw ExportError.invalidWork
            }
            library.append(.init(dateAdded: date, mangaId: book.id.mangaKey, sourceId: book.id.sourceID,
                                 categories: membership[book.id]))
            manga.append(.init(
                id: book.id.mangaKey, sourceId: book.id.sourceID, title: book.title,
                cover: book.cover?.absoluteString, url: book.url?.absoluteString, viewer: book.viewer.rawValue
            ))
        }

        var seenChapters = Set<CommunityBackupReconciliation.ChapterID>()
        let history = progress.filter { seen.contains($0.chapter.work) && seenChapters.insert($0.chapter).inserted }
        let backup = Backup(
            library: library, manga: manga, history: history.isEmpty ? nil : history,
            sources: Set(library.map(\.sourceId)).sorted(), date: date, version: version,
            name: history.isEmpty ? "AidokuMac 书库" : "AidokuMac 书库与进度",
            categories: categories.isEmpty && macExtension == nil ? nil : categories, aidokuMac: macExtension
        )
        let encoder = PropertyListEncoder()
        encoder.outputFormat = .binary
        let data = try encoder.encode(backup)
        guard data.count <= CommunityBackupPreview.maximumFileSize else { throw ExportError.tooLarge }
        return data
    }

    private struct Backup: Encodable {
        let library: [LibraryWork]
        let manga: [WorkDetails]
        let history: [ReadingProgress]?
        let sources: [String]
        let date: Date
        let version: String?
        let name: String
        let automatic = false
        let categories: [Category]?
        let aidokuMac: CommunityMacBackup.AIBExtension?
    }

    private struct LibraryWork: Encodable {
        // Mac library entries don't store these timestamps; don't imply a work was opened or updated.
        let lastOpened = Date.distantPast
        let lastUpdated = Date.distantPast
        let dateAdded: Date
        let mangaId: String
        let sourceId: String
        let categories: [String]?
    }

    private struct WorkDetails: Encodable {
        let id: String
        let sourceId: String
        let title: String
        let cover: String?
        let url: String?
        let viewer: Int
        let status = 0
        // Current Aidoku reads the rating from nsfw + 1. Zero is unknown, not safe.
        let nsfw = -1
    }
}
