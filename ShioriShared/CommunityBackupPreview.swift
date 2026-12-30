import Foundation

/// A read-only projection of Aidoku's backup format. No settings values or source configs are retained.
nonisolated struct CommunityBackupPreview: Sendable {
    static let maximumFileSize = 64 * 1024 * 1024

    struct Counts: Sendable {
        let library: Int
        let categories: Int
        let history: Int
        let readingProgress: Int
        let completed: Int
        let chapterMetadata: Int
    }

    let name: String?
    let date: Date
    let version: String?
    let counts: Counts
    let sourceCount: Int
    /// `nil` means the installed sources could not be enumerated.
    let missingSourceIDs: [String]?
    let unsupportedSourceIDs: [String]
    let unsupportedSections: [String]
    let reconciliation: CommunityBackupReconciliation?
    let categories: [CommunityLibraryCategories.UpstreamCategory]
    let sourceLists: CommunityBackupSourceLists

    enum ReadError: LocalizedError {
        case notAFile
        case tooLarge
        case invalidBackup

        var errorDescription: String? {
            switch self {
            case .notAFile: "请选择一个 Aidoku .aib 备份文件。"
            case .tooLarge: "此备份超过 64 MB，暂时无法预览。"
            case .invalidBackup: "无法读取此备份。请选择原版 Aidoku 导出的 .aib 文件。"
            }
        }
    }

    @concurrent
    static func read(
        from url: URL, installedSourceIDs: Set<String>?, local: CommunityBackupReconciliation.LocalSnapshot? = nil,
        savedSourceLists: [URL] = []
    ) async throws -> Self {
        try Task.checkCancellation()
        #if os(macOS)
        let hasAccess = url.startAccessingSecurityScopedResource()
        defer { if hasAccess { url.stopAccessingSecurityScopedResource() } }
        #endif

        let resources = try url.resourceValues(forKeys: [.isRegularFileKey, .fileSizeKey])
        guard resources.isRegularFile == true else { throw ReadError.notAFile }
        guard (resources.fileSize ?? 0) <= maximumFileSize else { throw ReadError.tooLarge }
        let file = try FileHandle(forReadingFrom: url)
        defer { try? file.close() }
        let data = try file.read(upToCount: maximumFileSize + 1) ?? Data()
        try Task.checkCancellation()
        return try decode(data, installedSourceIDs: installedSourceIDs, local: local, savedSourceLists: savedSourceLists) { chapter in
            CommunityChapterProgress(
                sourceID: chapter.work.sourceID, mangaKey: chapter.work.mangaKey, chapterKey: chapter.chapterKey
            ).hasSavedProgress()
        }
    }

    static func decode(
        _ data: Data, installedSourceIDs: Set<String>?, local: CommunityBackupReconciliation.LocalSnapshot? = nil,
        savedSourceLists: [URL] = [],
        hasSavedProgress: (CommunityBackupReconciliation.ChapterID) -> Bool = { _ in false }
    ) throws -> Self {
        guard data.count <= maximumFileSize else { throw ReadError.tooLarge }
        let document: Document
        // Current exports use a binary plist. Legacy JSON uses Unix timestamp dates.
        if let plist = try? PropertyListDecoder().decode(Document.self, from: data) {
            document = plist
        } else {
            let decoder = JSONDecoder()
            decoder.dateDecodingStrategy = .secondsSince1970
            guard let json = try? decoder.decode(Document.self, from: data) else { throw ReadError.invalidBackup }
            document = json
        }
        guard document.date.timeIntervalSinceReferenceDate.isFinite else { throw ReadError.invalidBackup }

        let builtIn = document.sourceIDs.filter { id in
            document.configuredSourceIDs.contains(id) || id == "local" || id == "demo"
                || ["komga.", "kavita.", "suwayomi."].contains(where: { id.hasPrefix($0) })
        }
        let external = document.sourceIDs.subtracting(builtIn)
        let reconciliation = try local.map {
            try CommunityBackupReconciliation.make(
                library: document.libraryCandidates, metadata: document.workMetadata, progress: document.progressCandidates,
                completedChapters: document.completedChapters, resumeCandidates: document.resumeCandidates,
                historyCandidates: document.historyCandidates, chapterTitles: document.chapterTitles,
                installedSources: installedSourceIDs,
                unsupportedSources: builtIn, local: $0,
                hasSavedProgress: hasSavedProgress
            )
        }
        return Self(
            name: document.name,
            date: document.date,
            version: document.version,
            counts: document.counts,
            sourceCount: document.sourceIDs.count,
            missingSourceIDs: installedSourceIDs.map { external.subtracting($0).sorted() },
            unsupportedSourceIDs: builtIn.sorted(),
            unsupportedSections: document.unsupportedSections,
            reconciliation: reconciliation,
            categories: document.categories.map { category in
                var row = category
                row.members = row.members.filter { !builtIn.contains($0.sourceID) && installedSourceIDs?.contains($0.sourceID) == true }
                return row
            },
            sourceLists: CommunityBackupSourceLists.make(
                validatedEntries: document.sourceListEntries,
                overflowCount: document.sourceListOverflow,
                malformedContainer: document.sourceListMalformed,
                saved: savedSourceLists
            )
        )
    }
}

