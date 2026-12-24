import AidokuMacRunner
import SwiftUI
import UIKit

struct MobileImmersiveReader: View {
    private enum ResolvedMode {
        case novel
        case webtoon
        case paged(rightToLeft: Bool)
    }

    let loaded: LoadedCommunitySource
    let manga: AidokuMacRunner.Manga
    let chapters: [AidokuMacRunner.Chapter]

    @EnvironmentObject private var history: CommunityReadingHistory
    @Environment(\.dismiss) private var dismiss
    @Environment(\.colorScheme) private var systemScheme

    private var mangaPrefs = CommunityMangaPreferences()
    private var novelPrefs = MobileNovelPreferences()
    private var overrides: CommunityMangaOverrides

    @AppStorage("reader.mobile.imageCacheLimitMiB") private var mobileCacheLimit = MobileReaderCacheLimit.mib128
    @AppStorage("reader.mobile.keepScreenAwake") private var keepScreenAwake = true

    @State private var activeChapter: AidokuMacRunner.Chapter
    @State private var preloader: CommunityReaderPreloader
    @State private var pages: [AidokuMacRunner.Page] = []
    @State private var novelText: String?
    @State private var detectedAutoMode: CommunityMangaLayoutRules.DetectedMode?
    @State private var isLoadingChapter = true
    @State private var loadError: String?
    @State private var currentIndex = 0
    @State private var rotations: [Int: CommunityPageRotation] = [:]
    @State private var currentPageImage: UIImage?
    @State private var showsTools = false
    @State private var showsSettings = false
    @State private var showsChapterList = false
    @State private var edgeNotice: String?

    init(
        loaded: LoadedCommunitySource,
        manga: AidokuMacRunner.Manga,
        initialChapter: AidokuMacRunner.Chapter,
        chapters: [AidokuMacRunner.Chapter]
    ) {
        self.loaded = loaded
        self.manga = manga
        self.chapters = chapters
        overrides = CommunityMangaOverrides(sourceID: loaded.source.key, mangaKey: manga.key)
        _activeChapter = State(initialValue: initialChapter)
        _preloader = State(initialValue: CommunityReaderPreloader(chapterKey: initialChapter.key))
    }

    var body: some View {
        let mode = resolvedMode()

        ZStack {
            readerBackground(for: mode)
                .ignoresSafeArea()

            readerContent(for: mode)

            if showsTools {
                chromeOverlay(for: mode)
                    .transition(.opacity)
            }

            if let edgeNotice {
                VStack {
                    Spacer()
                    Text(edgeNotice)
                        .font(.footnote.weight(.medium))
                        .padding(.horizontal, 14)
                        .padding(.vertical, 8)
                        .glassEffect(.regular, in: Capsule())
                        .padding(.bottom, showsTools ? 100 : 32)
                }
                .allowsHitTesting(false)
                .transition(.opacity)
            }
        }
        .preferredColorScheme(preferredScheme(for: mode))
        .statusBarHidden(!showsTools)
        .persistentSystemOverlays(showsTools ? .automatic : .hidden)
        .task(id: activeChapter.key) {
            await loadActiveChapter()
        }
        .onAppear {
            preloader.setByteLimit(mobileCacheLimit.bytes)
            if keepScreenAwake {
                UIApplication.shared.isIdleTimerDisabled = true
            }
        }
        .onDisappear {
            UIApplication.shared.isIdleTimerDisabled = false
            preloader.close()
        }
        .onChange(of: mobileCacheLimit) { _, limit in
            preloader.setByteLimit(limit.bytes)
        }
        .onChange(of: keepScreenAwake) { _, awake in
            UIApplication.shared.isIdleTimerDisabled = awake
        }
        .onReceive(NotificationCenter.default.publisher(for: UIApplication.didReceiveMemoryWarningNotification)) { _ in
            let visible: ClosedRange<Int>? = pages.indices.contains(currentIndex) ? currentIndex...currentIndex : nil
            preloader.trimForMemoryPressure(keeping: visible)
        }
        .sheet(isPresented: $showsSettings) {
            MobileReaderSettingsView(
                scope: .manga(sourceID: loaded.source.key, mangaKey: manga.key, isNovel: novelText != nil)
            )
            .presentationDetents([.medium, .large])
        }
        .sheet(isPresented: $showsChapterList) {
            chapterListSheet
                .presentationDetents([.medium, .large])
        }
    }

