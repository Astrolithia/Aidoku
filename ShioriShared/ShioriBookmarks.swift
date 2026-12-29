import Combine
import CryptoKit
import Foundation

/// Represents both local reader bookmarks (manga page or novel UTF-16/character offset)
/// and M5 Shiori Server asset-versioned remote bookmarks.
nonisolated struct ShioriBookmarkItem: Codable, Equatable, Hashable, Identifiable, Sendable {
    let id: UUID
    let sourceID: String
    let bookKey: String
    let chapterKey: String
    let format: OPDSAcquisition.Format
    let page: Int
    let textOffset: Int
    var label: String
    var excerpt: String
    let createdAt: Date
    var remoteID: String?
    var editionVersion: Int?

    init(
        id: UUID = UUID(),
        sourceID: String,
        bookKey: String,
        chapterKey: String,
        format: OPDSAcquisition.Format,
        page: Int = 0,
        textOffset: Int = 0,
        label: String = "",
        excerpt: String = "",
        createdAt: Date = Date(),
        remoteID: String? = nil,
        editionVersion: Int? = nil
    ) {
        self.id = id
        self.sourceID = sourceID
        self.bookKey = bookKey
        self.chapterKey = chapterKey
        self.format = format
        self.page = max(0, page)
        self.textOffset = max(0, textOffset)
        self.label = String(label.trimmingCharacters(in: .whitespacesAndNewlines).prefix(120))
        self.excerpt = String(excerpt.trimmingCharacters(in: .whitespacesAndNewlines).prefix(240))
        self.createdAt = createdAt
        self.remoteID = remoteID
        self.editionVersion = editionVersion
    }

    var displayLocator: String {
        switch format {
        case .cbz:
            return "第 \(page + 1) 页"
        case .epub:
            return "字符 \(textOffset.formatted())"
        }
    }
}

nonisolated enum ShioriRemoteBookmarks {
    enum Failure: LocalizedError, Equatable {
        case invalidEndpoint
        case invalidResponse
        case versionConflict
        case permission
        case privacy

        var errorDescription: String? {
            switch self {
            case .invalidEndpoint:
                return "无效的书籍标识，无法访问服务端书签。"
            case .invalidResponse:
                return "服务器返回的书签数据格式无效。"
            case .versionConflict:
                return "服务端书籍文件版本已变更或书签数量已达上限（200 条）。"
            case .permission:
                return "当前设备令牌没有写入权限，无法新增或删除服务端书签。"
            case .privacy:
                return "无痕阅读期间暂停同步或写入书签。"
            }
        }
    }

    struct RemoteItem: Decodable, Equatable, Identifiable, Sendable {
        let id: String
        let book_id: String
        let asset_version: Int
        let format: OPDSAcquisition.Format
        let page: Int
        let text_offset: Int?
        let label: String?
        let excerpt: String?
        let created_at: Int64

        var resolvedTextOffset: Int { text_offset ?? 0 }

        func isValid(for edition: ShioriBookEdition) -> Bool {
            guard book_id == edition.id, asset_version == edition.version else { return false }
            switch format {
            case .cbz:
                return edition.format == .cbz && page >= 0 && page < edition.pages
            case .epub:
                return edition.format == .epub && page == 0 && resolvedTextOffset >= 0 && resolvedTextOffset <= edition.characters
            }
        }

        var displayLocator: String {
            switch format {
            case .cbz: "第 \(page + 1) 页"
            case .epub: "第 \((resolvedTextOffset).formatted()) 字"
            }
        }
    }

    private struct ListEnvelope: Decodable {
        let items: [RemoteItem]
    }

    struct CreatePayload: Encodable, Equatable, Sendable {
        let asset_version: Int
        let page: Int
        let text_offset: Int?
        let label: String?
        let excerpt: String?

        init(edition: ShioriBookEdition, page: Int = 0, textOffset: Int = 0, label: String = "", excerpt: String = "") {
            self.asset_version = edition.version
            self.page = edition.format == .cbz ? max(0, page) : 0
            self.text_offset = edition.format == .epub ? max(0, textOffset) : nil
            let cleanLabel = label.trimmingCharacters(in: .whitespacesAndNewlines)
            let cleanExcerpt = excerpt.trimmingCharacters(in: .whitespacesAndNewlines)
            self.label = cleanLabel.isEmpty ? nil : String(cleanLabel.prefix(120))
            self.excerpt = cleanExcerpt.isEmpty ? nil : String(cleanExcerpt.prefix(240))
        }
    }

    static func bookmarksURL(bookID: String, in library: ShioriServerLibrary) throws -> URL {
        guard library.validID(bookID) else { throw Failure.invalidEndpoint }
        return library.base.appendingPathComponent("api/v1/books/\(bookID)/bookmarks")
    }

    static func bookmarkURL(bookID: String, bookmarkID: String, in library: ShioriServerLibrary) throws -> URL {
        guard library.validID(bookID), library.validID(bookmarkID) else { throw Failure.invalidEndpoint }
        return library.base.appendingPathComponent("api/v1/books/\(bookID)/bookmarks/\(bookmarkID)")
    }

    static func decodeList(_ data: Data, expectedBookID: String) throws -> [RemoteItem] {
        guard let env = try? JSONDecoder().decode(ListEnvelope.self, from: data) else {
            throw Failure.invalidResponse
        }
        for item in env.items where item.book_id != expectedBookID || item.id.isEmpty || item.asset_version < 1 || item.page < 0 {
            throw Failure.invalidResponse
        }
        return env.items
    }

    static func decodeSingle(_ data: Data, expectedBookID: String) throws -> RemoteItem {
        guard let item = try? JSONDecoder().decode(RemoteItem.self, from: data),
              item.book_id == expectedBookID, !item.id.isEmpty, item.asset_version >= 1, item.page >= 0 else {
            throw Failure.invalidResponse
        }
        return item
    }
}

