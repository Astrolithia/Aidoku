import AppKit
import SwiftUI

struct CommunityWebtoonView: View {
    struct Successor {
        let title: String
        let load: () async throws -> CommunityWebtoonPreview
    }

    private struct DisplayedPage: Equatable {
        let index: Int
        let reachedEnd: Bool
    }

    private struct Viewport: Equatable {
        var offset: CGFloat = 0
        var height: CGFloat = 0
        var maximumOffset: CGFloat = 0
    }

    private final class ViewportCache {
        var value = Viewport()
        var seam: CommunityWebtoonContinuation.Seam?
    }

    let chapterTitle: String
    let pageCount: Int
    @State private var startingPage: Int
    let successor: Successor?
    @State private var initialImage: NSImage?
    @Binding var isAutoScrolling: Bool
    let loadPage: (Int) async throws -> CommunityReaderPage
    let onDisplay: (Int, Bool) -> Void
    let onAdvanceChapter: (CommunityReaderChapterEntry, CommunityWebtoonHandoff?) -> Void
    let onContentClick: () -> Void
    let preloadsOnline: Bool
    let onPreloadRange: (ClosedRange<Int>?) -> Void

    private var preferences = CommunityWebtoonPreferences()
    @Environment(\.appearsActive) private var appearsActive
    @State private var didAdvance = false
    @State private var isAtViewportStart = false
    @State private var isAtViewportEnd = false
    @State private var isManualScrolling = false
    @State private var isGrabbing = false
    @GestureState private var dragIsActive = false
    @State private var scrollController = CommunityWebtoonScrollDriver.Controller()
    @State private var zoomedPages: Set<Int> = []
    @State private var focusRequest = 0
    @State private var position: ScrollPosition
    // Geometry changes while scrolling; keep measurements out of SwiftUI state updates.
    @State private var viewport = ViewportCache()
    @State private var visiblePages: [Int] = []
    @State private var loadedPages: Set<Int> = []
    @State private var restoredPosition = false
    @State private var requestedStartingAnchor = false
    @State private var startingPageVisible = false
    @State private var lastDisplayed: DisplayedPage?
    @State private var lastPageDecoded = false
    @State private var endOfArtworkVisible = false
    @State private var bridgeTargetVisible = false
    @State private var needsPreview = false
    @State private var pastBridge = false
    @State private var previewResult: Result<CommunityWebtoonPreview, Error>?
    @State private var previewRetry = 0

    init(
        chapterTitle: String,
        pageCount: Int,
        startingPage: Int,
        successor: Successor?,
        handoff: CommunityWebtoonHandoff?,
        isAutoScrolling: Binding<Bool>,
        loadPage: @escaping (Int) async throws -> CommunityReaderPage,
        onDisplay: @escaping (Int, Bool) -> Void,
        onAdvanceChapter: @escaping (CommunityReaderChapterEntry, CommunityWebtoonHandoff?) -> Void,
        onContentClick: @escaping () -> Void,
        preloadsOnline: Bool,
        onPreloadRange: @escaping (ClosedRange<Int>?) -> Void
    ) {
        self.chapterTitle = chapterTitle
        self.pageCount = pageCount
        _startingPage = State(initialValue: startingPage)
        self.successor = successor
        _initialImage = State(initialValue: handoff?.opening.image)
        _isAutoScrolling = isAutoScrolling
        self.loadPage = loadPage
        self.onDisplay = onDisplay
        self.onAdvanceChapter = onAdvanceChapter
        self.onContentClick = onContentClick
        self.preloadsOnline = preloadsOnline
        self.onPreloadRange = onPreloadRange
        // Apply a nonzero entry anchor after the new scroll view has mounted its targets.
        // A fresh chapter starts at the top; a bridge handoff keeps its precise pixel offset.
        var scrollPosition = ScrollPosition(idType: Int.self)
        if let handoff {
            if handoff.offset > 0 { scrollPosition.scrollTo(y: handoff.offset) }
            _loadedPages = State(initialValue: [0])
            _lastPageDecoded = State(initialValue: pageCount == 1)
        }
        _position = State(initialValue: scrollPosition)
    }

