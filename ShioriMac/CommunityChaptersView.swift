import SwiftUI
import AidokuMacRunner

struct CommunityChaptersView: View {
    private let suppliedSource: LoadedCommunitySource?
    private let libraryEntry: CommunityLibraryEntry
    let manga: AidokuMacRunner.Manga
    let backTitle: String
    let showsLatestUpdates: Bool
    let onBack: () -> Void

    private struct Continuation {
        let chapter: AidokuMacRunner.Chapter
        let title: String
    }

    private enum ChapterStatus {
        case loading, ready, noReadableChapters, retry(String), unavailable
    }

    private enum ChapterFilter: String, CaseIterable, Identifiable {
        case all = "全部"
        case unread = "未读"
        case downloaded = "已下载"

        var id: String { rawValue }
    }

    private struct LoadRequest: Equatable {
        let work: CommunityLibraryEntry.ID
        let revision: Int
    }

    @Environment(\.colorScheme) private var colorScheme
    @Environment(\.colorSchemeContrast) private var colorSchemeContrast
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.accessibilityReduceTransparency) private var reduceTransparency
    @EnvironmentObject private var library: CommunityLibrary
    @EnvironmentObject private var updates: CommunityLibraryUpdates
    @EnvironmentObject private var downloads: CommunityDownloads
    @EnvironmentObject private var history: CommunityReadingHistory
    @Environment(CommunityReaderPresentation.self) private var reader
    @Environment(CommunityGlobalSearchNavigation.self) private var globalSearchNavigation
    @State private var libraryError: String?
    @State private var details: AidokuMacRunner.Manga?
    @State private var chapters: [AidokuMacRunner.Chapter] = []
    @State private var hasLoadedCatalogue = false
    @State private var resolvedSource: LoadedCommunitySource?
    @State private var status: ChapterStatus = .loading
    @State private var retryRevision = 0
    @State private var showsVersionSearch = false
    @State private var versionKeyword = ""
    @State private var continuation: Continuation?
    @State private var latestUpdatePlan = CommunityLatestChapterPlan()
    @State private var showsDownloadSelection = false
    @State private var showsCategoryAssignment = false
    @State private var showsCover = false
    @State private var detailsSearch: CommunityMangaDetailsSearch<FilterValue>?
    @State private var chapterFilter: ChapterFilter = .all
    @State private var sortAscending = false
    @State private var pendingScrollTarget: String?

    init(loaded: LoadedCommunitySource, manga: AidokuMacRunner.Manga, onBack: @escaping () -> Void) {
        suppliedSource = loaded
        libraryEntry = CommunityLibraryEntry(source: loaded.source, manga: manga)
        self.manga = manga
        backTitle = "返回搜索结果"
        showsLatestUpdates = false
        self.onBack = onBack
    }

    init(saved: CommunityLibraryEntry, backTitle: String, showsLatestUpdates: Bool, onBack: @escaping () -> Void) {
        suppliedSource = nil
        libraryEntry = saved
        manga = saved.manga
        self.backTitle = backTitle
        self.showsLatestUpdates = showsLatestUpdates
        self.onBack = onBack
    }

    private var loaded: LoadedCommunitySource? { suppliedSource ?? resolvedSource }

    var body: some View {
        ZStack {
            chapterDetailCanvas
                .opacity(detailsSearch == nil ? 1 : 0)
                .allowsHitTesting(detailsSearch == nil)
                .accessibilityHidden(detailsSearch != nil)
                .disabled(detailsSearch != nil)
            if let detailsSearch, let loaded {
                // Source results can themselves open a title's details; erase the recursive view type here.
                AnyView(CommunitySourceContentView(loaded: loaded, detailsSearch: detailsSearch, backTitle: "返回作品详情") {
                    self.detailsSearch = nil
                })
            }
        }
        .task(id: LoadRequest(work: libraryEntry.id, revision: retryRevision)) { await loadMangaDetails() }
        .onChange(of: latestNewKeys) { _, _ in refreshLatestUpdatePlan() }
        .alert("查找当前版本", isPresented: $showsVersionSearch) {
            TextField("搜索关键词", text: $versionKeyword)
            Button("搜索") { globalSearchNavigation.open(versionKeyword) }
                .disabled(CommunitySearchBatch.keyword(versionKeyword) == nil)
            Button("取消", role: .cancel) { }
        } message: {
            Text("在所有已安装图源中查找。旧收藏和阅读进度会保留，搜索不会替换它们。")
        }
    }

    private var backShortcut: KeyboardShortcut? {
        // Only the frontmost detail can go back; a sheet, reader or nested result owns Esc instead.
        guard detailsSearch == nil, !showsDownloadSelection, !showsCategoryAssignment, !showsCover,
              !showsVersionSearch, reader.session == nil else { return nil }
        return .cancelAction
    }

    private var chapterDetailCanvas: some View {
        let mangaID = libraryEntry.id
        let isSaved = library.contains(mangaID)
        let local = downloads.completed(for: mangaID)
        let downloaded = Set(local.map { $0.chapter.key })
        let showsOfflineList = !local.isEmpty && !hasOnlineReadableChapters
        let scheduled = scheduledKeys(for: mangaID)
        let unavailable = downloaded.union(scheduled)
        let eligible = chapters.filter { !$0.locked && !unavailable.contains($0.key) }
        let nextUnread = nextUnreadDownloads(eligible)
        let latestDownloadCount = latestUpdateDownloads(excluding: unavailable).count
        let canOpenDownloads = !showsOfflineList && !eligible.isEmpty && loaded != nil && downloads.canSchedule
        let oldestReadableKey = chapters.last { !$0.locked && !$0.key.isEmpty }?.key

        return VStack(alignment: .leading, spacing: 0) {
            topActionBar(
                isSaved: isSaved,
                eligible: eligible,
                nextUnread: nextUnread,
                latestDownloadCount: latestDownloadCount,
                canOpenDownloads: canOpenDownloads
            )
            .padding(.horizontal, 28)
            .padding(.top, 14)
            .padding(.bottom, 12)

            if let libraryError {
                errorBanner(libraryError)
                    .padding(.horizontal, 28)
                    .padding(.bottom, 12)
            }

            GeometryReader { geometry in
                let isWide = geometry.size.width >= 900
                if isWide {
                    HStack(alignment: .top, spacing: 24) {
                        ScrollView {
                            dossierCard(
                                mangaID: mangaID,
                                isSaved: isSaved,
                                local: local,
                                showsOfflineList: showsOfflineList,
                                layoutStyle: .editorialSidebar
                            )
                            .padding(.top, 2)
                            .padding(.bottom, 28)
                        }
                        .scrollIndicators(.hidden)
                        .scrollEdgeEffectStyle(.soft, for: .top)
                        .frame(width: min(368, max(310, geometry.size.width * 0.34)))

                        ScrollViewReader { proxy in
                            ScrollView {
                                chapterSectionStack(
                                    local: local,
                                    downloaded: downloaded,
                                    scheduled: scheduled,
                                    showsOfflineList: showsOfflineList,
                                    oldestReadableKey: oldestReadableKey,
                                    proxy: proxy
                                )
                                .padding(.top, 2)
                                .padding(.bottom, 32)
                            }
                            .scrollEdgeEffectStyle(.soft, for: .top)
                            .onChange(of: pendingScrollTarget) { _, target in
                                guard let target else { return }
                                pendingScrollTarget = nil
                                scrollToChapter(target, proxy: proxy)
                            }
                        }
                        .frame(maxWidth: .infinity, maxHeight: .infinity)
                    }
                    .padding(.horizontal, 28)
                } else {
                    ScrollViewReader { proxy in
                        ScrollView {
                            VStack(alignment: .leading, spacing: 20) {
                                dossierCard(
                                    mangaID: mangaID,
                                    isSaved: isSaved,
                                    local: local,
                                    showsOfflineList: showsOfflineList,
                                    layoutStyle: .compact
                                )

                                chapterSectionStack(
                                    local: local,
                                    downloaded: downloaded,
                                    scheduled: scheduled,
                                    showsOfflineList: showsOfflineList,
                                    oldestReadableKey: oldestReadableKey,
                                    proxy: proxy
                                )
                            }
                            .padding(.horizontal, 28)
                            .padding(.top, 2)
                            .padding(.bottom, 32)
                        }
                        .scrollEdgeEffectStyle(.soft, for: .top)
                        .onChange(of: pendingScrollTarget) { _, target in
                            guard let target else { return }
                            pendingScrollTarget = nil
                            scrollToChapter(target, proxy: proxy)
                        }
                    }
                }
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .background(ShioriMacPalette.canvas(for: colorScheme))
        .sheet(isPresented: $showsDownloadSelection) {
            CommunityDownloadSelectionView(chapters: eligible, onDownload: enqueue)
        }
        .sheet(isPresented: $showsCategoryAssignment) {
            CommunityLibraryCategoryAssignment(entry: libraryEntry, selected: library.categoryIndex.categoryIDs(for: mangaID))
        }
        .sheet(isPresented: $showsCover) {
            CommunityCoverViewer(
                work: mangaID,
                title: libraryEntry.title,
                sourceCover: CommunityImageURL.coverAddress(details?.cover) ?? CommunityImageURL.coverAddress(manga.cover)
            )
        }
    }

    private func topActionBar(
        isSaved: Bool,
        eligible: [AidokuMacRunner.Chapter],
        nextUnread: [AidokuMacRunner.Chapter],
        latestDownloadCount: Int,
        canOpenDownloads: Bool
    ) -> some View {
        GlassEffectContainer(spacing: 8) {
            HStack(spacing: 8) {
                Button(action: onBack) {
                    Label(backTitle, systemImage: "chevron.left")
                        .shioriMacGlassPill(.regular)
                }
                .buttonStyle(.plain)
                .keyboardShortcut(backShortcut)
                .help("\(backTitle)（Esc）")

                Spacer(minLength: 12)

                Menu {
                    Button("选择章节…") { showsDownloadSelection = true }
                        .disabled(eligible.isEmpty)
                    Button("下载接下来 5 话未读") { enqueue(nextUnread) }
                        .disabled(nextUnread.isEmpty)
                    if !latestUpdatePlan.markedKeys.isEmpty {
                        Button("下载本次未读新章（\(latestDownloadCount.formatted())）", action: enqueueLatestUpdateDownloads)
                            .disabled(latestDownloadCount == 0)
                    }
                } label: {
                    Label("下载", systemImage: "arrow.down.circle")
                        .font(ShioriMacGlass.controlFont(weight: .medium))
                }
                .menuStyle(.borderlessButton)
                .menuIndicator(.visible)
                .shioriMacGlassPill(.regular)
                .disabled(!canOpenDownloads)
                .opacity(canOpenDownloads ? 1 : 0.45)
                .help("下载章节到本地离线阅读")

                if isSaved {
                    Button {
                        showsCategoryAssignment = true
                    } label: {
                        Image(systemName: "tag")
                            .shioriMacGlassCircle()
                    }
                    .buttonStyle(.plain)
                    .accessibilityLabel("归类到书库分类")
                    .help("归类到书库分类")
                }

                Button(action: toggleFavorite) {
                    Label(isSaved ? "移出书库" : "加入书库", systemImage: isSaved ? "bookmark.fill" : "bookmark")
                        .shioriMacGlassPill(isSaved ? .tinted : .regular)
                }
                .buttonStyle(.plain)
                .help(isSaved ? "从书库移除此作品" : "加入书库并跟踪更新")
            }
        }
    }

    @ViewBuilder
    private func errorBanner(_ message: String) -> some View {
        let shape = RoundedRectangle(cornerRadius: 14, style: .continuous)
        let content = HStack(spacing: 8) {
            Image(systemName: "exclamationmark.triangle.fill")
                .foregroundStyle(.red)
            Text(message)
                .font(ShioriMacGlass.controlFont(weight: .regular))
                .foregroundStyle(.red)
            Spacer(minLength: 8)
            Button {
                libraryError = nil
            } label: {
                Image(systemName: "xmark")
                    .font(.caption.weight(.bold))
                    .foregroundStyle(.secondary)
                    .frame(minWidth: 24, minHeight: 24)
                    .contentShape(Circle())
            }
            .buttonStyle(.plain)
            .accessibilityLabel("关闭错误提示")
        }
        .padding(.horizontal, 14)
        .padding(.vertical, 10)

        if reduceTransparency {
            content
                .background(ShioriMacPalette.cardSurface(for: colorScheme), in: shape)
                .overlay { shape.strokeBorder(Color.red.opacity(0.45), lineWidth: 1) }
        } else {
            content
                .glassEffect(.regular.tint(.red.opacity(0.16)), in: shape)
        }
    }

    private func dossierCard(
        mangaID: CommunityLibraryEntry.ID,
        isSaved: Bool,
        local: [CommunityChapterDownload],
        showsOfflineList: Bool,
        layoutStyle: CommunityMangaDetailsHeader<AnyView>.LayoutStyle
    ) -> some View {
        let shape = RoundedRectangle(cornerRadius: 20, style: .continuous)
        let tone = ShioriMacPalette.SourceTone.forSource(id: mangaID.sourceID, name: libraryEntry.sourceName)
        return CommunityMangaDetailsHeader(
            manga: details ?? manga,
            sourceID: mangaID.sourceID,
            sourceName: libraryEntry.sourceName,
            layoutStyle: layoutStyle,
            actionForTitle: globalSearchAction,
            actionForTag: tagAction,
            actionForCredit: creditAction,
            actionForAuthorInSource: { sourceCreditAction(.author, $0) },
            coverWorkID: mangaID,
            coverFallback: manga.cover,
            onOpenCover: { showsCover = true }
        ) {
            AnyView(
                VStack(alignment: .leading, spacing: 10) {
                    if showsOfflineList {
                        offlineContinuation(local, fullWidth: layoutStyle == .editorialSidebar)
                    } else if !chapters.isEmpty {
                        continuationControl(fullWidth: layoutStyle == .editorialSidebar)
                        latestUpdatesControl(fullWidth: layoutStyle == .editorialSidebar)
                    }
                }
            )
        }
        .padding(22)
        .background {
            ZStack(alignment: .topLeading) {
                shape.fill(ShioriMacPalette.cardSurface(for: colorScheme))
                RadialGradient(
                    colors: [tone.glow(for: colorScheme), .clear],
                    center: .topLeading,
                    startRadius: 12,
                    endRadius: 280
                )
                .clipShape(shape)
            }
        }
        .overlay(alignment: .topTrailing) {
            if isSaved {
                ShioriBookmarkRibbon()
                    .padding(.trailing, 20)
            }
        }
        .overlay {
            shape.strokeBorder(
                ShioriMacPalette.cardBorder(for: colorScheme, contrast: colorSchemeContrast),
                lineWidth: colorSchemeContrast == .increased ? 1.25 : 0.75
            )
        }
        .shadow(
            color: .black.opacity(colorScheme == .dark ? 0.30 : 0.06),
            radius: 14,
            y: 6
        )
    }

    private func displayedChapters(downloaded: Set<String>) -> [AidokuMacRunner.Chapter] {
        let ordered = sortAscending ? Array(chapters.reversed()) : chapters
        switch chapterFilter {
        case .all:
            return ordered
        case .unread:
            return ordered.filter { !progress(for: $0).isCompleted }
        case .downloaded:
            return ordered.filter { downloaded.contains($0.key) }
        }
    }

    private func chapterSectionStack(
        local: [CommunityChapterDownload],
        downloaded: Set<String>,
        scheduled: Set<String>,
        showsOfflineList: Bool,
        oldestReadableKey: String?,
        proxy: ScrollViewProxy
    ) -> some View {
        let cardShape = RoundedRectangle(cornerRadius: 18, style: .continuous)
        let filtered = showsOfflineList ? [] : displayedChapters(downloaded: downloaded)

        return VStack(alignment: .leading, spacing: 14) {
            chapterToolbarHeader(
                showsOfflineList: showsOfflineList,
                downloadedCount: downloaded.count,
                proxy: proxy
            )

            VStack(alignment: .leading, spacing: 0) {
                chapterStatus

                if !showsOfflineList {
                    if !chapters.isEmpty && filtered.isEmpty {
                        VStack(spacing: 10) {
                            Text(chapterFilter == .unread ? "所有章节都已读完。" : "当前还没有已下载的章节。")
                                .font(ShioriMacGlass.controlFont(weight: .regular))
                                .foregroundStyle(.secondary)
                            Button {
                                chapterFilter = .all
                            } label: {
                                Text("查看全部章节")
                                    .shioriMacGlassPill(.regular)
                            }
                            .buttonStyle(.plain)
                        }
                        .frame(maxWidth: .infinity)
                        .padding(.vertical, 32)
                    } else {
                        LazyVStack(spacing: 0) {
                            ForEach(Array(filtered.enumerated()), id: \.element.id) { index, chapter in
                                chapterRow(
                                    chapter,
                                    isCurrent: chapter.key == continuation?.chapter.key,
                                    isDownloaded: downloaded.contains(chapter.key),
                                    isScheduled: scheduled.contains(chapter.key),
                                    isLatestUpdate: !chapter.locked && latestUpdatePlan.markedKeys.contains(chapter.key),
                                    hasPreviousChapters: !chapter.locked && !chapter.key.isEmpty && chapter.key != oldestReadableKey
                                )
                                .id(chapter.key)
                                if index < filtered.count - 1 {
                                    Divider()
                                        .padding(.leading, 18)
                                        .opacity(colorScheme == .dark ? 0.55 : 0.45)
                                }
                            }
                        }
                    }
                }
            }
            .background(ShioriMacPalette.cardSurface(for: colorScheme), in: cardShape)
            .clipShape(cardShape)
            .overlay {
                cardShape.strokeBorder(
                    ShioriMacPalette.cardBorder(for: colorScheme, contrast: colorSchemeContrast),
                    lineWidth: colorSchemeContrast == .increased ? 1.25 : 0.75
                )
            }
            .shadow(color: .black.opacity(colorScheme == .dark ? 0.24 : 0.05), radius: 10, y: 4)

            if showsOfflineList {
                VStack(alignment: .leading, spacing: 10) {
                    HStack(spacing: 8) {
                        Text("已下载 · 可离线阅读")
                            .font(.title3.weight(.bold))
                            .accessibilityAddTraits(.isHeader)
                        ShioriMacGlassTag(text: "\(local.count.formatted()) 话", tone: .teal, size: .compact)
                    }

                    LazyVStack(spacing: 0) {
                        ForEach(Array(local.enumerated()), id: \.element.id) { index, copy in
                            chapterRow(
                                copy.chapter,
                                isCurrent: false,
                                isDownloaded: true,
                                isScheduled: false,
                                isLatestUpdate: false,
                                hasPreviousChapters: false
                            ) { openOffline(copy.chapter) }
                            if index < local.count - 1 {
                                Divider()
                                    .padding(.leading, 18)
                                    .opacity(colorScheme == .dark ? 0.55 : 0.45)
                            }
                        }
                    }
                    .background(ShioriMacPalette.cardSurface(for: colorScheme), in: cardShape)
                    .clipShape(cardShape)
                    .overlay {
                        cardShape.strokeBorder(
                            ShioriMacPalette.cardBorder(for: colorScheme, contrast: colorSchemeContrast),
                            lineWidth: colorSchemeContrast == .increased ? 1.25 : 0.75
                        )
                    }
                }
                .padding(.top, 6)
            }
        }
    }

    private func chapterToolbarHeader(
        showsOfflineList: Bool,
        downloadedCount: Int,
        proxy: ScrollViewProxy
    ) -> some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack(spacing: 10) {
                Text("章节目录")
                    .font(.title3.weight(.bold))
                    .accessibilityAddTraits(.isHeader)

                if !showsOfflineList && !chapters.isEmpty {
                    ShioriMacGlassTag(text: "\(chapters.count.formatted()) 话", size: .compact)
                }

                Spacer(minLength: 8)

                if !showsOfflineList && !chapters.isEmpty {
                    GlassEffectContainer(spacing: 8) {
                        HStack(spacing: 8) {
                            if let targetKey = continuation?.chapter.key {
                                Button {
                                    if chapterFilter == .all {
                                        scrollToChapter(targetKey, proxy: proxy)
                                    } else {
                                        chapterFilter = .all
                                        pendingScrollTarget = targetKey
                                    }
                                } label: {
                                    Label("定位续读", systemImage: "scope")
                                        .shioriMacGlassPill(.regular)
                                }
                                .buttonStyle(.plain)
                                .help("滚动到当前续读章节")
                            }

                            Button {
                                sortAscending.toggle()
                            } label: {
                                Image(systemName: sortAscending ? "arrow.up" : "arrow.down")
                                    .shioriMacGlassCircle()
                            }
                            .buttonStyle(.plain)
                            .accessibilityLabel(sortAscending ? "切换至倒序" : "切换至正序")
                            .help(sortAscending ? "当前正序，点击切换为倒序" : "当前倒序，点击切换为正序")
                        }
                    }
                }
            }

            if !showsOfflineList && !chapters.isEmpty {
                GlassEffectContainer(spacing: 8) {
                    HStack(spacing: 8) {
                        ForEach(ChapterFilter.allCases) { option in
                            let selected = chapterFilter == option
                            let label: String = switch option {
                            case .all: "全部"
                            case .unread: "未读"
                            case .downloaded: downloadedCount > 0 ? "已下载 (\(downloadedCount.formatted()))" : "已下载"
                            }
                            Button {
                                chapterFilter = option
                            } label: {
                                Text(label)
                                    .shioriMacGlassPill(selected ? .tinted : .regular)
                            }
                            .buttonStyle(.plain)
                            .accessibilityAddTraits(selected ? .isSelected : [])
                        }
                        Spacer(minLength: 0)
                    }
                }
            }
        }
    }

    private func scrollToChapter(_ key: String, proxy: ScrollViewProxy) {
        if reduceMotion {
            proxy.scrollTo(key, anchor: .center)
        } else {
            withAnimation(.snappy(duration: 0.25)) {
                proxy.scrollTo(key, anchor: .center)
            }
        }
    }

    private var hasOnlineReadableChapters: Bool { chapters.contains { !$0.locked && !$0.key.isEmpty } }

    @ViewBuilder
    private var chapterStatus: some View {
        switch status {
        case .loading:
            HStack(spacing: 10) {
                ProgressView().controlSize(.small)
                Text("正在加载章节…")
                    .font(ShioriMacGlass.controlFont(weight: .regular))
                    .foregroundStyle(.secondary)
            }
            .frame(maxWidth: .infinity)
            .padding(.vertical, 36)
        case .ready:
            EmptyView()
        case .noReadableChapters:
            Text("图源当前没有返回可在线打开的章节。")
                .font(ShioriMacGlass.controlFont(weight: .regular))
                .foregroundStyle(.secondary)
                .frame(maxWidth: .infinity)
                .padding(.vertical, 32)
        case .retry(let message):
            VStack(alignment: .leading, spacing: 10) {
                Text(message)
                    .font(ShioriMacGlass.controlFont(weight: .regular))
                    .foregroundStyle(.secondary)
                retryButton
            }
            .padding(20)
            .frame(maxWidth: .infinity, alignment: .leading)
        case .unavailable:
            VStack(alignment: .leading, spacing: 10) {
                Label("原作品已不可用", systemImage: "exclamationmark.circle")
                    .font(.headline)
                Text("图源已找不到这个作品 ID。收藏和原有阅读进度没有改动。")
                    .font(ShioriMacGlass.controlFont(weight: .regular))
                    .foregroundStyle(.secondary)
                GlassEffectContainer(spacing: 8) {
                    HStack(spacing: 8) {
                        Button {
                            versionKeyword = CommunityWorkRecovery.suggestedSearch(manga.title, from: libraryEntry.sourceID)
                            showsVersionSearch = true
                        } label: {
                            Label("查找当前版本", systemImage: "magnifyingglass")
                                .shioriMacGlassPill(.prominent)
                        }
                        .buttonStyle(.plain)
                        retryButton
                    }
                }
            }
            .padding(20)
            .frame(maxWidth: .infinity, alignment: .leading)
        }
    }

    private var retryButton: some View {
        Button {
            retryRevision &+= 1
        } label: {
            Label("重新检查", systemImage: "arrow.clockwise")
                .shioriMacGlassPill(.regular)
        }
        .buttonStyle(.plain)
    }

    private func globalSearchAction(_ text: String) -> (() -> Void)? {
        guard let keyword = CommunitySearchBatch.keyword(text) else { return nil }
        return { globalSearchNavigation.open(keyword) }
    }

    private func tagAction(_ tag: String) -> (() -> Void)? {
        guard let loaded, let target = CommunityMangaTags.search(for: tag, matching: loaded.source.matchingGenreFilter(for:)) else {
            return nil
        }
        return { detailsSearch = target }
    }

    private func creditAction(_ role: CommunityMangaCreditRole, _ name: String) -> (() -> Void)? {
        role == .author ? globalSearchAction(name) : sourceCreditAction(role, name)
    }

    private func sourceCreditAction(_ role: CommunityMangaCreditRole, _ name: String) -> (() -> Void)? {
        guard let loaded else { return nil }
        let supported = role == .author ? loaded.source.supportsAuthorSearch : loaded.source.supportsArtistSearch
        guard let target = CommunityMangaDetailsSearch<FilterValue>.credit(
            name, role: role, supported: supported,
            makeFilter: { .text(id: $0, value: $1) }
        ) else { return nil }
        return { detailsSearch = target }
    }

    private func nextUnreadDownloads(_ eligible: [AidokuMacRunner.Chapter]) -> [AidokuMacRunner.Chapter] {
        let ordered = Array(chapters.reversed())
        let start = ordered.firstIndex { $0.key == continuation?.chapter.key } ?? 0
        let eligibleKeys = Set(eligible.map(\.key))
        return Array(ordered.dropFirst(start).lazy.filter { chapter in
            eligibleKeys.contains(chapter.key) && !progress(for: chapter).isCompleted
        }.prefix(5))
    }

    private func downloadedKeys(for id: CommunityLibraryEntry.ID) -> Set<String> {
        Set(downloads.entries.lazy.filter { $0.manga.id == id }.map { $0.chapter.key })
    }

    private func scheduledKeys(for id: CommunityLibraryEntry.ID) -> Set<String> {
        Set(downloads.scheduledIDs.lazy.filter { $0.manga == id }.map(\.chapterKey))
    }

    private func latestUpdateDownloads(excluding unavailable: Set<String>) -> [AidokuMacRunner.Chapter] {
        latestUpdatePlan.downloadCandidates(in: chapters, excluding: unavailable, key: \.key, isLocked: \.locked)
    }

    private func enqueueLatestUpdateDownloads() {
        // The current check, reading progress or queue can change while the menu is displayed.
        refreshLatestUpdatePlan()
        let id = libraryEntry.id
        enqueue(latestUpdateDownloads(excluding: downloadedKeys(for: id).union(scheduledKeys(for: id))))
    }

    private func enqueue(_ chapters: [AidokuMacRunner.Chapter]) {
        guard let loaded else { return }
        downloads.enqueue(from: loaded.source, manga: manga, chapters: chapters)
    }

    private func chapterRow(
        _ chapter: AidokuMacRunner.Chapter,
        isCurrent: Bool,
        isDownloaded: Bool,
        isScheduled: Bool,
        isLatestUpdate: Bool,
        hasPreviousChapters: Bool,
        onOpen: (() -> Void)? = nil
    ) -> some View {
        let id = CommunityHistoryEntry.ID(manga: libraryEntry.id, chapterKey: chapter.key)
        return CommunityChapterRow(
            chapter: chapter,
            isCurrent: isCurrent,
            isDownloaded: isDownloaded,
            isDownloading: downloads.active?.item.id == id,
            isScheduled: isScheduled,
            canDownload: downloads.canSchedule,
            isLatestUpdate: isLatestUpdate,
            progress: progress(for: chapter),
            onProgressChange: refreshContinuation,
            onMarkPreviousRead: hasPreviousChapters ? { markPreviousRead(before: chapter.key) } : nil,
            onDownload: { enqueue([chapter]) },
            onOpen: onOpen ?? { openChapter(chapter) }
        )
    }

    @ViewBuilder
    private func continuationControl(fullWidth: Bool) -> some View {
        if let continuation {
            VStack(alignment: .leading, spacing: 6) {
                Button {
                    openChapter(continuation.chapter)
                } label: {
                    HStack(spacing: 7) {
                        Image(systemName: "play.fill")
                            .font(.system(size: 11, weight: .bold))
                        Text(continuation.title)
                        if fullWidth {
                            Spacer(minLength: 4)
                            Text(continuation.chapter.communityDisplayTitle)
                                .font(.caption.weight(.medium))
                                .opacity(0.88)
                                .lineLimit(1)
                        }
                    }
                    .frame(maxWidth: fullWidth ? .infinity : nil)
                    .shioriMacGlassPill(.prominent)
                }
                .buttonStyle(.plain)

                if !fullWidth {
                    Text(continuation.chapter.communityDisplayTitle)
                        .font(.caption)
                        .foregroundStyle(.secondary)
                        .lineLimit(1)
                }
            }
        } else {
            let hasUnlocked = chapters.contains { !$0.locked }
            Text(hasUnlocked ? "可阅读的章节都已读完。" : "没有可阅读的章节。")
                .font(ShioriMacGlass.controlFont(weight: .regular))
                .foregroundStyle(.secondary)
        }
    }

    private var latestNewKeys: Set<String> {
        guard showsLatestUpdates else { return [] }
        return updates.latestChapterCheck?.newChaptersByWork[libraryEntry.id] ?? []
    }

    @ViewBuilder
    private func latestUpdatesControl(fullWidth: Bool) -> some View {
        if !latestUpdatePlan.markedKeys.isEmpty {
            if let chapter = earliestUnreadUpdate {
                Button(action: openEarliestUnreadUpdate) {
                    HStack(spacing: 6) {
                        Image(systemName: "sparkle")
                        Text("读最早未读新章")
                        if fullWidth {
                            Spacer(minLength: 4)
                            Text(chapter.communityDisplayTitle)
                                .font(.caption)
                                .lineLimit(1)
                        }
                    }
                    .frame(maxWidth: fullWidth ? .infinity : nil)
                    .shioriMacGlassPill(.tinted)
                }
                .buttonStyle(.plain)
            } else {
                Label("当前可读的新章都已读完", systemImage: "checkmark.circle")
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }
        }
    }

    private var earliestUnreadUpdate: AidokuMacRunner.Chapter? {
        guard let key = latestUpdatePlan.firstUnreadKey else { return nil }
        return chapters.first { !$0.locked && $0.key == key }
    }

    private func openEarliestUnreadUpdate() {
        // Recheck in case a chapter was completed elsewhere since the button was drawn.
        refreshLatestUpdatePlan()
        if let chapter = earliestUnreadUpdate { openChapter(chapter) }
    }

    private func refreshLatestUpdatePlan() {
        latestUpdatePlan = CommunityLatestChapterPlan.make(
            latestKeys: latestNewKeys, newestFirst: chapters, key: \.key, isLocked: \.locked,
            isCompleted: { progress(forKey: $0).isCompleted }
        )
    }

    @ViewBuilder
    private func offlineContinuation(_ copies: [CommunityChapterDownload], fullWidth: Bool) -> some View {
        let id = libraryEntry.id
        let knownKeys = updates.readableChapterKeys(for: id).union(history.entries.lazy.filter { $0.manga.id == id }.map(\.chapterKey))
        let key = CommunityOfflineChapters.resumeKey(
            knownKeys: knownKeys, downloadedKeys: Set(copies.map { $0.chapter.key }),
            lastReadAt: { progress(forKey: $0).lastReadAt }, isCompleted: { progress(forKey: $0).isCompleted }
        )
        if let copy = copies.first(where: { $0.chapter.key == key }) {
            Button {
                openOffline(copy.chapter)
            } label: {
                HStack(spacing: 7) {
                    Image(systemName: "play.fill")
                        .font(.system(size: 11, weight: .bold))
                    Text("离线续读")
                    if fullWidth {
                        Spacer(minLength: 4)
                        Text(copy.chapter.communityDisplayTitle)
                            .font(.caption.weight(.medium))
                            .opacity(0.88)
                            .lineLimit(1)
                    }
                }
                .frame(maxWidth: fullWidth ? .infinity : nil)
                .shioriMacGlassPill(.prominent)
            }
            .buttonStyle(.plain)
        }
    }

    private func openChapter(_ chapter: AidokuMacRunner.Chapter) {
        guard let loaded else { return }
        let id = libraryEntry.id
        let originForChapter: (AidokuMacRunner.Chapter) -> CommunityPageView.Origin = { chapter in
            if let copy = downloads.completed(for: id, chapterKey: chapter.key) { return .downloaded(copy) }
            return .online(loaded)
        }
        reader.open(
            originForChapter(chapter), manga: manga, chapter: chapter, chapters: chapters,
            openedFromDetails: true, originForChapter: originForChapter, onClose: refreshContinuation
        )
    }

    private func openOffline(_ chapter: AidokuMacRunner.Chapter) {
        guard let copy = downloads.completed(for: libraryEntry.id, chapterKey: chapter.key) else {
            libraryError = "本话已没有完整下载。"
            return
        }
        // A subset of saved chapters does not establish which chapter comes next.
        reader.open(.downloaded(copy), manga: manga, chapter: copy.chapter, chapters: [copy.chapter], openedFromDetails: true,
                    onClose: refreshContinuation)
    }

    private func progress(for chapter: AidokuMacRunner.Chapter) -> CommunityChapterProgress {
        progress(forKey: chapter.key)
    }

    private func progress(forKey chapterKey: String) -> CommunityChapterProgress {
        CommunityChapterProgress(sourceID: libraryEntry.sourceID, mangaKey: libraryEntry.mangaKey, chapterKey: chapterKey)
    }

    private func markPreviousRead(before key: String) {
        let affected = CommunityChapterReadBatch.unreadKeysBefore(
            key, in: chapters, key: \.key, isLocked: \.locked, isRead: { progress(forKey: $0).isCompleted }
        )
        guard !affected.isEmpty else { return }
        for key in affected { progress(forKey: key).markRead() }
        refreshContinuation()
    }

    private func refreshContinuation() {
        refreshLatestUpdatePlan()
        var firstUnread: AidokuMacRunner.Chapter?
        var mostRecentUnfinished: (chapter: AidokuMacRunner.Chapter, date: Date)?
        var hasCompleted = false

        // Aidoku's source order is newest first; walk it backwards for reading order.
        for chapter in chapters.reversed() where !chapter.locked {
            let progress = progress(for: chapter)
            if progress.isCompleted {
                hasCompleted = true
                continue
            }

            if firstUnread == nil { firstUnread = chapter }
            if let date = progress.lastReadAt,
               mostRecentUnfinished.map({ date > $0.date }) ?? true {
                mostRecentUnfinished = (chapter, date)
            }
        }

        if let mostRecentUnfinished {
            continuation = Continuation(chapter: mostRecentUnfinished.chapter, title: "继续阅读")
        } else if let firstUnread {
            let title = hasCompleted ? "继续阅读" : "开始阅读"
            continuation = Continuation(chapter: firstUnread, title: title)
        } else {
            continuation = nil
        }
    }

    private func toggleFavorite() {
        let entry = libraryEntry
        libraryError = nil
        do {
            if library.contains(entry.id) {
                try library.remove(entry.id)
                updates.setOriginalUnavailable(false, for: entry.id)
            } else {
                let entryToSave = loaded.map { CommunityLibraryEntry(source: $0.source, manga: details ?? manga) } ?? entry
                try library.add(entryToSave)
                if case .unavailable = status { updates.setOriginalUnavailable(true, for: entry.id) }
                if hasLoadedCatalogue { updates.recordCatalogue(chapters, for: entry.id) }
            }
        } catch {
            libraryError = "更新书库失败：\(error.localizedDescription)"
        }
    }

    private func loadMangaDetails() async {
        status = .loading
        libraryError = nil
        hasLoadedCatalogue = false
        chapters = []
        continuation = nil
        latestUpdatePlan = CommunityLatestChapterPlan()
        let id = libraryEntry.id
        do {
            let loaded: LoadedCommunitySource
            if let suppliedSource {
                loaded = suppliedSource
            } else {
                resolvedSource = nil
                guard CommunitySourceLoader.isInstalled(id.sourceID) else {
                    status = .retry("图源「\(libraryEntry.sourceName)」未安装。")
                    return
                }
                loaded = try await CommunitySourceLoader.openInstalled(id.sourceID)
                try Task.checkCancellation()
                resolvedSource = loaded
            }
            let result = try await CommunitySavedWorkLookup.load(manga, from: loaded, includeDetails: true)
            guard !Task.isCancelled else { return }
            if let resolved = result.details { details = manga.copy(from: resolved) }
            if library.contains(id) {
                updates.setOriginalUnavailable(false, for: id)
                if let cover = result.coverCandidate {
                    do {
                        try library.repairMissingCovers([id: cover])
                    } catch {
                        libraryError = "未能保存封面，原收藏没有改动。"
                    }
                }
            }

            guard let available = result.chapters else {
                status = .retry("作品仍在，但暂时无法获取章节目录。")
                return
            }
            chapters = available
            hasLoadedCatalogue = true
            if library.contains(id) { updates.recordCatalogue(available, for: id) }
            refreshContinuation()
            status = hasOnlineReadableChapters ? .ready : .noReadableChapters
        } catch CommunitySavedWorkLookup.Failure.missingOriginal {
            guard !Task.isCancelled else { return }
            if library.contains(id) { updates.setOriginalUnavailable(true, for: id) }
            status = .unavailable
        } catch {
            guard !Task.isCancelled else { return }
            let failure = error as? CommunitySavedWorkLookup.Failure ?? .temporary
            status = .retry(failure.localizedDescription)
        }
    }
}