extension ShioriReadingProgress {
    /// A deliberate bookmark jump can move backwards, but must not count as reading the page.
    nonisolated func jump(to bookmark: ShioriRemoteBookmarks.RemoteItem, defaults: UserDefaults = .standard) throws {
        guard bookmark.isValid(for: edition) else { throw ShioriRemoteBookmarks.Failure.invalidResponse }
        let changed = isNovel
            ? LocalComicReadingPosition.adoptTextOffset(bookmark.resolvedTextOffset, for: shelfID, replacing: textOffset, allowBackward: true, defaults: defaults)
            : LocalComicReadingPosition.adopt(bookmark.page, for: shelfID, replacing: page, allowBackward: true, defaults: defaults)
        guard changed else { throw Failure.changed }
    }
}

/// Persistent local store for reader bookmarks across community sources, local EPUB/CBZ, and Shiori Server downloads.
@MainActor
final class ShioriBookmarkStore: ObservableObject {
    static let shared = ShioriBookmarkStore()
    static let maxPerBook = 200
    nonisolated static let localSourceID = "aidoku.mac.local"

    @Published private(set) var items: [ShioriBookmarkItem] = []
    private let defaults: UserDefaults
    private let storageKey = "Shiori.ReaderBookmarks.v1"

    init(defaults: UserDefaults = .standard) {
        self.defaults = defaults
        reload()
    }

    func reload() {
        guard let data = defaults.data(forKey: storageKey),
              let decoded = try? JSONDecoder().decode([ShioriBookmarkItem].self, from: data) else {
            items = []
            return
        }
        items = decoded
    }

    func bookmarks(sourceID: String, bookKey: String, chapterKey: String? = nil) -> [ShioriBookmarkItem] {
        let effectiveChapter = sourceID == Self.localSourceID ? nil : chapterKey
        return items.filter { item in
            item.sourceID == sourceID && item.bookKey == bookKey
                && (effectiveChapter == nil || item.chapterKey == effectiveChapter)
        }
        .sorted { lhs, rhs in
            if lhs.format == .epub && rhs.format == .epub && lhs.textOffset != rhs.textOffset {
                return lhs.textOffset < rhs.textOffset
            }
            if lhs.page != rhs.page {
                return lhs.page < rhs.page
            }
            return lhs.createdAt < rhs.createdAt
        }
    }

