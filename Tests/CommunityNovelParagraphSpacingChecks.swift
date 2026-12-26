import Foundation

@main
struct CommunityNovelParagraphSpacingChecks {
    static func main() throws {
        let string = "前😀\r\n\r\n　 \r\n後\n\n末"
        let raw = string as NSString
        let blanks = CommunityNovelParagraphSpacing.blankParagraphs(in: string)
        try expect(blanks.map { raw.substring(with: $0.range) } == ["\r\n", "　 \r\n", "\n"],
                   "find empty CRLF, ideographic-space, and newline paragraphs without normalizing content")
        try expect(blanks.first?.range.location == 5, "UTF-16 positions include the two-unit emoji and untouched CRLF")
        try expect(blanks.map(\.followsBlank) == [false, true, false], "multiple empty paragraphs do not each get the full spacing")
        try expect(blanks.map { $0.height(points: 5) } == [5, 1, 5] && blanks.allSatisfy { $0.height(points: 0) == 1 },
                   "spacing stays distinct from body line height and never uses TextKit's unlimited zero value")
        let unicode = "句\u{2028}內\u{2029}\u{2029}段"
        let unicodeRanges = CommunityNovelParagraphSpacing.blankParagraphs(in: unicode)
        try expect(unicodeRanges.map { (unicode as NSString).substring(with: $0.range) } == ["\u{2029}"],
                   "line separators within real paragraphs are not treated as blank paragraphs")
        try expect(CommunityNovelParagraphSpacing.blankParagraphs(in: "單行\n沒有空段\n").isEmpty,
                   "ordinary paragraph endings and the implicit final line stay unchanged")

        let doubleNewline = CommunityNovelParagraphSpacing.analyze("第一段。\n\n「第二段。」\n\n　　已有缩进。\n\n  两空格缩进。")
        try expect(doubleNewline.usesBlankLineSeparation, "detects blank-line-separated novel text")
        try expect(doubleNewline.nonBlankParagraphCount == 4, "counts non-blank paragraphs accurately")
        try expect(doubleNewline.preIndentedParagraphs.count == 2, "detects full-width and two-space pre-indented paragraphs")

        let singleNewline = CommunityNovelParagraphSpacing.analyze("第一段。\n第二段。\n第三段。\n第四段。\n\n场景分隔。")
        try expect(!singleNewline.usesBlankLineSeparation, "keeps single-newline mode when only occasional scene breaks exist")
        try expect(singleNewline.blankParagraphs.count == 1, "still identifies the single scene-break blank paragraph")
        print("Community novel paragraph spacing checks passed")
    }

    private static func expect(_ condition: Bool, _ description: String) throws {
        if !condition { throw Failure(description: description) }
    }

    private struct Failure: Error, CustomStringConvertible {
        let description: String
    }
}
