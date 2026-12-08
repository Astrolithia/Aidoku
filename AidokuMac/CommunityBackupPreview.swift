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
    static func read(from url: URL, installedSourceIDs: Set<String>?) async throws -> Self {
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
        return try decode(data, installedSourceIDs: installedSourceIDs)
    }

    static func decode(_ data: Data, installedSourceIDs: Set<String>?) throws -> Self {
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
        return Self(
            name: document.name,
            date: document.date,
            version: document.version,
            counts: document.counts,
            sourceCount: document.sourceIDs.count,
            missingSourceIDs: installedSourceIDs.map { external.subtracting($0).sorted() },
            unsupportedSourceIDs: builtIn.sorted(),
            unsupportedSections: document.unsupportedSections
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

        private enum Key: String, CodingKey {
            case date, name, version, automatic, library, categories, history, chapters, manga, sources
            case settings, trackItems, readingSessions, vocabulary, updates, sourceLists
        }

        private struct SourceReference: Decodable { let sourceId: String }
        private struct History: Decodable {
            let sourceId: String
            let progress: Int?
            let completed: Bool?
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
            private enum Key: String, CodingKey { case title }

            init(from decoder: any Decoder) throws {
                if (try? decoder.singleValueContainer().decode(String.self)) != nil { return }
                _ = try decoder.container(keyedBy: Key.self).decodeIfPresent(String.self, forKey: .title)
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

            let library = try root.decodeIfPresent([SourceReference].self, forKey: .library) ?? []
            let manga = try root.decodeIfPresent([SourceReference].self, forKey: .manga) ?? []
            let chapters = try root.decodeIfPresent([SourceReference].self, forKey: .chapters) ?? []
            let categories = try root.decodeIfPresent([Category].self, forKey: .categories) ?? []
            let history = try root.decodeIfPresent([History].self, forKey: .history) ?? []
            let sources = try root.decodeIfPresent([Source].self, forKey: .sources) ?? []
            counts = Counts(
                library: library.count,
                categories: categories.count,
                history: history.count,
                readingProgress: history.count { ($0.progress ?? -1) >= 0 || $0.completed == true },
                completed: history.count { $0.completed == true },
                chapterMetadata: chapters.count
            )

            var ids = Set(sources.map(\.id))
            ids.formUnion(library.map(\.sourceId))
            ids.formUnion(manga.map(\.sourceId))
            ids.formUnion(chapters.map(\.sourceId))
            ids.formUnion(history.map(\.sourceId))
            ids.remove("")
            sourceIDs = ids
            configuredSourceIDs = Set(sources.lazy.filter(\.hasConfig).map(\.id))

            let unsupportedArrays: [(Key, String)] = [
                (.trackItems, "追踪记录"), (.readingSessions, "阅读时段"), (.vocabulary, "词汇表"),
                (.updates, "更新记录"), (.sourceLists, "图源列表订阅")
            ]
            var sections = unsupportedArrays.compactMap { key, title -> String? in
                guard root.contains(key), (try? root.decodeNil(forKey: key)) != true else { return nil }
                let count = (try? root.nestedUnkeyedContainer(forKey: key))?.count
                return count == 0 ? nil : title
            }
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