    func hasNovelBookmark(sourceID: String, bookKey: String, chapterKey: String, nearOffset offset: Int, tolerance: Int = 180) -> ShioriBookmarkItem? {
        bookmarks(sourceID: sourceID, bookKey: bookKey, chapterKey: chapterKey)
            .first { $0.format == .epub && abs($0.textOffset - offset) <= max(1, tolerance) }
    }

    func hasPageBookmark(sourceID: String, bookKey: String, chapterKey: String, page: Int) -> ShioriBookmarkItem? {
        bookmarks(sourceID: sourceID, bookKey: bookKey, chapterKey: chapterKey)
            .first { $0.format == .cbz && $0.page == page }
    }

    @discardableResult
    func add(
        sourceID: String,
        bookKey: String,
        chapterKey: String,
        format: OPDSAcquisition.Format,
        page: Int = 0,
        textOffset: Int = 0,
        label: String = "",
        excerpt: String = "",
        editionVersion: Int? = nil,
        isPrivate: Bool = false
    ) -> ShioriBookmarkItem? {
        guard !isPrivate else { return nil }
        if format == .cbz, let existing = hasPageBookmark(sourceID: sourceID, bookKey: bookKey, chapterKey: chapterKey, page: page) {
            return existing
        }
        if format == .epub, let existing = hasNovelBookmark(sourceID: sourceID, bookKey: bookKey, chapterKey: chapterKey, nearOffset: textOffset, tolerance: 24) {
            return existing
        }
        let bookCount = items.filter { $0.sourceID == sourceID && $0.bookKey == bookKey }.count
        guard bookCount < Self.maxPerBook else { return nil }

        let created = ShioriBookmarkItem(
            sourceID: sourceID,
            bookKey: bookKey,
            chapterKey: chapterKey,
            format: format,
            page: page,
            textOffset: textOffset,
            label: label,
            excerpt: excerpt,
            editionVersion: editionVersion
        )
        items.insert(created, at: 0)
        persist()
        return created
    }

    func remove(id: UUID) {
        items.removeAll { $0.id == id }
        persist()
    }

    func removeLocalBookmarks(for archive: URL) {
        let key = archive.standardizedFileURL.path
        guard items.contains(where: { $0.sourceID == Self.localSourceID && $0.bookKey == key }) else { return }
        items.removeAll { $0.sourceID == Self.localSourceID && $0.bookKey == key }
        persist()
    }

    func updateLabel(id: UUID, label: String) {
        guard let idx = items.firstIndex(where: { $0.id == id }) else { return }
        items[idx].label = String(label.trimmingCharacters(in: .whitespacesAndNewlines).prefix(120))
        persist()
    }

    func markSynced(id: UUID, remoteID: String, editionVersion: Int) {
        guard let idx = items.firstIndex(where: { $0.id == id }) else { return }
        items[idx].remoteID = remoteID
        items[idx].editionVersion = editionVersion
        persist()
    }

