import Foundation
#if canImport(CoreGraphics)
import CoreGraphics
#endif

nonisolated struct CommunityMangaTagSearch<Filter: Sendable>: Sendable {
    let title: String
    let filter: Filter
}

nonisolated enum CommunityMangaTags {
    static func search<Filter: Sendable>(for tag: String, matching: (String) -> Filter?) -> CommunityMangaTagSearch<Filter>? {
        let title = tag.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !title.isEmpty, let filter = matching(title) else { return nil }
        return .init(title: title, filter: filter)
    }

    static func displayNames(_ tags: [String]?) -> [String] {
        var seen = Set<String>()
        return (tags ?? []).compactMap { tag in
            let name = tag.trimmingCharacters(in: .whitespacesAndNewlines)
            return !name.isEmpty && seen.insert(name).inserted ? name : nil
        }
    }
}

nonisolated struct CommunityMangaTagLayout {
    let frames: [CGRect]
    let size: CGSize

    init(sizes: [CGSize], width: CGFloat?, spacing: CGFloat = 6) {
        let limit = Self.widthLimit(width) ?? .infinity
        var positions: [CGRect] = []
        positions.reserveCapacity(sizes.count)
        var rowWidth: CGFloat = 0
        var rowHeight: CGFloat = 0
        var y: CGFloat = 0
        var widest: CGFloat = 0

        for size in sizes {
            let width = min(size.width, limit)
            var x = rowWidth == 0 ? 0 : rowWidth + spacing
            if x > 0, x + width > limit {
                y += rowHeight + spacing
                rowHeight = 0
                x = 0
            }
            positions.append(CGRect(x: x, y: y, width: width, height: size.height))
            rowWidth = x + width
            rowHeight = max(rowHeight, size.height)
            widest = max(widest, rowWidth)
        }

        frames = positions
        size = CGSize(width: widest, height: y + rowHeight)
    }

    static func widthLimit(_ proposed: CGFloat?) -> CGFloat? {
        guard let proposed, proposed.isFinite else { return nil }
        return max(0, proposed)
    }
}
