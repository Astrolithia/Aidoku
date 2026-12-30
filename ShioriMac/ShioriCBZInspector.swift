import AppKit
import CoreGraphics
import CryptoKit
import Foundation
import ImageIO
import UniformTypeIdentifiers
import ZIPFoundation

/// Read-only inspection of a local CBZ comic or EPUB volume prior to registering an ingest job.
/// Image-only EPUBs are losslessly repackaged into an isolated staging CBZ without touching the user's source archive.
/// Text/novel EPUBs remain native EPUBs (never converted to CBZ).
nonisolated struct ShioriCBZInspection: Sendable {
    enum SourceKind: Equatable, Sendable {
        case cbz
        case convertedImageEPUB(originalFilename: String, stagedCBZURL: URL)
        case novelEPUB(characters: Int)

        var mediaFormat: ShioriIngest.MediaFormat {
            switch self {
            case .cbz, .convertedImageEPUB: .cbz
            case .novelEPUB: .epub
            }
        }

        var badgeTitle: String {
            switch self {
            case .cbz: "CBZ 漫画"
            case .convertedImageEPUB: "图片 EPUB → CBZ"
            case .novelEPUB: "轻小说 EPUB"
            }
        }

        var stagedCBZURL: URL? {
            if case .convertedImageEPUB(_, let url) = self { return url }
            return nil
        }
    }

    // Copies of the inspection (queue, export and transfer) share one private
    // directory. Never clean a user-supplied URL, even on cancellation.
    private final class StagingDirectory: Sendable {
        let url = FileManager.default.temporaryDirectory
            .appendingPathComponent("ShioriIngestStaging", isDirectory: true)
            .appendingPathComponent(UUID().uuidString, isDirectory: true)

        deinit { try? FileManager.default.removeItem(at: url) }
    }
    private var staging: StagingDirectory? = nil
    var uploadURL: URL { kind.stagedCBZURL ?? sourceURL }

    let sourceURL: URL
    let kind: SourceKind
    let filename: String
    let fileSize: Int64
    let sha256: String
    let sourceMTime: Double
    let pages: Int
    let characters: Int
    let coverJPEG: Data
    let seriesTitle: String
    let title: String
    let writer: String
    let volume: String
    let rawVolumeLabel: String
    let suggestedPosition: Int
    let suggestedRelativePath: String
    let hasComicInfo: Bool

    var format: ShioriIngest.MediaFormat { kind.mediaFormat }

    var missingVolume: Bool {
        volume.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
    }

    enum Failure: LocalizedError {
        case unreadableArchive
        case noCandidateFiles
        case tooManyFiles(Int)
        case emptyPages
        case pageTooLarge
        case coverExtractionFailed
        case exportDestinationExists(String)

        var errorDescription: String? {
            switch self {
            case .unreadableArchive:
                return "无法打开该压缩包，请确认文件完整且为标准 CBZ/ZIP 或无 DRM 的 EPUB 格式。"
            case .noCandidateFiles:
                return "所选目录或文件中未找到可入库的 .cbz、.zip 或 .epub 文件。"
            case .tooManyFiles(let limit):
                return "单次批量入库最多支持 \(limit) 个文件，请按系列分批选择。"
            case .emptyPages:
                return "归档中未找到可读的漫画页面或小说正文。"
            case .pageTooLarge:
                return "归档中存在超过单页大小上限（32 MiB）或损坏的资源条目。"
            case .coverExtractionFailed:
                return "无法生成有效的 JPEG 封面缩略图。"
            case .exportDestinationExists(let name):
                return "目标文件夹中已存在同名异内容文件「\(name)」，为保护原件已跳过覆盖。"
            }
        }
    }

    /// Recursively expands mixed file/folder selections (from NSOpenPanel, Drag & Drop, or Finder)
    /// into naturally sorted `.cbz`, `.zip`, and `.epub` files.
    @concurrent static func discoverCandidateFiles(in urls: [URL], maxFiles: Int = ShioriIngest.maxBatchCount) async throws -> [URL] {
        let supportedExtensions: Set<String> = ["cbz", "zip", "epub"]
        var seen: Set<String> = []
        var discovered: [URL] = []

        func appendIfCandidate(_ fileURL: URL) throws {
            let ext = fileURL.pathExtension.lowercased()
            guard supportedExtensions.contains(ext) else { return }
            let standardized = fileURL.standardizedFileURL.path
            guard seen.insert(standardized).inserted else { return }
            guard discovered.count < maxFiles else {
                throw Failure.tooManyFiles(maxFiles)
            }
            discovered.append(fileURL)
        }

        func walk(_ directory: URL, depth: Int) throws {
            try Task.checkCancellation()
            guard depth <= 4 else { return }
            let contents = try FileManager.default.contentsOfDirectory(
                at: directory,
                includingPropertiesForKeys: [.isRegularFileKey, .isDirectoryKey, .isSymbolicLinkKey],
                options: [.skipsHiddenFiles]
            )
            let sorted = contents.sorted {
                $0.lastPathComponent.localizedStandardCompare($1.lastPathComponent) == .orderedAscending
            }
            for item in sorted {
                try Task.checkCancellation()
                let values = try? item.resourceValues(forKeys: [.isRegularFileKey, .isDirectoryKey, .isSymbolicLinkKey])
                if values?.isSymbolicLink == true { continue }
                if values?.isDirectory == true {
                    try walk(item, depth: depth + 1)
                } else if values?.isRegularFile == true {
                    try appendIfCandidate(item)
                }
            }
        }

        for root in urls {
            try Task.checkCancellation()
            let access = root.startAccessingSecurityScopedResource()
            defer { if access { root.stopAccessingSecurityScopedResource() } }
            let values = try? root.resourceValues(forKeys: [.isRegularFileKey, .isDirectoryKey, .isSymbolicLinkKey])
            if values?.isSymbolicLink == true { continue }
            if values?.isDirectory == true {
                try walk(root, depth: 1)
            } else if values?.isRegularFile == true {
                try appendIfCandidate(root)
            }
        }

        guard !discovered.isEmpty else { throw Failure.noCandidateFiles }
        return discovered.sorted {
            $0.path.localizedStandardCompare($1.path) == .orderedAscending
        }
    }

    @concurrent static func inspect(url: URL) async throws -> Self {
        try Task.checkCancellation()
        let access = url.startAccessingSecurityScopedResource()
        defer { if access { url.stopAccessingSecurityScopedResource() } }

        let values = try url.resourceValues(forKeys: [.fileSizeKey, .contentModificationDateKey, .isRegularFileKey])
        guard values.isRegularFile == true else { throw Failure.unreadableArchive }
        let mtime = max(0, values.contentModificationDate?.timeIntervalSince1970 ?? 0)

        guard let archive = try? Archive(url: url, accessMode: .read, pathEncoding: nil) else {
            throw Failure.unreadableArchive
        }

        var isEPUB = url.pathExtension.lowercased() == "epub"
        if !isEPUB, let mimeEntry = archive["mimetype"], mimeEntry.type == .file {
            var mimeData = Data()
            _ = try? archive.extract(mimeEntry) { chunk in
                if mimeData.count < 64 { mimeData.append(chunk.prefix(64 - mimeData.count)) }
            }
            if mimeData == Data("application/epub+zip".utf8) {
                isEPUB = true
            }
        }

        if isEPUB {
            return try inspectEPUB(url: url, archive: archive, mtime: mtime)
        }

        var imagePaths: [String] = []
        var comicInfoEntry: Entry?
        for (index, entry) in archive.enumerated() {
            try Task.checkCancellation()
            guard index < 10_000 else { throw Failure.unreadableArchive }
            guard entry.type == .file else { continue }
            if comicInfoEntry == nil, (entry.path as NSString).lastPathComponent.caseInsensitiveCompare("ComicInfo.xml") == .orderedSame {
                comicInfoEntry = entry
            }
            if LocalComicDocument.isReadableImagePath(entry.path) {
                guard entry.uncompressedSize > 0, entry.uncompressedSize <= LocalComicDocument.maxManagedPageBytes else {
                    throw Failure.pageTooLarge
                }
                imagePaths.append(entry.path)
            }
        }
        guard !imagePaths.isEmpty else { throw Failure.emptyPages }
        imagePaths.sort { $0.localizedStandardCompare($1) == .orderedAscending }

        var comicInfo: ShioriIngest.ComicInfoMetadata?
        if let entry = comicInfoEntry, entry.uncompressedSize > 0, entry.uncompressedSize <= ShioriIngest.maxComicInfoBytes {
            var xmlData = Data()
            _ = try? archive.extract(entry) { chunk in
                try Task.checkCancellation()
                guard xmlData.count + chunk.count <= ShioriIngest.maxComicInfoBytes else { return }
                xmlData.append(chunk)
            }
            comicInfo = ShioriIngest.parseComicInfoXML(xmlData)
        }

        let coverJPEG = try extractFirstCoverJPEG(from: archive, candidatePaths: Array(imagePaths.prefix(3)))
        let (fileSize, sha256) = try hashFile(url: url)
        let inferred = inferMetadata(url: url, explicitTitle: comicInfo?.title, explicitSeries: comicInfo?.series,
                                     explicitVolume: comicInfo?.volume, explicitWriter: comicInfo?.writer, format: .cbz)

        return Self(
            sourceURL: url,
            kind: .cbz,
            filename: url.lastPathComponent,
            fileSize: fileSize,
            sha256: sha256,
            sourceMTime: mtime,
            pages: imagePaths.count,
            characters: 0,
            coverJPEG: coverJPEG,
            seriesTitle: inferred.series,
            title: inferred.title,
            writer: inferred.writer,
            volume: inferred.volume,
            rawVolumeLabel: inferred.rawVolumeLabel,
            suggestedPosition: inferred.position,
            suggestedRelativePath: inferred.relativePath,
            hasComicInfo: comicInfo != nil
        )
    }

    /// Exports a staged image-EPUB -> CBZ file into a user-selected directory without silently overwriting different files.
    @concurrent static func exportStagedCBZ(from stagedURL: URL, preferredFilename: String, to directory: URL) async throws -> URL {
        try Task.checkCancellation()
        let access = directory.startAccessingSecurityScopedResource()
        defer { if access { directory.stopAccessingSecurityScopedResource() } }

        let cleanName = preferredFilename.lowercased().hasSuffix(".cbz") ? preferredFilename : preferredFilename + ".cbz"
        let destination = directory.appendingPathComponent(cleanName, isDirectory: false)
        if FileManager.default.fileExists(atPath: destination.path) {
            let (_, srcHash) = try hashFile(url: stagedURL)
            let (_, dstHash) = try hashFile(url: destination)
            if srcHash == dstHash {
                return destination
            }
            throw Failure.exportDestinationExists(cleanName)
        }
        try FileManager.default.copyItem(at: stagedURL, to: destination)
        return destination
    }

    private static func inspectEPUB(url: URL, archive: Archive, mtime: Double) throws -> Self {
        let epub: LocalEPUB
        do {
            epub = try LocalEPUB.load(archive, coverOnly: false)
        } catch {
            throw Failure.unreadableArchive
        }

        // Case A: Text / Illustrated Light Novel EPUB — keep as native EPUB, NEVER convert to CBZ.
        if let text = epub.text, !text.isEmpty {
            let charCount = text.utf16.count
            // Synthetic page estimate for legacy OPDS (<N 页> display), while native M5 records format="epub" & characters.
            let estimatedPages = max(1, (charCount + 1499) / 1500)
            let inferred = inferMetadata(url: url, explicitTitle: epub.title, explicitSeries: nil,
                                         explicitVolume: nil, explicitWriter: nil, format: .epub)
            let coverJPEG: Data
            if let coverPath = epub.cover, let extracted = try? extractFirstCoverJPEG(from: archive, candidatePaths: [coverPath]) {
                coverJPEG = extracted
            } else if let fallback = renderEditorialFallbackCoverJPEG(title: inferred.title, series: inferred.series) {
                coverJPEG = fallback
            } else {
                throw Failure.coverExtractionFailed
            }
            let (fileSize, sha256) = try hashFile(url: url)
            return Self(
                sourceURL: url,
                kind: .novelEPUB(characters: charCount),
                filename: url.lastPathComponent,
                fileSize: fileSize,
                sha256: sha256,
                sourceMTime: mtime,
                pages: estimatedPages,
                characters: charCount,
                coverJPEG: coverJPEG,
                seriesTitle: inferred.series,
                title: inferred.title,
                writer: inferred.writer,
                volume: inferred.volume,
                rawVolumeLabel: inferred.rawVolumeLabel,
                suggestedPosition: inferred.position,
                suggestedRelativePath: inferred.relativePath,
                hasComicInfo: false
            )
        }

        // Case B: Image-only / Fixed-layout Comic EPUB — losslessly repackage spine images into an isolated staging CBZ.
        guard !epub.pages.isEmpty else { throw Failure.emptyPages }
        let inferred = inferMetadata(url: url, explicitTitle: epub.title, explicitSeries: nil,
                                     explicitVolume: nil, explicitWriter: nil, format: .cbz)
        let metadata = ShioriIngest.ComicInfoMetadata(
            title: inferred.title,
            series: inferred.series,
            volume: inferred.volume,
            writer: inferred.writer
        )
        let staging = StagingDirectory()
        let stagedURL = try repackageImageEPUBAsCBZ(
            stagingRoot: staging.url,
            archive: archive,
            spineImagePaths: epub.pages,
            stem: url.deletingPathExtension().lastPathComponent,
            metadata: metadata
        )
        var coverCandidates = [String]()
        if let epubCover = epub.cover { coverCandidates.append(epubCover) }
        coverCandidates.append(contentsOf: epub.pages.prefix(3))
        let coverJPEG = try extractFirstCoverJPEG(from: archive, candidatePaths: coverCandidates)
        let (fileSize, sha256) = try hashFile(url: stagedURL)
        let cbzFilename = url.deletingPathExtension().lastPathComponent + ".cbz"

        return Self(
            staging: staging,
            sourceURL: url,
            kind: .convertedImageEPUB(originalFilename: url.lastPathComponent, stagedCBZURL: stagedURL),
            filename: cbzFilename,
            fileSize: fileSize,
            sha256: sha256,
            sourceMTime: mtime,
            pages: epub.pages.count,
            characters: 0,
            coverJPEG: coverJPEG,
            seriesTitle: inferred.series,
            title: inferred.title,
            writer: inferred.writer,
            volume: inferred.volume,
            rawVolumeLabel: inferred.rawVolumeLabel,
            suggestedPosition: inferred.position,
            suggestedRelativePath: inferred.relativePath,
            hasComicInfo: true
        )
    }

    private static func repackageImageEPUBAsCBZ(
        stagingRoot: URL,
        archive: Archive,
        spineImagePaths: [String],
        stem: String,
        metadata: ShioriIngest.ComicInfoMetadata
    ) throws -> URL {
        try FileManager.default.createDirectory(at: stagingRoot, withIntermediateDirectories: true)
        let safeStem = stem.isEmpty ? "converted" : stem.replacingOccurrences(of: "/", with: "_")
        let outputURL = stagingRoot.appendingPathComponent("\(safeStem).cbz", isDirectory: false)

        guard let outArchive = try? Archive(url: outputURL, accessMode: .create, pathEncoding: .utf8) else {
            throw Failure.unreadableArchive
        }

        // Re-selecting the original EPUB must reproduce the registered CBZ digest.
        let entryDate = Date(timeIntervalSince1970: 946684800)
        let width = max(4, String(spineImagePaths.count).count)
        for (idx, imagePath) in spineImagePaths.enumerated() {
            try Task.checkCancellation()
            guard let entry = archive[imagePath], entry.type == .file,
                  entry.uncompressedSize > 0, entry.uncompressedSize <= LocalComicDocument.maxManagedPageBytes else {
                throw Failure.pageTooLarge
            }
            var rawBytes = Data()
            rawBytes.reserveCapacity(Int(entry.uncompressedSize))
            _ = try archive.extract(entry) { chunk in
                try Task.checkCancellation()
                guard rawBytes.count + chunk.count <= LocalComicDocument.maxManagedPageBytes else {
                    throw Failure.pageTooLarge
                }
                rawBytes.append(chunk)
            }
            let ext = (imagePath as NSString).pathExtension.lowercased()
            let validExt = ext.isEmpty ? "jpg" : ext
            let pageName = String(format: "%0*d.%@", width, idx + 1, validExt)
            // Store already-compressed raster images without re-encoding pixels (100% lossless).
            try outArchive.addEntry(with: pageName, type: .file, uncompressedSize: Int64(rawBytes.count), modificationDate: entryDate, compressionMethod: .none) { position, size in
                let start = Int(position)
                return rawBytes.subdata(in: start..<(start + size))
            }
        }

        let comicInfoXML = ShioriIngest.writeComicInfoXML(metadata, pageCount: spineImagePaths.count)
        try outArchive.addEntry(with: "ComicInfo.xml", type: .file, uncompressedSize: Int64(comicInfoXML.count), modificationDate: entryDate, compressionMethod: .deflate) { position, size in
            let start = Int(position)
            return comicInfoXML.subdata(in: start..<(start + size))
        }
        return outputURL
    }

    private static func inferMetadata(
        url: URL,
        explicitTitle: String?,
        explicitSeries: String?,
        explicitVolume: String?,
        explicitWriter: String?,
        format: ShioriIngest.MediaFormat
    ) -> (series: String, title: String, writer: String, volume: String, rawVolumeLabel: String, position: Int, relativePath: String) {
        let filename = url.lastPathComponent
        let stem = url.deletingPathExtension().lastPathComponent
        let parentName = url.deletingLastPathComponent().lastPathComponent
        let genericFolders: Set<String> = ["Desktop", "Downloads", "Documents", "tmp", "Temp", ""]

        let parsedFile = ShioriIngestNaming.parseFilename(filename)
        let cleanExplicitTitle = explicitTitle?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        let parsedTitle = cleanExplicitTitle.isEmpty ? nil : ShioriIngestNaming.parseFilename(cleanExplicitTitle)
        let cleanExplicitSeries = explicitSeries?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""

        let inferredSeries: String
        if !cleanExplicitSeries.isEmpty {
            inferredSeries = cleanExplicitSeries
        } else if parsedFile.hasStructuredHint && !parsedFile.seriesTitle.isEmpty {
            inferredSeries = parsedFile.seriesTitle
        } else if let parsedTitle, parsedTitle.hasStructuredHint && !parsedTitle.seriesTitle.isEmpty {
            inferredSeries = parsedTitle.seriesTitle
        } else if !genericFolders.contains(parentName) {
            inferredSeries = parentName
        } else if !parsedFile.seriesTitle.isEmpty {
            inferredSeries = parsedFile.seriesTitle
        } else {
            inferredSeries = stem
        }

        let inferredWriter = explicitWriter?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        let cleanExplicitVolume = explicitVolume?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""

        let inferredVolume: String
        let rawVolumeLabel: String
        if !cleanExplicitVolume.isEmpty {
            inferredVolume = cleanExplicitVolume
            rawVolumeLabel = parsedFile.rawVolumeLabel
        } else if !parsedFile.volumeString.isEmpty {
            inferredVolume = parsedFile.volumeString
            rawVolumeLabel = parsedFile.rawVolumeLabel
        } else if let parsedTitle, !parsedTitle.volumeString.isEmpty {
            inferredVolume = parsedTitle.volumeString
            rawVolumeLabel = parsedTitle.rawVolumeLabel
        } else if let detected = LocalComicVolumeTitle.number(in: stem, work: inferredSeries) {
            inferredVolume = String(detected)
            rawVolumeLabel = ""
        } else if !cleanExplicitTitle.isEmpty,
                  let detected = LocalComicVolumeTitle.number(in: cleanExplicitTitle, work: inferredSeries) {
            inferredVolume = String(detected)
            rawVolumeLabel = ""
        } else {
            inferredVolume = ""
            rawVolumeLabel = ""
        }

        let inferredTitle: String
        if !inferredVolume.isEmpty {
            inferredTitle = ShioriIngestNaming.renderTitle(
                format: .default,
                seriesTitle: inferredSeries,
                volume: inferredVolume,
                rawVolumeLabel: rawVolumeLabel,
                originalFilename: filename,
                mediaFormat: format
            )
        } else if !cleanExplicitTitle.isEmpty {
            inferredTitle = cleanExplicitTitle
        } else {
            inferredTitle = parsedFile.cleanedStem.isEmpty ? stem : parsedFile.cleanedStem
        }

        let suggestedPosition = max(1, ShioriIngestNaming.parseVolumeInput(inferredVolume) ?? 1)
        let suggestedPath = ShioriIngest.suggestedRelativePath(
            seriesTitle: inferredSeries,
            volume: inferredVolume,
            rawVolumeLabel: rawVolumeLabel,
            title: inferredTitle,
            originalFilename: filename,
            format: format
        )
        return (inferredSeries, inferredTitle, inferredWriter, inferredVolume, rawVolumeLabel, suggestedPosition, suggestedPath)
    }

    private static func extractFirstCoverJPEG(from archive: Archive, candidatePaths: [String]) throws -> Data {
        for path in candidatePaths {
            try Task.checkCancellation()
            guard let entry = archive[path], entry.type == .file else { continue }
            var pageData = Data()
            do {
                _ = try archive.extract(entry) { chunk in
                    try Task.checkCancellation()
                    guard pageData.count + chunk.count <= LocalComicDocument.maxManagedPageBytes else {
                        throw Failure.pageTooLarge
                    }
                    pageData.append(chunk)
                }
            } catch {
                continue
            }
            if let encoded = encodeCoverJPEG(from: pageData) {
                return encoded
            }
        }
        throw Failure.coverExtractionFailed
    }

    private static func renderEditorialFallbackCoverJPEG(title: String, series: String) -> Data? {
        let width = 480
        let height = 720
        guard let colorSpace = CGColorSpace(name: CGColorSpace.sRGB),
              let ctx = CGContext(
                data: nil,
                width: width,
                height: height,
                bitsPerComponent: 8,
                bytesPerRow: 0,
                space: colorSpace,
                bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue
              ) else { return nil }

        ctx.setFillColor(CGColor(srgbRed: 0.96, green: 0.95, blue: 0.92, alpha: 1.0))
        ctx.fill(CGRect(x: 0, y: 0, width: width, height: height))
        ctx.setStrokeColor(CGColor(srgbRed: 0.22, green: 0.22, blue: 0.24, alpha: 0.25))
        ctx.setLineWidth(2)
        ctx.stroke(CGRect(x: 28, y: 28, width: width - 56, height: height - 56))
        ctx.setFillColor(CGColor(srgbRed: 0.18, green: 0.18, blue: 0.20, alpha: 1.0))
        ctx.fill(CGRect(x: 48, y: height - 110, width: 64, height: 4))

        let nsGraphics = NSGraphicsContext(cgContext: ctx, flipped: false)
        NSGraphicsContext.saveGraphicsState()
        NSGraphicsContext.current = nsGraphics
        let seriesParagraph = NSMutableParagraphStyle()
        seriesParagraph.lineBreakMode = .byTruncatingTail
        let seriesAttrs: [NSAttributedString.Key: Any] = [
            .font: NSFont.systemFont(ofSize: 18, weight: .medium),
            .foregroundColor: NSColor(calibratedWhite: 0.36, alpha: 1.0),
            .paragraphStyle: seriesParagraph
        ]
        (series as NSString).draw(in: CGRect(x: 48, y: height - 156, width: width - 96, height: 28), withAttributes: seriesAttrs)

        let titleParagraph = NSMutableParagraphStyle()
        titleParagraph.lineSpacing = 6
        let titleAttrs: [NSAttributedString.Key: Any] = [
            .font: NSFont.systemFont(ofSize: 30, weight: .bold),
            .foregroundColor: NSColor(calibratedWhite: 0.12, alpha: 1.0),
            .paragraphStyle: titleParagraph
        ]
        (title as NSString).draw(in: CGRect(x: 48, y: 180, width: width - 96, height: 360), withAttributes: titleAttrs)
        NSGraphicsContext.restoreGraphicsState()

        guard let cgImage = ctx.makeImage() else { return nil }
        let output = NSMutableData()
        guard let destination = CGImageDestinationCreateWithData(output, UTType.jpeg.identifier as CFString, 1, nil) else {
            return nil
        }
        CGImageDestinationAddImage(destination, cgImage, [kCGImageDestinationLossyCompressionQuality: 0.85] as CFDictionary)
        guard CGImageDestinationFinalize(destination) else { return nil }
        let data = output as Data
        return (!data.isEmpty && data.count <= ShioriIngest.maxCoverBytes) ? data : nil
    }

    private static func hashFile(url: URL) throws -> (Int64, String) {
        let handle = try FileHandle(forReadingFrom: url)
        defer { try? handle.close() }
        var hasher = SHA256()
        var total: Int64 = 0
        while true {
            try Task.checkCancellation()
            let chunk = try handle.read(upToCount: 64 * 1024) ?? Data()
            if chunk.isEmpty { break }
            total += Int64(chunk.count)
            hasher.update(data: chunk)
        }
        let digest = hasher.finalize().map { String(format: "%02x", $0) }.joined()
        return (total, digest)
    }

    private static func encodeCoverJPEG(from pageData: Data) -> Data? {
        guard let image = CommunityCoverImages.thumbnail(from: pageData) else { return nil }
        let output = NSMutableData()
        guard let destination = CGImageDestinationCreateWithData(output, UTType.jpeg.identifier as CFString, 1, nil) else {
            return nil
        }
        let options: [CFString: Any] = [kCGImageDestinationLossyCompressionQuality: 0.85]
        CGImageDestinationAddImage(destination, image, options as CFDictionary)
        guard CGImageDestinationFinalize(destination) else { return nil }
        let data = output as Data
        guard !data.isEmpty, data.count <= ShioriIngest.maxCoverBytes else { return nil }
        return data
    }
}

