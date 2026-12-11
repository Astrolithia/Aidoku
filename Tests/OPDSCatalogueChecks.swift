import Foundation

@main
struct OPDSCatalogueChecks {
    static func main() throws {
        let root = URL(string: "https://catalogue.example/opds/index.xml")!
        let xml = """
            <?xml version="1.0" encoding="UTF-8"?>
            <op:feed xmlns:op="http://www.w3.org/2005/Atom" xml:base="/opds/v1/">
              <op:title>漫畫 &amp; 小說</op:title>
              <op:link rel="next" href="?page=2"/>
              <op:entry><op:title>近期新增</op:title>
                <op:link href="recent.xml" type="application/atom+xml; profile=opds-catalog"/>
              </op:entry>
              <op:entry xml:base="/books/"><op:title>第一冊</op:title>
                <op:link rel="http://opds-spec.org/acquisition/sample" type="application/x-cbz" href="sample.cbz"/>
                <op:link rel="http://opds-spec.org/acquisition" type="application/vnd.comicbook+zip" href="full"/>
              </op:entry>
              <op:entry><op:title>其他</op:title>
                <op:link rel="http://opds-spec.org/acquisition" type="application/vnd.comicbook+zip" href="https://outside.example/remote"/>
                <op:link rel="http://opds-spec.org/acquisition" type="application/vnd.comicbook+zip" href="http://catalogue.example/insecure"/>
                <op:link rel="http://opds-spec.org/acquisition" type="application/epub+zip" href="not-a-comic.epub"/>
                <op:link rel="http://opds-spec.org/acquisition" type="application/vnd.comicbook+zip" href="https://user@catalogue.example/other"/>
              </op:entry>
            </op:feed>
            """
        let catalogue = try OPDSCatalogue.parse(Data(xml.utf8), from: root)
        try expect(catalogue.title == "漫畫 & 小說", "read long or escaped titles")
        try expect(catalogue.next?.absoluteString == "https://catalogue.example/opds/v1/?page=2", "resolve relative pagination at xml:base")
        try expect(catalogue.entries.count == 3, "retain the ordered list")
        try expect(catalogue.entries[0].directory?.path == "/opds/v1/recent.xml", "navigation accepts Atom parameters")
        try expect(catalogue.entries[1].archive?.path == "/books/full", "select an explicitly typed full download with no filename extension")
        try expect(catalogue.entries[2].archive == nil && catalogue.entries[2].directory == nil, "block foreign origins, HTTP, user info and non-CBZ formats")

        for bad in ["<html><title>Login</title></html>", "{\"metadata\":{}}", "<!DOCTYPE feed><feed xmlns=\"http://www.w3.org/2005/Atom\"/>"] {
            try expect((try? OPDSCatalogue.parse(Data(bad.utf8), from: root)) == nil, "reject login pages, OPDS 2 JSON and doctypes")
        }
        let tooLarge = Data(repeating: 32, count: OPDSCatalogue.maxFeedBytes + 1)
        try expect((try? OPDSCatalogue.parse(tooLarge, from: root)) == nil, "bound directory size")
        try expect(OPDSOrigin(URL(string: "https://catalogue.example:0/opds")!) == nil, "reject invalid ports")
        let origin = OPDSOrigin(root)!
        func permits(_ host: String, port: Int = 443, scheme: String = "https", proxy: Bool = false, attempts: Int = 0) -> Bool {
            origin.permitsBasicCredentials(host: host, port: port, scheme: scheme, isProxy: proxy, failureCount: attempts)
        }
        try expect(permits("CATALOGUE.EXAMPLE"), "Basic may answer a TLS challenge on the configured origin")
        try expect(!permits("other.example") && !permits(origin.host, port: 444) && !permits(origin.host, scheme: "http"),
                   "never pass configured credentials to another origin or plain HTTP")
        try expect(!permits(origin.host, proxy: true) && !permits(origin.host, attempts: 1), "exclude proxy and repeated failed challenges")
        try checkArtwork(root: root)
        try checkStacks(root: root)
        print("OPDS catalogue checks passed")
    }

