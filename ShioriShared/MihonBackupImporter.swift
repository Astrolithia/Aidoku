import CryptoKit
import Foundation
import SQLite3
import UniformTypeIdentifiers
import ZIPFoundation
import zlib

/// Losslessly parses both **Tachimanga** `.tmb` archives (`ZIP { meta.json, contents.zip -> tachimanga.db }`)
/// and **Mihon / Tachiyomi / Tachimanga Pro** `.tachibk` / `.proto.gz` backups (Gzipped Protocol Buffers)
/// into Shiori's unified `CommunityMacBackup` model + extracted repository index URLs.
nonisolated enum MihonBackupImporter {
    static func supportedContentTypes(including extras: [UTType] = []) -> [UTType] {
        var types = extras
        for id in ["app.tachimanga.backup", "app.mihon.backup"] {
            if let t = UTType(id), !types.contains(t) {
                types.append(t)
            }
        }
        for ext in ["tmb", "tachibk", "gz"] {
            if let t = UTType(filenameExtension: ext), !types.contains(t) {
                types.append(t)
            }
        }
        for builtin: UTType in [.gzip, .zip, .data] where !types.contains(builtin) {
            types.append(builtin)
        }
        return types
    }

    @concurrent static func openIfSupported(_ url: URL) async throws -> ParsedBackup? {
        try Task.checkCancellation()
        guard url.isFileURL else { throw CommunityMacBackup.Failure.invalid }
        let access = url.startAccessingSecurityScopedResource()
        defer { if access { url.stopAccessingSecurityScopedResource() } }
        let info = try url.resourceValues(forKeys: [.isRegularFileKey, .fileSizeKey])
        guard info.isRegularFile == true, let size = info.fileSize, size > 0 else {
            throw CommunityMacBackup.Failure.invalid
        }
        guard size <= maxCompressedBytes else {
            throw CommunityMacBackup.Failure.tooLarge
        }
        let handle = try FileHandle(forReadingFrom: url)
        defer { try? handle.close() }
        let bytes = try handle.read(upToCount: maxCompressedBytes + 1) ?? Data()
        guard bytes.count <= maxCompressedBytes else {
            throw CommunityMacBackup.Failure.tooLarge
        }
        return try parseIfSupported(bytes)
    }
    enum Format: String, Equatable, Sendable {
        case tachimangaTMB = "Tachimanga (.tmb)"
        case mihonProto = "Mihon / Tachiyomi (.tachibk)"
    }

    struct ParsedBackup: Sendable {
        let format: Format
        let snapshot: CommunityMacBackup
        let repositoryURLs: [String]
        let catalogues: [CommunityMacBackup.Work: Set<String>]
    }

    private struct RawChapter {
        let url: String
        let name: String
        let read: Bool
        let lastPageRead: Int
        let pageCount: Int?
        let lastReadAt: Int64
        let dateFetch: Int64
        let dateUpload: Int64
    }

    private struct RawHistory {
        let chapterURL: String
        let lastRead: Int64
    }

    private struct RawManga {
        let rawSourceID: String
        let url: String
        let title: String
        let viewer: Int
        let favorite: Bool
        let categoryIndices: [Int]
        let chapters: [RawChapter]
        let history: [RawHistory]
    }

    private static let maxCompressedBytes = CommunityMacBackup.maxFileBytes
    private static let maxDecompressedBytes = CommunityMacBackup.maxFileBytes

    // MARK: - Public Entry Points

    static func looksLikeMihonOrTachimangaBackup(_ bytes: Data) -> Bool {
        guard bytes.count >= 4 else { return false }
        // GZIP magic 0x1F 0x8B (.tachibk / .proto.gz) or ZIP magic PK\x03\x04 (.tmb)
        if bytes[bytes.startIndex] == 0x1F && bytes[bytes.index(after: bytes.startIndex)] == 0x8B {
            return true
        }
        if bytes.starts(with: [0x50, 0x4B, 0x03, 0x04]) {
            return true
        }
        return false
    }

    static func parseIfSupported(_ bytes: Data) throws -> ParsedBackup? {
        guard bytes.count <= maxCompressedBytes else {
            throw CommunityMacBackup.Failure.tooLarge
        }
        guard looksLikeMihonOrTachimangaBackup(bytes) else {
            return nil
        }
        if bytes[bytes.startIndex] == 0x1F && bytes[bytes.index(after: bytes.startIndex)] == 0x8B {
            let decompressed = try gunzipBounded(bytes, maxOutputBytes: maxDecompressedBytes)
            return try parseProtobufBackup(decompressed)
        }
        if bytes.starts(with: [0x50, 0x4B, 0x03, 0x04]) {
            return try parseTachimangaArchiveIfPresent(bytes)
        }
        return nil
    }

    static func openRepositories(at url: URL) async throws -> [String] {
        try Task.checkCancellation()
        guard url.isFileURL else { return [] }
        let access = url.startAccessingSecurityScopedResource()
        defer { if access { url.stopAccessingSecurityScopedResource() } }
        let handle = try FileHandle(forReadingFrom: url)
        defer { try? handle.close() }
        let bytes = try handle.read(upToCount: maxCompressedBytes + 1) ?? Data()
        guard bytes.count <= maxCompressedBytes,
              let parsed = try parseIfSupported(bytes) else {
            return []
        }
        return parsed.repositoryURLs
    }

    // MARK: - Tachimanga .tmb (ZIP -> contents.zip -> tachimanga.db SQLite)

    private static func parseTachimangaArchiveIfPresent(_ bytes: Data) throws -> ParsedBackup? {
        guard let outer = try? Archive(data: bytes, accessMode: .read, pathEncoding: nil) else {
            return nil
        }
        let hasContentsZip = outer["contents.zip"] != nil
        let hasDirectDB = outer["tachimanga.db"] != nil
        guard hasContentsZip || hasDirectDB else {
            // Not a Tachimanga backup ZIP (e.g. another ZIP format); let caller fall through cleanly.
            return nil
        }

        var createdAt = Date.now
        if let metaEntry = outer["meta.json"], metaEntry.uncompressedSize <= 1024 * 1024 {
            let metaData = try extractEntry(metaEntry, from: outer, maxBytes: 1024 * 1024)
            if let metaJSON = (try? JSONSerialization.jsonObject(with: metaData)) as? [String: Any] {
                if let ts = (metaJSON["createAt"] as? NSNumber)?.int64Value,
                   let parsedDate = decodeEpochTimestamp(ts) {
                    createdAt = parsedDate
                }
            }
        }

        let dbBytes: Data
        var prefRepos: [String] = []
        if let contentsEntry = outer["contents.zip"] {
            let innerZipData = try extractEntry(contentsEntry, from: outer, maxBytes: maxDecompressedBytes)
            guard let inner = try? Archive(data: innerZipData, accessMode: .read, pathEncoding: nil),
                  let dbEntry = inner["tachimanga.db"] else {
                throw CommunityMacBackup.Failure.invalid
            }
            dbBytes = try extractEntry(dbEntry, from: inner, maxBytes: maxDecompressedBytes)
            for prefName in ["pref-all.json", "pref.json"] {
                if let prefEntry = inner[prefName], prefEntry.uncompressedSize <= 4 * 1024 * 1024,
                   let prefData = try? extractEntry(prefEntry, from: inner, maxBytes: 4 * 1024 * 1024) {
                    prefRepos.append(contentsOf: extractReposFromPrefJSON(prefData))
                }
            }
        } else if let directDBEntry = outer["tachimanga.db"] {
            dbBytes = try extractEntry(directDBEntry, from: outer, maxBytes: maxDecompressedBytes)
        } else {
            throw CommunityMacBackup.Failure.invalid
        }

        return try parseTachimangaSQLite(dbBytes, createdAt: createdAt, extraRepos: prefRepos)
    }

    private static func extractEntry(_ entry: Entry, from archive: Archive, maxBytes: Int) throws -> Data {
        guard entry.type == .file, entry.uncompressedSize <= Int64(maxBytes) else {
            throw CommunityMacBackup.Failure.tooLarge
        }
        var out = Data()
        out.reserveCapacity(min(Int(max(0, entry.uncompressedSize)), 4 * 1024 * 1024))
        _ = try archive.extract(entry) { chunk in
            guard out.count + chunk.count <= maxBytes else {
                throw CommunityMacBackup.Failure.tooLarge
            }
            out.append(chunk)
        }
        return out
    }

    private static func extractReposFromPrefJSON(_ data: Data) -> [String] {
        guard let obj = (try? JSONSerialization.jsonObject(with: data)) as? [String: Any] else { return [] }
        var found: [String] = []
        for (_, val) in obj {
            if let arr = val as? [String] {
                for item in arr where item.hasPrefix("https://") && (item.contains("index.") || item.contains("repo.json")) {
                    found.append(item)
                }
            } else if let str = val as? String,
                      str.hasPrefix("https://"),
                      (str.hasSuffix(".pb") || str.hasSuffix(".json")) {
                found.append(str)
            }
        }
        return found
    }

    private static func parseTachimangaSQLite(
        _ dbBytes: Data,
        createdAt: Date,
        extraRepos: [String]
    ) throws -> ParsedBackup {
        // Basic SQLite 3 header magic check
        guard dbBytes.count >= 100,
              String(decoding: dbBytes.prefix(15), as: UTF8.self) == "SQLite format 3" else {
            throw CommunityMacBackup.Failure.invalid
        }

        let tempDBURL = FileManager.default.temporaryDirectory
            .appendingPathComponent("shiori-tmb-\(UUID().uuidString).sqlite")
        try dbBytes.write(to: tempDBURL, options: .atomic)
        try? FileManager.default.setAttributes([.posixPermissions: 0o600], ofItemAtPath: tempDBURL.path)
        defer { try? FileManager.default.removeItem(at: tempDBURL) }

        var db: OpaquePointer?
        let openRC = sqlite3_open_v2(tempDBURL.path, &db, SQLITE_OPEN_READONLY | SQLITE_OPEN_NOMUTEX, nil)
        defer { if let db { sqlite3_close(db) } }
        guard openRC == SQLITE_OK, let db else {
            throw CommunityMacBackup.Failure.invalid
        }

        // 1. Categories (`SELECT id, "name" FROM Category ORDER BY "order" ASC, id ASC`)
        var categoryNames: [String] = []
        var categoryIndexByID: [Int64: Int] = [:]
        try querySQLite(db, sql: #"SELECT id, "name", is_default FROM Category ORDER BY "order" ASC, id ASC"#) { stmt in
            let catID = sqlite3_column_int64(stmt, 0)
            let name = columnString(stmt, 1).trimmingCharacters(in: .whitespacesAndNewlines)
            let isDefault = sqlite3_column_int(stmt, 2) != 0
            guard !name.isEmpty, !(isDefault && (name == "Default" || name == "默认")) else { return }
            let idx = categoryNames.count
            categoryNames.append(name)
            categoryIndexByID[catID] = idx
        }

        // 2. Source Names (`SELECT CAST(id AS TEXT), "name" FROM "Source"`)
        var sourceNames: [String: String] = [:]
        try? querySQLite(db, sql: #"SELECT CAST(id AS TEXT), "name" FROM "Source""#) { stmt in
            let sid = columnString(stmt, 0)
            let name = columnString(stmt, 1).trimmingCharacters(in: .whitespacesAndNewlines)
            if !sid.isEmpty, !name.isEmpty {
                sourceNames[sid] = name
            }
        }

        // 3. Extension Repositories (`SELECT meta_url, base_url, deleted FROM Repo`)
        var repoCandidates = extraRepos
        try? querySQLite(db, sql: #"SELECT meta_url, base_url, deleted FROM Repo"#) { stmt in
            guard sqlite3_column_int(stmt, 2) == 0 else { return }
            let meta = columnString(stmt, 0).trimmingCharacters(in: .whitespacesAndNewlines)
            let base = columnString(stmt, 1).trimmingCharacters(in: .whitespacesAndNewlines)
            if !meta.isEmpty {
                repoCandidates.append(meta)
            } else if !base.isEmpty {
                repoCandidates.append(base)
            }
        }

        // Optional columns vary across exports. Only interpolate fixed identifiers from this file.
        func columns(_ table: String) throws -> Set<String> {
            var names = Set<String>()
            try querySQLite(db, sql: "PRAGMA table_info(\(table))") { stmt in
                names.insert(columnString(stmt, 1).lowercased())
            }
            return names
        }
        func optional(_ name: String, in names: Set<String>) -> String {
            names.contains(name) ? name : "NULL"
        }

        // 4. A missing Chapter table is valid for a library-only export. Never discard a failed query.
        let chapterColumns = try columns("Chapter")
        var chaptersByManga: [Int64: [RawChapter]] = [:]
        var chapterURLByID: [Int64: String] = [:]
        let chapterSQL = """
            SELECT id, url, \(optional("real_url", in: chapterColumns)), name, [read], last_page_read,
                   \(optional("page_count", in: chapterColumns)), \(optional("last_read_at", in: chapterColumns)),
                   \(optional("fetched_at", in: chapterColumns)), \(optional("date_upload", in: chapterColumns)), manga
            FROM Chapter
            """
        try querySQLiteIfPresent(db, columns: chapterColumns, sql: chapterSQL) { stmt in
            let chID = sqlite3_column_int64(stmt, 0)
            let primaryURL = columnString(stmt, 1)
            let fallbackURL = columnString(stmt, 2)
            let url = !primaryURL.isEmpty ? primaryURL : fallbackURL
            guard !url.isEmpty else { return }
            let name = columnString(stmt, 3)
            let isRead = sqlite3_column_int(stmt, 4) != 0
            let lastPage = Int(sqlite3_column_int(stmt, 5))
            let rawPageCount = Int(sqlite3_column_int(stmt, 6))
            let lastReadAt = sqlite3_column_int64(stmt, 7)
            let fetchedAt = sqlite3_column_int64(stmt, 8)
            let dateUpload = sqlite3_column_int64(stmt, 9)
            let mangaID = sqlite3_column_int64(stmt, 10)

            chapterURLByID[chID] = url
            chaptersByManga[mangaID, default: []].append(
                RawChapter(
                    url: url,
                    name: name,
                    read: isRead,
                    lastPageRead: max(0, lastPage),
                    pageCount: rawPageCount > 0 ? rawPageCount : nil,
                    lastReadAt: lastReadAt,
                    dateFetch: fetchedAt,
                    dateUpload: dateUpload
                )
            )
        }

        // 5. CategoryManga (`SELECT category, manga FROM CategoryManga`)
        var categoriesByManga: [Int64: [Int]] = [:]
        try querySQLiteIfPresent(db, columns: columns("CategoryManga"), sql: "SELECT category, manga FROM CategoryManga") { stmt in
            let catID = sqlite3_column_int64(stmt, 0)
            let mangaID = sqlite3_column_int64(stmt, 1)
            if let idx = categoryIndexByID[catID] {
                categoriesByManga[mangaID, default: []].append(idx)
            }
        }

        // 6. History (`SELECT manga_id, last_chapter_id, last_read_at, is_delete FROM History`)
        var historyByManga: [Int64: [RawHistory]] = [:]
        let historyColumns = try columns("History")
        let historySQL = "SELECT manga_id, last_chapter_id, last_read_at, \(optional("is_delete", in: historyColumns)) FROM History"
        try querySQLiteIfPresent(db, columns: historyColumns, sql: historySQL) { stmt in
            guard sqlite3_column_int(stmt, 3) == 0 else { return }
            let mangaID = sqlite3_column_int64(stmt, 0)
            let chapterID = sqlite3_column_int64(stmt, 1)
            let lastReadAt = sqlite3_column_int64(stmt, 2)
            if let chURL = chapterURLByID[chapterID], !chURL.isEmpty {
                historyByManga[mangaID, default: []].append(RawHistory(chapterURL: chURL, lastRead: lastReadAt))
            }
        }

        // 7. Manga (`SELECT id, url, real_url, title, in_library, CAST("source" AS TEXT) FROM Manga`)
        var rawMangas: [RawManga] = []
        let mangaColumns = try columns("Manga")
        let mangaSQL = "SELECT id, url, \(optional("real_url", in: mangaColumns)), title, in_library, CAST(source AS TEXT) FROM Manga"
        try querySQLite(db, sql: mangaSQL) { stmt in
            let mangaID = sqlite3_column_int64(stmt, 0)
            let primaryURL = columnString(stmt, 1)
            let fallbackURL = columnString(stmt, 2)
            let url = !primaryURL.isEmpty ? primaryURL : fallbackURL
            let title = columnString(stmt, 3)
            let inLibrary = sqlite3_column_int(stmt, 4) != 0
            let rawSourceID = columnString(stmt, 5)
            rawMangas.append(
                RawManga(
                    rawSourceID: rawSourceID,
                    url: url,
                    title: title,
                    viewer: 0,
                    favorite: inLibrary,
                    categoryIndices: categoriesByManga[mangaID] ?? [],
                    chapters: chaptersByManga[mangaID] ?? [],
                    history: historyByManga[mangaID] ?? []
                )
            )
        }

        return try buildSnapshot(
            format: .tachimangaTMB,
            createdAt: createdAt,
            categoryNames: categoryNames,
            sourceNames: sourceNames,
            mangas: rawMangas,
            rawRepos: repoCandidates
        )
    }

    private static func querySQLiteIfPresent(
        _ db: OpaquePointer,
        columns: Set<String>,
        sql: String,
        rowHandler: (OpaquePointer) -> Void
    ) throws {
        guard !columns.isEmpty else { return }
        try querySQLite(db, sql: sql, rowHandler: rowHandler)
    }

    private static func querySQLite(
        _ db: OpaquePointer,
        sql: String,
        rowHandler: (OpaquePointer) -> Void
    ) throws {
        var stmt: OpaquePointer?
        guard sqlite3_prepare_v2(db, sql, -1, &stmt, nil) == SQLITE_OK, let stmt else {
            throw CommunityMacBackup.Failure.invalid
        }
        defer { sqlite3_finalize(stmt) }
        while true {
            let step = sqlite3_step(stmt)
            if step == SQLITE_ROW {
                rowHandler(stmt)
            } else if step == SQLITE_DONE {
                break
            } else {
                throw CommunityMacBackup.Failure.invalid
            }
        }
    }

    private static func columnString(_ stmt: OpaquePointer, _ index: Int32) -> String {
        guard let cStr = sqlite3_column_text(stmt, index) else { return "" }
        return String(cString: cStr)
    }

    // MARK: - Mihon / Tachiyomi .tachibk & .proto.gz (Protobuf Wire Decoder)

    private static func parseProtobufBackup(_ protoBytes: Data) throws -> ParsedBackup {
        var reader = ProtoReader(data: protoBytes)
        var mangas: [RawManga] = []
        var categories: [(order: Int64, name: String)] = []
        var sourceNames: [String: String] = [:]
        var repoCandidates: [String] = []
        var latestTimestamp: Int64 = 0

        while !reader.isAtEnd {
            let (field, wire) = try reader.readTag()
            switch (field, wire) {
            case (1, 2): // repeated BackupManga backupManga = 1
                let slice = try reader.readLengthDelimited()
                let parsedManga = try decodeProtoManga(slice, latestTimestamp: &latestTimestamp)
                mangas.append(parsedManga)
            case (2, 2): // repeated BackupCategory backupCategories = 2
                let slice = try reader.readLengthDelimited()
                let cat = try decodeProtoCategory(slice)
                // Keep empty slots until positional references have been resolved.
                categories.append(cat)
            case (101, 2): // repeated BackupSource backupSources = 101
                let slice = try reader.readLengthDelimited()
                let src = try decodeProtoSource(slice)
                if !src.id.isEmpty && !src.name.isEmpty {
                    sourceNames[src.id] = src.name
                }
            case (106, 2): // repeated BackupExtensionRepos backupExtensionRepo = 106
                let slice = try reader.readLengthDelimited()
                if let repoURL = try decodeProtoExtensionRepo(slice) {
                    repoCandidates.append(repoURL)
                }
            default:
                try reader.skipField(wireType: wire)
            }
        }

        // Preserve declared order in BackupCategories
        let orderedCategories = categories
            .enumerated()
            .sorted { lhs, rhs in
                if lhs.element.order != rhs.element.order {
                    return lhs.element.order < rhs.element.order
                }
                return lhs.offset < rhs.offset
            }
        // Prefer unambiguous order values, including a single nonzero order.
        // Some exporters use array positions instead, especially when orders repeat.
        var orderedNames: [String] = []
        var remapByOriginalIndex: [Int: Int] = [:]
        var remapByOrderValue: [Int: Int] = [:]
        var ambiguousOrders: Set<Int> = []
        for item in orderedCategories {
            let newIdx = orderedNames.count
            orderedNames.append(item.element.name)
            remapByOriginalIndex[item.offset] = newIdx
            let order = Int(clamping: item.element.order)
            if remapByOrderValue.updateValue(newIdx, forKey: order) != nil {
                ambiguousOrders.insert(order)
            }
        }

        let remappedMangas = mangas.map { m -> RawManga in
            let indices = m.categoryIndices.compactMap { rawIdx -> Int? in
                if !ambiguousOrders.contains(rawIdx), let byOrder = remapByOrderValue[rawIdx] {
                    return byOrder
                }
                return remapByOriginalIndex[rawIdx]
            }
            return RawManga(
                rawSourceID: m.rawSourceID,
                url: m.url,
                title: m.title,
                viewer: m.viewer,
                favorite: m.favorite,
                categoryIndices: indices,
                chapters: m.chapters,
                history: m.history
            )
        }

        let createdAt = decodeEpochTimestamp(latestTimestamp) ?? .now
        return try buildSnapshot(
            format: .mihonProto,
            createdAt: createdAt,
            categoryNames: orderedNames,
            sourceNames: sourceNames,
            mangas: remappedMangas,
            rawRepos: repoCandidates
        )
    }

    private static func decodeProtoManga(_ data: Data, latestTimestamp: inout Int64) throws -> RawManga {
        var r = ProtoReader(data: data)
        var sourceID: Int64 = 0
        var url = ""
        var title = ""
        var viewerRaw = 0
        var viewerFlags: Int?
        var favorite = true // Default true in Mihon/Suwayomi BackupManga.kt!
        var categories: [Int] = []
        var chapters: [RawChapter] = []
        var history: [RawHistory] = []

        while !r.isAtEnd {
            let (field, wire) = try r.readTag()
            switch (field, wire) {
            case (1, 0):
                sourceID = Int64(bitPattern: try r.readVarint())
            case (2, 2):
                url = try r.readString()
            case (3, 2):
                title = try r.readString()
            case (13, 0):
                let added = Int64(bitPattern: try r.readVarint())
                if added > latestTimestamp { latestTimestamp = added }
            case (14, 0):
                viewerRaw = Int(truncatingIfNeeded: try r.readVarint())
            case (16, 2):
                let chSlice = try r.readLengthDelimited()
                chapters.append(try decodeProtoChapter(chSlice, latestTimestamp: &latestTimestamp))
            case (17, 0):
                categories.append(Int(truncatingIfNeeded: Int64(bitPattern: try r.readVarint())))
            case (17, 2):
                var packed = ProtoReader(data: try r.readLengthDelimited())
                while !packed.isAtEnd {
                    categories.append(Int(truncatingIfNeeded: Int64(bitPattern: try packed.readVarint())))
                }
            case (100, 0):
                favorite = (try r.readVarint()) != 0
            case (103, 0):
                viewerFlags = Int(truncatingIfNeeded: try r.readVarint())
            case (104, 2):
                let hSlice = try r.readLengthDelimited()
                let h = try decodeProtoHistory(hSlice, latestTimestamp: &latestTimestamp)
                if !h.chapterURL.isEmpty {
                    history.append(h)
                }
            case (106, 0):
                let mod = Int64(bitPattern: try r.readVarint())
                if mod > latestTimestamp { latestTimestamp = mod }
            default:
                try r.skipField(wireType: wire)
            }
        }

        let mappedViewer = mapMihonViewer(viewerFlags ?? viewerRaw)
        return RawManga(
            rawSourceID: String(sourceID),
            url: url,
            title: title,
            viewer: mappedViewer,
            favorite: favorite,
            categoryIndices: categories,
            chapters: chapters,
            history: history
        )
    }

    private static func decodeProtoChapter(_ data: Data, latestTimestamp: inout Int64) throws -> RawChapter {
        var r = ProtoReader(data: data)
        var url = ""
        var name = ""
        var isRead = false
        var lastPage = 0
        var dateFetch: Int64 = 0
        var dateUpload: Int64 = 0
        var lastModified: Int64 = 0

        while !r.isAtEnd {
            let (field, wire) = try r.readTag()
            switch (field, wire) {
            case (1, 2):
                url = try r.readString()
            case (2, 2):
                name = try r.readString()
            case (4, 0):
                isRead = (try r.readVarint()) != 0
            case (6, 0):
                lastPage = max(0, Int(truncatingIfNeeded: Int64(bitPattern: try r.readVarint())))
            case (7, 0):
                dateFetch = Int64(bitPattern: try r.readVarint())
            case (8, 0):
                dateUpload = Int64(bitPattern: try r.readVarint())
            case (11, 0):
                lastModified = Int64(bitPattern: try r.readVarint())
                if lastModified > latestTimestamp { latestTimestamp = lastModified }
            default:
                try r.skipField(wireType: wire)
            }
        }
        return RawChapter(
            url: url,
            name: name,
            read: isRead,
            lastPageRead: lastPage,
            pageCount: nil,
            lastReadAt: lastModified,
            dateFetch: dateFetch,
            dateUpload: dateUpload
        )
    }

    private static func decodeProtoCategory(_ data: Data) throws -> (order: Int64, name: String) {
        var r = ProtoReader(data: data)
        var name = ""
        var order: Int64 = 0
        while !r.isAtEnd {
            let (field, wire) = try r.readTag()
            switch (field, wire) {
            case (1, 2):
                name = try r.readString().trimmingCharacters(in: .whitespacesAndNewlines)
            case (2, 0):
                order = Int64(bitPattern: try r.readVarint())
            default:
                try r.skipField(wireType: wire)
            }
        }
        return (order, name)
    }

    private static func decodeProtoHistory(_ data: Data, latestTimestamp: inout Int64) throws -> RawHistory {
        var r = ProtoReader(data: data)
        var url = ""
        var lastRead: Int64 = 0
        while !r.isAtEnd {
            let (field, wire) = try r.readTag()
            switch (field, wire) {
            case (1, 2):
                url = try r.readString()
            case (2, 0):
                lastRead = Int64(bitPattern: try r.readVarint())
                if lastRead > latestTimestamp { latestTimestamp = lastRead }
            default:
                try r.skipField(wireType: wire)
            }
        }
        return RawHistory(chapterURL: url, lastRead: lastRead)
    }

    private static func decodeProtoSource(_ data: Data) throws -> (id: String, name: String) {
        var r = ProtoReader(data: data)
        var name = ""
        var sourceID: Int64 = 0
        while !r.isAtEnd {
            let (field, wire) = try r.readTag()
            switch (field, wire) {
            case (1, 2):
                name = try r.readString().trimmingCharacters(in: .whitespacesAndNewlines)
            case (2, 0):
                sourceID = Int64(bitPattern: try r.readVarint())
            default:
                try r.skipField(wireType: wire)
            }
        }
        return (String(sourceID), name)
    }

    private static func decodeProtoExtensionRepo(_ data: Data) throws -> String? {
        var r = ProtoReader(data: data)
        var baseURL = ""
        while !r.isAtEnd {
            let (field, wire) = try r.readTag()
            switch (field, wire) {
            case (1, 2):
                baseURL = try r.readString().trimmingCharacters(in: .whitespacesAndNewlines)
            default:
                try r.skipField(wireType: wire)
            }
        }
        return baseURL.isEmpty ? nil : baseURL
    }

    // MARK: - Unified Snapshot Normalization (`CommunityMacBackup`)

    private static func buildSnapshot(
        format: Format,
        createdAt: Date,
        categoryNames: [String],
        sourceNames: [String: String],
        mangas: [RawManga],
        rawRepos: [String]
    ) throws -> ParsedBackup {
        var books: [CommunityMacBackup.Book] = []
        var rowsByWork: [CommunityMacBackup.Work: [RawManga]] = [:]
        var names: [String] = []
        var indexByName: [String: Int] = [:]
        var categoryRemap: [Int: Int] = [:]
        for (idx, rawName) in categoryNames.enumerated() {
            let name = rawName.trimmingCharacters(in: .whitespacesAndNewlines)
            guard CommunityLibraryCategories.nameError(name) == nil else { continue }
            let key = CommunityLibraryCategories.nameKey(name)
            if let existing = indexByName[key] {
                categoryRemap[idx] = existing
            } else {
                guard names.count < CommunityMacBackup.maxCategories else { throw CommunityMacBackup.Failure.tooLarge }
                categoryRemap[idx] = names.count
                indexByName[key] = names.count
                names.append(name)
            }
        }
        var totalMemberships = 0
        var categoryMembers: [Int: [CommunityMacBackup.Work]] = [:]
        var categoryMemberSets: [Int: Set<CommunityMacBackup.Work>] = [:]
        var progressByChapter: [CommunityBackupReconciliation.ChapterID: CommunityMacBackup.Progress] = [:]
        var historyCandidates: [CommunityBackupReconciliation.ChapterID: CommunityMacBackup.Recent] = [:]
        var cataloguesByWork: [CommunityMacBackup.Work: Set<String>] = [:]

        for m in mangas where m.favorite {
            try Task.checkCancellation()
            guard MihonExtensionClient.isValidRawSourceID(m.rawSourceID) else {
                // Skip built-in LocalSource ("0") or malformed source IDs
                continue
            }
            let shioriSourceID = MihonRuntimeConfig.sourcePrefix + m.rawSourceID
            let cleanKey = sanitizeBoundedText(m.url, maxBytes: 4096)
            let cleanTitle = sanitizeBoundedText(m.title.isEmpty ? m.url : m.title, maxBytes: 4096)
            guard CommunityMacBackup.isSourceID(shioriSourceID),
                  !cleanKey.isEmpty,
                  !cleanTitle.isEmpty else {
                continue
            }

            let work = CommunityMacBackup.Work(sourceID: shioriSourceID, mangaKey: cleanKey)
            // Keep the first book metadata, but merge all rows for its stable identity.
            rowsByWork[work, default: []].append(m)
            guard rowsByWork[work]?.count == 1 else { continue }
            guard books.count < CommunityMacBackup.maxBooks else {
                throw CommunityMacBackup.Failure.tooLarge
            }

            let rawSrcName = sourceNames[m.rawSourceID]?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
            let displaySourceName = sanitizeBoundedText(
                rawSrcName.isEmpty ? "Mihon (\(m.rawSourceID))" : rawSrcName,
                maxBytes: 1024
            )
            books.append(
                CommunityMacBackup.Book(
                    id: work,
                    title: cleanTitle,
                    sourceName: displaySourceName.isEmpty ? shioriSourceID : displaySourceName,
                    viewer: (0...4).contains(m.viewer) ? m.viewer : 0
                )
            )
        }

        for book in books {
            try Task.checkCancellation()
            let work = book.id
            let rows = rowsByWork[work] ?? []
            for idx in rows.lazy.flatMap(\.categoryIndices) {
                guard let catIdx = categoryRemap[idx],
                      categoryMemberSets[catIdx, default: []].insert(work).inserted else { continue }
                guard totalMemberships < CommunityMacBackup.maxMemberships else { throw CommunityMacBackup.Failure.tooLarge }
                totalMemberships += 1
                categoryMembers[catIdx, default: []].append(work)
            }

            // Build chapter title map & progress rows
            var chapterTitleByURL: [String: String] = [:]
            var historyDateByChapterURL: [String: Date] = [:]
            for h in rows.lazy.flatMap(\.history) {
                let key = sanitizeBoundedText(h.chapterURL, maxBytes: 4096)
                guard !key.isEmpty, let date = decodeEpochTimestamp(h.lastRead) else { continue }
                historyDateByChapterURL[key] = max(historyDateByChapterURL[key] ?? .distantPast, date)
            }

            var workChapterKeys: Set<String> = []
            for ch in rows.lazy.flatMap(\.chapters) {
                let cleanChKey = sanitizeBoundedText(ch.url, maxBytes: 4096)
                guard !cleanChKey.isEmpty else { continue }
                workChapterKeys.insert(cleanChKey)
                if !ch.name.isEmpty {
                    chapterTitleByURL[cleanChKey] = sanitizeBoundedText(ch.name, maxBytes: 4096)
                }
                guard ch.read || ch.lastPageRead > 0 else { continue }

                let readDate = historyDateByChapterURL[cleanChKey]
                    ?? decodeEpochTimestamp(ch.lastReadAt)
                    ?? decodeEpochTimestamp(ch.dateFetch)
                    ?? decodeEpochTimestamp(ch.dateUpload)

                let pageIdx: Int? = ch.lastPageRead > 0
                    ? min(ch.lastPageRead, CommunityMacBackup.maxPageIndex)
                    : nil
                let validTotal: Int? = {
                    guard !ch.read,
                          let p = pageIdx,
                          let total = ch.pageCount,
                          (1...Int(Int16.max)).contains(total),
                          p < total else {
                        return nil
                    }
                    return total
                }()

                let record = CommunityMacBackup.Progress(
                    work: work,
                    chapterKey: cleanChKey,
                    completed: ch.read,
                    pageIndex: pageIdx,
                    pageCount: validTotal,
                    textOffset: nil,
                    dateRead: readDate
                )
                guard record.isValid, let cid = record.chapterID else { continue }

                if let prev = progressByChapter[cid] {
                    if (!prev.completed && record.completed)
                        || (prev.completed == record.completed && (record.pageIndex ?? 0) > (prev.pageIndex ?? 0)) {
                        progressByChapter[cid] = record
                    }
                } else {
                    guard progressByChapter.count < CommunityMacBackup.maxProgress else { throw CommunityMacBackup.Failure.tooLarge }
                    progressByChapter[cid] = record
                }
            }

            for (cleanChKey, date) in historyDateByChapterURL {
                let chTitle = chapterTitleByURL[cleanChKey] ?? book.title
                let recent = CommunityMacBackup.Recent(
                    work: work,
                    chapterKey: cleanChKey,
                    title: chTitle,
                    date: date
                )
                guard let cid = recent.chapterID else { continue }
                if let prev = historyCandidates[cid], prev.date >= date {
                    continue
                }
                historyCandidates[cid] = recent
            }
            if !workChapterKeys.isEmpty {
                cataloguesByWork[work] = workChapterKeys
            }
        }

        let finalCategories = names.enumerated().map { idx, name in
            CommunityMacBackup.Category(id: categoryID(for: name), name: name, members: categoryMembers[idx] ?? [])
        }

        guard !books.isEmpty || !finalCategories.isEmpty else {
            throw CommunityMacBackup.Failure.empty
        }

        let sortedRecent = Array(
            historyCandidates.values
                .sorted { $0.date > $1.date }
                .prefix(CommunityBackupHistoryMerge.capacity)
        )

        let snapshot = CommunityMacBackup(
            format: CommunityMacBackup.identifier,
            version: CommunityMacBackup.currentVersion,
            createdAt: createdAt,
            books: books,
            categories: finalCategories,
            progress: Array(progressByChapter.values),
            covers: [],
            recent: sortedRecent.isEmpty ? nil : sortedRecent
        )
        try snapshot.validate()

        let normalizedRepos = normalizeBackupRepositories(rawRepos)
        return ParsedBackup(
            format: format,
            snapshot: snapshot,
            repositoryURLs: normalizedRepos,
            catalogues: cataloguesByWork
        )
    }

    // External categories have no portable UUID. A namespaced UUIDv8 lets the native
    // restore planner recognize replays even after reordering or a local rename.
    private static func categoryID(for name: String) -> UUID {
        let key = CommunityLibraryCategories.nameKey(name).precomposedStringWithCanonicalMapping
        let seed = Data("Shiori.Mihon.Category.v1\0\(key)".utf8)
        var bytes = Array(SHA256.hash(data: seed).prefix(16))
        bytes[6] = (bytes[6] & 0x0f) | 0x80
        bytes[8] = (bytes[8] & 0x3f) | 0x80
        return UUID(uuid: (
            bytes[0], bytes[1], bytes[2], bytes[3], bytes[4], bytes[5], bytes[6], bytes[7],
            bytes[8], bytes[9], bytes[10], bytes[11], bytes[12], bytes[13], bytes[14], bytes[15]
        ))
    }

    private static func normalizeBackupRepositories(_ rawList: [String]) -> [String] {
        var result: [String] = []
        var seen: Set<String> = []
        for raw in rawList {
            var candidate = raw.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !candidate.isEmpty else { continue }
            if !candidate.lowercased().hasSuffix(".pb") && !candidate.lowercased().hasSuffix(".json") {
                candidate = candidate.replacingOccurrences(of: "/+$", with: "", options: .regularExpression) + "/index.min.json"
            }
            if let valid = try? MihonExtensionClient.validateRepositoryURL(candidate),
               seen.insert(valid.lowercased()).inserted {
                result.append(valid)
            }
        }
        return result
    }

    private static func mapMihonViewer(_ flags: Int) -> Int {
        switch flags & 0x07 {
        case 1: return 1 // Left-to-right
        case 2, 3: return 2 // Right-to-left
        case 4: return 3 // Vertical
        case 5: return 4 // Webtoon
        default: return 0
        }
    }

    private static func decodeEpochTimestamp(_ raw: Int64) -> Date? {
        guard raw > 0 else { return nil }
        let seconds: Double = raw > 10_000_000_000 ? Double(raw) / 1000.0 : Double(raw)
        guard seconds.isFinite, seconds > 0, seconds < 4_102_444_800 else { return nil } // < year 2100
        return Date(timeIntervalSince1970: seconds)
    }

    private static func sanitizeBoundedText(_ text: String, maxBytes: Int) -> String {
        let cleaned = text
            .replacingOccurrences(of: "\0", with: "")
            .trimmingCharacters(in: .whitespacesAndNewlines)
        guard !cleaned.isEmpty else { return "" }
        if cleaned.utf8.count <= maxBytes { return cleaned }
        var out = ""
        out.reserveCapacity(maxBytes)
        for ch in cleaned {
            if out.utf8.count + String(ch).utf8.count > maxBytes { break }
            out.append(ch)
        }
        return out.trimmingCharacters(in: .whitespacesAndNewlines)
    }

    // MARK: - Bounded GZIP Decompressor

    private static func gunzipBounded(_ compressed: Data, maxOutputBytes: Int) throws -> Data {
        guard !compressed.isEmpty else { throw CommunityMacBackup.Failure.invalid }
        var stream = z_stream()
        let initStatus = inflateInit2_(
            &stream,
            15 + 32, // Auto-detect GZIP / zlib header
            ZLIB_VERSION,
            Int32(MemoryLayout<z_stream>.size)
        )
        guard initStatus == Z_OK else {
            throw CommunityMacBackup.Failure.invalid
        }
        defer { inflateEnd(&stream) }

        var output = Data()
        output.reserveCapacity(min(maxOutputBytes, max(64 * 1024, compressed.count * 4)))
        let chunkSize = 64 * 1024
        var buffer = [UInt8](repeating: 0, count: chunkSize)

        try compressed.withUnsafeBytes { rawInput in
            guard let basePtr = rawInput.bindMemory(to: Bytef.self).baseAddress else {
                throw CommunityMacBackup.Failure.invalid
            }
            stream.next_in = UnsafeMutablePointer(mutating: basePtr)
            stream.avail_in = uInt(compressed.count)

            while true {
                let status: Int32 = buffer.withUnsafeMutableBufferPointer { bufPtr in
                    stream.next_out = bufPtr.baseAddress
                    stream.avail_out = uInt(chunkSize)
                    return inflate(&stream, Z_NO_FLUSH)
                }
                let produced = chunkSize - Int(stream.avail_out)
                if produced > 0 {
                    guard output.count + produced <= maxOutputBytes else {
                        throw CommunityMacBackup.Failure.tooLarge
                    }
                    output.append(buffer, count: produced)
                }
                if status == Z_STREAM_END {
                    break
                }
                if status != Z_OK {
                    throw CommunityMacBackup.Failure.invalid
                }
                if stream.avail_in == 0 && produced == 0 {
                    throw CommunityMacBackup.Failure.invalid
                }
            }
        }
        return output
    }

    // MARK: - Minimal Safe Protobuf Wire Reader

    private struct ProtoReader {
        private let bytes: [UInt8]
        private var offset: Int = 0

        init(data: Data) {
            self.bytes = Array(data)
        }

        var isAtEnd: Bool { offset >= bytes.count }

        mutating func readTag() throws -> (fieldNumber: Int, wireType: Int) {
            let raw = try readVarint()
            let field = Int(raw >> 3)
            let wire = Int(raw & 0x07)
            guard field > 0 else { throw CommunityMacBackup.Failure.invalid }
            return (field, wire)
        }

        mutating func readVarint() throws -> UInt64 {
            var result: UInt64 = 0
            var shift: UInt64 = 0
            while shift < 64 {
                guard offset < bytes.count else { throw CommunityMacBackup.Failure.invalid }
                let b = bytes[offset]
                offset += 1
                result |= UInt64(b & 0x7F) << shift
                if (b & 0x80) == 0 {
                    return result
                }
                shift += 7
            }
            // Consume up to 10th byte for negative int32/int64 sign-extended varints
            if shift == 63 {
                guard offset < bytes.count else { throw CommunityMacBackup.Failure.invalid }
                let b = bytes[offset]
                offset += 1
                if (b & 0x80) == 0 {
                    result |= UInt64(b & 0x01) << 63
                    return result
                }
            }
            throw CommunityMacBackup.Failure.invalid
        }

        mutating func readLengthDelimited() throws -> Data {
            let length = try readVarint()
            guard length <= UInt64(bytes.count - offset) else {
                throw CommunityMacBackup.Failure.invalid
            }
            let count = Int(length)
            let slice = Data(bytes[offset..<(offset + count)])
            offset += count
            return slice
        }

        mutating func readString() throws -> String {
            let data = try readLengthDelimited()
            return String(decoding: data, as: UTF8.self)
        }

        mutating func skipField(wireType: Int, depth: Int = 0) throws {
            guard depth <= 8 else { throw CommunityMacBackup.Failure.invalid }
            switch wireType {
            case 0:
                _ = try readVarint()
            case 1:
                guard offset + 8 <= bytes.count else { throw CommunityMacBackup.Failure.invalid }
                offset += 8
            case 2:
                _ = try readLengthDelimited()
            case 3:
                while true {
                    let (_, innerWire) = try readTag()
                    if innerWire == 4 { break }
                    try skipField(wireType: innerWire, depth: depth + 1)
                }
            case 5:
                guard offset + 4 <= bytes.count else { throw CommunityMacBackup.Failure.invalid }
                offset += 4
            default:
                throw CommunityMacBackup.Failure.invalid
            }
        }
    }
}
