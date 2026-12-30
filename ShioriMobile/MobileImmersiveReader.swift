import AidokuMacRunner
import Observation
import Photos
import SwiftUI
import UIKit

@MainActor
@Observable
final class MobileReaderPresentation {
    struct Session: Identifiable {
        let id = UUID()
        let origin: MobileReaderOrigin
        let manga: AidokuMacRunner.Manga
        let initialChapter: AidokuMacRunner.Chapter
        let chapters: [AidokuMacRunner.Chapter]
        let originForChapter: (AidokuMacRunner.Chapter) -> MobileReaderOrigin?
        let preloader: CommunityReaderPreloader
        let onDismiss: () -> Void
    }

    var session: Session?
    @ObservationIgnored private var pendingDismissal: Session?

    func open(
        origin: MobileReaderOrigin,
        manga: AidokuMacRunner.Manga,
        initialChapter: AidokuMacRunner.Chapter,
        chapters: [AidokuMacRunner.Chapter],
        originForChapter: ((AidokuMacRunner.Chapter) -> MobileReaderOrigin?)? = nil,
        onDismiss: @escaping () -> Void = {}
    ) {
        guard session == nil else { return }
        pendingDismissal = nil
        session = Session(
            origin: origin,
            manga: manga,
            initialChapter: initialChapter,
            chapters: chapters,
            originForChapter: originForChapter ?? { _ in origin },
            preloader: CommunityReaderPreloader(chapterKey: initialChapter.key),
            onDismiss: onDismiss
        )
    }

    var sessionBinding: Binding<Session?> {
        Binding(
            get: { self.session },
            set: { next in
                if next == nil, let closing = self.session {
                    self.pendingDismissal = closing
                }
                self.session = next
            }
        )
    }

    func finishDismiss() {
        let closing = pendingDismissal ?? session
        pendingDismissal = nil
        closing?.preloader.close()
        closing?.onDismiss()
    }
}

enum MobileReaderOrigin {
    case online(LoadedCommunitySource)
    case downloaded(CommunityChapterDownload)
    case local(document: LocalComicDocument, shelfID: UUID?, groupID: UUID?)

    var sourceID: String {
        switch self {
        case .online(let loaded): loaded.source.key
        case .downloaded(let copy): copy.manga.sourceID
        case .local: LocalComicDocument.sourceID
        }
    }

    var sourceName: String {
        switch self {
        case .online(let loaded): loaded.source.name
        case .downloaded(let copy): copy.manga.sourceName
        case .local: "本地书架"
        }
    }

    var downloadFolderID: UUID? {
        if case .downloaded(let copy) = self { return copy.folderID }
        return nil
    }

    var isLocal: Bool {
        if case .local = self { return true }
        return false
    }
}

struct MobileImmersiveReader: View {
    private enum ResolvedMode {
        case loading
        case novel
        case webtoon
        case paged(rightToLeft: Bool)
    }

    let initialOrigin: MobileReaderOrigin
    let originForChapter: (AidokuMacRunner.Chapter) -> MobileReaderOrigin?
    let manga: AidokuMacRunner.Manga
    let chapters: [AidokuMacRunner.Chapter]
    private let ownsPreloader: Bool

    @EnvironmentObject private var history: CommunityReadingHistory
    @EnvironmentObject private var downloads: CommunityDownloads
    @ObservedObject private var bookmarkStore = ShioriBookmarkStore.shared
    @Environment(\.dismiss) private var dismiss
    @Environment(\.horizontalSizeClass) private var horizontalSizeClass
    @Environment(\.colorScheme) private var systemScheme
    @Environment(\.colorSchemeContrast) private var colorSchemeContrast
    @Environment(\.accessibilityReduceTransparency) private var reduceTransparency
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    private var mangaPrefs = CommunityMangaPreferences()
    private var novelPrefs = MobileNovelPreferences()
    private var overrides: CommunityMangaOverrides

    @AppStorage("reader.mobile.imageCacheLimitMiB") private var mobileCacheLimit = MobileReaderCacheLimit.mib128
    @AppStorage("reader.mobile.keepScreenAwake") private var keepScreenAwake = true

    @State private var policy = CommunityReadingPolicy()
    @State private var sessionID = UUID()
    @EnvironmentObject private var localShelf: LocalComicShelf
    @State private var activeOrigin: MobileReaderOrigin

    private var managedCopyRemoved: Bool {
        guard case .local(let document, let id?, _) = activeOrigin, document.managed else { return false }
        return !localShelf.contains(id)
    }
    @State private var activeChapter: AidokuMacRunner.Chapter
    @State private var preloader: CommunityReaderPreloader
    @State private var pageSource: MobileReaderPageSource?
    @State private var novelText: String?
    @State private var lastLoadedWasNovel = false
    @State private var detectedAutoMode: CommunityMangaLayoutRules.DetectedMode?
    @State private var isLoadingChapter = true
    @State private var loadError: String?
    @State private var currentIndex = 0
    @State private var rotations: [Int: CommunityPageRotation] = [:]
    @State private var singlePageOverrides: Set<Int> = []
    @State private var currentPageImage: UIImage?
    @State private var savingPage = false
    @State private var photoAccessDenied = false
    private enum DismissAxis {
        case leftEdge
        case pullDown
    }

    @State private var showsTools = false
    @State private var hasInitializedTools = false
    @State private var showsOCRInspector = false
    @State private var showsCompactOCRSheet = false
    @State private var spreadOCRCandidates: [MobileReaderOCRPageCandidate] = []
    @State private var visibleSpreadRange: ClosedRange<Int>?
    @State private var isPagedZoomed = false
    @State private var isScrubbingPages = false
    @State private var lastScrubHapticPage = -1
    @State private var dismissOffset: CGSize = .zero
    @State private var dismissAxis: DismissAxis?
    @State private var dismissThresholdHapticFired = false
    @State private var showsSettings = false
    @State private var showsChapterList = false
    @State private var showsBookmarksSheet = false
    @State private var newMangaBookmarkNote = ""
    @State private var showsVocabulary = false
    @State private var edgeNotice: String?

    init(
        origin: MobileReaderOrigin,
        manga: AidokuMacRunner.Manga,
        initialChapter: AidokuMacRunner.Chapter,
        chapters: [AidokuMacRunner.Chapter],
        preloader: CommunityReaderPreloader? = nil,
        originForChapter: ((AidokuMacRunner.Chapter) -> MobileReaderOrigin?)? = nil
    ) {
        self.initialOrigin = origin
        self.originForChapter = originForChapter ?? { _ in origin }
        self.manga = manga
        self.chapters = chapters
        self.ownsPreloader = preloader == nil
        overrides = CommunityMangaOverrides(sourceID: origin.sourceID, mangaKey: manga.key)
        _activeOrigin = State(initialValue: origin)
        _activeChapter = State(initialValue: initialChapter)
        _preloader = State(initialValue: preloader ?? CommunityReaderPreloader(chapterKey: initialChapter.key))
    }

    private var isPadCinemaChrome: Bool {
        horizontalSizeClass == .regular && novelText == nil && !isKnownNovelOrigin
    }

    private var showsInspectorPane: Bool {
        isPadCinemaChrome && showsOCRInspector
    }

    private var effectiveOCRCandidates: [MobileReaderOCRPageCandidate] {
        if !spreadOCRCandidates.isEmpty {
            return spreadOCRCandidates
        }
        if let currentPageImage {
            return [MobileReaderOCRPageCandidate(pageNumber: currentIndex + 1, image: currentPageImage)]
        }
        return []
    }

    private var dismissProgress: CGFloat {
        let horizontal = max(0, dismissOffset.width) / 220
        let vertical = max(0, dismissOffset.height) / 240
        return min(1, max(horizontal, vertical))
    }

    private func allowsLeftEdgeDismiss(for mode: ResolvedMode) -> Bool {
        if isPagedZoomed { return false }
        if horizontalSizeClass == .compact { return true }
        switch mode {
        case .webtoon, .novel, .loading: return true
        case .paged: return false
        }
    }

