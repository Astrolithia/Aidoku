import AppKit
import SwiftUI

struct CommunityNovelReaderView: View {
    private struct Appearance: Hashable {
        let typography: CommunityNovelPreferences.Typography
        let theme: CommunityNovelPreferences.Theme
    }

    private struct PreparedNovel {
        let text: NSAttributedString
        let appearance: Appearance
    }

    let text: String
    var sourceID: String = LocalComicDocument.sourceID
    var bookKey: String = ""
    var chapterKey: String = ""
    var isPrivate: Bool = false
    let showsTools: Bool
    let onContentClick: () -> Void
    let onRead: (Int, Bool) -> Void
    let onAdvanceChapter: () -> Void

    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @ObservedObject private var bookmarkStore = ShioriBookmarkStore.shared
    @State private var offset: Int
    @State private var scrollJumpRevision = 0
    @State private var showsBookmarksPopover = false
    @State private var prepared: PreparedNovel?
    private var preferences = CommunityNovelPreferences()

    init(
        text: String,
        sourceID: String = LocalComicDocument.sourceID,
        bookKey: String = "",
        chapterKey: String = "",
        isPrivate: Bool = false,
        startingOffset: Int,
        showsTools: Bool,
        onContentClick: @escaping () -> Void,
        onRead: @escaping (Int, Bool) -> Void,
        onAdvanceChapter: @escaping () -> Void
    ) {
        self.text = text
        self.sourceID = sourceID
        self.bookKey = bookKey
        self.chapterKey = chapterKey
        self.isPrivate = isPrivate
        self.showsTools = showsTools
        self.onContentClick = onContentClick
        self.onRead = onRead
        self.onAdvanceChapter = onAdvanceChapter
        _offset = State(initialValue: min(max(0, startingOffset), max(0, text.utf16.count - 1)))
    }

    private var chapterBookmarks: [ShioriBookmarkItem] {
        guard !bookKey.isEmpty else { return [] }
        return bookmarkStore.bookmarks(sourceID: sourceID, bookKey: bookKey, chapterKey: chapterKey)
    }

    private var currentNearbyBookmark: ShioriBookmarkItem? {
        guard !bookKey.isEmpty else { return nil }
        return bookmarkStore.hasNovelBookmark(sourceID: sourceID, bookKey: bookKey, chapterKey: chapterKey, nearOffset: offset)
    }

