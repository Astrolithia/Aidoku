import Foundation

@main
@MainActor
struct OPDSProgressChecks {
    typealias Reading = ShioriReadingProgress

    static func main() async throws {
        let suite = "Shiori.Progress.Tests.\(UUID().uuidString)"
        let defaults = UserDefaults(suiteName: suite)!
        defer { defaults.removePersistentDomain(forName: suite) }
        let library = ShioriServerLibrary(root: URL(string: "https://host.example/reader/api/v1/series")!)!
        let json = #"{"series":{"id":"s","title":"星"},"items":[{"id":"b1","legacy_id":"old","series_id":"s","title":"星 1","pages":12,"asset_version":3,"download_path":"/api/v1/books/b1/download"}]}"#
        let feed = try library.parse(Data(json.utf8), from: library.root.appendingPathComponent("s/books"))
        let edition = feed.entries[0].acquisitions[0].edition!
        precondition(edition == .init(id: "b1", version: 3, pages: 12))
        var index = LocalComicShelfIndex()
        let entry = index.insert(title: "星", bookmark: Data(), managedArchive: true, opdsAcquisitionKey: "fixture")
        let old = try JSONDecoder().decode(LocalComicShelfIndex.self, from: JSONEncoder().encode(index))
        precondition(old.entries.first?.shioriEdition == nil)
        let url = URL(fileURLWithPath: "/synthetic/fixture.cbz")
        func current() throws -> Reading {
            try Reading(entry: index.opdsDownload(for: "fixture")!, edition: edition, isPrivate: false, defaults: defaults)
        }
        precondition((try? current()) == nil)
        index.setEdition(edition, for: entry.id)
        let restored = try JSONDecoder().decode(LocalComicShelfIndex.self, from: JSONEncoder().encode(index))
        precondition(restored.entries[0].shioriEdition == edition)
        precondition((try? Reading(entry: restored.entries[0], edition: edition, isPrivate: true, defaults: defaults)) == nil)
        let blank = try current()
        let endpoint = try blank.endpoint(in: library)
        precondition(endpoint.absoluteString == "https://host.example/reader/api/v1/books/b1/progress")
        func payload(_ page: Int, _ revision: Int, _ status: String = "reading") -> String {
            "{\"stored\":true,\"progress\":{\"book_id\":\"b1\",\"asset_version\":3,\"page\":\(page),\"revision\":\(revision),\"status\":\"\(status)\"}}"
        }
        let first = try blank.response(Data(payload(0, 1).utf8))
        let empty = try blank.response(Data(payload(0, 0, "").utf8))
        let emptyReading = try blank.response(Data(payload(0, 0).utf8))
        let ahead = try blank.response(Data(payload(6, 8).utf8))
        let finished = try blank.response(Data(payload(11, 10, "completed").utf8))
        precondition(!blank.canAdopt(empty) && !blank.canAdopt(emptyReading) && blank.canAdopt(first) && !blank.canSubmit(to: empty))
        for bad in [payload(-1, 2), payload(12, 1), payload(1, 0), payload(1, 0, ""), payload(0, -1), payload(0, 1, ""), payload(1, 1, "other"),
                    payload(0, 0, "completed"), payload(1, 2).replacingOccurrences(of: "b1", with: "b2"),
                    payload(1, 1).replacingOccurrences(of: "true", with: "false"),
                    payload(1, 1).replacingOccurrences(of: "version\":3", with: "version\":4"), "{}"] {
            precondition((try? blank.response(Data(bad.utf8))) == nil)
        }
        let id = entry.id
        func display(_ page: Int, _ file: ShioriBookEdition? = nil) {
            LocalComicReadingPosition.record(page, url: url, shelfID: id, edition: file, defaults: defaults)
        }
        display(4)
        let unknown = try current()
        precondition(!unknown.canSubmit(to: empty))
        display(4, edition)
        let local = try current()
        precondition(!local.canSubmit(to: ahead) && local.canAdopt(ahead) && !local.canAdopt(first))
        do {
            try await local.apply(.adopt, comparedWith: ahead, current: current, exchange: { _, _ in finished }, defaults: defaults)
            preconditionFailure("changed remote was applied")
        } catch Reading.Failure.changed {}
        do {
            try await local.apply(.adopt, comparedWith: ahead, current: current, exchange: { _, _ in
                display(7, edition)
                return ahead
            }, defaults: defaults)
            preconditionFailure("newer local page was lost")
        } catch Reading.Failure.changed {}
        precondition(LocalComicReadingPosition.shelfPage(id, defaults: defaults) == 7)
        display(4, edition)
        try await local.apply(.adopt, comparedWith: ahead, current: current, exchange: { _, change in
            precondition(change == nil)
            return ahead
        }, defaults: defaults)
        let adopted = try current()
        precondition(adopted.page == 6 && !adopted.canSubmit(to: first))
        precondition(LocalComicReadingPosition.resume(url: url, shelfID: id, pageCount: 12, defaults: defaults) == 6)
        display(11, edition)
        let final = try current()
        precondition(final.canSubmit(to: ahead) && !final.canSubmit(to: finished))
        let change = try final.submission(to: ahead, now: Date(timeIntervalSince1970: 1000))
        let body = try JSONSerialization.jsonObject(with: JSONEncoder().encode(change)) as! [String: Any]
        precondition(body["client_updated_at"] as? Int == 1_000_000 && body["base_revision"] as? Int == 8)
        precondition(body["page"] as? Int == 11 && body["asset_version"] as? Int == 3 && body["status"] as? String == "completed")
        precondition(body["reset"] as? Bool == false && body["incognito"] as? Bool == false && body.count == 7)
        precondition((try? final.response(Data(payload(11, 8, "completed").utf8), submitted: change)) == nil)
        precondition((try? final.response(Data(payload(10, 9).utf8), submitted: change)) == nil)
        var writes = 0
        try await final.apply(.submit, comparedWith: ahead, current: current, exchange: { source, change in
            guard let change else { return ahead }
            writes += 1
            return try source.response(Data(payload(11, 10, "completed").utf8), submitted: change)
        }, defaults: defaults)
        precondition(writes == 1)
        do {
            try await final.apply(.submit, comparedWith: ahead, current: current, exchange: { _, change in
                if change != nil { writes += 1 }
                return finished
            }, defaults: defaults)
            preconditionFailure("stale write")
        } catch Reading.Failure.changed {}
        precondition(writes == 1)
        index.setEdition(nil, for: id)
        precondition((try? current()) == nil)
        LocalComicReadingPosition.forgetShelfPosition(id, defaults: defaults)
        precondition(LocalComicReadingPosition.displayedEdition(id, defaults: defaults) == nil)
        print("Progress edition binding, privacy, page zero, confirmation races and forward-only writes passed")
    }
}