    private func allowsCanvasPullDownDismiss(for mode: ResolvedMode) -> Bool {
        guard !isPagedZoomed else { return false }
        switch mode {
        case .paged, .loading:
            return true
        case .novel:
            return novelPrefs.layout == .paged
        case .webtoon:
            return false
        }
    }

    private var leftEdgeDismissGesture: some Gesture {
        DragGesture(minimumDistance: 10, coordinateSpace: .global)
            .onChanged { value in
                let dx = value.translation.width
                let dy = value.translation.height
                if dismissAxis == nil {
                    guard dx > 8, dx > abs(dy) * 1.15 else { return }
                    dismissAxis = .leftEdge
                    dismissThresholdHapticFired = false
                }
                guard dismissAxis == .leftEdge else { return }
                let clampedX = max(0, dx)
                dismissOffset = CGSize(width: clampedX, height: dy * 0.14)
                if clampedX >= 92 && !dismissThresholdHapticFired {
                    dismissThresholdHapticFired = true
                    MobileHaptics.light()
                } else if clampedX < 76 {
                    dismissThresholdHapticFired = false
                }
            }
            .onEnded { value in
                guard dismissAxis == .leftEdge else { return }
                let shouldClose = value.translation.width >= 92 || value.predictedEndTranslation.width >= 170
                finishInteractiveDismiss(shouldClose: shouldClose, axis: .leftEdge)
            }
    }

    private var pullDownDismissGesture: some Gesture {
        DragGesture(minimumDistance: 16, coordinateSpace: .global)
            .onChanged { value in
                let dx = value.translation.width
                let dy = value.translation.height
                if dismissAxis == nil {
                    guard dy > 18, dy > abs(dx) * 1.45 else { return }
                    dismissAxis = .pullDown
                    dismissThresholdHapticFired = false
                }
                guard dismissAxis == .pullDown else { return }
                let clampedY = max(0, dy)
                dismissOffset = CGSize(width: dx * 0.18, height: clampedY)
                if clampedY >= 110 && !dismissThresholdHapticFired {
                    dismissThresholdHapticFired = true
                    MobileHaptics.light()
                } else if clampedY < 90 {
                    dismissThresholdHapticFired = false
                }
            }
            .onEnded { value in
                guard dismissAxis == .pullDown else { return }
                let shouldClose = value.translation.height >= 110 || value.predictedEndTranslation.height >= 210
                finishInteractiveDismiss(shouldClose: shouldClose, axis: .pullDown)
            }
    }

    private func finishInteractiveDismiss(shouldClose: Bool, axis: DismissAxis) {
        let alreadyFired = dismissThresholdHapticFired
        dismissAxis = nil
        dismissThresholdHapticFired = false
        if shouldClose {
            if !alreadyFired {
                MobileHaptics.light()
            }
            withAnimation(.easeOut(duration: 0.16)) {
                dismissOffset = axis == .leftEdge
                    ? CGSize(width: 420, height: 0)
                    : CGSize(width: 0, height: 480)
            }
            Task { @MainActor in
                try? await Task.sleep(for: .milliseconds(140))
                dismiss()
            }
        } else {
            withAnimation(.spring(response: 0.28, dampingFraction: 0.86)) {
                dismissOffset = .zero
            }
        }
    }

    private func autoHideToolsOnScroll() {
        guard showsTools else { return }
        withAnimation(.easeInOut(duration: 0.18)) {
            showsTools = false
        }
    }

    var body: some View {
        let mode = resolvedMode()
        let dragProgress = dismissProgress

        ZStack {
            Color.black
                .opacity(max(0.2, 1 - dragProgress * 0.72))
                .ignoresSafeArea()

            ZStack {
                readerContent(for: mode)
                    .id(activeChapter.key)
                    .padding(.trailing, showsInspectorPane ? 324 : 0)
                    .animation(.snappy(duration: 0.24), value: showsInspectorPane)
                    .simultaneousGesture(pullDownDismissGesture, including: allowsCanvasPullDownDismiss(for: mode) ? .all : .subviews)

                if allowsLeftEdgeDismiss(for: mode) {
                    HStack(spacing: 0) {
                        Color.clear
                            .frame(width: 24)
                            .contentShape(Rectangle())
                            .gesture(leftEdgeDismissGesture)
                        Spacer(minLength: 0)
                    }
                    .ignoresSafeArea()
                }

                if showsInspectorPane {
                    HStack(spacing: 0) {
                        Spacer(minLength: 0)
                        MobileReaderOCRInspector(
                            pages: effectiveOCRCandidates,
                            sourceContext: CommunityPageOCRSourceContext(
                                sourceID: activeOrigin.sourceID,
                                mangaKey: manga.key,
                                workTitle: CommunityMangaTitle.cleaned(manga.title, sourceID: activeOrigin.sourceID),
                                chapterTitle: activeChapter.communityDisplayTitle,
                                isPrivate: policy.isPrivate
                            ),
                            onOpenVocabulary: { showsVocabulary = true },
                            onClose: {
                                withAnimation(.snappy(duration: 0.24)) {
                                    showsOCRInspector = false
                                }
                            }
                        )
                        .padding(.top, showsTools ? 66 : 16)
                        .padding(.bottom, 16)
                        .padding(.trailing, 14)
                    }
                    .transition(.move(edge: .trailing).combined(with: .opacity))
                }

                if showsTools {
                    if isPadCinemaChrome {
                        padChromeOverlay(for: mode)
                            .transition(.opacity)
                    } else {
                        chromeOverlay(for: mode)
                            .transition(.opacity)
                    }
                }

                if let edgeNotice {
                    VStack {
                        Spacer()
                        Text(edgeNotice)
                            .font(.footnote.weight(.medium))
                            .padding(.horizontal, 14)
                            .padding(.vertical, 8)
                            .shioriMobileGlassCapsule()
                            .padding(.bottom, showsTools ? 100 : 32)
                    }
                    .padding(.trailing, showsInspectorPane ? 324 : 0)
                    .allowsHitTesting(false)
                    .transition(.opacity)
                }
            }
            .background {
                RoundedRectangle(cornerRadius: dragProgress > 0.01 ? 28 : 0, style: .continuous)
                    .fill(readerBackground(for: mode))
                    .ignoresSafeArea()
            }
            .scaleEffect(1 - dragProgress * 0.06)
            .offset(dismissOffset)
        }
        .modifier(CommunityReadingTime(
            sourceID: activeOrigin.sourceID, mangaKey: manga.key,
            title: CommunityMangaTitle.cleaned(manga.title, sourceID: activeOrigin.sourceID),
            ready: policy.recordsActivity && !isLoadingChapter && !showsSettings && !showsChapterList &&
                (novelText?.isEmpty == false || currentPageImage != nil)
        ))
        .modifier(DAVReaderTrigger(policy: policy))
        .preferredColorScheme(effectiveColorScheme(for: mode))
        .environment(\.colorScheme, effectiveColorScheme(for: mode))
        .environment(\.mangaEnhancement, overrides.enhancement ?? mangaPrefs.enhancement)
        .statusBarHidden(!showsTools)
        .persistentSystemOverlays(showsTools ? .automatic : .hidden)
        .task(id: activeChapter.key) {
            preloader.enterChapter(activeChapter.key)
            downloads.trackReader(sessionID, folderID: activeOrigin.downloadFolderID)
            await loadActiveChapter()
        }
        .onAppear {
            if !hasInitializedTools {
                hasInitializedTools = true
                if horizontalSizeClass == .regular {
                    showsTools = true
                }
            }
            preloader.enterChapter(activeChapter.key)
            preloader.setByteLimit(mobileCacheLimit.bytes)
            downloads.trackReader(sessionID, folderID: activeOrigin.downloadFolderID)
            if keepScreenAwake {
                UIApplication.shared.isIdleTimerDisabled = true
            }
        }
        .onDisappear {
            UIApplication.shared.isIdleTimerDisabled = false
            downloads.trackReader(sessionID, folderID: nil)
            if ownsPreloader {
                preloader.close()
            }
        }
        .onChange(of: managedCopyRemoved, initial: true) { _, removed in
            if removed { dismiss() }
        }
        .onChange(of: mobileCacheLimit) { _, limit in
            preloader.setByteLimit(limit.bytes)
        }
        .onChange(of: keepScreenAwake) { _, awake in
            UIApplication.shared.isIdleTimerDisabled = awake
        }
        .onReceive(NotificationCenter.default.publisher(for: UIApplication.didReceiveMemoryWarningNotification)) { _ in
            let count = pageSource?.count ?? 0
            let visible: ClosedRange<Int>? = (0..<count).contains(currentIndex) ? currentIndex...currentIndex : nil
            preloader.trimForMemoryPressure(keeping: visible)
        }
        .alert("无法保存图片", isPresented: $photoAccessDenied) {
            Button("打开设置") {
                if let url = URL(string: UIApplication.openSettingsURLString) { UIApplication.shared.open(url) }
            }
            Button("取消", role: .cancel) {}
        } message: {
            Text("请在系统设置中允许栞向照片添加图片。")
        }
        .sheet(isPresented: $showsSettings) {
            MobileReaderSettingsView(
                scope: .manga(sourceID: activeOrigin.sourceID, mangaKey: manga.key, isNovel: novelText != nil)
            )
            .presentationDetents([.medium, .large])
            .presentationDragIndicator(.visible)
        }
        .sheet(isPresented: $showsChapterList) {
            chapterListSheet
                .presentationDetents([.medium, .large])
                .presentationDragIndicator(.visible)
        }
        .sheet(isPresented: $showsBookmarksSheet) {
            mangaBookmarksSheet
                .presentationDetents([.medium, .large])
                .presentationDragIndicator(.visible)
        }
        .sheet(isPresented: $showsVocabulary) {
            NavigationStack {
                CommunityVocabularyView(
                    scopedSource: CommunityVocabularyBook.Source(
                        workKey: CommunityVocabularyBook.opaqueWorkKey(sourceID: activeOrigin.sourceID, mangaKey: manga.key),
                        workTitle: CommunityMangaTitle.cleaned(manga.title, sourceID: activeOrigin.sourceID),
                        chapterTitle: activeChapter.communityDisplayTitle,
                        pageNumber: novelText == nil ? currentIndex + 1 : nil
                    ),
                    isPrivateOrigin: policy.isPrivate,
                    presentedAsSheet: true
                )
            }
            .presentationDetents([.medium, .large])
            .presentationDragIndicator(.visible)
        }
        .sheet(isPresented: $showsCompactOCRSheet) {
            MobileReaderOCRInspector(
                pages: effectiveOCRCandidates,
                sourceContext: CommunityPageOCRSourceContext(
                    sourceID: activeOrigin.sourceID,
                    mangaKey: manga.key,
                    workTitle: CommunityMangaTitle.cleaned(manga.title, sourceID: activeOrigin.sourceID),
                    chapterTitle: activeChapter.communityDisplayTitle,
                    isPrivate: policy.isPrivate
                ),
                isEmbeddedInSheet: true,
                onOpenVocabulary: {
                    showsCompactOCRSheet = false
                    showsVocabulary = true
                },
                onClose: {
                    showsCompactOCRSheet = false
                }
            )
            .presentationDetents([.medium, .large])
            .presentationDragIndicator(.visible)
        }
    }

