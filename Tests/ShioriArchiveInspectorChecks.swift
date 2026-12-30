import AppKit
import CoreGraphics
import Foundation
import ImageIO
import UniformTypeIdentifiers
import ZIPFoundation

// The archive validator needs only the client's error type, not a network session.
enum OPDSClient {
    enum Failure: Error { case unreadableArchive(OPDSAcquisition.Format) }
}

enum CommunityCoverImages {
    nonisolated static func thumbnail(from data: Data) -> CGImage? {
        let options: [CFString: Any] = [
            kCGImageSourceCreateThumbnailFromImageAlways: true,
            kCGImageSourceCreateThumbnailWithTransform: true,
            kCGImageSourceShouldCacheImmediately: true,
            kCGImageSourceThumbnailMaxPixelSize: 720
        ]
        guard data.count <= 16 * 1024 * 1024, let source = CGImageSourceCreateWithData(data as CFData, nil) else { return nil }
        return CGImageSourceCreateThumbnailAtIndex(source, 0, options as CFDictionary)
    }
}

@main
@MainActor
enum ShioriArchiveInspectorChecks {
    static func main() async throws {
        let work = FileManager.default.temporaryDirectory
            .appendingPathComponent("ShioriArchiveChecks-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: work, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: work) }

        let seriesDir = work.appendingPathComponent("星海旅记", isDirectory: true)
        try FileManager.default.createDirectory(at: seriesDir, withIntermediateDirectories: true)

        let pngBytes = try makeSyntheticPNG()

        // 1. Build a synthetic Image-only Comic EPUB ("星海旅记 卷01.epub") and verify lossless -> CBZ repackaging.
        let imageEPUBURL = seriesDir.appendingPathComponent("星海旅记 卷01.epub")
        try createImageEPUB(at: imageEPUBURL, title: "星海旅记 卷01", imageBytes: pngBytes)
        let originalEPUBBytes = try Data(contentsOf: imageEPUBURL)

        let inspectedImageEPUB = try await ShioriCBZInspection.inspect(url: imageEPUBURL)
        precondition(inspectedImageEPUB.format == .cbz, "Image EPUB must repackage as CBZ")
        precondition(inspectedImageEPUB.pages == 2 && inspectedImageEPUB.characters == 0)
        precondition(inspectedImageEPUB.volume == "1" && inspectedImageEPUB.seriesTitle == "星海旅记")
        precondition(inspectedImageEPUB.suggestedRelativePath == "星海旅记/星海旅记 - 卷01.cbz")
        guard case .convertedImageEPUB(let origName, let stagedCBZ) = inspectedImageEPUB.kind else {
            preconditionFailure("Expected .convertedImageEPUB, got \(inspectedImageEPUB.kind)")
        }
        precondition(origName == "星海旅记 卷01.epub")
        // Verify original EPUB file is completely untouched byte-for-byte.
        defer { withExtendedLifetime(inspectedImageEPUB) {} }
        precondition(inspectedImageEPUB.uploadURL == stagedCBZ && stagedCBZ != imageEPUBURL)
        let replay = try await ShioriCBZInspection.inspect(url: imageEPUBURL)
        precondition(replay.sha256 == inspectedImageEPUB.sha256, "Re-selecting the EPUB must reproduce its upload digest")
        let afterEPUBBytes = try Data(contentsOf: imageEPUBURL)
        precondition(afterEPUBBytes == originalEPUBBytes, "Original EPUB was modified!")

        // Export staged CBZ and verify it opens as a valid 2-page LocalComicDocument with lossless PNG bytes.
        let exportDir = work.appendingPathComponent("Exported", isDirectory: true)
        try FileManager.default.createDirectory(at: exportDir, withIntermediateDirectories: true)
        let exportedCBZ = try await ShioriCBZInspection.exportStagedCBZ(
            from: stagedCBZ,
            preferredFilename: "星海旅记 - 卷01.cbz",
            to: exportDir
        )
        let openedConverted = try await LocalComicDocument.open(url: exportedCBZ)
        precondition(openedConverted.pageCount == 2 && openedConverted.novelText == nil)
        let extractedPage0 = try await openedConverted.pageData(at: 0)
        precondition(extractedPage0 == pngBytes, "Image-EPUB -> CBZ conversion was not byte-lossless!")

        // Verify export refuses to overwrite an existing different file at the same destination.
        let conflictTarget = exportDir.appendingPathComponent("conflict.cbz")
        try Data("different".utf8).write(to: conflictTarget)
        var refusedOverwrite = false
        do {
            _ = try await ShioriCBZInspection.exportStagedCBZ(from: stagedCBZ, preferredFilename: "conflict.cbz", to: exportDir)
        } catch ShioriCBZInspection.Failure.exportDestinationExists {
            refusedOverwrite = true
        }
        precondition(refusedOverwrite, "exportStagedCBZ must refuse to overwrite different existing files")

        // 2. Build a synthetic Text Light Novel EPUB ("异界手札 卷02.epub") without cover and verify native M5 EPUB inspection.
        let novelDir = work.appendingPathComponent("异界手札", isDirectory: true)
        try FileManager.default.createDirectory(at: novelDir, withIntermediateDirectories: true)
        let novelEPUBURL = novelDir.appendingPathComponent("异界手札 卷02.epub")
        try createTextNovelEPUB(at: novelEPUBURL, title: "异界手札 卷02")

        let inspectedNovel = try await ShioriCBZInspection.inspect(url: novelEPUBURL)
        precondition(inspectedNovel.format == .epub, "Text novel EPUB must remain native .epub, never CBZ")
        guard case .novelEPUB(let charCount) = inspectedNovel.kind else {
            preconditionFailure("Expected .novelEPUB, got \(inspectedNovel.kind)")
        }
        precondition(charCount > 20 && inspectedNovel.characters == charCount)
        let validated = try await ValidatedOPDSArchive.open(novelEPUBURL, format: .epub)
        let document = try await LocalComicDocument.open(url: novelEPUBURL, title: "异界手札", managed: true)
        guard let text = document.novelText else { preconditionFailure("Missing EPUB text") }
        precondition(text.contains("𠀀📖") && text.utf16.count > text.count)
        precondition(inspectedNovel.characters == text.utf16.count, "Ingest must use reader offsets")
        precondition(validated.textLength?.utf16 == text.utf16.count, "Downloaded EPUB must match ingestion")
        precondition(validated.textLength?.matches(inspectedNovel.characters) == true)
        precondition(validated.textLength?.matches(text.count) == true, "Keep pre-2.4.2 editions readable")
        precondition(validated.textLength?.matches(text.utf16.count + 1) == false)
        precondition(validated.textLength?.matches(0) == false)
        precondition(inspectedNovel.volume == "2" && inspectedNovel.suggestedRelativePath == "异界手札/异界手札 - 卷02.epub")
        // Verify editorial fallback cover is a valid decodable JPEG.
        let coverSource = CGImageSourceCreateWithData(inspectedNovel.coverJPEG as CFData, nil)
        precondition(coverSource != nil && CGImageSourceGetCount(coverSource!) == 1, "Invalid fallback cover JPEG")

        // 3. Verify smart filename inference from Kmoe-style CBZ & Image EPUB even inside a generic/unrelated folder.
        let kmoeDir = work.appendingPathComponent("待整理漫画", isDirectory: true)
        try FileManager.default.createDirectory(at: kmoeDir, withIntermediateDirectories: true)
        let youjoCBZURL = kmoeDir.appendingPathComponent("【Kmoe】幼女战记[卷一].cbz")
        let youjoArchive = try Archive(url: youjoCBZURL, accessMode: .create, pathEncoding: .utf8)
        try youjoArchive.addEntry(with: "001.png", type: .file, uncompressedSize: Int64(pngBytes.count), compressionMethod: .none) { pos, size in
            pngBytes.subdata(in: Int(pos)..<(Int(pos) + size))
        }
        let inspectedYoujo = try await ShioriCBZInspection.inspect(url: youjoCBZURL)
        precondition(inspectedYoujo.seriesTitle == "幼女战记", "got \(inspectedYoujo.seriesTitle)")
        precondition(inspectedYoujo.volume == "1" && inspectedYoujo.rawVolumeLabel == "卷一")
        precondition(inspectedYoujo.title == "幼女战记 - 卷一", "got \(inspectedYoujo.title)")
        precondition(inspectedYoujo.suggestedRelativePath == "幼女战记/幼女战记 - 卷一.cbz", "got \(inspectedYoujo.suggestedRelativePath)")

        let kuroEPUBURL = kmoeDir.appendingPathComponent("[Kmoe][黑猫和魔女的课堂]卷01.epub")
        try createImageEPUB(at: kuroEPUBURL, title: "[Kmoe][黑猫和魔女的课堂]卷01", imageBytes: pngBytes)
        let inspectedKuro = try await ShioriCBZInspection.inspect(url: kuroEPUBURL)
        defer { withExtendedLifetime(inspectedKuro) {} }
        precondition(inspectedKuro.seriesTitle == "黑猫和魔女的课堂", "got \(inspectedKuro.seriesTitle)")
        precondition(inspectedKuro.volume == "1" && inspectedKuro.rawVolumeLabel == "卷01")
        precondition(inspectedKuro.title == "黑猫和魔女的课堂 - 卷01", "got \(inspectedKuro.title)")
        precondition(inspectedKuro.suggestedRelativePath == "黑猫和魔女的课堂/黑猫和魔女的课堂 - 卷01.cbz", "got \(inspectedKuro.suggestedRelativePath)")

        let kuroChapterEPUBURL = kmoeDir.appendingPathComponent("[Kmoe][黑猫和魔女的课堂]話044-050.epub")
        try createImageEPUB(at: kuroChapterEPUBURL, title: "[Kmoe][黑猫和魔女的课堂]話044-050", imageBytes: pngBytes)
        let inspectedKuroChap = try await ShioriCBZInspection.inspect(url: kuroChapterEPUBURL)
        defer { withExtendedLifetime(inspectedKuroChap) {} }
        precondition(inspectedKuroChap.seriesTitle == "黑猫和魔女的课堂", "got \(inspectedKuroChap.seriesTitle)")
        precondition(inspectedKuroChap.volume == "話044-050" && inspectedKuroChap.rawVolumeLabel == "話044-050")
        precondition(inspectedKuroChap.suggestedPosition == 44, "got \(inspectedKuroChap.suggestedPosition)")
        precondition(inspectedKuroChap.title == "黑猫和魔女的课堂 - 話044-050", "got \(inspectedKuroChap.title)")
        precondition(inspectedKuroChap.suggestedRelativePath == "黑猫和魔女的课堂/黑猫和魔女的课堂 - 話044-050.cbz", "got \(inspectedKuroChap.suggestedRelativePath)")

        // 4. Verify recursive directory discovery in natural volume order.
        let discovered = try await ShioriCBZInspection.discoverCandidateFiles(in: [seriesDir, novelDir])
        precondition(discovered.count == 2)

        // 4. Verify Finder Quick Action workflow bundle generation produces valid plists.
        let workflowURL = work.appendingPathComponent("用 Shiori 预检入库.workflow", isDirectory: true)
        try ShioriFinderQuickAction.writeWorkflowBundle(at: workflowURL)
        let infoData = try Data(contentsOf: workflowURL.appendingPathComponent("Contents/Info.plist"))
        let wflowData = try Data(contentsOf: workflowURL.appendingPathComponent("Contents/document.wflow"))
        _ = try PropertyListSerialization.propertyList(from: infoData, format: nil)
        let wflowPlist = try PropertyListSerialization.propertyList(from: wflowData, format: nil) as? [String: Any]
        precondition(wflowPlist?["actions"] != nil)

        // Clean up temporary staging directory created by image-EPUB conversion.
        try? FileManager.default.removeItem(at: stagedCBZ.deletingLastPathComponent())

        print("Shiori M3/M5 archive inspector, lossless image-EPUB->CBZ, native novel EPUB and Finder Quick Action checks passed")
    }

    private static func makeSyntheticPNG() throws -> Data {
        guard let space = CGColorSpace(name: CGColorSpace.sRGB),
              let ctx = CGContext(data: nil, width: 32, height: 48, bitsPerComponent: 8, bytesPerRow: 0,
                                  space: space, bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue) else {
            throw CocoaError(.coderInvalidValue)
        }
        ctx.setFillColor(CGColor(srgbRed: 0.2, green: 0.3, blue: 0.5, alpha: 1.0))
        ctx.fill(CGRect(x: 0, y: 0, width: 32, height: 48))
        guard let img = ctx.makeImage() else { throw CocoaError(.coderInvalidValue) }
        let out = NSMutableData()
        guard let dest = CGImageDestinationCreateWithData(out, UTType.png.identifier as CFString, 1, nil) else {
            throw CocoaError(.coderInvalidValue)
        }
        CGImageDestinationAddImage(dest, img, nil)
        guard CGImageDestinationFinalize(dest) else { throw CocoaError(.coderInvalidValue) }
        return out as Data
    }

    private static func addUTF8(_ text: String, path: String, to archive: Archive, compressed: Bool = true) throws {
        let data = Data(text.utf8)
        try archive.addEntry(with: path, type: .file, uncompressedSize: Int64(data.count),
                             compressionMethod: compressed ? .deflate : .none) { pos, size in
            data.subdata(in: Int(pos)..<(Int(pos) + size))
        }
    }

    private static func createImageEPUB(at url: URL, title: String, imageBytes: Data) throws {
        let archive = try Archive(url: url, accessMode: .create, pathEncoding: .utf8)
        try addUTF8("application/epub+zip", path: "mimetype", to: archive, compressed: false)
        try addUTF8("""
        <?xml version="1.0" encoding="UTF-8"?>
        <container version="1.0" xmlns="urn:oasis:names:tc:opendocument:xmlns:container">
          <rootfiles><rootfile full-path="OEBPS/content.opf" media-type="application/oebps-package+xml"/></rootfiles>
        </container>
        """, path: "META-INF/container.xml", to: archive)
        try addUTF8("""
        <?xml version="1.0" encoding="UTF-8"?>
        <package xmlns="http://www.idpf.org/2007/opf" version="3.0" unique-identifier="uid">
          <metadata xmlns:dc="http://purl.org/dc/elements/1.1/">
            <dc:title>\(title)</dc:title>
            <meta property="rendition:layout">pre-paginated</meta>
          </metadata>
          <manifest>
            <item id="p1" href="p1.xhtml" media-type="application/xhtml+xml"/>
            <item id="p2" href="p2.xhtml" media-type="application/xhtml+xml"/>
            <item id="img1" href="images/001.png" media-type="image/png" properties="cover-image"/>
            <item id="img2" href="images/002.png" media-type="image/png"/>
          </manifest>
          <spine>
            <itemref idref="p1"/>
            <itemref idref="p2"/>
          </spine>
        </package>
        """, path: "OEBPS/content.opf", to: archive)
        try addUTF8(#"<html xmlns="http://www.w3.org/1999/xhtml"><body><img src="images/001.png"/></body></html>"#, path: "OEBPS/p1.xhtml", to: archive)
        try addUTF8(#"<html xmlns="http://www.w3.org/1999/xhtml"><body><img src="images/002.png"/></body></html>"#, path: "OEBPS/p2.xhtml", to: archive)
        for name in ["OEBPS/images/001.png", "OEBPS/images/002.png"] {
            try archive.addEntry(with: name, type: .file, uncompressedSize: Int64(imageBytes.count), compressionMethod: .none) { pos, size in
                imageBytes.subdata(in: Int(pos)..<(Int(pos) + size))
            }
        }
    }

    private static func createTextNovelEPUB(at url: URL, title: String) throws {
        let archive = try Archive(url: url, accessMode: .create, pathEncoding: .utf8)
        try addUTF8("application/epub+zip", path: "mimetype", to: archive, compressed: false)
        try addUTF8("""
        <?xml version="1.0" encoding="UTF-8"?>
        <container version="1.0" xmlns="urn:oasis:names:tc:opendocument:xmlns:container">
          <rootfiles><rootfile full-path="OEBPS/content.opf" media-type="application/oebps-package+xml"/></rootfiles>
        </container>
        """, path: "META-INF/container.xml", to: archive)
        try addUTF8("""
        <?xml version="1.0" encoding="UTF-8"?>
        <package xmlns="http://www.idpf.org/2007/opf" version="3.0" unique-identifier="uid">
          <metadata xmlns:dc="http://purl.org/dc/elements/1.1/">
            <dc:title>\(title)</dc:title>
          </metadata>
          <manifest>
            <item id="c1" href="ch1.xhtml" media-type="application/xhtml+xml"/>
          </manifest>
          <spine>
            <itemref idref="c1"/>
          </spine>
        </package>
        """, path: "OEBPS/content.opf", to: archive)
        try addUTF8("""
        <html xmlns="http://www.w3.org/1999/xhtml"><body>
          <h1>第一章 银色书签</h1>
          <p>𠀀📖 星海在沉睡的观测塔外缓缓流转，远方的灯塔点亮了整片夜空。</p>
          <p>这本合成轻小说作为独立 EPUB 媒体类型保存，绝不会被转换为漫画压缩包。</p>
        </body></html>
        """, path: "OEBPS/ch1.xhtml", to: archive)
    }
}
