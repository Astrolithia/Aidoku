import Combine
import Foundation

@MainActor
final class CommunityVocabularyStore: ObservableObject {
    static let shared = CommunityVocabularyStore()

    @Published private(set) var book = CommunityVocabularyBook()
    @Published private(set) var error: String?
    private var unreadable = false

    private static func file() throws -> URL {
        try CommunityMacStorage.root().appendingPathComponent("VocabularyNotes-v1.json")
    }

    private static func encoder() -> JSONEncoder {
        let encoder = JSONEncoder()
        encoder.dateEncodingStrategy = .iso8601
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
        return encoder
    }

    private static func decoder() -> JSONDecoder {
        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .iso8601
        return decoder
    }

    private init() {
        reload()
    }

    func reload() {
        do {
            let data = try Data(contentsOf: Self.file())
            book = try Self.decoder().decode(CommunityVocabularyBook.self, from: data)
            unreadable = false
            error = nil
        } catch let failure as CocoaError where failure.code == .fileReadNoSuchFile {
            book = CommunityVocabularyBook()
            unreadable = false
            error = nil
        } catch {
            unreadable = true
            self.error = "无法读取生词与笔记文件，已暂停写入，原文件未覆盖。"
        }
    }

    private func persist(_ next: CommunityVocabularyBook) throws {
        let file = try Self.file()
        try FileManager.default.createDirectory(at: file.deletingLastPathComponent(), withIntermediateDirectories: true)
        try Self.encoder().encode(next).write(to: file, options: .atomic)
    }

    @discardableResult
    func save(_ draft: CommunityVocabularyBook.Draft) -> CommunityVocabularyBook.Entry? {
        guard !unreadable else {
            error = "原文件无法读取，已暂停写入以避免覆盖旧数据。"
            return nil
        }
        var next = book
        guard let saved = next.save(draft) else { return nil }
        do {
            try persist(next)
            book = next
            error = nil
            return saved
        } catch {
            self.error = "保存失败，请稍后重试。"
            return nil
        }
    }

    func remove(id: UUID) {
        guard !unreadable else {
            error = "原文件无法读取，已暂停修改。"
            return
        }
        var next = book
        guard next.remove(id: id) else { return }
        do {
            try persist(next)
            book = next
            error = nil
        } catch {
            self.error = "删除失败，已保留原记录。"
        }
    }

    func removeAll() {
        let empty = CommunityVocabularyBook()
        do {
            try persist(empty)
            book = empty
            unreadable = false
            error = nil
        } catch {
            self.error = "清空失败，已保留原记录。"
        }
    }
}