    @ViewBuilder
    private func readerContent(for mode: ResolvedMode) -> some View {
        if isLoadingChapter && pageSource == nil && novelText == nil {
            VStack(spacing: 12) {
                ProgressView()
                Text("正在加载「\(activeChapter.communityDisplayTitle)」…")
                    .font(.footnote)
                    .foregroundStyle(.secondary)
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)
            .contentShape(Rectangle())
            .onTapGesture(perform: toggleTools)
        } else if let loadError, pageSource == nil && novelText == nil {
            ContentUnavailableView {
                Label("章节加载失败", systemImage: "exclamationmark.triangle")
            } description: {
                Text(loadError)
            } actions: {
                Button("重试") {
                    Task { await loadActiveChapter() }
                }
                .buttonStyle(.glassProminent)
                Button("关闭阅读器") { dismiss() }
            }
        } else {
            switch mode {
            case .loading:
                ProgressView("正在加载章节…")
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
                    .contentShape(Rectangle())
                    .onTapGesture(perform: toggleTools)
            case .novel:
                if let text = novelText {
                    MobileNovelReader(
                        policy: policy,
                        sourceID: activeOrigin.sourceID,
                        mangaKey: manga.key,
                        bookTitle: CommunityMangaTitle.cleaned(manga.title, sourceID: activeOrigin.sourceID),
                        chapter: activeChapter,
                        rawText: text,
                        showsTools: showsTools,
                        initialOffsetOverride: localInitialTextOffset,
                        onTextOffsetChange: localOffsetWriter,
                        onToggleTools: toggleTools,
                        onReadingScrollStart: autoHideToolsOnScroll,
                        onNextChapter: { switchChapter(nextChapter, emptyNotice: "已经是最新一章") },
                        onPreviousChapter: { switchChapter(previousChapter, emptyNotice: "已经是第一章") }
                    )
                }
            case .webtoon:
                if let pageSource {
                    MobileWebtoonReader(
                        policy: policy,
                        pageSource: pageSource,
                        manga: manga,
                        chapter: activeChapter,
                        nextChapter: nextChapter,
                        preloader: preloader,
                        preloadCount: mangaPrefs.pagesToPreload,
                        currentIndex: $currentIndex,
                        onSaveImage: savePageImage,
                        onCurrentImageChange: { currentPageImage = $0 },
                        onToggleTools: toggleTools,
                        onReadingScrollStart: autoHideToolsOnScroll,
                        onNextChapter: { switchChapter(nextChapter, emptyNotice: "已经是最后一话") }
                    )
                }
            case .paged(let rightToLeft):
                if let pageSource {
                    MobileMangaPagedReader(
                        policy: policy,
                        pageSource: pageSource,
                        manga: manga,
                        chapter: activeChapter,
                        nextChapter: nextChapter,
                        preloader: preloader,
                        rightToLeft: rightToLeft,
                        pagedLayout: overrides.layout ?? mangaPrefs.layout,
                        firstPageAlone: overrides.firstPageAlone ?? mangaPrefs.firstPageAlone,
                        horizontalSpacing: CGFloat(
                            CommunityMangaPreferences.clampedHorizontalSpacing(overrides.horizontalSpacing ?? mangaPrefs.horizontalSpacing)
                        ),
                        preloadCount: mangaPrefs.pagesToPreload,
                        turnStyle: mangaPrefs.turnAnimationEnabled ? mangaPrefs.turnAnimationStyle : nil,
                        paper: readerBackground(for: mode),
                        currentIndex: $currentIndex,
                        rotations: $rotations,
                        singlePageOverrides: $singlePageOverrides,
                        onSaveImage: savePageImage,
                        onCurrentImageChange: { currentPageImage = $0 },
                        onSpreadPagesChange: { spreadOCRCandidates = $0 },
                        onVisibleSpreadChange: { visibleSpreadRange = $0 },
                        onZoomStateChange: { isPagedZoomed = $0 },
                        onToggleTools: toggleTools,
                        onNextChapter: { switchChapter(nextChapter, emptyNotice: "已经是最后一话") },
                        onPreviousChapter: { switchChapter(previousChapter, emptyNotice: "已经是第一话") }
                    )
                }
            }
        }
    }

    private enum PadDisplaySegment: String, CaseIterable {
        case single = "单页"
        case doubleRTL = "双页右开"
        case webtoon = "条漫"
    }

    private func activePadSegment(for mode: ResolvedMode) -> PadDisplaySegment {
        switch mode {
        case .webtoon:
            return .webtoon
        case .paged:
            let layout = overrides.layout ?? mangaPrefs.layout
            return layout == .single ? .single : .doubleRTL
        case .loading, .novel:
            return .doubleRTL
        }
    }

    private func selectPadSegment(_ segment: PadDisplaySegment) {
        switch segment {
        case .single:
            overrides.mode = .rightToLeft
            overrides.layout = .single
        case .doubleRTL:
            overrides.mode = .rightToLeft
            overrides.layout = .double
        case .webtoon:
            overrides.mode = .webtoon
        }
    }

    private var activeEnhancement: CommunityImageEnhancement {
        overrides.enhancement ?? mangaPrefs.enhancement
    }

