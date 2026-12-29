import Foundation

@main
enum OPDSLibraryChecks {
    static func main() throws {
        let root = URL(string: "https://host.example/reader/api/v1/series")!
        let library = ShioriServerLibrary(root: root)!
        precondition(ShioriServerLibrary(root: URL(string: "https://host.example/reader/api/v1")!)?.root == root)
        precondition(ShioriServerLibrary(root: URL(string: "https://host.example/reader/api/v1/")!)?.root == root)
        precondition(ShioriServerLibrary(root: root.appendingPathComponent("books")) == nil)
        precondition(ShioriServerLibrary(root: URL(string: "https://host.example/opds/index.xml")!) == nil)
        precondition(ShioriServerLibrary(root: URL(string: "http://host.example/api/v1/series")!) == nil)
        precondition(ShioriServerLibrary(root: URL(string: "https://host.example/api/v1/series?key=secret")!) == nil)
        let query = "C++ & 夏?#"
        let url = try library.series(matching: " \(query) ")
        precondition(url.absoluteString.contains("C%2B%2B"))
        let series = #"{"items":[{"id":"s_1","title":"Café 第１卷","cover_book_id":"urn:comic:book:012345abcdef","cover_path":"/api/v1/books/b1/cover"},{"id":"s_2","title":"CAFE 第2卷","cover_book_id":"urn:comic:book:fedcba543210"},{"id":"s_3","title":"夏"}],"next_cursor":"a+b=&?"}"#
        let page = try library.parse(Data(series.utf8), from: url)
        precondition(page.entries[0].artwork.urls == [URL(string: "https://host.example/reader/api/v1/books/b1/cover")!])
        precondition(page.entries[1].artwork.urls == [URL(string: "https://host.example/reader/opds/covers/urn:comic:book:fedcba543210.jpg")!])
        let parts = URLComponents(url: page.next!, resolvingAgainstBaseURL: false)!
        precondition(parts.queryItems == [.init(name: "q", value: query), .init(name: "cursor", value: "a+b=&?")])
        precondition(parts.percentEncodedQuery!.contains("a%2Bb"))
        precondition(page.matching("  \n ").entries == page.entries)
        precondition(page.matching("CafE").entries.map(\.title) == ["Café 第１卷", "CAFE 第2卷"])
        let match = page.matching("1卷\t cafe ")
        precondition(match.entries == [page.entries[0]] && match.next == page.next && match.entries[0].artwork == page.entries[0].artwork)
        precondition(page.matching("cafe 夏").entries.isEmpty && page.entries.count == 3)
        let directory = match.entries[0].directory!
        precondition(directory.absoluteString == "https://host.example/reader/api/v1/series/s_1/books")
        let books = #"{"series":{"id":"s_1","title":"Café"},"items":[{"id":"b1","legacy_id":"urn:comic:book:012345abcdef","series_id":"s_1","title":"第一卷","cover_path":"/api/v1/books/b1/cover","download_path":"/api/v1/books/b1/download"}],"next_cursor":""}"#
        let feed = try library.parse(Data(books.utf8), from: directory)
        precondition(feed.entries[0].artwork.urls == [URL(string: "https://host.example/reader/api/v1/books/b1/cover")!])
        let legacyBooks = #"{"series":{"id":"s_1","title":"Café"},"items":[{"id":"b1","legacy_id":"urn:comic:book:012345abcdef","series_id":"s_1","title":"第一卷","download_path":"/api/v1/books/b1/download"}],"next_cursor":""}"#
        let legacyFeed = try library.parse(Data(legacyBooks.utf8), from: directory)
        precondition(legacyFeed.entries[0].artwork.urls == [URL(string: "https://host.example/reader/opds/covers/urn:comic:book:012345abcdef.jpg")!])
        let native = feed.entries[0].acquisitions[0]
        precondition(native.url.absoluteString == "https://host.example/reader/api/v1/books/b1/download" && feed.next == nil)
        let xml = #"<feed xmlns="http://www.w3.org/2005/Atom"><title>Café</title><entry><title>第一卷</title><link rel="http://opds-spec.org/acquisition" type="application/vnd.comicbook+zip" href="/reader/opds/books/urn:comic:book:012345abcdef/download"/></entry></feed>"#
        let opds = try OPDSCatalogue.parse(Data(xml.utf8), from: root).entries[0].acquisitions[0]
        func key(_ item: OPDSAcquisition) -> String? {
            OPDSLocalIdentity.acquisitionKey(url: item.identityURL, account: "", format: item.format, authentication: .bearer)
        }
        precondition(key(native) != nil && key(native) == key(opds))
        func reject(_ body: String, _ url: URL) {
            precondition((try? library.parse(Data(body.utf8), from: url)) == nil)
        }
        reject(series, page.next!)
        reject(series, URL(string: "https://elsewhere.example/reader/api/v1/series")!)
        reject(series.replacingOccurrences(of: "s_1", with: "../books"), root)
        reject(series.replacingOccurrences(of: "/api/v1/books/b1/cover", with: "https://elsewhere.example/a"), root)
        reject(series.replacingOccurrences(of: "/api/v1/books/b1/cover", with: "/api/v1/books/../cover"), root)
        reject(books.replacingOccurrences(of: "/api/v1/books/b1/cover", with: "/api/v1/books/b2/cover"), directory)
        reject(books.replacingOccurrences(of: "/api/v1/books/b1/download", with: "https://elsewhere.example/a"), directory)
        reject(books.replacingOccurrences(of: "urn:comic:book:", with: "..%2F"), directory)
        reject(books.replacingOccurrences(of: "s_1", with: "s_2"), directory)
        reject("{}", directory)
        print("Shiori library pagination, title filters, same-volume identity and invalid responses passed")
    }
}
