import Foundation

@main
@MainActor
enum OPDSIngestChecks {
    static func main() throws {
        let root = URL(string: "https://host.example/reader/api/v1/series")!
        let library = ShioriServerLibrary(root: root)!

        // Endpoints and ID safety.
        precondition(ShioriIngest.importsURL(in: library).absoluteString == "https://host.example/reader/api/v1/imports")
        let jobURL = try ShioriIngest.importURL(id: "job_1", in: library)
        let completeURL = try ShioriIngest.completeImportURL(id: "job_1", in: library)
        precondition(jobURL.absoluteString == "https://host.example/reader/api/v1/imports/job_1")
        precondition(completeURL.absoluteString == "https://host.example/reader/api/v1/imports/job_1/complete")
        precondition((try? ShioriIngest.importURL(id: "../secret", in: library)) == nil)
        precondition(library.seriesID(from: URL(string: "https://host.example/reader/api/v1/series/ser_1/books")!) == "ser_1")
        precondition(library.seriesID(from: URL(string: "https://other.example/reader/api/v1/series/ser_1/books")!) == nil)

        // Relative path validation.
        for valid in ["星海旅记/星海旅记 - 卷01.cbz", "Sample & Test #1/vol.cbz", "single.cbz"] {
            precondition(ShioriIngest.isValidRelativePath(valid), "expected valid path: \(valid)")
        }
        for invalid in ["", "/abs/a.cbz", "a/b/", "a\\b.cbz", "../escape.cbz", "a/../b.cbz", "./a.cbz", "a//b.cbz", " lead/a.cbz", "a/\u{0000}.cbz"] {
            precondition(!ShioriIngest.isValidRelativePath(invalid), "expected invalid path: \(invalid)")
        }

        // Suggested relative path formatting.
        precondition(ShioriIngest.suggestedRelativePath(seriesTitle: "星海旅记", volume: "1", originalFilename: "raw.cbz") == "星海旅记/星海旅记 - 卷01.cbz")
        precondition(ShioriIngest.suggestedRelativePath(seriesTitle: "星海旅记", volume: "12", originalFilename: "raw.cbz") == "星海旅记/星海旅记 - 卷12.cbz")
        precondition(ShioriIngest.suggestedRelativePath(seriesTitle: "星海旅记", volume: "", originalFilename: "序章.cbz") == "星海旅记/序章.cbz")

        // Deterministic series identity & idempotency key.
        let idA = ShioriIngest.seriesIdentity(for: "星海旅记")
        let idB = ShioriIngest.seriesIdentity(for: "  星海旅记  ")
        precondition(idA == idB && idA.legacyID.hasPrefix("urn:comic:series:") && idA.feed.hasPrefix("series/") && idA.feed.hasSuffix(".xml"))
        let sha = String(repeating: "a", count: 64)
        let key1 = ShioriIngest.idempotencyKey(sha256: sha, relativePath: "星海旅记/星海旅记 - 卷01.cbz")
        let key2 = ShioriIngest.idempotencyKey(sha256: sha, relativePath: "星海旅记/星海旅记 - 卷02.cbz")
        precondition(key1 != key2 && key1.utf8.count <= 200)

        // ComicInfo.xml parsing (including XML safety with external entities disabled).
        let xml = Data("""
        <?xml version="1.0" encoding="UTF-8"?>
        <ComicInfo>
          <Title>星海旅记 - 卷04</Title>
          <Series>星海旅记 · 合成测试</Series>
          <Number>4</Number>
          <Writer>合成作者甲</Writer>
          <PageCount>5</PageCount>
        </ComicInfo>
        """.utf8)
        let parsed = ShioriIngest.parseComicInfoXML(xml)
        precondition(parsed == ShioriIngest.ComicInfoMetadata(title: "星海旅记 - 卷04", series: "星海旅记 · 合成测试", volume: "4", writer: "合成作者甲"))
        precondition(ShioriIngest.parseComicInfoXML(Data()) == nil)

        // Request validation & JSON contract encoding.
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
        precondition((json["cover_jpeg"] as? String)?.isEmpty == false)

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

        print("Shiori M3 ingest validation, ComicInfo parsing, conflict handling and durable job store passed")
    }
}
