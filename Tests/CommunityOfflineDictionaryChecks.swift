import AppKit
import Foundation
import ZIPFoundation

@main
struct CommunityOfflineDictionaryChecks {
    typealias Store = CommunityOfflineDictionary

    static func main() async throws {
        let fm = FileManager.default
        let root = fm.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try fm.createDirectory(at: root, withIntermediateDirectories: true)
        defer { try? fm.removeItem(at: root) }
        let store = Store { root }
        let first = #"[["天気","てんき","","",0,["天气",{"type":"structured-content","content":{"tag":"div","content":["weather",{"tag":"br"},{"tag":"a","href":"https://example.org","content":"climate"}]}}],1,""]]"#
        let second = #"[["Book","","","",0,[{"type":"text","text":"书"}],2,""],["絵","え","","",0,[{"type":"image","path":"ignore.png"}],3,""]]"#
        func sample(_ name: String, format: Int = 3, banks: [String]) throws -> URL {
            let folder = root.appendingPathComponent(UUID().uuidString)
            try fm.createDirectory(at: folder, withIntermediateDirectories: false)
            let index = #"{"title":"\#(name)","revision":"test","format":\#(format)}"#
            try Data(index.utf8).write(to: folder.appendingPathComponent("index.json"))
            for (offset, bank) in banks.enumerated() {
                try Data(bank.utf8).write(to: folder.appendingPathComponent("term_bank_\(offset + 1).json"))
            }
            let zip = folder.appendingPathExtension("zip")
            try fm.zipItem(at: folder, to: zip, shouldKeepParent: false, compressionMethod: .deflate)
            return zip
        }
        let zip = try sample("Reader's Dictionary", banks: [first, second])
        let book = try await store.install(from: zip)
        precondition(book.count == 2 && book.revision == "test")
        try fm.removeItem(at: zip)
        let fresh = Store { root }
        let byReading = try await fresh.lookup("てんき")
        let folded = try await fresh.lookup(" ＢＯＯＫ ")
        let noMatch = try await fresh.lookup("' OR 1=1 --")
        precondition(byReading.first?.term == "天気" && folded.first?.meaning == "书" && noMatch.isEmpty)

        let image = NSImage(size: NSSize(width: 1250, height: 220), flipped: false) { rect in
            NSColor.white.setFill()
            rect.fill()
            ("今日はいい天気です" as NSString).draw(at: NSPoint(x: 55, y: 50), withAttributes: [
                .font: NSFont.systemFont(ofSize: 84), .foregroundColor: NSColor.black
            ])
            return true
        }
        let text = try await CommunityPageOCR.recognize(image.cgImage(forProposedRect: nil, context: nil, hints: nil)!, language: .japanese)
        let range = text.range(of: "天気")!
        let selection = String(text[range])
        let results = try await fresh.lookup(selection)
        precondition(results.count == 1 && results[0].meaning == "天气\nweather\nclimate")
        var draft = CommunityVocabularyBook.Draft(kind: .vocabulary, term: selection,
            context: CommunityVocabularyBook.extractContextLine(for: selection, in: text), includeSource: false)
        results[0].fill(&draft)
        var vocabulary = CommunityVocabularyBook()
        let saved = vocabulary.save(draft)!
        precondition(saved.reading == "てんき" && saved.meaning == results[0].meaning && saved.source == nil)
        precondition(saved.context.contains("天気"))
        draft.meaning = "手写笔记"
        draft.reading = "自定义"
        results[0].fill(&draft)
        results[0].fill(&draft)
        precondition(draft.meaning == "手写笔记\n天气\nweather\nclimate" && draft.reading == "自定义")
        print("Vision: \(text) → \(selection) → \(saved.reading) / \(saved.meaning)")

        do { try await store.install(from: sample(book.title, banks: [first])); fatalError("duplicate") }
        catch Store.Failure.duplicate {}
        do { try await store.install(from: sample("broken", banks: [first, "not JSON"])); fatalError("bad bank") }
        catch Store.Failure.invalid {}
        do { try await store.install(from: sample("empty", banks: [])); fatalError("empty bank") }
        catch Store.Failure.noTerms {}
        do { try await store.install(from: sample("unsupported", format: 2, banks: [first])); fatalError("format") }
        catch Store.Failure.unsupported {}
        let valid = try sample("cancelled", banks: [first])
        let cancelled = Task {
            withUnsafeCurrentTask { $0?.cancel() }
            try await store.install(from: valid)
        }
        do { try await cancelled.value; fatalError("cancelled import") }
        catch is CancellationError {}
        let truncated = root.appendingPathComponent("truncated.zip")
        try Data(contentsOf: valid).prefix(50).write(to: truncated)
        do { try await store.install(from: truncated); fatalError("truncated ZIP") }
        catch Store.Failure.invalid {}
        let catalog = try await store.books()
        precondition(catalog == [book])
        let other = try await store.install(from: sample("second", banks: [first]))
        let multiple = try await store.lookup(selection)
        precondition(multiple.map(\.dictionary) == [book.title, other.title])
        try await store.remove(book)
        let remaining = try await fresh.lookup(selection)
        precondition(remaining.map(\.dictionary) == [other.title])
        try await store.remove(other)
        let cleared = try await fresh.lookup(selection)
        precondition(cleared.isEmpty && vocabulary.entries.first?.meaning == saved.meaning)
        print("PASS: Yomitan v3 ZIP, Vision, exact lookup, draft, persistence, validation, rollback and deletion")
    }
}
