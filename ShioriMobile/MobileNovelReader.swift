import AidokuMacRunner
import SwiftUI
import UIKit

struct MobileNovelReader: View {
    private struct ReflowKey: Equatable {
        let chapterKey: String
        let layout: MobileNovelBookLayout
        let typography: MobileNovelPreferences.Typography
    }

    let policy: CommunityReadingPolicy
    let sourceID: String
    let mangaKey: String
    let bookTitle: String
    let chapter: AidokuMacRunner.Chapter
    let rawText: String
    var showsTools: Bool = false
    var initialOffsetOverride: Int? = nil
    var onTextOffsetChange: ((Int) -> Void)? = nil
    let onToggleTools: () -> Void
    var onReadingScrollStart: (() -> Void)? = nil
    let onNextChapter: () -> Void
    let onPreviousChapter: () -> Void

    private var prefs = MobileNovelPreferences()
    @ObservedObject private var bookmarkStore = ShioriBookmarkStore.shared
    @Environment(\.colorScheme) private var colorScheme
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var turn: CommunityMangaTurn?
    @State private var curl: MobilePaperTurn?
    @State private var scrollJumpRevision = 0
    @State private var showsBookmarksSheet = false

    private var resolvedTraitCollection: UITraitCollection {
        UITraitCollection(userInterfaceStyle: colorScheme == .dark ? .dark : .light)
    }

    private var resolvedPaperColor: UIColor {
        prefs.theme.paperColor.resolvedColor(with: resolvedTraitCollection)
    }

    private var resolvedInkColor: UIColor {
        prefs.theme.inkColor.resolvedColor(with: resolvedTraitCollection)
    }

    private var animationStyle: CommunityMangaTurn.Style? {
        prefs.turnAnimationStyle.effective(enabled: prefs.turnAnimationEnabled, isPaged: prefs.layout == .paged, reduceMotion: reduceMotion)
    }

    @State private var readingAnchor: Int?
    private var currentOffset: Int {
        let saved = readingAnchor ?? initialOffsetOverride ?? progress.savedTextOffset
        return min(max(0, saved), max(0, rawText.utf16.count - 1))
    }
    @State private var spreads: [CommunityNovelSpread] = []
    @State private var totalPages: Int = 0
    @State private var currentSpreadIndex: Int = 0
    @State private var activeLayout: MobileNovelBookLayout?
    @State private var hasOpened = false

    private var progress: CommunityChapterProgress {
        CommunityChapterProgress(sourceID: sourceID, mangaKey: mangaKey, chapterKey: chapter.key)
    }

