import CoreGraphics
import Foundation
import Observation
import ZIPFoundation

nonisolated struct LocalComicDocument: Sendable {
    private enum Page: Sendable {
        case file(URL)
        case archiveEntry(String)
    }

    static let sourceID = "aidoku.mac.local"
    static let maxManagedPageBytes = 32 * 1024 * 1024
    let url: URL
    let title: String
    let managed: Bool
    private let pages: [Page]
    var shioriEdition: ShioriBookEdition? = nil
    var novelText: String? = nil
    private var epubCover: String? = nil

    var pageCount: Int { pages.count }
    var readingKey: String { url.standardizedFileURL.path }

    @concurrent static func open(url: URL, title: String? = nil, managed: Bool = false, coverOnly: Bool = false) async throws -> Self {
        try Task.checkCancellation()
        let access = url.startAccessingSecurityScopedResource()
        defer { if access { url.stopAccessingSecurityScopedResource() } }
        let isDirectory = try url.resourceValues(forKeys: [.isDirectoryKey]).isDirectory == true
        let fallback = isDirectory ? url.lastPathComponent : url.deletingPathExtension().lastPathComponent
        if !isDirectory, url.pathExtension.lowercased() == "epub" {
            let archive = try Archive(url: url, accessMode: .read, pathEncoding: nil)
            let book = try LocalEPUB.load(archive, coverOnly: coverOnly)
            let name = book.title.flatMap { $0.isEmpty ? nil : $0 }
            return .init(url: url, title: title ?? name ?? fallback, managed: managed, pages: book.pages.map(Page.archiveEntry),
                         novelText: book.text, epubCover: book.cover)
        }
        let pages: [Page]
        if isDirectory && !managed {
            let files = try FileManager.default.contentsOfDirectory(at: url, includingPropertiesForKeys: nil, options: [.skipsHiddenFiles])
            pages = files.filter { isReadableImagePath($0.lastPathComponent) }
                .sorted { $0.lastPathComponent.localizedStandardCompare($1.lastPathComponent) == .orderedAscending }
                .map { .file($0) }
        } else {
            let archive = try Archive(url: url, accessMode: .read, pathEncoding: nil)
            pages = archive.filter { $0.type == .file && isReadableImagePath($0.path) }
                .map(\.path)
                .sorted { $0.localizedStandardCompare($1) == .orderedAscending }
                .map { .archiveEntry($0) }
        }
        guard !pages.isEmpty else { throw Failure.empty }
        try Task.checkCancellation()
        return .init(url: url, title: title ?? fallback, managed: managed, pages: pages)
    }

    @concurrent func pageData(at index: Int, limit: Int? = nil) async throws -> Data {
        try Task.checkCancellation()
        guard pages.indices.contains(index) else { throw CocoaError(.fileReadCorruptFile) }
        let access = url.startAccessingSecurityScopedResource()
        defer { if access { url.stopAccessingSecurityScopedResource() } }
        let isBoundedArchive = managed || url.pathExtension.lowercased() == "epub"
        let maxBytes = isBoundedArchive ? min(limit ?? Self.maxManagedPageBytes, Self.maxManagedPageBytes) : limit
        switch pages[index] {
        case .file(let file):
            if let maxBytes {
                let handle = try FileHandle(forReadingFrom: file)
                defer { try? handle.close() }
                let data = try handle.read(upToCount: maxBytes + 1) ?? Data()
                guard data.count <= maxBytes else { throw Failure.pageTooLarge }
                return data
            }
            return try Data(contentsOf: file)
        case .archiveEntry(let name):
            let archive = try Archive(url: url, accessMode: .read, pathEncoding: nil)
            guard let entry = archive[name] else { throw CocoaError(.fileReadCorruptFile) }
            if let maxBytes, entry.uncompressedSize > maxBytes { throw Failure.pageTooLarge }
            var data = Data()
            _ = try archive.extract(entry) { chunk in
                try Task.checkCancellation()
                if let maxBytes, chunk.count > maxBytes - data.count { throw Failure.pageTooLarge }
                data.append(chunk)
            }
            return data
        }
    }

    @concurrent func cover() async -> CGImage? {
        if let epubCover {
            let access = url.startAccessingSecurityScopedResource()
            defer { if access { url.stopAccessingSecurityScopedResource() } }
            if let archive = try? Archive(url: url, accessMode: .read, pathEncoding: nil),
               let data = try? LocalEPUB.read(epubCover, from: archive, limit: 16 * 1024 * 1024),
               let image = CommunityCoverImages.thumbnail(from: data) { return image }
        }
        // Use the first usable page, without opening the whole book or contacting the OPDS server.
        for index in pages.indices.prefix(3) {
            guard !Task.isCancelled else { return nil }
            if let data = try? await pageData(at: index, limit: 16 * 1024 * 1024),
               let image = CommunityCoverImages.thumbnail(from: data) { return image }
        }
        return nil
    }

    static func isReadableImagePath(_ path: String) -> Bool {
        ["png", "jpg", "jpeg"].contains((path as NSString).pathExtension.lowercased())
            && !path.split(separator: "/").contains { $0 == "__MACOSX" || $0.hasPrefix(".") }
    }

    private enum Failure: LocalizedError {
        case empty, pageTooLarge
        var errorDescription: String? {
            switch self {
            case .empty: "没有找到 PNG 或 JPEG 图片。"
            case .pageTooLarge: "此页超出可读取大小。"
            }
        }
    }
}

@MainActor @Observable
final class LocalComicPlayback {
    let document: LocalComicDocument
    var shelfID: LocalComicShelfIndex.Entry.ID?

    init(document: LocalComicDocument, shelfID: LocalComicShelfIndex.Entry.ID?) {
        self.document = document
        self.shelfID = shelfID
    }
}
