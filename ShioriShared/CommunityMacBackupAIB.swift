import Foundation

nonisolated extension CommunityMacBackup {
    /// Everything here is optional to an upstream reader. Standard identities and chapter marks
    /// remain in library/manga/history/categories; this section cannot introduce other works.
    struct AIBExtension: Codable, Sendable {
        struct SourceName: Codable, Sendable { let sourceId: String; let name: String }
        struct CategoryID: Codable, Sendable { let title: String; let id: UUID }

        let format: String
        let version: Int
        enum ViewerEncoding: String, Codable, Sendable { case aidoku }
        let viewerEncoding: ViewerEncoding?
        let sourceNames: [SourceName]
        let categoryIDs: [CategoryID]
        let positions: [Progress]
        let covers: [Cover]
        let recent: [Recent]?
        var sourcePreferences: SourcePreferences? = nil
    }

    private struct AIB: Decodable {
        struct Library: Decodable {
            let sourceId: String
            let mangaId: String
            let lastOpened: Date
            let lastUpdated: Date
            let dateAdded: Date
            let categories: [String]?
            var work: Work { .init(sourceID: sourceId, mangaKey: mangaId) }
        }

        struct Manga: Decodable {
            let sourceId: String
            let id: String
            let title: String
            let viewer: Int
            let status: Int
            let nsfw: Int
            var work: Work { .init(sourceID: sourceId, mangaKey: id) }
        }

        struct Category: Decodable {
            let title: String
            let sort: Int?
        }

        struct History: Decodable {
            let sourceId: String
            let mangaId: String
            let chapterId: String
            let dateRead: Date
            let completed: Bool
            let progress: Int?
            let total: Int?
            var work: Work { .init(sourceID: sourceId, mangaKey: mangaId) }
        }

        let date: Date
        let library: [Library]
        let manga: [Manga]
        let categories: [Category]
        let history: [History]?
        let aidokuMac: AIBExtension
    }

    private struct Probe: Decodable {
        let hasExtension: Bool
        let version: Int?
        private enum Key: String, CodingKey { case aidokuMac }
        private enum ExtensionKey: String, CodingKey { case format, version }
        init(from decoder: any Decoder) throws {
            let root = try decoder.container(keyedBy: Key.self)
            hasExtension = root.contains(.aidokuMac)
            if hasExtension {
                let data = try root.nestedContainer(keyedBy: ExtensionKey.self, forKey: .aidokuMac)
                guard try data.decode(String.self, forKey: .format) == CommunityMacBackup.identifier else { throw Failure.invalid }
                version = try data.decode(Int.self, forKey: .version)
            } else { version = nil }
        }
    }

    func encodeAIB(appVersion: String?) throws -> Data {
        try validate()
        var metadata: [CommunityBackupLibraryMerge.Book] = []
        var memberNames: [CommunityBackupReconciliation.WorkID: [String]] = [:]
        var sourceNames: [String: String] = [:]
        for book in books {
            guard let work = CommunityBackupReconciliation.WorkID(sourceID: book.id.sourceID, mangaKey: book.id.mangaKey) else { throw Failure.invalid }
            metadata.append(.init(id: work, title: book.title, url: nil, cover: nil, viewer: book.aidokuViewer))
            sourceNames[book.id.sourceID] = sourceNames[book.id.sourceID] ?? book.sourceName
        }
        for category in categories {
            for work in category.members {
                guard let key = CommunityBackupReconciliation.WorkID(sourceID: work.sourceID, mangaKey: work.mangaKey) else { throw Failure.invalid }
                memberNames[key, default: []].append(category.name)
            }
        }
        let portable = progress.compactMap { record -> CommunityBackupExport.ReadingProgress? in
            guard let chapter = record.chapterID else { return nil }
            if record.completed { return .init(chapter: chapter, dateRead: record.dateRead ?? .distantPast, kind: .completed) }
            guard let index = record.pageIndex, let total = record.pageCount else { return nil }
            return .init(chapter: chapter, dateRead: record.dateRead ?? .distantPast, kind: .resume(pageNumber: index + 1, totalPages: total))
        }
        let extra = AIBExtension(
            format: Self.identifier, version: Self.currentVersion, viewerEncoding: .aidoku,
            sourceNames: sourceNames.keys.sorted().map { .init(sourceId: $0, name: sourceNames[$0]!) },
            categoryIDs: categories.map { .init(title: $0.name, id: $0.id) },
            positions: progress.filter { $0.textOffset != nil || ($0.pageIndex != nil && ($0.completed || $0.pageCount == nil)) },
            covers: covers, recent: recent, sourcePreferences: sourcePreferences
        )
        return try CommunityBackupExport.encode(
            books: metadata, date: createdAt, version: appVersion, progress: portable,
            categories: categories.enumerated().map { .init(title: $0.element.name, sort: $0.offset) },
            membership: memberNames, macExtension: extra
        )
    }

    static func decodeAIB(_ data: Data) throws -> Self? {
        let decoder = PropertyListDecoder()
        guard let probe = try? decoder.decode(Probe.self, from: data) else { throw Failure.invalid }
        guard probe.hasExtension else { return nil }
        guard data.count <= CommunityBackupPreview.maximumFileSize else { throw Failure.tooLarge }
        guard probe.version == currentVersion else { throw Failure.unsupportedVersion }
        guard let root = try? decoder.decode(AIB.self, from: data) else { throw Failure.invalid }
        let extra = root.aidokuMac
        guard root.library.count <= maxBooks, root.manga.count <= maxBooks, root.categories.count <= maxCategories,
              (root.history?.count ?? 0) <= maxProgress, extra.positions.count <= maxProgress,
              extra.sourceNames.count <= maxBooks, extra.categoryIDs.count <= maxCategories else { throw Failure.tooLarge }
        var names: [String: String] = [:]
        for source in extra.sourceNames {
            guard names[source.sourceId] == nil, !source.name.isEmpty, source.name.utf8.count <= 1024 else { throw Failure.invalid }
            names[source.sourceId] = source.name
        }
        var details: [Work: AIB.Manga] = [:]
        for book in root.manga {
            guard details[book.work] == nil else { throw Failure.invalid }
            details[book.work] = book
        }
        var books: [Book] = []
        var works: Set<Work> = []
        var memberships: [String: [Work]] = [:]
        for row in root.library {
            guard works.insert(row.work).inserted, let manga = details[row.work], (row.categories?.count ?? 0) <= maxCategories else { throw Failure.invalid }
            // Unmarked Shiori extensions predate portable viewer encoding. Plain Aidoku files
            // never enter this path and are always interpreted as standard values.
            let viewer = extra.viewerEncoding == .aidoku ? Book.swapHorizontalViewer(manga.viewer) : manga.viewer
            books.append(.init(id: row.work, title: manga.title, sourceName: names[row.sourceId] ?? row.sourceId, viewer: viewer))
            for name in row.categories ?? [] { memberships[name, default: []].append(row.work) }
        }
        var categoryIDs: [String: UUID] = [:]
        for category in extra.categoryIDs {
            guard categoryIDs[category.title] == nil else { throw Failure.invalid }
            categoryIDs[category.title] = category.id
        }
        var categoryNames: Set<String> = []
        var categories: [Category] = []
        for category in root.categories {
            guard categoryNames.insert(category.title).inserted else { throw Failure.invalid }
            categories.append(.init(id: categoryIDs[category.title] ?? UUID(), name: category.title,
                                    members: memberships[category.title] ?? []))
        }
        guard Set(memberships.keys).isSubset(of: categoryNames), Set(categoryIDs.keys).isSubset(of: categoryNames) else { throw Failure.invalid }
        var records: [Progress] = []
        var positions: [CommunityBackupReconciliation.ChapterID: Int] = [:]
        for row in root.history ?? [] {
            guard works.contains(row.work) else { throw Failure.invalid }
            let record: Progress
            if row.completed {
                record = .init(work: row.work, chapterKey: row.chapterId, completed: true,
                               pageIndex: nil, pageCount: nil, textOffset: nil, dateRead: row.dateRead)
            } else {
                guard let page = row.progress, let total = row.total, page >= 1, page <= total, total <= Int(Int16.max) else { throw Failure.invalid }
                record = .init(work: row.work, chapterKey: row.chapterId, completed: false,
                               pageIndex: page - 1, pageCount: total, textOffset: nil, dateRead: row.dateRead)
            }
            guard let key = record.chapterID, positions[key] == nil else { throw Failure.invalid }
            positions[key] = records.count
            records.append(record)
        }
        var seen: Set<CommunityBackupReconciliation.ChapterID> = []
        for record in extra.positions {
            guard works.contains(record.work), let key = record.chapterID, seen.insert(key).inserted,
                  record.textOffset != nil || (record.pageIndex != nil && (record.completed || record.pageCount == nil)) else { throw Failure.invalid }
            if let index = positions[key] {
                // Only enrich a standard read mark, never contradict the standard section's chapter or completion.
                guard records[index].completed && record.completed else { throw Failure.invalid }
                records[index] = record
            } else {
                guard !record.completed else { throw Failure.invalid }
                positions[key] = records.count
                records.append(record)
            }
        }
        let snapshot = Self(format: identifier, version: currentVersion, createdAt: root.date,
                            books: books, categories: categories, progress: records, covers: extra.covers,
                            recent: extra.recent, sourcePreferences: extra.sourcePreferences)
        try snapshot.validate()
        return snapshot
    }
}
