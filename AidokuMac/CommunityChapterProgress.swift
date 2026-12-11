import Foundation

nonisolated struct CommunityChapterProgress {
    private static let storagePrefix = "reader.community.page."
    let pageKey: String

    var completedKey: String { pageKey + ".completed" }
    var importedResumeKey: String { pageKey + ".importedResume" }
    private var lastReadKey: String { pageKey + ".lastRead" }
    private var singlePagesKey: String { pageKey + ".singlePages" }
    private var rotationsKey: String { pageKey + ".rotations" }
    private var textOffsetKey: String { pageKey + ".textOffset" }
    private var imagePositionKey: String { pageKey + ".imagePosition" }

    var savedTextOffset: Int { UserDefaults.standard.integer(forKey: textOffsetKey) }

    @MainActor
    func recordTextPosition(_ offset: Int, reachedEnd: Bool, in defaults: UserDefaults = .standard) {
        defaults.set(offset, forKey: textOffsetKey)
        recordDisplayedPage(0, pageCount: 1, marksCompletion: reachedEnd, in: defaults)
    }

    var singlePageOverrides: Set<Int> {
        Set(UserDefaults.standard.array(forKey: singlePagesKey) as? [Int] ?? [])
    }

    @MainActor
    func saveSinglePageOverrides(_ indices: Set<Int>) {
        let defaults = UserDefaults.standard
        if indices.isEmpty {
            defaults.removeObject(forKey: singlePagesKey)
        } else {
            defaults.set(indices.sorted(), forKey: singlePagesKey)
        }
    }

    var pageRotations: [Int: CommunityPageRotation] {
        let stored = UserDefaults.standard.dictionary(forKey: rotationsKey) as? [String: Int] ?? [:]
        var rotations: [Int: CommunityPageRotation] = [:]
        for (key, turns) in stored {
            if let index = Int(key), index >= 0, let turn = CommunityPageRotation(rawValue: turns), turn != .original {
                rotations[index] = turn
            }
        }
        return rotations
    }

    @MainActor
    func savePageRotation(_ rotation: CommunityPageRotation, at index: Int) {
        let defaults = UserDefaults.standard
        var stored = defaults.dictionary(forKey: rotationsKey) as? [String: Int] ?? [:]
        stored[String(index)] = rotation == .original ? nil : rotation.rawValue
        if stored.isEmpty { defaults.removeObject(forKey: rotationsKey) }
        else { defaults.set(stored, forKey: rotationsKey) }
    }

    var isCompleted: Bool { UserDefaults.standard.bool(forKey: completedKey) }

    func hasSavedProgress(in defaults: UserDefaults = .standard) -> Bool {
        defaults.object(forKey: pageKey) != nil
            || defaults.bool(forKey: completedKey)
            || defaults.object(forKey: textOffsetKey) != nil
            || importedResume(in: defaults) != nil
    }

    var lastReadAt: Date? {
        let defaults = UserDefaults.standard
        if defaults.object(forKey: pageKey) != nil {
            // Older app versions saved the page but not when it was read.
            return (defaults.object(forKey: lastReadKey) as? Date) ?? .distantPast
        }
        guard !defaults.bool(forKey: completedKey), defaults.object(forKey: textOffsetKey) == nil,
              let position = importedResume(in: defaults) else { return nil }
        return position.dateRead ?? .distantPast
    }

    static func backupProgress(
        for works: Set<CommunityBackupReconciliation.WorkID>, in defaults: UserDefaults = .standard
    ) -> [CommunityBackupExport.ReadingProgress] {
        guard !works.isEmpty else { return [] }
        let values = defaults.dictionaryRepresentation()
        let chapters = Set(values.keys.lazy.compactMap(backupChapterID).filter { works.contains($0.work) })
        return chapters.sorted { first, second in
            (first.work.sourceID, first.work.mangaKey, first.chapterKey) < (second.work.sourceID, second.work.mangaKey, second.chapterKey)
        }.compactMap { chapter in
            let state = Self(sourceID: chapter.work.sourceID, mangaKey: chapter.work.mangaKey, chapterKey: chapter.chapterKey)
            let dateRead = (values[state.lastReadKey] as? Date).flatMap { $0.timeIntervalSinceReferenceDate.isFinite ? $0 : nil }
            if values[state.completedKey] as? Bool == true {
                return .init(chapter: chapter, dateRead: dateRead ?? .distantPast, kind: .completed)
            }
            guard values[state.textOffsetKey] == nil,
                  let page = values[state.pageKey] as? Int, let position = values[state.imagePositionKey] as? [Int],
                  position.count == 2, position[0] == page, page >= 0, page < position[1],
                  position[1] <= Int(Int16.max) else { return nil }
            return .init(chapter: chapter, dateRead: dateRead ?? .distantPast, kind: .resume(pageNumber: page + 1, totalPages: position[1]))
        }
    }

    static func completedChapters(in defaults: UserDefaults = .standard) -> [CommunityBackupReconciliation.WorkID: Set<String>] {
        // Take one snapshot instead of querying UserDefaults separately for every unread chapter.
        var byWork: [CommunityBackupReconciliation.WorkID: Set<String>] = [:]
        for (key, value) in defaults.dictionaryRepresentation()
        where key.hasPrefix(storagePrefix) && key.hasSuffix(".completed") && value as? Bool == true {
            guard let chapter = backupChapterID(for: key) else { continue }
            byWork[chapter.work, default: []].insert(chapter.chapterKey)
        }
        return byWork
    }

    private static func backupChapterID(for key: String) -> CommunityBackupReconciliation.ChapterID? {
        guard key.hasPrefix(storagePrefix) else { return nil }
        let parts = key.dropFirst(storagePrefix.count).split(separator: ".", omittingEmptySubsequences: false)
        guard parts.count == 3 || (parts.count == 4 && parts[3] == "completed") else { return nil }
        func decode(_ part: Substring) -> String? {
            guard let data = Data(base64Encoded: String(part)), data.base64EncodedString() == part else { return nil }
            return String(data: data, encoding: .utf8)
        }
        return .init(work: .init(sourceID: decode(parts[0]), mangaKey: decode(parts[1])), chapterKey: decode(parts[2]))
    }

    func resumePageIndex(pageCount: Int, allowsImportedResume: Bool, in defaults: UserDefaults = .standard) -> Int {
        guard pageCount > 0 else { return 0 }
        if defaults.object(forKey: pageKey) != nil {
            return min(max(defaults.integer(forKey: pageKey), 0), pageCount - 1)
        }
        guard allowsImportedResume, !defaults.bool(forKey: completedKey),
              defaults.object(forKey: textOffsetKey) == nil else { return 0 }
        return importedResume(in: defaults)?.pageIndex(matching: pageCount) ?? 0
    }

    private func importedResume(in defaults: UserDefaults) -> CommunityBackupResumePages.Position? {
        guard let data = defaults.data(forKey: importedResumeKey), !data.isEmpty,
              let position = try? PropertyListDecoder().decode(CommunityBackupResumePages.Position.self, from: data),
              position.pageIndex(matching: position.pageCount) != nil else { return nil }
        return position
    }

    init(sourceID: String, mangaKey: String, chapterKey: String) {
        let components = [sourceID, mangaKey, chapterKey]
            .map { Data($0.utf8).base64EncodedString() }
        // Keep using the existing resume key so previously saved pages still work.
        pageKey = Self.storagePrefix + components.joined(separator: ".")
    }

    @MainActor
    func recordDisplayedPage(
        _ index: Int, pageCount: Int, marksCompletion: Bool = true, isImageChapter: Bool = false,
        in defaults: UserDefaults = .standard
    ) {
        guard index >= 0, index < pageCount else { return }

        defaults.set(index, forKey: pageKey)
        defaults.set(Date(), forKey: lastReadKey)
        if isImageChapter, pageCount <= Int(Int16.max) {
            // Retain the displayed index with its total so mismatched snapshots aren't exported.
            defaults.set([index, pageCount], forKey: imagePositionKey)
        } else if defaults.object(forKey: imagePositionKey) != nil {
            defaults.removeObject(forKey: imagePositionKey)
        }
        if marksCompletion && index == pageCount - 1 {
            markRead(in: defaults)
        } else if defaults.data(forKey: importedResumeKey)?.isEmpty == false {
            defaults.removeObject(forKey: importedResumeKey)
        }
    }

    @MainActor
    func markRead(in defaults: UserDefaults = .standard) {
        defaults.set(true, forKey: completedKey)
        if defaults.data(forKey: importedResumeKey)?.isEmpty == false {
            defaults.removeObject(forKey: importedResumeKey)
        }
    }

    @MainActor
    func markUnread(in defaults: UserDefaults = .standard) {
        defaults.removeObject(forKey: pageKey)
        defaults.removeObject(forKey: completedKey)
        defaults.removeObject(forKey: lastReadKey)
        defaults.removeObject(forKey: textOffsetKey)
        defaults.removeObject(forKey: importedResumeKey)
        defaults.removeObject(forKey: imagePositionKey)
    }
}
