import Foundation

/// Style empty source paragraphs and paragraph indentation in place.
/// Character indices always remain untouched so stored UTF-16 reading offsets stay exact.
nonisolated enum CommunityNovelParagraphSpacing {
    struct BlankParagraph: Equatable {
        let range: NSRange
        let followsBlank: Bool

        func height(points: Int) -> CGFloat {
            // TextKit treats zero maximumLineHeight as unlimited.
            CGFloat(followsBlank ? 1 : max(1, points))
        }
    }

    struct Analysis: Equatable {
        let blankParagraphs: [BlankParagraph]
        let nonBlankParagraphCount: Int
        let preIndentedParagraphs: [NSRange]

        /// True when the source separates paragraphs with empty lines (e.g. `\n\n`).
        var usesBlankLineSeparation: Bool {
            guard !blankParagraphs.isEmpty else { return false }
            let expectedBreaks = max(1, nonBlankParagraphCount - 1)
            return blankParagraphs.count * 2 >= expectedBreaks
        }
    }

    static func blankParagraphs(in text: String) -> [BlankParagraph] {
        analyze(text).blankParagraphs
    }

    static func analyze(_ text: String) -> Analysis {
        let source = text as NSString
        let nonWhitespace = CharacterSet.whitespaces.inverted
        var blank: [BlankParagraph] = []
        var nonBlankCount = 0
        var preIndented: [NSRange] = []
        var previousWasBlank = false
        var start = 0
        while start < source.length {
            var end = 0
            var contentsEnd = 0
            source.getParagraphStart(nil, end: &end, contentsEnd: &contentsEnd, for: NSRange(location: start, length: 0))
            guard end > start else { break }
            let contents = NSRange(location: start, length: contentsEnd - start)
            let isBlank = contentsEnd < end && source.rangeOfCharacter(from: nonWhitespace, range: contents).location == NSNotFound
            let paragraphRange = NSRange(location: start, length: end - start)
            if isBlank {
                blank.append(.init(range: paragraphRange, followsBlank: previousWasBlank))
            } else if contents.length > 0 {
                nonBlankCount += 1
                if hasLeadingIndent(in: source, range: contents) {
                    preIndented.append(paragraphRange)
                }
            }
            previousWasBlank = isBlank
            start = end
        }
        return Analysis(
            blankParagraphs: blank,
            nonBlankParagraphCount: nonBlankCount,
            preIndentedParagraphs: preIndented
        )
    }

    private static func hasLeadingIndent(in source: NSString, range: NSRange) -> Bool {
        guard range.length > 0 else { return false }
        let first = source.character(at: range.location)
        // Full-width ideographic space (U+3000) or horizontal tab
        if first == 0x3000 || first == 0x0009 {
            return true
        }
        // Two or more ASCII spaces at the start of a paragraph
        if first == 0x0020, range.length >= 2, source.character(at: range.location + 1) == 0x0020 {
            return true
        }
        return false
    }
}
