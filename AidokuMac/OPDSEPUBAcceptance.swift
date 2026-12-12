#if DEBUG
import Foundation
import ZIPFoundation

/// Generated books for the isolated app; never reads local books or contacts a server.
@MainActor
enum OPDSEPUBAcceptance {
    private static let blue = Data(base64Encoded: "iVBORw0KGgoAAAANSUhEUgAAAEAAAABgCAIAAAAip+O/AAAAZ0lEQVR42u3PQQkAAAgEsKtmMJNaxr8NhMEKLNXzWgQEBAQEBAQEBAQEBAQEBAQEBAQEBAQEBAQEBAQEBAQEBAQEBAQEBAQEBAQEBAQEBAQEBAQEBAQEBAQEBAQEBAQEBAQEBAQErgWpvVo7SFlI1AAAAABJRU5ErkJggg==")!
    private static let orange = Data(base64Encoded: "iVBORw0KGgoAAAANSUhEUgAAAEAAAABgCAIAAAAip+O/AAAAZ0lEQVR42u3PQQkAAAgEsEtmLvOaxL8NhMEKLNP1WgQEBAQEBAQEBAQEBAQEBAQEBAQEBAQEBAQEBAQEBAQEBAQEBAQEBAQEBAQEBAQEBAQEBAQEBAQEBAQEBAQEBAQEBAQEBAQErgXIlEI7kJAzowAAAABJRU5ErkJggg==")!

    static func makeBook(imageOnly: Bool) throws -> Data {
        let archive = try Archive(accessMode: .create)
        func add(_ path: String, data: Data) throws {
            try archive.addEntry(with: path, type: .file, uncompressedSize: Int64(data.count)) { position, count in
                let offset = Int(position)
                return data.subdata(in: offset..<(offset + count))
            }
        }
        func add(_ path: String, text: String) throws { try add(path, data: Data(text.utf8)) }
        try add("mimetype", text: "application/epub+zip")
        try add("META-INF/container.xml", text: """
        <container xmlns="urn:oasis:names:tc:opendocument:xmlns:container" version="1.0">
          <rootfiles><rootfile full-path="book/content.opf" media-type="application/oebps-package+xml"/></rootfiles>
        </container>
        """)
        let manifest: String
        let spine: String
        let title: String
        if imageOnly {
            title = "图像 EPUB 样例"
            manifest = """
            <item id="orange" href="a.png" media-type="image/png" properties="cover-image"/>
            <item id="blue" href="b.png" media-type="image/png"/>
            """
            // Blue must be shown first even though the orange image is the cover and sorts earlier.
            spine = "<itemref idref=\"blue\"/><itemref idref=\"orange\"/>"
            try add("book/a.png", data: orange)
            try add("book/b.png", data: blue)
        } else {
            title = "文字 EPUB 样例"
            manifest = """
            <item id="cover" href="cover.png" media-type="image/png" properties="cover-image"/>
            <item id="one" href="one.xhtml" media-type="application/xhtml+xml"/>
            <item id="two" href="two.xhtml" media-type="application/xhtml+xml"/>
            """
            spine = "<itemref idref=\"one\"/><itemref idref=\"two\"/>"
            try add("book/cover.png", data: CommunityShelfFixture.image)
            for (chapter, file) in [(1, "one"), (2, "two")] {
                let paragraphs = (1...42).map { index in
                    "<p>第 \(chapter) 节，第 \(index) 段。山间的风穿过桥下，旅人沿着水边继续向前。下一次打开这本书时，可以回到这段文字附近。</p>"
                }.joined()
                try add("book/\(file).xhtml", text: "<html xmlns=\"http://www.w3.org/1999/xhtml\"><body>\(paragraphs)</body></html>")
            }
        }
        try add("book/content.opf", text: """
        <package xmlns="http://www.idpf.org/2007/opf" version="3.0" unique-identifier="id">
          <metadata xmlns:dc="http://purl.org/dc/elements/1.1/">
            <dc:identifier id="id">urn:aidokumac:opds-acceptance</dc:identifier>
            <dc:title>\(title)</dc:title><dc:language>zh</dc:language>
          </metadata>
          <manifest>\(manifest)</manifest><spine>\(spine)</spine>
        </package>
        """)
        guard let data = archive.data else { throw OPDSClient.Failure.unreadableArchive(.epub) }
        return data
    }
}
#endif
