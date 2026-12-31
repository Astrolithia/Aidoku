import Foundation

nonisolated enum DAVFailure: Error, LocalizedError {
    case address, auth, redirect, status(Int), tooLarge, invalid, unsafe(String), changed, replaced, localChanged, localData, categoryConflict, busy

    var errorDescription: String? {
        switch self {
        case .address: "请填写已有的 HTTPS WebDAV 目录、账号和密码。地址不能包含密钥、查询参数或片段。"
        case .auth: "认证或授权失败，请检查账号、应用专用密码和目录权限。"
        case .redirect: "拒绝跟随重定向，请填写服务器的最终 HTTPS 目录地址。"
        case .status(let code): "WebDAV 返回 HTTP \(code)，请检查目录及读写权限。"
        case .tooLarge: "同步数据超过 16 MiB，已停止处理。"
        case .invalid: "同步文件格式或内容异常，未使用此文件。"
        case .unsafe(let detail): "\(detail)。无法保证安全写入，已停止同步。"
        case .changed: "云端在同步期间发生变化，请重新预览后重试。"
        case .replaced: "云端文件丢失、回退或已更换。请检查服务器，确认后再重新连接。"
        case .localChanged: "本机在同步期间发生变化，已保留本机修改。请重新预览。"
        case .localData: "无法读取或保存本机同步数据，请检查书库与存储空间后重试。"
        case .categoryConflict: "两端分类名称冲突，请先改名再同步。"
        case .busy: "请退出阅读并等待备份或恢复结束后再同步。"
        }
    }
}

/// Wire format deliberately excludes URL, cover, download, session and credential fields.
nonisolated struct DAVShelf: Codable, Equatable, Sendable {
    typealias Backup = CommunityMacBackup
    typealias Work = Backup.Work
    struct Chapter: Hashable, Codable, Sendable {
        let work: Work
        let key: String
    }
    struct Catalogue: Hashable, Codable, Sendable {
        let work: Work
        var chapters: [String]
        var updatedAt: Date?

        init(work: Work, chapters: [String], updatedAt: Date? = nil) {
            self.work = work
            self.chapters = chapters
            self.updatedAt = updatedAt
        }
    }
    static let maxCatalogueChapters = 250_000
    var books: [Backup.Book] = []
    var categories: [Backup.Category] = []
    var progress: [Backup.Progress] = []
    var recent: [Backup.Recent] = []
    var sources: [String] = []
    var catalogues: [Catalogue] = []
    var ids: Set<Work> { Set(books.map(\.id)) }
    var sourceIDs: Set<String> { Set(sources) }

    init(
        books: [Backup.Book] = [],
        categories: [Backup.Category] = [],
        progress: [Backup.Progress] = [],
        recent: [Backup.Recent] = [],
        sources: [String] = [],
        catalogues: [Catalogue] = []
    ) {
        self.books = books
        self.categories = categories
        self.progress = progress
        self.recent = recent
        self.sources = sources
        self.catalogues = catalogues
    }

    enum CodingKeys: String, CodingKey {
        case books, categories, progress, recent, sources, catalogues
    }

    init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        books = try container.decode([Backup.Book].self, forKey: .books)
        categories = try container.decode([Backup.Category].self, forKey: .categories)
        progress = try container.decode([Backup.Progress].self, forKey: .progress)
        recent = try container.decode([Backup.Recent].self, forKey: .recent)
        sources = try container.decodeIfPresent([String].self, forKey: .sources) ?? []
        catalogues = try container.decodeIfPresent([Catalogue].self, forKey: .catalogues) ?? []
    }

    static func isValidSourceID(_ id: String) -> Bool {
        guard !id.isEmpty, id != ".", id != "..", id.utf8.count <= 128 else { return false }
        return id.unicodeScalars.allSatisfy { scalar in
            let v = scalar.value
            return (v >= 0x61 && v <= 0x7A)
                || (v >= 0x30 && v <= 0x39)
                || v == 0x2E || v == 0x5F || v == 0x2D
        }
    }

    static func ordered(_ a: Work, _ b: Work) -> Bool { (a.sourceID, a.mangaKey) < (b.sourceID, b.mangaKey) }
    static func ordered(_ a: Chapter, _ b: Chapter) -> Bool {
        a.work == b.work ? a.key < b.key : ordered(a.work, b.work)
    }
    mutating func normalize() throws {
        if !books.isEmpty || !categories.isEmpty {
            try Backup(format: Backup.identifier, version: Backup.currentVersion, createdAt: .now,
                       books: books, categories: categories, progress: progress, covers: [], recent: recent).validate()
        } else if !progress.isEmpty || !recent.isEmpty || !catalogues.isEmpty { throw DAVFailure.invalid }
        guard sources.allSatisfy(Self.isValidSourceID), Set(sources).count == sources.count else {
            throw DAVFailure.invalid
        }
        let bookIDs = ids
        var seenCatalogueWorks = Set<Work>()
        var totalCatalogueChapters = 0
        for item in catalogues {
            guard bookIDs.contains(item.work), seenCatalogueWorks.insert(item.work).inserted else {
                throw DAVFailure.invalid
            }
            var seenKeys = Set<String>()
            for key in item.chapters {
                guard !key.isEmpty, key.utf8.count <= 4096, seenKeys.insert(key).inserted else {
                    throw DAVFailure.invalid
                }
            }
            totalCatalogueChapters += item.chapters.count
            guard totalCatalogueChapters <= Self.maxCatalogueChapters else {
                throw DAVFailure.tooLarge
            }
        }
        let names = Set(categories.map { CommunityLibraryCategories.nameKey($0.name) })
        guard names.count == categories.count else { throw DAVFailure.categoryConflict }
        books.sort { Self.ordered($0.id, $1.id) }
        categories = categories.map { .init(id: $0.id, name: $0.name, members: $0.members.sorted(by: Self.ordered)) }
            .sorted { $0.id.uuidString < $1.id.uuidString }
        progress.sort { Self.ordered($0.syncID, $1.syncID) }
        recent.sort { $0.date == $1.date ? Self.ordered($0.syncID, $1.syncID) : $0.date > $1.date }
        sources.sort()
        catalogues = catalogues.map { .init(work: $0.work, chapters: $0.chapters.sorted(), updatedAt: $0.updatedAt) }
            .sorted { Self.ordered($0.work, $1.work) }
    }
}