    private func updateEnhancement(_ mutate: (inout CommunityImageEnhancement) -> Void) {
        var next = activeEnhancement
        mutate(&next)
        overrides.enhancement = next
    }

    private func padPageCounterText(for mode: ResolvedMode, totalPages: Int) -> String {
        guard totalPages > 0 else { return "0 / 0" }
        if case .paged = mode,
           let spread = visibleSpreadRange,
           spread.lowerBound < spread.upperBound {
            return "\(spread.lowerBound + 1)–\(spread.upperBound + 1) / \(totalPages)"
        }
        return "\(min(currentIndex + 1, totalPages)) / \(totalPages)"
    }

    private func padChromeOverlay(for mode: ResolvedMode) -> some View {
        let totalPages = pageSource?.count ?? 0
        let scheme = effectiveColorScheme(for: mode)
        let isDark = scheme == .dark
        let selectedSegment = activePadSegment(for: mode)
        let activeSegFill = isDark ? Color.white.opacity(0.22) : Color.black.opacity(0.11)
        let prominentFill: Color = isDark ? Color.white.opacity(0.94) : Color(red: 0.08, green: 0.08, blue: 0.10)
        let prominentFg: Color = isDark ? .black : .white
        let enhancementActive = activeEnhancement != .init()

        return VStack(spacing: 0) {
            HStack(spacing: 10) {
                GlassEffectContainer(spacing: 8) {
                    HStack(spacing: 8) {
                        Button {
                            dismiss()
                        } label: {
                            HStack(spacing: 5) {
                                Image(systemName: "chevron.backward")
                                    .font(.footnote.weight(.semibold))
                                Text("返回书库")
                                    .font(.footnote.weight(.medium))
                            }
                            .foregroundStyle(.primary)
                            .padding(.horizontal, 14)
                            .frame(minHeight: 44)
                            .contentShape(Capsule())
                        }
                        .buttonStyle(.plain)
                        .modifier(ReaderGlassCapsuleModifier(reduceTransparency: reduceTransparency, contrast: colorSchemeContrast))

                        Button {
                            showsChapterList = true
                        } label: {
                            HStack(spacing: 6) {
                                if policy.isPrivate {
                                    Image(systemName: "eye.slash")
                                        .font(.caption.weight(.semibold))
                                }
                                Text(CommunityMangaTitle.cleaned(manga.title, sourceID: activeOrigin.sourceID))
                                    .font(.footnote.weight(.semibold))
                                    .foregroundStyle(.primary)
                                    .lineLimit(1)
                                Text("·")
                                    .foregroundStyle(.tertiary)
                                Text(activeChapter.communityDisplayTitle)
                                    .font(.footnote)
                                    .foregroundStyle(.secondary)
                                    .lineLimit(1)
                                Image(systemName: "chevron.down")
                                    .font(.caption2.weight(.semibold))
                                    .foregroundStyle(.secondary)
                            }
                            .padding(.horizontal, 14)
                            .frame(minHeight: 44)
                            .contentShape(Capsule())
                        }
                        .buttonStyle(.plain)
                        .modifier(ReaderGlassCapsuleModifier(reduceTransparency: reduceTransparency, contrast: colorSchemeContrast))
                    }
                }

                Spacer(minLength: 10)

                GlassEffectContainer(spacing: 8) {
                    HStack(spacing: 8) {
                        HStack(spacing: 2) {
                            ForEach(PadDisplaySegment.allCases, id: \.self) { seg in
                                let isSelected = selectedSegment == seg
                                Button {
                                    withAnimation(reduceMotion ? nil : .snappy(duration: 0.2)) {
                                        selectPadSegment(seg)
                                    }
                                } label: {
                                    Text(seg.rawValue)
                                        .font(.footnote.weight(isSelected ? .semibold : .medium))
                                        .foregroundStyle(isSelected ? .primary : .secondary)
                                        .padding(.horizontal, 11)
                                        .frame(minHeight: 36)
                                        .background {
                                            if isSelected {
                                                Capsule().fill(activeSegFill)
                                            }
                                        }
                                        .frame(minHeight: 44)
                                        .contentShape(Capsule())
                                }
                                .buttonStyle(.plain)
                            }
                        }
                        .padding(.horizontal, 4)
                        .modifier(ReaderGlassCapsuleModifier(reduceTransparency: reduceTransparency, contrast: colorSchemeContrast))

                        Menu {
                            Toggle("自动裁切白边", isOn: Binding(
                                get: { activeEnhancement.trim },
                                set: { enabled in updateEnhancement { $0.trim = enabled } }
                            ))

                            Picker("对比度", selection: Binding(
                                get: { activeEnhancement.contrast },
                                set: { value in updateEnhancement { $0.contrast = value } }
                            )) {
                                Text("减弱 (-2)").tag(-2)
                                Text("柔和 (-1)").tag(-1)
                                Text("默认 (0)").tag(0)
                                Text("增强 (+1)").tag(1)
                                Text("鲜明 (+2)").tag(2)
                                Text("高反差 (+3)").tag(3)
                            }

                            Picker("锐化清晰度", selection: Binding(
                                get: { activeEnhancement.sharpness },
                                set: { value in updateEnhancement { $0.sharpness = value } }
                            )) {
                                Text("关闭 (0)").tag(0)
                                Text("轻度 (+1)").tag(1)
                                Text("标准 (+2)").tag(2)
                                Text("强力 (+3)").tag(3)
                            }

                            if enhancementActive || overrides.enhancement != nil {
                                Divider()
                                Button("恢复默认画质") {
                                    overrides.enhancement = nil
                                }
                            }
                        } label: {
                            HStack(spacing: 5) {
                                Image(systemName: "sparkles")
                                    .font(.caption.weight(.semibold))
                                Text("画质增强")
                                    .font(.footnote.weight(.medium))
                                if enhancementActive {
                                    Circle()
                                        .fill(Color.primary)
                                        .frame(width: 5, height: 5)
                                }
                            }
                            .foregroundStyle(.primary)
                            .padding(.horizontal, 13)
                            .frame(minHeight: 44)
                            .contentShape(Capsule())
                        }
                        .modifier(ReaderGlassCapsuleModifier(reduceTransparency: reduceTransparency, contrast: colorSchemeContrast))

                        if !policy.isPrivate {
                            let activeBM = currentMangaPageBookmark
                            Button {
                                toggleCurrentMangaBookmark()
                            } label: {
                                Image(systemName: activeBM != nil ? "bookmark.fill" : "bookmark")
                                    .font(.subheadline.weight(.semibold))
                                    .foregroundStyle(activeBM != nil ? prominentFg : .primary)
                                    .frame(width: 44, height: 44)
                                    .shioriMobileGlassCapsule(
                                        tint: activeBM != nil ? prominentFill : nil,
                                        interactive: true,
                                        prominent: activeBM != nil
                                    )
                                    .contentShape(Circle())
                            }
                            .buttonStyle(.plain)
                            .accessibilityLabel(activeBM != nil ? "移除当前页书签" : "添加当前页书签")

                            if !currentMangaBookmarks.isEmpty {
                                Button {
                                    newMangaBookmarkNote = activeBM?.label ?? ""
                                    showsBookmarksSheet = true
                                } label: {
                                    HStack(spacing: 4) {
                                        Image(systemName: "list.star")
                                            .font(.caption.weight(.semibold))
                                        Text("\(currentMangaBookmarks.count)")
                                            .font(.footnote.weight(.semibold).monospacedDigit())
                                    }
                                    .foregroundStyle(.primary)
                                    .padding(.horizontal, 12)
                                    .frame(minHeight: 44)
                                    .contentShape(Capsule())
                                }
                                .buttonStyle(.plain)
                                .modifier(ReaderGlassCapsuleModifier(reduceTransparency: reduceTransparency, contrast: colorSchemeContrast))
                                .accessibilityLabel("页面书签列表")
                            }
                        }

                        Button {
                            withAnimation(reduceMotion ? nil : .snappy(duration: 0.24)) {
                                showsOCRInspector.toggle()
                            }
                        } label: {
                            HStack(spacing: 5) {
                                Image(systemName: "text.viewfinder")
                                    .font(.footnote.weight(.semibold))
                                Text("页面查词")
                                    .font(.footnote.weight(.semibold))
                            }
                            .foregroundStyle(showsOCRInspector ? prominentFg : .primary)
                            .padding(.horizontal, 14)
                            .frame(minHeight: 44)
                            .shioriMobileGlassCapsule(
                                tint: showsOCRInspector ? prominentFill : nil,
                                interactive: true,
                                prominent: showsOCRInspector
                            )
                            .contentShape(Capsule())
                        }
                        .buttonStyle(.plain)

                        Menu {
                            Button("阅读与排版设置", systemImage: "slider.horizontal.3") {
                                showsSettings = true
                            }
                            Button("章节目录", systemImage: "list.bullet") {
                                showsChapterList = true
                            }
                            if !policy.isPrivate {
                                Button("页面书签（\(currentMangaBookmarks.count)）", systemImage: "bookmark") {
                                    newMangaBookmarkNote = currentMangaPageBookmark?.label ?? ""
                                    showsBookmarksSheet = true
                                }
                            }
                            if case .paged = mode {
                                Button("旋转当前页", systemImage: "rotate.right") {
                                    rotateCurrentPage()
                                }
                            }
                            if let image = currentPageImage {
                                ShareLink(
                                    item: Image(uiImage: image),
                                    preview: SharePreview(activeChapter.communityDisplayTitle, image: Image(uiImage: image))
                                ) {
                                    Label("保存或分享当前页", systemImage: "square.and.arrow.up")
                                }
                            }
                            Divider()
                            Button("生词本与阅读笔记", systemImage: "text.book.closed") {
                                showsVocabulary = true
                            }
                        } label: {
                            Image(systemName: "ellipsis")
                                .font(.subheadline.weight(.semibold))
                                .foregroundStyle(.primary)
                                .frame(width: 44, height: 44)
                                .contentShape(Circle())
                        }
                        .modifier(ReaderGlassCircleModifier(reduceTransparency: reduceTransparency, contrast: colorSchemeContrast))
                        .accessibilityLabel("更多阅读操作")
                    }
                }
            }
            .padding(.horizontal, 14)
            .padding(.top, 10)

            Spacer()

            GlassEffectContainer(spacing: 8) {
                HStack(spacing: 8) {
                    Button {
                        switchChapter(previousChapter, emptyNotice: "已经是第一话")
                    } label: {
                        Image(systemName: "chevron.backward")
                            .font(.subheadline.weight(.semibold))
                            .foregroundStyle(previousChapter == nil ? .tertiary : .primary)
                            .frame(width: 44, height: 44)
                            .contentShape(Circle())
                    }
                    .buttonStyle(.plain)
                    .disabled(previousChapter == nil)
                    .modifier(ReaderGlassCircleModifier(reduceTransparency: reduceTransparency, contrast: colorSchemeContrast))
                    .accessibilityLabel("上一话")

                    HStack(spacing: 12) {
                        Text(padPageCounterText(for: mode, totalPages: totalPages))
                            .font(.caption.weight(.semibold).monospacedDigit())
                            .foregroundStyle(.primary)
                            .fixedSize()

                        if totalPages > 1 {
                            Slider(
                                value: Binding(
                                    get: { Double(currentIndex) },
                                    set: { currentIndex = Int($0.rounded()) }
                                ),
                                in: 0...Double(max(totalPages - 1, 1)),
                                step: 1
                            )
                            .tint(.primary)
                        } else {
                            Spacer(minLength: 24)
                        }

                        Button {
                            withAnimation(reduceMotion ? nil : .snappy(duration: 0.24)) {
                                showsOCRInspector.toggle()
                            }
                        } label: {
                            HStack(spacing: 4) {
                                Image(systemName: "text.viewfinder")
                                    .font(.caption.weight(.semibold))
                                Text("查词")
                                    .font(.caption.weight(.medium))
                            }
                            .foregroundStyle(showsOCRInspector ? .primary : .secondary)
                            .padding(.horizontal, 10)
                            .frame(minHeight: 32)
                            .background(
                                showsOCRInspector
                                    ? Color.primary.opacity(isDark ? 0.16 : 0.10)
                                    : Color.clear,
                                in: Capsule()
                            )
                            .frame(minWidth: 44, minHeight: 44)
                            .contentShape(Rectangle())
                        }
                        .buttonStyle(.plain)
                    }
                    .padding(.horizontal, 16)
                    .frame(maxWidth: 520, minHeight: 46)
                    .modifier(ReaderGlassCapsuleModifier(reduceTransparency: reduceTransparency, contrast: colorSchemeContrast))

                    Button {
                        switchChapter(nextChapter, emptyNotice: "已经是最后一话")
                    } label: {
                        Image(systemName: "chevron.forward")
                            .font(.subheadline.weight(.semibold))
                            .foregroundStyle(nextChapter == nil ? .tertiary : .primary)
                            .frame(width: 44, height: 44)
                            .contentShape(Circle())
                    }
                    .buttonStyle(.plain)
                    .disabled(nextChapter == nil)
                    .modifier(ReaderGlassCircleModifier(reduceTransparency: reduceTransparency, contrast: colorSchemeContrast))
                    .accessibilityLabel("下一话")
                }
            }
            .padding(.leading, 14)
            .padding(.trailing, showsInspectorPane ? 332 : 14)
            .padding(.bottom, 14)
            .animation(reduceMotion ? nil : .snappy(duration: 0.24), value: showsInspectorPane)
        }
        .dynamicTypeSize(...DynamicTypeSize.xxxLarge)
    }

