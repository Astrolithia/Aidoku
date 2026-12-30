import Foundation

/// An internal projection of standard .aib records plus optional Mac-only fields.
/// The old Mac-specific envelope remains readable but is never exported.
nonisolated struct CommunityMacBackup: Codable, Sendable {
    static let identifier = "com.astrolithia.AidokuMac.library-backup"
    static let currentVersion = 1
    static let fileExtension = "aib"
    static let maxFileBytes = 128 * 1024 * 1024
    static let maxCovers = 1_000
    static let maxCoverBytes = 48 * 1024 * 1024
    static let maxBooks = 20_000
    static let maxCategories = 1_000
    static let maxMemberships = 100_000
    static let maxProgress = 250_000
    static let maxPageIndex = 1_000_000
    static let maxTextOffset = 64 * 1024 * 1024
    static let maxSourcePreferences = 2_000

    typealias Work = CommunityLibraryCategories.WorkID

    struct MissingSource: Identifiable, Equatable, Sendable {
        let id: String
        let name: String
        var bookCount: Int
    }

    /// nil means the installed-source directory could not be read. This is advisory:
    /// unlike upstream selective imports, a unified backup can restore offline records.
    func missingSources(installedIDs: Set<String>?) -> [MissingSource]? {
        guard !books.isEmpty else { return [] }
        guard let installedIDs else { return nil }
        var missing: [String: MissingSource] = [:]
        for book in books where !installedIDs.contains(book.id.sourceID) {
            let id = book.id.sourceID
            missing[id, default: .init(id: id, name: book.sourceName, bookCount: 0)].bookCount += 1
        }
        return missing.values.sorted { $0.id < $1.id }
    }

    struct Book: Codable, Equatable, Sendable, Identifiable {
        let id: Work
        let title: String
        let sourceName: String
        // The original snapshots and WebDAV both store runner values (1 LTR, 2 RTL).
        // Keep that wire format. Only upstream .aib and library import use 1 RTL, 2 LTR.
        let viewer: Int
        var aidokuViewer: Int { Self.swapHorizontalViewer(viewer) }

        static func swapHorizontalViewer(_ value: Int) -> Int {
            switch value {
            case 1: 2
            case 2: 1
            default: value
            }
        }
    }

    struct Category: Codable, Equatable, Sendable, Identifiable {
        let id: UUID
        let name: String
        let members: [Work]
    }

    struct Progress: Codable, Equatable, Sendable {
        let work: Work
        let chapterKey: String
        let completed: Bool
        let pageIndex: Int?
        let pageCount: Int?
        let textOffset: Int?
        let dateRead: Date?

        var chapterID: CommunityBackupReconciliation.ChapterID? {
            .init(work: .init(sourceID: work.sourceID, mangaKey: work.mangaKey), chapterKey: chapterKey)
        }
    }

    struct Recent: Codable, Equatable, Sendable {
        let work: Work
        let chapterKey: String
        let title: String
        let date: Date

        var chapterID: CommunityBackupReconciliation.ChapterID? {
            .init(work: .init(sourceID: work.sourceID, mangaKey: work.mangaKey), chapterKey: chapterKey)
        }
    }

    struct Cover: Codable, Sendable {
        let work: Work
        let bytes: Data
    }

    /// Opt-in portable, non-sensitive source ordering/visibility preferences keyed by stable source ID.
    /// Never carries credentials, plugins, or private URLs.
    struct SourcePreferences: Codable, Equatable, Sendable {
        struct MergePlan: Equatable, Sendable {
            let addPinned: [String]
            let addDisabled: [String]
            let keptLocalCount: Int

            var hasAdditions: Bool { !addPinned.isEmpty || !addDisabled.isEmpty }
        }

        let pinned: [String]
        let disabled: [String]

        var isEmpty: Bool { pinned.isEmpty && disabled.isEmpty }

        static func sanitized(pinned: Set<String>, disabled: Set<String>) -> Self? {
            let validPinned = pinned.filter(CommunityMacBackup.isSourceID).sorted()
            let validDisabled = disabled.filter(CommunityMacBackup.isSourceID).sorted()
            guard validPinned.count <= CommunityMacBackup.maxSourcePreferences,
                  validDisabled.count <= CommunityMacBackup.maxSourcePreferences,
                  !validPinned.isEmpty || !validDisabled.isEmpty else { return nil }
            return Self(pinned: validPinned, disabled: validDisabled)
        }

        /// Plans append-only additions that respect all existing local pin/disable choices.
        func mergePlan(localPinned: Set<String>, localDisabled: Set<String>) -> MergePlan {
            var addPinned: [String] = []
            var addDisabled: [String] = []
            var kept = 0
            for id in pinned where CommunityMacBackup.isSourceID(id) {
                if localPinned.contains(id) || localDisabled.contains(id) {
                    kept += 1
                } else {
                    addPinned.append(id)
                }
            }
            for id in disabled where CommunityMacBackup.isSourceID(id) {
                if localDisabled.contains(id) || localPinned.contains(id) {
                    kept += 1
                } else {
                    addDisabled.append(id)
                }
            }
            return MergePlan(addPinned: addPinned, addDisabled: addDisabled, keptLocalCount: kept)
        }
    }

    private struct Header: Decodable {
        let format: String
        let version: Int
    }

    let format: String
    let version: Int
    let createdAt: Date
    let books: [Book]
    let categories: [Category]
    let progress: [Progress]
    let covers: [Cover]
    var recent: [Recent]? = nil
    var sourcePreferences: SourcePreferences? = nil

    enum Failure: LocalizedError {
        case empty, tooLarge, invalid, unsupportedVersion, invalidCover, unreadableLocalData, shelfLimit, coverLimit, progressLimit, mergedSize, changedDuringCheck

        var errorDescription: String? {
            switch self {
            case .empty: "图源书库没有可备份的资料。"
            case .tooLarge: "备份或其中的图片、记录数超过安全上限；新导出的 .aib 最多 64 MiB。"
            case .invalid: "这不是有效的 Aidoku .aib 备份，或 Mac 扩展与书库记录不一致。"
            case .mergedSize: "合并后的备份会超过 64 MiB。本次未导入，请换用较小的备份。"
            case .changedDuringCheck: "检查期间本机资料已变化。本次未导入，请重新预览后重试。"
            case .progressLimit: "合并后的在库章节进度超过 250,000 条，无法再次备份。本次未导入，请换用较小的备份。"
            case .coverLimit: "合并后的自定义封面超过 1,000 张或 48 MiB，无法再次备份。本次未导入，请换用较小的备份。"
            case .shelfLimit: "合并后的作品、分类或归属数量会超过备份上限。为保留再次备份的能力，本次未导入，请换用较小的备份。"
            case .unsupportedVersion: "此 Mac 备份使用了不支持的版本，请先更新应用。"
            case .invalidCover: "至少有一张自定义封面无法读取，未继续处理备份。"
            case .unreadableLocalData: "无法完整读取本机书库、分类或历史，未继续处理备份。"
            }
        }
    }

    @concurrent static func encode(
        books: [Book], categories: [Category], progress: [Progress], coverURLs: [Work: URL],
        recent: [Recent] = [], sourcePreferences: SourcePreferences? = nil, appVersion: String? = nil, addingCovers: [Cover] = []
    ) async throws -> Data {
        guard !books.isEmpty || !categories.isEmpty else { throw Failure.empty }
        guard coverURLs.count <= maxCovers else { throw Failure.tooLarge }
        var covers: [Cover] = []
        var coverBytes = 0
        for book in books {
            try Task.checkCancellation()
            guard let url = coverURLs[book.id] else { continue }
            let bytes: Data
            do { bytes = try CommunityCoverAsset.readFile(url) }
            catch { throw Failure.invalidCover }
            guard bytes.count <= maxCoverBytes - coverBytes else { throw Failure.tooLarge }
            coverBytes += bytes.count
            covers.append(.init(work: book.id, bytes: bytes))
        }
        if !addingCovers.isEmpty {
            let ids = Set(books.map(\.id))
            for cover in addingCovers where ids.contains(cover.work) && coverURLs[cover.work] == nil {
                guard covers.count < maxCovers, cover.bytes.count <= maxCoverBytes - coverBytes else { throw Failure.coverLimit }
                coverBytes += cover.bytes.count
                covers.append(cover)
            }
        }
        let normalizedPrefs = sourcePreferences.flatMap { $0.isEmpty ? nil : $0 }
        let snapshot = Self(format: identifier, version: currentVersion, createdAt: .now,
                            books: books, categories: categories, progress: progress, covers: covers,
                            recent: recent.isEmpty ? nil : recent, sourcePreferences: normalizedPrefs)
        do { return try snapshot.encodeAIB(appVersion: appVersion) }
        catch CommunityBackupExport.ExportError.tooLarge { throw Failure.tooLarge }
    }

    /// Measure the actual binary plist, not the sum of two inputs. Shared strings, UTF-16
    /// expansion, local-only positions and covers all affect its serialized size.
    @concurrent static func validateMergedExport(
        books: [Book], categories: [Category], progress: [Progress], coverURLs: [Work: URL], recent: [Recent],
        addingProgress: [Progress], addingCovers: [Cover], appVersion: String?
    ) async throws {
        guard !books.isEmpty || !categories.isEmpty else { return }
        let works = Set(books.map(\.id))
        var merged = progress
        if !addingProgress.isEmpty {
            var seen = Set(progress.compactMap(\.chapterID))
            for record in addingProgress where works.contains(record.work) {
                try Task.checkCancellation()
                guard let id = record.chapterID, seen.insert(id).inserted else { continue }
                merged.append(record)
            }
        }
        guard merged.count <= maxProgress else { throw Failure.progressLimit }
        do {
            _ = try await encode(books: books, categories: categories, progress: merged, coverURLs: coverURLs,
                                 recent: recent, appVersion: appVersion, addingCovers: addingCovers)
        } catch Failure.tooLarge { throw Failure.mergedSize }
    }

    /// nil means an upstream .aib with no Mac extension: use the existing cautious importer.
    @concurrent static func openIfSupported(_ url: URL) async throws -> Self? {
        try Task.checkCancellation()
        guard url.isFileURL else { throw Failure.invalid }
        let access = url.startAccessingSecurityScopedResource()
        defer { if access { url.stopAccessingSecurityScopedResource() } }
        let info = try url.resourceValues(forKeys: [.isRegularFileKey, .fileSizeKey])
        guard info.isRegularFile == true, let size = info.fileSize, size > 0 else { throw Failure.invalid }
        guard size <= maxFileBytes else { throw Failure.tooLarge }
        let handle = try FileHandle(forReadingFrom: url)
        defer { try? handle.close() }
        let bytes = try handle.read(upToCount: maxFileBytes + 1) ?? Data()
        guard bytes.count <= maxFileBytes else { throw Failure.tooLarge }
        return try decodeIfSupported(bytes)
    }

    static func decodeIfSupported(_ bytes: Data) throws -> Self? {
        guard bytes.count <= maxFileBytes else { throw Failure.tooLarge }
        // Both binary and XML .aib plists may contain the Mac extension; legacy JSON uses the old importer.
        guard (try? PropertyListSerialization.propertyList(from: bytes, options: .init(), format: nil)) != nil else { return nil }
        let decoder = PropertyListDecoder()
        if let header = try? decoder.decode(Header.self, from: bytes), header.format == identifier {
            guard header.version == currentVersion else { throw Failure.unsupportedVersion }
            guard let backup = try? decoder.decode(Self.self, from: bytes) else { throw Failure.invalid }
            try backup.validate(legacy: true)
            return backup
        }
        return try decodeAIB(bytes)
    }

    /// Check the actual union, not the two input sizes. Both files must still be untouched on failure.
    static func mergingShelf(
        works: Set<Work>, index: CommunityLibraryCategories, actions: [CommunityLibraryCategories.MissingCategory]
    ) throws -> (index: CommunityLibraryCategories, categories: Int, memberships: Int) {
        guard works.count <= maxBooks else { throw Failure.shelfLimit }
        var merged = index
        let added = merged.restoreMissingCategories(actions, allowing: works)
        guard merged.categories.count <= maxCategories else { throw Failure.shelfLimit }
        var remaining = maxMemberships
        for category in merged.categories {
            // Only memberships of works in the resulting shelf are exported. Adding a work can
            // make an old membership count again, even during a library-only import.
            guard CommunityLibraryCategories.nameError(category.name) == nil else { throw Failure.invalid }
            for work in category.members where works.contains(work) {
                guard remaining > 0 else { throw Failure.shelfLimit }
                remaining -= 1
            }
        }
        return (merged, added.categories, added.memberships)
    }

    func validate(legacy: Bool = false) throws {
        guard books.count <= Self.maxBooks, categories.count <= Self.maxCategories, progress.count <= Self.maxProgress, covers.count <= Self.maxCovers else {
            throw Failure.tooLarge
        }
        guard format == Self.identifier, version == Self.currentVersion, createdAt.timeIntervalSinceReferenceDate.isFinite,
              !books.isEmpty || !categories.isEmpty else { throw Failure.invalid }
        var works = Set<Work>()
        for book in books {
            try Task.checkCancellation()
            guard Self.isSourceID(book.id.sourceID), Self.isText(book.id.mangaKey, maxBytes: 4096),
                  Self.isText(book.title, maxBytes: 4096), Self.isText(book.sourceName, maxBytes: 1024), (0...4).contains(book.viewer),
                  works.insert(book.id).inserted else { throw Failure.invalid }
        }
        if let recent {
            guard recent.count <= CommunityBackupHistoryMerge.capacity else { throw Failure.tooLarge }
            var seen = Set<CommunityBackupReconciliation.ChapterID>()
            for entry in recent {
                guard works.contains(entry.work), let id = entry.chapterID, seen.insert(id).inserted,
                      Self.isText(entry.chapterKey, maxBytes: 4096), entry.title.utf8.count <= 4096,
                      entry.date.timeIntervalSinceReferenceDate.isFinite, entry.date > .distantPast else { throw Failure.invalid }
            }
        }
        var categoryIDs = Set<UUID>()
        var memberCount = 0
        for category in categories {
            try Task.checkCancellation()
            guard categoryIDs.insert(category.id).inserted,
                  CommunityLibraryCategories.nameError(category.name) == nil else { throw Failure.invalid }
            guard category.members.count <= Self.maxMemberships - memberCount else { throw Failure.tooLarge }
            memberCount += category.members.count
            let membership = Set(category.members)
            guard membership.count == category.members.count, membership.isSubset(of: works) else { throw Failure.invalid }
        }
        var chapters = Set<CommunityBackupReconciliation.ChapterID>()
        for record in progress {
            try Task.checkCancellation()
            guard works.contains(record.work), Self.isText(record.chapterKey, maxBytes: 4096),
                  let id = record.chapterID, chapters.insert(id).inserted, record.isValid else { throw Failure.invalid }
        }
        var coverIDs = Set<Work>()
        var imageBytes = 0
        for cover in covers {
            try Task.checkCancellation()
            guard works.contains(cover.work), coverIDs.insert(cover.work).inserted else { throw Failure.invalid }
            guard cover.bytes.count <= (legacy ? 64 * 1024 * 1024 : Self.maxCoverBytes) - imageBytes else { throw Failure.tooLarge }
            imageBytes += cover.bytes.count
            guard (try? CommunityCoverAsset(data: cover.bytes, previewLimit: 64)) != nil else { throw Failure.invalidCover }
        }
        if let prefs = sourcePreferences {
            guard prefs.pinned.count <= Self.maxSourcePreferences,
                  prefs.disabled.count <= Self.maxSourcePreferences else { throw Failure.tooLarge }
            var seenPinned = Set<String>()
            for id in prefs.pinned {
                guard Self.isSourceID(id), seenPinned.insert(id).inserted else { throw Failure.invalid }
            }
            var seenDisabled = Set<String>()
            for id in prefs.disabled {
                guard Self.isSourceID(id), seenDisabled.insert(id).inserted else { throw Failure.invalid }
            }
        }
    }

    static func isText(_ text: String, maxBytes: Int) -> Bool {
        text.utf8.count <= maxBytes && !text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty && !text.contains("\0")
    }

    static func isSourceID(_ id: String) -> Bool {
        !id.isEmpty && id != "." && id != ".." && id.utf8.count <= 128
            && id.utf8.allSatisfy { (97...122).contains($0) || (48...57).contains($0) || [45, 46, 95].contains($0) }
    }
}

extension CommunityMacBackup.Progress {
    nonisolated var isValid: Bool {
        guard completed || pageIndex != nil || textOffset != nil,
              dateRead.map({ $0.timeIntervalSinceReferenceDate.isFinite }) ?? true else { return false }
        if let textOffset {
            return (0...CommunityMacBackup.maxTextOffset).contains(textOffset) && pageIndex == nil && pageCount == nil
        }
        if let pageCount {
            guard let pageIndex, (1...Int(Int16.max)).contains(pageCount), pageIndex < pageCount else { return false }
        }
        return pageIndex.map { (0...CommunityMacBackup.maxPageIndex).contains($0) } ?? true
    }
}