nonisolated private extension CommunityBackupPreview {
    struct Document: Decodable {
        let name: String?
        let date: Date
        let version: String?
        let counts: Counts
        let sourceIDs: Set<String>
        let configuredSourceIDs: Set<String>
        let unsupportedSections: [String]
        let categories: [CommunityLibraryCategories.UpstreamCategory]
        let libraryCandidates: [CommunityBackupReconciliation.WorkID?]
        let workMetadata: [CommunityBackupReconciliation.WorkID: CommunityBackupLibraryMerge.Book]
        let progressCandidates: [CommunityBackupReconciliation.ChapterID?]
        let completedChapters: [CommunityBackupReconciliation.ChapterID?]
        let resumeCandidates: [CommunityBackupResumePages.Candidate]
        let historyCandidates: [CommunityBackupHistoryMerge.Candidate]
        let chapterTitles: [CommunityBackupReconciliation.ChapterID: String]
        let sourceListEntries: [URL?]
        let sourceListOverflow: Int
        let sourceListMalformed: Bool

        private enum Key: String, CodingKey {
            case date, name, version, automatic, library, categories, history, chapters, manga, sources
            case settings, trackItems, readingSessions, vocabulary, updates, sourceLists
        }

        // Do not admit identities that would make a subsequent Shiori safety copy fail.
        // Never shorten an ID: two different works or chapters could then collide.
        private static func portableWork(_ source: String?, _ key: String?) -> CommunityBackupReconciliation.WorkID? {
            guard let source, CommunityMacBackup.isSourceID(source),
                  let key, CommunityMacBackup.isText(key, maxBytes: 4096) else { return nil }
            return .init(sourceID: source, mangaKey: key)
        }

        private static func portableChapter(_ source: String?, _ manga: String?, _ key: String?) -> CommunityBackupReconciliation.ChapterID? {
            guard let key, CommunityMacBackup.isText(key, maxBytes: 4096) else { return nil }
            return .init(work: portableWork(source, manga), chapterKey: key)
        }

        private struct ChapterDetails: Decodable {
            let sourceId: String?
            let mangaId: String?
            let id: String?
            let title: String?
            let number: Double?

            private enum Key: String, CodingKey { case sourceId, mangaId, id, title, chapter }

            init(from decoder: any Decoder) throws {
                let row = try decoder.container(keyedBy: Key.self)
                sourceId = try row.decodeIfPresent(String.self, forKey: .sourceId)
                mangaId = try? row.decodeIfPresent(String.self, forKey: .mangaId)
                id = try? row.decodeIfPresent(String.self, forKey: .id)
                title = try? row.decodeIfPresent(String.self, forKey: .title)
                number = try? row.decodeIfPresent(Double.self, forKey: .chapter)
            }

            var namedChapter: (CommunityBackupReconciliation.ChapterID, String)? {
                guard let chapterID = Document.portableChapter(sourceId, mangaId, id) else { return nil }
                if let title = title?.trimmingCharacters(in: .whitespacesAndNewlines),
                   CommunityMacBackup.isText(title, maxBytes: 4096) { return (chapterID, title) }
                if let number, number.isFinite { return (chapterID, "第 \(number.formatted()) 话") }
                return nil
            }
        }

        private struct Library: Decodable {
            let sourceId: String?
            let mangaId: String?

            let categories: [String]?
            var workID: CommunityBackupReconciliation.WorkID? { Document.portableWork(sourceId, mangaId) }
        }
        private struct Manga: Decodable {
            let sourceId: String?
            let id: String?
            let title: String?
            let url: String?
            let cover: String?
            let viewer: Int?

            private enum Key: String, CodingKey { case sourceId, id, title, url, cover, viewer }

            init(from decoder: any Decoder) throws {
                let row = try decoder.container(keyedBy: Key.self)
                sourceId = try row.decodeIfPresent(String.self, forKey: .sourceId)
                id = try row.decodeIfPresent(String.self, forKey: .id)
                title = try row.decodeIfPresent(String.self, forKey: .title)
                // Bad optional metadata should not discard a usable work or the backup preview.
                url = try? row.decodeIfPresent(String.self, forKey: .url)
                cover = try? row.decodeIfPresent(String.self, forKey: .cover)
                viewer = try? row.decodeIfPresent(Int.self, forKey: .viewer)
            }

            var book: CommunityBackupLibraryMerge.Book? {
                guard let title, CommunityMacBackup.isText(title, maxBytes: 4096),
                      let work = Document.portableWork(sourceId, id) else { return nil }
                return .init(id: work, title: title, url: url, cover: cover, viewer: viewer)
            }
        }
        private struct History: Decodable {
            let sourceId: String?
            let mangaId: String?
            let chapterId: String?
            let progress: Int?
            let completed: Bool?
            let total: Int?
            let dateRead: Date?

            private enum Key: String, CodingKey { case sourceId, mangaId, chapterId, progress, completed, total, dateRead }

            init(from decoder: any Decoder) throws {
                let row = try decoder.container(keyedBy: Key.self)
                sourceId = try row.decodeIfPresent(String.self, forKey: .sourceId)
                mangaId = try row.decodeIfPresent(String.self, forKey: .mangaId)
                chapterId = try row.decodeIfPresent(String.self, forKey: .chapterId)
                progress = try row.decodeIfPresent(Int.self, forKey: .progress)
                completed = try row.decodeIfPresent(Bool.self, forKey: .completed)
                // Legacy backups may omit totals or dates; don't use or fail the preview for these positions.
                total = try? row.decodeIfPresent(Int.self, forKey: .total)
                dateRead = try? row.decodeIfPresent(Date.self, forKey: .dateRead)
            }

            var hasProgress: Bool { (progress ?? -1) >= 0 || completed == true }
            var chapterID: CommunityBackupReconciliation.ChapterID? {
                Document.portableChapter(sourceId, mangaId, chapterId)
            }
            var resumeCandidate: CommunityBackupResumePages.Candidate {
                .init(chapter: chapterID, position: .init(pageNumber: progress, totalPages: total, dateRead: dateRead))
            }
            var historyCandidate: CommunityBackupHistoryMerge.Candidate { .init(chapter: chapterID, dateRead: dateRead) }
        }

        private struct Source: Decodable {
            let id: String
            let hasConfig: Bool

            private enum Key: String, CodingKey { case id, config }

            init(from decoder: any Decoder) throws {
                if let value = try? decoder.singleValueContainer().decode(String.self) {
                    id = value
                    hasConfig = false
                } else {
                    let row = try decoder.container(keyedBy: Key.self)
                    id = try row.decode(String.self, forKey: .id)
                    hasConfig = row.contains(.config) && (try? row.decodeNil(forKey: .config)) == false
                }
            }
        }

        // Accept both the original string arrays and newer object-based categories.
        private struct Category: Decodable {
            let title: String?
            private enum Key: String, CodingKey { case title, group, data }

            init(from decoder: any Decoder) throws {
                if let name = try? decoder.singleValueContainer().decode(String.self) {
                    title = name
                } else {
                    let row = try decoder.container(keyedBy: Key.self)
                    let grouped = try row.decodeIfPresent(Bool.self, forKey: .group) ?? false
                    let hasRules = row.contains(.data) && (try? row.decodeNil(forKey: .data)) != true
                    title = grouped || hasRules ? nil : try row.decodeIfPresent(String.self, forKey: .title)
                }
            }
        }

        private struct SourceListElement: Decodable {
            let validURL: URL?

            init(from decoder: any Decoder) throws {
                if let single = try? decoder.singleValueContainer(), !single.decodeNil(),
                   let raw = try? single.decode(String.self) {
                    // Validate immediately and discard any invalid raw string so credentials are never retained.
                    validURL = try? CommunityCustomIndex.address(raw)
                } else {
                    validURL = nil
                }
            }
        }

        private struct AnyKey: CodingKey {
            let stringValue: String
            let intValue: Int? = nil

            init(stringValue: String) { self.stringValue = stringValue }
            init?(intValue: Int) { return nil }
        }

        init(from decoder: any Decoder) throws {
            let root = try decoder.container(keyedBy: Key.self)
            date = try root.decode(Date.self, forKey: .date)
            name = try root.decodeIfPresent(String.self, forKey: .name)
            version = try root.decodeIfPresent(String.self, forKey: .version)

            let library = try root.decodeIfPresent([Library].self, forKey: .library) ?? []
            let manga = try root.decodeIfPresent([Manga].self, forKey: .manga) ?? []
            let chapters = try root.decodeIfPresent([ChapterDetails].self, forKey: .chapters) ?? []
            let categories = try root.decodeIfPresent([Category].self, forKey: .categories) ?? []
            let history = try root.decodeIfPresent([History].self, forKey: .history) ?? []
            let sources = try root.decodeIfPresent([Source].self, forKey: .sources) ?? []
            guard categories.count <= CommunityMacBackup.maxCategories else { throw ReadError.tooLarge }
            var indexes: [String: Int] = [:]
            var rows: [CommunityLibraryCategories.UpstreamCategory] = []
            for category in categories {
                guard let name = category.title?.trimmingCharacters(in: .whitespacesAndNewlines),
                      CommunityLibraryCategories.nameError(name) == nil else { continue }
                let key = CommunityLibraryCategories.nameKey(name)
                guard indexes[key] == nil else { continue }
                indexes[key] = rows.count
                rows.append(.init(name: name))
            }
            var remaining = CommunityMacBackup.maxMemberships
            for entry in library {
                guard let work = entry.workID, let names = entry.categories else { continue }
                guard names.count <= remaining else { throw ReadError.tooLarge }
                remaining -= names.count
                for name in names {
                    let key = CommunityLibraryCategories.nameKey(name.trimmingCharacters(in: .whitespacesAndNewlines))
                    guard let index = indexes[key] else { continue }
                    rows[index].members.insert(.init(sourceID: work.sourceID, mangaKey: work.mangaKey))
                }
            }
            self.categories = rows
            libraryCandidates = library.map(\.workID)
            // Preserve the first usable metadata record when the backup repeats a work.
            workMetadata = Dictionary(
                manga.lazy.compactMap(\.book).map { ($0.id, $0) }, uniquingKeysWith: { first, _ in first }
            )
            progressCandidates = history.lazy.filter(\.hasProgress).map(\.chapterID)
            completedChapters = history.lazy.filter { $0.completed == true }.map(\.chapterID)
            resumeCandidates = history.lazy.filter { $0.completed != true && $0.hasProgress }.map(\.resumeCandidate)
            historyCandidates = history.map(\.historyCandidate)
            chapterTitles = Dictionary(chapters.compactMap(\.namedChapter), uniquingKeysWith: { first, _ in first })
            counts = Counts(
                library: library.count,
                categories: categories.count,
                history: history.count,
                readingProgress: progressCandidates.count,
                completed: completedChapters.count,
                chapterMetadata: chapters.count
            )

            var ids = Set(sources.map(\.id))
            ids.formUnion(library.compactMap(\.sourceId))
            ids.formUnion(manga.compactMap(\.sourceId))
            ids.formUnion(chapters.compactMap(\.sourceId))
            ids.formUnion(history.compactMap(\.sourceId))
            ids.remove("")
            sourceIDs = ids
            configuredSourceIDs = Set(sources.lazy.filter(\.hasConfig).map(\.id))

            let unsupportedArrays: [(Key, String)] = [
                (.trackItems, "追踪记录"), (.readingSessions, "阅读时段"), (.vocabulary, "词汇表"),
                (.updates, "更新记录")
            ]
            if root.contains(.sourceLists), (try? root.decodeNil(forKey: .sourceLists)) != true {
                if var list = try? root.nestedUnkeyedContainer(forKey: .sourceLists) {
                    var entries: [URL?] = []
                    var overflow = 0
                    while !list.isAtEnd {
                        if entries.count < CommunityBackupSourceLists.maxInputEntries {
                            if let item = try? list.decode(SourceListElement.self) {
                                entries.append(item.validURL)
                            } else {
                                entries.append(nil)
                                break
                            }
                        } else {
                            if let total = list.count {
                                overflow = max(0, total - entries.count)
                                break
                            }
                            _ = try? list.decode(SourceListElement.self)
                            overflow += 1
                            if overflow >= 10_000 { break }
                        }
                    }
                    sourceListEntries = entries
                    sourceListOverflow = overflow
                    sourceListMalformed = false
                } else {
                    sourceListEntries = []
                    sourceListOverflow = 0
                    sourceListMalformed = true
                }
            } else {
                sourceListEntries = []
                sourceListOverflow = 0
                sourceListMalformed = false
            }
            var sections = unsupportedArrays.compactMap { key, title -> String? in
                guard root.contains(key), (try? root.decodeNil(forKey: key)) != true else { return nil }
                let count = (try? root.nestedUnkeyedContainer(forKey: key))?.count
                return count == 0 ? nil : title
            }
            func incompatible(_ value: String?) -> Bool {
                guard let value else { return false }
                return value.utf8.count > 4096 || value.contains("\0")
            }
            if library.contains(where: { incompatible($0.mangaId) }) ||
                manga.contains(where: { incompatible($0.title) || incompatible($0.id) }) ||
                history.contains(where: { incompatible($0.mangaId) || incompatible($0.chapterId) }) ||
                chapters.contains(where: { incompatible($0.title) }) {
                sections.append("超长或含空字符的作品、章节标识或标题")
            }
            if rows.count < categories.count { sections.append("分组、规则分类或无效／重复分类") }
            if root.contains(.settings), (try? root.decodeNil(forKey: .settings)) != true {
                let settings = try? root.nestedContainer(keyedBy: AnyKey.self, forKey: .settings)
                if settings?.allKeys.isEmpty != true { sections.append("App／图源设置") }
            }
            let allKeys = try decoder.container(keyedBy: AnyKey.self).allKeys
            let unknownCount = allKeys.count { Key(rawValue: $0.stringValue) == nil }
            if unknownCount > 0 { sections.append("其他未知字段（\(unknownCount) 项）") }
            unsupportedSections = sections
        }
    }
}
