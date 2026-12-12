#if DEBUG
import Foundation

@MainActor
enum OPDSAcceptance {
    private static let host = "opds-acceptance.invalid"
    private static var textDownloads = 0

    static func catalogue(at url: URL, signedIn: Bool) throws -> OPDSCatalogue {
        try validate(url, signedIn: signedIn)
        let entries: String
        switch url.path {
        case "/opds/index.xml":
            entries = """
                <entry><title>漫画目录</title><link href="comics.xml" type="application/atom+xml;profile=opds-catalog"/></entry>
                <entry><title>有独立封面的单册目录</title><link href="single.xml" type="application/atom+xml"/>
                    <link rel="http://opds-spec.org/image" href="cover.png" type="image/png"/></entry>
                <entry><title>没有封面的目录</title><link href="empty.xml" type="application/atom+xml"/></entry>
                <entry><title>下载队列样例</title><link href="queue.xml" type="application/atom+xml"/></entry>
                <entry><title>示例漫画</title><link href="series.xml" type="application/atom+xml"/></entry>
                <entry><title>EPUB 下载样例</title><link href="epubs.xml" type="application/atom+xml"/></entry>
                """
        case "/opds/comics.xml":
            entries = ["sample.cbz", "sample-2.cbz", "sample-3.cbz"].enumerated().map { index, file in
                volume(index == 0 ? "OPDS 三页样例" : "第 \(index + 1) 册", file: file)
            }.joined()
        case "/opds/queue.xml":
            entries = volume("队列 A", file: "queue-a.cbz") + volume("队列 B · 模拟失败", file: "queue-failure.cbz")
                + volume("队列 C", file: "queue-c.cbz") + volume("队列 D · 可取消", file: "queue-d.cbz")
        case "/opds/series.xml":
            entries = volume("示例漫画──卷1", file: "series-1.cbz") + volume("示例漫画 - 卷 2", file: "series-2.cbz")
                + volume("另一部漫画──卷1", file: "series-other.cbz")
        case "/opds/epubs.xml":
            entries = """
            <entry><title>文字 EPUB 样例</title><link href="book-text" type="application/epub+zip"
                rel="http://opds-spec.org/acquisition"/></entry>
            <entry><title>图像 EPUB 样例</title><link href="book-images" type="application/epub+zip"
                rel="http://opds-spec.org/acquisition/open-access"/>
                <link href="book-images" type="application/vnd.comicbook+zip" rel="http://opds-spec.org/acquisition"/></entry>
            <entry><title>损坏 EPUB 样例</title><link href="book-invalid.epub" type="application/epub+zip"
                rel="http://opds-spec.org/acquisition"/></entry>
            <entry><title>只有试读，不应提供下载</title><link href="book-preview.epub" type="application/epub+zip"
                rel="http://opds-spec.org/acquisition/sample"/></entry>
            """
        case "/opds/single.xml": entries = volume("单册样例", file: "sample.cbz")
        case "/opds/empty.xml": entries = ""
        default: throw OPDSClient.Failure.status(404)
        }
        let body = "<feed xmlns=\"http://www.w3.org/2005/Atom\"><title>OPDS 离线验收</title>\(entries)</feed>"
        return try OPDSCatalogue.parse(Data(body.utf8), from: url)
    }

    private static func volume(_ title: String, file: String) -> String {
        """
        <entry><title>\(title)</title><link href="\(file)" type="application/vnd.comicbook+zip"
            rel="http://opds-spec.org/acquisition/open-access"/>
            <link rel="http://opds-spec.org/image/thumbnail" href="missing-preview.png" type="image/png"/>
            <link rel="http://opds-spec.org/image" href="cover.png" type="image/png"/></entry>
        """
    }

    static func cover(at url: URL, signedIn: Bool) throws -> Data {
        try validate(url, signedIn: signedIn)
        guard url.path == "/opds/cover.png" else { throw OPDSClient.Failure.status(404) }
        return CommunityShelfFixture.image
    }

    static func downloadStep(at url: URL, format: OPDSAcquisition.Format, signedIn: Bool) throws -> (URL?, HTTPURLResponse) {
        let storage = "opds-storage.invalid"
        let location: String?
        if url.host == storage {
            // Simulate signed storage rejecting an authenticated request or a modified signature.
            guard !signedIn, url.path == (format == .epub ? "/archive/text-book" : "/archive/sample.cbz"),
                  url.absoluteString.hasSuffix("?signature=fixture%2Fonly") else { throw OPDSClient.Failure.status(403) }
            location = nil
        } else {
            try validate(url, signedIn: signedIn)
            switch url.path {
            case "/opds/book-text": location = "https://\(storage)/archive/text-book?signature=fixture%2Fonly"
            case "/opds/book-images", "/opds/book-invalid.epub": location = nil
            case "/opds/sample.cbz": location = "delivery/sample.cbz"
            case "/opds/delivery/sample.cbz": location = "https://\(storage)/archive/sample.cbz?signature=fixture%2Fonly"
            case "/opds/sample-2.cbz", "/opds/sample-3.cbz",
                 "/opds/queue-a.cbz", "/opds/queue-c.cbz", "/opds/queue-d.cbz",
                 "/opds/series-1.cbz", "/opds/series-2.cbz", "/opds/series-other.cbz": location = nil
            case "/opds/queue-failure.cbz": throw OPDSClient.Failure.status(503)
            default: throw OPDSClient.Failure.status(404)
            }
        }
        let headers = location.map { ["Location": $0] }
        guard let response = HTTPURLResponse(url: url, statusCode: location == nil ? 200 : 302, httpVersion: nil, headerFields: headers) else {
            throw OPDSClient.Failure.address
        }
        if location != nil { return (nil, response) }
        let bytes: Data
        if format == .epub, url.path == "/archive/text-book" {
            textDownloads += 1
            // Two good downloads, then a bad payload to exercise preserving an existing copy on failure.
            if textDownloads == 3 { bytes = Data("不是 EPUB 的回应".utf8) }
            else { bytes = try OPDSEPUBAcceptance.makeBook(imageOnly: false) }
        } else if format == .epub, url.path == "/opds/book-images" {
            bytes = try OPDSEPUBAcceptance.makeBook(imageOnly: true)
        } else {
            guard let comic = Data(base64Encoded: archive) else { throw OPDSClient.Failure.unreadableArchive(format) }
            bytes = comic // Also the intentionally mislabeled book-invalid.epub payload.
        }
        let file = CommunityShelfFixture.root.appendingPathComponent(UUID().uuidString)
        try bytes.write(to: file, options: .atomic)
        return (file, response)
    }

