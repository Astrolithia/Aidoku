import Foundation

/// Writes the library-only subset of the upstream Aidoku backup schema.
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

    static func encode(books: [CommunityBackupLibraryMerge.Book], date: Date, version: String?) throws -> Data {
        guard !books.isEmpty else { throw ExportError.emptyLibrary }
        var seen = Set<CommunityBackupReconciliation.WorkID>()
        var library: [LibraryWork] = []
        var manga: [WorkDetails] = []
        for book in books where seen.insert(book.id).inserted {
            guard !book.title.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else {
                throw ExportError.invalidWork
            }
            library.append(.init(dateAdded: date, mangaId: book.id.mangaKey, sourceId: book.id.sourceID))
            manga.append(.init(
                id: book.id.mangaKey, sourceId: book.id.sourceID, title: book.title,
                cover: book.cover?.absoluteString, url: book.url?.absoluteString, viewer: book.viewer.rawValue
            ))
        }

        let backup = Backup(
            library: library, manga: manga, sources: Set(library.map(\.sourceId)).sorted(), date: date, version: version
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
        let sources: [String]
        let date: Date
        let version: String?
        let name = "AidokuMac 书库"
        let automatic = false
    }

    private struct LibraryWork: Encodable {
        // Mac library entries don't store these timestamps; don't imply a work was opened or updated.
        let lastOpened = Date.distantPast
        let lastUpdated = Date.distantPast
        let dateAdded: Date
        let mangaId: String
        let sourceId: String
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