    var body: some View {
        VStack(spacing: 8) {
            if let prepared {
                if preferences.layout == .paged {
                    CommunityNovelPagedView(
                        text: prepared.text,
                        typography: prepared.appearance.typography,
                        columns: preferences.columns,
                        theme: prepared.appearance.theme,
                        direction: preferences.direction,
                        animates: preferences.animation == .pageCurl && !reduceMotion,
                        offset: $offset,
                        showsTools: showsTools,
                        onContentClick: onContentClick,
                        onRead: onRead,
                        onAdvanceChapter: onAdvanceChapter
                    )
                } else {
                    GeometryReader { geometry in
                        CommunityNovelScrollView(
                            text: prepared.text,
                            horizontalPadding: prepared.appearance.typography.horizontalPadding,
                            startingOffset: offset,
                            onContentClick: onContentClick,
                            onRead: reportScroll,
                            onAdvanceChapter: onAdvanceChapter
                        )
                        .id("\(prepared.appearance.hashValue)-\(scrollJumpRevision)")
                        .frame(width: min(geometry.size.width, 752))
                        .frame(maxWidth: .infinity, maxHeight: .infinity)
                    }
                }
            } else {
                ProgressView().frame(maxWidth: .infinity, maxHeight: .infinity)
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .background {
            Color(nsColor: preferences.theme.paperColor)
                .contentShape(Rectangle())
                .onTapGesture(perform: onContentClick)
        }
        .overlay(alignment: .bottomTrailing) {
            if showsTools, !isPrivate, !bookKey.isEmpty {
                novelBookmarkBar
                    .padding(.trailing, 24)
                    .padding(.bottom, 20)
            }
        }
        .onChange(of: Appearance(typography: preferences.typography, theme: preferences.theme), initial: true) { _, appearance in
            prepared = PreparedNovel(
                text: CommunityNovelTextLayout.styledText(text, typography: appearance.typography, theme: appearance.theme),
                appearance: appearance
            )
        }
    }

    private var novelBookmarkBar: some View {
        let activeBM = currentNearbyBookmark
        let total = chapterBookmarks.count
        let pct = text.utf16.count > 0 ? min(100, Int(Double(offset) * 100.0 / Double(max(1, text.utf16.count)))) : 0
        return GlassEffectContainer(spacing: 8) {
            HStack(spacing: 8) {
                Text("\(pct)%")
                    .monospacedDigit()
                    .shioriMacGlassPill(.regular)

                Button {
                    if let activeBM {
                        bookmarkStore.remove(id: activeBM.id)
                    } else {
                        let excerpt = ShioriBookmarkStore.makeNovelExcerpt(in: text, utf16Offset: offset)
                        _ = bookmarkStore.add(
                            sourceID: sourceID,
                            bookKey: bookKey,
                            chapterKey: chapterKey,
                            format: .epub,
                            textOffset: offset,
                            label: "进度 \(pct)%",
                            excerpt: excerpt,
                            isPrivate: isPrivate
                        )
                    }
                } label: {
                    Label(activeBM != nil ? "已加书签" : "加书签", systemImage: activeBM != nil ? "bookmark.fill" : "bookmark")
                        .shioriMacGlassPill(activeBM != nil ? .prominent : .regular)
                }
                .buttonStyle(.plain)

                if total > 0 {
                    Button {
                        showsBookmarksPopover.toggle()
                    } label: {
                        Label("书签 \(total)", systemImage: "list.bullet")
                            .shioriMacGlassPill(.regular)
                    }
                    .buttonStyle(.plain)
                    .popover(isPresented: $showsBookmarksPopover, arrowEdge: .top) {
                        novelBookmarksPopoverContent
                    }
                }
            }
        }
    }

    private var novelBookmarksPopoverContent: some View {
        VStack(alignment: .leading, spacing: 10) {
            Text("本章书签（\(chapterBookmarks.count)）")
                .font(.callout.weight(.semibold))
            ScrollView {
                VStack(alignment: .leading, spacing: 8) {
                    ForEach(chapterBookmarks) { bm in
                        HStack(alignment: .top, spacing: 10) {
                            Button {
                                jumpToNovelOffset(bm.textOffset)
                                showsBookmarksPopover = false
                            } label: {
                                VStack(alignment: .leading, spacing: 3) {
                                    Text(bm.label.isEmpty ? bm.displayLocator : "\(bm.label) · \(bm.displayLocator)")
                                        .font(.callout.weight(.medium))
                                    if !bm.excerpt.isEmpty {
                                        Text(bm.excerpt)
                                            .font(.callout)
                                            .foregroundStyle(.secondary)
                                            .lineLimit(2)
                                    }
                                }
                                .frame(maxWidth: .infinity, alignment: .leading)
                                .contentShape(Rectangle())
                            }
                            .buttonStyle(.plain)

                            Button(role: .destructive) {
                                bookmarkStore.remove(id: bm.id)
                            } label: {
                                Image(systemName: "trash")
                            }
                            .buttonStyle(.glass)
                        }
                        Divider()
                    }
                }
            }
            .frame(maxHeight: 260)
        }
        .padding(14)
        .frame(width: 340)
    }

    private func jumpToNovelOffset(_ target: Int) {
        let clamped = min(max(0, target), max(0, text.utf16.count - 1))
        offset = clamped
        scrollJumpRevision &+= 1
        onRead(clamped, false)
    }

    private func reportScroll(_ location: Int, _ reachedEnd: Bool) {
        guard preferences.layout == .scroll else { return }
        offset = location
        onRead(location, reachedEnd)
    }
}

private struct CommunityNovelPagedView: View {
    private struct Layout: Equatable {
        let book: CommunityNovelBookLayout
        let typography: CommunityNovelPreferences.Typography
    }

    let text: NSAttributedString
    let typography: CommunityNovelPreferences.Typography
    let columns: CommunityNovelBookLayout.Columns
    let theme: CommunityNovelPreferences.Theme
    let direction: CommunityNovelPreferences.Direction
    let animates: Bool
    @Binding var offset: Int
    let showsTools: Bool
    let onContentClick: () -> Void
    let onRead: (Int, Bool) -> Void
    let onAdvanceChapter: () -> Void

    @State private var spreads: [CommunityNovelSpread] = []
    @State private var pageCount = 0
    @State private var didReportOpening = false
    @State private var pageTurn: CommunityNovelPageTurn?
    @State private var edgeDrag: CommunityNovelEdgeDrag?
    @GestureState private var isDraggingEdge = false
    @State private var arrowActivationBlockedUntil: ContinuousClock.Instant?
    @State private var focusRequest = 0

    var body: some View {
        GeometryReader { geometry in
            let book = CommunityNovelBookLayout(viewport: geometry.size, preferred: columns,
                                                padding: typography.horizontalPadding, fontSize: typography.fontSize)
            paginatedBody(book: book, viewport: geometry.size)
                .onChange(of: Layout(book: book, typography: typography), initial: true) { _, layout in
                    cancelTurns()
                    let pages = CommunityNovelTextLayout.pageRanges(in: text, size: layout.book.columnSize)
                    pageCount = pages.count
                    spreads = CommunityNovelSpread.group(pages, columns: layout.book.columns)
                    // Layout changes never move the saved UTF-16 character offset.
                    if !didReportOpening, !spreads.isEmpty {
                        didReportOpening = true
                        reportPage()
                    }
                }
        }
        .onChange(of: animates) { _, _ in cancelTurns() }
        .onChange(of: direction) { _, _ in cancelTurns() }
        .onChange(of: theme) { _, _ in cancelTurns() }
        .onChange(of: isDraggingEdge) { _, isDragging in
            if !isDragging, let drag = edgeDrag {
                Task {
                    await Task.yield()
                    if !isDraggingEdge, edgeDrag?.id == drag.id { returnDrag(drag.id) }
                }
            }
        }
    }

    private var spreadIndex: Int? { CommunityNovelSpread.index(containing: offset, in: spreads) }
    private var rightToLeft: Bool { direction == .rightToLeft }

    @ViewBuilder
    private func paginatedBody(book: CommunityNovelBookLayout, viewport: CGSize) -> some View {
        // During reflow the view may render once with the previous spread before onChange runs.
        if let index = spreadIndex, spreads[index].pages.count <= book.columns {
            CommunityNovelPageSurface(
                text: text, spread: spreads[index], book: book, typography: typography, theme: theme,
                rightToLeft: rightToLeft, pageCount: pageCount, showsTotals: showsTools,
                animates: animates, turn: pageTurn, edgeDrag: edgeDrag,
                onDragFinished: { id in
                    if edgeDrag?.id == id { edgeDrag = nil }
                },
                onContentClick: {
                    focusRequest &+= 1
                    onContentClick()
                }
            )
            // Everything inside the reader viewport is paper. Text and page numbers are laid out inside it.
            .frame(width: viewport.width, height: viewport.height)
            .overlay { edgeControls(index: index, book: book, viewport: viewport) }
            .background(alignment: .topLeading) {
                CommunityReaderKeyInput(focusRequest: focusRequest, onKeyDown: handleKey)
                    .frame(width: 1, height: 1)
                    .accessibilityHidden(true)
            }
        } else {
            ProgressView("正在分页…").frame(maxWidth: .infinity, maxHeight: .infinity)
        }
    }

    private func pageButton(index: Int, by delta: Int, symbol: String) -> some View {
        let available = spreads.indices.contains(index + delta)
        let title = delta > 0 ? "下一页" : "上一页"
        return Button {
            guard spreadIndex == index, !isDraggingEdge, edgeDrag == nil,
                  arrowActivationBlockedUntil.map({ $0 <= .now }) ?? true else { return }
            turn(by: delta)
        } label: {
            Group {
                if showsTools && available {
                    Label(title, systemImage: symbol)
                        .labelStyle(.iconOnly)
                        .shioriMacGlassCircle(size: ShioriMacGlass.controlHeight)
                } else {
                    Label(title, systemImage: symbol)
                        .labelStyle(.iconOnly)
                        .font(.body.weight(.medium))
                        .foregroundStyle(Color(nsColor: theme.inkColor).opacity(available ? 0.52 : 0.16))
                        .frame(width: 32, height: 42)
                        .contentShape(Rectangle())
                }
            }
        }
        .buttonStyle(.plain)
        .disabled(!available)
        .help(title)
    }

    private func handleKey(_ event: NSEvent) -> Bool {
        guard let motion = CommunityReaderKeyboard.motion(for: event) else { return false }
        if event.isARepeat { return true }
        switch motion {
        case .left: turn(by: direction.leftOffset)
        case .right: turn(by: -direction.leftOffset)
        case .up, .screenUp: turn(by: -1)
        case .down: turn(by: 1)
        case .screenDown:
            if let spreadIndex, spreadIndex == spreads.count - 1 {
                onAdvanceChapter()
            } else {
                turn(by: 1)
            }
        }
        return true
    }

    private func edgeControls(index: Int, book: CommunityNovelBookLayout, viewport: CGSize) -> some View {
        let margin = book.edgeRailWidth(in: viewport.width)
        return HStack(spacing: 0) {
            edgeRail(.left, index: index, width: margin, viewport: viewport, commitWidth: book.dragCommitWidth)
            Spacer(minLength: 0)
            edgeRail(.right, index: index, width: margin, viewport: viewport, commitWidth: book.dragCommitWidth)
        }
        .environment(\.layoutDirection, .leftToRight)
    }

    private func edgeRail(
        _ side: CommunityMangaTurnInput.Side, index: Int, width: CGFloat, viewport: CGSize, commitWidth: CGFloat
    ) -> some View {
        let left = side == .left
        return ZStack(alignment: left ? .leading : .trailing) {
            Color.clear.accessibilityHidden(true)
            pageButton(index: index, by: side.pageOffset(rightToLeft: rightToLeft), symbol: left ? "chevron.left" : "chevron.right")
                .padding(.horizontal, 10)
        }
        .frame(width: width, height: viewport.height)
        .contentShape(Rectangle())
        .simultaneousGesture(DragGesture(minimumDistance: 10)
            .updating($isDraggingEdge) { _, state, _ in state = true }
            .onChanged { value in updateDrag(value, side: side, size: viewport) }
            .onEnded { value in endDrag(value, side: side, width: commitWidth) })
    }

    private func updateDrag(_ value: DragGesture.Value, side: CommunityMangaTurnInput.Side, size: CGSize) {
        let translation = value.translation
        if edgeDrag == nil {
            guard let spreadIndex, let turn = CommunityNovelPageTurn.fromEdge(
                side, horizontal: translation.width, vertical: translation.height,
                pageIndex: spreadIndex, ranges: spreads.map(\.range), rightToLeft: rightToLeft
            ) else { return }
            let target = spreads[spreadIndex + side.pageOffset(rightToLeft: rightToLeft)]
            pageTurn = nil
            edgeDrag = CommunityNovelEdgeDrag(side: side, turn: turn, target: target)
        }
        guard var drag = edgeDrag, drag.side == side, !drag.returning else { return }
        drag.progress = CommunityMangaTurnInput.dragProgress(horizontal: translation.width, width: size.width, from: side)
        drag.grip = .init(startY: value.startLocation.y, translationY: translation.height, in: CGRect(origin: .zero, size: size))
        edgeDrag = drag
    }

    private func endDrag(_ value: DragGesture.Value, side: CommunityMangaTurnInput.Side, width: CGFloat) {
        // A release over the arrow can also arrive as a button activation; never turn twice.
        arrowActivationBlockedUntil = ContinuousClock.Instant.now.advanced(by: .milliseconds(120))
        guard let drag = edgeDrag, drag.side == side, !drag.returning else { return }
        if CommunityMangaTurnInput.commitsDrag(horizontal: value.translation.width, predicted: value.predictedEndTranslation.width,
                                               width: width, from: side) {
            go(to: drag.turn)
        } else {
            returnDrag(drag.id)
        }
    }

    private func returnDrag(_ id: UUID) {
        guard let drag = edgeDrag, drag.id == id, !drag.returning else { return }
        if animates, drag.progress > 0 {
            edgeDrag?.returning = true
            Task {
                try? await Task.sleep(for: .milliseconds(350))
                if edgeDrag?.id == id { edgeDrag = nil }
            }
        } else {
            edgeDrag = nil
        }
    }

    private func cancelTurns() {
        pageTurn = nil
        edgeDrag = nil
    }

    private func turn(by delta: Int) {
        guard let spreadIndex, spreads.indices.contains(spreadIndex + delta),
              let turn = CommunityNovelPageTurn(from: spreads[spreadIndex].range, to: spreads[spreadIndex + delta].range,
                                                rightToLeft: rightToLeft) else { return }
        go(to: turn)
    }

    private func go(to turn: CommunityNovelPageTurn) {
        edgeDrag = nil
        pageTurn = animates ? turn : nil
        offset = turn.to.location
        focusRequest &+= 1
        reportPage()
    }

    private func reportPage() {
        guard let spreadIndex else { return }
        onRead(offset, spreadIndex == spreads.count - 1)
    }
}

@MainActor
enum CommunityNovelTextLayout {
    static func styledText(
        _ string: String,
        typography: CommunityNovelPreferences.Typography,
        theme: CommunityNovelPreferences.Theme
    ) -> NSAttributedString {
        let analysis = CommunityNovelParagraphSpacing.analyze(string)
        let bodySpacing: CGFloat = analysis.usesBlankLineSeparation ? 0 : CGFloat(typography.paragraphSpacing)
        let indentWidth: CGFloat = typography.firstLineIndent ? typography.fontSize * 2 : 0

        let paragraph = NSMutableParagraphStyle()
        paragraph.lineBreakMode = .byWordWrapping
        paragraph.lineHeightMultiple = typography.lineHeight
        paragraph.paragraphSpacing = bodySpacing
        paragraph.firstLineHeadIndent = indentWidth
        let styled = NSMutableAttributedString(string: string, attributes: [
            .font: typography.font,
            .foregroundColor: theme.inkColor,
            .paragraphStyle: paragraph
        ])
        if indentWidth > 0 && !analysis.preIndentedParagraphs.isEmpty {
            let unindented = NSMutableParagraphStyle()
            unindented.lineBreakMode = .byWordWrapping
            unindented.lineHeightMultiple = typography.lineHeight
            unindented.paragraphSpacing = bodySpacing
            unindented.firstLineHeadIndent = 0
            styled.beginEditing()
            for range in analysis.preIndentedParagraphs {
                styled.addAttribute(.paragraphStyle, value: unindented, range: range)
            }
            styled.endEditing()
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
            styled.beginEditing()
            for blank in analysis.blankParagraphs {
                if let style = styles[blank.height(points: typography.paragraphSpacing)] {
                    styled.addAttribute(.paragraphStyle, value: style, range: blank.range)
                }
            }
            styled.endEditing()
        }
        return styled
    }

    static func pageRanges(in text: NSAttributedString, size: CGSize) -> [NSRange] {
        guard text.length > 0 else { return [] }
        let storage = NSTextStorage(attributedString: text)
        let manager = NSLayoutManager()
        let container = NSTextContainer(size: CGSize(width: size.width, height: .greatestFiniteMagnitude))
        container.lineFragmentPadding = 0
        storage.addLayoutManager(manager)
        manager.addTextContainer(container)
        let glyphs = manager.glyphRange(for: container)
        var ranges: [NSRange] = []
        var start = 0
        var top: CGFloat = 0

        manager.enumerateLineFragments(forGlyphRange: glyphs) { rect, _, _, glyphRange, _ in
            guard glyphRange.length > 0 else { return }
            let location = manager.characterIndexForGlyph(at: glyphRange.location)
            if rect.maxY - top > size.height, location > start {
                ranges.append(NSRange(location: start, length: location - start))
                start = location
                top = rect.minY
            }
        }
        ranges.append(NSRange(location: start, length: text.length - start))
        return ranges
    }

    static func makeTextView(inset: NSSize) -> CommunityNovelTextView {
        // TextKit 1 also calculates the page ranges, so wrapping matches the renderer.
        let view = CommunityNovelTextView(usingTextLayoutManager: false)
        view.isEditable = false
        view.isSelectable = true
        view.drawsBackground = false
        view.textContainerInset = inset
        view.textContainer?.lineFragmentPadding = 0
        view.textContainer?.widthTracksTextView = true
        view.textContainer?.heightTracksTextView = false
        view.textContainer?.containerSize = NSSize(width: 0, height: CGFloat.greatestFiniteMagnitude)
        view.isHorizontallyResizable = false
        view.isVerticallyResizable = false
        return view
    }
}

/// Keep AppKit text interaction intact. Only a stationary single click with no selection toggles chrome.
final class CommunityNovelTextView: NSTextView {
    var onContentClick: (() -> Void)?
    var handleReaderKey: ((NSEvent) -> Bool)?
    private var pendingClick: Task<Void, Never>?

    override func mouseDown(with event: NSEvent) {
        pendingClick?.cancel()
        super.mouseDown(with: event)

        guard let window, event.clickCount == 1, selectedRange().length == 0,
              event.modifierFlags.intersection([.shift, .control, .option, .command]).isEmpty else { return }
        let end = window.mouseLocationOutsideOfEventStream
        let start = event.locationInWindow
        guard hypot(end.x - start.x, end.y - start.y) <= 4 else { return }

        // Wait for a possible second click so double-click word selection does not toggle tools.
        pendingClick = Task { [weak self] in
            try? await Task.sleep(for: .seconds(NSEvent.doubleClickInterval))
            guard !Task.isCancelled, let self, self.window?.isKeyWindow == true,
                  self.selectedRange().length == 0 else { return }
            self.onContentClick?()
        }
    }

    override func rightMouseDown(with event: NSEvent) {
        pendingClick?.cancel()
        super.rightMouseDown(with: event)
    }

    override func keyDown(with event: NSEvent) {
        if let window, window.isKeyWindow, window.attachedSheet == nil,
           handleReaderKey?(event) == true { return }
        super.keyDown(with: event)
    }
}

private struct CommunityNovelScrollView: NSViewRepresentable {
    let text: NSAttributedString
    let horizontalPadding: CGFloat
    let startingOffset: Int
    let onContentClick: () -> Void
    let onRead: (Int, Bool) -> Void
    let onAdvanceChapter: () -> Void

    func makeNSView(context: Context) -> ScrollSurface {
        let view = ScrollSurface(horizontalPadding: horizontalPadding)
        view.initialOffset = startingOffset
        view.reader.textStorage?.setAttributedString(text)
        updateNSView(view, context: context)
        return view
    }

    func updateNSView(_ view: ScrollSurface, context: Context) {
        view.onRead = onRead
        view.onAdvanceChapter = onAdvanceChapter
        view.reader.onContentClick = onContentClick
    }

    final class ScrollSurface: NSScrollView {
        let reader: CommunityNovelTextView
        var initialOffset: Int?
        var onRead: ((Int, Bool) -> Void)?
        var onAdvanceChapter: (() -> Void)?
        private var laidOutSize = CGSize.zero
        private var reportedOffset: Int?
        private var reportedEnd = false
        private var reportPending = false
        private let initialFocus = CommunityReaderInitialFocus()

        init(horizontalPadding: CGFloat) {
            reader = CommunityNovelTextLayout.makeTextView(inset: NSSize(width: horizontalPadding, height: 12))
            super.init(frame: .zero)
            reader.handleReaderKey = { [weak self] event in self?.handleSpace(event) ?? false }
            drawsBackground = false
            hasVerticalScroller = true
            documentView = reader
            contentView.postsBoundsChangedNotifications = true
            NotificationCenter.default.addObserver(
                self,
                selector: #selector(boundsChanged),
                name: NSView.boundsDidChangeNotification,
                object: contentView
            )
        }

        required init?(coder: NSCoder) { return nil }

        override func viewDidMoveToWindow() {
            super.viewDidMoveToWindow()
            initialFocus.install(on: window == nil ? nil : reader)
        }

        private func handleSpace(_ event: NSEvent) -> Bool {
            guard let motion = CommunityReaderKeyboard.motion(for: event),
                  motion == .screenDown || motion == .screenUp else { return false }
            let viewport = contentView.bounds
            guard !event.isARepeat, initialOffset == nil, laidOutSize.height > 0 else { return true }

            let maximumOffset = max(0, reader.frame.height - viewport.height)
            if motion == .screenDown, viewport.minY >= maximumOffset - 2 {
                reportPosition()
                onAdvanceChapter?()
                return true
            }
            let step = max(48, viewport.height - 48)
            let delta = motion == .screenDown ? step : -step
            contentView.scroll(to: NSPoint(x: 0, y: min(max(0, viewport.minY + delta), maximumOffset)))
            reflectScrolledClipView(contentView)
            return true
        }

        override func layout() {
            super.layout()
            let size = contentView.bounds.size
            guard size.width > reader.textContainerInset.width * 2, size.height > 0,
                  size != laidOutSize || initialOffset != nil,
                  let manager = reader.layoutManager, let container = reader.textContainer else { return }

            let restoreOffset = initialOffset ?? (laidOutSize.width == size.width ? nil : reportedOffset)
            laidOutSize = size
            reader.setFrameSize(NSSize(width: size.width, height: max(size.height, reader.frame.height)))
            manager.ensureLayout(for: container)
            let inset = reader.textContainerOrigin.y
            let height = max(size.height, ceil(manager.usedRect(for: container).maxY + inset + reader.textContainerInset.height))
            reader.setFrameSize(NSSize(width: size.width, height: height))

            if let restoreOffset, manager.numberOfGlyphs > 0, let length = reader.textStorage?.length, length > 0 {
                let glyph = manager.glyphIndexForCharacter(at: min(max(0, restoreOffset), length - 1))
                if glyph < manager.numberOfGlyphs {
                    let y = manager.lineFragmentRect(forGlyphAt: glyph, effectiveRange: nil).minY + inset
                    contentView.scroll(to: NSPoint(x: 0, y: min(max(0, y - inset), height - size.height)))
                    reflectScrolledClipView(contentView)
                }
            }
            initialOffset = nil
            scheduleReport()
        }

        @objc private func boundsChanged() { scheduleReport() }

        private func scheduleReport() {
            guard !reportPending else { return }
            reportPending = true
            DispatchQueue.main.async { [weak self] in
                guard let self else { return }
                self.reportPending = false
                self.reportPosition()
            }
        }

        private func reportPosition() {
            guard window != nil, initialOffset == nil, laidOutSize.width > 0,
                  let manager = reader.layoutManager, let container = reader.textContainer,
                  manager.numberOfGlyphs > 0 else { return }
            let origin = reader.textContainerOrigin
            let y = max(0, contentView.bounds.minY - origin.y)
            let glyph = manager.glyphIndex(for: NSPoint(x: 0, y: y), in: container)
            guard glyph < manager.numberOfGlyphs else { return }
            let offset = manager.characterIndexForGlyph(at: glyph)
            let end = contentView.bounds.maxY >= origin.y + manager.usedRect(for: container).maxY - 2
            guard offset != reportedOffset || end != reportedEnd else { return }
            reportedOffset = offset
            reportedEnd = end
            onRead?(offset, end)
        }
    }
}