    var body: some View {
        GeometryReader { geometry in
            let width = CommunityWebtoonLayout.pageWidth(
                in: geometry.size, pillarbox: preferences.pillarbox,
                amount: preferences.pillarboxAmount, orientation: preferences.pillarboxOrientation
            )
            scrollView(width: width, viewportHeight: geometry.size.height)
            .onScrollPhaseChange { _, phase in
                isManualScrolling = phase.isScrolling
            }
            .scrollPosition($position, anchor: .top)
            .onScrollTargetVisibilityChange(idType: Int.self, threshold: 0.001, updateVisiblePages)
            .onChange(of: preloadRange, initial: true) { _, range in onPreloadRange(range) }
            .onScrollGeometryChange(for: Viewport.self) { geometry in
                Viewport(
                    offset: geometry.contentOffset.y + geometry.contentInsets.top,
                    height: geometry.containerSize.height,
                    maximumOffset: max(
                        0,
                        geometry.contentSize.height + geometry.contentInsets.top
                            + geometry.contentInsets.bottom - geometry.containerSize.height
                    )
                )
            } action: { _, measurement in
                viewport.value = measurement
                let atStart = measurement.height > 0 && measurement.offset <= 2
                if isAtViewportStart != atStart { isAtViewportStart = atStart }
                if measurement.height > 0 { requestStartingAnchor() }
                confirmEntry()
                let atEnd = CommunityWebtoonContinuation.isAtEnd(
                    offset: measurement.offset, maximum: measurement.maximumOffset, height: measurement.height
                )
                updateViewportEnd(atEnd)
            }
            .contentShape(Rectangle())
            .simultaneousGesture(grabGesture, isEnabled: restoredPosition && !hasZoomedPage)
            .onChange(of: dragIsActive) { _, active in
                if !active { endGrab() } // Includes system cancellation and leaving the reader.
            }
            .overlay(alignment: preferences.autoScrollButtonSide == .left ? .bottomLeading : .bottomTrailing) {
                if preferences.autoScroll { autoScrollButton }
            }
            .environment(\.layoutDirection, .leftToRight)
            .onChange(of: preferences.autoScroll, initial: true) { _, enabled in
                if !enabled { isAutoScrolling = false }
            }
            .task {
                await Task.yield()
                if !Task.isCancelled, geometry.size.height > 0 { requestStartingAnchor() }
            }
            .onChange(of: isNearChapterEnd, initial: true) { _, nearEnd in
                // Geometry and target visibility can briefly disagree while lazy rows resize after a mode switch.
                // Once requested, don't cancel the shared preview just because one layout pass reports no rows.
                if nearEnd { needsPreview = true }
            }
            .task(id: previewRequest) { [request = previewRequest] in
                if request != nil { await loadPreview() }
            }
            .task(id: canHandOff) {
                if canHandOff { handOff(width: width) }
            }
            .onChange(of: shouldPauseAtEnd) { _, shouldPause in
                if shouldPause { isAutoScrolling = false }
            }
            .background(alignment: .topLeading) {
                CommunityReaderKeyInput(focusRequest: focusRequest, onKeyDown: scrollByKey)
                    .frame(width: 1, height: 1)
                    .accessibilityHidden(true)
            }
        }
    }

    private func scrollView(width: CGFloat, viewportHeight: CGFloat) -> some View {
        ScrollView(.vertical) {
            pageStack(width: width, viewportHeight: viewportHeight)
                .background(alignment: .topLeading) {
                    // The probe lives in the document (not a separate scroll view or a lazy row).
                    CommunityWebtoonScrollDriver(
                        controller: scrollController, isRunning: shouldAutoScroll, speed: preferences.autoScrollSpeed,
                        onNativeEnd: { updateViewportEnd(true) }
                    )
                    .frame(width: 1, height: 1)
                    .allowsHitTesting(false)
                    .accessibilityHidden(true)
                }
        }
    }

