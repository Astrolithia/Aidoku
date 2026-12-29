import Foundation

/// Only a native download with a verified page count (CBZ) or character count (EPUB) can participate in progress exchange.
nonisolated struct ShioriBookEdition: Codable, Hashable, Sendable {
    enum Format: String, Codable, CaseIterable, Hashable, Sendable {
        case cbz, epub
    }

    let id: String
    let version: Int
    let pages: Int
    let format: Format
    let characters: Int

    init(
        id: String,
        version: Int,
        pages: Int,
        format: Format = .cbz,
        characters: Int = 0
    ) {
        self.id = id
        self.version = version
        self.pages = pages
        self.format = format
        self.characters = max(0, characters)
    }

    private enum CodingKeys: String, CodingKey {
        case id, version, pages, format, characters
    }

    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        id = try c.decode(String.self, forKey: .id)
        version = try c.decode(Int.self, forKey: .version)
        pages = try c.decode(Int.self, forKey: .pages)
        format = try c.decodeIfPresent(Format.self, forKey: .format) ?? .cbz
        characters = max(0, try c.decodeIfPresent(Int.self, forKey: .characters) ?? 0)
    }

    func encode(to encoder: Encoder) throws {
        var c = encoder.container(keyedBy: CodingKeys.self)
        try c.encode(id, forKey: .id)
        try c.encode(version, forKey: .version)
        try c.encode(pages, forKey: .pages)
        if format != .cbz {
            try c.encode(format, forKey: .format)
        }
        if characters > 0 {
            try c.encode(characters, forKey: .characters)
        }
    }
}

