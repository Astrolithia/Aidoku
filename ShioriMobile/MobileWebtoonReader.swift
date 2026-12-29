import AidokuMacRunner
import SwiftUI
import UIKit

struct MobileWebtoonReader: View {
    let policy: CommunityReadingPolicy
    @EnvironmentObject private var localShelf: LocalComicShelf
    let pageSource: MobileReaderPageSource
    let manga: AidokuMacRunner.Manga
    let chapter: AidokuMacRunner.Chapter
    let nextChapter: AidokuMacRunner.Chapter?
    let preloader: CommunityReaderPreloader
    let preloadCount: Int
    @Binding var currentIndex: Int
    let onSaveImage: (UIImage, Int) -> Void
    let onCurrentImageChange: (UIImage?) -> Void
    let onToggleTools: () -> Void
    var onReadingScrollStart: (() -> Void)? = nil
    let onNextChapter: () -> Void

    private var prefs = CommunityWebtoonPreferences()

    @State private var images: [Int: UIImage] = [:]
    @State private var ratios: [Int: CGFloat] = [:]
    @State private var errors: [Int: String] = [:]
    @State private var visibleIndices: Set<Int> = []
    @State private var scrollPosition = ScrollPosition(idType: Int.self)
    @State private var scrollOffsetY: CGFloat = 0
    @State private var maxScrollOffsetY: CGFloat = 0
    @State private var isUserDragging = false
    @State private var isAutoScrolling = false
    @State private var lastAutoTick = Date.now
    @State private var zoomScale: CGFloat = 1
    @State private var bridgeResult: Result<CommunityWebtoonPreview, Error>?
    @State private var bridgeTask: Task<Void, Never>?
    @State private var hasScrolledToInitial = false
    @State private var lastRecorded: Int?
    @State private var retryNonce = 0

    private var pageCount: Int { pageSource.count }

