import Foundation

nonisolated struct CommunityChapterProgress {
    static let marksChanged = Notification.Name("community.chapter.marksChanged")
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
            guard let image = state.displayedImagePage(in: values) else { return nil }
            return .init(chapter: chapter, dateRead: dateRead ?? .distantPast, kind: .resume(pageNumber: image.number, totalPages: image.total))
        }
    }

    /// Snapshot dates for all chapters of these exact works, including positions outside the
    /// downloaded subset or the bounded history list. Never change progress during this lookup.
    static func lastReadDates(
        for works: Set<CommunityLibraryCategories.WorkID>, in defaults: UserDefaults = .standard
    ) -> [CommunityLibraryCategories.WorkID: [String: Date]] {
        guard !works.isEmpty else { return [:] }
        let values = defaults.dictionaryRepresentation()
        let supplements = [".textOffset", ".importedResume"]
        var seen = Set<CommunityBackupReconciliation.ChapterID>()
        var dates: [CommunityLibraryCategories.WorkID: [String: Date]] = [:]
        for key in values.keys where key.hasPrefix(storagePrefix) {
            let suffix = supplements.first(where: key.hasSuffix)
            let base = suffix.map { String(key.dropLast($0.count)) } ?? key
            guard let id = backupChapterID(for: base),
                  works.contains(.init(sourceID: id.work.sourceID, mangaKey: id.work.mangaKey)), seen.insert(id).inserted else { continue }
            let state = Self(sourceID: id.work.sourceID, mangaKey: id.work.mangaKey, chapterKey: id.chapterKey)
            let date: Date?
            if values[state.pageKey] != nil || values[state.textOffsetKey] != nil {
                date = (values[state.lastReadKey] as? Date) ?? .distantPast
            } else if values[state.completedKey] as? Bool != true,
                      let bytes = values[state.importedResumeKey] as? Data,
                      let hint = try? PropertyListDecoder().decode(CommunityBackupResumePages.Position.self, from: bytes),
                      hint.pageIndex(matching: hint.pageCount) != nil {
                date = hint.dateRead ?? .distantPast
            } else { date = nil }
            if let date, date.timeIntervalSinceReferenceDate.isFinite {
                dates[.init(sourceID: id.work.sourceID, mangaKey: id.work.mangaKey), default: [:]][id.chapterKey] = date
            }
        }
        return dates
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

    /// Only show a page fraction when the saved index belongs to the same image snapshot.
    func displayedImagePage(in defaults: UserDefaults = .standard) -> (number: Int, total: Int)? {
        Self.verifiedImagePage(index: defaults.object(forKey: pageKey) as? Int, pair: defaults.array(forKey: imagePositionKey) as? [Int])
    }

    // Recording text clears imagePosition, but recording images can leave an older text offset.
    // Only a matching image snapshot takes precedence, including for pre-existing mixed records.
    private func displayedImagePage(in values: [String: Any]) -> (number: Int, total: Int)? {
        Self.verifiedImagePage(index: values[pageKey] as? Int, pair: values[imagePositionKey] as? [Int])
    }

    private static func verifiedImagePage(index: Int?, pair: [Int]?) -> (number: Int, total: Int)? {
        guard let index, let pair, pair.count == 2,
              pair[0] == index, index >= 0, index < pair[1], pair[1] <= Int(Int16.max) else { return nil }
        return (index + 1, pair[1])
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
        if defaults === UserDefaults.standard { NotificationCenter.default.post(name: Self.marksChanged, object: nil) }
        if defaults.data(forKey: importedResumeKey)?.isEmpty == false {
            defaults.removeObject(forKey: importedResumeKey)
        }
    }

    @MainActor
    func removeLocalReaderSettings(in defaults: UserDefaults = .standard) {
        defaults.removeObject(forKey: singlePagesKey)
        defaults.removeObject(forKey: rotationsKey)
        markUnread(in: defaults)
    }

    func markUnread(in defaults: UserDefaults = .standard) {
        defaults.removeObject(forKey: pageKey)
        defaults.removeObject(forKey: completedKey)
        defaults.removeObject(forKey: lastReadKey)
        defaults.removeObject(forKey: textOffsetKey)
        defaults.removeObject(forKey: importedResumeKey)
        defaults.removeObject(forKey: imagePositionKey)
        if defaults === UserDefaults.standard { NotificationCenter.default.post(name: Self.marksChanged, object: nil) }
    }
}