nonisolated struct LocalComicShelfIndex: Codable, Equatable {
    struct Entry: Codable, Equatable, Identifiable {
        let id: UUID
        let title: String
        var bookmark: Data
        let managedArchive: Bool?
        // Missing in existing indexes; those managed downloads remain CBZ.
        let managedEPUB: Bool?
        let opdsDirectoryKey: String?
        let opdsAcquisitionKey: String?
        var groupID: Group.ID?
        var shioriEdition: ShioriBookEdition? = nil

        var managedExtension: String { managedEPUB == true ? "epub" : "cbz" }
    }

    struct Group: Codable, Equatable, Identifiable {
        let id: UUID
        let title: String
        let opdsDirectoryKey: String?
        var inferred: Bool? = nil
    }

    enum Tile: Identifiable {
        enum ID: Hashable { case single(UUID), group(UUID) }
        case single(Entry)
        case group(Group, [Entry])

        var id: ID {
            switch self {
            case .single(let entry): .single(entry.id)
            case .group(let group, _): .group(group.id)
            }
        }
    }

    private(set) var entries: [Entry] = []
    // The original index had no group field. Older files remain readable without a rewrite.
    private var savedGroups: [Group]?
    private var automaticGroupingOptOut: Set<String>?
    var groups: [Group] { savedGroups ?? [] }

    /// Compare resolved file locations, not display names or opaque bookmark bytes.
    func entry(for url: URL, resolving resolve: (Data) -> URL?) -> Entry? {
        let path = url.standardizedFileURL.path
        return entries.first { $0.managedArchive != true && resolve($0.bookmark)?.standardizedFileURL.path == path }
    }

    func group(forDirectory key: String) -> Group? { groups.first { $0.opdsDirectoryKey == key } }

    func allowsInferredGroup(forDirectory key: String) -> Bool { automaticGroupingOptOut?.contains(key) != true }

    func volumes(in id: Group.ID) -> [Entry] {
        Self.inVolumeOrder(entries.filter { $0.groupID == id }, work: groups.first { $0.id == id }?.title)
    }

    func tiles(matching query: String = "") -> [Tile] {
        let text = query.trimmingCharacters(in: .whitespacesAndNewlines)
        let byID = Dictionary(groups.map { ($0.id, $0) }, uniquingKeysWith: { first, _ in first })
        let byGroup = Dictionary(grouping: entries.compactMap { entry in entry.groupID.map { ($0, entry) } }, by: \.0)
        var seen: Set<Group.ID> = []
        return entries.compactMap { entry in
            guard let id = entry.groupID, let group = byID[id] else {
                return text.isEmpty || entry.title.localizedCaseInsensitiveContains(text) ? .single(entry) : nil
            }
            guard seen.insert(id).inserted, let items = byGroup[id] else { return nil }
            let members = items.map(\.1)
            guard text.isEmpty || group.title.localizedCaseInsensitiveContains(text)
                || members.contains(where: { $0.title.localizedCaseInsensitiveContains(text) }) else { return nil }
            return .group(group, Self.inVolumeOrder(members, work: group.title))
        }
    }

    static func inVolumeOrder(_ entries: [Entry], work: String? = nil) -> [Entry] {
        let numbered = entries.map { entry in (entry, work.flatMap { LocalComicVolumeTitle.number(in: entry.title, work: $0) }) }
        return numbered.sorted { lhs, rhs in
            switch (lhs.1, rhs.1) {
            case (.some(let n), .some(let m)) where n != m: return n < m
            case (.some, nil): return true
            case (nil, .some): return false
            default: return lhs.0.title.localizedStandardCompare(rhs.0.title) == .orderedAscending
            }
        }.map(\.0)
    }

    func opdsDownload(for key: String) -> Entry? {
        entries.first { $0.managedArchive == true && $0.opdsAcquisitionKey == key }
    }

    mutating func setEdition(_ edition: ShioriBookEdition?, for id: Entry.ID) {
        guard let i = entries.firstIndex(where: { $0.id == id }), entries[i].opdsAcquisitionKey != nil else { return }
        if let edition {
            guard entries[i].managedExtension == edition.format.rawValue else { return }
        }
        entries[i].shioriEdition = edition
    }

    mutating func insert(
        title: String, bookmark: Data, managedArchive: Bool? = nil, managedEPUB: Bool = false,
        opdsDirectoryKey: String? = nil, opdsAcquisitionKey: String? = nil
    ) -> Entry {
        let storesEPUB = managedArchive == true && managedEPUB
        let directory = managedArchive == true && !storesEPUB ? opdsDirectoryKey : nil
        let groupID = directory.flatMap { key -> Group.ID? in
            guard let group = group(forDirectory: key),
                  group.inferred != true || LocalComicVolumeTitle.number(in: title, work: group.title) != nil else { return nil }
            return group.id
        }
        let entry = Entry(id: UUID(), title: title, bookmark: bookmark, managedArchive: managedArchive,
                          managedEPUB: storesEPUB ? true : nil, opdsDirectoryKey: directory, opdsAcquisitionKey: managedArchive == true ? opdsAcquisitionKey : nil, groupID: groupID)
        entries.insert(entry, at: 0)
        return entry
    }

    mutating func createGroup(title rawTitle: String, entries ids: Set<Entry.ID>) throws {
        let title = rawTitle.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !title.isEmpty, entries.filter({ ids.contains($0.id) }).count >= 2 else { throw GroupError.missingNameOrVolumes }
        let new = Group(id: UUID(), title: title, opdsDirectoryKey: nil)
        savedGroups = groups + [new]
        try move(ids, into: new.id)
    }

    mutating func move(_ ids: Set<Entry.ID>, into groupID: Group.ID?) throws {
        if let groupID, !groups.contains(where: { $0.id == groupID }) { throw GroupError.missingGroup }
        for index in entries.indices where ids.contains(entries[index].id) { entries[index].groupID = groupID }
        removeEmptyManualGroups()
    }

    mutating func enableGroup(forDirectory key: String, title: String) {
        guard group(forDirectory: key) == nil else { return }
        automaticGroupingOptOut?.remove(key)
        addDirectoryGroup(key: key, title: title, inferred: false)
    }

    mutating func inferGroup(forDirectory key: String, title: String, incomingTitle: String? = nil) {
        guard group(forDirectory: key) == nil, allowsInferredGroup(forDirectory: key) else { return }
        let hasIncomingVolume = incomingTitle.flatMap { LocalComicVolumeTitle.number(in: $0, work: title) } != nil
        let hasExistingVolume = entries.contains {
            $0.opdsDirectoryKey == key && $0.groupID == nil && LocalComicVolumeTitle.number(in: $0.title, work: title) != nil
        }
        guard hasIncomingVolume || hasExistingVolume else { return }
        addDirectoryGroup(key: key, title: title, inferred: true)
    }

    private mutating func addDirectoryGroup(key: String, title: String, inferred: Bool) {
        let group = Group(id: UUID(), title: title, opdsDirectoryKey: key, inferred: inferred ? true : nil)
        savedGroups = groups + [group]
        // Explicitly arranged volumes stay in their group; inferred series ignore unrelated downloads.
        for index in entries.indices where entries[index].opdsDirectoryKey == key && entries[index].groupID == nil {
            if !inferred || LocalComicVolumeTitle.number(in: entries[index].title, work: title) != nil {
                entries[index].groupID = group.id
            }
        }
    }

    mutating func dissolve(_ id: Group.ID) {
        if let key = groups.first(where: { $0.id == id })?.opdsDirectoryKey {
            var optedOut = automaticGroupingOptOut ?? []
            optedOut.insert(key)
            automaticGroupingOptOut = optedOut
        }
        savedGroups = groups.filter { $0.id != id }
        for index in entries.indices where entries[index].groupID == id { entries[index].groupID = nil }
    }

    mutating func refresh(_ bookmark: Data, for id: Entry.ID) {
        guard let index = entries.firstIndex(where: { $0.id == id }) else { return }
        entries[index].bookmark = bookmark
    }

    mutating func remove(_ id: Entry.ID) {
        entries.removeAll { $0.id == id }
        removeEmptyManualGroups()
    }

    private mutating func removeEmptyManualGroups() {
        let occupied = Set(entries.compactMap(\.groupID))
        savedGroups = savedGroups?.filter { $0.opdsDirectoryKey != nil || occupied.contains($0.id) }
    }

    enum GroupError: LocalizedError {
        case missingNameOrVolumes, missingGroup

        var errorDescription: String? {
            switch self {
            case .missingNameOrVolumes: "请输入作品名称并选择至少两卷。"
            case .missingGroup: "这组作品已不存在，请重新选择。"
            }
        }
    }
}

