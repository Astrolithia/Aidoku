import AidokuMacRunner
import SwiftUI
import UIKit

struct MobileNovelReader: View {
    let sourceID: String
    let mangaKey: String
    let chapter: AidokuMacRunner.Chapter
    let rawText: String
    var initialOffsetOverride: Int? = nil
    var onTextOffsetChange: ((Int) -> Void)? = nil
    let onToggleTools: () -> Void
    let onNextChapter: () -> Void
    let onPreviousChapter: () -> Void

    private var prefs = MobileNovelPreferences()
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var turn: CommunityMangaTurn?
    @State private var curl: MobilePaperTurn?

    private var animationStyle: CommunityMangaTurn.Style? {
        prefs.turnAnimationStyle.effective(enabled: prefs.turnAnimationEnabled, isPaged: prefs.layout == .paged, reduceMotion: reduceMotion)
    }

    @State private var readingAnchor: Int?
    private var currentOffset: Int {
        let saved = readingAnchor ?? initialOffsetOverride ?? progress.savedTextOffset
        return min(max(0, saved), max(0, rawText.utf16.count - 1))
    }
    @State private var pageRanges: [NSRange] = []
    @State private var currentPageIndex: Int = 0
    @State private var hasOpened = false

    private var progress: CommunityChapterProgress {
        CommunityChapterProgress(sourceID: sourceID, mangaKey: mangaKey, chapterKey: chapter.key)
    }

    var body: some View {
        let attributed = makeAttributedText()
        let theme = prefs.theme

        ZStack {
            Color(uiColor: theme.paperColor)
                .ignoresSafeArea()

            if prefs.layout == .scroll {
                MobileNovelScrollTextView(
                    chapterKey: chapter.key,
                    attributedText: attributed,
                    paperColor: theme.paperColor,
                    horizontalPadding: prefs.typography.horizontalPadding,
                    initialUTF16Offset: currentOffset,
                    onProgress: { offset, reachedEnd in
                        readingAnchor = offset
                        if let onTextOffsetChange {
                            onTextOffsetChange(offset)
                        } else {
                            progress.recordTextPosition(offset, reachedEnd: reachedEnd)
                        }
                    },
                    onToggleTools: onToggleTools
                )
                .ignoresSafeArea(edges: .bottom)
            } else {
                GeometryReader { proxy in
                    let contentSize = CGSize(
                        width: max(120, proxy.size.width - prefs.typography.horizontalPadding * 2),
                        height: max(180, proxy.size.height - 96)
                    )
                    let rtl = prefs.direction == .rightToLeft
                    let paper = Color(uiColor: theme.paperColor)
                    let canCurl = animationStyle == .pageFlip && !pageRanges.isEmpty
                    leaf(currentPageIndex, in: attributed)
                        .modifier(MobilePageTransition(turn: $turn, ready: true, paper: paper) { old in
                            leaf(old.lowerBound, in: attributed)
                        })
                        .contentShape(Rectangle())
                        .onTapGesture { location in
                            guard curl == nil, proxy.size.width > 0 else { return }
                            let x = location.x / proxy.size.width
                            guard x < 0.28 || x > 0.72 else { return onToggleTools() }
                            let forward = (x > 0.72) != rtl
                            if canCurl, let next = target(forward) {
                                curl = MobilePaperTurn(from: currentPageIndex, to: next,
                                                       grip: location.y / max(1, proxy.size.height))
                            } else {
                                navigate(forward: forward)
                            }
                        }
                        .modifier(MobilePaperInteraction(
                            turn: $curl, enabled: canCurl, index: currentPageIndex,
                            rtl: rtl, size: proxy.size, insets: proxy.safeAreaInsets,
                            paper: paper, ready: true, target: target, navigate: navigate
                        ) { leaf($0, in: attributed) })
                        .onAppear {
                            repaginate(attributed: attributed, size: contentSize)
                        }
                        .onChange(of: contentSize) { _, newSize in
                            repaginate(attributed: attributed, size: newSize)
                        }
                        .onChange(of: prefs.typography) { _, _ in
                            repaginate(attributed: attributed, size: contentSize)
                        }
                }
            }
        }
        .onChange(of: animationStyle) { turn = nil }
        .onChange(of: prefs.direction) { turn = nil }
        .onChange(of: prefs.layout) { turn = nil }
        .onAppear {
            guard !hasOpened else { return }
            hasOpened = true
            let anchor = currentOffset
            readingAnchor = anchor
            if onTextOffsetChange == nil && !rawText.isEmpty {
                progress.recordTextPosition(anchor, reachedEnd: false)
            }
        }
    }