    var body: some View {
        let attributed = makeAttributedText()
        let paperUI = resolvedPaperColor

        ZStack {
            Color(uiColor: paperUI)
                .ignoresSafeArea()

            if prefs.layout == .scroll {
                GeometryReader { proxy in
                    let layout = MobileNovelBookLayout(
                        viewport: proxy.size, preferred: .single, padding: prefs.typography.horizontalPadding,
                        fontSize: prefs.typography.fontSize, isPad: ShioriTheme.isPad
                    )
                    MobileNovelScrollTextView(
                        chapterKey: chapter.key,
                        jumpRevision: scrollJumpRevision,
                        attributedText: attributed,
                        paperColor: paperUI,
                        horizontalPadding: ShioriTheme.isPad ? layout.outerHorizontalPadding : prefs.typography.horizontalPadding,
                        initialUTF16Offset: currentOffset,
                        onProgress: { offset, reachedEnd in
                            readingAnchor = offset
                            guard policy.recordsActivity else { return }
                            if let onTextOffsetChange {
                                onTextOffsetChange(offset)
                            } else {
                                recordNovelPosition(offset, reachedEnd: reachedEnd)
                            }
                        },
                        onToggleTools: onToggleTools,
                        onReadingScrollStart: onReadingScrollStart
                    )
                }
                .ignoresSafeArea(edges: .bottom)
            } else {
                GeometryReader { proxy in
                    let bookLayout = MobileNovelBookLayout(
                        viewport: proxy.size,
                        preferred: prefs.columns,
                        padding: prefs.typography.horizontalPadding,
                        fontSize: prefs.typography.fontSize, isPad: ShioriTheme.isPad
                    )
                    let rtl = prefs.direction == .rightToLeft
                    let paper = Color(uiColor: paperUI)
                    let canPreview = !spreads.isEmpty && turn == nil
                    let canCurl = animationStyle == .pageFlip && canPreview
                    let reflowKey = ReflowKey(
                        chapterKey: chapter.key,
                        layout: bookLayout,
                        typography: prefs.typography
                    )

                    leaf(currentSpreadIndex, in: attributed, layout: bookLayout, rtl: rtl)
                        .modifier(MobilePageTransition(turn: $turn, ready: true, paper: paper) { old in
                            leaf(old.lowerBound, in: attributed, layout: bookLayout, rtl: rtl)
                        })
                        .contentShape(Rectangle())
                        .onTapGesture { location in
                            guard curl == nil, proxy.size.width > 0 else { return }
                            let x = location.x / proxy.size.width
                            guard x < 0.28 || x > 0.72 else { return onToggleTools() }
                            let forward = (x > 0.72) != rtl
                            if canCurl, let next = target(forward) {
                                curl = MobilePaperTurn(from: currentSpreadIndex, to: next,
                                                       grip: location.y / max(1, proxy.size.height))
                            } else {
                                navigate(forward: forward)
                            }
                        }
                        .modifier(MobilePaperInteraction(
                            turn: $curl, enabled: canCurl, canPreview: canPreview, index: currentSpreadIndex,
                            rtl: rtl, size: proxy.size, insets: proxy.safeAreaInsets,
                            paper: paper, ready: true, target: target, navigate: navigate
                        ) { leaf($0, in: attributed, layout: bookLayout, rtl: rtl) })
                        .onChange(of: chapter.key) { _, _ in
                            let nextAnchor = min(
                                max(0, initialOffsetOverride ?? progress.savedTextOffset),
                                max(0, rawText.utf16.count - 1)
                            )
                            readingAnchor = nextAnchor
                            repaginate(attributed: attributed, layout: bookLayout, anchorOffset: nextAnchor)
                        }
                        .onChange(of: reflowKey, initial: true) { _, key in
                            repaginate(attributed: attributed, layout: key.layout, anchorOffset: currentOffset)
                        }
                }
                .ignoresSafeArea(.container, edges: ShioriTheme.isPad ? .vertical : [])
            }

            if showsTools, policy.recordsActivity {
                VStack {
                    Spacer()
                    HStack {
                        Spacer()
                        mobileNovelBookmarkCapsule(attributed: attributed)
                    }
                    .padding(.horizontal, 18)
                    .padding(.bottom, 92)
                }
            }
        }
        .sheet(isPresented: $showsBookmarksSheet) {
            mobileNovelBookmarksSheet(attributed: attributed)
                .presentationDetents([.medium, .large])
        }
        .onChange(of: animationStyle) { turn = nil; curl = nil }
        .onChange(of: prefs.direction) { turn = nil; curl = nil }
        .onChange(of: prefs.layout) { turn = nil; curl = nil }
        .onChange(of: prefs.columns) { turn = nil; curl = nil }
        .onAppear {
            guard !hasOpened else { return }
            hasOpened = true
            let anchor = currentOffset
            readingAnchor = anchor
            if policy.recordsActivity && onTextOffsetChange == nil && !rawText.isEmpty {
                progress.recordTextPosition(anchor, reachedEnd: false)
            }
        }
    }

    private var chapterBookmarks: [ShioriBookmarkItem] {
        bookmarkStore.bookmarks(sourceID: sourceID, bookKey: mangaKey, chapterKey: chapter.key)
    }

    private var activeNearbyBookmark: ShioriBookmarkItem? {
        bookmarkStore.hasNovelBookmark(sourceID: sourceID, bookKey: mangaKey, chapterKey: chapter.key, nearOffset: currentOffset)
    }

