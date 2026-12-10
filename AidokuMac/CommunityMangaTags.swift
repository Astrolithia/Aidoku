import Foundation
#if canImport(CoreGraphics)
import CoreGraphics
#endif

nonisolated enum CommunityMangaCreditRole: String, Sendable {
    case author, artist

    var title: String { self == .author ? "作者" : "作画" }
}

nonisolated struct CommunityMangaDetailsSearch<Filter: Sendable>: Sendable {
    enum Kind: Sendable {
        case tag(Filter)
        case credit(CommunityMangaCreditRole, Filter)
        case keywordCredit(CommunityMangaCreditRole)
        case keywordTitle
    }

    let title: String
    let kind: Kind

    var query: String? {
        switch kind {
        case .tag, .credit: nil
        case .keywordCredit, .keywordTitle: title
        }
    }

    var filters: [Filter] {
        switch kind {
        case .tag(let filter), .credit(_, let filter): [filter]
        case .keywordCredit, .keywordTitle: []
        }
    }

    var resultTitle: String {
        switch kind {
        case .tag: title
        case .credit(let role, _): "\(role.title)：\(title)"
        case .keywordCredit(let role): "\(role.title)名关键词：\(title)"
        case .keywordTitle: "标题搜索：\(title)"
        }
    }

    var emptyMessage: String {
        switch kind {
        case .tag: "没找到「\(title)」下的漫画。"
        case .credit: "没找到「\(title)」的作品。"
        case .keywordCredit, .keywordTitle: "没有与「\(title)」匹配的关键词结果。"
        }
    }

    static func titleKeyword(_ name: String) -> Self? {
        let title = name.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !title.isEmpty else { return nil }
        return .init(title: title, kind: .keywordTitle)
    }

    static func credit(
        _ name: String, role: CommunityMangaCreditRole, sourceID: String, supported: Bool,
        makeFilter: (String, String) -> Filter
    ) -> Self? {
        let title = name.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !title.isEmpty else { return nil }
        if supported {
            return .init(title: title, kind: .credit(role, makeFilter(role.rawValue, title)))
        }
        // Zero's ordinary site search also matches author names; it has no author filter.
        guard role == .author, sourceID == "zh.zerobyw" else { return nil }
        return .init(title: title, kind: .keywordCredit(role))
    }
}

nonisolated enum CommunityMangaTags {
    static func search<Filter: Sendable>(for tag: String, matching: (String) -> Filter?) -> CommunityMangaDetailsSearch<Filter>? {
        let title = tag.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !title.isEmpty, let filter = matching(title) else { return nil }
        return .init(title: title, kind: .tag(filter))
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