private struct CommunityChapterRow: View {
    let chapter: AidokuMacRunner.Chapter
    let isCurrent: Bool
    let isDownloaded: Bool
    let isDownloading: Bool
    let isScheduled: Bool
    let canDownload: Bool
    let isLatestUpdate: Bool
    let progress: CommunityChapterProgress
    let onProgressChange: () -> Void
    let onMarkPreviousRead: (() -> Void)?
    let onDownload: () -> Void
    let onOpen: () -> Void

    @Environment(\.colorScheme) private var colorScheme
    @Environment(\.colorSchemeContrast) private var colorSchemeContrast
    @AppStorage private var savedPageIndex: Int?
    @AppStorage private var importedResume: Data
    @AppStorage private var isCompleted: Bool
    @State private var isHovered = false

    init(
        chapter: AidokuMacRunner.Chapter,
        isCurrent: Bool,
        isDownloaded: Bool,
        isDownloading: Bool,
        isScheduled: Bool,
        canDownload: Bool,
        isLatestUpdate: Bool,
        progress: CommunityChapterProgress,
        onProgressChange: @escaping () -> Void,
        onMarkPreviousRead: (() -> Void)?,
        onDownload: @escaping () -> Void,
        onOpen: @escaping () -> Void
    ) {
        self.chapter = chapter
        self.isCurrent = isCurrent
        self.isDownloaded = isDownloaded
        self.isDownloading = isDownloading
        self.isScheduled = isScheduled
        self.canDownload = canDownload
        self.isLatestUpdate = isLatestUpdate
        self.progress = progress
        self.onProgressChange = onProgressChange
        self.onMarkPreviousRead = onMarkPreviousRead
        self.onDownload = onDownload
        self.onOpen = onOpen
        _savedPageIndex = AppStorage(progress.pageKey)
        _importedResume = AppStorage(wrappedValue: Data(), progress.importedResumeKey)
        _isCompleted = AppStorage(wrappedValue: false, progress.completedKey)
    }

