import Foundation
#if canImport(CoreGraphics)
import CoreGraphics
#endif

nonisolated struct CommunityNovelBookLayout: Equatable {
    enum Columns: String, CaseIterable, Sendable {
        case single, double, automatic

        var title: String {
            switch self {
            case .single: "单栏"
            case .double: "双栏"
            case .automatic: "自动"
            }
        }
    }

    static let topMargin: CGFloat = 30
    static let footerHeight: CGFloat = 42
    let columns: Int
    let columnSize: CGSize
    let gap: CGFloat

    var textSpreadSize: CGSize {
        CGSize(width: columnSize.width * CGFloat(columns) + gap, height: columnSize.height)
    }

    init(viewport: CGSize, preferred: Columns, padding: CGFloat, fontSize: CGFloat) {
        let width = max(1, viewport.width)
        let margin = min(max(48, padding + 24), width / 4)
        let available = max(1, width - 2 * margin)
        let gutter = min(80, max(44, floor(width * 0.065)))
        let doubleWidth = floor(min(560, (available - gutter) / 2))
        let canFitTwo = doubleWidth >= max(235, fontSize * 11)
        let allowsTwo = preferred == .double || (preferred == .automatic && width >= 780)
        columns = canFitTwo && allowsTwo ? 2 : 1
        gap = columns == 2 ? gutter : 0
        columnSize = CGSize(
            width: columns == 2 ? doubleWidth : max(1, floor(min(704, available))),
            height: max(1, floor(viewport.height - Self.topMargin - Self.footerHeight))
        )
    }

    func edgeRailWidth(in viewportWidth: CGFloat) -> CGFloat {
        max(0, (viewportWidth - textSpreadSize.width) / 2)
    }

    // On very wide spreads the preview remains proportional, but completing it should not need an arm-length drag.
    var dragCommitWidth: CGFloat { min(textSpreadSize.width, 720) }

    /// Text stays inset on the paper; these frames are not the bounds of a page turn.
    func textFrame(for logicalSlot: Int, in viewport: CGSize, rightToLeft: Bool) -> CGRect {
        let slot = physicalSlot(for: logicalSlot, rightToLeft: rightToLeft)
        let x = edgeRailWidth(in: viewport.width) + CGFloat(slot) * (columnSize.width + gap)
        return CGRect(origin: CGPoint(x: x, y: Self.topMargin), size: columnSize)
    }

    func footerFrame(for logicalSlot: Int, in viewport: CGSize, rightToLeft: Bool) -> CGRect {
        let text = textFrame(for: logicalSlot, in: viewport, rightToLeft: rightToLeft)
        return CGRect(x: text.minX, y: text.maxY, width: text.width, height: Self.footerHeight)
    }

    func physicalSlot(for logicalSlot: Int, rightToLeft: Bool) -> Int {
        rightToLeft ? columns - 1 - logicalSlot : logicalSlot
    }
}

nonisolated struct CommunityNovelSpread: Equatable {
    let firstPage: Int
    let pages: [NSRange]

    var range: NSRange {
        let first = pages[0]
        return NSRange(location: first.location, length: NSMaxRange(pages[pages.count - 1]) - first.location)
    }

    static func group(_ pages: [NSRange], columns: Int) -> [Self] {
        let count = columns == 2 ? 2 : 1
        return stride(from: 0, to: pages.count, by: count).map { start in
            Self(firstPage: start, pages: Array(pages[start..<min(start + count, pages.count)]))
        }
    }

    static func index(containing offset: Int, in spreads: [Self]) -> Int? {
        spreads.lastIndex { $0.range.location <= offset }
    }
}