nonisolated extension CommunityMacBackup.Progress {
    var syncID: DAVShelf.Chapter { .init(work: work, key: chapterKey) }
}
nonisolated extension CommunityMacBackup.Recent {
    var syncID: DAVShelf.Chapter { .init(work: work, key: chapterKey) }
}

nonisolated struct DAVDocument: Codable, Equatable, Sendable {
    static let limit = 16 * 1024 * 1024
    var format = "com.astrolithia.aidoku.sync.v1"
    var libraryID = UUID()
    var generation = 0
    /// Nil in legacy v1 files produced before installed-source sync existed.
    var tracksSources: Bool? = true

    /// Fresh identity for each manual bootstrap. Contains no account, credentials or local rows.
    static func initializationFile() throws -> Data {
        try Self(generation: 1).encoded()
    }
    var shelf = DAVShelf()
    var removedBooks: Set<DAVShelf.Work> = []
    var removedCategories: Set<UUID> = []
    var clearedProgress: Set<DAVShelf.Chapter> = []
    var removedHistory: Set<DAVShelf.Chapter> = []
    var removedSources: Set<String> = []

    init(
        format: String = "com.astrolithia.aidoku.sync.v1",
        libraryID: UUID = UUID(),
        generation: Int = 0,
        tracksSources: Bool? = true,
        shelf: DAVShelf = DAVShelf(),
        removedBooks: Set<DAVShelf.Work> = [],
        removedCategories: Set<UUID> = [],
        clearedProgress: Set<DAVShelf.Chapter> = [],
        removedHistory: Set<DAVShelf.Chapter> = [],
        removedSources: Set<String> = []
    ) {
        self.format = format
        self.libraryID = libraryID
        self.generation = generation
        self.tracksSources = tracksSources
        self.shelf = shelf
        self.removedBooks = removedBooks
        self.removedCategories = removedCategories
        self.clearedProgress = clearedProgress
        self.removedHistory = removedHistory
        self.removedSources = removedSources
    }

    enum CodingKeys: String, CodingKey {
        case format, libraryID, generation, tracksSources, shelf
        case removedBooks, removedCategories, clearedProgress, removedHistory, removedSources
    }

    init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        format = try container.decode(String.self, forKey: .format)
        libraryID = try container.decode(UUID.self, forKey: .libraryID)
        generation = try container.decode(Int.self, forKey: .generation)
        tracksSources = try container.decodeIfPresent(Bool.self, forKey: .tracksSources)
        shelf = try container.decode(DAVShelf.self, forKey: .shelf)
        removedBooks = try container.decode(Set<DAVShelf.Work>.self, forKey: .removedBooks)
        removedCategories = try container.decode(Set<UUID>.self, forKey: .removedCategories)
        clearedProgress = try container.decode(Set<DAVShelf.Chapter>.self, forKey: .clearedProgress)
        removedHistory = try container.decode(Set<DAVShelf.Chapter>.self, forKey: .removedHistory)
        removedSources = try container.decodeIfPresent(Set<String>.self, forKey: .removedSources) ?? []
    }

    /// Only records actually installed on this device can later count as local deletions.
    /// Private history may occupy slots and some source installs or catalogue saves may still be pending.
    func projectedBaseline(for installed: DAVShelf) -> Self {
        let visible = Set(installed.recent.map(\.syncID))
        let sources = installed.sourceIDs
        let catalogues = Set(installed.catalogues)
        var baseline = self
        baseline.shelf.recent.removeAll { !visible.contains($0.syncID) }
        baseline.shelf.sources.removeAll { !sources.contains($0) }
        baseline.shelf.catalogues.removeAll { !catalogues.contains($0) }
        return baseline
    }

    func encoded() throws -> Data {
        let writer = PropertyListEncoder()
        writer.outputFormat = .binary
        let data = try writer.encode(self)
        guard data.count <= Self.limit else { throw DAVFailure.tooLarge }
        return data
    }

    static func decode(_ data: Data) throws -> Self {
        guard data.count <= limit else { throw DAVFailure.tooLarge }
        guard data.starts(with: Data("bplist00".utf8)), var value = try? PropertyListDecoder().decode(Self.self, from: data),
              value.format == Self().format, value.generation > 0, value.generation < Int.max - 1,
              value.removedBooks.isDisjoint(with: value.shelf.ids),
              value.removedCategories.isDisjoint(with: value.shelf.categories.map(\.id)),
              value.clearedProgress.isDisjoint(with: value.shelf.progress.map(\.syncID)),
              value.removedHistory.isDisjoint(with: value.shelf.recent.map(\.syncID)),
              value.removedSources.allSatisfy(DAVShelf.isValidSourceID),
              value.removedSources.isDisjoint(with: value.shelf.sourceIDs) else { throw DAVFailure.invalid }
        try value.shelf.normalize()
        return value
    }
}