    var body: some View {
        let crimson = ShioriMacPalette.crimson(for: colorScheme, contrast: colorSchemeContrast)
        let rowBackground: Color = if isCurrent {
            ShioriMacPalette.softCrimson(for: colorScheme, contrast: colorSchemeContrast)
                .opacity(isHovered ? 1.0 : 0.72)
        } else if isHovered && !chapter.locked {
            Color.primary.opacity(colorScheme == .dark ? 0.06 : 0.035)
        } else {
            .clear
        }

        Button(action: onOpen) {
            HStack(spacing: 12) {
                VStack(alignment: .leading, spacing: 3) {
                    HStack(spacing: 7) {
                        Text(chapter.communityDisplayTitle)
                            .font(.system(size: 13.5, weight: isCurrent ? .semibold : (isCompleted ? .regular : .medium)))
                            .foregroundStyle(isCurrent ? crimson : (isCompleted ? Color.secondary : Color.primary))
                            .lineLimit(1)

                        if isCurrent {
                            ShioriMacGlassTag(text: "续读", tone: .rose, size: .compact)
                        }
                    }

                    if let subtitle {
                        Text(subtitle)
                            .font(.caption)
                            .foregroundStyle(.secondary)
                            .lineLimit(1)
                    }
                }
                .frame(maxWidth: .infinity, alignment: .leading)

                chapterStatus
            }
            .padding(.horizontal, 18)
            .padding(.vertical, 11)
            .background(rowBackground)
            .overlay(alignment: .leading) {
                if isCurrent {
                    Rectangle()
                        .fill(crimson)
                        .frame(width: 3)
                        .accessibilityHidden(true)
                }
            }
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .disabled(chapter.locked)
        .onHover { isHovered = $0 }
        .contextMenu {
            if !chapter.locked && !isDownloaded && !isScheduled {
                Button("下载本话", systemImage: "arrow.down.circle", action: onDownload)
                    .disabled(!canDownload)
                Divider()
            }
            Button("标为已读", systemImage: "checkmark.circle") {
                progress.markRead()
                onProgressChange()
            }
            .disabled(chapter.locked || isCompleted)

            Button("标为未读（清除续读页码）", systemImage: "circle") {
                progress.markUnread()
                onProgressChange()
            }
            .disabled(!isCompleted && savedPageIndex == nil && importedResume.isEmpty)

            if let onMarkPreviousRead {
                Menu("此前章节") {
                    Button("标为已读", systemImage: "checkmark.circle", action: onMarkPreviousRead)
                }
            }
        }
    }

    private var subtitle: String? {
        var parts: [String] = []
        if let date = chapter.dateUploaded {
            if Calendar.current.isDateInToday(date) {
                parts.append("今天")
            } else if Calendar.current.isDateInYesterday(date) {
                parts.append("昨天")
            } else {
                parts.append(date.formatted(.dateTime.year().month().day()))
            }
        }
        let groups = (chapter.scanlators ?? [])
            .map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }
            .filter { !$0.isEmpty }
        if !groups.isEmpty { parts.append(groups.joined(separator: "、")) }
        return parts.isEmpty ? nil : parts.joined(separator: " · ")
    }