    private func makeAttributedText() -> NSAttributedString {
        let typography = prefs.typography
        let analysis = CommunityNovelParagraphSpacing.analyze(rawText)
        let bodySpacing: CGFloat = analysis.usesBlankLineSeparation ? 0 : CGFloat(typography.paragraphSpacing)
        let indentWidth: CGFloat = typography.firstLineIndent ? typography.fontSize * 2 : 0

        let paragraph = NSMutableParagraphStyle()
        paragraph.lineHeightMultiple = typography.lineHeight
        paragraph.paragraphSpacing = bodySpacing
        paragraph.firstLineHeadIndent = indentWidth
        paragraph.lineBreakMode = .byWordWrapping

        let styled = NSMutableAttributedString(string: rawText, attributes: [
            .font: typography.font,
            .foregroundColor: prefs.theme.inkColor,
            .paragraphStyle: paragraph
        ])

        guard !analysis.blankParagraphs.isEmpty || (indentWidth > 0 && !analysis.preIndentedParagraphs.isEmpty) else {
            return styled
        }

        styled.beginEditing()
        if indentWidth > 0 && !analysis.preIndentedParagraphs.isEmpty {
            let unindented = NSMutableParagraphStyle()
            unindented.lineHeightMultiple = typography.lineHeight
            unindented.paragraphSpacing = bodySpacing
            unindented.firstLineHeadIndent = 0
            unindented.lineBreakMode = .byWordWrapping
            for range in analysis.preIndentedParagraphs {
                styled.addAttribute(.paragraphStyle, value: unindented, range: range)
            }
        }
        if !analysis.blankParagraphs.isEmpty {
            let heights = Set(analysis.blankParagraphs.map { $0.height(points: typography.paragraphSpacing) })
            let styles = Dictionary(uniqueKeysWithValues: heights.map { height in
                let style = NSMutableParagraphStyle()
                style.minimumLineHeight = height
                style.maximumLineHeight = height
                style.paragraphSpacing = 0
                style.firstLineHeadIndent = 0
                return (height, style)
            })
            for blank in analysis.blankParagraphs {
                if let style = styles[blank.height(points: typography.paragraphSpacing)] {
                    styled.addAttribute(.paragraphStyle, value: style, range: blank.range)
                }
            }
        }
        styled.endEditing()
        return styled
    }

    private func repaginate(attributed: NSAttributedString, size: CGSize) {
        guard size.width > 40, size.height > 40 else { return }
        turn = nil
        curl = nil
        let ranges = Self.paginate(attributed, in: size)
        pageRanges = ranges
        guard !ranges.isEmpty else {
            currentPageIndex = 0
            return
        }
        if let match = ranges.firstIndex(where: { NSLocationInRange(currentOffset, $0) }) {
            currentPageIndex = match
        } else {
            currentPageIndex = min(currentPageIndex, ranges.count - 1)
        }
        // Reflow only changes the visible range. Never round the saved anchor down to its start.
    }

    private func page(_ index: Int, in attributed: NSAttributedString) -> some View {
        MobileNovelPageSliceView(
            attributedText: attributed.attributedSubstring(from: pageRanges[index]),
            paperColor: prefs.theme.paperColor
        )
        .padding(.horizontal, prefs.typography.horizontalPadding)
        .padding(.top, 20)
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
    }

    private func target(_ forward: Bool) -> Int? {
        let next = currentPageIndex + (forward ? 1 : -1)
        return pageRanges.indices.contains(next) ? next : nil
    }

    @ViewBuilder
    private func leaf(_ index: Int, in attributed: NSAttributedString) -> some View {
        if pageRanges.indices.contains(index) {
            VStack(spacing: 0) {
                page(index, in: attributed)
                HStack {
                    Text(chapter.communityDisplayTitle)
                        .lineLimit(1)
                    Spacer()
                    if !pageRanges.isEmpty {
                        Text("\(index + 1) / \(pageRanges.count)")
                            .monospacedDigit()
                    }
                }
                .font(.caption2)
                .foregroundStyle(Color(uiColor: prefs.theme.inkColor).opacity(0.6))
                .padding(.horizontal, prefs.typography.horizontalPadding)
                .padding(.bottom, 16)
            }
        } else {
            ProgressView().frame(maxWidth: .infinity, maxHeight: .infinity)
        }
    }

