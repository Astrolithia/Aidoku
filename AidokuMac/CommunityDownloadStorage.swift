import Foundation

struct CommunityDownloadWork: Identifiable {
    let id: CommunityLibraryEntry.ID
    let copies: [CommunityChapterDownload]
    var entry: CommunityLibraryEntry { copies[0].manga }

    static func grouped(_ copies: [CommunityChapterDownload]) -> [Self] {
        let groups = Dictionary(grouping: copies, by: \.manga.id)
        var seen = Set<CommunityLibraryEntry.ID>()
        return copies.compactMap { copy in
            let id = copy.manga.id
            guard seen.insert(id).inserted, let group = groups[id] else { return nil }
            return .init(id: id, copies: group)
        }
    }
}

nonisolated enum CommunityDownloadStorage {
    struct Copy: Sendable {
        let id: UUID
        let folder: URL
        let pageExtensions: [String]
    }

    struct Size: Sendable {
        var bytes: Int64 = 0
        var isPartial = false

        mutating func add(_ value: Int64) {
            let (sum, overflow) = bytes.addingReportingOverflow(value)
            bytes = overflow ? Int64.max : sum
        }

        var label: String {
            if isPartial, bytes == 0 { return "大小未知" }
            let count = ByteCountFormatter.string(fromByteCount: bytes, countStyle: .file)
            return isPartial ? "至少 \(count)" : "约 \(count)"
        }
    }

    @concurrent static func measure(_ copies: [Copy]) async -> [UUID: Size] {
        var sizes: [UUID: Size] = [:]
        for copy in copies {
            if Task.isCancelled { return [:] }
            guard let folder = try? copy.folder.resourceValues(forKeys: [.isDirectoryKey, .isSymbolicLinkKey]),
                  folder.isDirectory == true, folder.isSymbolicLink == false else {
                sizes[copy.id] = .init(isPartial: true)
                continue
            }
            var size = Size()
            let files = copy.pageExtensions.enumerated().lazy.map { "\($0.offset).\($0.element)" }
            for name in ["chapter.json"] + files {
                if Task.isCancelled { return [:] }
                let url = copy.folder.appendingPathComponent(name)
                guard let values = try? url.resourceValues(forKeys: [.isRegularFileKey, .isSymbolicLinkKey,
                                                                       .totalFileAllocatedSizeKey, .fileAllocatedSizeKey, .fileSizeKey]),
                      values.isRegularFile == true, values.isSymbolicLink == false,
                      let bytes = values.totalFileAllocatedSize ?? values.fileAllocatedSize ?? values.fileSize, bytes >= 0 else {
                    size.isPartial = true
                    continue
                }
                size.add(Int64(bytes))
            }
            sizes[copy.id] = size
        }
        return sizes
    }

    static func estimate(for ids: [UUID], in sizes: [UUID: Size]) -> Size {
        var total = Size()
        for id in ids {
            guard let size = sizes[id] else { total.isPartial = true; continue }
            total.add(size.bytes)
            total.isPartial = total.isPartial || size.isPartial
        }
        return total
    }
}
