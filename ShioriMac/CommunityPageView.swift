import AppKit
import SwiftUI
import AidokuMacRunner

struct CommunityPageView: View {
    private struct SpreadRequest: Equatable {
        let pages: ClosedRange<Int>
        let retry: Int
        let rotations: [Int: CommunityPageRotation]
        let enhancement: CommunityImageEnhancement
    }

    private struct DisplayedSpread {
        let id = UUID()
        let indices: ClosedRange<Int>
        // Raw decoded pages continue to drive wide-page detection and spread pairing.
        let content: [Int: Result<CommunityReaderPage, Error>]
        var rotations: [Int: CommunityPageRotation] = [:]
        var orientedImages: [Int: NSImage] = [:]

        var enhancement = CommunityImageEnhancement()
        var enhancedImages: [Int: NSImage] = [:]

        func presentedPage(at index: Int) -> Result<CommunityReaderPage, Error>? {
            if let image = enhancedImages[index] { return .success(.image(image)) }
            return exportPage(at: index)
        }

        func exportPage(at index: Int) -> Result<CommunityReaderPage, Error>? {
            if let image = orientedImages[index] { return .success(.image(image)) }
            return content[index]
        }

        var hasAllImages: Bool {
            indices.allSatisfy { if case .success(.image)? = content[$0] { true } else { false } }
        }

        func displayOrder(rightToLeft: Bool) -> [Int] {
            rightToLeft ? Array(indices.reversed()) : Array(indices)
        }

        func imagesInDisplayOrder(rightToLeft: Bool) -> [NSImage]? {
            let ordered = displayOrder(rightToLeft: rightToLeft)
            let images = ordered.compactMap { index -> NSImage? in
                guard case .success(.image(let image))? = presentedPage(at: index) else { return nil }
                return image
            }
            return images.count == ordered.count ? images : nil
        }
    }

    private struct ActiveTurn {
        let id = UUID()
        let plan: CommunityMangaTurn
        let outgoing: DisplayedSpread
        var startingProgress: CGFloat = 0
        var grip: CommunityMangaCurlGeometry.Grip = .centered
    }

    private struct PageDrag {
        let id = UUID()
        let side: CommunityMangaTurnInput.Side
        let plan: CommunityMangaTurn
        let width: CGFloat
        let artwork: CGRect
        var progress: CGFloat = 0
        var grip: CommunityMangaCurlGeometry.Grip = .centered
        var incoming: DisplayedSpread?
        var returning = false
    }

    enum Origin {
        case online(LoadedCommunitySource)
        case downloaded(CommunityChapterDownload)
        case local(LocalComicPlayback)

        var sourceID: String {
            switch self {
            case .online(let loaded): loaded.source.key
            case .downloaded(let download): download.manga.sourceID
            case .local: LocalComicDocument.sourceID
            }
        }
    }

    private enum PageLocation {
        case online(AidokuMacRunner.Page, AidokuMacRunner.Source)
        case downloaded(URL, CommunityChapterDownload.PageKind)
        case local(Int)

        var isText: Bool {
            switch self {
            case .online(let page, _):
                if case .text = page.content { return true }
                return false
            case .downloaded(_, let kind):
                return kind == .txt
            case .local: return false
            }
        }

        var isImagePage: Bool {
            switch self {
            case .online(let page, _):
                switch page.content {
                case .url, .image: true
                default: false
                }
            case .downloaded(_, let kind):
                kind == .png
            case .local: true
            }
        }
    }

