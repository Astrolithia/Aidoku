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
        print("OPDS catalogue checks passed")
    }

    private static func expect(_ condition: Bool, _ message: String) throws {
        if !condition { throw Failure(description: message) }
    }

    private struct Failure: Error, CustomStringConvertible { let description: String }
}
