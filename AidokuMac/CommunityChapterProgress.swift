import Foundation

struct CommunityChapterProgress {
    let pageKey: String

    var completedKey: String { pageKey + ".completed" }

    var savedPageIndex: Int {
        UserDefaults.standard.integer(forKey: pageKey)
    }

    init(sourceID: String, mangaKey: String, chapterKey: String) {
        let components = [sourceID, mangaKey, chapterKey]
            .map { Data($0.utf8).base64EncodedString() }
        // Keep using the existing resume key so previously saved pages still work.
        pageKey = "reader.community.page." + components.joined(separator: ".")
    }

    func recordDisplayedPage(_ index: Int, pageCount: Int) {
        guard index >= 0, index < pageCount else { return }

        UserDefaults.standard.set(index, forKey: pageKey)
        if index == pageCount - 1 {
            markRead()
        }
    }

    func markRead() {
        UserDefaults.standard.set(true, forKey: completedKey)
    }

    func markUnread() {
        let defaults = UserDefaults.standard
        defaults.removeObject(forKey: pageKey)
        defaults.removeObject(forKey: completedKey)
    }
}