    private func chromeOverlay(for mode: ResolvedMode) -> some View {
        let totalPages = pageSource?.count ?? 0
        return VStack {
            GlassEffectContainer(spacing: 8) {
                HStack(spacing: 8) {
                    Button {
                        dismiss()
                    } label: {
                        Image(systemName: "chevron.backward")
                            .font(.headline)
                            .frame(width: 44, height: 44)
                            .contentShape(Circle())
                    }
                    .modifier(ReaderGlassCircleModifier(reduceTransparency: reduceTransparency, contrast: colorSchemeContrast))
                    .accessibilityLabel("返回")

                    VStack(alignment: .leading, spacing: 2) {
                        HStack(spacing: 5) {
                            if policy.isPrivate {
                                Label("无痕", systemImage: "eye.slash").font(.caption2.bold()).fixedSize()
                            }
                            Text(CommunityMangaTitle.cleaned(manga.title, sourceID: activeOrigin.sourceID))
                                .font(.subheadline.weight(.semibold))
                                .lineLimit(1)
                            if activeOrigin.downloadFolderID != nil {
                                Text("离线")
                                    .font(.caption2.weight(.semibold))
                                    .padding(.horizontal, 5)
                                    .padding(.vertical, 1)
                                    .background(Capsule().fill(Color.accentColor.opacity(0.2)))
                            } else if activeOrigin.isLocal {
                                Text("本地")
                                    .font(.caption2.weight(.semibold))
                                    .padding(.horizontal, 5)
                                    .padding(.vertical, 1)
                                    .background(Capsule().fill(Color.secondary.opacity(0.22)))
                            }
                        }
                        Text(activeChapter.communityDisplayTitle)
                            .font(.caption)
                            .foregroundStyle(.secondary)
                            .lineLimit(1)
                    }
                    .padding(.horizontal, 12)
                    .frame(maxWidth: .infinity, minHeight: 44, alignment: .leading)
                    .modifier(ReaderGlassCapsuleModifier(reduceTransparency: reduceTransparency, contrast: colorSchemeContrast))

                    if !policy.isPrivate, novelText == nil {
                        let activeBM = currentMangaPageBookmark
                        Button {
                            toggleCurrentMangaBookmark()
                        } label: {
                            Image(systemName: activeBM != nil ? "bookmark.fill" : "bookmark")
                                .font(.body.weight(.medium))
                                .foregroundStyle(activeBM != nil ? Color.accentColor : Color.primary)
                                .frame(width: 44, height: 44)
                                .contentShape(Circle())
                        }
                        .modifier(ReaderGlassCircleModifier(reduceTransparency: reduceTransparency, contrast: colorSchemeContrast))
                        .accessibilityLabel(activeBM != nil ? "移除当前页书签" : "添加当前页书签")
                    }

                    Button {
                        showsChapterList = true
                    } label: {
                        Image(systemName: "list.bullet")
                            .font(.body.weight(.medium))
                            .frame(width: 44, height: 44)
                            .contentShape(Circle())
                    }
                    .modifier(ReaderGlassCircleModifier(reduceTransparency: reduceTransparency, contrast: colorSchemeContrast))
                    .accessibilityLabel("章节目录")

                    Button {
                        showsSettings = true
                    } label: {
                        Image(systemName: "slider.horizontal.3")
                            .font(.body.weight(.medium))
                            .frame(width: 44, height: 44)
                            .contentShape(Circle())
                    }
                    .modifier(ReaderGlassCircleModifier(reduceTransparency: reduceTransparency, contrast: colorSchemeContrast))
                    .accessibilityLabel("阅读设置")

                    Menu {
                        if !policy.isPrivate, novelText == nil {
                            Button("页面书签（\(currentMangaBookmarks.count)）", systemImage: "bookmark") {
                                newMangaBookmarkNote = currentMangaPageBookmark?.label ?? ""
                                showsBookmarksSheet = true
                            }
                        }
                        if case .paged = mode {
                            Button("旋转当前页", systemImage: "rotate.right") {
                                rotateCurrentPage()
                            }
                        }
                        if let image = currentPageImage, novelText == nil {
                            ShareLink(
                                item: Image(uiImage: image),
                                preview: SharePreview(activeChapter.communityDisplayTitle, image: Image(uiImage: image))
                            ) {
                                Label("保存或分享当前页", systemImage: "square.and.arrow.up")
                            }
                        }
                        Button("生词与笔记", systemImage: "text.book.closed") {
                            showsVocabulary = true
                        }
                    } label: {
                        Image(systemName: "ellipsis")
                            .font(.body.weight(.semibold))
                            .frame(width: 44, height: 44)
                            .contentShape(Circle())
                    }
                    .modifier(ReaderGlassCircleModifier(reduceTransparency: reduceTransparency, contrast: colorSchemeContrast))
                    .accessibilityLabel("更多阅读操作")
                }
            }
            .padding(.horizontal, 12)
            .padding(.top, 8)
            .highPriorityGesture(pullDownDismissGesture)

            Spacer()

            if isScrubbingPages && novelText == nil && totalPages > 1 {
                let pageNum = min(currentIndex + 1, totalPages)
                let percent = Int((Double(pageNum) / Double(totalPages) * 100).rounded())
                Text("第 \(pageNum) / \(totalPages) 页 · \(percent)%")
                    .font(.caption.weight(.semibold).monospacedDigit())
                    .foregroundStyle(.primary)
                    .padding(.horizontal, 14)
                    .padding(.vertical, 7)
                    .modifier(ReaderGlassCapsuleModifier(reduceTransparency: reduceTransparency, contrast: colorSchemeContrast))
                    .padding(.bottom, 8)
                    .transition(.opacity.combined(with: .scale(scale: 0.94)))
            }

            VStack(spacing: 8) {
                if novelText == nil && totalPages > 1 {
                    HStack(spacing: 12) {
                        Text("\(currentIndex + 1)")
                            .font(.caption.monospacedDigit())
                            .frame(minWidth: 28, alignment: .trailing)

                        Slider(
                            value: Binding(
                                get: { Double(currentIndex) },
                                set: { newVal in
                                    let next = Int(newVal.rounded())
                                    if next != currentIndex {
                                        currentIndex = next
                                        if isScrubbingPages && next != lastScrubHapticPage {
                                            lastScrubHapticPage = next
                                            MobileHaptics.selection()
                                        }
                                    }
                                }
                            ),
                            in: 0...Double(max(totalPages - 1, 1)),
                            step: 1,
                            onEditingChanged: { editing in
                                withAnimation(.snappy(duration: 0.18)) {
                                    isScrubbingPages = editing
                                }
                                if editing {
                                    lastScrubHapticPage = currentIndex
                                    MobileHaptics.light()
                                }
                            }
                        )
                        .tint(.primary)

                        Text("\(totalPages)")
                            .font(.caption.monospacedDigit())
                            .frame(minWidth: 28, alignment: .leading)
                    }
                }

                HStack {
                    Button {
                        switchChapter(previousChapter, emptyNotice: "已经是第一话")
                    } label: {
                        Label("上一话", systemImage: "backward.end")
                            .font(.subheadline.weight(.medium))
                            .frame(minHeight: 44)
                    }
                    .disabled(previousChapter == nil)

                    Spacer()

                    if novelText == nil && currentPageImage != nil {
                        Button {
                            MobileHaptics.light()
                            showsCompactOCRSheet = true
                        } label: {
                            HStack(spacing: 5) {
                                Image(systemName: "text.viewfinder")
                                    .font(.caption.weight(.semibold))
                                Text("查词")
                                    .font(.footnote.weight(.semibold))
                            }
                            .foregroundStyle(.primary)
                            .padding(.horizontal, 14)
                            .frame(minHeight: 34)
                            .background(
                                Color.primary.opacity(effectiveColorScheme(for: mode) == .dark ? 0.14 : 0.08),
                                in: Capsule()
                            )
                            .overlay {
                                Capsule().strokeBorder(
                                    ShioriTheme.cardBorder(for: effectiveColorScheme(for: mode), contrast: colorSchemeContrast),
                                    lineWidth: colorSchemeContrast == .increased ? 1 : 0.5
                                )
                            }
                            .frame(minWidth: 44, minHeight: 44)
                            .contentShape(Rectangle())
                        }
                        .buttonStyle(.plain)
                        .accessibilityLabel("页面识别与查词")

                        Spacer()
                    }

                    Button {
                        switchChapter(nextChapter, emptyNotice: "已经是最后一话")
                    } label: {
                        Label("下一话", systemImage: "forward.end")
                            .font(.subheadline.weight(.medium))
                            .frame(minHeight: 44)
                    }
                    .disabled(nextChapter == nil)
                }
            }
            .padding(.horizontal, 16)
            .padding(.vertical, 10)
            .modifier(ReaderGlassBarModifier(reduceTransparency: reduceTransparency, contrast: colorSchemeContrast))
            .padding(.horizontal, 12)
            .padding(.bottom, 10)
        }
        .dynamicTypeSize(...DynamicTypeSize.xxxLarge)
    }