    private static func validate(_ url: URL, signedIn: Bool) throws {
        guard let origin = OPDSOrigin(url), origin.host == host, origin.port == 443 else { throw OPDSClient.Failure.address }
        guard signedIn else { throw OPDSClient.Failure.authentication }
    }

    // A CBZ containing three copies of the generated shelf chart; no downloaded artwork.
    private static let archive = "UEsDBBQAAAAIAPFli111x6jGegEAAHwBAAAFAAAAMS5wbmfrDPBz5+WS4mJgYOD19HAJAtIOQJzAwQQklZY/3s/AwOjs6eIYUnHr7flOTiZHEZaLJw9KsDRfcOEpXGzMIuh4t7Tf8t9FXl5Rh71FO/2viDKyCDgwgIiGc3KXtwbcF2a+931Nw3lb1Qff5/Fv2KHO/Oe+MWPY+0yG6O8yDXOrmQ78s7V68EFOKqC4n3vFHnbWK/eVmWa9e8iw9ntEQ1+1gsN9W64Fv+WYDIrm80vs8WfruZ/O5PPuMkPYd0uGw79ZGt7Wmhz4YyfyoFCevWAXP9OPu+4MMe/vMt77vq+hodrd4cxecYU391gFKvP5OfaZsx25H80U9O4sQ+R3s4Yj1cwO7/5qKPyt42gouM/PsPM9y4M73xkWvJvNmPE9l+HAbzaGZ7W6DN/2cTXU1PMw7LdneHD/PaPGO3NGne+vGRb9FmW4/lfIodye2eBePePyz71bnGr/MwXc51ZoYGDiQCH22DL6GRzs4D62KB8Yqgyern4u65wSmgBQSwMEFAAAAAgA8WWLXXXHqMZ6AQAAfAEAAAUAAAAyLnBuZ+sM8HPn5ZLiYmBg4PX0cAkC0g5AnMDBBCSVlj/ez8DA6Ozp4hhScevt+U5OJkcRlosnD0qwNF9w4SlcbMwi6Hi3tN/y30VeXlGHvUU7/a+IMrIIODCAiIZzcpe3BtwXZr73fU3DeVvVB9/n8W/Yoc78574xY9j7TIbo7zINc6uZDvyztXrwQU4qoLife8UedtYr95WZZr17yLD2e0RDX7WCw31brgW/5ZgMiubzS+zxZ+u5n87k8+4yQ9h3S4bDv1ka3taaHPhjJ/KgUJ69YBc/04+77gwx7+8y3vu+r6Gh2t3hzF5xhTf3WAUq8/k59pmzHbkfzRT07ixD5HezhiPVzA7v/moo/K3jaCi4z8+w8z3LgzvfGRa8m82Y8T2X4cBvNoZntboM3/ZxNdTU8zDst2d4cP89o8Y7c0ad768ZFv0WZbj+V8ih3J7Z4F494/LPvVucav8zBdznVmhgYOJAIfbYMvoZHOzgPrYoHxiqDJ6ufi7rnBKaAFBLAwQUAAAACADxZYtddceoxnoBAAB8AQAABQAAADMucG5n6wzwc+flkuJiYGDg9fRwCQLSDkCcwMEEJJWWP97PwMDo7OniGFJx6+35Tk4mRxGWiycPSrA0X3DhKVxszCLoeLe03/LfRV5eUYe9RTv9r4gysgg4MICIhnNyl7cG3Bdmvvd9TcN5W9UH3+fxb9ihzvznvjFj2PtMhujvMg1zq5kO/LO1evBBTiqguJ97xR521iv3lZlmvXvIsPZ7RENftYLDfVuuBb/lmAyK5vNL7PFn67mfzuTz7jJD2HdLhsO/WRre1poc+GMn8qBQnr1gFz/Tj7vuDDHv7zLe+76voaHa3eHMXnGFN/dYBSrz+Tn2mbMduR/NFPTuLEPkd7OGI9XMDu/+aij8reNoKLjPz7DzPcuDO98ZFrybzZjxPZfhwG82hme1ugzf9nE11NTzMOy3Z3hw/z2jxjtzRp3vrxkW/RZluP5XyKHcntngXj3j8s+9W5xq/zMF3OdWaGBg4kAh9tgy+hkc7OA+tigfGKoMnq5+LuucEpoAUEsBAhQDFAAAAAgA8WWLXXXHqMZ6AQAAfAEAAAUAAAAAAAAAAAAAAIABAAAAADEucG5nUEsBAhQDFAAAAAgA8WWLXXXHqMZ6AQAAfAEAAAUAAAAAAAAAAAAAAIABnQEAADIucG5nUEsBAhQDFAAAAAgA8WWLXXXHqMZ6AQAAfAEAAAUAAAAAAAAAAAAAAIABOgMAADMucG5nUEsFBgAAAAADAAMAmQAAANcEAAAAAA=="
}
#endif
