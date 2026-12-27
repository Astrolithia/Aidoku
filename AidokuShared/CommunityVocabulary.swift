import CryptoKit
import Foundation

nonisolated struct CommunityVocabularyBook: Codable, Equatable, Sendable {
    enum Kind: String, Codable, CaseIterable, Sendable {
        case vocabulary
        case note

        var title: String {
            switch self {
            case .vocabulary: "生词"
            case .note: "笔记"
            }
        }

        var systemImage: String {
            switch self {
            case .vocabulary: "character.book.closed"
            case .note: "note.text"
            }
        }
    }

    enum Filter: String, CaseIterable, Sendable {
        case all
        case vocabulary
        case note

        var title: String {
            switch self {
            case .all: "全部"
            case .vocabulary: "生词"
            case .note: "笔记"
            }
        }
    }

    enum ExportFormat: String, CaseIterable, Identifiable, Sendable {
        case tsv
        case csv
        case markdown

        var id: String { rawValue }

        var title: String {
            switch self {
            case .tsv: "TSV（Anki 制表符）"
            case .csv: "CSV（表格）"
            case .markdown: "Markdown（阅读笔记）"
            }
        }

        var fileExtension: String {
            switch self {
            case .tsv: "tsv"
            case .csv: "csv"
            case .markdown: "md"
            }
        }
    }

    struct Source: Codable, Equatable, Hashable, Sendable {
        var workKey: String?
        var workTitle: String
        var chapterTitle: String
        var pageNumber: Int?

        init(workKey: String? = nil, workTitle: String, chapterTitle: String = "", pageNumber: Int? = nil) {
            self.workKey = workKey.flatMap { value in
                let trimmed = value.trimmingCharacters(in: .whitespacesAndNewlines)
                return trimmed.isEmpty ? nil : String(trimmed.prefix(128))
            }
            self.workTitle = CommunityVocabularyBook.cleanSingleLine(workTitle, limit: 300)
            self.chapterTitle = CommunityVocabularyBook.cleanSingleLine(chapterTitle, limit: 300)
            self.pageNumber = pageNumber.flatMap { $0 >= 1 ? $0 : nil }
        }

        var isEmpty: Bool {
            workTitle.isEmpty && chapterTitle.isEmpty && pageNumber == nil
        }

        var formattedCitation: String {
            var parts: [String] = []
            if !workTitle.isEmpty { parts.append(workTitle) }
            if !chapterTitle.isEmpty { parts.append(chapterTitle) }
            if let pageNumber { parts.append("第 \(pageNumber) 页") }
            return parts.joined(separator: " · ")
        }
    }

    struct Entry: Identifiable, Codable, Equatable, Sendable {
        let id: UUID
        var kind: Kind
        var term: String
        var reading: String
        var meaning: String
        var context: String
        var language: String
        var source: Source?
        var createdAt: Date
        var updatedAt: Date

        init(
            id: UUID = UUID(),
            kind: Kind,
            term: String,
            reading: String = "",
            meaning: String = "",
            context: String = "",
            language: String = "",
            source: Source? = nil,
            createdAt: Date = .now,
            updatedAt: Date? = nil
        ) {
            self.id = id
            self.kind = kind
            self.term = CommunityVocabularyBook.cleanSingleLine(term, limit: 300)
            self.reading = CommunityVocabularyBook.cleanSingleLine(reading, limit: 200)
            self.meaning = CommunityVocabularyBook.cleanMultiline(meaning, limit: 4_000)
            self.context = CommunityVocabularyBook.cleanMultiline(context, limit: 2_000)
            self.language = CommunityVocabularyBook.cleanSingleLine(language, limit: 40)
            if let source, !source.isEmpty {
                self.source = source
            } else {
                self.source = nil
            }
            self.createdAt = createdAt
            self.updatedAt = updatedAt ?? createdAt
        }
    }

    struct Draft: Equatable, Sendable {
        var existingID: UUID?
        var kind: Kind
        var term: String
        var reading: String
        var meaning: String
        var context: String
        var language: String
        var source: Source?
        var includeSource: Bool

        init(
            existingID: UUID? = nil,
            kind: Kind = .vocabulary,
            term: String = "",
            reading: String = "",
            meaning: String = "",
            context: String = "",
            language: String = "",
            source: Source? = nil,
            includeSource: Bool = true
        ) {
            self.existingID = existingID
            self.kind = kind
            self.term = term
            self.reading = reading
            self.meaning = meaning
            self.context = context
            self.language = language
            self.source = source
            self.includeSource = includeSource && source != nil
        }

        init(entry: Entry) {
            self.existingID = entry.id
            self.kind = entry.kind
            self.term = entry.term
            self.reading = entry.reading
            self.meaning = entry.meaning
            self.context = entry.context
            self.language = entry.language
            self.source = entry.source
            self.includeSource = entry.source != nil
        }

        var normalizedTerm: String {
            CommunityVocabularyBook.cleanSingleLine(term, limit: 300)
        }

        var isValid: Bool { !normalizedTerm.isEmpty }
    }

    struct WorkOption: Identifiable, Equatable, Sendable {
        let id: String
        let title: String
        let count: Int
    }

    static let currentVersion = 1

    var version: Int = currentVersion
    private(set) var entries: [Entry] = []

    init(entries: [Entry] = []) {
        self.version = Self.currentVersion
        self.entries = Self.sorted(entries)
    }

    /// Hash source + work key so local filesystem paths are never persisted or exported.
    static func opaqueWorkKey(sourceID: String, mangaKey: String) -> String {
        let digest = SHA256.hash(data: Data("\(sourceID)\0\(mangaKey)".utf8))
        return digest.map { String(format: "%02x", $0) }.joined()
    }

    static func cleanSingleLine(_ raw: String, limit: Int) -> String {
        let parts = raw
            .replacingOccurrences(of: "\r\n", with: "\n")
            .replacingOccurrences(of: "\r", with: "\n")
            .components(separatedBy: .whitespacesAndNewlines)
            .filter { !$0.isEmpty }
        let joined = parts.joined(separator: " ")
        return String(joined.prefix(limit))
    }

    static func cleanMultiline(_ raw: String, limit: Int) -> String {
        let normalized = raw
            .replacingOccurrences(of: "\r\n", with: "\n")
            .replacingOccurrences(of: "\r", with: "\n")
            .trimmingCharacters(in: .whitespacesAndNewlines)
        return String(normalized.prefix(limit))
    }

    static func normalizedTermKey(_ raw: String) -> String {
        cleanSingleLine(raw, limit: 300)
            .folding(options: [.caseInsensitive, .widthInsensitive], locale: nil)
    }

    /// Extract the surrounding OCR line containing the selected term.
    /// Returns empty when the line is identical to the term to avoid redundant duplication.
    static func extractContextLine(for selection: String, in fullText: String) -> String {
        let term = cleanSingleLine(selection, limit: 300)
        guard !term.isEmpty else { return "" }
        let normalizedFull = fullText
            .replacingOccurrences(of: "\r\n", with: "\n")
            .replacingOccurrences(of: "\r", with: "\n")
        let lines = normalizedFull
            .split(separator: "\n", omittingEmptySubsequences: true)
            .map { cleanSingleLine(String($0), limit: 500) }
            .filter { !$0.isEmpty }
        if let exact = lines.first(where: { $0.contains(term) }) {
            return exact == term ? "" : exact
        }
        if let folded = lines.first(where: { $0.localizedCaseInsensitiveContains(term) }) {
            return normalizedTermKey(folded) == normalizedTermKey(term) ? "" : folded
        }
        return ""
    }

    @discardableResult
    mutating func save(_ draft: Draft, now: Date = .now) -> Entry? {
        let cleanedTerm = draft.normalizedTerm
        guard !cleanedTerm.isEmpty else { return nil }
        let effectiveSource = draft.includeSource ? draft.source : nil

        if let existingID = draft.existingID, let index = entries.firstIndex(where: { $0.id == existingID }) {
            var updated = entries[index]
            updated.kind = draft.kind
            updated.term = cleanedTerm
            updated.reading = Self.cleanSingleLine(draft.reading, limit: 200)
            updated.meaning = Self.cleanMultiline(draft.meaning, limit: 4_000)
            updated.context = Self.cleanMultiline(draft.context, limit: 2_000)
            updated.language = Self.cleanSingleLine(draft.language, limit: 40)
            updated.source = effectiveSource.flatMap { $0.isEmpty ? nil : $0 }
            updated.updatedAt = now
            entries[index] = updated
            entries = Self.sorted(entries)
            return updated
        }

        let created = Entry(
            kind: draft.kind,
            term: cleanedTerm,
            reading: draft.reading,
            meaning: draft.meaning,
            context: draft.context,
            language: draft.language,
            source: effectiveSource,
            createdAt: now,
            updatedAt: now
        )
        entries.append(created)
        entries = Self.sorted(entries)
        return created
    }

    @discardableResult
    mutating func remove(id: UUID) -> Bool {
        let before = entries.count
        entries.removeAll { $0.id == id }
        return entries.count != before
    }

    mutating func removeAll() {
        entries.removeAll()
    }

    func existingDuplicate(for term: String, kind: Kind = .vocabulary, excluding id: UUID? = nil) -> Entry? {
        let target = Self.normalizedTermKey(term)
        guard !target.isEmpty else { return nil }
        return entries.first { entry in
            entry.kind == kind && entry.id != id && Self.normalizedTermKey(entry.term) == target
        }
    }

    func workOptions() -> [WorkOption] {
        var counts: [String: (title: String, count: Int)] = [:]
        for entry in entries {
            guard let source = entry.source, !source.workTitle.isEmpty else { continue }
            let key = source.workKey ?? "title:\(source.workTitle)"
            var current = counts[key] ?? (title: source.workTitle, count: 0)
            current.count += 1
            counts[key] = current
        }
        return counts.map { WorkOption(id: $0.key, title: $0.value.title, count: $0.value.count) }
            .sorted { lhs, rhs in
                if lhs.count != rhs.count { return lhs.count > rhs.count }
                let cmp = lhs.title.localizedStandardCompare(rhs.title)
                return cmp == .orderedSame ? lhs.id < rhs.id : cmp == .orderedAscending
            }
    }

    func filtered(filter: Filter = .all, workID: String? = nil, query: String = "") -> [Entry] {
        let trimmedQuery = query.trimmingCharacters(in: .whitespacesAndNewlines)
        return entries.filter { entry in
            switch filter {
            case .all: break
            case .vocabulary: guard entry.kind == .vocabulary else { return false }
            case .note: guard entry.kind == .note else { return false }
            }

            if let workID {
                guard let source = entry.source, !source.workTitle.isEmpty else { return false }
                let entryWorkID = source.workKey ?? "title:\(source.workTitle)"
                guard entryWorkID == workID else { return false }
            }

            guard !trimmedQuery.isEmpty else { return true }
            return entry.term.localizedCaseInsensitiveContains(trimmedQuery)
                || entry.reading.localizedCaseInsensitiveContains(trimmedQuery)
                || entry.meaning.localizedCaseInsensitiveContains(trimmedQuery)
                || entry.context.localizedCaseInsensitiveContains(trimmedQuery)
                || entry.language.localizedCaseInsensitiveContains(trimmedQuery)
                || (entry.source?.workTitle.localizedCaseInsensitiveContains(trimmedQuery) ?? false)
                || (entry.source?.chapterTitle.localizedCaseInsensitiveContains(trimmedQuery) ?? false)
        }
    }

    var vocabularyCount: Int { entries.filter { $0.kind == .vocabulary }.count }
    var noteCount: Int { entries.filter { $0.kind == .note }.count }

    static func export(_ entries: [Entry], format: ExportFormat, exportedAt: Date = .now) -> String {
        switch format {
        case .tsv: exportTSV(entries)
        case .csv: exportCSV(entries)
        case .markdown: exportMarkdown(entries, exportedAt: exportedAt)
        }
    }

    static func suggestedFilename(format: ExportFormat, date: Date = .now) -> String {
        let formatter = DateFormatter()
        formatter.locale = Locale(identifier: "en_US_POSIX")
        formatter.timeZone = .current
        formatter.dateFormat = "yyyy-MM-dd"
        return "shiori-vocabulary_\(formatter.string(from: date)).\(format.fileExtension)"
    }

    private static let exportHeaders = ["词条", "读音", "释义", "上下文", "出处", "类型", "语言", "记录时间"]

    private static func exportTimestamp(_ date: Date) -> String {
        let formatter = ISO8601DateFormatter()
        formatter.formatOptions = [.withInternetDateTime]
        return formatter.string(from: date)
    }

    private static func rowFields(for entry: Entry) -> [String] {
        [
            entry.term,
            entry.reading,
            entry.meaning,
            entry.context,
            entry.source?.formattedCitation ?? "",
            entry.kind.title,
            entry.language,
            exportTimestamp(entry.createdAt)
        ]
    }

    private static func exportTSV(_ entries: [Entry]) -> String {
        var lines = [exportHeaders.joined(separator: "\t")]
        for entry in entries {
            let cells = rowFields(for: entry).map { cell in
                cell
                    .replacingOccurrences(of: "\t", with: " ")
                    .replacingOccurrences(of: "\r\n", with: " ")
                    .replacingOccurrences(of: "\r", with: " ")
                    .replacingOccurrences(of: "\n", with: " ")
            }
            lines.append(cells.joined(separator: "\t"))
        }
        return lines.joined(separator: "\n") + "\n"
    }

    private static func exportCSV(_ entries: [Entry]) -> String {
        var lines = [exportHeaders.map(csvCell).joined(separator: ",")]
        for entry in entries {
            let cells = rowFields(for: entry).map(csvCell)
            lines.append(cells.joined(separator: ","))
        }
        return lines.joined(separator: "\n") + "\n"
    }

    private static func csvCell(_ raw: String) -> String {
        let normalized = raw
            .replacingOccurrences(of: "\r\n", with: "\n")
            .replacingOccurrences(of: "\r", with: "\n")
        if normalized.contains(",") || normalized.contains("\"") || normalized.contains("\n") {
            return "\"" + normalized.replacingOccurrences(of: "\"", with: "\"\"") + "\""
        }
        return normalized
    }

    private static func exportMarkdown(_ entries: [Entry], exportedAt: Date) -> String {
        var lines: [String] = [
            "# Shiori 生词本与阅读笔记",
            "",
            "- 导出时间：\(exportTimestamp(exportedAt))",
            "- 条目数量：\(entries.count)",
            ""
        ]

        for (index, entry) in entries.enumerated() {
            let heading = entry.reading.isEmpty
                ? "## \(index + 1). \(entry.term)"
                : "## \(index + 1). \(entry.term)（\(entry.reading)）"
            lines.append(heading)

            var meta = entry.kind.title
            if !entry.language.isEmpty { meta += " · \(entry.language)" }
            lines.append("- **类型**：\(meta)")

            if !entry.meaning.isEmpty {
                let singleMeaning = entry.meaning.replacingOccurrences(of: "\n", with: "\n  ")
                lines.append("- **\(entry.kind == .vocabulary ? "释义" : "内容")**：\(singleMeaning)")
            }
            if let citation = entry.source?.formattedCitation, !citation.isEmpty {
                lines.append("- **出处**：\(citation)")
            }
            lines.append("- **记录时间**：\(exportTimestamp(entry.createdAt))")

            if !entry.context.isEmpty {
                lines.append("")
                for contextLine in entry.context.split(separator: "\n", omittingEmptySubsequences: false) {
                    lines.append("> \(contextLine)")
                }
            }
            lines.append("")
        }

        return lines.joined(separator: "\n")
    }

    private static func sorted(_ entries: [Entry]) -> [Entry] {
        entries.sorted { lhs, rhs in
            if lhs.updatedAt != rhs.updatedAt { return lhs.updatedAt > rhs.updatedAt }
            if lhs.createdAt != rhs.createdAt { return lhs.createdAt > rhs.createdAt }
            return lhs.id.uuidString < rhs.id.uuidString
        }
    }
}