    private var opening: CommunityWebtoonOpening? {
        guard lastPageDecoded, case .success(.opening(let opening)) = previewResult else { return nil }
        return opening
    }

    private var isNearChapterEnd: Bool {
        successor != nil && CommunityWebtoonContinuation.shouldPreparePreview(
            pageCount: pageCount, lastVisible: restoredPosition ? visiblePages.last ?? topPage : nil,
            bridgeVisible: endOfArtworkVisible || bridgeTargetVisible
        )
    }

    private var previewRequest: Int? {
        successor != nil && needsPreview && previewResult == nil ? previewRetry : nil
    }

    private func loadPreview() async {
        guard let successor else { return }
        do {
            let preview = try await successor.load()
            try Task.checkCancellation()
            previewResult = .success(preview)
        } catch {
            // A cancelled view is gone. A cancellation from a live source must still offer a retry.
            if !Task.isCancelled { previewResult = .failure(error) }
        }
    }

    private func updateSeam(_ seam: CommunityWebtoonContinuation.Seam?) {
        viewport.seam = seam
        let visible = seam?.showsEndOfArtwork ?? false
        if endOfArtworkVisible != visible {
            endOfArtworkVisible = visible
            if visible { reportVisiblePage() }
        }
        let past = seam?.reachedOpening ?? false
        if pastBridge != past { pastBridge = past }
    }

    private var canHandOff: Bool {
        restoredPosition && pastBridge && opening != nil && !didAdvance && !hasZoomedPage && appearsActive
    }

    private func handOff(width: CGFloat) {
        guard !Task.isCancelled, canHandOff, let opening,
              let offset = viewport.seam?.handoffOffset(openingHeight: width * opening.ratio) else { return }
        didAdvance = true
        reportVisiblePage(reachedEnd: true)
        onAdvanceChapter(isAutoScrolling ? .autoScroll : .fromBeginning, CommunityWebtoonHandoff(opening: opening, offset: offset))
    }

    private func openSeparately() {
        guard isAtLoadedEnd, !didAdvance, case .success(.openSeparately) = previewResult else { return }
        didAdvance = true
        reportVisiblePage(reachedEnd: true)
        onAdvanceChapter(.fromBeginning, nil)
    }

    private func updateViewportEnd(_ atEnd: Bool) {
        guard isAtViewportEnd != atEnd else { return }
        isAtViewportEnd = atEnd
        if atEnd { reportVisiblePage() }
    }

    private var isAtLoadedEnd: Bool {
        guard restoredPosition else { return false }
        if successor != nil { return endOfArtworkVisible && lastPageDecoded }
        return CommunityWebtoonContinuation.reachedLoadedEnd(
            pageCount: pageCount, lastVisible: visiblePages.last ?? topPage,
            lastLoaded: loadedPages.contains(pageCount - 1), atScrollEnd: isAtViewportEnd
        )
    }

    private var shouldPauseAtEnd: Bool { successor == nil && isAtLoadedEnd && isAutoScrolling }

    private var hasZoomedPage: Bool { visiblePages.contains(where: zoomedPages.contains) }

    private var grabGesture: some Gesture {
        // Keep coordinates in the stationary viewport so scrolling doesn't move the gesture's origin.
        DragGesture(minimumDistance: CommunityWebtoonGrab.minimumDistance)
            .updating($dragIsActive) { _, active, _ in active = true }
            .onChanged { value in
                guard !didAdvance, scrollController.updateGrab(translation: value.translation) else { return }
                if !isGrabbing { isGrabbing = true }
            }
            .onEnded { _ in endGrab() }
    }

    private func endGrab() {
        scrollController.endGrab()
        if isGrabbing {
            isGrabbing = false
            if !didAdvance { focusRequest &+= 1 }
        }
    }

    private var shouldAutoScroll: Bool {
        CommunityWebtoonAutoScroll.shouldMove(
            isPlaying: preferences.autoScroll && isAutoScrolling && restoredPosition && !isAtViewportEnd && !didAdvance,
            isManualScrolling: isManualScrolling || isGrabbing,
            hasLoadedTopPage: isAtLoadedEnd || (topPage.map { loadedPages.contains($0) } ?? false),
            isZoomed: hasZoomedPage
        )
    }