    @ViewBuilder
    private func readerContent(for mode: ResolvedMode) -> some View {
        if isLoadingChapter && pages.isEmpty && novelText == nil {
            VStack(spacing: 12) {
                ProgressView()
                Text("正在加载「\(activeChapter.communityDisplayTitle)」…")
                    .font(.footnote)
                    .foregroundStyle(.secondary)
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)
            .contentShape(Rectangle())
            .onTapGesture(perform: toggleTools)
        } else if let loadError, pages.isEmpty && novelText == nil {
            ContentUnavailableView {
                Label("章节加载失败", systemImage: "exclamationmark.triangle")
            } description: {
                Text(loadError)
            } actions: {
                Button("重试") {
                    Task { await loadActiveChapter() }
                }
                .buttonStyle(.borderedProminent)
                Button("关闭阅读器") { dismiss() }
            }
        } else {
            switch mode {
            case .novel:
                if let text = novelText {
                    MobileNovelReader(
                        sourceID: loaded.source.key,
                        mangaKey: manga.key,
                        chapter: activeChapter,
                        rawText: text,
                        onToggleTools: toggleTools,
                        onNextChapter: { switchChapter(nextChapter, emptyNotice: "已经是最新一章") },
                        onPreviousChapter: { switchChapter(previousChapter, emptyNotice: "已经是第一章") }
                    )
                }
            case .webtoon:
                MobileWebtoonReader(
                    source: loaded.source,
                    manga: manga,
                    chapter: activeChapter,
                    nextChapter: nextChapter,
                    pages: pages,
                    preloader: preloader,
                    preloadCount: mangaPrefs.pagesToPreload,
                    currentIndex: $currentIndex,
                    onCurrentImageChange: { currentPageImage = $0 },
                    onToggleTools: toggleTools,
                    onNextChapter: { switchChapter(nextChapter, emptyNotice: "已经是最后一话") }
                )
            case .paged(let rightToLeft):
                MobileMangaPagedReader(
                    source: loaded.source,
                    manga: manga,
                    chapter: activeChapter,
                    nextChapter: nextChapter,
                    pages: pages,
                    preloader: preloader,
                    rightToLeft: rightToLeft,
                    pagedLayout: overrides.layout ?? mangaPrefs.layout,
                    firstPageAlone: overrides.firstPageAlone ?? mangaPrefs.firstPageAlone,
                    preloadCount: mangaPrefs.pagesToPreload,
                    animateTurns: mangaPrefs.turnAnimationEnabled,
                    currentIndex: $currentIndex,
                    rotations: $rotations,
                    onCurrentImageChange: { currentPageImage = $0 },
                    onToggleTools: toggleTools,
                    onNextChapter: { switchChapter(nextChapter, emptyNotice: "已经是最后一话") },
                    onPreviousChapter: { switchChapter(previousChapter, emptyNotice: "已经是第一话") }
                )
            }
        }
    }