    private static func checkArtwork(root: URL) throws {
        let feed = """
            <feed xmlns="http://www.w3.org/2005/Atom" xml:base="/images/">
              <title>漫画</title>
              <entry><title>目录</title>
                <link type="application/atom+xml" href="sub.xml"/>
                <link rel="http://opds-spec.org/image" type="image/png" href="folder.png"/>
              </entry>
              <entry><title>第 1 册</title>
                <link rel="http://opds-spec.org/image" type="image/jpeg" href="full.jpg"/>
                <link rel="http://opds-spec.org/image/thumbnail" type="image/png" href="//foreign.example/thumb.png"/>
                <link rel="http://opds-spec.org/image/thumbnail" type="image/png" href="http://catalogue.example/insecure.png"/>
                <link rel="https://opds-spec.org/image/thumbnail" type="image/jpeg; foo=bar" href="thumb.jpg"/>
              </entry>
              <entry><title>第 2 册</title>
                <link rel="http://opds-spec.org/thumbnail" href="legacy.jpg"/>
                <link rel="http://stanza.cloudapp.net/cover" href="legacy.jpg"/>
              </entry>
              <entry><title>无图片</title>
                <link rel="http://opds-spec.org/image" type="application/atom+xml" href="bad.xml"/>
              </entry>
            </feed>
            """
        let parsed = try OPDSCatalogue.parse(Data(feed.utf8), from: root)
        try expect(parsed.entries[0].artwork.urls.map(\.path) == ["/images/folder.png"], "navigation entries can publish cover art")
        try expect(parsed.entries[1].artwork.urls.map(\.path) == ["/images/thumb.jpg", "/images/full.jpg"],
                   "prefer a same-origin thumbnail, then its full cover; respect xml:base")
        try expect(parsed.entries[2].artwork.urls.map(\.path) == ["/images/legacy.jpg"], "support legacy relations without requesting the same asset twice")
        try expect(parsed.entries[3].artwork.urls.isEmpty && parsed.entries[3].directory == nil, "invalid image links are not navigation links")
        try expect(parsed.directoryPreview.artwork == parsed.entries[1].artwork, "use the first illustrated book, not an arbitrary nested folder")

        let ownCover = feed.replacingOccurrences(of: "<title>漫画</title>", with:
            "<title>漫画</title><link rel=\"http://opds-spec.org/image\" type=\"image/png\" href=\"overview.png\"/>")
        let withCover = try OPDSCatalogue.parse(Data(ownCover.utf8), from: root)
        try expect(withCover.directoryPreview.artwork.urls.map(\.path) == ["/images/overview.png"], "a feed's own cover wins over individual books")
    }

    private static func checkStacks(root: URL) throws {
        func parse(_ entries: String) throws -> OPDSDirectoryPreview {
            let body = "<feed xmlns=\"http://www.w3.org/2005/Atom\">\(entries)</feed>"
            return try OPDSCatalogue.parse(Data(body.utf8), from: root).directoryPreview
        }
        let cbz = """
            <entry><title>第 1 册</title><link href="1.cbz" type="application/vnd.comicbook+zip"
              rel="http://opds-spec.org/acquisition"/></entry>
            """
        let extra = """
            <entry><title>第 2 册</title><link href="2.zip" type="application/zip"
              rel="http://opds-spec.org/acquisition/open-access"/></entry>
            <entry><title>另一个目录</title><link href="folder.xml" type="application/atom+xml"/></entry>
            <entry><title>试读</title><link href="sample.cbz" type="application/vnd.comicbook+zip"
              rel="http://opds-spec.org/acquisition/sample"/></entry>
            """
        let single = try parse(cbz + cbz)
        try expect(single.publicationsOnPage == 1 && single.backgroundBooks == 0 && single.stackLabel == nil,
                   "a duplicate URL is one publication, and one remains a flat card")
        let multi = try parse(cbz + extra)
        try expect(multi.publicationsOnPage == 2 && multi.backgroundBooks == 1 && multi.stackLabel == "2 册",
                   "count full acquisitions, not child folders or samples")
        let many = try parse(cbz + extra + cbz.replacingOccurrences(of: "1.cbz", with: "3.cbz")
            + cbz.replacingOccurrences(of: "1.cbz", with: "4.cbz") + "<link rel=\"next\" href=\"?page=2\"/>")
        try expect(many.backgroundBooks == 2 && many.stackLabel == "4+ 册", "bound the stack depth and label pagination as a partial count")
        let empty = try parse("<entry><title>子目录</title><link href=\"sub.xml\" type=\"application/atom+xml\"/></entry>")
        try expect(empty.publicationsOnPage == 0 && empty.stackLabel == nil, "a navigation-only feed does not invent a volume count")
    }

    private static func expect(_ condition: Bool, _ message: String) throws {
        if !condition { throw Failure(description: message) }
    }

    private struct Failure: Error, CustomStringConvertible { let description: String }
}