    private var autoScrollButton: some View {
        let title = isAutoScrolling ? "暂停自动滚动" : "开始自动滚动"
        return Button {
            isAutoScrolling.toggle()
            focusRequest &+= 1
        } label: {
            Label(title, systemImage: isAutoScrolling ? "pause.fill" : "play.fill")
                .labelStyle(.iconOnly)
                .shioriMacGlassCircle(
                    size: ShioriMacGlass.controlHeight,
                    tone: isAutoScrolling ? .prominent : .regular
                )
        }
        .buttonStyle(.plain)
        .help(title)
        .disabled(!restoredPosition || didAdvance || (successor == nil && isAtLoadedEnd && !isAutoScrolling))
        .opacity((!restoredPosition || didAdvance || (successor == nil && isAtLoadedEnd && !isAutoScrolling)) ? 0.45 : 1)
        .padding(16)
    }

    private func scrollByKey(_ event: NSEvent) -> Bool {
        guard let motion = CommunityReaderKeyboard.motion(for: event) else { return false }
        let measurement = viewport.value
        guard restoredPosition, measurement.height > 0 else { return true }

        let line: CGFloat = 48
        let screen = max(line, measurement.height - line)
        // The native driver can move independently of the last ScrollPosition command.
        let current = measurement.offset
        let delta: CGFloat
        switch motion {
        case .up: delta = -line
        case .down: delta = line
        case .screenUp, .screenDown:
            if event.isARepeat { return true }
            if motion == .screenDown, isAtLoadedEnd, case .success(.openSeparately) = previewResult {
                openSeparately()
                return true
            }
            delta = motion == .screenUp ? -screen : screen
        case .left, .right: return false
        }

        isAutoScrolling = false
        let next = min(max(current + delta, 0), measurement.maximumOffset)
        if next != current { position.scrollTo(y: next) }
        return true
    }

    private func pageStack(width: CGFloat, viewportHeight: CGFloat) -> some View {
        let stack = LazyVStack(spacing: 0) {
            ForEach(0..<pageCount, id: \.self) { index in
                measuredPageRow(at: index, width: width, viewportHeight: viewportHeight).id(index)
            }
            if let successor {
                let cardHeight = CommunityWebtoonContinuation.Seam.interstitialHeight
                CommunityWebtoonChapterBridge(
                    currentTitle: chapterTitle, nextTitle: successor.title, width: width,
                    height: cardHeight, viewportHeight: viewportHeight,
                    result: previewResult, opening: opening,
                    onRetry: { previewResult = nil; previewRetry &+= 1 }, onOpenSeparately: openSeparately
                )
                .onGeometryChange(for: CommunityWebtoonContinuation.Seam.self) { proxy in
                    CommunityWebtoonContinuation.Seam(
                        cardTop: proxy.frame(in: .scrollView(axis: .vertical)).minY,
                        cardHeight: cardHeight, viewportHeight: viewportHeight
                    )
                } action: { updateSeam($0) }
                .onDisappear { updateSeam(nil) }
                .id(pageCount) // A scroll target, but not a readable page.
            }
        }
        return stack.scrollTargetLayout().frame(maxWidth: .infinity)
    }

    @ViewBuilder
    private func measuredPageRow(at index: Int, width: CGFloat, viewportHeight: CGFloat) -> some View {
        if index == startingPage {
            pageRow(at: index, width: width)
                .onGeometryChange(for: Bool.self) { proxy in
                    let frame = proxy.frame(in: .scrollView(axis: .vertical))
                    return viewportHeight > 0 && frame.height > 0 && frame.maxY > 1 && frame.minY < viewportHeight - 1
                } action: { visible in
                    startingPageVisible = visible
                    confirmEntry()
                    if visible { reportVisiblePage() }
                }
                .onDisappear { startingPageVisible = false }
        } else {
            pageRow(at: index, width: width)
        }
    }