    private func navigate(forward: Bool) {
        guard turn == nil, !pageRanges.isEmpty else { return }
        let next = currentPageIndex + (forward ? 1 : -1)
        guard next >= 0 else { return onPreviousChapter() }
        guard next < pageRanges.count else {
            if onTextOffsetChange == nil { progress.recordTextPosition(currentOffset, reachedEnd: true) }
            return onNextChapter()
        }
        turn = animationStyle.flatMap { style in
            guard style == .slide else { return nil }
            return CommunityMangaTurn(from: currentPageIndex...currentPageIndex, to: next...next,
                               rightToLeft: prefs.direction == .rightToLeft, style: style)
        }
        currentPageIndex = next
        savePagedOffset()
    }

    private func savePagedOffset() {
        guard pageRanges.indices.contains(currentPageIndex) else { return }
        let offset = pageRanges[currentPageIndex].location
        readingAnchor = offset
        if let onTextOffsetChange {
            onTextOffsetChange(offset)
        } else {
            progress.recordTextPosition(offset, reachedEnd: currentPageIndex == pageRanges.count - 1)
        }
    }

    private static func paginate(_ attributed: NSAttributedString, in pageSize: CGSize) -> [NSRange] {
        guard attributed.length > 0 else { return [NSRange(location: 0, length: 0)] }
        let storage = NSTextStorage(attributedString: attributed)
        let layoutManager = NSLayoutManager()
        storage.addLayoutManager(layoutManager)

        var ranges: [NSRange] = []
        var glyphIndex = 0
        let totalGlyphs = layoutManager.numberOfGlyphs
        while glyphIndex < totalGlyphs {
            let container = NSTextContainer(size: pageSize)
            container.lineFragmentPadding = 0
            layoutManager.addTextContainer(container)
            let glyphRange = layoutManager.glyphRange(for: container)
            guard glyphRange.length > 0 else { break }
            let charRange = layoutManager.characterRange(forGlyphRange: glyphRange, actualGlyphRange: nil)
            ranges.append(charRange)
            glyphIndex = NSMaxRange(glyphRange)
        }
        return ranges.isEmpty ? [NSRange(location: 0, length: attributed.length)] : ranges
    }
}

private struct MobileNovelPageSliceView: UIViewRepresentable {
    let attributedText: NSAttributedString
    let paperColor: UIColor

    func makeUIView(context: Context) -> UITextView {
        // Match TextKit 1 pagination so compressed blank paragraph heights and wrapping stay identical.
        let view = UITextView(usingTextLayoutManager: false)
        view.isEditable = false
        view.isSelectable = false
        view.isScrollEnabled = false
        view.backgroundColor = paperColor
        view.textContainerInset = .zero
        view.textContainer.lineFragmentPadding = 0
        view.attributedText = attributedText
        return view
    }

    // Match the pagination width on both faces instead of expanding to the longest line.
    func sizeThatFits(_ proposal: ProposedViewSize, uiView: UITextView, context: Context) -> CGSize? {
        guard let width = proposal.width, let height = proposal.height else { return nil }
        return CGSize(width: width, height: height)
    }

    func updateUIView(_ uiView: UITextView, context: Context) {
        uiView.backgroundColor = paperColor
        if uiView.attributedText != attributedText { uiView.attributedText = attributedText }
    }
}

private struct MobileNovelScrollTextView: UIViewRepresentable {
    let chapterKey: String
    let attributedText: NSAttributedString
    let paperColor: UIColor
    let horizontalPadding: CGFloat
    let initialUTF16Offset: Int
    let onProgress: (Int, Bool) -> Void
    let onToggleTools: () -> Void

    func makeCoordinator() -> Coordinator {
        Coordinator(onProgress: onProgress, onToggleTools: onToggleTools)
    }

