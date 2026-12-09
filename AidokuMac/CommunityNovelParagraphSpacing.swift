import Foundation

/// Style empty source paragraphs in place. Character indices still match the stored UTF-16 offsets.
nonisolated enum CommunityNovelParagraphSpacing {
    struct BlankParagraph: Equatable {
        let range: NSRange
        let followsBlank: Bool

        func height(points: Int) -> CGFloat {
            // TextKit treats zero maximumLineHeight as unlimited.
            CGFloat(followsBlank ? 1 : max(1, points))
        }
    }

    static func blankParagraphs(in text: String) -> [BlankParagraph] {
        let source = text as NSString
        let nonWhitespace = CharacterSet.whitespaces.inverted
        var blank: [BlankParagraph] = []
        var previousWasBlank = false
        var start = 0
        while start < source.length {
            var end = 0
            var contentsEnd = 0
            source.getParagraphStart(nil, end: &end, contentsEnd: &contentsEnd, for: NSRange(location: start, length: 0))
            guard end > start else { break }
            let contents = NSRange(location: start, length: contentsEnd - start)
            let isBlank = contentsEnd < end && source.rangeOfCharacter(from: nonWhitespace, range: contents).location == NSNotFound
            if isBlank {
                blank.append(.init(range: NSRange(location: start, length: end - start), followsBlank: previousWasBlank))
            }
            previousWasBlank = isBlank
            start = end
        }
        return blank
    }
}
