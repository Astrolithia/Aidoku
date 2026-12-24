import CoreGraphics
import Foundation
import ImageIO
import UniformTypeIdentifiers

/// Retain the input bytes for export or import. Only the on-screen rendition is scaled.
nonisolated struct CommunityCoverAsset: Sendable {
    static let maxBytes = 32 * 1024 * 1024
    let data: Data
    let type: UTType
    let preview: CGImage

    init(data: Data, previewLimit: Int = 1600) throws {
        guard data.count <= Self.maxBytes else { throw Failure.tooLarge }
        guard !data.isEmpty, let source = CGImageSourceCreateWithData(data as CFData, nil),
              let identifier = CGImageSourceGetType(source), let type = UTType(identifier as String),
              type.conforms(to: .image), type.preferredFilenameExtension != nil,
              let properties = CGImageSourceCopyPropertiesAtIndex(source, 0, nil) as? [CFString: Any],
              let width = properties[kCGImagePropertyPixelWidth] as? Int, let height = properties[kCGImagePropertyPixelHeight] as? Int,
              width > 0, height > 0 else { throw Failure.invalidImage }
        guard width <= 16_384, height <= 16_384, width * height <= 48_000_000 else { throw Failure.tooLarge }
        let options: [CFString: Any] = [
            kCGImageSourceCreateThumbnailFromImageAlways: true,
            kCGImageSourceCreateThumbnailWithTransform: true,
            kCGImageSourceShouldCacheImmediately: true,
            kCGImageSourceThumbnailMaxPixelSize: previewLimit
        ]
        guard let preview = CGImageSourceCreateThumbnailAtIndex(source, 0, options as CFDictionary) else { throw Failure.invalidImage }
        self.data = data
        self.type = type
        self.preview = preview
    }

    static func readFile(_ url: URL) throws -> Data {
        guard url.isFileURL else { throw Failure.invalidImage }
        let access = url.startAccessingSecurityScopedResource()
        defer { if access { url.stopAccessingSecurityScopedResource() } }
        // Managed covers use a query value to invalidate decoded thumbnail cache entries.
        let file = URL(fileURLWithPath: url.path)
        let values = try file.resourceValues(forKeys: [.isRegularFileKey, .fileSizeKey])
        guard values.isRegularFile == true, let size = values.fileSize, size > 0 else { throw Failure.invalidImage }
        guard size <= maxBytes else { throw Failure.tooLarge }
        let handle = try FileHandle(forReadingFrom: file)
        defer { try? handle.close() }
        let data = try handle.read(upToCount: maxBytes + 1) ?? Data()
        guard data.count <= maxBytes else { throw Failure.tooLarge }
        return data
    }

    enum Failure: LocalizedError {
        case unavailable, invalidImage, tooLarge, invalidWork

        var errorDescription: String? {
            switch self {
            case .unavailable: "无法获取封面原图。请检查图源或稍后重试。"
            case .invalidImage: "这个文件不是可读取的图片。"
            case .tooLarge: "封面文件或图片尺寸超过读取上限。"
            case .invalidWork: "无法确认这部作品，未更换封面。"
            }
        }
    }
}
