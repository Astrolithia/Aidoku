import Foundation

nonisolated struct CommunityChapterProgress {
    let pageKey: String

    var completedKey: String { pageKey + ".completed" }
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
    }

    var lastReadAt: Date? {
        let defaults = UserDefaults.standard
        guard defaults.object(forKey: pageKey) != nil else { return nil }
        // Older app versions saved the page but not when it was read.
        return (defaults.object(forKey: lastReadKey) as? Date) ?? .distantPast
    }

    var savedPageIndex: Int {
        UserDefaults.standard.integer(forKey: pageKey)
    }

    init(sourceID: String, mangaKey: String, chapterKey: String) {
        let components = [sourceID, mangaKey, chapterKey]
            .map { Data($0.utf8).base64EncodedString() }
        // Keep using the existing resume key so previously saved pages still work.
        pageKey = "reader.community.page." + components.joined(separator: ".")
    }

    @MainActor
    func recordDisplayedPage(_ index: Int, pageCount: Int, marksCompletion: Bool = true) {
        guard index >= 0, index < pageCount else { return }

        let defaults = UserDefaults.standard
        defaults.set(index, forKey: pageKey)
        defaults.set(Date(), forKey: lastReadKey)
        if marksCompletion && index == pageCount - 1 {
            markRead()
        }
    }

    @MainActor
    func markRead() {
        UserDefaults.standard.set(true, forKey: completedKey)
    }

    @MainActor
    func markUnread() {
        let defaults = UserDefaults.standard
        defaults.removeObject(forKey: pageKey)
        defaults.removeObject(forKey: completedKey)
        defaults.removeObject(forKey: lastReadKey)
        defaults.removeObject(forKey: textOffsetKey)
    }
}