    private var currentMangaBookmarks: [ShioriBookmarkItem] {
        bookmarkStore.bookmarks(sourceID: activeOrigin.sourceID, bookKey: manga.key, chapterKey: activeChapter.key)
            .filter { $0.format == .cbz }
    }

    private var currentMangaPageBookmark: ShioriBookmarkItem? {
        bookmarkStore.hasPageBookmark(
            sourceID: activeOrigin.sourceID,
            bookKey: manga.key,
            chapterKey: activeChapter.key,
            page: currentIndex
        )
    }

    private var currentLocalEditionVersion: Int? {
        if case .local(let document, _, _) = activeOrigin {
            return document.shioriEdition?.version
        }
        return nil
    }

    private func toggleCurrentMangaBookmark() {
        guard !policy.isPrivate, novelText == nil else { return }
        MobileHaptics.light()
        if let existing = currentMangaPageBookmark {
            bookmarkStore.remove(id: existing.id)
            showEdgeNotice("已移除第 \(currentIndex + 1) 页书签")
        } else {
            _ = bookmarkStore.add(
                sourceID: activeOrigin.sourceID,
                bookKey: manga.key,
                chapterKey: activeChapter.key,
                format: .cbz,
                page: currentIndex,
                editionVersion: currentLocalEditionVersion,
                isPrivate: policy.isPrivate
            )
            showEdgeNotice("已添加第 \(currentIndex + 1) 页书签")
        }
    }

