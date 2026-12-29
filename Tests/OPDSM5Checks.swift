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

        let invalidPage = Data(String(decoding: remoteBehindData, as: UTF8.self).replacingOccurrences(of: #""page":0"#, with: #""page":1"#).utf8)
        precondition((try? localNovelProgress.response(invalidPage)) == nil)
        LocalComicReadingPosition.recordText(120_001, url: novelFileURL, shelfID: boundNovelEntry.id, groupID: nil, edition: novelEdition, defaults: defaults)
        let pastEnd = try ShioriReadingProgress(entry: boundNovelEntry, edition: novelEdition, isPrivate: false, defaults: defaults)
        precondition(pastEnd.exceedsServerLength && !pastEnd.canSubmit(to: remoteBehind))
        precondition((try? pastEnd.submission(to: remoteBehind)) == nil)
        precondition(LocalComicReadingPosition.shelfTextOffset(boundNovelEntry.id, defaults: defaults) == 120_001)
        LocalComicReadingPosition.recordText(18_500, url: novelFileURL, shelfID: boundNovelEntry.id, groupID: nil, edition: novelEdition, defaults: defaults)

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

        // 6. Bidirectional local <-> server bookmark sync & token_scope summary decoding.
        let summaryJSON = Data(#"{"series":3,"books":7,"novels":2,"changes":12,"token_scope":"write"}"#.utf8)
        let summary = try library.summary(summaryJSON)
        precondition(summary.novels == 2 && summary.isWriteToken && !summary.isReadOnlyToken)
        let roSummary = try library.summary(Data(#"{"series":3,"books":7,"changes":12,"token_scope":"read"}"#.utf8))
        precondition(roSummary.isReadOnlyToken && !roSummary.isWriteToken)

        let localBookPath = "/synthetic/shelf/nov1.epub"
        let jumpTarget = try ShioriReadingProgress(entry: boundNovelEntry, edition: novelEdition, isPrivate: false, defaults: defaults)
        let invalid = try ShioriRemoteBookmarks.decodeList(Data(#"{"items":[{"id":"old","book_id":"nov_1","asset_version":1,"format":"epub","page":0,"text_offset":77,"created_at":100},{"id":"overflow","book_id":"nov_1","asset_version":2,"format":"epub","page":0,"text_offset":120001,"created_at":100},{"id":"wrong","book_id":"nov_1","asset_version":2,"format":"cbz","page":1,"created_at":100}]}"#.utf8), expectedBookID: "nov_1")
        precondition(bmStore.importRemoteBookmarks(invalid, bookKey: localBookPath, edition: novelEdition) == 0)
        for bookmark in invalid {
            do {
                try jumpTarget.jump(to: bookmark, defaults: defaults)
                preconditionFailure("A stale or out-of-bounds bookmark must not be applied")
            } catch ShioriRemoteBookmarks.Failure.invalidResponse {}
        }
        precondition(LocalComicReadingPosition.shelfTextOffset(boundNovelEntry.id, defaults: defaults) == 42_000)
        try jumpTarget.jump(to: decodedRemote[0], defaults: defaults)
        precondition(LocalComicReadingPosition.shelfTextOffset(boundNovelEntry.id, defaults: defaults) == 18_500)
        precondition(LocalComicReadingPosition.displayedEdition(boundNovelEntry.id, defaults: defaults) == nil)
        LocalComicReadingPosition.forgetShelfPosition(boundNovelEntry.id, defaults: defaults)
        do {
            try jumpTarget.jump(to: decodedRemote[0], defaults: defaults)
            preconditionFailure("A stale jump must not recreate a removed shelf position")
        } catch ShioriReadingProgress.Failure.changed {}
        precondition(LocalComicReadingPosition.shelfTextOffset(boundNovelEntry.id, defaults: defaults) == nil)

        let importedCount = bmStore.importRemoteBookmarks(decodedRemote, bookKey: localBookPath, chapterKey: "local-pages", edition: novelEdition, isPrivate: false)
        precondition(importedCount == 1)
        // Re-importing the exact same remote bookmark is idempotent (0 duplicates) and visible across iOS/macOS chapter keys.
        precondition(bmStore.importRemoteBookmarks(decodedRemote, bookKey: localBookPath, chapterKey: "local-ios-uuid", edition: novelEdition, isPrivate: false) == 0)
        precondition(bmStore.bookmarks(sourceID: ShioriBookmarkStore.localSourceID, bookKey: localBookPath, chapterKey: "local-ios-uuid").count == 1)

        // Adding a new local bookmark produces exactly 1 unsynced payload until marked synced.
        let localOnly = bmStore.add(
            sourceID: ShioriBookmarkStore.localSourceID,
            bookKey: localBookPath,
            chapterKey: "local-pages",
            format: .epub,
            textOffset: 54_000,
            label: "终章伏笔",
            excerpt: "银色书签滑落",
            editionVersion: 2,
            isPrivate: false
        )!
        bmStore.updateLabel(id: localOnly.id, label: "终章核心伏笔")
        let unsynced = bmStore.unsyncedPayloads(bookKey: localBookPath, edition: novelEdition, existingRemote: decodedRemote)
        precondition(unsynced.count == 1 && unsynced[0].localID == localOnly.id && unsynced[0].payload.text_offset == 54_000 && unsynced[0].payload.label == "终章核心伏笔")
        let shortEdition = ShioriBookEdition(id: "nov_1", version: 2, pages: 80, format: .epub, characters: 53_999)
        precondition(bmStore.unsyncedPayloads(bookKey: localBookPath, edition: shortEdition, existingRemote: decodedRemote).isEmpty)
        bmStore.markSynced(id: localOnly.id, remoteID: "bm_2", editionVersion: 2)
        let afterSyncRemote = try ShioriRemoteBookmarks.decodeList(
            Data(#"{"items":[{"id":"bm_1","book_id":"nov_1","asset_version":2,"format":"epub","page":0,"text_offset":18500,"created_at":100},{"id":"bm_2","book_id":"nov_1","asset_version":2,"format":"epub","page":0,"text_offset":54000,"label":"终章核心伏笔","created_at":101}]}"#.utf8),
            expectedBookID: "nov_1"
        )
        precondition(bmStore.unsyncedPayloads(bookKey: localBookPath, edition: novelEdition, existingRemote: afterSyncRemote).isEmpty)

        // Removing a managed copy clears both reader formats and synced mirrors, not other works.
        let archive = URL(fileURLWithPath: "/synthetic/shelf/subfolder/../nov1.epub")
        let localSource = ShioriBookmarkStore.localSourceID
        let otherPath = localBookPath + ".copy"
        _ = bmStore.add(sourceID: localSource, bookKey: localBookPath, chapterKey: "local-ios-uuid", format: .cbz, page: 7)
        _ = bmStore.add(sourceID: localSource, bookKey: otherPath, chapterKey: "local-pages", format: .cbz, page: 7)
        _ = bmStore.add(sourceID: "community", bookKey: localBookPath, chapterKey: "1", format: .cbz, page: 7)
        let remaining = bmStore.items.filter { $0.sourceID != localSource || $0.bookKey != localBookPath }
        precondition(bmStore.items.count == remaining.count + 3)
        bmStore.removeLocalBookmarks(for: archive)
        precondition(bmStore.items == remaining)
        bmStore.removeLocalBookmarks(for: archive)
        precondition(ShioriBookmarkStore(defaults: defaults).items == remaining)

        let external = URL(fileURLWithPath: otherPath)
        let externalID = UUID()
        LocalComicReadingPosition.record(3, url: external, shelfID: externalID, defaults: defaults)
        LocalComicReadingPosition.recordText(123, url: external, shelfID: externalID, groupID: nil, defaults: defaults)
        LocalComicReadingPosition.forgetShelfPosition(externalID, defaults: defaults)
        precondition(LocalComicReadingPosition.shelfPage(externalID, defaults: defaults) == nil)
        precondition(LocalComicReadingPosition.shelfTextOffset(externalID, defaults: defaults) == nil)
        precondition(LocalComicReadingPosition.resume(url: external, shelfID: nil, pageCount: 5, defaults: defaults) == 3)
        precondition(LocalComicReadingPosition.textOffset(url: external, shelfID: nil, defaults: defaults) == 123)
        precondition(bmStore.bookmarks(sourceID: localSource, bookKey: otherPath).count == 1)

        let removedID = UUID()
        LocalComicReadingPosition.record(4, url: archive, shelfID: removedID, defaults: defaults)
        LocalComicReadingPosition.recordText(321, url: archive, shelfID: removedID, groupID: nil, defaults: defaults)
        precondition(LocalComicReadingPosition.resume(url: archive, shelfID: nil, pageCount: 9, defaults: defaults) == 4)
        precondition(LocalComicReadingPosition.textOffset(url: archive, shelfID: nil, defaults: defaults) == 321)
        LocalComicReadingPosition.forgetShelfPosition(removedID, managedArchive: archive, defaults: defaults)
        precondition(LocalComicReadingPosition.shelfPage(removedID, defaults: defaults) == nil)
        precondition(LocalComicReadingPosition.shelfTextOffset(removedID, defaults: defaults) == nil)
        precondition(LocalComicReadingPosition.resume(url: archive, shelfID: nil, pageCount: 9, defaults: defaults) == 0)
        precondition(LocalComicReadingPosition.textOffset(url: archive, shelfID: nil, defaults: defaults) == 0)

        print("Shiori M5 novel EPUB separation, categories, missing-volume analysis, character-offset progress, bookmarks and managed removal passed")
    }
}