    /// Imports asset-version-matched remote Shiori Server bookmarks into the local reader store without duplicates.
    @discardableResult
    func importRemoteBookmarks(
        _ remoteItems: [ShioriRemoteBookmarks.RemoteItem],
        bookKey: String,
        chapterKey: String = "local-pages",
        edition: ShioriBookEdition,
        isPrivate: Bool = false
    ) -> Int {
        guard !isPrivate, !bookKey.isEmpty else { return 0 }
        let expectedFormat: OPDSAcquisition.Format = edition.format == .epub ? .epub : .cbz
        var imported = 0
        for remote in remoteItems where remote.isValid(for: edition) {
            let existing: ShioriBookmarkItem? = switch expectedFormat {
            case .cbz:
                hasPageBookmark(sourceID: Self.localSourceID, bookKey: bookKey, chapterKey: chapterKey, page: remote.page)
            case .epub:
                hasNovelBookmark(sourceID: Self.localSourceID, bookKey: bookKey, chapterKey: chapterKey, nearOffset: remote.resolvedTextOffset, tolerance: 24)
            }
            if let existing {
                if existing.remoteID == nil {
                    markSynced(id: existing.id, remoteID: remote.id, editionVersion: remote.asset_version)
                }
                continue
            }
            let bookCount = items.filter { $0.sourceID == Self.localSourceID && $0.bookKey == bookKey }.count
            guard bookCount < Self.maxPerBook else { break }
            let created = ShioriBookmarkItem(
                sourceID: Self.localSourceID,
                bookKey: bookKey,
                chapterKey: chapterKey,
                format: expectedFormat,
                page: expectedFormat == .cbz ? remote.page : 0,
                textOffset: expectedFormat == .epub ? remote.resolvedTextOffset : 0,
                label: remote.label ?? "",
                excerpt: remote.excerpt ?? "",
                createdAt: Date(timeIntervalSince1970: TimeInterval(remote.created_at)),
                remoteID: remote.id,
                editionVersion: remote.asset_version
            )
            items.insert(created, at: 0)
            imported += 1
        }
        if imported > 0 { persist() }
        return imported
    }

    /// Computes local reader bookmarks for `bookKey` that have not yet been uploaded to `existingRemote`.
    func unsyncedPayloads(
        bookKey: String,
        edition: ShioriBookEdition,
        existingRemote: [ShioriRemoteBookmarks.RemoteItem]
    ) -> [(localID: UUID, payload: ShioriRemoteBookmarks.CreatePayload)] {
        guard !bookKey.isEmpty else { return [] }
        let expectedFormat: OPDSAcquisition.Format = edition.format == .epub ? .epub : .cbz
        let candidates = bookmarks(sourceID: Self.localSourceID, bookKey: bookKey)
            .filter { $0.format == expectedFormat && ($0.editionVersion == nil || $0.editionVersion == edition.version) }

        let compatible = existingRemote.filter { $0.isValid(for: edition) }
        return candidates.compactMap { local in
            if let rid = local.remoteID, compatible.contains(where: { $0.id == rid }) {
                return nil
            }
            // Never silently move a bookmark to the end of a shorter legacy edition.
            if expectedFormat == .epub && (local.textOffset < 0 || local.textOffset > edition.characters) {
                return nil
            }
            let matchesExisting = compatible.contains { remote in
                switch expectedFormat {
                case .cbz:
                    return remote.page == local.page
                case .epub:
                    return abs(remote.resolvedTextOffset - local.textOffset) <= 24
                }
            }
            guard !matchesExisting else { return nil }
            if expectedFormat == .cbz && (local.page < 0 || local.page >= edition.pages) {
                return nil
            }
            let payload = ShioriRemoteBookmarks.CreatePayload(
                edition: edition,
                page: expectedFormat == .cbz ? local.page : 0,
                textOffset: expectedFormat == .epub ? local.textOffset : 0,
                label: local.label,
                excerpt: local.excerpt
            )
            return (local.id, payload)
        }
    }

    /// Extracts a clean short excerpt around `utf16Offset` for novel bookmark previews.
    nonisolated static func makeNovelExcerpt(in rawText: String, utf16Offset: Int, maxChars: Int = 68) -> String {
        guard !rawText.isEmpty else { return "" }
        let utf16 = rawText.utf16
        let clamped = min(max(0, utf16Offset), max(0, utf16.count - 1))
        let startIdx = utf16.index(utf16.startIndex, offsetBy: clamped)
        let stringStart = startIdx.samePosition(in: rawText) ?? rawText.indices.first(where: { $0 >= startIdx }) ?? rawText.startIndex
        let slice = rawText[stringStart...]
            .replacingOccurrences(of: #"[\r\n\t ]+"#, with: " ", options: .regularExpression)
            .trimmingCharacters(in: .whitespacesAndNewlines)
        guard slice.count > maxChars else { return slice }
        return String(slice.prefix(maxChars)) + "…"
    }

    private func persist() {
        guard let encoded = try? JSONEncoder().encode(items) else { return }
        defaults.set(encoded, forKey: storageKey)
    }
}
