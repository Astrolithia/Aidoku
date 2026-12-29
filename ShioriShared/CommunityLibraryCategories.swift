import Foundation

/// A local index kept separately from the library and reading progress.
nonisolated struct CommunityLibraryCategories: Codable, Equatable, Sendable {
    struct WorkID: Codable, Hashable, Sendable {
        let sourceID: String
        let mangaKey: String
    }

    struct Category: Codable, Equatable, Identifiable, Sendable {
        let id: UUID
        fileprivate(set) var name: String
        fileprivate(set) var members: Set<WorkID> = []
    }

    struct UpstreamCategory: Sendable {
        let name: String
        var members: Set<WorkID> = []
    }

    /// Upstream categories have titles rather than UUIDs. Resolve them against the live index
    /// each time so that importing the same file twice never makes duplicate categories.
    func upstreamActions(_ categories: [UpstreamCategory], installedSourceIDs: Set<String>) -> [MissingCategory] {
        let existing = Dictionary(uniqueKeysWithValues: self.categories.map { (Self.nameKey($0.name), $0.id) })
        return categories.map { row in
            let id = existing[Self.nameKey(row.name)]
            let members = row.members.filter { installedSourceIDs.contains($0.sourceID) }
            return MissingCategory(id: id ?? UUID(), name: row.name, canCreate: id == nil, members: members)
        }
    }

    struct MissingCategory: Sendable {
        let id: UUID
        let name: String
        let canCreate: Bool
        let members: Set<WorkID>
    }

    enum CategoryError: LocalizedError, Equatable {
        case emptyName, nameTooLong, invalidName, duplicateName, missingCategory, missingWork, invalidFile

        var errorDescription: String? {
            switch self {
            case .emptyName: "请输入分类名称。"
            case .nameTooLong: "分类名称最多 40 个字，且不能超过 1,024 个 UTF-8 字节。请缩短名称。"
            case .invalidName: "分类名称包含无效字符，请重新输入。"
            case .duplicateName: "已经有同名分类。"
            case .missingCategory: "这个分类已不存在。"
            case .missingWork: "这部作品已不在书库中。"
            case .invalidFile: "书库分类文件损坏，未覆盖原数据。"
            }
        }
    }

    private(set) var categories: [Category] = []

    var membershipByWork: [WorkID: Set<UUID>] {
        var index: [WorkID: Set<UUID>] = [:]
        for category in categories {
            for work in category.members { index[work, default: []].insert(category.id) }
        }
        return index
    }

    func categoryIDs(for work: WorkID) -> Set<UUID> {
        Set(categories.lazy.filter { $0.members.contains(work) }.map(\.id))
    }

    mutating func create(named input: String) throws -> UUID {
        let name = try checkedName(input)
        let id = UUID()
        categories.append(Category(id: id, name: name))
        return id
    }

    mutating func rename(_ id: UUID, to input: String) throws {
        guard let index = categories.firstIndex(where: { $0.id == id }) else { throw CategoryError.missingCategory }
        let name = try checkedName(input, excluding: id)
        categories[index].name = name
    }

    mutating func delete(_ id: UUID) {
        categories.removeAll { $0.id == id }
    }

    mutating func assign(_ ids: Set<UUID>, to work: WorkID) throws {
        guard ids.isSubset(of: Set(categories.map(\.id))) else { throw CategoryError.missingCategory }
        for index in categories.indices {
            if ids.contains(categories[index].id) {
                categories[index].members.insert(work)
            } else {
                categories[index].members.remove(work)
            }
        }
    }

    mutating func restoreMissingCategories(
        _ actions: [MissingCategory], allowing works: Set<WorkID>
    ) -> (categories: Int, memberships: Int) {
        let alreadyClassified = Set(membershipByWork.keys)
        var byID = Dictionary(uniqueKeysWithValues: categories.indices.map { (categories[$0].id, $0) })
        var names = Set(categories.map { Self.nameKey($0.name) })
        var created = 0
        var assigned = 0
        for action in actions {
            let index: Int
            if let existing = byID[action.id] {
                index = existing
            } else if action.canCreate {
                var name = action.name
                var sequence = 2
                while !names.insert(Self.nameKey(name)).inserted {
                    let suffix = "（备份 \(sequence)）"
                    var prefix = action.name.prefix(Self.maxNameCharacters - suffix.count)
                    while prefix.utf8.count + suffix.utf8.count > Self.maxNameBytes {
                        prefix.removeLast()
                    }
                    name = String(prefix) + suffix
                    sequence += 1
                }
                index = categories.count
                byID[action.id] = index
                categories.append(.init(id: action.id, name: name))
                created += 1
            } else { continue }
            // Do not alter classifications the user already set, even if the backup has other memberships.
            let members = action.members.intersection(works).subtracting(alreadyClassified)
            let before = categories[index].members.count
            categories[index].members.formUnion(members)
            assigned += categories[index].members.count - before
        }
        return (created, assigned)
    }

    static func read(from url: URL) throws -> Self {
        let index = try JSONDecoder().decode(Self.self, from: Data(contentsOf: url))
        var names: Set<String> = []
        var ids: Set<UUID> = []
        for category in index.categories {
            // Keep older local names readable so the user can rename them to repair export.
            guard !category.name.isEmpty, category.name.count <= maxNameCharacters,
                  category.name == category.name.trimmingCharacters(in: .whitespacesAndNewlines),
                  names.insert(nameKey(category.name)).inserted, ids.insert(category.id).inserted else {
                throw CategoryError.invalidFile
            }
        }
        return index
    }

    func write(to url: URL) throws {
        try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
        try JSONEncoder().encode(self).write(to: url, options: .atomic)
    }

    private static let maxNameCharacters = 40
    private static let maxNameBytes = 1024

    static func nameError(_ name: String) -> CategoryError? {
        guard !name.isEmpty else { return .emptyName }
        guard name.utf8.count <= maxNameBytes, name.count <= maxNameCharacters else { return .nameTooLong }
        guard !name.contains("\0"), name == name.trimmingCharacters(in: .whitespacesAndNewlines) else { return .invalidName }
        return nil
    }

    private func checkedName(_ input: String, excluding id: UUID? = nil) throws -> String {
        let name = input.trimmingCharacters(in: .whitespacesAndNewlines)
        if let error = Self.nameError(name) { throw error }
        let key = Self.nameKey(name)
        guard !categories.contains(where: { $0.id != id && Self.nameKey($0.name) == key }) else {
            throw CategoryError.duplicateName
        }
        return name
    }

    static func nameKey(_ name: String) -> String {
        name.folding(options: [.caseInsensitive, .widthInsensitive], locale: Locale(identifier: "en_US_POSIX"))
    }
}
