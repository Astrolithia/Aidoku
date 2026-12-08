import Foundation

nonisolated struct CommunityChapterProgress {
    let pageKey: String

    var completedKey: String { pageKey + ".completed" }
    var importedResumeKey: String { pageKey + ".importedResume" }
    private var lastReadKey: String { pageKey + ".lastRead" }
    private var singlePagesKey: String { pageKey + ".singlePages" }
    private var textOffsetKey: String { pageKey + ".textOffset" }

    var savedTextOffset: Int { UserDefaults.standard.integer(forKey: textOffsetKey) }

    @MainActor
    func recordTextPosition(_ offset: Int, reachedEnd: Bool) {
        UserDefaults.standard.set(offset, forKey: textOffsetKey)
        recordDisplayedPage(0, pageCount: 1, marksCompletion: reachedEnd)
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
        pageKey = "reader.community.page." + components.joined(separator: ".")
    }

    @MainActor
    func recordDisplayedPage(
        _ index: Int, pageCount: Int, marksCompletion: Bool = true, in defaults: UserDefaults = .standard
    ) {
        guard index >= 0, index < pageCount else { return }

        defaults.set(index, forKey: pageKey)
        defaults.set(Date(), forKey: lastReadKey)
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
    }
}