/// Installs an App-Sandbox-compliant macOS Finder Quick Action (`入库到 Shiori.workflow`) into `~/Library/Services`.
@MainActor
enum ShioriFinderQuickAction {
    static func installInteractively() throws -> URL? {
        let panel = NSSavePanel()
        panel.title = "安装 Finder 快速操作"
        panel.message = "保存在默认的 ~/Library/Services 目录后，即可在 Finder 右键任意 CBZ / EPUB 或漫画文件夹选择「快速操作 → 用 Shiori 预检入库」。"
        panel.nameFieldStringValue = "用 Shiori 预检入库.workflow"
        panel.canCreateDirectories = true
        let servicesDir = FileManager.default.homeDirectoryForCurrentUser
            .appendingPathComponent("Library/Services", isDirectory: true)
        if FileManager.default.fileExists(atPath: servicesDir.path) {
            panel.directoryURL = servicesDir
        }
        guard panel.runModal() == .OK, let targetURL = panel.url else { return nil }
        try writeWorkflowBundle(at: targetURL)
        return targetURL
    }

    nonisolated static func writeWorkflowBundle(at workflowURL: URL) throws {
        let contentsDir = workflowURL.appendingPathComponent("Contents", isDirectory: true)
        if FileManager.default.fileExists(atPath: workflowURL.path) {
            try FileManager.default.removeItem(at: workflowURL)
        }
        try FileManager.default.createDirectory(at: contentsDir, withIntermediateDirectories: true)
        let infoPlist = """
        <?xml version="1.0" encoding="UTF-8"?>
        <!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
        <plist version="1.0">
        <dict>
            <key>NSServices</key>
            <array>
                <dict>
                    <key>NSBackgroundColorName</key>
                    <string>background</string>
                    <key>NSIconName</key>
                    <string>NSActionTemplate</string>
                    <key>NSMenuItem</key>
                    <dict>
                        <key>default</key>
                        <string>用 Shiori 预检入库</string>
                    </dict>
                    <key>NSMessage</key>
                    <string>runWorkflowAsService</string>
                    <key>NSRequiredContext</key>
                    <dict>
                        <key>NSApplicationIdentifier</key>
                        <string>com.apple.finder</string>
                    </dict>
                    <key>NSSendFileTypes</key>
                    <array>
                        <string>public.item</string>
                    </array>
                </dict>
            </array>
        </dict>
        </plist>
        """
        let documentWflow = """
        <?xml version="1.0" encoding="UTF-8"?>
        <!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
        <plist version="1.0">
        <dict>
            <key>AMApplicationBuild</key>
            <string>523</string>
            <key>AMApplicationVersion</key>
            <string>2.10</string>
            <key>AMDocumentVersion</key>
            <string>2</string>
            <key>actions</key>
            <array>
                <dict>
                    <key>action</key>
                    <dict>
                        <key>AMAccepts</key>
                        <dict>
                            <key>Container</key>
                            <string>List</string>
                            <key>Optional</key>
                            <true/>
                            <key>Types</key>
                            <array>
                                <string>com.apple.cocoa.path</string>
                            </array>
                        </dict>
                        <key>AMActionVersion</key>
                        <string>2.0.3</string>
                        <key>AMApplication</key>
                        <array>
                            <string>Automator</string>
                        </array>
                        <key>AMParameterProperties</key>
                        <dict>
                            <key>COMMAND_STRING</key>
                            <dict/>
                            <key>CheckedForUserDefaultShell</key>
                            <dict/>
                            <key>inputMethod</key>
                            <dict/>
                            <key>shell</key>
                            <dict/>
                            <key>source</key>
                            <dict/>
                        </dict>
                        <key>AMProvides</key>
                        <dict>
                            <key>Container</key>
                            <string>List</string>
                            <key>Types</key>
                            <array>
                                <string>com.apple.cocoa.path</string>
                            </array>
                        </dict>
                        <key>ActionBundlePath</key>
                        <string>/System/Library/Automator/Run Shell Script.action</string>
                        <key>ActionName</key>
                        <string>Run Shell Script</string>
                        <key>ActionParameters</key>
                        <dict>
                            <key>COMMAND_STRING</key>
                            <string>open -b com.astrolithia.ShioriMac -- "$@"</string>
                            <key>CheckedForUserDefaultShell</key>
                            <true/>
                            <key>inputMethod</key>
                            <integer>1</integer>
                            <key>shell</key>
                            <string>/bin/zsh</string>
                            <key>source</key>
                            <string></string>
                        </dict>
                        <key>BundleIdentifier</key>
                        <string>com.apple.RunShellScript</string>
                        <key>CFBundleVersion</key>
                        <string>2.0.3</string>
                        <key>CanShowSelectedItemsWhenRun</key>
                        <false/>
                        <key>CanShowWhenRun</key>
                        <true/>
                        <key>Category</key>
                        <array>
                            <string>AMCategoryUtilities</string>
                        </array>
                        <key>Class Name</key>
                        <string>RunShellScriptAction</string>
                        <key>InputUUID</key>
                        <string>4D9A2F80-3B1E-42B1-9B10-111111111111</string>
                        <key>OutputUUID</key>
                        <string>4D9A2F80-3B1E-42B1-9B10-222222222222</string>
                        <key>UUID</key>
                        <string>4D9A2F80-3B1E-42B1-9B10-333333333333</string>
                    </dict>
                </dict>
            </array>
            <key>connectors</key>
            <dict/>
            <key>workflowMetaData</key>
            <dict>
                <key>applicationBundleID</key>
                <string>com.apple.finder</string>
                <key>applicationBundleIDsByPath</key>
                <dict>
                    <key>/System/Library/CoreServices/Finder.app</key>
                    <string>com.apple.finder</string>
                </dict>
                <key>applicationPath</key>
                <string>/System/Library/CoreServices/Finder.app</string>
                <key>applicationPaths</key>
                <array>
                    <string>/System/Library/CoreServices/Finder.app</string>
                </array>
                <key>inputTypeIdentifier</key>
                <string>com.apple.Automator.fileSystemObject</string>
                <key>outputTypeIdentifier</key>
                <string>com.apple.Automator.nothing</string>
                <key>presentationMode</key>
                <integer>15</integer>
                <key>processesInput</key>
                <integer>0</integer>
                <key>serviceApplicationBundleID</key>
                <string>com.apple.finder</string>
                <key>serviceApplicationPath</key>
                <string>/System/Library/CoreServices/Finder.app</string>
                <key>serviceInputTypeIdentifier</key>
                <string>com.apple.Automator.fileSystemObject</string>
                <key>serviceOutputTypeIdentifier</key>
                <string>com.apple.Automator.nothing</string>
                <key>serviceProcessesInput</key>
                <integer>0</integer>
                <key>systemImageName</key>
                <string>NSActionTemplate</string>
                <key>useAutomaticInputType</key>
                <integer>0</integer>
                <key>workflowTypeIdentifier</key>
                <string>com.apple.Automator.servicesMenu</string>
            </dict>
        </dict>
        </plist>
        """
        try Data(infoPlist.utf8).write(to: contentsDir.appendingPathComponent("Info.plist"), options: .atomic)
        try Data(documentWflow.utf8).write(to: contentsDir.appendingPathComponent("document.wflow"), options: .atomic)
    }
}