extension CommunityChapterProgress {
    /// Check the union before writing even the first mark or book. A restored work can
    /// bring back old progress that was outside the pre-import safety snapshot.
    nonisolated static func validateBackupMerge(
        for works: Set<CommunityMacBackup.Work>, adding candidates: [CommunityBackupReconciliation.ChapterID],
        in defaults: UserDefaults = .standard
    ) throws {
        guard !works.isEmpty else { return }
        let limit = CommunityMacBackup.maxProgress
        // Each exportable chapter owns at least one key. Most imports need no chapter scan.
        let values = defaults.dictionaryRepresentation()
        guard values.count > limit - candidates.count else { return }
        let local = macBackupProgress(for: works, in: defaults, values: values)
        guard local.count <= limit else { throw CommunityMacBackup.Failure.progressLimit }
        guard candidates.count > limit - local.count else { return }
        var known = Set(local.compactMap(\.chapterID))
        for id in candidates {
            try Task.checkCancellation()
            guard works.contains(.init(sourceID: id.work.sourceID, mangaKey: id.work.mangaKey)), !known.contains(id) else { continue }
            let state = Self(sourceID: id.work.sourceID, mangaKey: id.work.mangaKey, chapterKey: id.chapterKey)
            // Some saved local positions are protected even when they cannot be exported.
            guard values[state.pageKey] == nil, values[state.textOffsetKey] == nil,
                  values[state.completedKey] as? Bool != true,
                  values[state.importedResumeKey] == nil || state.importedResume(in: defaults) == nil else { continue }
            known.insert(id)
            guard known.count <= limit else { throw CommunityMacBackup.Failure.progressLimit }
        }
    }

    nonisolated static func macBackupProgress(
        for works: Set<CommunityMacBackup.Work>, in defaults: UserDefaults = .standard
    ) -> [CommunityMacBackup.Progress] {
        guard !works.isEmpty else { return [] }
        return macBackupProgress(for: works, in: defaults, values: defaults.dictionaryRepresentation())
    }

    nonisolated private static func macBackupProgress(
        for works: Set<CommunityMacBackup.Work>, in defaults: UserDefaults, values: [String: Any]
    ) -> [CommunityMacBackup.Progress] {
        let ids = Set(values.keys.lazy.compactMap { key -> CommunityBackupReconciliation.ChapterID? in
            let supplement = [".textOffset", ".importedResume"].first(where: key.hasSuffix)
            let base = supplement.map { String(key.dropLast($0.count)) } ?? key
            guard let chapter = backupChapterID(for: base),
                  works.contains(.init(sourceID: chapter.work.sourceID, mangaKey: chapter.work.mangaKey)) else { return nil }
            return chapter
        })
        return ids.sorted { ($0.work.sourceID, $0.work.mangaKey, $0.chapterKey) < ($1.work.sourceID, $1.work.mangaKey, $1.chapterKey) }
            .compactMap { id in
                let state = Self(sourceID: id.work.sourceID, mangaKey: id.work.mangaKey, chapterKey: id.chapterKey)
                let completed = values[state.completedKey] as? Bool == true
                var date = (values[state.lastReadKey] as? Date).flatMap { $0.timeIntervalSinceReferenceDate.isFinite ? $0 : nil }
                let image = state.displayedImagePage(in: values)
                let offset = image == nil ? (values[state.textOffsetKey] as? Int).flatMap {
                    (0...CommunityMacBackup.maxTextOffset).contains($0) ? $0 : nil
                } : nil
                var page = offset == nil ? (values[state.pageKey] as? Int).flatMap {
                    (0...CommunityMacBackup.maxPageIndex).contains($0) ? $0 : nil
                } : nil
                var count = image?.total
                if offset == nil, page == nil, let hint = state.importedResume(in: defaults),
                   (1...Int(Int16.max)).contains(hint.pageCount) {
                    page = hint.pageIndex
                    count = hint.pageCount
                    date = date ?? hint.dateRead
                }
                let record = CommunityMacBackup.Progress(work: .init(sourceID: id.work.sourceID, mangaKey: id.work.mangaKey),
                                                         chapterKey: id.chapterKey, completed: completed, pageIndex: page,
                                                         pageCount: count, textOffset: offset, dateRead: date)
                return record.isValid ? record : nil
            }
    }

    @MainActor
    func restoreMacProgress(_ record: CommunityMacBackup.Progress, in defaults: UserDefaults = .standard) throws -> Bool {
        guard record.isValid, !hasSavedProgress(in: defaults) else { return false }
        if let offset = record.textOffset {
            defaults.set(0, forKey: pageKey)
            defaults.set(offset, forKey: textOffsetKey)
        } else if let page = record.pageIndex {
            if let count = record.pageCount, !record.completed,
               let hint = CommunityBackupResumePages.Position(pageNumber: page + 1, totalPages: count, dateRead: record.dateRead) {
                // Like .aib, verify known totals against the actual image chapter before using the offset.
                let encoder = PropertyListEncoder()
                encoder.outputFormat = .binary
                defaults.set(try encoder.encode(hint), forKey: importedResumeKey)
                return true
            }
            defaults.set(page, forKey: pageKey)
            if let count = record.pageCount { defaults.set([page, count], forKey: imagePositionKey) }
        }
        if record.completed { defaults.set(true, forKey: completedKey) }
        if let date = record.dateRead { defaults.set(date, forKey: lastReadKey) }
        return true
    }
}