    var body: some View {
        GeometryReader { proxy in
            let pageWidth = mobilePageWidth(in: proxy.size)

            ZStack(alignment: prefs.autoScrollButtonSide == .left ? .bottomLeading : .bottomTrailing) {
                ScrollView(.vertical) {
                    LazyVStack(spacing: 0) {
                        ForEach(0..<pageCount, id: \.self) { index in
                            webtoonPageSlot(index, width: pageWidth)
                                .id(index)
                                .onScrollVisibilityChange(threshold: 0.01) { visible in
                                    if visible { visibleIndices.insert(index) }
                                    else { visibleIndices.remove(index) }
                                    handleVisibleChange()
                                }
                        }

                        if let nextChapter {
                            CommunityWebtoonChapterBridge(
                                currentTitle: chapter.communityDisplayTitle,
                                nextTitle: nextChapter.communityDisplayTitle,
                                width: pageWidth,
                                height: CommunityWebtoonContinuation.Seam.interstitialHeight,
                                viewportHeight: proxy.size.height,
                                result: bridgeResult,
                                opening: previewOpening,
                                onRetry: { prepareNextChapterPreview(force: true) },
                                onOpenSeparately: onNextChapter
                            )
                            .contentShape(Rectangle())
                            .onTapGesture {
                                onNextChapter()
                            }
                            .onAppear {
                                prepareNextChapterPreview(force: false)
                            }
                        } else {
                            VStack(spacing: 8) {
                                Text("已是最后一话")
                                    .font(.footnote)
                                    .foregroundStyle(.secondary)
                            }
                            .frame(maxWidth: .infinity)
                            .padding(.vertical, 36)
                        }
                    }
                    .frame(maxWidth: .infinity)
                    .scaleEffect(zoomScale, anchor: .center)
                }
                .scrollPosition($scrollPosition)
                .scrollIndicators(.hidden)
                .onScrollGeometryChange(for: ScrollMetrics.self) { geometry in
                    ScrollMetrics(
                        offsetY: geometry.contentOffset.y,
                        maxOffsetY: max(0, geometry.contentSize.height - geometry.containerSize.height)
                    )
                } action: { _, metrics in
                    scrollOffsetY = metrics.offsetY
                    maxScrollOffsetY = metrics.maxOffsetY
                    if isAutoScrolling && CommunityWebtoonContinuation.isAtEnd(
                        offset: metrics.offsetY,
                        maximum: metrics.maxOffsetY,
                        height: proxy.size.height
                    ) {
                        isAutoScrolling = false
                    }
                }
                .onScrollPhaseChange { _, newPhase in
                    isUserDragging = newPhase == .interacting
                    if newPhase == .interacting {
                        isAutoScrolling = false
                        onReadingScrollStart?()
                    }
                }
                .simultaneousGesture(
                    MagnifyGesture()
                        .onChanged { value in
                            zoomScale = min(max(value.magnification, 1), 3)
                            if zoomScale > 1.02 { isAutoScrolling = false }
                        }
                        .onEnded { _ in
                            if zoomScale < 1.08 {
                                withAnimation(.easeOut(duration: 0.15)) { zoomScale = 1 }
                            }
                        }
                )
                .onTapGesture(count: 2) {
                    withAnimation(.easeInOut(duration: 0.2)) {
                        zoomScale = zoomScale > 1.05 ? 1 : 2
                    }
                }
                .onTapGesture(count: 1) {
                    onToggleTools()
                }

                if prefs.autoScroll {
                    Button {
                        isAutoScrolling.toggle()
                        lastAutoTick = .now
                    } label: {
                        Image(systemName: isAutoScrolling ? "pause.fill" : "play.fill")
                            .font(.headline)
                            .frame(width: 44, height: 44)
                            .shioriMobileGlassCircle()
                    }
                    .padding(20)
                    .accessibilityLabel(isAutoScrolling ? "暂停自动滚动" : "开始自动滚动")
                }
            }
            .onAppear {
                if !hasScrolledToInitial && currentIndex > 0 && (0..<pageCount).contains(currentIndex) {
                    scrollPosition.scrollTo(id: currentIndex, anchor: .top)
                }
            }
            .onChange(of: currentIndex) { _, target in
                if !visibleIndices.contains(target), (0..<pageCount).contains(target) {
                    scrollPosition.scrollTo(id: target, anchor: .top)
                }
            }
            .task(id: isAutoScrolling) {
                guard isAutoScrolling else { return }
                lastAutoTick = .now
                while !Task.isCancelled && isAutoScrolling {
                    try? await Task.sleep(for: .milliseconds(16))
                    let now = Date.now
                    let elapsed = now.timeIntervalSince(lastAutoTick)
                    lastAutoTick = now
                    let canMove = CommunityWebtoonAutoScroll.shouldMove(
                        isPlaying: isAutoScrolling,
                        isManualScrolling: isUserDragging,
                        hasLoadedTopPage: images[currentIndex] != nil,
                        isZoomed: zoomScale > 1.02
                    )
                    guard canMove else { continue }
                    let step = CommunityWebtoonAutoScroll.distance(elapsed: elapsed, speed: prefs.autoScrollSpeed)
                    let targetY = min(scrollOffsetY + step, maxScrollOffsetY)
                    scrollPosition.scrollTo(y: targetY)
                }
            }
            .onDisappear {
                bridgeTask?.cancel()
            }
        }
        .modifier(CommunityPageOCRPresenter(
            chapter: chapter.key,
            pageIndex: nil,
            sourceContext: CommunityPageOCRSourceContext(
                sourceID: pageSource.sourceID,
                mangaKey: manga.key,
                workTitle: CommunityMangaTitle.cleaned(manga.title, sourceID: pageSource.sourceID),
                chapterTitle: chapter.communityDisplayTitle,
                isPrivate: policy.isPrivate
            )
        ) {
            isAutoScrolling = false
        })
    }

    @ViewBuilder
    private func webtoonPageSlot(_ index: Int, width: CGFloat) -> some View {
        let ratio = ratios[index] ?? 1.45
        let estimatedHeight = max(220, width * ratio)

        Group {
            if let image = images[index] {
                CommunityStripImage(original: image) { displayed in
                    Image(uiImage: displayed).resizable().scaledToFit()
                }
                    .frame(width: width)
                    .contextMenu {
                        CommunityPageOCRButton(image: image, pageNumber: index + 1)
                        Button("保存图片", systemImage: "square.and.arrow.down") {
                            isAutoScrolling = false
                            onSaveImage(image, index)
                        }
                    }
            } else if let error = errors[index] {
                VStack(spacing: 10) {
                    Text("第 \(index + 1) 页加载失败")
                        .font(.subheadline.weight(.medium))
                    Text(error)
                        .font(.caption)
                        .foregroundStyle(.secondary)
                    Button("重试") {
                        errors[index] = nil
                        retryNonce &+= 1
                    }
                    .buttonStyle(.glass)
                }
                .frame(width: width, height: 240)
            } else {
                ProgressView()
                    .frame(width: width, height: estimatedHeight)
            }
        }
        // LazyVStack may keep the row alive after its decoded image leaves the retention window.
        .task(id: "\(chapter.key)-\(index)-\(retryNonce)-\(visibleIndices.contains(index))") {
            guard errors[index] == nil else { return }
            await loadPage(at: index)
        }
    }

