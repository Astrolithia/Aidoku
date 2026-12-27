import Foundation

@main
struct CommunityVocabularyChecks {
    typealias Book = CommunityVocabularyBook

    static func main() throws {
        var book = Book()
        let baseDate = Date(timeIntervalSince1970: 1_766_800_000)

        // 1. Reject blank / whitespace-only drafts.
        precondition(book.save(.init(kind: .vocabulary, term: "   \n\t  "), now: baseDate) == nil)
        precondition(book.entries.isEmpty)

        // 2. Opaque work key never leaks local filesystem paths.
        let privateLocalPath = "/Users/secret/Documents/PrivateManga/vol1.cbz"
        let opaqueKey = Book.opaqueWorkKey(sourceID: "local-comic", mangaKey: privateLocalPath)
        precondition(!opaqueKey.contains("secret") && !opaqueKey.contains("vol1.cbz") && opaqueKey.count == 64)

        let sourceA = Book.Source(
            workKey: opaqueKey,
            workTitle: "  葬送的芙莉莲  ",
            chapterTitle: "第 1 话 · 冒险的终点",
            pageNumber: 7
        )
        precondition(sourceA.formattedCitation == "葬送的芙莉莲 · 第 1 话 · 冒险的终点 · 第 7 页")

        // 3. OCR context line extraction.
        let ocrPage = "第一章\n冒険が始まる！\nApple"
        precondition(Book.extractContextLine(for: "冒険", in: ocrPage) == "冒険が始まる！")
        precondition(Book.extractContextLine(for: "Apple", in: ocrPage).isEmpty)
        precondition(Book.extractContextLine(for: "apple", in: ocrPage).isEmpty)
        precondition(Book.extractContextLine(for: "始ま", in: ocrPage) == "冒険が始まる！")

        // 4. Add vocabulary entry with source.
        guard let first = book.save(.init(
            kind: .vocabulary,
            term: "  冒険 \n",
            reading: " ぼうけん ",
            meaning: "冒险\n旅程",
            context: "冒険が始まる！",
            language: "日文",
            source: sourceA,
            includeSource: true
        ), now: baseDate) else {
            fatalError("Expected vocabulary entry to save")
        }
        precondition(first.term == "冒険")
        precondition(first.reading == "ぼうけん")
        precondition(first.meaning == "冒险\n旅程")
        precondition(first.source?.pageNumber == 7)

        // 5. Incognito draft (includeSource == false) omits source citation.
        guard let privateNote = book.save(.init(
            kind: .note,
            term: "伏笔记录",
            meaning: "此处呼应开篇对话，注意「约定, \"十年\"」",
            context: "第一行\n第二行\t带制表符",
            language: "简体中文",
            source: sourceA,
            includeSource: false
        ), now: baseDate.addingTimeInterval(60)) else {
            fatalError("Expected note entry to save")
        }
        precondition(privateNote.source == nil)
        precondition(book.entries.map(\.id) == [privateNote.id, first.id])

        // 6. Duplicate detection (case & width insensitive, excludes self and notes).
        let sourceB = Book.Source(workKey: Book.opaqueWorkKey(sourceID: "demo", mangaKey: "m2"), workTitle: "English Comic", chapterTitle: "Ch. 3", pageNumber: 12)
        guard let eng = book.save(.init(
            kind: .vocabulary,
            term: "Ephemeral",
            reading: "/ɪˈfem.ər.əl/",
            meaning: "短暂的, 朝生暮死的",
            context: "An \"ephemeral\" moment.",
            language: "英文",
            source: sourceB,
            includeSource: true
        ), now: baseDate.addingTimeInterval(120)) else {
            fatalError("Expected English entry to save")
        }
        precondition(book.existingDuplicate(for: "ephemeral", kind: .vocabulary)?.id == eng.id)
        precondition(book.existingDuplicate(for: "ＥＰＨＥＭＥＲＡＬ", kind: .vocabulary)?.id == eng.id)
        precondition(book.existingDuplicate(for: "ephemeral", kind: .vocabulary, excluding: eng.id) == nil)
        precondition(book.existingDuplicate(for: "伏笔记录", kind: .vocabulary) == nil)

        // 7. Update existing entry preserves createdAt and refreshes updatedAt & ordering.
        var editDraft = Book.Draft(entry: first)
        editDraft.meaning = "冒险；探险"
        guard let updatedFirst = book.save(editDraft, now: baseDate.addingTimeInterval(300)) else {
            fatalError("Expected update to succeed")
        }
        precondition(updatedFirst.id == first.id)
        precondition(updatedFirst.createdAt == first.createdAt)
        precondition(updatedFirst.updatedAt == baseDate.addingTimeInterval(300))
        precondition(book.entries.first?.id == first.id)

        // 8. Filtering, work options, and search.
        precondition(book.vocabularyCount == 2 && book.noteCount == 1)
        precondition(book.filtered(filter: .vocabulary).count == 2)
        precondition(book.filtered(filter: .note).count == 1)
        precondition(book.filtered(workID: opaqueKey).map(\.id) == [first.id])
        precondition(book.filtered(query: "ぼうけん").map(\.id) == [first.id])
        precondition(book.filtered(query: "芙莉莲").map(\.id) == [first.id])
        precondition(book.filtered(query: "短暂的").map(\.id) == [eng.id])
        precondition(book.workOptions().count == 2)

        // 9. JSON round-trip & path hygiene check.
        let encoder = JSONEncoder()
        encoder.dateEncodingStrategy = .iso8601
        let data = try encoder.encode(book)
        let jsonText = String(decoding: data, as: UTF8.self)
        precondition(!jsonText.contains(privateLocalPath))
        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .iso8601
        let decoded = try decoder.decode(Book.self, from: data)
        precondition(decoded == book)

        // 10. Export TSV (Anki): strict 8 columns per line, no unescaped tabs/newlines.
        let tsv = Book.export(book.entries, format: .tsv, exportedAt: baseDate)
        let tsvLines = tsv.split(separator: "\n", omittingEmptySubsequences: true)
        precondition(tsvLines.count == 4, "Expected header + 3 rows, got \(tsvLines.count)")
        for line in tsvLines {
            let cols = line.split(separator: "\t", omittingEmptySubsequences: false)
            precondition(cols.count == 8, "Expected 8 TSV columns, got \(cols.count): \(line)")
        }
        precondition(!tsv.contains(privateLocalPath))

        // 11. Export CSV (RFC 4180): quotes commas, double quotes, and newlines properly.
        let csv = Book.export(book.entries, format: .csv, exportedAt: baseDate)
        precondition(csv.contains("\"短暂的, 朝生暮死的\""))
        precondition(csv.contains("\"An \"\"ephemeral\"\" moment.\""))
        precondition(csv.contains("\"第一行\n第二行\t带制表符\""))

        // 12. Export Markdown: headings, readings, citations, multiline blockquotes.
        let md = Book.export(book.entries, format: .markdown, exportedAt: baseDate)
        precondition(md.contains("# Shiori 生词本与阅读笔记"))
        precondition(md.contains("## 1. 冒険（ぼうけん）"))
        precondition(md.contains("- **出处**：葬送的芙莉莲 · 第 1 话 · 冒险的终点 · 第 7 页"))
        precondition(md.contains("> 第一行\n> 第二行\t带制表符"))

        // 13. Removal and clear.
        precondition(book.remove(id: eng.id))
        precondition(!book.remove(id: eng.id))
        precondition(book.entries.count == 2)
        book.removeAll()
        precondition(book.entries.isEmpty)

        print("PASS: vocabulary & notes CRUD, duplicates, OCR context, privacy/path hygiene, filtering, JSON, TSV/CSV/Markdown exports")
    }
}