    private func pageRow(at index: Int, width: CGFloat) -> CommunityWebtoonPageView {
        CommunityWebtoonPageView(
            index: index,
            width: width,
            shouldLoad: shouldLoad(index),
            initialImage: index == 0 ? initialImage : nil,
            load: { try await loadPage(index) },
            onLoaded: { isLoaded in setLoaded(isLoaded, at: index) },
            onZoomChange: { isZoomed in
                if isZoomed { zoomedPages.insert(index) } else { zoomedPages.remove(index) }
            },
            onContentClick: {
                focusRequest &+= 1
                onContentClick()
            }
        )
    }

    private func updateVisiblePages(_ ids: [Int]) {
        visiblePages = ids.filter { $0 >= 0 && $0 < pageCount }.sorted()
        bridgeTargetVisible = ids.contains(pageCount)
        confirmEntry()
        reportVisiblePage()
    }

    private var preloadRange: ClosedRange<Int>? {
        guard preloadsOnline, restoredPosition, let first = visiblePages.first, let last = visiblePages.last,
              visiblePages.contains(where: loadedPages.contains) else { return nil }
        return first...last
    }

    private var topPage: Int? {
        visiblePages.first ?? (startingPageVisible || (startingPage == 0 && isAtViewportStart) ? startingPage : nil)
    }

    private func requestStartingAnchor() {
        guard startingPage > 0, !requestedStartingAnchor, !restoredPosition else { return }
        requestedStartingAnchor = true
        position.scrollTo(id: startingPage, anchor: .top)
    }

    private func confirmEntry() {
        guard !restoredPosition, startingPage == 0 || requestedStartingAnchor else { return }
        // The anchored row can already be drawn before SwiftUI reports its scroll target ID.
        let measuredStart = startingPageVisible || (startingPage == 0 && isAtViewportStart)
        if visiblePages.contains(startingPage) || (!visiblePages.isEmpty && position.isPositionedByUser)
            || (measuredStart && loadedPages.contains(startingPage)) {
            restoredPosition = true
            reportVisiblePage()
        }
    }

    private func shouldLoad(_ index: Int) -> Bool {
        if endOfArtworkVisible || bridgeTargetVisible, index == pageCount - 1, !lastPageDecoded { return true }
        guard restoredPosition, let first = topPage else { return index == startingPage }
        let visible = first...(visiblePages.last ?? first)
        return CommunityWebtoonAutoScroll.loadRange(
            visible: visible, pageCount: pageCount, online: preloadsOnline, isPlaying: isAutoScrolling
        )?.contains(index) == true
    }

    private func setLoaded(_ isLoaded: Bool, at index: Int) {
        if isLoaded {
            loadedPages.insert(index)
            if index == pageCount - 1 { lastPageDecoded = true }
            confirmEntry()
            reportVisiblePage()
        } else {
            loadedPages.remove(index)
            zoomedPages.remove(index)
        }
    }

    private func reportVisiblePage(reachedEnd: Bool? = nil) {
        guard restoredPosition else { return }

        let last = pageCount - 1
        let displayed: DisplayedPage
        if reachedEnd ?? isAtLoadedEnd {
            displayed = DisplayedPage(index: last, reachedEnd: true)
        } else if lastDisplayed == nil, startingPageVisible || visiblePages.contains(startingPage) {
            // Do not overwrite the resume position while the initial page is loading.
            guard loadedPages.contains(startingPage) else { return }
            displayed = DisplayedPage(index: startingPage, reachedEnd: false)
        } else if let first = visiblePages.first(where: { loadedPages.contains($0) }) ?? topPage,
                  loadedPages.contains(first) {
            displayed = DisplayedPage(index: first, reachedEnd: false)
        } else {
            return
        }

        guard displayed != lastDisplayed else { return }
        lastDisplayed = displayed
        onDisplay(displayed.index, displayed.reachedEnd)
    }
}