    private var previewOpening: CommunityWebtoonOpening? {
        if case .success(.opening(let opening)) = bridgeResult { return opening }
        return nil
    }

    private func mobilePageWidth(in viewport: CGSize) -> CGFloat {
        let baseWidth = max(1, viewport.width)
        let current: CommunityWebtoonLayout.Orientation = viewport.height > viewport.width ? .portrait : .landscape
        guard prefs.pillarbox, prefs.pillarboxOrientation == .both || prefs.pillarboxOrientation == current else {
            return baseWidth
        }
        let clamped = min(max(prefs.pillarboxAmount, 5), 60)
        return max(1, baseWidth * CGFloat(100 - clamped) / 100)
    }

    private func loadPage(at index: Int) async {
        guard (0..<pageCount).contains(index), images[index] == nil else { return }
        do {
            let loaded = try await pageSource.loadPage(at: index, chapterKey: chapter.key, preloader: preloader)
            try Task.checkCancellation()
            if case .image(let image) = loaded {
                images[index] = image
                errors[index] = nil
                if image.size.width > 0 {
                    ratios[index] = image.size.height / image.size.width
                }
                if visibleIndices.contains(index) { handleVisibleChange() }
            } else {
                errors[index] = "该页面不是图片，请切换阅读模式。"
            }
        } catch is CancellationError {
            return
        } catch {
            guard !Task.isCancelled else { return }
            errors[index] = error.localizedDescription
        }
    }

    private func handleVisibleChange() {
        guard let low = visibleIndices.min(), let high = visibleIndices.max(), pageCount > 0 else { return }
        if !hasScrolledToInitial {
            guard currentIndex == 0 || visibleIndices.contains(currentIndex) || isUserDragging else { return }
            hasScrolledToInitial = true
        }
        if currentIndex != high { currentIndex = high }
        onCurrentImageChange(images[high])
        if images[high] != nil, lastRecorded != high {
            lastRecorded = high
            policy.record { pageSource.recordDisplayedPage(high, mangaKey: manga.key, chapter: chapter, policy: policy, localShelf: localShelf) }
        }

        if let source = pageSource.onlineSource {
            preloader.updateWindow(
                .init(visible: low...high, count: max(1, preloadCount)),
                source: source,
                manga: manga,
                chapterKey: chapter.key,
                next: nextChapter
            )
        }

        if CommunityWebtoonContinuation.shouldPreparePreview(pageCount: pageCount, lastVisible: high, bridgeVisible: false) {
            prepareNextChapterPreview(force: false)
        }

        let radius = max(1, min(preloadCount, 4))
        let retainWindow = max(0, low - radius)...min(pageCount - 1, high + radius)
        images = images.filter { retainWindow.contains($0.key) }
    }

    private func prepareNextChapterPreview(force: Bool) {
        guard let nextChapter, !nextChapter.locked else { return }
        if !force, bridgeResult != nil || bridgeTask != nil { return }
        guard let source = pageSource.onlineSource else {
            bridgeResult = .success(.openSeparately)
            return
        }
        bridgeTask?.cancel()
        bridgeResult = nil
        bridgeTask = Task {
            do {
                let preview = try await preloader.webtoonPreview(
                    after: chapter.key,
                    source: source,
                    manga: manga,
                    next: nextChapter
                )
                guard !Task.isCancelled else { return }
                bridgeResult = .success(preview)
            } catch is CancellationError {
                return
            } catch {
                bridgeResult = .failure(error)
            }
            bridgeTask = nil
        }
    }

    private struct ScrollMetrics: Equatable {
        let offsetY: CGFloat
        let maxOffsetY: CGFloat
    }
}
