import CoreGraphics
import CryptoKit
import Foundation
import ImageIO
import UniformTypeIdentifiers
import ZIPFoundation

/// Read-only inspection of a local CBZ volume prior to registering an ingest job.
/// Never modifies or removes the user's source archive.
nonisolated struct ShioriCBZInspection: Sendable {
    let sourceURL: URL
    let filename: String
    let fileSize: Int64
    let sha256: String
    let sourceMTime: Double
    let pages: Int
    let coverJPEG: Data
    let seriesTitle: String
    let title: String
    let writer: String
    let volume: String
    let suggestedPosition: Int
    let suggestedRelativePath: String
    let hasComicInfo: Bool

    var missingVolume: Bool {
        volume.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
    }

    enum Failure: LocalizedError {
        case unreadableArchive
        case epubNotSupported
        case emptyPages
        case pageTooLarge
        case coverExtractionFailed

        var errorDescription: String? {
            switch self {
            case .unreadableArchive:
                return "无法打开该 CBZ 压缩包，请确认文件完整且为标准 ZIP/CBZ 格式。"
            case .epubNotSupported:
                return "这是一个 EPUB 文件，单卷入库第一阶段仅支持标准 CBZ 漫画。"
            case .emptyPages:
                return "CBZ 中未找到可读的 PNG/JPEG 漫画页面。"
            case .pageTooLarge:
                return "CBZ 中存在超过单页大小上限（32 MiB）或损坏的图片条目。"
            case .coverExtractionFailed:
                return "无法从 CBZ 首页生成有效的 JPEG 封面缩略图。"
            }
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

        var imagePaths: [String] = []
        var comicInfoEntry: Entry?
        for (index, entry) in archive.enumerated() {
            try Task.checkCancellation()
            guard index < 10_000 else { throw Failure.unreadableArchive }
            guard entry.type == .file else { continue }
            if entry.path == "mimetype" {
                var mimeData = Data()
                _ = try? archive.extract(entry) { chunk in
                    if mimeData.count < 64 { mimeData.append(chunk.prefix(64 - mimeData.count)) }
                }
                if mimeData == Data("application/epub+zip".utf8) {
                    throw Failure.epubNotSupported
                }
            }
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

        var coverJPEG: Data?
        for path in imagePaths.prefix(3) {
            try Task.checkCancellation()
            guard let entry = archive[path] else { continue }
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
                coverJPEG = encoded
                break
            }
        }
        guard let coverJPEG else { throw Failure.coverExtractionFailed }

        let (fileSize, sha256) = try hashFile(url: url)

        let filename = url.lastPathComponent
        let stem = url.deletingPathExtension().lastPathComponent
        let parentName = url.deletingLastPathComponent().lastPathComponent
        let genericFolders: Set<String> = ["Desktop", "Downloads", "Documents", "tmp", "Temp", ""]

        let inferredSeries: String
        if let series = comicInfo?.series, !series.isEmpty {
            inferredSeries = series
        } else if !genericFolders.contains(parentName) {
            inferredSeries = parentName
        } else {
            inferredSeries = stem
        }

        let inferredTitle = (comicInfo?.title.isEmpty == false) ? comicInfo!.title : stem
        let inferredWriter = comicInfo?.writer ?? ""
        let inferredVolume: String
        if let volume = comicInfo?.volume, !volume.isEmpty {
            inferredVolume = volume
        } else if let detected = LocalComicVolumeTitle.number(in: stem, work: inferredSeries) {
            inferredVolume = String(detected)
        } else {
            inferredVolume = ""
        }
        let suggestedPosition = max(1, Int(inferredVolume) ?? 1)
        let suggestedPath = ShioriIngest.suggestedRelativePath(
            seriesTitle: inferredSeries,
            volume: inferredVolume,
            originalFilename: filename
        )

        return Self(
            sourceURL: url,
            filename: filename,
            fileSize: fileSize,
            sha256: sha256,
            sourceMTime: mtime,
            pages: imagePaths.count,
            coverJPEG: coverJPEG,
            seriesTitle: inferredSeries,
            title: inferredTitle,
            writer: inferredWriter,
            volume: inferredVolume,
            suggestedPosition: suggestedPosition,
            suggestedRelativePath: suggestedPath,
            hasComicInfo: comicInfo != nil
        )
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
