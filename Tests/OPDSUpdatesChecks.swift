import Foundation

@main
enum OPDSUpdatesChecks {
    @MainActor static func main() throws {
        let library = ShioriServerLibrary(root: URL(string: "https://host.example/prefix/api/v1/series")!)!
        let changes = try library.changesURL(after: 17)
        precondition(changes.absoluteString == "https://host.example/prefix/api/v1/changes?after=17&limit=50")
        precondition(library.summaryURL.absoluteString == "https://host.example/prefix/api/v1/library")
        precondition((try? library.changesURL(after: -1)) == nil)
        let summary = try library.summary(Data(#"{"series":1,"books":2,"changes":18}"#.utf8))
        precondition(summary.series == 1 && summary.books == 2 && summary.changes == 18)
        precondition((try? library.summary(Data(#"{"series":1,"books":2,"changes":18,"token_scope":null}"#.utf8))) == nil)
        let access = ShioriLibraryAccess()
        precondition(!access.canWrite)
        let pageRequest = access.begin()
        _ = access.begin() // Updates sheet dismissed before its response.
        access.finish(pageRequest, summary: summary)
        precondition(access.mode == .legacy && access.canWrite)
        let write = ShioriServerLibrary.Summary(series: 1, books: 2, changes: 18, token_scope: "write")
        let read = ShioriServerLibrary.Summary(series: 1, books: 2, changes: 18, token_scope: "read")
        let stale = access.begin()
        access.finish(access.begin(), summary: read)
        access.finish(stale, summary: write)
        precondition(access.mode == .readOnly && !access.canWrite)
        access.finish(access.begin(), summary: write)
        precondition(access.canWrite && !ShioriLibraryAccess().canWrite)
        access.finish(access.begin(), summary: nil)
        precondition(!access.canWrite)
        access.finish(access.begin(), summary: .init(series: 1, books: 2, changes: 18, token_scope: "unsupported"))
        precondition(!access.canWrite)
        let disconnected = access.begin()
        access.disconnect()
        access.finish(disconnected, summary: write)
        access.finish(access.begin(), summary: write)
        precondition(!access.canWrite)
        precondition((try? library.summary(Data(#"{"series":0,"books":0,"changes":-1}"#.utf8))) == nil)
        let event = #"{"cursor":17,"entity_type":"book","entity_id":"b1","action":"upsert","payload":{"id":"b1","series_id":"s1","title":"星 第1卷","pages":60,"asset_version":2}}"#
        func page(_ events: String, next: Int64 = 17, more: Bool = true) -> Data {
            Data("{\"items\":[\(events)],\"next_cursor\":\(next),\"has_more\":\(more)}".utf8)
        }
        let updates = try library.updates(page(event), after: 0)
        precondition(updates.next == 17 && updates.hasMore && updates.items.count == 1)
        let volume = updates.items[0]
        precondition(volume.directory.absoluteString == "https://host.example/prefix/api/v1/series/s1/books")
        precondition(volume.title == "星 第1卷" && volume.kind == .book(pages: 60, version: 2))
        let empty = try library.updates(page("", more: false), after: 17)
        precondition(empty.items.isEmpty && empty.next == 17)
        let series = #"{"cursor":15,"entity_type":"series","entity_id":"s1","action":"upsert","payload":{"id":"s1","title":"星"}}"#
        let mixed = try library.updates(page(series + "," + event), after: 0)
        precondition(mixed.items.map(\.id) == [15, 17] && mixed.items[0].kind == .series)
        precondition(mixed.items[0].directory == volume.directory)
        let boundary = try library.updates(page(series, next: 15), after: 0)
        precondition(boundary.hasMore && boundary.items.count == 1 && boundary.next == 15)
        let deletedBook = event.replacingOccurrences(of: "upsert", with: "delete")
        let deletedSeries = series.replacingOccurrences(of: "upsert", with: "delete")
        let deletions = try library.updates(page(deletedSeries + "," + deletedBook), after: 0)
        precondition(deletions.items.count == 2 && deletions.items[0].kind == .deletedSeries && deletions.items[1].kind == .deletedBook)
        precondition(deletions.items[0].isDeletion && deletions.items[1].isDeletion)
        for bad in [page(event.replacingOccurrences(of: "book", with: "unknown")), page(""), page(event, next: 21), page(event + "," + event),
                    page(event.replacingOccurrences(of: "s1", with: "../outside")),
                    page(event.replacingOccurrences(of: "upsert", with: "rename")),
                    page(event.replacingOccurrences(of: "\"id\":\"b1\"", with: "\"id\":\"b2\"")),
                    page(event.replacingOccurrences(of: "60", with: "-1"))] {
            precondition((try? library.updates(bad, after: 0)) == nil)
        }
        precondition((try? library.updates(page(event), after: 17)) == nil)
        let suite = "shiori.fixture." + UUID().uuidString
        let defaults = UserDefaults(suiteName: suite)!
        defer { defaults.removePersistentDomain(forName: suite) }
        let bookmark = ShioriUpdateBookmark(library: library, defaults: defaults)!
        let other = ShioriServerLibrary(root: URL(string: "https://host.example/other/api/v1/series")!)!
        precondition(bookmark.cursor == 0 && bookmark.acknowledge(updates))
        precondition(bookmark.cursor == 17 && !bookmark.acknowledge(updates) && !bookmark.acknowledge(empty))
        precondition(ShioriUpdateBookmark(library: other, defaults: defaults)?.cursor == 0)
        bookmark.reset(from: 0, to: summary)
        precondition(bookmark.cursor == 17)
        bookmark.reset(from: 17, to: summary)
        precondition(ShioriUpdateBookmark(library: library, defaults: defaults)?.cursor == 18)
        precondition(!bookmark.key.contains("host.example") && !bookmark.key.contains("prefix"))
        print("Library changes, malformed event rejection, bookmark isolation and stale acknowledgement checks passed")
    }
}