    private var mangaBookmarksSheet: some View {
        let items = currentMangaBookmarks
        return NavigationStack {
            List {
                if !policy.isPrivate {
                    Section("当前阅读位置（第 \(currentIndex + 1) 页）") {
                        TextField("书签备注（可选）", text: $newMangaBookmarkNote)
                        if let existing = currentMangaPageBookmark {
                            Button("更新当前页书签备注", systemImage: "pencil") {
                                bookmarkStore.updateLabel(id: existing.id, label: newMangaBookmarkNote)
                                MobileHaptics.success()
                            }
                            Button("移除当前页书签", systemImage: "bookmark.slash", role: .destructive) {
                                bookmarkStore.remove(id: existing.id)
                                newMangaBookmarkNote = ""
                                MobileHaptics.light()
                            }
                        } else {
                            Button("保存第 \(currentIndex + 1) 页为书签", systemImage: "bookmark.fill") {
                                _ = bookmarkStore.add(
                                    sourceID: activeOrigin.sourceID,
                                    bookKey: manga.key,
                                    chapterKey: activeChapter.key,
                                    format: .cbz,
                                    page: currentIndex,
                                    label: newMangaBookmarkNote,
                                    editionVersion: currentLocalEditionVersion,
                                    isPrivate: policy.isPrivate
                                )
                                newMangaBookmarkNote = ""
                                MobileHaptics.success()
                            }
                        }
                    }
                }

                Section("已存页面书签（\(items.count)）") {
                    if items.isEmpty {
                        Text("还没有保存页面书签。点击阅读器顶栏书签图标即可一键标记当前页。")
                            .font(.footnote)
                            .foregroundStyle(.secondary)
                    } else {
                        ForEach(items) { bm in
                            Button {
                                currentIndex = min(max(0, bm.page), max(0, (pageSource?.count ?? 1) - 1))
                                showsBookmarksSheet = false
                                MobileHaptics.selection()
                            } label: {
                                HStack {
                                    VStack(alignment: .leading, spacing: 3) {
                                        Text(bm.label.isEmpty ? bm.displayLocator : "\(bm.displayLocator) · \(bm.label)")
                                            .font(.subheadline.weight(.medium))
                                            .foregroundStyle(bm.page == currentIndex ? Color.accentColor : Color.primary)
                                    }
                                    Spacer()
                                    if bm.page == currentIndex {
                                        Image(systemName: "checkmark.circle.fill")
                                            .foregroundStyle(.tint)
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
            }
            .navigationTitle("页面书签")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .confirmationAction) {
                    Button("完成") { showsBookmarksSheet = false }
                }
            }
        }
    }

    private var chapterListSheet: some View {
        NavigationStack {
            List(chapters, id: \.key) { item in
                Button {
                    guard !item.locked else { return }
                    showsChapterList = false
                    switchChapter(item, emptyNotice: nil)
                } label: {
                    HStack {
                        Text(item.communityDisplayTitle)
                            .foregroundStyle(item.locked ? .secondary : .primary)
                            .fontWeight(item.key == activeChapter.key ? .semibold : .regular)
                        Spacer()
                        if item.key == activeChapter.key {
                            Image(systemName: "book.fill")
                                .foregroundStyle(.tint)
                        } else if item.locked {
                            Image(systemName: "lock.fill")
                                .foregroundStyle(.secondary)
                        }
                    }
                }
            }
            .navigationTitle("章节目录")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .confirmationAction) {
                    Button("关闭") { showsChapterList = false }
                }
            }
        }
    }

    private var activeChapterIndex: Int? {
        chapters.firstIndex { $0.key == activeChapter.key }
    }

    private var nextChapter: AidokuMacRunner.Chapter? {
        guard let index = activeChapterIndex, index > 0 else { return nil }
        return chapters[0..<index].reversed().first { !$0.locked }
    }

    private var previousChapter: AidokuMacRunner.Chapter? {
        guard let index = activeChapterIndex, index + 1 < chapters.count else { return nil }
        return chapters[(index + 1)...].first { !$0.locked }
    }

    private var isKnownNovelOrigin: Bool {
        switch activeOrigin {
        case .local(let document, _, _):
            return document.novelText != nil
        case .downloaded(let copy):
            return !copy.pageKinds.isEmpty && copy.pageKinds.allSatisfy { $0 == .txt }
        case .online:
            return false
        }
    }

    private func resolvedMode() -> ResolvedMode {
        if novelText != nil || isKnownNovelOrigin || (isLoadingChapter && lastLoadedWasNovel) {
            return .novel
        }
        if isLoadingChapter && pageSource == nil {
            return .loading
        }
        let selected = overrides.mode ?? mangaPrefs.mode
        switch selected {
        case .webtoon:
            return .webtoon
        case .leftToRight:
            return .paged(rightToLeft: false)
        case .rightToLeft:
            return .paged(rightToLeft: true)
        case .automatic:
            switch manga.viewer {
            case .webtoon:
                return .webtoon
            case .leftToRight:
                return .paged(rightToLeft: false)
            case .rightToLeft:
                return .paged(rightToLeft: true)
            default:
                if detectedAutoMode == .webtoon {
                    return .webtoon
                }
                return .paged(rightToLeft: true)
            }
        }
    }

    private var unoverriddenSystemScheme: ColorScheme {
        let scenes = UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }
        let style = (scenes.first(where: { $0.activationState == .foregroundActive }) ?? scenes.first)?
            .traitCollection.userInterfaceStyle
        switch style {
        case .dark: return .dark
        case .light: return .light
        default: return systemScheme
        }
    }

    private func readerBackground(for mode: ResolvedMode) -> Color {
        switch mode {
        case .loading:
            mangaPrefs.background.color(following: unoverriddenSystemScheme)
        case .novel:
            Color(uiColor: novelPrefs.theme.paperColor)
        case .webtoon, .paged:
            mangaPrefs.background.color(following: unoverriddenSystemScheme)
        }
    }

    /// Always return an explicit ColorScheme so SwiftUI never gets stuck on a previous
    /// `.light`/`.dark` override (for example, manga white background leaking into novels).
    private func effectiveColorScheme(for mode: ResolvedMode) -> ColorScheme {
        switch mode {
        case .loading:
            mangaPrefs.background.scheme(following: unoverriddenSystemScheme)
        case .novel:
            novelPrefs.theme.preferredColorScheme ?? unoverriddenSystemScheme
        case .webtoon, .paged:
            mangaPrefs.background.scheme(following: unoverriddenSystemScheme)
        }
    }

    private func toggleTools() {
        withAnimation(.easeInOut(duration: 0.18)) {
            showsTools.toggle()
        }
    }

    private func savePageImage(_ image: UIImage, at index: Int) {
        guard !savingPage else { return }
        savingPage = true
        Task {
            defer { savingPage = false }
            let access = await PHPhotoLibrary.requestAuthorization(for: .addOnly)
            switch access {
            case .authorized, .limited:
                do {
                    try await PHPhotoLibrary.shared().performChanges {
                        PHAssetChangeRequest.creationRequestForAsset(from: image)
                    }
                    MobileHaptics.success()
                    showEdgeNotice("第 \(index + 1) 页已保存到照片")
                } catch {
                    MobileHaptics.warning()
                    showEdgeNotice("保存图片失败，请稍后重试")
                }
            case .denied:
                photoAccessDenied = true
            default:
                showEdgeNotice("此设备不允许向照片添加图片")
            }
        }
    }

    private func rotateCurrentPage() {
        let next = (rotations[currentIndex] ?? .original).turnedClockwise
        rotations[currentIndex] = next == .original ? nil : next
        MobileHaptics.light()
        let progress = CommunityChapterProgress(sourceID: activeOrigin.sourceID, mangaKey: manga.key, chapterKey: activeChapter.key)
        policy.record { progress.savePageRotation(next, at: currentIndex) }
    }

    private func switchChapter(_ target: AidokuMacRunner.Chapter?, emptyNotice: String?) {
        guard let target else {
            if let emptyNotice {
                MobileHaptics.warning()
                showEdgeNotice(emptyNotice)
            }
            return
        }
        guard target.key != activeChapter.key else { return }
        guard let nextOrigin = originForChapter(target) else {
            MobileHaptics.warning()
            showEdgeNotice("该章节没有可用的离线副本，且图源未打开。")
            return
        }
        guard !target.locked else {
            MobileHaptics.warning()
            showEdgeNotice("该章节已锁定")
            return
        }
        MobileHaptics.light()
        isLoadingChapter = true
        preloader.enterChapter(target.key)
        currentPageImage = nil
        spreadOCRCandidates = []
        visibleSpreadRange = nil
        activeOrigin = nextOrigin
        activeChapter = target
    }

    private func showEdgeNotice(_ text: String) {
        withAnimation { edgeNotice = text }
        Task {
            try? await Task.sleep(for: .seconds(1.5))
            if edgeNotice == text {
                withAnimation { edgeNotice = nil }
            }
        }
    }

    private var localInitialTextOffset: Int? {
        guard case .local(let document, let shelfID, _) = activeOrigin else { return nil }
        return LocalComicReadingPosition.textOffset(url: document.url, shelfID: shelfID)
    }

    // A non-nil callback replaces community progress persistence. Supply it only for local books.
    private var localOffsetWriter: ((Int) -> Void)? {
        guard case .local(let document, let shelfID, let groupID) = activeOrigin else { return nil }
        return { offset in
            guard !managedCopyRemoved else { return }
            LocalComicReadingPosition.recordText(
                offset,
                url: document.url,
                shelfID: shelfID,
                groupID: groupID,
                edition: document.shioriEdition
            )
        }
    }

    private func loadActiveChapter() async {
        isLoadingChapter = true
        loadError = nil
        pageSource = nil
        novelText = nil
        detectedAutoMode = nil
        currentPageImage = nil
        spreadOCRCandidates = []
        visibleSpreadRange = nil

        let progress = CommunityChapterProgress(sourceID: activeOrigin.sourceID, mangaKey: manga.key, chapterKey: activeChapter.key)
        rotations = progress.pageRotations
        singlePageOverrides = progress.singlePageOverrides

        switch activeOrigin {
        case .local(let document, let shelfID, let groupID):
            if let text = document.novelText {
                lastLoadedWasNovel = true
                novelText = text
                isLoadingChapter = false
                return
            }
            lastLoadedWasNovel = false
            let localSource = MobileReaderPageSource.local(document: document, shelfID: shelfID, groupID: groupID)
            pageSource = localSource
            currentIndex = LocalComicReadingPosition.resume(url: document.url, shelfID: shelfID, pageCount: document.pageCount)
            if (overrides.mode ?? mangaPrefs.mode) == .automatic,
               case .image(let firstImage) = try? await localSource.loadPage(at: 0, chapterKey: activeChapter.key, preloader: preloader) {
                detectedAutoMode = CommunityMangaLayoutRules.detectMode(in: [firstImage.pixelSize])
            }
            isLoadingChapter = false

        case .downloaded(let copy):
            do {
                let verified = try downloads.readableCopy(folderID: copy.folderID)
                let folder = try CommunityDownloads.folder(for: verified.folderID)
                if !verified.pageKinds.isEmpty && verified.pageKinds.allSatisfy({ $0 == .txt }) {
                    let text = try await Task.detached(priority: .userInitiated) {
                        try verified.pageFiles(in: folder)
                            .map { try String(contentsOf: $0, encoding: .utf8) }
                            .joined(separator: "\n\n")
                    }.value
                    try Task.checkCancellation()
                    policy.record { history.record(manga: verified.manga, chapter: activeChapter) }
                    lastLoadedWasNovel = true
                    novelText = text
                    isLoadingChapter = false
                    return
                }
                policy.record { history.record(manga: verified.manga, chapter: activeChapter) }
                lastLoadedWasNovel = false
                let offlineSource = MobileReaderPageSource.downloaded(copy: verified, folder: folder)
                pageSource = offlineSource
                currentIndex = progress.resumePageIndex(pageCount: verified.pageKinds.count, allowsImportedResume: true)
                if (overrides.mode ?? mangaPrefs.mode) == .automatic,
                   manga.viewer == .unknown || manga.viewer == .vertical,
                   case .image(let firstImage) = try? await offlineSource.loadPage(at: 0, chapterKey: activeChapter.key, preloader: preloader) {
                    detectedAutoMode = CommunityMangaLayoutRules.detectMode(in: [firstImage.pixelSize])
                }
                isLoadingChapter = false
            } catch is CancellationError {
                if !Task.isCancelled {
                    loadError = "章节加载被中断，请重试。"
                    isLoadingChapter = false
                }
                return
            } catch {
                loadError = error.localizedDescription
                isLoadingChapter = false
            }

        case .online(let loaded):
            do {
                let fetched = try await preloader.chapterPages(source: loaded.source, manga: manga, chapter: activeChapter)
                try Task.checkCancellation()
                guard !fetched.isEmpty else {
                    loadError = "该章节没有返回可阅读内容。"
                    isLoadingChapter = false
                    return
                }

                policy.record { history.record(manga: CommunityLibraryEntry(source: loaded.source, manga: manga), chapter: activeChapter) }
                let textParts = fetched.compactMap { page -> String? in
                    if case .text(let value) = page.content { return value }
                    return nil
                }
                if !textParts.isEmpty && textParts.count == fetched.count {
                    lastLoadedWasNovel = true
                    novelText = textParts.joined(separator: "\n\n")
                    isLoadingChapter = false
                    return
                }

                lastLoadedWasNovel = false
                let onlineSource = MobileReaderPageSource.online(source: loaded.source, pages: fetched)
                pageSource = onlineSource
                currentIndex = progress.resumePageIndex(pageCount: fetched.count, allowsImportedResume: true)

                if (overrides.mode ?? mangaPrefs.mode) == .automatic,
                   manga.viewer == .unknown || manga.viewer == .vertical,
                   case .image(let firstImage) = try? await onlineSource.loadPage(at: 0, chapterKey: activeChapter.key, preloader: preloader) {
                    detectedAutoMode = CommunityMangaLayoutRules.detectMode(in: [firstImage.pixelSize])
                }
                isLoadingChapter = false
            } catch is CancellationError {
                if !Task.isCancelled {
                    loadError = "章节加载被中断，请重试。"
                    isLoadingChapter = false
                }
                return
            } catch {
                loadError = error.localizedDescription
                isLoadingChapter = false
            }
        }
    }
}

private struct ReaderGlassCircleModifier: ViewModifier {
    let reduceTransparency: Bool
    let contrast: ColorSchemeContrast
    @Environment(\.colorScheme) private var colorScheme