    func makeUIView(context: Context) -> UITextView {
        let view = UITextView(usingTextLayoutManager: false)
        view.isEditable = false
        view.isSelectable = true
        view.alwaysBounceVertical = true
        view.backgroundColor = paperColor
        view.textContainer.lineFragmentPadding = 0
        view.textContainerInset = UIEdgeInsets(top: 24, left: horizontalPadding, bottom: 72, right: horizontalPadding)
        view.attributedText = attributedText
        view.delegate = context.coordinator

        let tap = UITapGestureRecognizer(target: context.coordinator, action: #selector(Coordinator.handleTap(_:)))
        tap.cancelsTouchesInView = false
        tap.delegate = context.coordinator
        view.addGestureRecognizer(tap)

        context.coordinator.chapterKey = chapterKey
        context.coordinator.applyInitialOffset(initialUTF16Offset, in: view)
        return view
    }

    func updateUIView(_ view: UITextView, context: Context) {
        context.coordinator.onProgress = onProgress
        context.coordinator.onToggleTools = onToggleTools
        view.backgroundColor = paperColor
        let targetInset = UIEdgeInsets(top: 24, left: horizontalPadding, bottom: 72, right: horizontalPadding)
        if view.textContainerInset != targetInset || view.attributedText != attributedText {
            view.textContainerInset = targetInset
            view.attributedText = attributedText
            context.coordinator.scrollToCharacterOffset(initialUTF16Offset, in: view)
        }
        if context.coordinator.chapterKey != chapterKey {
            context.coordinator.chapterKey = chapterKey
            context.coordinator.hasRestoredOffset = false
            context.coordinator.applyInitialOffset(initialUTF16Offset, in: view)
        }
    }

    @MainActor
    final class Coordinator: NSObject, UITextViewDelegate, UIGestureRecognizerDelegate {
        var onProgress: (Int, Bool) -> Void
        var onToggleTools: () -> Void
        var chapterKey = ""
        var hasRestoredOffset = false

        init(onProgress: @escaping (Int, Bool) -> Void, onToggleTools: @escaping () -> Void) {
            self.onProgress = onProgress
            self.onToggleTools = onToggleTools
        }

        func applyInitialOffset(_ offset: Int, in textView: UITextView) {
            guard !hasRestoredOffset else { return }
            hasRestoredOffset = true
            guard offset > 0 else { return }
            DispatchQueue.main.async { [weak self, weak textView] in
                guard let self, let textView else { return }
                self.scrollToCharacterOffset(offset, in: textView)
            }
        }

        func scrollToCharacterOffset(_ offset: Int, in textView: UITextView) {
            let clamped = min(max(offset, 0), max(0, textView.attributedText.length - 1))
            guard textView.attributedText.length > 0 else { return }
            let range = NSRange(location: clamped, length: 1)
            textView.layoutManager.ensureLayout(for: textView.textContainer)
            let glyphRange = textView.layoutManager.glyphRange(forCharacterRange: range, actualCharacterRange: nil)
            let rect = textView.layoutManager.boundingRect(forGlyphRange: glyphRange, in: textView.textContainer)
            let targetY = max(0, rect.minY + textView.textContainerInset.top - 12)
            let maxY = max(0, textView.contentSize.height - textView.bounds.height)
            textView.setContentOffset(CGPoint(x: 0, y: min(targetY, maxY)), animated: false)
        }

        func currentTopCharacterOffset(in textView: UITextView) -> Int {
            let point = CGPoint(x: textView.textContainerInset.left + 8, y: max(0, textView.contentOffset.y + 12))
            guard let position = textView.closestPosition(to: point) else { return 0 }
            return textView.offset(from: textView.beginningOfDocument, to: position)
        }

        func scrollViewDidEndDragging(_ scrollView: UIScrollView, willDecelerate decelerate: Bool) {
            if !decelerate, let textView = scrollView as? UITextView {
                reportProgress(in: textView)
            }
        }

        func scrollViewDidEndDecelerating(_ scrollView: UIScrollView) {
            if let textView = scrollView as? UITextView {
                reportProgress(in: textView)
            }
        }

        private func reportProgress(in textView: UITextView) {
            let offset = currentTopCharacterOffset(in: textView)
            let maxY = max(0, textView.contentSize.height - textView.bounds.height)
            let reachedEnd = textView.contentSize.height > 0 && textView.contentOffset.y >= maxY - 24
            onProgress(offset, reachedEnd)
        }

        @objc func handleTap(_ recognizer: UITapGestureRecognizer) {
            guard let textView = recognizer.view as? UITextView, textView.selectedRange.length == 0 else { return }
            onToggleTools()
        }

        func gestureRecognizer(_ gestureRecognizer: UIGestureRecognizer, shouldRecognizeSimultaneouslyWith otherGestureRecognizer: UIGestureRecognizer) -> Bool {
            true
        }
    }
}