nonisolated enum LocalComicReadingPosition {
    private static func pathKey(_ url: URL) -> String { "reader.page.\(url.standardizedFileURL.path)" }
    private static func shelfKey(_ id: UUID) -> String { "reader.localShelf.page.\(id.uuidString)" }
    private static func lastReadKey(_ id: UUID) -> String { shelfKey(id) + ".lastRead" }
    private static func groupVolumeKey(_ id: UUID) -> String { "reader.localShelf.group.\(id.uuidString).lastVolume" }

    private static func textKey(_ url: URL, shelfID: UUID?) -> String {
        (shelfID.map(shelfKey) ?? pathKey(url)) + ".textOffset"
    }

    enum GroupContinuation: Equatable {
        case none, missingVolume, resume(volumeID: UUID, pageIndex: Int),
             resumeText(volumeID: UUID)
    }

    static func textOffset(url: URL, shelfID: UUID?, defaults: UserDefaults = .standard) -> Int {
        max(0, defaults.integer(forKey: textKey(url, shelfID: shelfID)))
    }

    static func shelfTextOffset(_ id: UUID, defaults: UserDefaults = .standard) -> Int? {
        defaults.object(forKey: shelfKey(id) + ".textOffset") as? Int
    }

    static func adoptTextOffset(_ offset: Int, for id: UUID, replacing expected: Int?, allowBackward: Bool = false, defaults: UserDefaults = .standard) -> Bool {
        guard offset >= 0, allowBackward || offset > (expected ?? -1), shelfTextOffset(id, defaults: defaults) == expected else { return false }
        defaults.removeObject(forKey: shelfKey(id) + ".edition")
        defaults.set(offset, forKey: shelfKey(id) + ".textOffset")
        return true
    }

    static func recordText(_ offset: Int, url: URL, shelfID: UUID?, groupID: UUID?, edition: ShioriBookEdition? = nil, defaults: UserDefaults = .standard) {
        defaults.set(offset, forKey: textKey(url, shelfID: nil))
        if let shelfID {
            if let edition, edition != displayedEdition(shelfID, defaults: defaults) {
                defaults.set(try? JSONEncoder().encode(edition), forKey: shelfKey(shelfID) + ".edition")
            }
            defaults.set(offset, forKey: textKey(url, shelfID: shelfID))
            recordVolume(shelfID, groupID: groupID, defaults: defaults)
        }
    }

    static func continuation(groupID: UUID, volumeIDs: [UUID], defaults: UserDefaults = .standard) -> GroupContinuation {
        func savedPosition(_ id: UUID) -> GroupContinuation? {
            if let offset = defaults.object(forKey: shelfKey(id) + ".textOffset") as? Int, offset >= 0 { return .resumeText(volumeID: id) }
            guard let page = defaults.object(forKey: shelfKey(id)) as? Int, page >= 0, page < Int.max else { return nil }
            return .resume(volumeID: id, pageIndex: page)
        }
        if let value = defaults.string(forKey: groupVolumeKey(groupID)), let volume = UUID(uuidString: value) {
            guard volumeIDs.contains(volume) else { return .missingVolume }
            return savedPosition(volume) ?? .missingVolume
        }
        let saved = volumeIDs.compactMap { id -> (position: GroupContinuation, date: Date?)? in
            guard let position = savedPosition(id) else { return nil }
            return (position, defaults.object(forKey: lastReadKey(id)) as? Date)
        }
        if let recentDate = saved.compactMap(\.date).max() {
            let latest = saved.filter { $0.date == recentDate }
            if latest.count == 1, let volume = latest.first { return volume.position }
        } else if saved.count == 1, let volume = saved.first {
            return volume.position
        }
        return .none
    }

    static func shelfPage(_ id: UUID, defaults: UserDefaults = .standard) -> Int? {
        defaults.object(forKey: shelfKey(id)) as? Int
    }

    static func displayedEdition(_ id: UUID, defaults: UserDefaults = .standard) -> ShioriBookEdition? {
        guard let data = defaults.data(forKey: shelfKey(id) + ".edition") else { return nil }
        return try? JSONDecoder().decode(ShioriBookEdition.self, from: data)
    }

    /// Adopting a remote bookmark is not evidence that a page was displayed here.
    static func adopt(_ page: Int, for id: UUID, replacing expected: Int?, allowBackward: Bool = false, defaults: UserDefaults = .standard) -> Bool {
        guard page >= 0, allowBackward || page > (expected ?? -1), shelfPage(id, defaults: defaults) == expected else { return false }
        defaults.removeObject(forKey: shelfKey(id) + ".edition")
        defaults.set(page, forKey: shelfKey(id))
        return true
    }

    static func resume(url: URL, shelfID: UUID?, pageCount: Int, defaults: UserDefaults = .standard) -> Int {
        guard pageCount > 0 else { return 0 }
        let namedPosition = shelfID.flatMap { defaults.object(forKey: shelfKey($0)) as? Int }
        let page = namedPosition ?? defaults.integer(forKey: pathKey(url))
        return min(max(0, page), pageCount - 1)
    }

    /// Only call after successfully showing the page. Retain the old path key for unshelved reading.
    static func record(_ page: Int, url: URL, shelfID: UUID?, groupID: UUID? = nil, edition: ShioriBookEdition? = nil,
                       defaults: UserDefaults = .standard) {
        defaults.set(page, forKey: pathKey(url))
        if let shelfID {
            if edition != displayedEdition(shelfID, defaults: defaults) {
                let key = shelfKey(shelfID) + ".edition"
                if let edition { defaults.set(try? JSONEncoder().encode(edition), forKey: key) }
                else { defaults.removeObject(forKey: key) }
            }
            defaults.set(page, forKey: shelfKey(shelfID))
            recordVolume(shelfID, groupID: groupID, defaults: defaults)
        }
    }

    private static func recordVolume(_ id: UUID, groupID: UUID?, defaults: UserDefaults) {
        defaults.set(Date(), forKey: lastReadKey(id))
        if let groupID, defaults.string(forKey: groupVolumeKey(groupID)) != id.uuidString {
            defaults.set(id.uuidString, forKey: groupVolumeKey(groupID))
        }
    }

    static func forgetShelfPosition(_ id: UUID, managedArchive: URL? = nil, defaults: UserDefaults = .standard) {
        // Only app-owned paths disappear with their entry. External files can still be reopened.
        if let managedArchive {
            defaults.removeObject(forKey: pathKey(managedArchive))
            defaults.removeObject(forKey: textKey(managedArchive, shelfID: nil))
        }
        defaults.removeObject(forKey: shelfKey(id))
        defaults.removeObject(forKey: lastReadKey(id))
        defaults.removeObject(forKey: shelfKey(id) + ".edition")
        defaults.removeObject(forKey: shelfKey(id) + ".textOffset")
        // Keep the group's last volume ID so it can report a missing volume instead of jumping.
    }

    static func forgetGroup(_ id: UUID, defaults: UserDefaults = .standard) {
        defaults.removeObject(forKey: groupVolumeKey(id))
    }
}