    private func chromeOverlay(for mode: ResolvedMode) -> some View {
        VStack {
            // Top bar
            HStack(spacing: 10) {
                Button {
                    dismiss()
                } label: {
                    Image(systemName: "chevron.backward")
                        .font(.headline)
                        .frame(width: 36, height: 36)
                }
                .accessibilityLabel("返回")

                VStack(alignment: .leading, spacing: 2) {
                    Text(CommunityMangaTitle.cleaned(manga.title, sourceID: loaded.source.key))
                        .font(.subheadline.weight(.semibold))
                        .lineLimit(1)
                    Text(activeChapter.communityDisplayTitle)
                        .font(.caption)
                        .foregroundStyle(.secondary)
                        .lineLimit(1)
                }

                Spacer(minLength: 8)

                if case .paged = mode {
                    Button {
                        rotateCurrentPage()
                    } label: {
                        Image(systemName: "rotate.right")
                            .frame(width: 34, height: 34)
                    }
                    .accessibilityLabel("旋转当前页")
                }

                if let image = currentPageImage, novelText == nil {
                    ShareLink(
                        item: Image(uiImage: image),
                        preview: SharePreview(activeChapter.communityDisplayTitle, image: Image(uiImage: image))
                    ) {
                        Image(systemName: "square.and.arrow.up")
                            .frame(width: 34, height: 34)
                    }
                    .accessibilityLabel("保存或分享当前页")
                }

                Button {
                    showsChapterList = true
                } label: {
                    Image(systemName: "list.bullet")
                        .frame(width: 34, height: 34)
                }
                .accessibilityLabel("章节目录")

                Button {
                    showsSettings = true
                } label: {
                    Image(systemName: "slider.horizontal.3")
                        .frame(width: 34, height: 34)
                }
                .accessibilityLabel("阅读设置")
            }
            .padding(.horizontal, 12)
            .padding(.vertical, 8)
            .glassEffect(.regular, in: RoundedRectangle(cornerRadius: 18, style: .continuous))
            .padding(.horizontal, 12)
            .padding(.top, 8)

            Spacer()

            // Bottom bar
            VStack(spacing: 8) {
                if novelText == nil && pages.count > 1 {
                    HStack(spacing: 12) {
                        Text("\(currentIndex + 1)")
                            .font(.caption.monospacedDigit())
                            .frame(minWidth: 28, alignment: .trailing)

                        Slider(
                            value: Binding(
                                get: { Double(currentIndex) },
                                set: { currentIndex = Int($0.rounded()) }
                            ),
                            in: 0...Double(max(pages.count - 1, 1)),
                            step: 1
                        )

                        Text("\(pages.count)")
                            .font(.caption.monospacedDigit())
                            .frame(minWidth: 28, alignment: .leading)
                    }
                }

                HStack {
                    Button {
                        switchChapter(previousChapter, emptyNotice: "已经是第一话")
                    } label: {
                        Label("上一话", systemImage: "backward.end")
                            .font(.subheadline)
                    }
                    .disabled(previousChapter == nil)

                    Spacer()

                    Button {
                        switchChapter(nextChapter, emptyNotice: "已经是最后一话")
                    } label: {
                        Label("下一话", systemImage: "forward.end")
                            .font(.subheadline)
                    }
                    .disabled(nextChapter == nil)
                }
            }
            .padding(.horizontal, 16)
            .padding(.vertical, 12)
            .glassEffect(.regular, in: RoundedRectangle(cornerRadius: 20, style: .continuous))
            .padding(.horizontal, 12)
            .padding(.bottom, 10)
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

    // Chapters from source are ordered newest-first; reading order is reversed.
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

    private func resolvedMode() -> ResolvedMode {
        if novelText != nil { return .novel }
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

    private func readerBackground(for mode: ResolvedMode) -> Color {
        switch mode {
        case .novel:
            Color(uiColor: novelPrefs.theme.paperColor)
        case .webtoon, .paged:
            mangaPrefs.background.color(following: systemScheme)
        }
    }

    private func preferredScheme(for mode: ResolvedMode) -> ColorScheme? {
        switch mode {
        case .novel:
            novelPrefs.theme.preferredColorScheme
        case .webtoon, .paged:
            mangaPrefs.background == .system ? nil : mangaPrefs.background.scheme(following: systemScheme)
        }
    }

    private func toggleTools() {
        withAnimation(.easeInOut(duration: 0.18)) {
            showsTools.toggle()
        }
    }

    private func rotateCurrentPage() {
        let next = (rotations[currentIndex] ?? .original).turnedClockwise
        rotations[currentIndex] = next == .original ? nil : next
        let progress = CommunityChapterProgress(sourceID: loaded.source.key, mangaKey: manga.key, chapterKey: activeChapter.key)
        progress.savePageRotation(next, at: currentIndex)
    }

    private func switchChapter(_ target: AidokuMacRunner.Chapter?, emptyNotice: String?) {
        guard let target else {
            if let emptyNotice { showEdgeNotice(emptyNotice) }
            return
        }
        guard target.key != activeChapter.key else { return }
        preloader.enterChapter(target.key)
        currentPageImage = nil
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

    private func loadActiveChapter() async {
        isLoadingChapter = true
        loadError = nil
        pages = []
        novelText = nil
        detectedAutoMode = nil
        currentPageImage = nil

        let progress = CommunityChapterProgress(sourceID: loaded.source.key, mangaKey: manga.key, chapterKey: activeChapter.key)
        rotations = progress.pageRotations

        history.record(
            manga: CommunityLibraryEntry(source: loaded.source, manga: manga),
            chapter: activeChapter
        )

        do {
            let fetched = try await preloader.chapterPages(source: loaded.source, manga: manga, chapter: activeChapter)
            try Task.checkCancellation()
            guard !fetched.isEmpty else {
                loadError = "该章节没有返回可阅读内容。"
                isLoadingChapter = false
                return
            }

            let textParts = fetched.compactMap { page -> String? in
                if case .text(let value) = page.content { return value }
                return nil
            }
            if !textParts.isEmpty && textParts.count == fetched.count {
                novelText = textParts.joined(separator: "\n\n")
                isLoadingChapter = false
                return
            }

            pages = fetched
            currentIndex = progress.resumePageIndex(pageCount: fetched.count, allowsImportedResume: true)

            if (overrides.mode ?? mangaPrefs.mode) == .automatic,
               manga.viewer == .unknown || manga.viewer == .vertical,
               let firstPage = fetched.first,
               case .image(let firstImage) = try? await preloader.page(firstPage, at: 0, chapterKey: activeChapter.key, source: loaded.source) {
                detectedAutoMode = CommunityMangaLayoutRules.detectMode(in: [firstImage.pixelSize])
            }
            isLoadingChapter = false
        } catch is CancellationError {
            return
        } catch {
            loadError = error.localizedDescription
            isLoadingChapter = false
        }
    }
}
