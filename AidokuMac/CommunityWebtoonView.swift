import AppKit
import SwiftUI

struct CommunityWebtoonView: View {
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
        var continuation = CommunityWebtoonContinuation()
    }

    let pageCount: Int
    @State private var startingPage: Int
    let hasNextChapter: Bool
    @Binding var isAutoScrolling: Bool
    let loadPage: (Int) async throws -> CommunityReaderPage
    let onDisplay: (Int, Bool) -> Void
    let onAdvanceChapter: (CommunityReaderChapterEntry) -> Void
    let onContentClick: () -> Void
    let preloadsOnline: Bool
    let onPreloadRange: (ClosedRange<Int>?) -> Void

    private var preferences = CommunityWebtoonPreferences()
    @Environment(\.appearsActive) private var appearsActive
    @State private var openedAt = ContinuousClock.Instant.now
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
    @State private var atBottom = false
    @State private var lastDisplayed: DisplayedPage?

    init(
        pageCount: Int,
        startingPage: Int,
        hasNextChapter: Bool,
        isAutoScrolling: Binding<Bool>,
        loadPage: @escaping (Int) async throws -> CommunityReaderPage,
        onDisplay: @escaping (Int, Bool) -> Void,
        onAdvanceChapter: @escaping (CommunityReaderChapterEntry) -> Void,
        onContentClick: @escaping () -> Void,
        preloadsOnline: Bool,
        onPreloadRange: @escaping (ClosedRange<Int>?) -> Void
    ) {
        self.pageCount = pageCount
        _startingPage = State(initialValue: startingPage)
        self.hasNextChapter = hasNextChapter
        _isAutoScrolling = isAutoScrolling
        self.loadPage = loadPage
        self.onDisplay = onDisplay
        self.onAdvanceChapter = onAdvanceChapter
        self.onContentClick = onContentClick
        self.preloadsOnline = preloadsOnline
        self.onPreloadRange = onPreloadRange
        // A fresh chapter already starts at the top. Don't pin it to the first row while its image resizes.
        _position = State(initialValue: startingPage == 0 ? ScrollPosition(idType: Int.self) : ScrollPosition(id: startingPage, anchor: .top))
    }

    var body: some View {
        GeometryReader { geometry in
            let width = CommunityWebtoonLayout.pageWidth(
                in: geometry.size, pillarbox: preferences.pillarbox,
                amount: preferences.pillarboxAmount, orientation: preferences.pillarboxOrientation
            )
            scrollView(width: width)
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
                confirmTopEntry()
                let atEnd = CommunityWebtoonContinuation.isAtEnd(
                    offset: measurement.offset, maximum: measurement.maximumOffset, height: measurement.height
                )
                if isAtViewportEnd != atEnd { isAtViewportEnd = atEnd }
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
            .task(id: autoEndAction) { [action = autoEndAction] in await handleAutoEnd(action) }
            .background(alignment: .topLeading) {
                CommunityReaderKeyInput(focusRequest: focusRequest, onKeyDown: scrollByKey)
                    .frame(width: 1, height: 1)
                    .accessibilityHidden(true)
            }
        }
    }

    private func scrollView(width: CGFloat) -> some View {
        let wheelHandler: CommunityWebtoonScrollDriver.WheelHandler?
        if hasNextChapter {
            wheelHandler = { phase, down, timestamp in handleWheel(phase, down: down, timestamp: timestamp) }
        } else {
            wheelHandler = nil
        }
        return ScrollView(.vertical) {
            pageStack(width: width)
                .background(alignment: .topLeading) {
                    // The probe lives in the document (not a separate scroll view or a lazy row).
                    CommunityWebtoonScrollDriver(
                        controller: scrollController, isRunning: shouldAutoScroll, speed: preferences.autoScrollSpeed,
                        onWheel: wheelHandler
                    )
                    .frame(width: 1, height: 1)
                    .allowsHitTesting(false)
                    .accessibilityHidden(true)
                }
        }
    }

    private func handleAutoEnd(_ action: CommunityWebtoonContinuation.EndAction) async {
        switch action {
        case .none:
            break
        case .pause:
            isAutoScrolling = false
        case .advance:
            // Keep the final panel on screen briefly; a one-screen chapter gets extra reading time.
            let delay: Duration = viewport.value.maximumOffset <= 2 ? .seconds(2) : .milliseconds(700)
            do { try await Task.sleep(for: delay) } catch { return }
            guard !Task.isCancelled, autoEndAction == .advance, scrollController.canInteract else { return }
            requestAdvance(.autoScroll)
        }
    }

    private var reachedLoadedEnd: Bool {
        atBottom && visiblePages.contains(pageCount - 1) && loadedPages.contains(pageCount - 1)
    }

    private var isAtLoadedEnd: Bool { restoredPosition && isAtViewportEnd && reachedLoadedEnd }

    private var autoEndAction: CommunityWebtoonContinuation.EndAction {
        CommunityWebtoonContinuation.endAction(
            isPlaying: preferences.autoScroll && isAutoScrolling && !didAdvance,
            atLoadedEnd: isAtLoadedEnd, hasNext: hasNextChapter,
            isInteracting: isManualScrolling || isGrabbing || hasZoomedPage || !appearsActive
        )
    }

    private var canContinueManually: Bool {
        hasNextChapter && isAtLoadedEnd && !hasZoomedPage && !didAdvance
            // A stream of late wheel events cannot page through a just-opened short chapter.
            && openedAt.duration(to: .now) >= .milliseconds(400)
    }

    private func handleWheel(_ phase: CommunityWebtoonContinuation.WheelPhase, down: CGFloat, timestamp: TimeInterval) -> Bool {
        let canAdvance = canContinueManually
        guard viewport.continuation.wheel(phase: phase, down: down, timestamp: timestamp, canAdvance: canAdvance) else { return false }
        return requestAdvance(.fromBeginning)
    }

    @discardableResult
    private func requestAdvance(_ entry: CommunityReaderChapterEntry) -> Bool {
        guard hasNextChapter, isAtLoadedEnd, !didAdvance else { return false }
        didAdvance = true
        reportVisiblePage()
        onAdvanceChapter(entry)
        return true
    }

    private var hasZoomedPage: Bool { visiblePages.contains(where: zoomedPages.contains) }

    private var grabGesture: some Gesture {
        // Keep coordinates in the stationary viewport so scrolling doesn't move the gesture's origin.
        DragGesture(minimumDistance: CommunityWebtoonGrab.minimumDistance)
            .updating($dragIsActive) { _, active, _ in active = true }
            .onChanged { value in
                guard !didAdvance else { return }
                let moved = scrollController.updateGrab(translation: value.translation) { delta in
                    let canAdvance = canContinueManually
                    guard viewport.continuation.grab(delta: delta, canAdvance: canAdvance) else { return false }
                    return requestAdvance(.fromBeginning)
                }
                if moved, !isGrabbing, !didAdvance { isGrabbing = true }
            }
            .onEnded { _ in endGrab() }
    }

    private func endGrab() {
        scrollController.endGrab()
        viewport.continuation.endGrab()
        if isGrabbing {
            isGrabbing = false
            if !didAdvance { focusRequest &+= 1 }
        }
    }

    private var shouldAutoScroll: Bool {
        CommunityWebtoonAutoScroll.shouldMove(
            isPlaying: preferences.autoScroll && isAutoScrolling && restoredPosition && !isAtLoadedEnd && !didAdvance,
            isManualScrolling: isManualScrolling || isGrabbing,
            hasLoadedTopPage: topPage.map { loadedPages.contains($0) } ?? false,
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
                .frame(width: 30, height: 30)
                .contentShape(Circle())
        }
        .buttonStyle(.plain)
        .glassEffect(.regular.interactive(), in: Circle())
        .help(title)
        .disabled(!restoredPosition || didAdvance || (isAtLoadedEnd && !isAutoScrolling))
        .padding(12)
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
            if motion == .screenDown, isAtLoadedEnd {
                isAutoScrolling = false
                requestAdvance(.resume)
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

    private func pageStack(width: CGFloat) -> some View {
        let stack = LazyVStack(spacing: 0) {
            ForEach(0..<pageCount, id: \.self) { index in
                pageRow(at: index, width: width).id(index)
            }
        }
        return stack.scrollTargetLayout().frame(maxWidth: .infinity)
    }

    private func pageRow(at index: Int, width: CGFloat) -> CommunityWebtoonPageView {
        CommunityWebtoonPageView(
            index: index,
            width: width,
            shouldLoad: shouldLoad(index),
            isLastPage: index == pageCount - 1,
            load: { try await loadPage(index) },
            onLoaded: { isLoaded in setLoaded(isLoaded, at: index) },
            onZoomChange: { isZoomed in
                if isZoomed { zoomedPages.insert(index) } else { zoomedPages.remove(index) }
            },
            onBottomVisibility: { isVisible in setBottomVisible(isVisible) },
            onContentClick: {
                focusRequest &+= 1
                onContentClick()
            }
        )
    }

    private func updateVisiblePages(_ ids: [Int]) {
        visiblePages = ids.sorted()
        if ids.contains(startingPage) || position.isPositionedByUser {
            restoredPosition = true
        }
        reportVisiblePage()
    }

    private var preloadRange: ClosedRange<Int>? {
        guard preloadsOnline, restoredPosition, let first = visiblePages.first, let last = visiblePages.last,
              visiblePages.contains(where: loadedPages.contains) else { return nil }
        return first...last
    }

    private var topPage: Int? {
        visiblePages.first ?? (startingPage == 0 && isAtViewportStart ? 0 : nil)
    }

    private func confirmTopEntry() {
        // The first row can already be drawn before SwiftUI reports its scroll target visibility.
        if !restoredPosition, startingPage == 0, isAtViewportStart, loadedPages.contains(0) {
            restoredPosition = true
            reportVisiblePage()
        }
    }

    private func shouldLoad(_ index: Int) -> Bool {
        guard restoredPosition, let first = topPage else { return index == startingPage }
        let visible = first...(visiblePages.last ?? first)
        return CommunityWebtoonAutoScroll.loadRange(
            visible: visible, pageCount: pageCount, online: preloadsOnline, isPlaying: isAutoScrolling
        )?.contains(index) == true
    }

    private func setLoaded(_ isLoaded: Bool, at index: Int) {
        if isLoaded {
            loadedPages.insert(index)
            confirmTopEntry()
            reportVisiblePage()
        } else {
            loadedPages.remove(index)
            zoomedPages.remove(index)
            if index == pageCount - 1 { atBottom = false }
        }
    }

    private func setBottomVisible(_ isVisible: Bool) {
        atBottom = isVisible
        if isVisible { reportVisiblePage() }
    }

    private func reportVisiblePage() {
        guard restoredPosition else { return }

        let last = pageCount - 1
        let displayed: DisplayedPage
        if reachedLoadedEnd {
            displayed = DisplayedPage(index: last, reachedEnd: true)
        } else if lastDisplayed == nil, visiblePages.contains(startingPage) {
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
    let isLastPage: Bool
    let load: () async throws -> CommunityReaderPage
    let onLoaded: (Bool) -> Void
    let onZoomChange: (Bool) -> Void
    let onBottomVisibility: (Bool) -> Void
    let onContentClick: () -> Void

    @State private var content: CommunityReaderPage?
    @State private var zoom = CommunityImageZoom()
    @State private var heightRatio: CGFloat = 1.4
    @State private var loadError: String?
    @State private var retry = 0

    var body: some View {
        Group {
            switch content {
            case .image(let image):
                CommunityZoomableImage(image: image, zoom: $zoom, fillsViewport: true, onClick: { _ in onContentClick() })
                    .frame(width: width, height: width * heightRatio)
                    .contextMenu { CommunitySavePageImageButton(image: image, pageNumber: index + 1) }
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
        .overlay(alignment: .bottom) {
            // Only the loaded last page has an end marker, so a placeholder
            // resizing when the image arrives cannot mark the chapter read.
            if isLastPage, content != nil {
                Color.clear
                    .frame(height: 2)
                    .allowsHitTesting(false)
                    .accessibilityHidden(true)
                    .onScrollVisibilityChange(threshold: 0.5) { isVisible in
                        onBottomVisibility(isVisible)
                    }
            }
        }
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
        guard content == nil else { return }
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