    func body(content: Content) -> some View {
        if reduceTransparency {
            content
                .background(ShioriTheme.card, in: Circle())
                .overlay {
                    Circle().strokeBorder(
                        ShioriTheme.cardBorder(for: colorScheme, contrast: contrast),
                        lineWidth: contrast == .increased ? 1.25 : 0.75
                    )
                }
        } else {
            content.glassEffect(.regular.interactive(), in: Circle())
        }
    }
}

private struct ReaderGlassCapsuleModifier: ViewModifier {
    let reduceTransparency: Bool
    let contrast: ColorSchemeContrast
    @Environment(\.colorScheme) private var colorScheme

    func body(content: Content) -> some View {
        if reduceTransparency {
            content
                .background(ShioriTheme.card, in: Capsule())
                .overlay {
                    Capsule().strokeBorder(
                        ShioriTheme.cardBorder(for: colorScheme, contrast: contrast),
                        lineWidth: contrast == .increased ? 1.25 : 0.75
                    )
                }
        } else {
            content.glassEffect(.regular, in: Capsule())
        }
    }
}

private struct ReaderGlassBarModifier: ViewModifier {
    let reduceTransparency: Bool
    let contrast: ColorSchemeContrast
    @Environment(\.colorScheme) private var colorScheme

    func body(content: Content) -> some View {
        let shape = RoundedRectangle(cornerRadius: 20, style: .continuous)
        if reduceTransparency {
            content
                .background(ShioriTheme.card, in: shape)
                .overlay {
                    shape.strokeBorder(
                        ShioriTheme.cardBorder(for: colorScheme, contrast: contrast),
                        lineWidth: contrast == .increased ? 1.25 : 0.75
                    )
                }
        } else {
            content.glassEffect(.regular, in: shape)
        }
    }
}
