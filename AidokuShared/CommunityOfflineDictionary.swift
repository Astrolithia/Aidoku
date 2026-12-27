import Foundation
import SQLite3
import ZIPFoundation

/// Serializes imports, lookups and deletion away from the reader's main actor.
actor CommunityOfflineDictionary {
    static let shared = CommunityOfflineDictionary { try CommunityMacStorage.root() }

    nonisolated struct Book: Identifiable, Sendable, Equatable {
        let id: String
        let title: String
        let revision: String
        let count: Int
    }

    nonisolated struct Match: Identifiable, Sendable {
        let id: Int64
        let dictionary: String
        let term: String
        let reading: String
        let meaning: String

        func fill(_ draft: inout CommunityVocabularyBook.Draft) {
            if draft.reading.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                draft.reading = reading
            }
            if draft.meaning.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                draft.meaning = meaning
            } else if !draft.meaning.contains(meaning) {
                draft.meaning += "\n" + meaning
            }
        }
    }

    nonisolated enum Failure: LocalizedError {
        case invalid, unsupported, tooLarge, noTerms, duplicate, database

        var errorDescription: String? {
            switch self {
            case .invalid: "无法读取词典。请确认 ZIP 完整，且根目录中含 index.json 和词条文件。"
            case .unsupported: "仅支持 Yomitan 格式 3 的词条词典。"
            case .tooLarge: "词典超出大小限制，请选择分卷较小的词典。"
            case .noTerms: "没有可用的文字释义。暂不支持纯图片、汉字或词频词典。"
            case .duplicate: "已有同名词典。如需替换，请先移除旧版。"
            case .database: "无法读写本机词典，请检查可用空间和文件权限。"
            }
        }
    }

    private let root: @Sendable () throws -> URL

    init(root: @escaping @Sendable () throws -> URL) { self.root = root }

    private func open() throws -> Database {
        let folder = try root()
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        return try Database(url: folder.appendingPathComponent("OfflineDictionaries-v1.sqlite"))
    }

    func books() throws -> [Book] {
        let database = try open()
        let query = try database.prepare("SELECT id, title, revision, count FROM books ORDER BY title")
        var books: [Book] = []
        while try query.next() {
            books.append(Book(id: query.text(0), title: query.text(1), revision: query.text(2), count: Int(query.integer(3))))
        }
        return books
    }

    func remove(_ book: Book) throws {
        let database = try open()
        try database.prepare("DELETE FROM books WHERE id = ?").execute([book.id])
    }

    func lookup(_ term: String) throws -> [Match] {
        guard term.count <= 300 else { return [] }
        let key = CommunityVocabularyBook.normalizedTermKey(term)
        guard !key.isEmpty else { return [] }
        let database = try open()
        let query = try database.prepare("""
            SELECT t.rowid, b.title, t.term, t.reading, t.meaning
            FROM terms AS t JOIN books AS b ON b.id = t.book
            WHERE t.termKey = ?1 OR t.readingKey = ?1
            ORDER BY (t.termKey = ?1) DESC, t.rowid LIMIT 50
            """)
        try query.bind([key])
        var results: [Match] = []
        while try query.next() {
            results.append(Match(id: query.integer(0), dictionary: query.text(1), term: query.text(2),
                                 reading: query.text(3), meaning: query.text(4)))
        }
        return results
    }

    private nonisolated struct Index: Decodable {
        let title: String
        let revision: String
        let format: Int?
        let version: Int?
    }

    @discardableResult
    func install(from url: URL) throws -> Book {
        let access = url.startAccessingSecurityScopedResource()
        defer { if access { url.stopAccessingSecurityScopedResource() } }
        guard let archive = try? Archive(url: url, accessMode: .read, pathEncoding: nil) else { throw Failure.invalid }
        var index: Entry?
        var banks: [Int: Entry] = [:]
        var remaining = 1024 * 1024 * 1024
        for (offset, entry) in archive.enumerated() {
            try Task.checkCancellation()
            guard offset < 100_000 else { throw Failure.tooLarge }
            if entry.path == "index.json" {
                guard index == nil, entry.type == .file else { throw Failure.invalid }
                index = entry
            } else if entry.path.hasPrefix("term_bank_"), entry.path.hasSuffix(".json") {
                let suffix = entry.path.dropFirst("term_bank_".count).dropLast(".json".count)
                guard let number = Int(suffix), number > 0, String(number) == suffix,
                      banks[number] == nil, entry.type == .file else { throw Failure.invalid }
                guard entry.uncompressedSize <= 32 * 1024 * 1024,
                      entry.uncompressedSize <= UInt64(remaining) else { throw Failure.tooLarge }
                remaining -= Int(entry.uncompressedSize)
                banks[number] = entry
            }
        }
        guard let index else { throw Failure.invalid }
        let data = try read(index, from: archive, limit: 1024 * 1024)
        guard let metadata = try? JSONDecoder().decode(Index.self, from: data) else { throw Failure.invalid }
        guard (metadata.format ?? metadata.version) == 3 else { throw Failure.unsupported }
        let title = metadata.title.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !title.isEmpty, title.count <= 256, metadata.revision.count <= 256 else { throw Failure.invalid }
        guard !banks.isEmpty else { throw Failure.noTerms }
        let database = try open()
        let existing = try database.prepare("SELECT 1 FROM books WHERE title = ?")
        try existing.bind([title])
        guard try !existing.next() else { throw Failure.duplicate }

        // One transaction for all banks. A corrupt late bank must never leave a partial dictionary.
        let id = UUID().uuidString
        try database.run("BEGIN IMMEDIATE")
        do {
            try database.prepare("INSERT INTO books VALUES (?, ?, ?, 0)").execute([id, title, metadata.revision])
            let insert = try database.prepare("INSERT INTO terms VALUES (?, ?, ?, ?, ?, ?)")
            var count = 0
            for number in 1...banks.count {
                try Task.checkCancellation()
                guard let bank = banks[number] else { throw Failure.invalid }
                count += try autoreleasepool {
                    let bytes = try read(bank, from: archive, limit: 32 * 1024 * 1024)
                    guard let rows = try? JSONSerialization.jsonObject(with: bytes) as? [[Any]] else { throw Failure.invalid }
                    return try importRows(rows, book: id, insert: insert)
                }
            }
            guard count > 0 else { throw Failure.noTerms }
            try database.prepare("UPDATE books SET count = ? WHERE id = ?").execute([String(count), id])
            try Task.checkCancellation()
            try database.run("COMMIT")
            return Book(id: id, title: title, revision: metadata.revision, count: count)
        } catch {
            try? database.run("ROLLBACK")
            throw error
        }
    }

    // Only consume known JSON members, never extract archive paths, assets or links to disk.
    private func read(_ entry: Entry, from archive: Archive, limit: Int) throws -> Data {
        guard entry.uncompressedSize <= UInt64(limit) else { throw Failure.tooLarge }
        var data = Data()
        do {
            let checksum = try archive.extract(entry) { chunk in
                try Task.checkCancellation()
                guard chunk.count <= Int(entry.uncompressedSize) - data.count else { throw Failure.invalid }
                data.append(chunk)
            }
            guard checksum == entry.checksum, data.count == Int(entry.uncompressedSize) else { throw Failure.invalid }
        } catch is CancellationError { throw CancellationError() }
        catch { throw Failure.invalid }
        return data
    }

    private func importRows(_ rows: [[Any]], book: String, insert: Statement) throws -> Int {
        var count = 0
        for row in rows {
            try Task.checkCancellation()
            guard row.count == 8, let term = row[0] as? String, let reading = row[1] as? String,
                  let definitions = row[5] as? [Any] else { throw Failure.invalid }
            let key = CommunityVocabularyBook.normalizedTermKey(term)
            guard !key.isEmpty, term.count <= 300, reading.count <= 300 else { continue }
            let meaning = definitions.map { plainText($0) }
                .flatMap { $0.split(whereSeparator: \.isNewline) }
                .map { $0.trimmingCharacters(in: .whitespaces) }
                .filter { !$0.isEmpty }.joined(separator: "\n")
            guard !meaning.isEmpty else { continue }
            try insert.execute([book, key, CommunityVocabularyBook.normalizedTermKey(reading),
                                term, reading, String(meaning.prefix(4000))])
            count += 1
        }
        return count
    }

    private func plainText(_ node: Any, depth: Int = 0) -> String {
        guard depth < 40 else { return "" }
        if let text = node as? String { return text }
        if let children = node as? [Any] { return children.map { plainText($0, depth: depth + 1) }.joined() }
        guard let object = node as? [String: Any] else { return "" }
        if object["type"] as? String == "text" { return object["text"] as? String ?? "" }
        let tag = object["tag"] as? String ?? ""
        if tag == "br" { return "\n" }
        guard let contents = object["content"] else { return "" }
        let value = plainText(contents, depth: depth + 1)
        switch tag {
        case "li", "div", "p", "tr": return "\n" + value + "\n"
        case "td", "th": return value + " "
        default: return value
        }
    }
}