    private var chapterStatus: some View {
        let tealFg = ShioriMacPalette.SourceTone.teal.foreground(for: colorScheme, contrast: colorSchemeContrast)
        let crimson = ShioriMacPalette.crimson(for: colorScheme, contrast: colorSchemeContrast)
        return HStack(spacing: 10) {
            if isLatestUpdate {
                ShioriMacGlassTag(text: "本次新章", tone: .rose, size: .compact)
                    .help("最近一次手动检查发现的新增章节")
            }
            if chapter.locked {
                Label("锁定", systemImage: "lock.fill")
                    .foregroundStyle(.secondary)
            }
            readingStatus(crimson: crimson)
            if isDownloaded {
                Image(systemName: "arrow.down.circle.fill")
                    .foregroundStyle(tealFg)
                    .help("已下载")
                    .accessibilityLabel("已下载")
            } else if isDownloading {
                ProgressView()
                    .controlSize(.small)
                    .help("正在下载")
            } else if isScheduled {
                Image(systemName: "clock")
                    .foregroundStyle(.secondary)
                    .help("等待下载")
                    .accessibilityLabel("等待下载")
            }
        }
        .font(.caption)
        .fixedSize(horizontal: true, vertical: false)
    }

    @ViewBuilder
    private func readingStatus(crimson: Color) -> some View {
        if isCompleted {
            Label("已读", systemImage: "checkmark.circle.fill")
                .foregroundStyle(.secondary)
        } else if savedPageIndex != nil {
            Label("阅读中", systemImage: "book.fill")
                .foregroundStyle(crimson)
                .fontWeight(.semibold)
        } else if !importedResume.isEmpty {
            Label("续读待核对", systemImage: "bookmark")
                .foregroundStyle(.secondary)
        } else {
            Label("未读", systemImage: "circle")
                .foregroundStyle(.tertiary)
        }
    }
}