    @ViewBuilder
    private func mobileNovelBookmarkCapsule(attributed: NSAttributedString) -> some View {
        let activeBM = activeNearbyBookmark
        let total = chapterBookmarks.count
        let pct = rawText.utf16.count > 0 ? min(100, Int(Double(currentOffset) * 100.0 / Double(max(1, rawText.utf16.count)))) : 0
        GlassEffectContainer(spacing: 8) {
            HStack(spacing: 8) {
                if activeBM != nil {
                    Button {
                        MobileHaptics.light()
                        if let activeBM {
                            bookmarkStore.remove(id: activeBM.id)
                        }
                    } label: {
                        Label("已加书签", systemImage: "bookmark.fill")
                            .font(.footnote.weight(.semibold))
                    }
                    .buttonStyle(.glassProminent)
                } else {
                    Button {
                        MobileHaptics.light()
                        let excerpt = ShioriBookmarkStore.makeNovelExcerpt(in: rawText, utf16Offset: currentOffset)
                        _ = bookmarkStore.add(
                            sourceID: sourceID,
                            bookKey: mangaKey,
                            chapterKey: chapter.key,
                            format: .epub,
                            textOffset: currentOffset,
                            label: "进度 \(pct)%",
                            excerpt: excerpt,
                            isPrivate: !policy.recordsActivity
                        )
                    } label: {
                        Label("书签", systemImage: "bookmark")
                            .font(.footnote.weight(.semibold))
                    }
                    .buttonStyle(.glass)
                }

                if total > 0 {
                    Button {
                        MobileHaptics.selection()
                        showsBookmarksSheet = true
                    } label: {
                        Label("\(total)", systemImage: "list.bullet")
                            .font(.footnote.weight(.semibold))
                    }
                    .buttonStyle(.glass)
                }
            }
        }
    }