private extension CommunityOfflineDictionary {
    nonisolated final class Database {
        private let handle: OpaquePointer

        init(url: URL) throws {
            var pointer: OpaquePointer?
            guard sqlite3_open(url.path, &pointer) == SQLITE_OK, let pointer else {
                sqlite3_close(pointer)
                throw Failure.database
            }
            handle = pointer
            try run("""
                PRAGMA foreign_keys = ON;
                PRAGMA auto_vacuum = FULL;
                CREATE TABLE IF NOT EXISTS books (id TEXT PRIMARY KEY, title TEXT UNIQUE, revision TEXT, count INTEGER);
                CREATE TABLE IF NOT EXISTS terms (
                    book TEXT REFERENCES books(id) ON DELETE CASCADE, termKey TEXT, readingKey TEXT,
                    term TEXT, reading TEXT, meaning TEXT
                );
                CREATE INDEX IF NOT EXISTS byTerm ON terms(termKey);
                CREATE INDEX IF NOT EXISTS byReading ON terms(readingKey);
                CREATE INDEX IF NOT EXISTS byBook ON terms(book);
                """)
        }

        deinit { sqlite3_close_v2(handle) }

        func run(_ sql: String) throws {
            guard sqlite3_exec(handle, sql, nil, nil, nil) == SQLITE_OK else { throw Failure.database }
        }

        func prepare(_ sql: String) throws -> Statement {
            var statement: OpaquePointer?
            guard sqlite3_prepare_v2(handle, sql, -1, &statement, nil) == SQLITE_OK,
                  let statement else { throw Failure.database }
            return Statement(statement)
        }
    }

    nonisolated final class Statement {
        private let handle: OpaquePointer
        init(_ handle: OpaquePointer) { self.handle = handle }
        deinit { sqlite3_finalize(handle) }

        func bind(_ values: [String]) throws {
            let transient = unsafeBitCast(-1, to: sqlite3_destructor_type.self)
            for (offset, value) in values.enumerated() {
                guard !value.utf8.contains(0) else { throw Failure.invalid }
                guard sqlite3_bind_text(handle, Int32(offset + 1), value, -1, transient) == SQLITE_OK else {
                    throw Failure.database
                }
            }
        }

        func execute(_ values: [String]) throws {
            try bind(values)
            guard try !next(), sqlite3_reset(handle) == SQLITE_OK else { throw Failure.database }
        }

        func next() throws -> Bool {
            switch sqlite3_step(handle) {
            case SQLITE_ROW: true
            case SQLITE_DONE: false
            default: throw Failure.database
            }
        }

        func text(_ column: Int32) -> String { String(cString: sqlite3_column_text(handle, column)) }
        func integer(_ column: Int32) -> Int64 { sqlite3_column_int64(handle, column) }
    }
}