private struct CommunityWebtoonPageView: View {
    let index: Int
    let width: CGFloat
    let shouldLoad: Bool
    let load: () async throws -> CommunityReaderPage
    let onLoaded: (Bool) -> Void
    let onZoomChange: (Bool) -> Void
    let onContentClick: () -> Void

    @State private var content: CommunityReaderPage?
    @State private var zoom = CommunityImageZoom()
    @State private var heightRatio: CGFloat = 1.4
    @State private var loadError: String?
    @State private var retry = 0

    init(
        index: Int, width: CGFloat, shouldLoad: Bool, initialImage: NSImage?,
        load: @escaping () async throws -> CommunityReaderPage, onLoaded: @escaping (Bool) -> Void,
        onZoomChange: @escaping (Bool) -> Void, onContentClick: @escaping () -> Void
    ) {
        self.index = index
        self.width = width
        self.shouldLoad = shouldLoad
        self.load = load
        self.onLoaded = onLoaded
        self.onZoomChange = onZoomChange
        self.onContentClick = onContentClick
        if let initialImage {
            _content = State(initialValue: .image(initialImage))
            _heightRatio = State(initialValue: initialImage.size.height / initialImage.size.width)
        }
    }

    var body: some View {
        Group {
            switch content {
            case .image(let image):
                CommunityStripImage(original: image) { displayed in
                    CommunityZoomableImage(image: displayed, zoom: $zoom, fillsViewport: true, onClick: { _ in onContentClick() })
                }
                    .frame(width: width, height: width * heightRatio)
                    .contextMenu {
                        CommunityPageOCRButton(image: image, pageNumber: index + 1)
                        CommunitySavePageImageButton(image: image, pageNumber: index + 1)
                    }
            case .text(let text):
                Text(text)
                    .frame(width: width, alignment: .leading)
                    .padding(.vertical, 16)
                    .onGeometryChange(for: CGFloat.self, of: { $0.size.height }) { height in
                        heightRatio = height / width
                    }
            case nil:
                if let loadError {
                    VStack(spacing: 8) {
                        Text("第 \(index + 1) 页无法加载")
                        Text(loadError).font(.caption)
                        Button("重试") { retry += 1 }
                    }
                    .multilineTextAlignment(.center)
                    .padding(8)
                    .frame(width: max(width, 180))
                    .frame(minHeight: max(placeholderHeight, 110))
                    .background(.quaternary)
                } else {
                    Rectangle()
                        .fill(.quaternary)
                        .frame(width: width, height: placeholderHeight)
                        .overlay {
                            if shouldLoad {
                                let title = "正在加载第 \(index + 1) 页…"
                                if width < 160 {
                                    ProgressView(title)
                                        .labelsHidden()
                                        .controlSize(.small)
                                } else {
                                    ProgressView(title).controlSize(.small)
                                }
                            }
                        }
                }
            }
        }
        .contentShape(Rectangle())
        .gesture(TapGesture().onEnded { onContentClick() }, including: acceptsRowClick ? .all : .subviews)
        .task(id: shouldLoad ? Optional(retry) : nil) {
            await refresh()
        }
        .onChange(of: zoom.isZoomed) { _, isZoomed in onZoomChange(isZoomed) }
        .onDisappear(perform: releaseContent)
    }

    private var acceptsRowClick: Bool {
        if case .image? = content { return false } // The image distinguishes a single click from a double click.
        return loadError == nil
    }

    private var placeholderHeight: CGFloat { max(32, width * heightRatio) }

    private func releaseContent() {
        guard content != nil else { return }
        content = nil
        zoom = CommunityImageZoom()
        onLoaded(false)
    }

    private func refresh() async {
        guard shouldLoad else {
            releaseContent()
            return
        }
        if content != nil {
            onLoaded(true)
            return
        }
        loadError = nil

        do {
            let page = try await load()
            guard !Task.isCancelled else { return }
            if case .image(let image) = page, image.size.width > 0, image.size.height > 0 {
                heightRatio = image.size.height / image.size.width
            }
            content = page
            onLoaded(true)
        } catch {
            guard !Task.isCancelled else { return }
            loadError = error.localizedDescription
        }
    }
}