    private func mobileNovelBookmarksSheet(attributed: NSAttributedString) -> some View {
        NavigationStack {
            List {
                if chapterBookmarks.isEmpty {
                    ContentUnavailableView("本章暂无书签", systemImage: "bookmark")
                } else {
                    ForEach(chapterBookmarks) { bm in
                        Button {
                            jumpToMobileOffset(bm.textOffset, attributed: attributed)
                            showsBookmarksSheet = false
                        } label: {
                            VStack(alignment: .leading, spacing: 4) {
                                Text(bm.label.isEmpty ? bm.displayLocator : "\(bm.label) · \(bm.displayLocator)")
                                    .font(.subheadline.weight(.semibold))
                                    .foregroundStyle(.primary)
                                if !bm.excerpt.isEmpty {
                                    Text(bm.excerpt)
                                        .font(.caption)
                                        .foregroundStyle(.secondary)
                                        .lineLimit(2)
                                }
                            }
                        }
                        .swipeActions(edge: .trailing) {
                            Button("删除", role: .destructive) {
                                bookmarkStore.remove(id: bm.id)
                            }
                        }
                    }
                }
            }
            .navigationTitle("本章书签")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .confirmationAction) {
                    Button("完成") { showsBookmarksSheet = false }
                        .buttonStyle(.glass)
                }
            }
        }
    }

    private func jumpToMobileOffset(_ target: Int, attributed: NSAttributedString) {
        let clamped = min(max(0, target), max(0, rawText.utf16.count - 1))
        readingAnchor = clamped
        scrollJumpRevision &+= 1
        if let activeLayout {
            repaginate(attributed: attributed, layout: activeLayout, anchorOffset: clamped)
        }
        if policy.recordsActivity {
            if let onTextOffsetChange {
                onTextOffsetChange(clamped)
            } else {
                recordNovelPosition(clamped, reachedEnd: false)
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
        if ShioriTheme.isPad { paragraph.alignment = .justified }

        let styled = NSMutableAttributedString(string: rawText, attributes: [
            .font: typography.font,
            .foregroundColor: resolvedInkColor,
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
            unindented.alignment = paragraph.alignment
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

    private func repaginate(attributed: NSAttributedString, layout: MobileNovelBookLayout, anchorOffset: Int) {
        guard layout.columnSize.width > 40, layout.columnSize.height > 40 else { return }
        turn = nil
        curl = nil
        let pages = Self.paginate(attributed, in: layout.columnSize)
        totalPages = pages.count
        let grouped = CommunityNovelSpread.group(pages, columns: layout.columns)
        spreads = grouped
        activeLayout = layout
        guard !grouped.isEmpty else {
            currentSpreadIndex = 0
            return
        }
        if let match = CommunityNovelSpread.index(containing: anchorOffset, in: grouped) {
            currentSpreadIndex = match
        } else {
            currentSpreadIndex = min(currentSpreadIndex, grouped.count - 1)
        }
        // Reflow only changes the visible spread. Never round the saved UTF-16 anchor down to its start.
    }

    private func target(_ forward: Bool) -> Int? {
        let next = currentSpreadIndex + (forward ? 1 : -1)
        return spreads.indices.contains(next) ? next : nil
    }

    @ViewBuilder
    private func leaf(
        _ index: Int,
        in attributed: NSAttributedString,
        layout: MobileNovelBookLayout,
        rtl: Bool
    ) -> some View {
        if activeLayout == layout,
           spreads.indices.contains(index),
           spreads[index].pages.count <= layout.columns {
            let spread = spreads[index]
            VStack(spacing: 0) {
                if layout.usesBookMargins {
                    bookSpread(spread, in: attributed, layout: layout, rtl: rtl)
                } else if layout.columns == 2 {
                    doubleColumnPages(spread, in: attributed, layout: layout, rtl: rtl)
                        .padding(.top, MobileNovelBookLayout.topMargin)
                        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .top)

                    doubleColumnFooter(spread, layout: layout, rtl: rtl)
                        .frame(height: MobileNovelBookLayout.footerHeight)
                } else {
                    columnSlice(spread, logicalSlot: 0, in: attributed, size: layout.columnSize)
                        .padding(.top, MobileNovelBookLayout.topMargin)
                        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .top)

                    singleColumnFooter(spread, layout: layout)
                        .frame(height: MobileNovelBookLayout.footerHeight)
                }
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)
        } else {
            ProgressView()
                .frame(maxWidth: .infinity, maxHeight: .infinity)
        }
    }

    private func bookSpread(_ spread: CommunityNovelSpread, in attributed: NSAttributedString,
                            layout: MobileNovelBookLayout, rtl: Bool) -> some View {
        let ink = Color(uiColor: resolvedInkColor).opacity(0.56)
        return HStack(alignment: .top, spacing: layout.gap) {
            ForEach(0..<layout.columns, id: \.self) { physical in
                let slot = layout.physicalSlot(for: physical, rightToLeft: rtl)
                if spread.pages.indices.contains(slot) {
                    VStack(spacing: 0) {
                        Text(layout.columns == 2 && slot == 0 ? bookTitle : chapter.communityDisplayTitle)
                            .font(.footnote.weight(.medium))
                            .dynamicTypeSize(...DynamicTypeSize.xLarge)
                            .lineLimit(1)
                            .truncationMode(.tail)
                            .foregroundStyle(ink)
                            .frame(width: layout.columnSize.width, height: layout.header)
                        columnSlice(spread, logicalSlot: slot, in: attributed, size: layout.columnSize)
                        Text(verbatim: String(spread.firstPage + slot + 1))
                            .font(.footnote.weight(.medium).monospacedDigit())
                            .dynamicTypeSize(...DynamicTypeSize.xLarge)
                            .foregroundStyle(ink)
                            .frame(width: layout.columnSize.width, height: layout.footer)
                    }
                    .accessibilitySortPriority(Double(layout.columns - slot))
                } else {
                    Color.clear.frame(width: layout.columnSize.width).accessibilityHidden(true)
                }
            }
        }
        .environment(\.layoutDirection, .leftToRight)
        .frame(width: layout.textSpreadWidth, alignment: .top)
    }

    private func doubleColumnPages(
        _ spread: CommunityNovelSpread,
        in attributed: NSAttributedString,
        layout: MobileNovelBookLayout,
        rtl: Bool
    ) -> some View {
        let leftLogical = rtl ? 1 : 0
        let rightLogical = rtl ? 0 : 1
        let ink = Color(uiColor: resolvedInkColor)

        return HStack(alignment: .top, spacing: 0) {
            columnSlice(spread, logicalSlot: leftLogical, in: attributed, size: layout.columnSize)

            ZStack {
                LinearGradient(
                    colors: [.clear, ink.opacity(0.035), .clear],
                    startPoint: .leading,
                    endPoint: .trailing
                )
                .frame(width: min(20, layout.gap * 0.45))

                Rectangle()
                    .fill(ink.opacity(0.08))
                    .frame(width: 0.5)
            }
            .frame(width: layout.gap, height: layout.columnSize.height)
            .allowsHitTesting(false)
            .accessibilityHidden(true)

            columnSlice(spread, logicalSlot: rightLogical, in: attributed, size: layout.columnSize)
        }
        .environment(\.layoutDirection, .leftToRight)
        .frame(width: layout.textSpreadWidth, height: layout.columnSize.height, alignment: .top)
    }

    @ViewBuilder
    private func columnSlice(
        _ spread: CommunityNovelSpread,
        logicalSlot: Int,
        in attributed: NSAttributedString,
        size: CGSize
    ) -> some View {
        if spread.pages.indices.contains(logicalSlot) {
            MobileNovelPageSliceView(
                attributedText: CommunityNovelPageSlice.slice(attributed, range: spread.pages[logicalSlot]),
                paperColor: resolvedPaperColor
            )
            .frame(width: size.width, height: size.height, alignment: .topLeading)
        } else {
            Color.clear
                .frame(width: size.width, height: size.height)
                .accessibilityHidden(true)
        }
    }

    private func singleColumnFooter(_ spread: CommunityNovelSpread, layout: MobileNovelBookLayout) -> some View {
        HStack {
            Text(chapter.communityDisplayTitle)
                .lineLimit(1)
            Spacer()
            if totalPages > 0 {
                Text("\(spread.firstPage + 1) / \(totalPages)")
                    .monospacedDigit()
            }
        }
        .font(.caption2)
        .foregroundStyle(Color(uiColor: resolvedInkColor).opacity(0.6))
        .frame(width: layout.columnSize.width)
        .padding(.bottom, 10)
    }

    private func doubleColumnFooter(
        _ spread: CommunityNovelSpread,
        layout: MobileNovelBookLayout,
        rtl: Bool
    ) -> some View {
        let firstNumber = spread.firstPage + 1
        let hasSecond = spread.pages.count > 1
        let secondNumber = spread.firstPage + 2

        return HStack(spacing: 0) {
            if rtl {
                HStack {
                    if hasSecond && totalPages > 0 {
                        Text("\(secondNumber) / \(totalPages)")
                            .monospacedDigit()
                    }
                    Spacer()
                }
                .frame(width: layout.columnSize.width)

                Spacer()
                    .frame(width: layout.gap)

                HStack {
                    Text(chapter.communityDisplayTitle)
                        .lineLimit(1)
                    Spacer()
                    if totalPages > 0 {
                        Text(hasSecond ? "\(firstNumber)" : "\(firstNumber) / \(totalPages)")
                            .monospacedDigit()
                    }
                }
                .frame(width: layout.columnSize.width)
            } else {
                HStack {
                    Text(chapter.communityDisplayTitle)
                        .lineLimit(1)
                    Spacer()
                    if totalPages > 0 {
                        Text(hasSecond ? "\(firstNumber)" : "\(firstNumber) / \(totalPages)")
                            .monospacedDigit()
                    }
                }
                .frame(width: layout.columnSize.width)

                Spacer()
                    .frame(width: layout.gap)

                HStack {
                    Spacer()
                    if hasSecond && totalPages > 0 {
                        Text("\(secondNumber) / \(totalPages)")
                            .monospacedDigit()
                    }
                }
                .frame(width: layout.columnSize.width)
            }
        }
        .environment(\.layoutDirection, .leftToRight)
        .font(.caption2)
        .foregroundStyle(Color(uiColor: resolvedInkColor).opacity(0.6))
        .frame(width: layout.textSpreadWidth)
        .padding(.bottom, 10)
    }

    private func navigate(forward: Bool, afterCurl: Bool = false) {
        guard turn == nil, !spreads.isEmpty else { return }
        let next = currentSpreadIndex + (forward ? 1 : -1)
        guard next >= 0 else { return onPreviousChapter() }
        guard next < spreads.count else {
            if policy.recordsActivity && onTextOffsetChange == nil { recordNovelPosition(currentOffset, reachedEnd: true) }
            return onNextChapter()
        }
        turn = animationStyle.flatMap { style in
            guard !afterCurl, style == .slide else { return nil }
            return CommunityMangaTurn(from: currentSpreadIndex...currentSpreadIndex, to: next...next,
                                      rightToLeft: prefs.direction == .rightToLeft, style: style)
        }
        currentSpreadIndex = next
        savePagedOffset()
    }

    private func recordNovelPosition(_ offset: Int, reachedEnd: Bool) {
        progress.recordTextPosition(offset, reachedEnd: reachedEnd)
        if reachedEnd {
            BangumiTracker.shared.finished(sourceID: sourceID, mangaKey: mangaKey, chapter: chapter, policy: policy)
            AniListTracker.shared.finished(sourceID: sourceID, mangaKey: mangaKey, chapter: chapter, policy: policy)
        }
    }

    private func savePagedOffset() {
        guard spreads.indices.contains(currentSpreadIndex) else { return }
        let offset = spreads[currentSpreadIndex].range.location
        readingAnchor = offset
        guard policy.recordsActivity else { return }
        if let onTextOffsetChange {
            onTextOffsetChange(offset)
        } else {
            recordNovelPosition(offset, reachedEnd: currentSpreadIndex == spreads.count - 1)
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
    let jumpRevision: Int
    let attributedText: NSAttributedString
    let paperColor: UIColor
    let horizontalPadding: CGFloat
    let initialUTF16Offset: Int
    let onProgress: (Int, Bool) -> Void
    let onToggleTools: () -> Void
    var onReadingScrollStart: (() -> Void)? = nil

    func makeCoordinator() -> Coordinator {
        Coordinator(onProgress: onProgress, onToggleTools: onToggleTools, onReadingScrollStart: onReadingScrollStart)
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
        context.coordinator.onReadingScrollStart = onReadingScrollStart
        view.backgroundColor = paperColor
        let targetInset = UIEdgeInsets(top: 24, left: horizontalPadding, bottom: 72, right: horizontalPadding)
        if view.textContainerInset != targetInset || view.attributedText != attributedText {
            view.textContainerInset = targetInset
            view.attributedText = attributedText
            context.coordinator.scrollToCharacterOffset(initialUTF16Offset, in: view)
        }
        if context.coordinator.chapterKey != chapterKey {
            context.coordinator.chapterKey = chapterKey
            context.coordinator.jumpRevision = jumpRevision
            context.coordinator.hasRestoredOffset = false
            context.coordinator.applyInitialOffset(initialUTF16Offset, in: view)
        } else if context.coordinator.jumpRevision != jumpRevision {
            context.coordinator.jumpRevision = jumpRevision
            context.coordinator.scrollToCharacterOffset(initialUTF16Offset, in: view)
        }
    }

    @MainActor
    final class Coordinator: NSObject, UITextViewDelegate, UIGestureRecognizerDelegate {
        var onProgress: (Int, Bool) -> Void
        var onToggleTools: () -> Void
        var onReadingScrollStart: (() -> Void)?
        var chapterKey = ""
        var jumpRevision = 0
        var hasRestoredOffset = false

        init(
            onProgress: @escaping (Int, Bool) -> Void,
            onToggleTools: @escaping () -> Void,
            onReadingScrollStart: (() -> Void)? = nil
        ) {
            self.onProgress = onProgress
            self.onToggleTools = onToggleTools
            self.onReadingScrollStart = onReadingScrollStart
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

        func scrollViewWillBeginDragging(_ scrollView: UIScrollView) {
            onReadingScrollStart?()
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