/// Only differences from the last successful local projection are edits. A fresh device
/// has no baseline: its missing rows cannot delete anything from the server.
nonisolated struct DAVPlan: Sendable {
    typealias Backup = CommunityMacBackup
    let local: DAVShelf
    let remote: DAVDocument?
    let target: DAVDocument
    let conflicts: Int
    let first: Bool
    var uploads: Bool { remote != target }
    var sourcesToInstall: [String] {
        let localSources = local.sourceIDs
        return target.shelf.sources.filter { !localSources.contains($0) }
    }
    var sourcesToUninstall: [String] {
        let targetSources = target.shelf.sourceIDs
        return local.sources.filter { !targetSources.contains($0) }
    }
    // Display metadata belongs to the originating source, not the sync protocol's edit set.
    var downloadsCoreData: Bool {
        let result = target.shelf
        return local.ids != result.ids || local.categories != result.categories ||
            local.progress != result.progress || local.recent != result.recent ||
            !sourcesToUninstall.isEmpty
    }
    var downloadsCatalogues: Bool {
        local.catalogues != target.shelf.catalogues
    }
    var downloads: Bool {
        downloadsCoreData || downloadsCatalogues
    }
    var needsReview: Bool {
        let server = remote?.shelf ?? DAVShelf()
        let result = target.shelf
        return first || conflicts > 0 || !sourcesToUninstall.isEmpty || [server, local].contains { source in
            (!source.books.isEmpty && result.books.isEmpty) ||
            (!source.categories.isEmpty && result.categories.isEmpty) ||
            (!source.progress.isEmpty && result.progress.isEmpty) ||
            (!source.recent.isEmpty && result.recent.isEmpty) ||
            (!source.sources.isEmpty && result.sources.isEmpty)
        }
    }
    var changes: (lines: [String], count: Int) {
        let titles = Dictionary(uniqueKeysWithValues: target.shelf.books.map { ($0.id, $0.title) })
        let positions = Dictionary(uniqueKeysWithValues: target.shelf.progress.map { ($0.syncID, $0) })
        let groups = Dictionary(uniqueKeysWithValues: target.shelf.categories.map { ($0.id, $0) })
        let targetSources = target.shelf.sourceIDs
        var lines: [String] = []
        var count = 0
        func append(_ line: @autoclosure () -> String) {
            count += 1
            if lines.count < 50 { lines.append(line()) }
        }
        func describe(_ row: Backup.Progress?) -> String {
            guard let row else { return "未读" }
            if row.completed { return "已读" }
            if let offset = row.textOffset { return "文字位置 \(offset)" }
            return "第 \((row.pageIndex ?? 0) + 1) 页"
        }
        for (label, source) in [("本机", local), ("云端", remote?.shelf ?? DAVShelf())] {
            let sourceSet = source.sourceIDs
            for id in source.sources where !targetSources.contains(id) {
                append("\(label) · 移除书源「\(id)」")
            }
            for id in target.shelf.sources where !sourceSet.contains(id) {
                append("\(label) · 新增书源「\(id)」")
            }
            let previous = Dictionary(uniqueKeysWithValues: source.categories.map { ($0.id, $0) })
            for group in source.categories where groups[group.id] == nil {
                append("\(label) · 移除分类「\(group.name)」")
            }
            for group in target.shelf.categories where previous[group.id] != group {
                let prior = previous[group.id]
                append("\(label) · \(prior?.name ?? "新增分类") → \(group.name)（\(group.members.count) 部）")
            }
            let before = Dictionary(uniqueKeysWithValues: source.progress.map { ($0.syncID, $0) })
            for id in Set(before.keys).union(positions.keys).sorted(by: DAVShelf.ordered) where before[id] != positions[id] {
                guard let title = titles[id.work] else { continue }
                append("\(label) · \(title) / \(id.key.prefix(48))：\(describe(before[id])) → \(describe(positions[id]))")
            }
        }
        return (lines, count)
    }

    var removed: [Backup.Book] {
        let ids = target.shelf.ids
        return local.books.filter { !ids.contains($0.id) }
    }

    init(local: DAVShelf, base: DAVDocument?, remote: DAVDocument?) throws {
        if let base {
            guard let remote, base.libraryID == remote.libraryID, remote.generation >= base.generation else { throw DAVFailure.replaced }
            // A restored server snapshot can be a different branch at the exact same
            // generation. Compare the known projection, not the current edited device.
            if remote.generation == base.generation, remote.projectedBaseline(for: base.shelf) != base {
                throw DAVFailure.replaced
            }
            let incoming = remote.shelf.ids
            let progressIDs = Set(remote.shelf.progress.map(\.syncID))
            guard base.shelf.progress.allSatisfy({
                !incoming.contains($0.work) || progressIDs.contains($0.syncID) || remote.clearedProgress.contains($0.syncID)
            }) else { throw DAVFailure.invalid }
            // An absent record without a corresponding tombstone is not a legitimate deletion.
            guard base.shelf.ids.subtracting(remote.shelf.ids).isSubset(of: remote.removedBooks),
                  Set(base.shelf.categories.map(\.id)).subtracting(remote.shelf.categories.map(\.id)).isSubset(of: remote.removedCategories)
            else { throw DAVFailure.invalid }
            if base.tracksSources == true && remote.tracksSources == true {
                guard base.shelf.sourceIDs.subtracting(remote.shelf.sourceIDs).isSubset(of: remote.removedSources) else {
                    throw DAVFailure.invalid
                }
            }
        }
        self.local = local
        self.remote = remote
        first = base == nil
        var next = remote ?? DAVDocument()
        let server = next.shelf
        let old = base?.shelf ?? DAVShelf()
        var collisions = 0
        let localIDs = local.ids
        let oldIDs = old.ids
        let remoteIDs = server.ids
        let deleted = oldIDs.subtracting(localIDs)
        // Do not silently discard a reading event concurrent with another device's deletion.
        let removedOnServer = oldIDs.subtracting(remoteIDs)
        if local.progress.filter({ removedOnServer.contains($0.work) }) != old.progress.filter({ removedOnServer.contains($0.work) }) ||
           server.progress.filter({ deleted.contains($0.work) }) != old.progress.filter({ deleted.contains($0.work) }) {
            collisions += 1
        }
        next.removedBooks.formUnion(deleted)
        var books = server.books.filter { !deleted.contains($0.id) }
        for book in local.books where !remoteIDs.contains(book.id) {
            if next.removedBooks.contains(book.id) && (base?.removedBooks.contains(book.id) != true) {
                collisions += 1
                continue
            }
            next.removedBooks.remove(book.id)
            books.append(book)
        }
        let works = Set(books.map(\.id))
        next.shelf.books = books

        let baseTracksSources = base?.tracksSources == true
        let remoteTracksSources = remote?.tracksSources == true
        let oldSources = baseTracksSources ? old.sourceIDs : []
        let localSources = local.sourceIDs
        if remote == nil || remoteTracksSources {
            let remoteSources = server.sourceIDs
            let deletedSources = oldSources.subtracting(localSources)
            next.removedSources.formUnion(deletedSources)
            var mergedSources = remoteSources.subtracting(deletedSources)
            for id in localSources where !remoteSources.contains(id) {
                if next.removedSources.contains(id) && (base?.removedSources.contains(id) != true) {
                    collisions += 1
                    continue
                }
                next.removedSources.remove(id)
                mergedSources.insert(id)
            }
            next.shelf.sources = Array(mergedSources)
        } else {
            // Legacy v1 file from an older client does not carry installed sources; preserve local sources.
            next.removedSources = []
            next.shelf.sources = Array(localSources)
        }
        next.tracksSources = true

        let oldGroups = Dictionary(uniqueKeysWithValues: old.categories.map { ($0.id, $0) })
        var groups = Dictionary(uniqueKeysWithValues: server.categories.map { ($0.id, $0) })
        let removedGroups = Set(oldGroups.keys).subtracting(local.categories.map(\.id))
        for id in removedGroups {
            if let group = groups[id], group != oldGroups[id] { collisions += 1 }
            groups[id] = nil
        }
        next.removedCategories.formUnion(removedGroups)
        for group in local.categories {
            if next.removedCategories.contains(group.id) {
                if oldGroups[group.id] != group { collisions += 1 }
                continue
            }
            let prior = oldGroups[group.id]
            let match = groups[group.id] ?? (prior == nil ? groups.values.first {
                CommunityLibraryCategories.nameKey($0.name) == CommunityLibraryCategories.nameKey(group.name)
            } : nil)
            var name = match?.name ?? group.name
            if let prior, group.name != prior.name {
                if name != prior.name && name != group.name { throw DAVFailure.categoryConflict }
                name = group.name
            }
            let before = Set(prior?.members ?? [])
            var members = Set(match?.members ?? [])
            members.subtract(before.subtracting(group.members))
            members.formUnion(Set(group.members).subtracting(before))
            let id = match?.id ?? group.id
            groups[id] = .init(id: id, name: name, members: Array(members))
        }
        next.shelf.categories = groups.values.map {
            .init(id: $0.id, name: $0.name, members: $0.members.filter(works.contains))
        }

        // Resolve chapter edits independently, including an explicit mark-unread. For two
        // competing positions use the read event, not the time at which the device reconnects.
        func merge<Row: Equatable>(_ previous: [Row], _ here: [Row], _ there: [Row],
                                   key: (Row) -> DAVShelf.Chapter, date: (Row) -> Date,
                                   cleared: inout Set<DAVShelf.Chapter>, known: Set<DAVShelf.Chapter>) -> [Row] {
            let prior = Dictionary(uniqueKeysWithValues: previous.map { (key($0), $0) })
            let current = Dictionary(uniqueKeysWithValues: here.map { (key($0), $0) })
            var result = Dictionary(uniqueKeysWithValues: there.filter { works.contains(key($0).work) }.map { (key($0), $0) })
            for id in Set(prior.keys).union(current.keys) where works.contains(id.work) {
                let before = prior[id], mine = current[id], theirs = result[id]
                if mine == before || mine == theirs { continue }
                if cleared.contains(id) && !known.contains(id) && before == nil {
                    collisions += 1
                    continue
                }
                if let mine, let theirs, date(mine) < date(theirs) {
                    collisions += 1
                    continue
                }
                if theirs != before {
                    collisions += 1
                    if let theirs, mine.map({ date($0) > date(theirs) }) != true { continue }
                    if theirs == nil && before != nil { continue }
                }
                result[id] = mine
                if mine == nil { cleared.insert(id) } else { cleared.remove(id) }
            }
            return Array(result.values)
        }
        next.shelf.progress = merge(old.progress, local.progress, server.progress, key: \.syncID,
            date: { $0.dateRead ?? .distantPast }, cleared: &next.clearedProgress, known: base?.clearedProgress ?? [])
        let history = merge(old.recent, local.recent, server.recent, key: \.syncID,
            date: \.date, cleared: &next.removedHistory, known: base?.removedHistory ?? [])
        next.shelf.recent = Array(history.sorted {
            $0.date == $1.date ? DAVShelf.ordered($0.syncID, $1.syncID) : $0.date > $1.date
        }.prefix(CommunityBackupHistoryMerge.capacity))

        // Chapter catalogues are non-destructive source caches: a device without a cached
        // catalogue never deletes one from another device, and newer observations win without conflict.
        let priorCatalogues = Dictionary(uniqueKeysWithValues: old.catalogues.map { ($0.work, $0) })
        let localCatalogues = Dictionary(uniqueKeysWithValues: local.catalogues.map { ($0.work, $0) })
        let remoteCatalogues = Dictionary(uniqueKeysWithValues: server.catalogues.filter { works.contains($0.work) }.map { ($0.work, $0) })
        var mergedCatalogues: [DAVShelf.Catalogue] = []
        mergedCatalogues.reserveCapacity(works.count)
        for work in works.sorted(by: DAVShelf.ordered) {
            let before = priorCatalogues[work]
            let mine = localCatalogues[work]
            let theirs = remoteCatalogues[work]
            let chosen: DAVShelf.Catalogue?
            switch (mine, theirs) {
            case (nil, nil):
                chosen = nil
            case (let mine?, nil):
                chosen = mine
            case (nil, let theirs?):
                chosen = theirs
            case (let mine?, let theirs?):
                if mine == theirs || mine == before {
                    chosen = theirs
                } else if theirs == before {
                    chosen = mine
                } else {
                    let myDate = mine.updatedAt ?? .distantPast
                    let theirDate = theirs.updatedAt ?? .distantPast
                    if myDate != theirDate {
                        chosen = myDate > theirDate ? mine : theirs
                    } else if !mine.chapters.isEmpty && theirs.chapters.isEmpty {
                        chosen = mine
                    } else if mine.chapters.isEmpty && !theirs.chapters.isEmpty {
                        chosen = theirs
                    } else if mine.chapters.count != theirs.chapters.count {
                        chosen = mine.chapters.count > theirs.chapters.count ? mine : theirs
                    } else {
                        chosen = theirs
                    }
                }
            }
            if let chosen { mergedCatalogues.append(chosen) }
        }
        var totalCatalogueChapters = 0
        next.shelf.catalogues = mergedCatalogues.filter { item in
            guard totalCatalogueChapters + item.chapters.count <= DAVShelf.maxCatalogueChapters else { return false }
            totalCatalogueChapters += item.chapters.count
            return true
        }

        try next.shelf.normalize()
        if next != remote { next.generation += 1 }
        target = next
        conflicts = collisions
    }
}
