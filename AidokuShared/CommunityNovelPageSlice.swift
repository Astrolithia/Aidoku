import Foundation
#if os(macOS)
import AppKit
#elseif canImport(UIKit)
import UIKit
#endif

/// Extracts one paginated text slice without falsely applying first-line paragraph
/// indentation when the slice continues mid-paragraph from the previous page or column.
nonisolated enum CommunityNovelPageSlice {
    static func slice(_ attributed: NSAttributedString, range: NSRange) -> NSAttributedString {
        guard range.location >= 0, range.length > 0, NSMaxRange(range) <= attributed.length else {
            return NSAttributedString()
        }
        let substring = attributed.attributedSubstring(from: range)
        guard range.location > 0 else { return substring }

        let fullText = attributed.string as NSString
        if isParagraphBreak(fullText.character(at: range.location - 1)) {
            return substring
        }

        // The slice starts mid-paragraph: find the leading continued fragment up to the first break.
        let sliceText = substring.string as NSString
        var continuedLength = 0
        while continuedLength < sliceText.length, !isParagraphBreak(sliceText.character(at: continuedLength)) {
            continuedLength += 1
        }
        guard continuedLength > 0 else { return substring }

        let mutable = NSMutableAttributedString(attributedString: substring)
        let continuedRange = NSRange(location: 0, length: continuedLength)
        mutable.beginEditing()
        mutable.enumerateAttribute(.paragraphStyle, in: continuedRange, options: []) { value, subrange, _ in
            guard let style = value as? NSParagraphStyle,
                  style.firstLineHeadIndent != 0,
                  let copy = style.mutableCopy() as? NSMutableParagraphStyle else { return }
            copy.firstLineHeadIndent = 0
            mutable.addAttribute(.paragraphStyle, value: copy, range: subrange)
        }
        mutable.endEditing()
        return mutable
    }

    private static func isParagraphBreak(_ unit: unichar) -> Bool {
        unit == 0x000A || unit == 0x000D || unit == 0x2028 || unit == 0x2029
    }
}
