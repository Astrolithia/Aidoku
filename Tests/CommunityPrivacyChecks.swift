import Foundation

@main
struct CommunityPrivacyChecks {
    @MainActor static func main() throws {
        var gate = CommunityLockState(enabled: false)
        precondition(!gate.locked && gate.begin(.unlock) == nil)
        let rejected = gate.begin(.enable)!
        precondition(gate.begin(.enable) == nil && !gate.enabled)
        gate.finish(rejected, success: false)
        precondition(!gate.enabled)
        let enable = gate.begin(.enable)!
        gate.finish(enable, success: true)
        precondition(gate.enabled && !gate.locked)
        gate = CommunityLockState(enabled: gate.enabled)
        precondition(gate.locked && gate.begin(.disable) == nil)
        let old = gate.begin(.unlock)!
        gate.lock() // background / sleep invalidates the old prompt
        let current = gate.begin(.unlock)!
        precondition(!gate.finish(old, success: true) && gate.locked && gate.pending == current)
        gate.finish(current, success: false)
        precondition(gate.locked)
        let unlock = gate.begin(.unlock)!
        gate.finish(unlock, success: true)
        precondition(!gate.locked && gate.enabled)
        let disable = gate.begin(.disable)!
        precondition(gate.locked && gate.enabled)
        gate.lock()
        precondition(!gate.finish(disable, success: true) && gate.enabled && gate.locked)
        let retry = gate.begin(.unlock)!
        gate.finish(retry, success: true)
        let confirmed = gate.begin(.disable)!
        gate.finish(confirmed, success: true)
        gate.lock()
        precondition(!gate.enabled && !gate.locked)
        print("App lock: cold start, cancellation, concurrent prompts, stale callbacks and disable passed")

        let suite = "Shiori.PrivacyTests.\(UUID().uuidString)"
        let defaults = UserDefaults(suiteName: suite)!
        defer { defaults.removePersistentDomain(forName: suite) }
        let normal = CommunityReadingPolicy(defaults: defaults)
        let chapter = CommunityChapterProgress(sourceID: "test", mangaKey: "work", chapterKey: "one")
        let novel = CommunityChapterProgress(sourceID: "test", mangaKey: "work", chapterKey: "two")
        let shelf = UUID(), group = UUID(), path = URL(fileURLWithPath: "/fixture/book")
        func read(_ policy: CommunityReadingPolicy, page: Int) {
            policy.record {
                chapter.recordDisplayedPage(page, pageCount: 10, isImageChapter: true, in: defaults)
                novel.recordTextPosition(page * 100, reachedEnd: page == 9, in: defaults)
                LocalComicReadingPosition.record(page, url: path, shelfID: shelf, groupID: group, defaults: defaults)
                LocalComicReadingPosition.recordText(page * 100, url: path, shelfID: shelf, groupID: group, defaults: defaults)
            }
        }
        read(normal, page: 2)
        defaults.set(true, forKey: CommunityReadingPolicy.key)
        let hidden = CommunityReadingPolicy(defaults: defaults)
        defaults.set(false, forKey: CommunityReadingPolicy.key) // another window
        precondition(!hidden.recordsActivity && normal.recordsActivity)
        let before = defaults.persistentDomain(forName: suite)! as NSDictionary
        read(hidden, page: 9)
        precondition(before.isEqual(to: defaults.persistentDomain(forName: suite)!))
        precondition(chapter.resumePageIndex(pageCount: 10, allowsImportedResume: true, in: defaults) == 2)
        precondition(!defaults.bool(forKey: chapter.completedKey) && !defaults.bool(forKey: novel.completedKey))
        precondition(LocalComicReadingPosition.resume(url: path, shelfID: shelf, pageCount: 10, defaults: defaults) == 2)
        precondition(LocalComicReadingPosition.textOffset(url: path, shelfID: shelf, defaults: defaults) == 200)
        read(CommunityReadingPolicy(defaults: defaults), page: 9)
        precondition(defaults.bool(forKey: chapter.completedKey) && defaults.bool(forKey: novel.completedKey))
        print("Private reader: session isolation, chapter marks, text offsets, local shelf and normal resumption passed")
    }
}
