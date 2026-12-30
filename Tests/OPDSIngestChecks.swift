import Foundation

@main
@MainActor
enum OPDSIngestChecks {
    static func main() throws {
        let root = URL(string: "https://host.example/reader/api/v1/series")!
        let library = ShioriServerLibrary(root: root)!

        let direct = OpenListUpload(address: "https://storage.example/list/", directory: "/115/Books", token: "fixture-only")
        let upload = try direct.request(relativePath: "试刊/卷 1+#%.cbz", size: 1024)
        precondition(upload.url?.absoluteString == "https://storage.example/list/api/fs/put" && upload.httpMethod == "PUT")
        precondition(upload.value(forHTTPHeaderField: "File-Path")?.removingPercentEncoding == "/115/Books/试刊/卷 1+#%.cbz")
        precondition(upload.value(forHTTPHeaderField: "Authorization") == "fixture-only")
        precondition(upload.value(forHTTPHeaderField: "Overwrite") == "false" && upload.value(forHTTPHeaderField: "As-Task") == "false")
        for site in ["http://a", "https://a/?t=x", "https://x@y", "https://a/#t", "https://a/../b", "https://a/%2e%2e"] {
            let bad = OpenListUpload(address: site, directory: "/", token: "fixture-only")
            precondition((try? bad.request(relativePath: "1.cbz", size: 1)) == nil)
        }
        for path in ["../1.cbz", "/x", "x//1", "x\r\nheader", "x\\y"] {
            precondition((try? direct.request(relativePath: path, size: 1)) == nil)
        }
        for path in ["", "115", "//115", "/115/..", "/115/", "/115\\test"] {
            let bad = OpenListUpload(address: direct.address, directory: path, token: "fixture-only")
            precondition((try? bad.request(relativePath: "1.cbz", size: 1)) == nil)
        }
        let ok = Data(#"{"code":200}"#.utf8)
        try OpenListUpload.validate(status: 200, data: ok)
        for (status, body) in [(302, ok), (401, ok), (500, ok), (200, Data()), (200, Data(#"{"code":403,"message":"file exists"}"#.utf8))] {
            precondition((try? OpenListUpload.validate(status: status, data: body)) == nil)
        }
        for (status, body) in [(429, Data()), (200, Data(#"{"code":429,"message":"rate limited"}"#.utf8))] {
            var gotRateLimit = false
            do {
                try OpenListUpload.validate(status: status, data: body)
            } catch ShioriIngest.Failure.rateLimited {
                gotRateLimit = true
            }
            precondition(gotRateLimit, "Expected .rateLimited for 429")
        }

        // Endpoints and ID safety.
        precondition(ShioriIngest.importsURL(in: library).absoluteString == "https://host.example/reader/api/v1/imports")
        let jobURL = try ShioriIngest.importURL(id: "job_1", in: library)
        let uploadURL = try ShioriIngest.uploadURL(id: "job_1", in: library)
        precondition(uploadURL.absoluteString == "https://host.example/reader/api/v1/imports/job_1/upload")
        precondition((try? ShioriIngest.uploadURL(id: "../other", in: library)) == nil)
        for needed in [true, false] {
            let data = try JSONEncoder().encode(["needed": needed])
            let result = try ShioriIngest.uploadNeeded(status: 200, data: data)
            precondition(result == needed)
        }
        for status in [200, 302, 400, 401, 403, 404, 409, 413, 422, 429, 501, 502] {
            precondition((try? ShioriIngest.uploadNeeded(status: status, data: Data("{}".utf8))) == nil)
        }
        let completeURL = try ShioriIngest.completeImportURL(id: "job_1", in: library)
        precondition(jobURL.absoluteString == "https://host.example/reader/api/v1/imports/job_1")
        precondition(completeURL.absoluteString == "https://host.example/reader/api/v1/imports/job_1/complete")
        precondition((try? ShioriIngest.importURL(id: "../secret", in: library)) == nil)
        precondition(library.seriesID(from: URL(string: "https://host.example/reader/api/v1/series/ser_1/books")!) == "ser_1")
        precondition(library.seriesID(from: URL(string: "https://other.example/reader/api/v1/series/ser_1/books")!) == nil)
        precondition(library.bookID(from: URL(string: "https://host.example/reader/api/v1/books/book_9/download")!) == "book_9")
        precondition(library.bookID(from: URL(string: "https://other.example/reader/api/v1/books/book_9/download")!) == nil)
        let delBookNoFile = try library.deleteBookURL(bookID: "book_9", deleteFile: false)
        let delBookWithFile = try library.deleteBookURL(bookID: "book_9", deleteFile: true)
        let delSeriesNoFile = try library.deleteSeriesURL(seriesID: "ser_1", deleteFile: false)
        let delSeriesWithFile = try library.deleteSeriesURL(seriesID: "ser_1", deleteFile: true)
        precondition(delBookNoFile.absoluteString == "https://host.example/reader/api/v1/books/book_9")
        precondition(delBookWithFile.absoluteString == "https://host.example/reader/api/v1/books/book_9?delete_file=true")
        precondition(delSeriesNoFile.absoluteString == "https://host.example/reader/api/v1/series/ser_1")
        precondition(delSeriesWithFile.absoluteString == "https://host.example/reader/api/v1/series/ser_1?delete_file=true")
        precondition((try? library.deleteBookURL(bookID: "../escape", deleteFile: false)) == nil)
        precondition((try? library.deleteSeriesURL(seriesID: "../escape", deleteFile: true)) == nil)

        // Relative path validation.
        for valid in ["星海旅记/星海旅记 - 卷01.cbz", "Sample & Test #1/vol.cbz", "single.cbz", "轻小说/第一卷.epub"] {
            precondition(ShioriIngest.isValidRelativePath(valid), "expected valid path: \(valid)")
        }
        for invalid in ["", "/abs/a.cbz", "a/b/", "a\\b.cbz", "../escape.cbz", "a/../b.cbz", "./a.cbz", "a//b.cbz", " lead/a.cbz", "a/\u{0000}.cbz"] {
            precondition(!ShioriIngest.isValidRelativePath(invalid), "expected invalid path: \(invalid)")
        }

        // Suggested relative path formatting (CBZ, image-EPUB -> CBZ, and native novel EPUB).
        precondition(ShioriIngest.suggestedRelativePath(seriesTitle: "星海旅记", volume: "1", originalFilename: "raw.cbz") == "星海旅记/星海旅记 - 卷01.cbz")
        precondition(ShioriIngest.suggestedRelativePath(seriesTitle: "星海旅记", volume: "12", originalFilename: "raw.cbz") == "星海旅记/星海旅记 - 卷12.cbz")
        precondition(ShioriIngest.suggestedRelativePath(seriesTitle: "星海旅记", volume: "", originalFilename: "序章.cbz") == "星海旅记/序章.cbz")
        precondition(ShioriIngest.suggestedRelativePath(seriesTitle: "星海旅记", volume: "", originalFilename: "图片版.epub", format: .cbz) == "星海旅记/图片版.cbz")
        precondition(ShioriIngest.suggestedRelativePath(seriesTitle: "异界手札", volume: "2", originalFilename: "vol2.epub", format: .epub) == "异界手札/异界手札 - 卷02.epub")
        precondition(ShioriIngest.suggestedRelativePath(seriesTitle: "异界手札", volume: "", originalFilename: "短篇集.epub", format: .epub) == "异界手札/短篇集.epub")

        // Smart filename parsing (release tags, nested brackets, Chinese & Arabic volumes, no false volumes).
        let youjo = ShioriIngestNaming.parseFilename("【Kmoe】幼女战记[卷一].cbz")
        precondition(youjo.seriesTitle == "幼女战记" && youjo.volumeNumber == 1 && youjo.rawVolumeLabel == "卷一" && youjo.hasStructuredHint)
        precondition(ShioriIngestNaming.renderTitle(format: .default, seriesTitle: youjo.seriesTitle, volume: youjo.volumeString, rawVolumeLabel: youjo.rawVolumeLabel, originalFilename: "【Kmoe】幼女战记[卷一].cbz") == "幼女战记 - 卷一")
        precondition(ShioriIngestNaming.renderRelativePath(format: .default, seriesTitle: youjo.seriesTitle, volume: youjo.volumeString, rawVolumeLabel: youjo.rawVolumeLabel, originalFilename: "【Kmoe】幼女战记[卷一].cbz") == "幼女战记/幼女战记 - 卷一.cbz")

        let kuroNeko = ShioriIngestNaming.parseFilename("[Kmoe][黑猫和魔女的课堂]卷01.epub")
        precondition(kuroNeko.seriesTitle == "黑猫和魔女的课堂" && kuroNeko.volumeNumber == 1 && kuroNeko.rawVolumeLabel == "卷01")
        precondition(ShioriIngestNaming.renderTitle(format: .default, seriesTitle: kuroNeko.seriesTitle, volume: kuroNeko.volumeString, rawVolumeLabel: kuroNeko.rawVolumeLabel, originalFilename: "[Kmoe][黑猫和魔女的课堂]卷01.epub") == "黑猫和魔女的课堂 - 卷01")
        precondition(ShioriIngestNaming.renderRelativePath(format: .default, seriesTitle: kuroNeko.seriesTitle, volume: kuroNeko.volumeString, rawVolumeLabel: kuroNeko.rawVolumeLabel, originalFilename: "[Kmoe][黑猫和魔女的课堂]卷01.epub") == "黑猫和魔女的课堂/黑猫和魔女的课堂 - 卷01.cbz")

        let titan = ShioriIngestNaming.parseFilename("【汉化】进击的巨人 第十二卷 (扫描版).cbz")
        precondition(titan.seriesTitle == "进击的巨人" && titan.volumeNumber == 12 && titan.rawVolumeLabel == "第十二卷")
        let noSpace = ShioriIngestNaming.parseFilename("幼女战记卷三.cbz")
        precondition(noSpace.seriesTitle == "幼女战记" && noSpace.volumeNumber == 3 && noSpace.rawVolumeLabel == "卷三")
        let englishVol = ShioriIngestNaming.parseFilename("星海旅记 Vol.04 [高清].cbz")
        precondition(englishVol.seriesTitle == "星海旅记" && englishVol.volumeNumber == 4 && englishVol.rawVolumeLabel == "Vol.04")
        for unnumbered in ["星海旅记 序章.cbz", "特典.cbz", "海贼王 2024.cbz"] {
            precondition(ShioriIngestNaming.parseFilename(unnumbered).volumeNumber == nil, "unexpected volume for \(unnumbered)")
        }

        // Chapter & chapter-range parsing (preserving traditional 話 / simplified 话 verbatim, never misread as 卷50).
        let chapterRanges = [
            ("[Kmoe][黑猫和魔女的课堂]話044-050.epub", "話044-050", 44, 50),
            ("[Kmoe][黑猫和魔女的课堂]話051-055.epub", "話051-055", 51, 55),
            ("[Kmoe][黑猫和魔女的课堂]話056-060.epub", "話056-060", 56, 60),
            ("[Kmoe][黑猫和魔女的课堂]話071-075.epub", "話071-075", 71, 75)
        ]
        for (raw, label, start, end) in chapterRanges {
            let parsed = ShioriIngestNaming.parseFilename(raw)
            precondition(parsed.seriesTitle == "黑猫和魔女的课堂", "series mismatch for \(raw): \(parsed.seriesTitle)")
            precondition(parsed.unitKind == .chapter && parsed.volumeNumber == start && parsed.endNumber == end)
            precondition(parsed.rawVolumeLabel == label && parsed.volumeString == label)
            precondition(ShioriIngestNaming.parseVolumeInput(parsed.volumeString) == start)
            precondition(ShioriIngestNaming.renderTitle(format: .default, seriesTitle: parsed.seriesTitle, volume: parsed.volumeString, rawVolumeLabel: parsed.rawVolumeLabel, originalFilename: raw) == "黑猫和魔女的课堂 - \(label)")
            precondition(ShioriIngestNaming.renderRelativePath(format: .default, seriesTitle: parsed.seriesTitle, volume: parsed.volumeString, rawVolumeLabel: parsed.rawVolumeLabel, originalFilename: raw) == "黑猫和魔女的课堂/黑猫和魔女的课堂 - \(label).cbz")
        }
        let singleChap = ShioriIngestNaming.parseFilename("[Kmoe][黑猫和魔女的课堂]話044.epub")
        precondition(singleChap.seriesTitle == "黑猫和魔女的课堂" && singleChap.unitKind == .chapter && singleChap.volumeNumber == 44 && singleChap.endNumber == nil && singleChap.volumeString == "話044")
        let bracketRange = ShioriIngestNaming.parseFilename("【Kmoe】幼女战记[话01-05].cbz")
        precondition(bracketRange.seriesTitle == "幼女战记" && bracketRange.unitKind == .chapter && bracketRange.volumeNumber == 1 && bracketRange.endNumber == 5 && bracketRange.volumeString == "话01-05")
        let diRange = ShioriIngestNaming.parseFilename("进击的巨人 第44-50话.cbz")
        precondition(diRange.seriesTitle == "进击的巨人" && diRange.unitKind == .chapter && diRange.volumeNumber == 44 && diRange.endNumber == 50 && diRange.volumeString == "第44-50话")
        let chRange = ShioriIngestNaming.parseFilename("星海旅记 Ch.44-50.cbz")
        precondition(chRange.seriesTitle == "星海旅记" && chRange.unitKind == .chapter && chRange.volumeNumber == 44 && chRange.endNumber == 50 && chRange.volumeString == "Ch.44-50")
        let volRange = ShioriIngestNaming.parseFilename("幼女战记 卷01-02.cbz")
        precondition(volRange.seriesTitle == "幼女战记" && volRange.unitKind == .volume && volRange.volumeNumber == 1 && volRange.endNumber == 2 && volRange.volumeString == "卷01-02")

        // Built-in volume presets adapt cleanly for chapters without turning 話044-050 into 卷44 or 卷50.
        precondition(ShioriIngestNaming.renderTitle(format: ShioriIngestNaming.Preset.paddedNumeric.format, seriesTitle: "黑猫和魔女的课堂", volume: "話044-050", rawVolumeLabel: "話044-050", originalFilename: "raw.cbz") == "黑猫和魔女的课堂 - 話44-50")
        precondition(ShioriIngestNaming.renderTitle(format: ShioriIngestNaming.Preset.chineseVolume.format, seriesTitle: "黑猫和魔女的课堂", volume: "話044-050", rawVolumeLabel: "話044-050", originalFilename: "raw.cbz") == "黑猫和魔女的课堂 - 話四十四-五十")
        precondition(ShioriIngestNaming.renderTitle(format: ShioriIngestNaming.Preset.englishVol.format, seriesTitle: "黑猫和魔女的课堂", volume: "話044-050", rawVolumeLabel: "話044-050", originalFilename: "raw.cbz") == "黑猫和魔女的课堂 Ch.44-50")
        precondition(ShioriIngestNaming.displayVolumeBadge(volume: "話045-051", rawVolumeLabel: "話044-050") == "話045-051")
        precondition(ShioriIngestNaming.displayVolumeBadge(volume: "1", rawVolumeLabel: "卷一") == "卷一")
        // Chapter labels mixed with integer volumes must never cause fake missing-volume gap alerts.
        precondition(ShioriMissingVolumes.analyze(volumeStrings: ["1", "2", "3", "話044-050", "話051-055"]).missing.isEmpty)

        // Custom naming templates & presets + double-extension deduplication + persistence.
        precondition(ShioriIngestNaming.renderTitle(format: ShioriIngestNaming.Preset.paddedNumeric.format, seriesTitle: "幼女战记", volume: "1", rawVolumeLabel: "卷一", originalFilename: "【Kmoe】幼女战记[卷一].cbz") == "幼女战记 - 卷01")
        precondition(ShioriIngestNaming.renderRelativePath(format: ShioriIngestNaming.Preset.chineseVolume.format, seriesTitle: "黑猫和魔女的课堂", volume: "12", rawVolumeLabel: "卷12", originalFilename: "raw.cbz") == "黑猫和魔女的课堂/黑猫和魔女的课堂 - 卷十二.cbz")
        precondition(ShioriIngestNaming.renderRelativePath(format: ShioriIngestNaming.Preset.englishVol.format, seriesTitle: "幼女战记", volume: "2", originalFilename: "raw.cbz") == "幼女战记/幼女战记 Vol.02.cbz")
        let customWithExt = ShioriIngestNaming.Format(titleTemplate: "{series} - {vol_raw}.{ext}", pathTemplate: "{series}/{title}.{ext}")
        let customTitle = ShioriIngestNaming.renderTitle(format: customWithExt, seriesTitle: "幼女战记", volume: "1", rawVolumeLabel: "卷一", originalFilename: "【Kmoe】幼女战记[卷一].cbz")
        precondition(customTitle == "幼女战记 - 卷一.cbz")
        precondition(ShioriIngestNaming.renderRelativePath(format: customWithExt, seriesTitle: "幼女战记", volume: "1", rawVolumeLabel: "卷一", title: customTitle, originalFilename: "【Kmoe】幼女战记[卷一].cbz") == "幼女战记/幼女战记 - 卷一.cbz")
        precondition(ShioriIngestNaming.parseVolumeInput("十二") == 12 && ShioriIngestNaming.toChineseNumeral(23) == "二十三")
        let namingSuite = "Shiori.Naming.Tests.\(UUID().uuidString)"
        let namingDefaults = UserDefaults(suiteName: namingSuite)!
        defer { namingDefaults.removePersistentDomain(forName: namingSuite) }
        customWithExt.save(defaults: namingDefaults)
        precondition(ShioriIngestNaming.Format.load(defaults: namingDefaults) == customWithExt)

        // Deterministic series identity & idempotency key (comic and novel namespaces never collide).
        let idA = ShioriIngest.seriesIdentity(for: "星海旅记")
        let idB = ShioriIngest.seriesIdentity(for: "  星海旅记  ")
        let idNovel = ShioriIngest.seriesIdentity(for: "星海旅记", format: .epub)
        precondition(idA == idB && idA.legacyID.hasPrefix("urn:comic:series:") && idA.feed.hasPrefix("series/") && idA.feed.hasSuffix(".xml"))
        precondition(idNovel.legacyID.hasPrefix("urn:novel:series:") && idNovel.legacyID != idA.legacyID && idNovel.feed != idA.feed)
        let sha = String(repeating: "a", count: 64)
        let shaOther = String(repeating: "b", count: 64)
        let key1 = ShioriIngest.idempotencyKey(sha256: sha, relativePath: "星海旅记/星海旅记 - 卷01.cbz")
        let key2 = ShioriIngest.idempotencyKey(sha256: sha, relativePath: "星海旅记/星海旅记 - 卷02.cbz")
        let keyNovel = ShioriIngest.idempotencyKey(sha256: sha, relativePath: "星海旅记/星海旅记 - 卷01.epub", format: .epub)
        precondition(key1 != key2 && key1.hasPrefix("mac-cbz-") && keyNovel.hasPrefix("mac-epub-") && key1.utf8.count <= 200)

        // ComicInfo.xml write + parse round-trip (including XML entity escaping & XXE safety).
        let meta = ShioriIngest.ComicInfoMetadata(
            title: "星海 & <旅记> \"卷04\"",
            series: "星海旅记 · '合成测试'",
            volume: "4",
            writer: "合成作者甲 & 乙"
        )
        let writtenXML = ShioriIngest.writeComicInfoXML(meta, pageCount: 18)
        let roundTripped = ShioriIngest.parseComicInfoXML(writtenXML)
        precondition(roundTripped == meta, "ComicInfo round-trip mismatch: \(String(describing: roundTripped))")
        precondition(ShioriIngest.parseComicInfoXML(Data()) == nil)

        // Batch planning: unified series/writer/category application MUST NOT auto-fill missing volume numbers.
        let batchInput = [
            ShioriIngest.BatchDraft(originalFilename: "v1.cbz", format: .cbz, sha256: sha, seriesTitle: "旧名", title: "第一卷", volume: "1", bookPosition: 1),
            ShioriIngest.BatchDraft(originalFilename: "特典.cbz", format: .cbz, sha256: shaOther, seriesTitle: "旧名", title: "特典番外", volume: "", bookPosition: 2)
        ]
        let updatedBatch = ShioriIngest.BatchPlan.applyOverrides(
            to: batchInput,
            seriesTitle: "星海旅记",
            writer: "作者甲",
            category: "奇幻",
            backend: "openlist-115",
            regeneratePaths: true
        )
        precondition(updatedBatch[0].seriesTitle == "星海旅记" && updatedBatch[0].relativePath == "星海旅记/星海旅记 - 卷01.cbz")
        precondition(updatedBatch[1].volume == "", "Missing volume must remain empty")
        precondition(updatedBatch[1].relativePath == "星海旅记/特典.cbz" && updatedBatch[1].seriesCategory == "奇幻")
        precondition(ShioriIngest.BatchPlan.detectConflicts(in: updatedBatch).isEmpty)

        // Multi-series queue: scoped series override updates only the matching series, leaving other mangas untouched.
        let multiSeriesInput = [
            ShioriIngest.BatchDraft(originalFilename: "【Kmoe】幼女战记[卷一].cbz", format: .cbz, sha256: sha, seriesTitle: "幼女战记", title: "幼女战记 - 卷一", volume: "1", rawVolumeLabel: "卷一", bookPosition: 1),
            ShioriIngest.BatchDraft(originalFilename: "[Kmoe][黑猫和魔女的课堂]卷01.cbz", format: .cbz, sha256: shaOther, seriesTitle: "黑猫和魔女的课堂", title: "黑猫和魔女的课堂 - 卷01", volume: "1", rawVolumeLabel: "卷01", bookPosition: 1)
        ]
        let scopedUpdated = ShioriIngest.BatchPlan.applyOverrides(
            to: multiSeriesInput,
            seriesTitle: "谭雅战记",
            writer: "东条千佳",
            category: "奇幻",
            regeneratePaths: true,
            namingFormat: .default,
            regenerateTitles: true,
            matchingSeries: "幼女战记"
        )
        precondition(scopedUpdated[0].seriesTitle == "谭雅战记" && scopedUpdated[0].title == "谭雅战记 - 卷一" && scopedUpdated[0].relativePath == "谭雅战记/谭雅战记 - 卷一.cbz" && scopedUpdated[0].writer == "东条千佳")
        precondition(scopedUpdated[1].seriesTitle == "黑猫和魔女的课堂" && scopedUpdated[1].title == "黑猫和魔女的课堂 - 卷01" && scopedUpdated[1].relativePath == "黑猫和魔女的课堂/黑猫和魔女的课堂 - 卷01.cbz" && scopedUpdated[1].writer == "")

        // Serial batch cooldown persistence (default 2s, round-trips cleanly).
        let cooldownSuite = "Shiori.Cooldown.Tests.\(UUID().uuidString)"
        let cooldownDefaults = UserDefaults(suiteName: cooldownSuite)!
        defer { cooldownDefaults.removePersistentDomain(forName: cooldownSuite) }
        precondition(ShioriIngest.SerialCooldown.load(defaults: cooldownDefaults) == .short)
        ShioriIngest.SerialCooldown.medium.save(defaults: cooldownDefaults)
        precondition(ShioriIngest.SerialCooldown.load(defaults: cooldownDefaults) == .medium)
        ShioriIngest.SerialCooldown.none.save(defaults: cooldownDefaults)
        precondition(ShioriIngest.SerialCooldown.load(defaults: cooldownDefaults) == .none)

        // Batch conflict detection: same path different SHA-256 & duplicate volume numbers.
        let conflictingBatch = [
            ShioriIngest.BatchDraft(originalFilename: "a.cbz", format: .cbz, sha256: sha, seriesTitle: "星海旅记", title: "卷1A", volume: "1", relativePath: "星海旅记/星海旅记 - 卷01.cbz"),
            ShioriIngest.BatchDraft(originalFilename: "b.cbz", format: .cbz, sha256: shaOther, seriesTitle: "星海旅记", title: "卷1B", volume: "1", relativePath: "星海旅记/星海旅记 - 卷01.cbz")
        ]
        let detected = ShioriIngest.BatchPlan.detectConflicts(in: conflictingBatch)
        precondition(detected.contains(where: {
            if case .samePathDifferentContent("星海旅记/星海旅记 - 卷01.cbz") = $0.kind { return true }
            return false
        }))
        precondition(detected.contains(where: {
            if case .duplicateSeriesVolume(series: "星海旅记", volume: "1") = $0.kind { return true }
            return false
        }))

        // Supplementary volumes inherit only the directory and series identity, never an old filename.
        let matched = try ShioriIngest.TargetLookup.decode(Data(#"[{"series_id":"series-1","directory":"历史/旧名 [作者] # %"}]"#.utf8), library: library)
        let existing = matched.selected(nil)!
        precondition(matched.ready(nil) && existing.series_id == "series-1")
        var next = batchInput[0]
        next.volume = "4"
        let inherited = next.applyingDirectory(existing, manual: false)
        precondition(inherited.relativePath == "历史/旧名 [作者] # %/旧名 - 卷04.cbz")
        next.relativePath = "手动/第 4 卷.cbz"
        precondition(next.applyingDirectory(existing, manual: true).relativePath == next.relativePath)
        precondition(next.applyingDirectory(nil, manual: false).relativePath == "旧名/旧名 - 卷04.cbz")
        let rootTarget = ShioriIngest.ImportTarget(series_id: "series-1", directory: "")
        precondition(next.applyingDirectory(rootTarget, manual: false).relativePath == "旧名 - 卷04.cbz")
        precondition(batchInput[1].applyingDirectory(existing, manual: false).relativePath == "历史/旧名 [作者] # %/特典.cbz")
        let multiple = ShioriIngest.TargetLookup.found([existing, rootTarget])
        precondition(!multiple.ready(nil) && multiple.selected(nil) == nil)
        precondition(multiple.ready(rootTarget) && multiple.selected(rootTarget) == rootTarget)
        precondition(!multiple.ready(.init(series_id: "other", directory: "")))
        precondition(ShioriIngest.TargetLookup.found([]).ready(nil))
        precondition(!ShioriIngest.TargetLookup.failed.ready(nil) && !ShioriIngest.TargetLookup.incompatible.ready(nil))
        for unsafe in ["/abs", "a/../b", "a//b", "x/.hidden", "a/"] {
            let data = try JSONEncoder().encode([["series_id":"s", "directory":unsafe]])
            precondition((try? ShioriIngest.TargetLookup.decode(data, library: library)) == nil)
        }
        precondition(ShioriIngest.TargetQuery(next) == ShioriIngest.TargetQuery(batchInput[0]))
        next.seriesTitle = "改名"
        precondition(ShioriIngest.TargetQuery(next) != ShioriIngest.TargetQuery(batchInput[0]))

        // Request validation & JSON contract encoding (M3 CBZ omits nil M5 fields; M5 EPUB emits format/category/characters).
        let req = ShioriIngest.Request(
            series_id: "ser_1",
            series_legacy_id: idA.legacyID,
            series_feed: idA.feed,
            series_title: "星海旅记",
            series_position: 1,
            book_legacy_id: nil,
            title: "星海旅记 - 卷04",
            writer: "合成作者甲",
            volume: "4",
            position: 4,
            source_mtime: 1700000000,
            backend: ShioriIngest.defaultBackend,
            relative_path: "星海旅记/星海旅记 - 卷04.cbz",
            pages: 5,
            expected_size: 12345,
            expected_digest: sha,
            cover_jpeg: Data([0xFF, 0xD8, 0xFF, 0xD9])
        )
        try req.validate()
        let encoded = try JSONEncoder().encode(req)
        let json = try JSONSerialization.jsonObject(with: encoded) as! [String: Any]
        precondition(json["expected_size"] as? Int == 12345)
        precondition(json["expected_digest"] as? String == sha)
        precondition(json["relative_path"] as? String == "星海旅记/星海旅记 - 卷04.cbz")
        precondition(json["format"] == nil && json["series_category"] == nil && json["characters"] == nil)

        let novelReq = ShioriIngest.Request(
            series_id: nil,
            series_legacy_id: idNovel.legacyID,
            series_feed: idNovel.feed,
            series_title: "异界手札",
            series_position: 1,
            series_category: "轻小说",
            book_legacy_id: nil,
            title: "异界手札 第一卷",
            writer: "作者乙",
            volume: "1",
            position: 1,
            source_mtime: 1700000000,
            backend: ShioriIngest.defaultBackend,
            relative_path: "异界手札/异界手札 - 卷01.epub",
            format: "epub",
            pages: 80,
            characters: 118500,
            expected_size: 45678,
            expected_digest: sha,
            cover_jpeg: Data([0xFF, 0xD8, 0xFF, 0xD9])
        )
        try novelReq.validate()
        let novelJSON = try JSONSerialization.jsonObject(with: JSONEncoder().encode(novelReq)) as! [String: Any]
        precondition(novelJSON["format"] as? String == "epub")
        precondition(novelJSON["series_category"] as? String == "轻小说")
        precondition(novelJSON["characters"] as? Int == 118500)

        // Reject invalid digest or traversal path.
        let badDigest = ShioriIngest.Request(
            series_id: nil, series_legacy_id: idA.legacyID, series_feed: idA.feed, series_title: "星海旅记",
            series_position: 1, book_legacy_id: nil, title: "卷04", writer: "", volume: "4", position: 4,
            source_mtime: 1, backend: "openlist-115", relative_path: "星海旅记/卷04.cbz", pages: 1,
            expected_size: 10, expected_digest: "NOTHEX", cover_jpeg: Data([1])
        )
        precondition((try? badDigest.validate()) == nil)

        // Job decoding and conflict error discrimination.
        let jobJSON = Data(#"{"id":"job1","idempotency_key":"k1","status":"pending","created_at":100,"updated_at":100}"#.utf8)
        let job = try ShioriIngest.decodeJob(jobJSON)
        precondition(job.id == "job1" && job.status == .pending)
        precondition(ShioriIngest.failureForConflict(Data(#"{"error":"verification_failed"}"#.utf8)) == .verificationFailed)
        precondition(ShioriIngest.failureForConflict(Data(#"{"error":"conflict"}"#.utf8)) == .conflict)

        // Durable store isolation and privacy (no URL/host in key).
        let suite = "Shiori.Ingest.Tests.\(UUID().uuidString)"
        let defaults = UserDefaults(suiteName: suite)!
        defer { defaults.removePersistentDomain(forName: suite) }
        let store = ShioriIngestStore(library: library, defaults: defaults)!
        precondition(!store.key.contains("host.example") && !store.key.contains("reader"))
        let record = ShioriIngestRecord(
            id: "job1", idempotencyKey: "k1", title: "卷04", seriesTitle: "星海旅记",
            relativePath: "星海旅记/卷04.cbz", backend: "openlist-115", expectedSize: 12345,
            sha256Prefix: "aaaaaaaaaaaa", status: .pending, errorCode: nil, bookID: nil, updatedAt: 100
        )
        store.upsert(record)
        precondition(store.records.count == 1 && store.records[0].status == .pending)
        let published = ShioriIngest.Job(id: "job1", idempotency_key: "k1", status: .published, error_code: nil, book_id: "book9", series_id: "ser_1", created_at: 100, updated_at: 200)
        store.update(job: published)
        precondition(store.records[0].status == .published && store.records[0].bookID == "book9")
        store.remove(id: "job1")
        precondition(store.records.isEmpty)

        print("Shiori M3/M5 ingest validation, batch conflict planning, ComicInfo round-trip and durable job store passed")
    }
}
