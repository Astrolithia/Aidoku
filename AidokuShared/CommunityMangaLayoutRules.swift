import Foundation
#if canImport(CoreGraphics)
import CoreGraphics
#endif

nonisolated enum CommunityMangaLayoutRules {
    enum DetectedMode: Equatable {
        case rightToLeft, webtoon
    }

    static let sampleLimit = 3

    static func isWidePage(_ size: CGSize) -> Bool {
        guard valid(size) else { return false }
        return size.width > size.height
    }

    static func isVeryTallPage(_ size: CGSize) -> Bool {
        valid(size) && size.height / size.width >= 4
    }

    static func detectMode(in samples: [CGSize]) -> DetectedMode {
        let decoded = samples.filter(valid)
        if decoded.contains(where: isVeryTallPage) { return .webtoon }
        let tall = decoded.count { $0.height / $0.width >= 2.6 }
        return tall > 0 && tall > decoded.count / 2 ? .webtoon : .rightToLeft
    }

    static func spread(
        containing index: Int, pageCount: Int, pairPages: Bool, singlePages: Set<Int>, firstPageAlone: Bool
    ) -> ClosedRange<Int> {
        guard pairPages, !singlePages.contains(index), !(firstPageAlone && index == 0) else { return index...index }
        let previousSingle = max(singlePages.lazy.filter { $0 < index }.max() ?? -1, firstPageAlone ? 0 : -1)
        let firstPaired = previousSingle + 1
        let start = index - (index - firstPaired) % 2
        let partner = start + 1
        return start...(partner < pageCount && !singlePages.contains(partner) ? partner : start)
    }

    private static func valid(_ size: CGSize) -> Bool {
        size.width.isFinite && size.height.isFinite && size.width > 0 && size.height > 0
    }
}
