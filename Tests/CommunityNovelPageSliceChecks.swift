import AppKit
import Foundation

@main
struct CommunityNovelPageSliceChecks {
    static func main() throws {
        let baseStyle = NSMutableParagraphStyle()
        baseStyle.firstLineHeadIndent = 36
        baseStyle.lineHeightMultiple = 1.5
        baseStyle.paragraphSpacing = 8

        let text = "这个家也很配合，开始采用残酷的手法。或许是之前住的魔女教它的方法。\n\n最近时常切下人类手腕并收集起来。"
        let attributed = NSAttributedString(string: text, attributes: [.paragraphStyle: baseStyle])
        let ns = text as NSString

        // 1. Slice starting at offset 0 keeps 2-em first-line indent
        let firstEnd = ns.range(of: "法。").location
        let page1 = CommunityNovelPageSlice.slice(attributed, range: NSRange(location: 0, length: firstEnd))
        try expect(indent(at: 0, in: page1) == 36, "paragraph beginning at start of chapter keeps first-line indent")

        // 2. Slice continuing mid-paragraph ("法。或许...\n\n最近时常...") strips indent ONLY on leading continued fragment
        let page2Range = NSRange(location: firstEnd, length: ns.length - firstEnd)
        let page2 = CommunityNovelPageSlice.slice(attributed, range: page2Range)
        try expect(page2.string == ns.substring(with: page2Range), "UTF-16 slice content and length stay exact")
        try expect(indent(at: 0, in: page2) == 0, "mid-paragraph continuation at top of next page must not indent")
        let nextParaLoc = (page2.string as NSString).range(of: "最近时常").location
        try expect(indent(at: nextParaLoc, in: page2) == 36, "subsequent new paragraph on the same page keeps 2-em indent")
        let continuedStyle = page2.attribute(.paragraphStyle, at: 0, effectiveRange: nil) as? NSParagraphStyle
        try expect(continuedStyle?.lineHeightMultiple == 1.5 && continuedStyle?.paragraphSpacing == 8,
                   "stripping first-line indent preserves all other paragraph style attributes")

        // 3. Slice starting immediately after a newline keeps 2-em indent
        let exactParaStart = ns.range(of: "最近时常").location
        let pageAfterBreak = CommunityNovelPageSlice.slice(
            attributed,
            range: NSRange(location: exactParaStart, length: ns.length - exactParaStart)
        )
        try expect(indent(at: 0, in: pageAfterBreak) == 36, "slice beginning after newline keeps first-line indent")

        // 4. Slice starting right ON a newline after the end of a paragraph keeps the following paragraph indented
        let breakLoc = ns.range(of: "\n\n").location
        let pageStartingWithBreak = CommunityNovelPageSlice.slice(
            attributed,
            range: NSRange(location: breakLoc, length: ns.length - breakLoc)
        )
        let paraInBreakPage = (pageStartingWithBreak.string as NSString).range(of: "最近时常").location
        try expect(indent(at: paraInBreakPage, in: pageStartingWithBreak) == 36,
                   "slice beginning on a trailing newline keeps the following paragraph indented")

        // 5. Entire middle page of a long single paragraph has 0 indent throughout
        let midOnly = CommunityNovelPageSlice.slice(attributed, range: NSRange(location: firstEnd, length: 10))
        try expect(indent(at: 0, in: midOnly) == 0 && indent(at: 9, in: midOnly) == 0,
                   "middle page with no paragraph break stays flush left")

        print("Community novel page slice checks passed")
    }

    private static func indent(at location: Int, in attributed: NSAttributedString) -> CGFloat {
        (attributed.attribute(.paragraphStyle, at: location, effectiveRange: nil) as? NSParagraphStyle)?.firstLineHeadIndent ?? 0
    }

    private static func expect(_ condition: Bool, _ reason: String) throws {
        if !condition { throw Failure(reason: reason) }
    }

    private struct Failure: Error, CustomStringConvertible {
        let reason: String
        var description: String { reason }
    }
}
