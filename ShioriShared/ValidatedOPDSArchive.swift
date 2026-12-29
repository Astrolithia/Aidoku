import Foundation
import ZIPFoundation

/// Validate the staged download off the UI actor; only a validated payload can replace a local book.
nonisolated struct ValidatedOPDSArchive: Sendable {
    let url: URL
    let format: OPDSAcquisition.Format

    let pageCount: Int
    let textLength: LocalEPUB.TextLength?

    private init(url: URL, format: OPDSAcquisition.Format, pageCount: Int, textLength: LocalEPUB.TextLength?) {
        self.pageCount = pageCount
        self.textLength = textLength
        self.url = url
        self.format = format
    }

    @concurrent static func open(_ url: URL, format: OPDSAcquisition.Format) async throws -> Self {
        try Task.checkCancellation()
        let invalid = OPDSClient.Failure.unreadableArchive(format)
        guard let archive = try? Archive(url: url, accessMode: .read, pathEncoding: nil) else { throw invalid }
        var pageCount = 0
        var textLength: LocalEPUB.TextLength?
        for (index, item) in archive.enumerated() {
            try Task.checkCancellation()
            guard index < 10_000 else { throw invalid }
            if format == .cbz, item.type == .file, LocalComicDocument.isReadableImagePath(item.path) {
                guard validPage(item) else { throw invalid }
                pageCount += 1
            }
        }
        switch format {
        case .cbz:
            guard pageCount > 0 else { throw invalid }
            // A server negotiating at one URL must not return an EPUB in place of the requested CBZ.
            if let mime = try? LocalEPUB.read("mimetype", from: archive, limit: 64),
               mime == Data("application/epub+zip".utf8) { throw invalid }
        case .epub:
            do {
                let book = try LocalEPUB.load(archive, coverOnly: false)
                if let text = book.text {
                    textLength = .init(text)
                } else {
                    for path in book.pages {
                        try Task.checkCancellation()
                        guard let item = archive[path], validPage(item) else { throw invalid }
                    }
                    // Check that the image spine can actually render, not just that its files have image names.
                    guard let first = book.pages.first,
                          let data = try? LocalEPUB.read(first, from: archive, limit: LocalComicDocument.maxManagedPageBytes),
                          CommunityCoverImages.thumbnail(from: data) != nil else { throw invalid }
                }
            } catch {
                try Task.checkCancellation()
                throw invalid
            }
        }
        try Task.checkCancellation()
        return Self(url: url, format: format, pageCount: pageCount, textLength: textLength)
    }

    private static func validPage(_ item: Entry) -> Bool {
        item.type == .file && item.uncompressedSize > 0 && item.uncompressedSize <= LocalComicDocument.maxManagedPageBytes
    }
}
