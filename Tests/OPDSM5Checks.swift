import Foundation

@main
@MainActor
enum OPDSM5Checks {
    static func main() async throws {
        let root = URL(string: "https://host.example/reader/api/v1/series")!
        let library = ShioriServerLibrary(root: root)!

        // 1. M5 Categories & filtered series URLs.
        precondition(library.categoriesURL.absoluteString == "https://host.example/reader/api/v1/categories")
        let catData = Data(#"{"items":[{"name":"轻小说","series":4},{"name":"奇幻","series":2},{"name":"","series":1}]}"#.utf8)
        let cats = try library.decodeCategories(catData)
        precondition(cats == [.init(name: "轻小说", series: 4), .init(name: "奇幻", series: 2)])

        let filteredURL = try library.series(matching: "星海", category: "轻小说", format: .epub)
        let queryItems = URLComponents(url: filteredURL, resolvingAgainstBaseURL: false)?.queryItems ?? []
        precondition(queryItems.contains(.init(name: "q", value: "星海")))
        precondition(queryItems.contains(.init(name: "category", value: "轻小说")))
        precondition(queryItems.contains(.init(name: "format", value: "epub")))

        let patchURL = try library.seriesCategoryURL(seriesID: "ser_novel_1")
        precondition(patchURL.absoluteString == "https://host.example/reader/api/v1/series/ser_novel_1")
        precondition((try? library.seriesCategoryURL(seriesID: "../escape")) == nil)

        // 2. M5 Series & Novel EPUB Catalogue parsing (separated from comic CBZ identity & page model).
        let seriesJSON = Data("""
        {
          "items": [
            {
              "id": "ser_novel_1",
              "title": "异界手札",
              "category": "轻小说",
              "format": "epub",
              "cover_path": "/api/v1/books/nov_1/cover",
              "missing_volumes": [2]
            }
          ]
        }
        """.utf8)
        let seriesFeed = try library.parse(seriesJSON, from: filteredURL)
        precondition(seriesFeed.entries.count == 1)
        precondition(seriesFeed.entries[0].category == "轻小说")
        precondition(seriesFeed.entries[0].mediaFormat == .epub)
        precondition(seriesFeed.entries[0].missingVolumes == [2])

        let booksURL = seriesFeed.entries[0].directory!
        let booksJSON = Data("""
        {
          "series": {
            "id": "ser_novel_1",
            "title": "异界手札",
            "category": "轻小说",
            "format": "epub",
            "missing_volumes": [2],
            "has_unnumbered": true
          },
          "items": [
            {
              "id": "nov_1",
              "legacy_id": "urn:novel:book:aabbcc112233",
              "series_id": "ser_novel_1",
              "title": "异界手札 - 卷01",
              "volume": "1",
              "format": "epub",
              "pages": 80,
              "characters": 120000,
              "asset_version": 2,
              "cover_path": "/api/v1/books/nov_1/cover",
              "download_path": "/api/v1/books/nov_1/download"
            }
          ]
        }
        """.utf8)
        let booksFeed = try library.parse(booksJSON, from: booksURL)
        precondition(booksFeed.seriesID == "ser_novel_1" && booksFeed.seriesCategory == "轻小说")
        precondition(booksFeed.missingVolumes == [2] && booksFeed.hasUnnumberedVolumes == true)
        let novelAcq = booksFeed.entries[0].acquisitions[0]
        precondition(novelAcq.format == .epub && booksFeed.entries[0].archive == nil)
        let novelEdition = novelAcq.edition!
        precondition(novelEdition == .init(id: "nov_1", version: 2, pages: 80, format: .epub, characters: 120000))

        // 3. M5 Missing-volume detection (pure read-only, never auto-fills missing numbers).
        let gap1 = ShioriMissingVolumes.analyze(volumeStrings: ["1", "2", "", "5"])
        precondition(gap1.missing == [3, 4] && gap1.hasUnnumbered == true && gap1.summaryText?.contains("卷3、卷4") == true)
        let gap2 = ShioriMissingVolumes.analyze(titles: ["星海旅记 卷2", "星海旅记 卷4"], seriesTitle: "星海旅记")
        precondition(gap2.missing == [1, 3] && gap2.compactBadgeText == "缺 卷1/卷3")
        let gapOutlier = ShioriMissingVolumes.analyze(volumeStrings: ["1", "2026"])
        precondition(gapOutlier.missing.isEmpty)

        // 4. M5 Novel character-offset progress exchange & conflict protection.
        let suite = "Shiori.M5.Tests.\(UUID().uuidString)"
        let defaults = UserDefaults(suiteName: suite)!
        defer { defaults.removePersistentDomain(forName: suite) }

        var shelfIndex = LocalComicShelfIndex()
        let novelEntry = shelfIndex.insert(
            title: "异界手札 - 卷01",
            bookmark: Data(),
            managedArchive: true,
            managedEPUB: true,
            opdsAcquisitionKey: "nov-key-1"
        )
        shelfIndex.setEdition(novelEdition, for: novelEntry.id)
        let boundNovelEntry = shelfIndex.opdsDownload(for: "nov-key-1")!
        precondition(boundNovelEntry.shioriEdition == novelEdition)

        let novelFileURL = URL(fileURLWithPath: "/synthetic/nov1.epub")
        LocalComicReadingPosition.recordText(18_500, url: novelFileURL, shelfID: boundNovelEntry.id, groupID: nil, edition: novelEdition, defaults: defaults)

        let localNovelProgress = try ShioriReadingProgress(entry: boundNovelEntry, edition: novelEdition, isPrivate: false, defaults: defaults)
        precondition(localNovelProgress.isNovel && localNovelProgress.textOffset == 18_500 && localNovelProgress.page == nil)

        let remoteBehindData = Data(#"{"stored":true,"progress":{"book_id":"nov_1","asset_version":2,"format":"epub","page":0,"text_offset":6000,"status":"reading","revision":3}}"#.utf8)
        let remoteBehind = try localNovelProgress.response(remoteBehindData)
        precondition(localNovelProgress.canSubmit(to: remoteBehind) && !localNovelProgress.canAdopt(remoteBehind))

        let novelSub = try localNovelProgress.submission(to: remoteBehind, now: Date(timeIntervalSince1970: 2000))
        let subObj = try JSONSerialization.jsonObject(with: JSONEncoder().encode(novelSub)) as! [String: Any]
        precondition(subObj["text_offset"] as? Int == 18_500 && subObj["page"] as? Int == 0 && subObj["status"] as? String == "reading")

        let remoteAheadData = Data(#"{"stored":true,"progress":{"book_id":"nov_1","asset_version":2,"format":"epub","page":0,"text_offset":42000,"status":"reading","revision":4}}"#.utf8)
        let remoteAhead = try localNovelProgress.response(remoteAheadData)
        precondition(localNovelProgress.canAdopt(remoteAhead) && !localNovelProgress.canSubmit(to: remoteAhead))
        try await localNovelProgress.apply(
            .adopt,
            comparedWith: remoteAhead,
            current: { try ShioriReadingProgress(entry: boundNovelEntry, edition: novelEdition, isPrivate: false, defaults: defaults) },
            exchange: { _, _ in remoteAhead },
            defaults: defaults
        )
        precondition(LocalComicReadingPosition.shelfTextOffset(boundNovelEntry.id, defaults: defaults) == 42_000)

        // 5. M5 Local & Remote Bookmarks contract.
        let bmStore = ShioriBookmarkStore(defaults: defaults)
        let sampleNovel = "序章 风起于星海之畔。\n\n少年推开古老图书馆的大门，银色书签从泛黄的书页间滑落。"
        let excerpt = ShioriBookmarkStore.makeNovelExcerpt(in: sampleNovel, utf16Offset: 13, maxChars: 24)
        precondition(excerpt.hasPrefix("少年推开古老图书馆的大门"))

        // Incognito never persists local bookmarks.
        precondition(bmStore.add(sourceID: "s1", bookKey: "b1", chapterKey: "c1", format: .epub, textOffset: 13, label: "初遇", excerpt: excerpt, isPrivate: true) == nil)
        let savedBM = bmStore.add(sourceID: "s1", bookKey: "b1", chapterKey: "c1", format: .epub, textOffset: 13, label: "初遇", excerpt: excerpt, isPrivate: false)
        precondition(savedBM != nil && bmStore.bookmarks(sourceID: "s1", bookKey: "b1").count == 1)
        // Near-offset deduplication.
        let dupBM = bmStore.add(sourceID: "s1", bookKey: "b1", chapterKey: "c1", format: .epub, textOffset: 20, label: "初遇", excerpt: excerpt, isPrivate: false)
        precondition(dupBM?.id == savedBM?.id && bmStore.bookmarks(sourceID: "s1", bookKey: "b1").count == 1)
        bmStore.remove(id: savedBM!.id)
        precondition(bmStore.bookmarks(sourceID: "s1", bookKey: "b1").isEmpty)

        let bmEndpoint = try ShioriRemoteBookmarks.bookmarksURL(bookID: "nov_1", in: library)
        precondition(bmEndpoint.absoluteString == "https://host.example/reader/api/v1/books/nov_1/bookmarks")
        let remoteListJSON = Data(#"{"items":[{"id":"bm_1","book_id":"nov_1","asset_version":2,"format":"epub","page":0,"text_offset":18500,"label":"第一章","excerpt":"少年推开古老图书馆的大门","created_at":100}]}"#.utf8)
        let decodedRemote = try ShioriRemoteBookmarks.decodeList(remoteListJSON, expectedBookID: "nov_1")
        precondition(decodedRemote.count == 1 && decodedRemote[0].resolvedTextOffset == 18_500)

        print("Shiori M5 novel EPUB separation, categories, missing-volume analysis, character-offset progress and bookmarks passed")
    }
}