    let policy: CommunityReadingPolicy
    let origin: Origin
    let originForChapter: (AidokuMacRunner.Chapter) -> Origin
    let manga: AidokuMacRunner.Manga
    let chapter: AidokuMacRunner.Chapter
    let chapters: [AidokuMacRunner.Chapter]
    let preloader: CommunityReaderPreloader
    let showsTools: Bool
    let showsOCRInspector: Bool
    let chapterEntry: CommunityReaderChapterEntry
    private let loadedFromBridge: Bool
    @State private var pendingWebtoonHandoff: CommunityWebtoonHandoff?
    @State private var pendingChapterTurn: CommunityMangaChapterTurn?
    @State private var isAutoScrolling: Bool
    let onToggleTools: () -> Void
    let onSetToolsVisible: (Bool) -> Void
    let onToggleOCRInspector: () -> Void
    let onSelectChapter: (AidokuMacRunner.Chapter, CommunityReaderChapterEntry, CommunityReaderChapterHandoff?) -> Void
    let onBack: () -> Void
    let onShowSynopsis: () -> Void

    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.accessibilityReduceTransparency) private var reduceTransparency
    @Environment(\.colorSchemeContrast) private var colorSchemeContrast
    @Environment(\.displayScale) private var displayScale
    @Environment(\.colorScheme) private var systemColorScheme
    @EnvironmentObject private var history: CommunityReadingHistory
    @EnvironmentObject private var localShelf: LocalComicShelf
    @ObservedObject private var bookmarkStore = ShioriBookmarkStore.shared
    @State private var localShelfError: String?
    @State private var pagedFocusRequest = 0
    @State private var webtoonJumpRevision = 0
    @State private var showsBookmarksPopover = false
    @State private var mangaBookmarkNoteDraft = ""
    @State private var imageZooms: [Int: CommunityImageZoom] = [:]
    @State private var isHoveringTopChrome = false
    @State private var isHoveringBottomChrome = false
    @State private var chromeInteractionNonce = 0
    private var defaults = CommunityMangaPreferences()
    private var webtoonPreferences = CommunityWebtoonPreferences()
    private var novelPreferences = CommunityNovelPreferences()
    private var overrides: CommunityMangaOverrides
    @State private var pages: [PageLocation] = []
    @State private var hasImagePageList = false
    @State private var pageIndex: Int?
    @State private var novel: String?
    @State private var displayedWebtoonPage = false
    @State private var didRecordNovelHistory = false
    @State private var singlePageOverrides: Set<Int> = []
    @State private var pageRotations: [Int: CommunityPageRotation]
    @State private var widePages: Set<Int> = []
    @State private var regroupedPages: [Int: CommunityReaderPage] = [:]
    @State private var detectedReadingMode: CommunityMangaLayoutRules.DetectedMode?
    @State private var modeSample: (index: Int, page: CommunityReaderPage)?
    @State private var displayedSpread: DisplayedSpread?
    @State private var pendingTurn: CommunityMangaTurn?
    @State private var activeTurn: ActiveTurn?
    @State private var pageDrag: PageDrag?
    @GestureState private var isDraggingPage = false
    @State private var webtoonVisibleRange: ClosedRange<Int>?
    @State private var webtoonOCRPage: CommunityReaderOCRPageCandidate?
    @State private var spreadRetry = 0
    @State private var showsVocabulary = false
    @State private var status = "正在加载章节…"

    init(
        policy: CommunityReadingPolicy,
        origin: Origin,
        originForChapter: @escaping (AidokuMacRunner.Chapter) -> Origin,
        manga: AidokuMacRunner.Manga,
        chapter: AidokuMacRunner.Chapter,
        chapters: [AidokuMacRunner.Chapter],
        preloader: CommunityReaderPreloader,
        showsTools: Bool,
        showsOCRInspector: Bool,
        chapterEntry: CommunityReaderChapterEntry,
        chapterHandoff: CommunityReaderChapterHandoff?,
        onToggleTools: @escaping () -> Void,
        onSetToolsVisible: @escaping (Bool) -> Void = { _ in },
        onToggleOCRInspector: @escaping () -> Void,
        onSelectChapter: @escaping (AidokuMacRunner.Chapter, CommunityReaderChapterEntry, CommunityReaderChapterHandoff?) -> Void,
        onBack: @escaping () -> Void,
        onShowSynopsis: @escaping () -> Void
    ) {
        self.policy = policy
        self.origin = origin
        self.originForChapter = originForChapter
        self.manga = manga
        self.chapter = chapter
        self.chapters = chapters
        self.preloader = preloader
        self.showsTools = showsTools
        self.showsOCRInspector = showsOCRInspector
        self.chapterEntry = chapterEntry
        if case .manga(let turn) = chapterHandoff { _pendingChapterTurn = State(initialValue: turn) }
        if case .webtoon(let webtoonHandoff) = chapterHandoff, webtoonHandoff.opening.chapterKey == chapter.key,
           let locations = Self.bridgeLocations(webtoonHandoff.opening, from: origin), !locations.isEmpty {
            loadedFromBridge = true
            _pendingWebtoonHandoff = State(initialValue: webtoonHandoff)
            // The opening is already on screen. Enter with the same decoded pixels rather than a loading view.
            _pages = State(initialValue: locations)
            _hasImagePageList = State(initialValue: locations.allSatisfy(\.isImagePage))
            _pageIndex = State(initialValue: 0)
            // This chapter already has a visible opening in the Webtoon scroll document.
            _detectedReadingMode = State(initialValue: .webtoon)
        } else {
            loadedFromBridge = false
        }
        // Playback belongs to this chapter; the route hands its start intent to the next instance.
        _isAutoScrolling = State(initialValue: chapterEntry.startsPlayback)
        self.onToggleTools = onToggleTools
        self.onSetToolsVisible = onSetToolsVisible
        self.onToggleOCRInspector = onToggleOCRInspector
        self.onSelectChapter = onSelectChapter
        self.onBack = onBack
        self.onShowSynopsis = onShowSynopsis
        overrides = CommunityMangaOverrides(sourceID: origin.sourceID, mangaKey: manga.key)
        let progress = CommunityChapterProgress(sourceID: origin.sourceID, mangaKey: manga.key, chapterKey: chapter.key)
        _pageRotations = State(initialValue: progress.pageRotations)
    }

    private static func downloadLocations(_ download: CommunityChapterDownload, in folder: URL) -> [PageLocation] {
        zip(download.pageFiles(in: folder), download.pageKinds).map { .downloaded($0, $1) }
    }

    private static func bridgeLocations(_ opening: CommunityWebtoonOpening, from origin: Origin) -> [PageLocation]? {
        switch (opening.location, origin) {
        case (.online(let pages), .online(let loaded)):
            pages.map { .online($0, loaded.source) }
        case (.downloaded(let folderID, let folder), .downloaded(let download)) where folderID == download.folderID:
            downloadLocations(download, in: folder)
        default:
            nil
        }
    }

    private var preferredReadingMode: CommunityMangaPreferences.ReadingMode { overrides.mode ?? defaults.mode }
    private var needsReadingModeDetection: Bool {
        preferredReadingMode == .automatic && detectedReadingMode == nil && pageIndex != nil && novel == nil
    }
    private var readingMode: CommunityMangaPreferences.ReadingMode {
        guard preferredReadingMode == .automatic else { return preferredReadingMode }
        return detectedReadingMode == .webtoon ? .webtoon : .rightToLeft
    }
    private var enhancement: CommunityImageEnhancement { overrides.enhancement ?? defaults.enhancement }
    private var pagedLayout: CommunityMangaPreferences.PagedLayout { overrides.layout ?? defaults.layout }
    private var firstPageAlone: Bool { overrides.firstPageAlone ?? defaults.firstPageAlone }
    private var horizontalSpacing: CGFloat {
        CGFloat(CommunityMangaPreferences.clampedHorizontalSpacing(overrides.horizontalSpacing ?? defaults.horizontalSpacing))
    }
    private var mangaPaperColor: Color { defaults.background.color(following: systemColorScheme) }
    private var turnStyle: CommunityMangaTurn.Style? {
        defaults.turnAnimationStyle.effective(
            enabled: defaults.turnAnimationEnabled, isPaged: readingMode != .webtoon, reduceMotion: reduceMotion
        )
    }

    private var chapterTurn: CommunityMangaChapterTurn? {
        guard let turn = pendingChapterTurn, let turnStyle, turn.style == turnStyle,
              needsReadingModeDetection || turn.rightToLeft == (readingMode == .rightToLeft) else { return nil }
        return turn
    }

    private var leadingPageOffset: Int {
        readingMode == .rightToLeft ? 1 : -1
    }

    private var mangaEntry: CommunityLibraryEntry? {
        switch origin {
        case .online(let loaded): CommunityLibraryEntry(source: loaded.source, manga: manga)
        case .downloaded(let download): download.manga
        case .local: nil
        }
    }

    private var novelOffset: Int {
        if case .local(let local) = origin {
            return LocalComicReadingPosition.textOffset(url: local.document.url, shelfID: local.shelfID)
        }
        return progress.savedTextOffset
    }

    private var progress: CommunityChapterProgress {
        CommunityChapterProgress(
            sourceID: origin.sourceID,
            mangaKey: manga.key,
            chapterKey: chapter.key
        )
    }

    private var ocrSourceContext: CommunityPageOCRSourceContext {
        CommunityPageOCRSourceContext(
            sourceID: origin.sourceID,
            mangaKey: manga.key,
            workTitle: CommunityMangaTitle.cleaned(manga.title, sourceID: origin.sourceID),
            chapterTitle: chapter.communityDisplayTitle,
            isPrivate: policy.isPrivate
        )
    }

    private var ocrPageCandidates: [CommunityReaderOCRPageCandidate] {
        if readingMode == .webtoon {
            return webtoonOCRPage.map { [$0] } ?? []
        }
        guard let displayedSpread else { return [] }
        let ordered = displayedSpread.displayOrder(rightToLeft: readingMode == .rightToLeft)
        return ordered.compactMap { index in
            guard case .success(.image(let image))? = displayedSpread.exportPage(at: index) else { return nil }
            return CommunityReaderOCRPageCandidate(pageNumber: index + 1, image: image)
        }
    }

    var body: some View {
        let showsInspector = showsOCRInspector && novel == nil
        let inspectorReservedTrailing: CGFloat = showsInspector ? 344 : 0

        GeometryReader { geometry in
            let stageSize = CGSize(
                width: max(320, geometry.size.width - inspectorReservedTrailing - (showsInspector ? 24 : 0)),
                height: max(240, geometry.size.height - (showsInspector ? 140 : 0))
            )
            let pairPages = usesDoublePages(in: stageSize)
            let visibleSpread = needsReadingModeDetection ? nil : pageIndex.map { spread(containing: $0, pairPages: pairPages) }

            readingContent(visibleSpread, pairPages: pairPages)
                .padding(.top, showsInspector ? (showsTools ? 64 : 18) : 0)
                .padding(.bottom, showsInspector ? (showsTools ? 76 : 18) : 0)
                .padding(.leading, showsInspector ? 24 : 0)
                .padding(.trailing, inspectorReservedTrailing)
                // The overlays never change the viewport used to lay out the pages when inspector is closed.
                .overlay(alignment: .top) {
                    if showsTools {
                        readerControls
                            .padding(.horizontal, 20)
                            .padding(.top, 14)
                            .padding(.bottom, 18)
                            .background {
                                LinearGradient(
                                    colors: [
                                        (novel == nil ? mangaPaperColor : Color(nsColor: novelPreferences.theme.paperColor)).opacity(0.32),
                                        .clear
                                    ],
                                    startPoint: .top,
                                    endPoint: .bottom
                                )
                                .allowsHitTesting(false)
                                .accessibilityHidden(true)
                            }
                            .onHover { hovering in
                                isHoveringTopChrome = hovering
                                if hovering { chromeInteractionNonce &+= 1 }
                            }
                            .transition(reduceMotion ? .opacity : .move(edge: .top).combined(with: .opacity))
                    } else if novel == nil {
                        Color.clear
                            .frame(height: 16)
                            .contentShape(Rectangle())
                            .onHover { hovering in
                                if hovering {
                                    isHoveringTopChrome = true
                                    chromeInteractionNonce &+= 1
                                    onSetToolsVisible(true)
                                }
                            }
                    }
                }
                .overlay(alignment: .trailing) {
                    if showsInspector {
                        CommunityReaderOCRInspector(
                            pages: ocrPageCandidates,
                            sourceContext: ocrSourceContext,
                            onOpenVocabulary: {
                                isAutoScrolling = false
                                showsVocabulary = true
                            },
                            onClose: onToggleOCRInspector
                        )
                        .padding(.top, 64)
                        .padding(.trailing, 16)
                        .padding(.bottom, 16)
                        .transition(reduceMotion ? .opacity : .move(edge: .trailing).combined(with: .opacity))
                    }
                }
                .overlay(alignment: .bottom) {
                    if showsTools, novel == nil, !needsReadingModeDetection, let pageIndex {
                        bottomReaderDock(
                            pageIndex: pageIndex,
                            visibleSpread: visibleSpread,
                            pairPages: pairPages
                        )
                        .padding(.leading, showsInspector ? 24 : 20)
                        .padding(.trailing, showsInspector ? 344 : 20)
                        .padding(.bottom, 18)
                        .onHover { hovering in
                            isHoveringBottomChrome = hovering
                            if hovering { chromeInteractionNonce &+= 1 }
                        }
                        .transition(reduceMotion ? .opacity : .move(edge: .bottom).combined(with: .opacity))
                    } else if !showsTools, novel == nil, !needsReadingModeDetection, pageIndex != nil {
                        Color.clear
                            .frame(height: 16)
                            .contentShape(Rectangle())
                            .onHover { hovering in
                                if hovering {
                                    isHoveringBottomChrome = true
                                    chromeInteractionNonce &+= 1
                                    onSetToolsVisible(true)
                                }
                            }
                    }
                }
                .task(id: "\(showsTools):\(shouldKeepToolsVisible):\(chromeInteractionNonce)") {
                    guard showsTools, !shouldKeepToolsVisible else { return }
                    try? await Task.sleep(for: .seconds(3.5))
                    guard !Task.isCancelled, showsTools, !shouldKeepToolsVisible else { return }
                    guard RunLoop.current.currentMode != .eventTracking else { return }
                    onSetToolsVisible(false)
                }
                .onChange(of: showsTools) { _, visible in
                    if !visible {
                        isHoveringTopChrome = false
                        isHoveringBottomChrome = false
                    } else {
                        chromeInteractionNonce &+= 1
                    }
                }
                .onChange(of: geometry.size) { _, _ in clearTurns() }
                .onChange(of: visibleSpread) { _, _ in imageZooms.removeAll() }
                .onChange(of: showsInspector) { _, opened in
                    clearTurns()
                    if opened { isAutoScrolling = false }
                }
                .task(id: "\(showsInspector):\(readingMode == .webtoon):\(pageIndex ?? -1)") {
                    guard showsInspector, readingMode == .webtoon, let index = pageIndex else {
                        webtoonOCRPage = nil
                        return
                    }
                    if let loaded = try? await loadPage(at: index), case .image(let image) = loaded, !Task.isCancelled {
                        webtoonOCRPage = CommunityReaderOCRPageCandidate(pageNumber: index + 1, image: image)
                    }
                }
                .onChange(of: preloadWindow(for: visibleSpread), initial: true) { _, window in
                    guard case .online(let loaded) = origin else { return }
                    let onlineNext = nextChapter.flatMap { next -> AidokuMacRunner.Chapter? in
                        if case .online = originForChapter(next) { return next }
                        return nil
                    }
                    preloader.updateWindow(window, source: loaded.source, manga: manga, chapterKey: chapter.key, next: onlineNext)
                }
        }
        .modifier(CommunityReadingTime(
            sourceID: origin.sourceID, mangaKey: manga.key,
            title: CommunityMangaTitle.cleaned(manga.title, sourceID: origin.sourceID),
            ready: policy.recordsActivity && (novel?.isEmpty == false || (readingMode == .webtoon ? displayedWebtoonPage : displayedSpread?.hasAllImages == true))
        ))
        .background(novel == nil ? mangaPaperColor : .clear)
        // Keep the controls legible on this canvas without changing the window's appearance.
        .modifier(CommunityPageOCRPresenter(
            chapter: chapter.key,
            pageIndex: readingMode == .webtoon ? nil : pageIndex,
            sourceContext: ocrSourceContext
        ) {
            isAutoScrolling = false
        })
        .sheet(isPresented: $showsVocabulary) {
            NavigationStack {
                CommunityVocabularyView(
                    scopedSource: CommunityVocabularyBook.Source(
                        workKey: CommunityVocabularyBook.opaqueWorkKey(sourceID: origin.sourceID, mangaKey: manga.key),
                        workTitle: CommunityMangaTitle.cleaned(manga.title, sourceID: origin.sourceID),
                        chapterTitle: chapter.communityDisplayTitle,
                        pageNumber: novel == nil ? pageIndex.map { $0 + 1 } : nil
                    ),
                    isPrivateOrigin: policy.isPrivate,
                    presentedAsSheet: true
                )
            }
            .frame(minWidth: 500, idealWidth: 560, minHeight: 460, idealHeight: 620)
        }
        .environment(\.mangaEnhancement, enhancement)
        .onChange(of: enhancement) { pageDrag = nil }
        .environment(\.colorScheme, novel == nil ? defaults.background.scheme(following: systemColorScheme) : systemColorScheme)
        .alert("本地书库", isPresented: Binding(get: { localShelfError != nil }, set: { if !$0 { localShelfError = nil } })) {
            Button("好") { localShelfError = nil }
        } message: {
            Text(localShelfError ?? "")
        }
        .onChange(of: defaults.cacheLimit) { _, limit in preloader.setCacheLimit(limit) }
        .task(id: chapter.key) {
            preloader.setCacheLimit(defaults.cacheLimit)
            await loadPages()
        }
        .task(id: needsReadingModeDetection) {
            if needsReadingModeDetection { await detectReadingMode() }
        }
        .task(id: pageDrag?.id) { [drag = pageDrag] in
            if let drag { await loadDragPreview(drag) }
        }
        .onChange(of: isDraggingPage) { _, isDragging in
            if !isDragging, let drag = pageDrag {
                // A system cancellation doesn't call onEnded. Let a normal release finish first.
                Task {
                    await Task.yield()
                    if !isDraggingPage, pageDrag?.id == drag.id { returnDrag(drag.id) }
                }
            }
        }
        .onChange(of: turnStyle) { _, _ in
            clearTurns()
            pendingChapterTurn = nil
        }
        .onChange(of: pagedLayout) { _, _ in clearTurns() }
        .onChange(of: firstPageAlone) { _, _ in clearTurns() }
        .onChange(of: horizontalSpacing) { _, _ in clearTurns() }
        .onChange(of: readingMode) { _, mode in
            clearTurns()
            webtoonVisibleRange = nil
            if mode == .webtoon {
                displayedSpread = nil
            } else {
                isAutoScrolling = false
                pagedFocusRequest &+= 1
            }
        }
        .onReceive(NotificationCenter.default.publisher(for: .shioriReaderToggleBookmark)) { _ in
            if novel == nil, !policy.isPrivate {
                toggleCurrentMangaBookmark()
            }
        }
    }

    @ViewBuilder
    private func readingContent(_ visibleSpread: ClosedRange<Int>?, pairPages: Bool) -> some View {
        if let novel {
            CommunityNovelReaderView(
                text: novel,
                sourceID: origin.sourceID,
                bookKey: manga.key,
                chapterKey: chapter.key,
                isPrivate: !policy.recordsActivity,
                startingOffset: novelOffset,
                showsTools: showsTools,
                onContentClick: onToggleTools,
                onRead: recordNovelPosition,
                onAdvanceChapter: { selectNextChapter() }
            )
        } else if needsReadingModeDetection {
            chapterLoading { ProgressView("正在识别阅读方式…") }
                .contentShape(Rectangle())
                .onTapGesture(perform: onToggleTools)
        } else if readingMode == .webtoon, let pageIndex {
            CommunityWebtoonView(
                chapterTitle: chapter.communityDisplayTitle,
                pageCount: pages.count,
                startingPage: pageIndex,
                successor: webtoonSuccessor,
                handoff: pendingWebtoonHandoff,
                isAutoScrolling: $isAutoScrolling,
                loadPage: loadPage(at:),
                onDisplay: recordWebtoonPage,
                onAdvanceChapter: { entry, handoff in selectNextChapter(entry, handoff: handoff.map(CommunityReaderChapterHandoff.webtoon)) },
                onContentClick: onToggleTools,
                preloadsOnline: isOnline,
                onPreloadRange: { webtoonVisibleRange = $0 }
            )
            .id(webtoonJumpRevision)
            .onAppear { pendingWebtoonHandoff = nil }
        } else if let visibleSpread {
            pagedContent(visibleSpread, pairPages: pairPages)
        } else {
            chapterLoading { Text(status).foregroundStyle(.secondary) }
                .contentShape(Rectangle())
                .onTapGesture(perform: onToggleTools)
        }
    }

    private func chapterLoading<Label: View>(@ViewBuilder label: () -> Label) -> some View {
        ZStack {
            if let chapterTurn {
                Image(nsImage: chapterTurn.image)
                    .resizable()
                    .scaledToFit()
                    .accessibilityHidden(true)
                readerStatusCapsule { label() }
            } else {
                label()
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
    }

    @ViewBuilder
    private func readerStatusCapsule<Content: View>(@ViewBuilder content: () -> Content) -> some View {
        let activeScheme = novel == nil ? defaults.background.scheme(following: systemColorScheme) : systemColorScheme
        let base = content()
            .font(ShioriMacGlass.controlFont(weight: .medium))
            .padding(.horizontal, 16)
            .padding(.vertical, 8)

        if reduceTransparency {
            base
                .background(ShioriMacPalette.cardSurface(for: activeScheme), in: Capsule())
                .overlay {
                    Capsule().strokeBorder(
                        ShioriMacPalette.cardBorder(for: activeScheme, contrast: colorSchemeContrast),
                        lineWidth: colorSchemeContrast == .increased ? 1.25 : 0.75
                    )
                }
        } else {
            base
                .glassEffect(.regular, in: Capsule())
                .overlay {
                    if colorSchemeContrast == .increased {
                        Capsule().strokeBorder(
                            ShioriMacPalette.cardBorder(for: activeScheme, contrast: .increased),
                            lineWidth: 1
                        )
                    }
                }
        }
    }

    private enum QuickDisplayMode: Hashable {
        case single
        case doubleSpread
        case webtoon
    }

    private var activeQuickDisplayMode: QuickDisplayMode {
        if readingMode == .webtoon { return .webtoon }
        return pagedLayout == .single ? .single : .doubleSpread
    }

    private func selectQuickDisplayMode(_ mode: QuickDisplayMode) {
        switch mode {
        case .single:
            if readingMode == .webtoon {
                overrides.mode = defaults.mode == .leftToRight ? .leftToRight : .rightToLeft
            }
            overrides.layout = .single
        case .doubleSpread:
            if readingMode == .webtoon {
                overrides.mode = defaults.mode == .leftToRight ? .leftToRight : .rightToLeft
            }
            overrides.layout = .double
        case .webtoon:
            overrides.mode = .webtoon
        }
    }

    private var readerControls: some View {
        HStack(spacing: 10) {
            GlassEffectContainer(spacing: 8) {
                HStack(spacing: 8) {
                    Button(action: onBack) {
                        Label("返回书库", systemImage: "chevron.backward")
                            .shioriMacGlassPill(.regular, horizontalPadding: 13)
                    }
                    .buttonStyle(.plain)
                    .help("返回书库（Esc）")

                    titleChapterPill
                }
            }

            Spacer(minLength: 10)

            GlassEffectContainer(spacing: 8) {
                HStack(spacing: 8) {
                    if novel == nil {
                        readerLayoutSegmentedPill
                        enhancementPillMenu
                        if !policy.isPrivate, pageIndex != nil {
                            mangaBookmarkControls
                        }

                        Button {
                            isAutoScrolling = false
                            onToggleOCRInspector()
                        } label: {
                            Text("页面查词")
                                .shioriMacGlassPill(showsOCRInspector ? .prominent : .regular, horizontalPadding: 14)
                        }
                        .buttonStyle(.plain)
                        .help("打开或收起右侧页面识别与查词检查器（⌘F）")

                        moreReaderOptionsMenu
                    } else {
                        novelLayoutSegmentedPill
                        novelReaderSettings
                        Button {
                            showsVocabulary = true
                        } label: {
                            Text("生词笔记")
                                .shioriMacGlassPill(.prominent, horizontalPadding: 14)
                        }
                        .buttonStyle(.plain)
                        .help("打开生词与笔记")
                        if !isLocal {
                            readerButton("作品简介", systemImage: "info.circle", action: onShowSynopsis)
                        }
                    }
                }
            }
        }
        .foregroundStyle(novel == nil ? Color.primary : Color(nsColor: novelPreferences.theme.inkColor))
    }

    @ViewBuilder
    private var titleChapterPill: some View {
        let cleanTitle = CommunityMangaTitle.cleaned(manga.title, sourceID: origin.sourceID)
        let combinedLabel: String = {
            if cleanTitle.isEmpty || cleanTitle == chapterHeadingTitle {
                return chapterHeadingTitle
            }
            return "\(cleanTitle) · \(chapterHeadingTitle)"
        }()

        let labelContent = HStack(spacing: 6) {
            if policy.isPrivate {
                Image(systemName: "eye.slash")
                    .font(ShioriMacGlass.controlFont(weight: .semibold))
                    .foregroundStyle(.secondary)
            }
            Text(combinedLabel)
                .lineLimit(1)
                .truncationMode(.tail)
        }
        .frame(maxWidth: 340)
        .shioriMacGlassPill(.regular, horizontalPadding: 13)

        if !isLocal && !chapters.isEmpty {
            Menu {
                ForEach(chapters) { item in
                    Button {
                        selectChapter(item)
                    } label: {
                        if item.key == chapter.key {
                            Label(item.communityDisplayTitle, systemImage: "checkmark")
                        } else if item.locked {
                            Label(item.communityDisplayTitle, systemImage: "lock")
                        } else {
                            Text(item.communityDisplayTitle)
                        }
                    }
                    .disabled(item.locked || item.key == chapter.key)
                }
            } label: {
                labelContent
            }
            .menuStyle(.borderlessButton)
            .menuIndicator(.hidden)
            .help("切换章节 · \(chapter.communityDisplayTitle)")
        } else {
            labelContent
        }
    }

    @ViewBuilder
    private var readerLayoutSegmentedPill: some View {
        let activeScheme = defaults.background.scheme(following: systemColorScheme)
        let isDark = activeScheme == .dark
        let doubleTitle = readingMode == .leftToRight ? "双页左开" : "双页右开"
        let segments: [(QuickDisplayMode, String)] = [
            (.single, "单页"),
            (.doubleSpread, doubleTitle),
            (.webtoon, "条漫")
        ]

        let bar = HStack(spacing: 2) {
            ForEach(segments, id: \.0) { mode, title in
                let isSelected = activeQuickDisplayMode == mode
                Button {
                    selectQuickDisplayMode(mode)
                } label: {
                    Text(title)
                        .font(ShioriMacGlass.controlFont(weight: isSelected ? .semibold : .medium))
                        .foregroundStyle(isSelected ? .primary : .secondary)
                        .lineLimit(1)
                        .padding(.horizontal, 12)
                        .frame(height: 27)
                        .background {
                            if isSelected {
                                Capsule()
                                    .fill(isDark ? Color.white.opacity(0.18) : Color.black.opacity(0.10))
                                    .overlay {
                                        Capsule().strokeBorder(
                                            isDark ? Color.white.opacity(0.30) : Color.black.opacity(0.16),
                                            lineWidth: 0.5
                                        )
                                    }
                            }
                        }
                        .contentShape(Capsule())
                }
                .buttonStyle(.plain)
            }
        }
        .padding(.horizontal, 3)
        .frame(height: ShioriMacGlass.controlHeight)

        if reduceTransparency {
            bar
                .background(ShioriMacPalette.cardSurface(for: activeScheme), in: Capsule())
                .overlay {
                    Capsule().strokeBorder(
                        ShioriMacPalette.cardBorder(for: activeScheme, contrast: colorSchemeContrast),
                        lineWidth: colorSchemeContrast == .increased ? 1.25 : 0.75
                    )
                }
        } else {
            bar
                .glassEffect(.regular.interactive(), in: Capsule())
                .overlay {
                    if colorSchemeContrast == .increased {
                        Capsule().strokeBorder(
                            ShioriMacPalette.cardBorder(for: activeScheme, contrast: .increased),
                            lineWidth: 1
                        )
                    }
                }
        }
    }

    @ViewBuilder
    private var novelLayoutSegmentedPill: some View {
        let isDark = systemColorScheme == .dark
        let bar = HStack(spacing: 2) {
            ForEach(CommunityNovelPreferences.Layout.allCases, id: \.self) { option in
                let isSelected = novelPreferences.layout == option
                Button {
                    novelPreferences.layout = option
                } label: {
                    Text(option.title)
                        .font(ShioriMacGlass.controlFont(weight: isSelected ? .semibold : .medium))
                        .foregroundStyle(isSelected ? .primary : .secondary)
                        .padding(.horizontal, 12)
                        .frame(height: 27)
                        .background {
                            if isSelected {
                                Capsule().fill(isDark ? Color.white.opacity(0.18) : Color.black.opacity(0.10))
                            }
                        }
                        .contentShape(Capsule())
                }
                .buttonStyle(.plain)
            }
        }
        .padding(.horizontal, 3)
        .frame(height: ShioriMacGlass.controlHeight)

        if reduceTransparency {
            bar.background(ShioriMacPalette.cardSurface(for: systemColorScheme), in: Capsule())
        } else {
            bar.glassEffect(.regular.interactive(), in: Capsule())
        }
    }

    private var enhancementPillMenu: some View {
        let isEnhanced = enhancement != .init()
        return Menu {
            overrides.imageSettings(defaults: defaults)
        } label: {
            Text("画质增强")
                .shioriMacGlassPill(isEnhanced ? .tinted : .regular, horizontalPadding: 13)
        }
        .menuStyle(.borderlessButton)
        .menuIndicator(.hidden)
        .help("自动裁白边、对比度与锐化增强")
    }

    private var chapterMangaBookmarks: [ShioriBookmarkItem] {
        bookmarkStore.bookmarks(sourceID: origin.sourceID, bookKey: manga.key, chapterKey: chapter.key)
            .filter { $0.format == .cbz }
    }

    private var activeMangaPageBookmark: ShioriBookmarkItem? {
        guard let idx = pageIndex else { return nil }
        return bookmarkStore.hasPageBookmark(sourceID: origin.sourceID, bookKey: manga.key, chapterKey: chapter.key, page: idx)
    }

    private var currentLocalEditionVersion: Int? {
        if case .local(let playback) = origin {
            return playback.document.shioriEdition?.version
        }
        return nil
    }

    private func toggleCurrentMangaBookmark() {
        guard !policy.isPrivate, let idx = pageIndex, pages.indices.contains(idx) else { return }
        if let existing = activeMangaPageBookmark {
            bookmarkStore.remove(id: existing.id)
        } else {
            _ = bookmarkStore.add(
                sourceID: origin.sourceID,
                bookKey: manga.key,
                chapterKey: chapter.key,
                format: .cbz,
                page: idx,
                label: mangaBookmarkNoteDraft,
                editionVersion: currentLocalEditionVersion,
                isPrivate: policy.isPrivate
            )
            mangaBookmarkNoteDraft = ""
        }
    }

    private func jumpToMangaBookmarkPage(_ target: Int) {
        guard pages.indices.contains(target) else { return }
        isAutoScrolling = false
        if readingMode == .webtoon {
            pageIndex = target
            webtoonJumpRevision &+= 1
        } else {
            let pair = pagedLayout == .double || (pagedLayout == .automatic && (displayedSpread?.indices.count ?? 1) > 1)
            seekPage(target, pairPages: pair)
        }
    }

    @ViewBuilder
    private var mangaBookmarkControls: some View {
        let activeBM = activeMangaPageBookmark
        let list = chapterMangaBookmarks
        Button {
            toggleCurrentMangaBookmark()
        } label: {
            Label(activeBM != nil ? "已加书签" : "书签", systemImage: activeBM != nil ? "bookmark.fill" : "bookmark")
                .shioriMacGlassPill(activeBM != nil ? .prominent : .regular, horizontalPadding: 12)
        }
        .buttonStyle(.plain)
        .help("添加或移除当前页书签（⌘D）")

        if !list.isEmpty {
            Button {
                isAutoScrolling = false
                mangaBookmarkNoteDraft = activeBM?.label ?? ""
                showsBookmarksPopover.toggle()
            } label: {
                Text("\(list.count)")
                    .monospacedDigit()
                    .shioriMacGlassPill(.regular, horizontalPadding: 10)
            }
            .buttonStyle(.plain)
            .help("查看与跳转本话书签（\(list.count) 条）")
            .popover(isPresented: $showsBookmarksPopover, arrowEdge: .bottom) {
                mangaBookmarksPopover
            }
        }
    }

    private var mangaBookmarksPopover: some View {
        let list = chapterMangaBookmarks
        return VStack(alignment: .leading, spacing: 10) {
            HStack {
                Text("页面书签（\(list.count)）")
                    .font(.callout.weight(.semibold))
                Spacer()
                if let idx = pageIndex {
                    Text("当前第 \(idx + 1) 页")
                        .font(.callout)
                        .foregroundStyle(.secondary)
                }
            }
            if let activeBM = activeMangaPageBookmark {
                HStack(spacing: 8) {
                    TextField("为当前页书签添加备注", text: $mangaBookmarkNoteDraft)
                        .textFieldStyle(.plain)
                        .font(.callout)
                        .padding(.horizontal, 10)
                        .frame(height: ShioriMacGlass.controlHeight)
                        .glassEffect(.regular, in: Capsule())
                        .onSubmit {
                            bookmarkStore.updateLabel(id: activeBM.id, label: mangaBookmarkNoteDraft)
                        }
                    Button("保存") {
                        bookmarkStore.updateLabel(id: activeBM.id, label: mangaBookmarkNoteDraft)
                    }
                    .buttonStyle(.glassProminent)
                }
            }
            ScrollView {
                VStack(alignment: .leading, spacing: 8) {
                    ForEach(list) { bm in
                        HStack(spacing: 10) {
                            Button {
                                jumpToMangaBookmarkPage(bm.page)
                                showsBookmarksPopover = false
                            } label: {
                                VStack(alignment: .leading, spacing: 2) {
                                    Text(bm.label.isEmpty ? bm.displayLocator : "\(bm.displayLocator) · \(bm.label)")
                                        .font(.callout.weight(.medium))
                                        .foregroundStyle(bm.page == pageIndex ? Color.accentColor : Color.primary)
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

    @ViewBuilder
    private func bottomReaderDock(
        pageIndex: Int,
        visibleSpread: ClosedRange<Int>?,
        pairPages: Bool
    ) -> some View {
        let showsChapterStep = !isLocal && chapters.count > 1
        let activeScheme = defaults.background.scheme(following: systemColorScheme)

        GlassEffectContainer(spacing: 10) {
            HStack(spacing: 10) {
                if showsChapterStep {
                    chapterStepButton(
                        chapter: previousChapter,
                        title: "上一话",
                        systemImage: "chevron.backward"
                    )
                }

                if readingMode == .webtoon {
                    CommunityPageScrubber(
                        pageIndex: pageIndex,
                        pageCount: pages.count,
                        visibleSpread: pageIndex...pageIndex,
                        isRightToLeft: false,
                        onToggleOCR: {
                            isAutoScrolling = false
                            onToggleOCRInspector()
                        }
                    ) { target in
                        guard pages.indices.contains(target) else { return }
                        chromeInteractionNonce &+= 1
                        isAutoScrolling = false
                        self.pageIndex = target
                        webtoonJumpRevision &+= 1
                    }
                    .frame(maxWidth: 560)
                } else if let visibleSpread {
                    CommunityPageScrubber(
                        pageIndex: pageIndex,
                        pageCount: pages.count,
                        visibleSpread: visibleSpread,
                        isRightToLeft: readingMode == .rightToLeft,
                        onToggleOCR: {
                            isAutoScrolling = false
                            onToggleOCRInspector()
                        }
                    ) {
                        chromeInteractionNonce &+= 1
                        seekPage($0, pairPages: pairPages)
                    }
                    .frame(maxWidth: 560)

                    readerZoomControlPill(for: visibleSpread, activeScheme: activeScheme)
                }

                if showsChapterStep {
                    chapterStepButton(
                        chapter: nextChapter,
                        title: "下一话",
                        systemImage: "chevron.forward"
                    )
                }
            }
        }
    }

    private var shouldKeepToolsVisible: Bool {
        novel != nil
            || showsOCRInspector
            || showsBookmarksPopover
            || showsVocabulary
            || isHoveringTopChrome
            || isHoveringBottomChrome
            || needsReadingModeDetection
            || pages.isEmpty
    }

    private static let readerZoomSteps: [CGFloat] = [1.0, 1.25, 1.5, 2.0, 3.0, 4.0]

    private func currentSpreadZoomScale(for spread: ClosedRange<Int>) -> CGFloat {
        spread.compactMap { imageZooms[$0]?.scale }.max() ?? 1.0
    }

    private func applySpreadZoom(_ scale: CGFloat, for spread: ClosedRange<Int>) {
        chromeInteractionNonce &+= 1
        let clamped = min(max(scale, 1.0), 4.0)
        if clamped <= 1.01 {
            withAnimation(reduceMotion ? nil : .easeOut(duration: 0.16)) {
                imageZooms.removeAll()
            }
            return
        }
        clearTurns()
        withAnimation(reduceMotion ? nil : .easeOut(duration: 0.16)) {
            for idx in spread {
                imageZooms[idx] = CommunityImageZoom(scale: clamped, offset: .zero)
            }
        }
    }

    private func stepSpreadZoom(increasing: Bool, for spread: ClosedRange<Int>) {
        let current = currentSpreadZoomScale(for: spread)
        if increasing {
            let next = Self.readerZoomSteps.first(where: { $0 > current + 0.04 }) ?? 4.0
            applySpreadZoom(next, for: spread)
        } else {
            let next = Self.readerZoomSteps.last(where: { $0 < current - 0.04 }) ?? 1.0
            applySpreadZoom(next, for: spread)
        }
    }

    @ViewBuilder
    private func readerZoomControlPill(
        for spread: ClosedRange<Int>,
        activeScheme: ColorScheme
    ) -> some View {
        let scale = currentSpreadZoomScale(for: spread)
        let isZoomed = scale > 1.01
        let isDark = activeScheme == .dark
        let zoomLabel = isZoomed ? "\(Int((scale * 100).rounded()))%" : "适应"

        let pill = HStack(spacing: 6) {
            Button {
                stepSpreadZoom(increasing: false, for: spread)
            } label: {
                Image(systemName: "minus.magnifyingglass")
                    .font(ShioriMacGlass.controlFont(weight: .medium))
                    .frame(width: 26, height: 28)
                    .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .disabled(!isZoomed)
            .opacity(isZoomed ? 1 : 0.38)
            .accessibilityLabel("缩小页面")
            .help("缩小页面（⌘-）")
            .keyboardShortcut("-", modifiers: .command)

            Button {
                applySpreadZoom(isZoomed ? 1.0 : 1.5, for: spread)
            } label: {
                Text(zoomLabel)
                    .font(ShioriMacGlass.controlFont(weight: .semibold).monospacedDigit())
                    .frame(minWidth: 42, minHeight: 28)
                    .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .accessibilityLabel(isZoomed ? "恢复适应窗口（当前 \(zoomLabel)）" : "放大到 150%")
            .help(isZoomed ? "点击恢复适应窗口（⌘0）" : "点击放大到 150%，再次点击或按 ⌘0 恢复适应窗口")
            .keyboardShortcut("0", modifiers: .command)

            Button {
                stepSpreadZoom(increasing: true, for: spread)
            } label: {
                Image(systemName: "plus.magnifyingglass")
                    .font(ShioriMacGlass.controlFont(weight: .medium))
                    .frame(width: 26, height: 28)
                    .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .disabled(scale >= 3.99)
            .opacity(scale >= 3.99 ? 0.38 : 1)
            .accessibilityLabel("放大页面")
            .help("放大页面（⌘+）")
            .keyboardShortcut("+", modifiers: .command)
        }
        .foregroundStyle(.primary)
        .padding(.horizontal, 12)
        .frame(height: 44)
        .fixedSize(horizontal: true, vertical: false)
        .contentShape(Capsule())

        if reduceTransparency {
            pill
                .background(ShioriMacPalette.cardSurface(for: activeScheme), in: Capsule())
                .overlay {
                    Capsule().strokeBorder(
                        ShioriMacPalette.cardBorder(for: activeScheme, contrast: colorSchemeContrast),
                        lineWidth: colorSchemeContrast == .increased ? 1.25 : 0.75
                    )
                }
                .shadow(color: .black.opacity(isDark ? 0.55 : 0.14), radius: 18, y: 8)
        } else {
            pill
                .glassEffect(.regular, in: Capsule())
                .overlay {
                    if colorSchemeContrast == .increased {
                        Capsule().strokeBorder(
                            ShioriMacPalette.cardBorder(for: activeScheme, contrast: .increased),
                            lineWidth: 1
                        )
                    }
                }
                .shadow(color: .black.opacity(isDark ? 0.45 : 0.12), radius: 18, y: 8)
        }
    }

    private func chapterStepButton(
        chapter target: AidokuMacRunner.Chapter?,
        title: String,
        systemImage: String
    ) -> some View {
        Button {
            if let target { selectChapter(target) }
        } label: {
            Label(title, systemImage: systemImage)
                .labelStyle(.iconOnly)
                .shioriMacGlassCircle(size: ShioriMacGlass.controlHeight)
        }
        .buttonStyle(.plain)
        .disabled(target == nil)
        .opacity(target == nil ? 0.38 : 1)
        .help(target.map { "\(title)：\($0.communityDisplayTitle)" } ?? "没有\(title)")
    }

    private var novelReaderSettings: some View {
        Menu {
            Picker("分页栏数", selection: novelPreferences.$columns) {
                ForEach(CommunityNovelBookLayout.Columns.allCases, id: \.self) { columns in
                    Text(columns.title).tag(columns)
                }
            }
            .disabled(novelPreferences.layout != .paged)
            Picker("阅读背景", selection: novelPreferences.$theme) {
                ForEach(CommunityNovelPreferences.Theme.allCases, id: \.self) { theme in
                    Text(theme.title).tag(theme)
                }
            }
        } label: {
            Text("排版设置")
                .shioriMacGlassPill(.regular, horizontalPadding: 13)
        }
        .menuStyle(.borderlessButton)
        .menuIndicator(.hidden)
        .help("小说显示设置")
    }

    private var chapterHeadingTitle: String {
        if let number = chapter.chapterNumber { return "第 \(number.formatted()) 话" }
        if let volume = chapter.volumeNumber { return "第 \(volume.formatted()) 卷" }
        return chapter.communityDisplayTitle
    }

    private func readerButton(_ title: String, systemImage: String, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            Label(title, systemImage: systemImage)
                .labelStyle(.iconOnly)
                .shioriMacGlassCircle(size: ShioriMacGlass.controlHeight)
        }
        .buttonStyle(.plain)
        .help(title)
    }

    private var moreReaderOptionsMenu: some View {
        Menu {
            Picker("翻页方向与模式", selection: overrides.$mode) {
                Text("跟随全局（\(defaults.mode.title)）").tag(nil as CommunityMangaPreferences.ReadingMode?)
                ForEach(CommunityMangaPreferences.ReadingMode.allCases, id: \.self) { mode in
                    Text(mode.title).tag(Optional(mode))
                }
            }

            Picker("漫画背景（全局）", selection: defaults.$background) {
                ForEach(CommunityMangaPreferences.ReadingBackground.allCases, id: \.self) { background in
                    Text(background.title).tag(background)
                }
            }

            if readingMode == .webtoon {
                Section("条漫 · 全局设置") {
                    Toggle("两侧留白（Pillarbox）", isOn: webtoonPreferences.$pillarbox)
                    Toggle("自动滚动", isOn: webtoonPreferences.$autoScroll)
                    if webtoonPreferences.autoScroll {
                        Picker("自动滚动速度", selection: webtoonPreferences.$autoScrollSpeed) {
                            ForEach(CommunityWebtoonAutoScroll.speedRange, id: \.self) { speed in
                                Text(speed.formatted()).tag(speed)
                            }
                        }
                    }
                }
            } else {
                Picker("分页布局", selection: overrides.$layout) {
                    Text("跟随全局（\(defaults.layout.title)）").tag(nil as CommunityMangaPreferences.PagedLayout?)
                    ForEach(CommunityMangaPreferences.PagedLayout.allCases, id: \.self) { layout in
                        Text(layout.title).tag(Optional(layout))
                    }
                }
                Picker("首页单独展示", selection: overrides.$firstPageAlone) {
                    let global = defaults.firstPageAlone ? "开" : "关"
                    Text("跟随全局（\(global)）").tag(nil as Bool?)
                    Text("开").tag(Optional(true))
                    Text("关").tag(Optional(false))
                }
                Picker("左右间距", selection: overrides.$horizontalSpacing) {
                    let global = CommunityMangaPreferences.horizontalSpacingLabel(defaults.horizontalSpacing)
                    Text("跟随全局（\(global)）").tag(nil as Int?)
                    ForEach(CommunityMangaPreferences.horizontalSpacingOptions(including: overrides.horizontalSpacing), id: \.self) { value in
                        Text(CommunityMangaPreferences.horizontalSpacingLabel(value)).tag(Optional(value))
                    }
                }
            }

            Divider()

            Button("生词与笔记", systemImage: "text.book.closed") {
                isAutoScrolling = false
                showsVocabulary = true
            }

            if case .local(let local) = origin {
                if !local.document.managed, local.shelfID.map(localShelf.contains) != true, pageIndex != nil {
                    Button("加入本地书库", systemImage: "bookmark") {
                        do { try localShelf.addWhileReading(local) }
                        catch { localShelfError = "未能加入书库：\(error.localizedDescription)" }
                    }
                }
            } else {
                Button("作品简介", systemImage: "info.circle", action: onShowSynopsis)
            }

            if !overrides.isEmpty {
                Divider()
                Button("恢复本作品为全局设置", systemImage: "arrow.counterclockwise", action: overrides.reset)
            }
        } label: {
            Label("更多阅读设置", systemImage: "ellipsis")
                .labelStyle(.iconOnly)
                .shioriMacGlassCircle(size: ShioriMacGlass.controlHeight)
        }
        .menuStyle(.borderlessButton)
        .menuIndicator(.hidden)
        .help("本作品阅读设置、左右间距、生词本与作品简介")
    }

    private var isLocal: Bool {
        if case .local = origin { return true }
        return false
    }

    private var isOnline: Bool {
        if case .online = origin { return true }
        return false
    }

    private func preloadWindow(for spread: ClosedRange<Int>?) -> CommunityReaderPreloader.Window? {
        guard isOnline, novel == nil else { return nil }
        let visible = readingMode == .webtoon ? webtoonVisibleRange : (displayedSpread?.indices == spread ? spread : nil)
        guard let visible else { return nil }
        return .init(visible: visible, count: min(max(defaults.pagesToPreload, 1), 10))
    }

    private var nextChapter: AidokuMacRunner.Chapter? {
        guard let index = chapters.firstIndex(where: { $0.key == chapter.key }) else { return nil }
        // Source order is newest first, and forward reading walks it in reverse.
        return chapters.prefix(index).reversed().first { !$0.locked }
    }

    private var previousChapter: AidokuMacRunner.Chapter? {
        guard let index = chapters.firstIndex(where: { $0.key == chapter.key }) else { return nil }
        return chapters.dropFirst(index + 1).first { !$0.locked }
    }

    private var webtoonSuccessor: CommunityWebtoonView.Successor? {
        guard let nextChapter else { return nil }
        return CommunityWebtoonView.Successor(title: nextChapter.communityDisplayTitle) {
            switch originForChapter(nextChapter) {
            case .online(let loaded):
                return try await preloader.webtoonPreview(after: chapter.key, source: loaded.source, manga: manga, next: nextChapter)
            case .downloaded(let copy):
                try Task.checkCancellation()
                guard let first = copy.pageKinds.first else { throw CocoaError(.fileReadCorruptFile) }
                guard first == .png else { return .openSeparately }
                let folder = try CommunityDownloads.folder(for: copy.folderID)
                guard CommunityOfflineChapters.containsEveryPage(copy.pageFiles(in: folder)),
                      case .image(let image) = try first.read(from: first.file(in: folder, at: 0)),
                      image.size.width > 0, image.size.height > 0 else { throw CocoaError(.fileReadCorruptFile) }
                return .opening(.init(chapterKey: nextChapter.key, location: .downloaded(folderID: copy.folderID, folder: folder), image: image))
            case .local:
                return .openSeparately
            }
        }
    }

    private func selectNextChapter(_ entry: CommunityReaderChapterEntry = .resume, handoff: CommunityReaderChapterHandoff? = nil) {
        if let nextChapter { selectChapter(nextChapter, entry: entry, handoff: handoff) }
    }

    private func selectChapter(
        _ item: AidokuMacRunner.Chapter, entry: CommunityReaderChapterEntry = .resume, handoff: CommunityReaderChapterHandoff? = nil
    ) {
        guard !item.locked, item.key != chapter.key else { return }
        onSelectChapter(item, entry, handoff)
    }

    @discardableResult
    private func advanceSinglePageChapter(grip: CommunityMangaCurlGeometry.Grip = .centered) -> Bool {
        guard pages.count == 1, let nextChapter, let displayedSpread, displayedSpread.indices == 0...0,
              case .success(.image(let image))? = displayedSpread.presentedPage(at: 0) else { return false }
        let handoff: CommunityReaderChapterHandoff? = if let turnStyle, imageZooms.isEmpty, activeTurn == nil {
            .manga(.init(image: image, style: turnStyle, rightToLeft: readingMode == .rightToLeft, grip: grip))
        } else {
            nil
        }
        selectChapter(nextChapter, handoff: handoff)
        return true
    }

    private func usesDoublePages(in size: CGSize) -> Bool {
        switch pagedLayout {
        case .single: false
        case .double: true
        case .automatic: size.width >= 600 && size.width > size.height
        }
    }

    private func spread(containing index: Int, pairPages: Bool) -> ClosedRange<Int> {
        CommunityMangaLayoutRules.spread(
            containing: index, pageCount: pages.count, pairPages: pairPages,
            singlePages: singlePageOverrides.union(widePages), firstPageAlone: firstPageAlone
        )
    }

    private func setSinglePage(_ index: Int, enabled: Bool) {
        guard pages.indices.contains(index) else { return }
        clearTurns()
        if enabled {
            singlePageOverrides.insert(index)
        } else {
            singlePageOverrides.remove(index)
        }
        policy.record { progress.saveSinglePageOverrides(singlePageOverrides) }
        // Keep the clicked page visible, including when it was the second page of a spread.
        pageIndex = index
        pagedFocusRequest &+= 1
    }

    private func setPageRotation(_ rotation: CommunityPageRotation, for index: Int) {
        guard let visible = displayedSpread, visible.indices.contains(index),
              case .success(.image)? = visible.content[index] else { return }
        clearTurns()
        pendingChapterTurn = nil
        imageZooms[index] = nil
        pageRotations[index] = rotation == .original ? nil : rotation
        policy.record { progress.savePageRotation(rotation, at: index) }
        pagedFocusRequest &+= 1
    }

    private func rotationMenu(for index: Int) -> some View {
        let current = pageRotations[index] ?? .original
        return Menu("旋转此页", systemImage: "rotate.right") {
            Button("顺时针旋转 90°", systemImage: "rotate.right") {
                setPageRotation(current.turnedClockwise, for: index)
            }
            Button("逆时针旋转 90°", systemImage: "rotate.left") {
                setPageRotation(current.turnedCounterclockwise, for: index)
            }
            Button("恢复原方向", systemImage: "arrow.counterclockwise") {
                setPageRotation(.original, for: index)
            }
            .disabled(current == .original)
        }
    }

    private func pageLabel(for spread: ClosedRange<Int>) -> String {
        let first = spread.lowerBound + 1
        let last = spread.upperBound + 1
        return first == last ? "\(first) / \(pages.count)" : "\(first)–\(last) / \(pages.count)"
    }

    private func destination(from visibleSpread: ClosedRange<Int>, by offset: Int) -> Int {
        offset > 0 ? visibleSpread.upperBound + 1 : visibleSpread.lowerBound - 1
    }

    private func turnPage(from visibleSpread: ClosedRange<Int>, pairPages: Bool, by offset: Int) {
        guard pendingTurn == nil, activeTurn == nil else { return }
        let index = destination(from: visibleSpread, by: offset)
        guard pages.indices.contains(index) else {
            advanceFromPagedEnd(visibleSpread, by: offset)
            return
        }
        pendingChapterTurn = nil
        let target = spread(containing: index, pairPages: pairPages)
        clearTurns()
        if imageZooms.isEmpty, let turnStyle, let displayedSpread, displayedSpread.indices == visibleSpread,
           displayedSpread.hasAllImages {
            pendingTurn = CommunityMangaTurn(
                from: visibleSpread, to: target, rightToLeft: readingMode == .rightToLeft, style: turnStyle
            )
        }
        // The actual adjacent page remains the anchor if decoding later changes the pairing.
        pageIndex = index
    }

    private func advanceFromPagedEnd(_ visibleSpread: ClosedRange<Int>, by offset: Int) {
        guard let displayedSpread, displayedSpread.indices == visibleSpread,
              CommunityMangaTurnInput.canAdvanceChapter(from: visibleSpread, pageCount: pages.count, offset: offset,
                isLoaded: visibleSpread.allSatisfy { if case .success? = displayedSpread.content[$0] { true } else { false } })
        else { return }
        if !advanceSinglePageChapter() { selectNextChapter() }
    }

    private func clearTurns() {
        pendingTurn = nil
        activeTurn = nil
        pageDrag = nil
    }

    private func seekPage(_ index: Int, pairPages: Bool) {
        guard pages.indices.contains(index) else { return }
        clearTurns()
        if pageIndex != index {
            pendingChapterTurn = nil
            pageIndex = index
            // Seeking within the displayed spread doesn't restart its load task.
            if let displayedSpread, displayedSpread.indices == spread(containing: index, pairPages: pairPages) {
                recordDisplayedSpread(displayedSpread, at: index)
            }
        }
        pagedFocusRequest &+= 1
    }

    private func pagedContent(_ indices: ClosedRange<Int>, pairPages: Bool) -> some View {
        let request = SpreadRequest(pages: indices, retry: spreadRetry, rotations: rotations(in: indices), enhancement: enhancement)
        return GeometryReader { viewport in
            if let displayedSpread, displayedSpread.indices == indices {
                spreadPages(displayedSpread, pairPages: pairPages, interactive: true)
                    .simultaneousGesture(pageDragGesture(from: displayedSpread, pairPages: pairPages, viewport: viewport.size),
                                         including: displayedSpread.hasAllImages && imageZooms.isEmpty ? .all : .subviews)
                    .overlay {
                        if let drag = pageDrag, drag.plan.from == indices, drag.plan.style == turnStyle, let incoming = drag.incoming {
                            turnSurface(drag.plan, from: displayedSpread, to: incoming,
                                        progress: drag.progress, grip: drag.grip, pairPages: pairPages)
                        } else if let turn = activeTurn, turn.plan.to == indices, turn.plan.style == turnStyle {
                            completedTurn(turn, incoming: displayedSpread, pairPages: pairPages)
                        }
                    }
            } else {
                ZStack {
                    if let pendingTurn, pendingTurn.to == indices, pendingTurn.style == turnStyle,
                       let displayedSpread, displayedSpread.indices == pendingTurn.from {
                        spreadPages(displayedSpread, pairPages: pairPages)
                            .allowsHitTesting(false)
                            .accessibilityHidden(true)
                        readerStatusCapsule {
                            ProgressView("正在加载 \(pageLabel(for: indices))…")
                                .controlSize(.small)
                        }
                    } else {
                        chapterLoading { ProgressView("正在加载 \(pageLabel(for: indices))…") }
                    }
                }
                .frame(maxWidth: .infinity, maxHeight: .infinity)
                .contentShape(Rectangle())
                .gesture(SpatialTapGesture().onEnded { tap in
                    contentClicked(at: tap.location.x, viewport: viewport.size, indices: indices, pairPages: pairPages)
                })
            }
        }
        .background(alignment: .topLeading) {
            CommunityReaderKeyInput(focusRequest: pagedFocusRequest) { event in
                handlePagedKey(event, indices: indices, pairPages: pairPages)
            }
            .frame(width: 1, height: 1)
            .accessibilityHidden(true)
        }
        .task(id: request) {
            await showSpread(request, pairPages: pairPages)
        }
    }

    private func handlePagedKey(
        _ event: NSEvent,
        indices: ClosedRange<Int>,
        pairPages: Bool
    ) -> Bool {
        guard let motion = CommunityReaderKeyboard.motion(for: event) else { return false }
        // Holding a key must not start a stream of chapter-page requests.
        if event.isARepeat { return true }

        let offset = switch motion {
        case .left: leadingPageOffset
        case .right: -leadingPageOffset
        case .up, .screenUp: -1
        case .down, .screenDown: 1
        }
        turnPage(from: indices, pairPages: pairPages, by: offset)
        return true
    }

    private func completedTurn(_ turn: ActiveTurn, incoming: DisplayedSpread, pairPages: Bool) -> some View {
        let duration = switch turn.plan.style {
        case .slide: 0.22
        case .pageFlip: 0.42
        }
        return CommunityPageTurnPlayback(from: turn.startingProgress, to: 1, duration: duration) {
            if activeTurn?.id == turn.id { activeTurn = nil }
        } surface: { fraction in
            turnSurface(turn.plan, from: turn.outgoing, to: incoming, progress: fraction,
                        grip: turn.grip, pairPages: pairPages)
        }
        .id(turn.id)
    }

    private func turnSurface(
        _ plan: CommunityMangaTurn, from outgoing: DisplayedSpread, to incoming: DisplayedSpread,
        progress: CGFloat, grip: CommunityMangaCurlGeometry.Grip, pairPages: Bool
    ) -> some View {
        let rightToLeft = readingMode == .rightToLeft
        let curl: CommunityPageCurlSurface.Pages? = if plan.style == .pageFlip,
                                                        let oldPages = outgoing.imagesInDisplayOrder(rightToLeft: rightToLeft),
                                                        let newPages = incoming.imagesInDisplayOrder(rightToLeft: rightToLeft) {
            .init(outgoing: oldPages, incoming: newPages)
        } else {
            nil
        }
        return CommunityMangaTurnSurface(
            turn: plan, curlPages: curl, grip: grip,
            outgoing: spreadPages(outgoing, pairPages: pairPages), incoming: spreadPages(incoming, pairPages: pairPages),
            progress: progress, paperColor: mangaPaperColor, horizontalMargin: horizontalSpacing
        )
    }

    private func spreadPages(_ displayed: DisplayedSpread, pairPages: Bool, interactive: Bool = false) -> some View {
        let indices = displayed.displayOrder(rightToLeft: readingMode == .rightToLeft)
        return GeometryReader { geometry in
            let widths = CommunityMangaSpreadLayout.columnWidths(
                viewportWidth: geometry.size.width, pageCount: indices.count, displayScale: displayScale
            )
            let inset = CommunityMangaSpreadLayout.clampedHorizontalMargin(
                horizontalSpacing, forColumnWidth: widths.min() ?? geometry.size.width
            )
            HStack(spacing: 0) {
                ForEach(indices, id: \.self) { index in
                    let isLeft = index == indices.first
                    let width = widths[isLeft ? 0 : 1]
                    let side: Alignment = indices.count == 1 ? .center : (isLeft ? .trailing : .leading)
                    let page = displayed.presentedPage(at: index)
                    let onClick: (CGPoint) -> Void = { point in
                        let x = (isLeft ? 0 : widths[0]) + point.x
                        contentClicked(at: x, viewport: geometry.size, indices: displayed.indices, pairPages: pairPages)
                    }
                    if interactive, case .success(.image(let image))? = page {
                        CommunityZoomableImage(
                            image: image,
                            zoom: zoomBinding(for: index),
                            alignment: side,
                            horizontalMargin: inset,
                            onClick: onClick
                        )
                            .frame(width: width, height: geometry.size.height)
                            .contextMenu {
                                if case .success(.image(let original))? = displayed.exportPage(at: index) {
                                    CommunityPageOCRButton(image: original, pageNumber: index + 1)
                                    CommunitySavePageImageButton(image: original, pageNumber: index + 1)
                                }
                                Divider()
                                rotationMenu(for: index)
                                if pairPages {
                                    Divider()
                                    singlePageMenu(for: index)
                                }
                            }
                    } else {
                        spreadPage(page)
                            .padding(.horizontal, inset)
                            .frame(width: width, height: geometry.size.height, alignment: side)
                            .contentShape(Rectangle())
                            .gesture(SpatialTapGesture().onEnded { onClick($0.location) },
                                     including: interactive && allowsContentClick(page) ? .all : .subviews)
                    }
                }
            }
            // The reading mode, not the system language, sets the physical page order.
            .environment(\.layoutDirection, .leftToRight)
            .overlay {
                if indices.count == 2, imageZooms.isEmpty {
                    let bounds = readingBounds(for: displayed, viewport: geometry.size)
                    if bounds.height > 20 {
                        LinearGradient(
                            stops: [
                                .init(color: .clear, location: 0.0),
                                .init(color: .black.opacity(0.24), location: 0.48),
                                .init(color: .black.opacity(0.32), location: 0.50),
                                .init(color: .black.opacity(0.20), location: 0.52),
                                .init(color: .clear, location: 1.0)
                            ],
                            startPoint: .leading,
                            endPoint: .trailing
                        )
                        .frame(
                            width: CommunityMangaSpreadLayout.spineShadowWidth(forHorizontalMargin: inset),
                            height: bounds.height
                        )
                        .position(x: widths[0], y: bounds.midY)
                        .allowsHitTesting(false)
                        .accessibilityHidden(true)
                    }
                }
            }
        }
    }

    private func zoomBinding(for index: Int) -> Binding<CommunityImageZoom> {
        Binding {
            imageZooms[index] ?? CommunityImageZoom()
        } set: { value in
            if value.isZoomed {
                if imageZooms[index] == nil { clearTurns() }
                imageZooms[index] = value
            } else {
                imageZooms[index] = nil
            }
        }
    }

    private func readingBounds(for spread: DisplayedSpread?, viewport: CGSize) -> CGRect {
        if let images = spread?.imagesInDisplayOrder(rightToLeft: readingMode == .rightToLeft),
           let layout = CommunityMangaSpreadLayout(
            sizes: images.map(\.size),
            viewport: viewport,
            displayScale: displayScale,
            horizontalMargin: horizontalSpacing
           ) {
            return layout.bounds
        }
        return CGRect(origin: .zero, size: viewport)
    }

    private func contentClicked(at x: CGFloat, viewport: CGSize, indices: ClosedRange<Int>, pairPages: Bool) {
        guard viewport.width > 0, pageDrag == nil else { return }
        guard imageZooms.isEmpty else { onToggleTools(); return }
        let matching = displayedSpread?.indices == indices ? displayedSpread : nil
        let bounds = readingBounds(for: matching, viewport: viewport)
        pagedFocusRequest &+= 1
        if let side = CommunityMangaTurnInput.clickSide(at: x, in: bounds) {
            turnPage(from: indices, pairPages: pairPages, by: side.pageOffset(rightToLeft: readingMode == .rightToLeft))
        } else {
            onToggleTools()
        }
    }

    private func pageDragGesture(from outgoing: DisplayedSpread, pairPages: Bool, viewport: CGSize) -> some Gesture {
        DragGesture(minimumDistance: 10)
            .updating($isDraggingPage) { _, state, _ in state = true }
            .onChanged { value in
                updateDrag(value, from: outgoing, pairPages: pairPages, viewport: viewport)
            }
            .onEnded { value in
                endDrag(value, from: outgoing, pairPages: pairPages, viewport: viewport)
            }
    }

    private func updateDrag(_ value: DragGesture.Value, from outgoing: DisplayedSpread, pairPages: Bool, viewport: CGSize) {
        let translation = value.translation
        if pageDrag == nil {
            guard activeTurn == nil, outgoing.hasAllImages,
                  let side = CommunityMangaTurnInput.dragSide(horizontal: translation.width, vertical: translation.height) else { return }
            let rightToLeft = readingMode == .rightToLeft
            let index = destination(from: outgoing.indices, by: side.pageOffset(rightToLeft: rightToLeft))
            guard pages.indices.contains(index) else { return }
            let target = spread(containing: index, pairPages: pairPages)
            guard let plan = CommunityMangaTurn(from: outgoing.indices, to: target, rightToLeft: rightToLeft,
                                               style: turnStyle ?? .slide) else { return }
            let artwork = readingBounds(for: outgoing, viewport: viewport)
            let width = turnStyle == .slide ? viewport.width : artwork.width
            pageDrag = PageDrag(side: side, plan: plan, width: width, artwork: artwork)
        }
        guard var drag = pageDrag, drag.plan.from == outgoing.indices, !drag.returning else { return }
        drag.progress = CommunityMangaTurnInput.dragProgress(horizontal: translation.width, width: drag.width, from: drag.side)
        if drag.plan.style == .pageFlip {
            drag.grip = .init(startY: value.startLocation.y, translationY: translation.height, in: drag.artwork)
        }
        pageDrag = drag
    }

    private func loadDragPreview(_ drag: PageDrag) async {
        guard drag.plan.style == turnStyle, pageDrag?.id == drag.id else { return }
        var content: [Int: Result<CommunityReaderPage, Error>] = [:]
        for index in drag.plan.to {
            guard !Task.isCancelled, pages.indices.contains(index), pages[index].isImagePage,
                  let page = try? await loadPage(at: index), case .image = page else { return }
            content[index] = .success(page)
        }
        guard !Task.isCancelled, pageDrag?.id == drag.id, pageDrag?.returning == false else { return }
        // A wide page should never appear as half of a spread, even in a drag preview.
        guard drag.plan.to.count == 1 || widePageIndices(in: content).isEmpty else { return }
        let requested = rotations(in: drag.plan.to)
        let incoming = await presentedSpread(indices: drag.plan.to, content: content, rotations: requested)
        guard !Task.isCancelled, pageDrag?.id == drag.id, pageDrag?.returning == false,
              requested == rotations(in: drag.plan.to) else { return }
        pageDrag?.incoming = incoming
    }

    private func endDrag(_ value: DragGesture.Value, from outgoing: DisplayedSpread, pairPages: Bool, viewport: CGSize) {
        guard let drag = pageDrag else {
            if pages.count == 1, outgoing.indices == 0...0, imageZooms.isEmpty, activeTurn == nil,
               let side = CommunityMangaTurnInput.dragSide(horizontal: value.translation.width, vertical: value.translation.height),
               side.pageOffset(rightToLeft: readingMode == .rightToLeft) > 0 {
                let artwork = readingBounds(for: outgoing, viewport: viewport)
                let width = turnStyle == .slide ? viewport.width : artwork.width
                if CommunityMangaTurnInput.commitsDrag(horizontal: value.translation.width,
                    predicted: value.predictedEndTranslation.width, width: width, from: side) {
                    let grip = CommunityMangaCurlGeometry.Grip(startY: value.startLocation.y,
                                                               translationY: value.translation.height, in: artwork)
                    advanceSinglePageChapter(grip: grip)
                }
            }
            return
        }
        guard drag.plan.from == outgoing.indices, !drag.returning else { return }
        guard CommunityMangaTurnInput.commitsDrag(horizontal: value.translation.width, predicted: value.predictedEndTranslation.width,
                                                  width: drag.width, from: drag.side) else {
            returnDrag(drag.id)
            return
        }
        pagedFocusRequest &+= 1
        guard let incoming = drag.incoming, drag.plan.style == turnStyle else {
            // If the preview wasn't ready, perform the usual load and animate only when it succeeds.
            turnPage(from: outgoing.indices, pairPages: pairPages, by: drag.side.pageOffset(rightToLeft: readingMode == .rightToLeft))
            return
        }
        clearTurns()
        let adjacent = destination(from: outgoing.indices, by: drag.side.pageOffset(rightToLeft: readingMode == .rightToLeft))
        let index = incoming.indices.contains(adjacent) ? adjacent : incoming.indices.lowerBound
        widePages.formUnion(widePageIndices(in: incoming.content))
        activeTurn = ActiveTurn(plan: drag.plan, outgoing: outgoing, startingProgress: drag.progress, grip: drag.grip)
        pageIndex = index
        displayedSpread = incoming
        recordDisplayedSpread(incoming, at: index)
    }

    private func returnDrag(_ id: UUID) {
        guard let drag = pageDrag, drag.id == id, !drag.returning else { return }
        guard drag.incoming != nil, drag.progress > 0 else {
            pageDrag = nil
            return
        }
        pageDrag?.returning = true
        withAnimation(.easeOut(duration: 0.16), completionCriteria: .removed) {
            pageDrag?.progress = 0
        } completion: {
            if pageDrag?.id == id { pageDrag = nil }
        }
    }

    private func allowsContentClick(_ page: Result<CommunityReaderPage, Error>?) -> Bool {
        if case .failure? = page { return false } // Keep the retry button independent of chrome.
        return true
    }

    @ViewBuilder
    private func singlePageMenu(for index: Int) -> some View {
        if singlePageOverrides.contains(index) {
            Button("取消单页展示", systemImage: "rectangle.portrait.slash") {
                setSinglePage(index, enabled: false)
            }
        } else if widePages.contains(index) {
            Button("宽图自动单页") { }
                .disabled(true)
        } else if firstPageAlone && index == 0 {
            Button("首页单独展示已开启") { }
                .disabled(true)
        } else {
            Button("设为单页", systemImage: "rectangle.portrait") {
                setSinglePage(index, enabled: true)
            }
        }
    }

    @ViewBuilder
    private func spreadPage(_ page: Result<CommunityReaderPage, Error>?) -> some View {
        switch page {
        case .success(.image(let image)):
            Image(nsImage: image).resizable().scaledToFit()
        case .success(.text(let text)):
            Text(text).foregroundStyle(.secondary)
        case .failure(let error):
            VStack(spacing: 12) {
                Text(error.localizedDescription)
                    .font(ShioriMacGlass.controlFont(weight: .regular))
                    .foregroundStyle(.secondary)
                Button {
                    spreadRetry += 1
                } label: {
                    Label("重试", systemImage: "arrow.clockwise")
                        .shioriMacGlassPill(.prominent)
                }
                .buttonStyle(.plain)
            }
            .multilineTextAlignment(.center)
            .padding(24)
            .frame(maxWidth: .infinity, maxHeight: .infinity)
        case nil:
            ProgressView()
        }
    }

    private func loadPages() async {
        if loadedFromBridge {
            singlePageOverrides = progress.singlePageOverrides.filter { pages.indices.contains($0) }
            return
        }
        do {
            let list: [PageLocation]
            switch origin {
            case .online(let loaded):
                guard !chapter.locked else {
                    isAutoScrolling = false
                    status = "此章节已锁定。"
                    return
                }
                let online = try await preloader.chapterPages(source: loaded.source, manga: manga, chapter: chapter)
                list = online.map { .online($0, loaded.source) }
            case .downloaded(let download):
                let folder = try CommunityDownloads.folder(for: download.folderID)
                guard CommunityOfflineChapters.containsEveryPage(download.pageFiles(in: folder)) else {
                    pendingChapterTurn = nil
                    isAutoScrolling = false
                    status = "本话下载不完整，请删除后重新下载。"
                    return
                }
                list = Self.downloadLocations(download, in: folder)
            case .local(let local):
                if let text = local.document.novelText {
                    guard !Task.isCancelled else { return }
                    isAutoScrolling = false
                    novel = text
                    return
                }
                list = (0..<local.document.pageCount).map(PageLocation.local)
            }
            guard !Task.isCancelled else { return }

            clearTurns()
            displayedSpread = nil
            pages = list
            hasImagePageList = !list.isEmpty && list.allSatisfy(\.isImagePage)
            guard !list.isEmpty else {
                pendingChapterTurn = nil
                isAutoScrolling = false
                status = "图源没有返回页面。"
                return
            }

            if list.allSatisfy(\.isText) {
                pendingChapterTurn = nil
                isAutoScrolling = false
                try loadNovel(list)
                return
            }

            singlePageOverrides = progress.singlePageOverrides.filter { list.indices.contains($0) }
            if case .local(let local) = origin {
                pageIndex = LocalComicReadingPosition.resume(url: local.document.url, shelfID: local.shelfID, pageCount: list.count)
            } else {
                pageIndex = chapterEntry.usesSavedPosition || readingMode != .webtoon ? progress.resumePageIndex(
                    pageCount: list.count, allowsImportedResume: hasImagePageList
                ) : 0
            }
        } catch {
            guard !Task.isCancelled else { return }
            pendingChapterTurn = nil
            isAutoScrolling = false
            status = "加载章节失败：\(error.localizedDescription)"
        }
    }

    private func loadNovel(_ locations: [PageLocation]) throws {
        let parts = try locations.map { location -> String in
            switch location {
            case .online(let page, _):
                if case .text(let text) = page.content { return text }
                throw CocoaError(.fileReadCorruptFile)
            case .downloaded(let file, _):
                return try String(contentsOf: file, encoding: .utf8)
            case .local:
                throw CocoaError(.fileReadCorruptFile)
            }
        }
        let string = parts.joined(separator: "\n\n").trimmingCharacters(in: .whitespacesAndNewlines)
        guard !string.isEmpty else {
            status = "图源没有返回小说正文。"
            return
        }
        novel = string
    }

    private func recordNovelPosition(_ offset: Int, _ reachedEnd: Bool) {
        guard policy.recordsActivity else { return }
        if case .local(let local) = origin {
            let entry = local.shelfID.flatMap { id in localShelf.entries.first { $0.id == id } }
            guard !local.document.managed || entry != nil else { return }
            LocalComicReadingPosition.recordText(
                offset,
                url: local.document.url,
                shelfID: entry?.id,
                groupID: entry?.groupID,
                edition: local.document.shioriEdition
            )
            return
        }
        progress.recordTextPosition(offset, reachedEnd: reachedEnd)
        if reachedEnd {
            ReadingTrackerDispatch.finished(sourceID: origin.sourceID, mangaKey: manga.key, chapter: chapter, policy: policy)
        }
        if !didRecordNovelHistory, let mangaEntry {
            didRecordNovelHistory = true
            history.record(manga: mangaEntry, chapter: chapter)
        }
    }

    private func detectReadingMode() async {
        guard needsReadingModeDetection else { return }
        let sampleIndices = Array(pages.indices.lazy.filter { pages[$0].isImagePage }.prefix(CommunityMangaLayoutRules.sampleLimit))
        var sizes: [CGSize] = []
        var sampledWidePages: Set<Int> = []
        var opening: (Int, CommunityReaderPage)?
        for index in sampleIndices {
            guard !Task.isCancelled, needsReadingModeDetection else { return }
            guard let page = try? await loadPage(at: index), case .image(let image) = page else { continue }
            if index == pageIndex { opening = (index, page) }
            sizes.append(image.size)
            if CommunityMangaLayoutRules.isWidePage(image.size) { sampledWidePages.insert(index) }
            if CommunityMangaLayoutRules.isVeryTallPage(image.size)
                || (sizes.count >= 2 && CommunityMangaLayoutRules.detectMode(in: sizes) == .webtoon) { break }
        }
        guard !Task.isCancelled, needsReadingModeDetection else { return }
        if let opening { modeSample = (index: opening.0, page: opening.1) }
        widePages.formUnion(sampledWidePages)
        detectedReadingMode = CommunityMangaLayoutRules.detectMode(in: sizes)
    }

    private func widePageIndices(in content: [Int: Result<CommunityReaderPage, Error>]) -> Set<Int> {
        Set(content.compactMap { index, page in
            guard case .success(.image(let image)) = page, CommunityMangaLayoutRules.isWidePage(image.size) else { return nil }
            return index
        })
    }

    private func rotations(in indices: ClosedRange<Int>) -> [Int: CommunityPageRotation] {
        pageRotations.filter { indices.contains($0.key) }
    }

    private func presentedSpread(
        indices: ClosedRange<Int>, content: [Int: Result<CommunityReaderPage, Error>],
        rotations: [Int: CommunityPageRotation], reusing previous: DisplayedSpread? = nil
    ) async -> DisplayedSpread {
        let recipe = enhancement
        var images: [Int: NSImage] = [:]
        for (index, rotation) in rotations {
            guard !Task.isCancelled else { break }
            guard case .success(.image(let original))? = content[index] else { continue }
            if let previous, previous.rotations[index] == rotation, let oriented = previous.orientedImages[index],
               case .success(.image(let old))? = previous.content[index], old === original {
                images[index] = oriented
                continue
            }
            guard let raw = original.cgImage(forProposedRect: nil, context: nil, hints: nil),
                  let pixels = await rotation.pixels(from: raw), !Task.isCancelled else { continue }
            let size = rotation.swapsAxes ? NSSize(width: original.size.height, height: original.size.width) : original.size
            images[index] = NSImage(cgImage: pixels, size: size)
        }
        var result = DisplayedSpread(indices: indices, content: content, rotations: rotations,
                                     orientedImages: images, enhancement: recipe)
        guard recipe != .init() else { return result }
        for index in indices {
            guard !Task.isCancelled, case .success(.image(let source))? = result.exportPage(at: index) else { continue }
            if let previous, previous.enhancement == recipe,
               case .success(.image(let prior))? = previous.exportPage(at: index), prior === source {
                result.enhancedImages[index] = previous.enhancedImages[index]
            } else {
                let output = await recipe.apply(to: source)
                if output !== source { result.enhancedImages[index] = output }
            }
        }
        return result
    }

    private func showSpread(_ request: SpreadRequest, pairPages: Bool) async {
        let indices = request.pages
        guard !Task.isCancelled, readingMode != .webtoon else { return }
        if let current = displayedSpread, current.indices == indices {
            if current.rotations != request.rotations || current.enhancement != request.enhancement {
                let presentation = await presentedSpread(indices: indices, content: current.content,
                                                         rotations: request.rotations, reusing: current)
                guard !Task.isCancelled, displayedSpread?.id == current.id, let pageIndex, indices.contains(pageIndex),
                      request.rotations == rotations(in: indices) else { return }
                // Presentation changes alone do not create a page turn or write new reading progress.
                displayedSpread = presentation
                return
            }
            // A completed drag may have already installed and recorded these decoded pages.
            if current.hasAllImages { return }
        }
        let previous = displayedSpread?.content ?? [:]
        let staged = regroupedPages
        regroupedPages = [:]
        var content: [Int: Result<CommunityReaderPage, Error>] = [:]

        for index in indices {
            guard !Task.isCancelled else { return }
            if let page = staged[index] {
                content[index] = .success(page)
                continue
            }
            if case .success(let page)? = previous[index] {
                content[index] = .success(page)
                continue
            }

            do {
                let page = try await loadPage(at: index)
                content[index] = .success(page)
            } catch {
                guard !Task.isCancelled else { return }
                content[index] = .failure(error)
            }
        }

        guard !Task.isCancelled, readingMode != .webtoon,
              let pageIndex, indices.contains(pageIndex) else { return }
        widePages.formUnion(widePageIndices(in: content))
        let resolved = spread(containing: pageIndex, pairPages: pairPages)
        if resolved != indices {
            // Replan before displaying or recording either page. Retain these two decodes for the next task.
            regroupedPages = content.compactMapValues { try? $0.get() }
            if let previous = pendingTurn, previous.to == indices {
                pendingTurn = CommunityMangaTurn(from: previous.from, to: resolved,
                                                 rightToLeft: readingMode == .rightToLeft, style: previous.style)
            }
            return
        }
        let displayed = await presentedSpread(indices: indices, content: content, rotations: request.rotations, reusing: displayedSpread)
        guard !Task.isCancelled, self.pageIndex == pageIndex, readingMode != .webtoon,
              request.rotations == rotations(in: indices) else { return }
        if let pendingTurn, pendingTurn.to == indices, pendingTurn.style == turnStyle,
           let outgoing = displayedSpread, outgoing.indices == pendingTurn.from,
           outgoing.hasAllImages, displayed.hasAllImages {
            activeTurn = ActiveTurn(plan: pendingTurn, outgoing: outgoing)
        } else if let chapterTurn, displayed.hasAllImages,
                  let plan = CommunityMangaTurn.afterSinglePageChapter(
                    to: indices, entryIndex: pageIndex, rightToLeft: chapterTurn.rightToLeft, style: chapterTurn.style
                  ) {
            let outgoing = DisplayedSpread(indices: 0...0, content: [0: .success(.image(chapterTurn.image))])
            activeTurn = ActiveTurn(plan: plan, outgoing: outgoing, grip: chapterTurn.grip)
        } else {
            activeTurn = nil
        }
        pendingChapterTurn = nil
        pendingTurn = nil
        displayedSpread = displayed
        recordDisplayedSpread(displayed, at: pageIndex)
    }

    private func recordDisplayedSpread(_ displayed: DisplayedSpread, at index: Int) {
        let succeeded = displayed.indices.filter { if case .success? = displayed.content[$0] { true } else { false } }
        guard let firstSucceeded = succeeded.first else { return }

        let reachedEnd = succeeded.count == displayed.indices.count && displayed.indices.upperBound == pages.count - 1
        let savedIndex = reachedEnd ? displayed.indices.upperBound : (succeeded.contains(index) ? index : firstSucceeded)
        recordPage(savedIndex, marksCompletion: reachedEnd)
    }

    private func loadPage(at index: Int) async throws -> CommunityReaderPage {
        try Task.checkCancellation()
        guard pages.indices.contains(index) else { throw CocoaError(.fileReadCorruptFile) }
        if let sample = modeSample, sample.index == index {
            modeSample = nil
            return sample.page
        }
        switch pages[index] {
        case .online(let page, let source):
            return try await preloader.page(page, at: index, chapterKey: chapter.key, source: source)
        case .downloaded(let file, let kind):
            return try kind.read(from: file)
        case .local(let page):
            guard case .local(let local) = origin else { throw CocoaError(.fileReadCorruptFile) }
            let data = try await local.document.pageData(at: page)
            guard let image = NSImage(data: data) else { throw CocoaError(.fileReadCorruptFile) }
            return .image(image)
        }
    }

    private func recordWebtoonPage(_ index: Int, _ reachedEnd: Bool) {
        guard readingMode == .webtoon, pages.indices.contains(index) else { return }
        displayedWebtoonPage = true
        pageIndex = index
        recordPage(index, marksCompletion: reachedEnd)
    }

    private func recordPage(_ index: Int, marksCompletion: Bool = true) {
        guard policy.recordsActivity else { return }
        if case .local(let local) = origin {
            let entry = local.shelfID.flatMap { id in localShelf.entries.first { $0.id == id } }
            guard !local.document.managed || entry != nil else { return }
            LocalComicReadingPosition.record(index, url: local.document.url, shelfID: entry?.id, groupID: entry?.groupID,
                                             edition: local.document.shioriEdition)
            return
        }
        progress.recordDisplayedPage(
            index, pageCount: pages.count, marksCompletion: marksCompletion, isImageChapter: hasImagePageList
        )
        if marksCompletion, index >= 0, index == pages.count - 1 {
            ReadingTrackerDispatch.finished(sourceID: origin.sourceID, mangaKey: manga.key, chapter: chapter, policy: policy)
        }
        if let mangaEntry { history.record(manga: mangaEntry, chapter: chapter) }
    }
}
