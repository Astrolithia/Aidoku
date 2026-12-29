import AidokuMacRunner
import AppKit
import SwiftUI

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
    @State private var migrationScope: CommunityMigrationScope?
    @State private var detailsSearch: CommunityMangaDetailsSearch<FilterValue>?
    @State private var chapterFilter: ChapterFilter = .all
    @AppStorage("shiori.mac.detail.chapterSortAscending") private var sortAscending = false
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
        guard detailsSearch == nil, !showsDownloadSelection, !showsCategoryAssignment, !showsCover, migrationScope == nil,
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

        return ScrollViewReader { proxy in
            ScrollView {
                VStack(alignment: .leading, spacing: 0) {
                    cinemaDetailHero(
                        mangaID: mangaID,
                        isSaved: isSaved,
                        local: local,
                        eligible: eligible,
                        nextUnread: nextUnread,
                        latestDownloadCount: latestDownloadCount,
                        canOpenDownloads: canOpenDownloads,
                        showsOfflineList: showsOfflineList
                    )

                    VStack(alignment: .leading, spacing: 20) {
                        if let libraryError {
                            errorBanner(libraryError)
                        }

                        ViewThatFits(in: .horizontal) {
                            HStack(alignment: .top, spacing: 28) {
                                chapterSectionStack(
                                    local: local,
                                    downloaded: downloaded,
                                    scheduled: scheduled,
                                    showsOfflineList: showsOfflineList,
                                    oldestReadableKey: oldestReadableKey,
                                    proxy: proxy
                                )
                                .frame(minWidth: 520, maxWidth: .infinity, alignment: .topLeading)

                                detailMetadataSidebar(
                                    mangaID: mangaID,
                                    isSaved: isSaved,
                                    downloadedCount: downloaded.count
                                )
                                .frame(width: 336, alignment: .topLeading)
                            }

                            VStack(alignment: .leading, spacing: 22) {
                                detailMetadataSidebar(
                                    mangaID: mangaID,
                                    isSaved: isSaved,
                                    downloadedCount: downloaded.count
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
                        }
                    }
                    .padding(.horizontal, 30)
                    .padding(.top, 10)
                    .padding(.bottom, 44)
                }
            }
            .ignoresSafeArea(.container, edges: .top)
            .scrollEdgeEffectStyle(.soft, for: .top)
            .onChange(of: pendingScrollTarget) { _, target in
                guard let target else { return }
                pendingScrollTarget = nil
                scrollToChapter(target, proxy: proxy)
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
        .sheet(item: $migrationScope) { scope in
            CommunityMigrationView(scope: scope)
        }
    }

    private func cinemaDetailHero(
        mangaID: CommunityLibraryEntry.ID,
        isSaved: Bool,
        local: [CommunityChapterDownload],
        eligible: [AidokuMacRunner.Chapter],
        nextUnread: [AidokuMacRunner.Chapter],
        latestDownloadCount: Int,
        canOpenDownloads: Bool,
        showsOfflineList: Bool
    ) -> some View {
        let activeManga = details ?? manga
        let displayTitle = CommunityMangaTitle.cleaned(activeManga.title, sourceID: mangaID.sourceID)
        let isDark = colorScheme == .dark
        let canvasColor = ShioriMacPalette.canvas(for: colorScheme)
        let coverShape = RoundedRectangle(cornerRadius: 12, style: .continuous)
        let coverAddress = CommunityImageURL.coverAddress(activeManga.cover) == nil ? manga.cover : activeManga.cover
        let authors = CommunityMangaTags.displayNames(activeManga.authors)
        let artists = CommunityMangaTags.displayNames(activeManga.artists)
        let readCount = chapters.filter { !$0.locked && progress(for: $0).isCompleted }.count
        let totalReadable = chapters.filter { !$0.locked }.count

        return ZStack(alignment: .bottomLeading) {
            // Full-bleed atmospheric blurred cover extending beneath macOS 26 Sidebar & Toolbar
            GeometryReader { proxy in
                let fillWidth = max(proxy.size.width, proxy.size.height * (2.0 / 3.0))
                let fillHeight = fillWidth * 1.5
                CommunityMangaCover(cover: coverAddress, cornerRadius: 0, workID: mangaID)
                    .frame(width: fillWidth, height: fillHeight)
                    .frame(width: proxy.size.width, height: proxy.size.height, alignment: .center)
                    .clipped()
                    .scaleEffect(1.14)
                    .blur(radius: 44, opaque: true)
                    .saturation(isDark ? 1.35 : 1.08)
                    .brightness(isDark ? -0.24 : 0.14)
                    .opacity(isDark ? 0.76 : 0.34)
                    .backgroundExtensionEffect()
            }
            .clipped()
            .allowsHitTesting(false)
            .accessibilityHidden(true)

            LinearGradient(
                colors: isDark
                    ? [Color.black.opacity(0.42), Color.clear]
                    : [canvasColor.opacity(0.55), Color.clear],
                startPoint: .top,
                endPoint: .center
            )
            .allowsHitTesting(false)

            LinearGradient(
                stops: [
                    .init(color: .clear, location: 0.18),
                    .init(color: canvasColor.opacity(0.84), location: 0.78),
                    .init(color: canvasColor, location: 1.0)
                ],
                startPoint: .top,
                endPoint: .bottom
            )
            .allowsHitTesting(false)

            VStack(alignment: .leading, spacing: 24) {
                topActionBar(
                    isSaved: isSaved,
                    eligible: eligible,
                    nextUnread: nextUnread,
                    latestDownloadCount: latestDownloadCount,
                    canOpenDownloads: canOpenDownloads
                )

                HStack(alignment: .bottom, spacing: 26) {
                    Button {
                        showsCover = true
                    } label: {
                        CommunityMangaCover(cover: coverAddress, cornerRadius: 0, workID: mangaID)
                            .frame(width: 158, height: 237)
                            .overlay { ShioriBookSpineCrease() }
                            .clipShape(coverShape)
                            .overlay {
                                coverShape.strokeBorder(
                                    ShioriMacPalette.cardBorder(for: colorScheme, contrast: colorSchemeContrast),
                                    lineWidth: colorSchemeContrast == .increased ? 1.0 : 0.5
                                )
                            }
                            .shadow(color: .black.opacity(isDark ? 0.66 : 0.22), radius: 22, y: 10)
                    }
                    .buttonStyle(.plain)
                    .help("查看封面大图")
                    .accessibilityLabel("查看封面大图")

                    VStack(alignment: .leading, spacing: 11) {
                        GlassEffectContainer(spacing: 8) {
                            HStack(spacing: 8) {
                                ShioriMacGlassTag(text: libraryEntry.sourceName, systemImage: "globe", size: .regular)
                                if let pub = publicationStatus(for: activeManga) {
                                    ShioriMacGlassTag(text: pub, size: .regular)
                                }
                                if totalReadable > 0 {
                                    ShioriMacGlassTag(text: "已读 \(readCount.formatted()) / \(totalReadable.formatted()) 话", size: .regular)
                                }
                            }
                        }

                        if let titleAction = globalSearchAction(displayTitle) {
                            Button(action: titleAction) {
                                HStack(alignment: .firstTextBaseline, spacing: 8) {
                                    Text(displayTitle)
                                        .font(.system(size: 32, weight: .bold))
                                        .foregroundStyle(.primary)
                                        .lineLimit(2)
                                        .multilineTextAlignment(.leading)
                                    Image(systemName: "magnifyingglass")
                                        .font(.system(size: 13, weight: .semibold))
                                        .foregroundStyle(.secondary)
                                        .accessibilityHidden(true)
                                }
                            }
                            .buttonStyle(.plain)
                            .help("在所有已安装图源中搜索此标题")
                            .contextMenu {
                                Button("复制标题", systemImage: "doc.on.doc") {
                                    let pasteboard = NSPasteboard.general
                                    pasteboard.clearContents()
                                    pasteboard.setString(displayTitle, forType: .string)
                                }
                            }
                        } else {
                            Text(displayTitle)
                                .font(.system(size: 32, weight: .bold))
                                .foregroundStyle(.primary)
                                .lineLimit(2)
                                .textSelection(.enabled)
                        }

                        if !authors.isEmpty || (!artists.isEmpty && artists != authors) {
                            HStack(spacing: 10) {
                                if !authors.isEmpty {
                                    heroCreditLinks(authors, role: .author)
                                }
                                if !artists.isEmpty && artists != authors {
                                    Text("·").foregroundStyle(.tertiary)
                                    heroCreditLinks(artists, role: .artist)
                                }
                            }
                            .font(.system(size: 13.5, weight: .regular))
                        }

                        GlassEffectContainer(spacing: 10) {
                            HStack(spacing: 10) {
                                if showsOfflineList {
                                    offlineContinuation(local, fullWidth: false)
                                } else if !chapters.isEmpty {
                                    continuationControl(fullWidth: false)
                                    latestUpdatesControl(fullWidth: false)
                                }
                            }
                        }
                        .padding(.top, 4)
                    }
                    .frame(maxWidth: .infinity, alignment: .leading)
                }
            }
            .padding(.horizontal, 30)
            .padding(.top, 64)
            .padding(.bottom, 22)
        }
        .frame(maxWidth: .infinity, alignment: .bottomLeading)
    }

    private func heroCreditLinks(_ names: [String], role: CommunityMangaCreditRole) -> some View {
        HStack(spacing: 2) {
            Text("\(role.title)：").foregroundStyle(.secondary)
            ForEach(Array(names.prefix(3).enumerated()), id: \.offset) { index, name in
                if let action = creditAction(role, name) {
                    Button(action: action) {
                        Text(name)
                            .underline()
                            .foregroundStyle(.primary)
                            .lineLimit(1)
                    }
                    .buttonStyle(.plain)
                    .help(role == .author ? "在所有已安装图源搜索「\(name)」" : "在\(libraryEntry.sourceName)搜索「\(name)」")
                } else {
                    Text(name).foregroundStyle(.secondary).lineLimit(1)
                }
                if index < min(names.count, 3) - 1 {
                    Text("、").foregroundStyle(.secondary)
                }
            }
        }
    }

    private func publicationStatus(for item: AidokuMacRunner.Manga) -> String? {
        switch item.status {
        case .ongoing: "连载中"
        case .completed: "已完结"
        case .cancelled: "已取消"
        case .hiatus: "休刊中"
        case .unknown: nil
        @unknown default: nil
        }
    }

    private func detailMetadataSidebar(
        mangaID: CommunityLibraryEntry.ID,
        isSaved: Bool,
        downloadedCount: Int
    ) -> some View {
        let activeManga = details ?? manga
        let synopsis = activeManga.description?.trimmingCharacters(in: .whitespacesAndNewlines)
        let tags = CommunityMangaTags.displayNames(activeManga.tags)
        let cardShape = RoundedRectangle(cornerRadius: 16, style: .continuous)

        return VStack(alignment: .leading, spacing: 16) {
            VStack(alignment: .leading, spacing: 14) {
                Text("作品简介")
                    .font(.system(size: 14, weight: .semibold))
                    .foregroundStyle(.primary)
                    .accessibilityAddTraits(.isHeader)

                if let synopsis, !synopsis.isEmpty {
                    Text(synopsis)
                        .font(.system(size: 13.5))
                        .lineSpacing(5)
                        .foregroundStyle(.secondary)
                        .textSelection(.enabled)
                        .fixedSize(horizontal: false, vertical: true)
                } else {
                    Text("图源未提供简介。")
                        .font(ShioriMacGlass.controlFont(weight: .regular))
                        .foregroundStyle(.tertiary)
                }

                Divider()
                    .opacity(colorScheme == .dark ? 0.5 : 0.45)

                VStack(spacing: 9) {
                    metaKVRow("来源图源", value: libraryEntry.sourceName)
                    metaKVRow("书库状态", value: isSaved ? "已在书库" : "未加入书库")
                    metaKVRow("离线缓存", value: downloadedCount > 0 ? "\(downloadedCount.formatted()) 话已下载" : "暂无离线副本")
                }
            }
            .padding(20)
            .frame(maxWidth: .infinity, alignment: .leading)
            .background(ShioriMacPalette.cardSurface(for: colorScheme), in: cardShape)
            .overlay {
                cardShape.strokeBorder(
                    ShioriMacPalette.cardBorder(for: colorScheme, contrast: colorSchemeContrast),
                    lineWidth: colorSchemeContrast == .increased ? 1.0 : 0.5
                )
            }

            if !tags.isEmpty {
                VStack(alignment: .leading, spacing: 12) {
                    Text("题材与标签")
                        .font(.system(size: 14, weight: .semibold))
                        .foregroundStyle(.primary)
                        .accessibilityAddTraits(.isHeader)

                    GlassEffectContainer(spacing: 8) {
                        DetailTagFlowLayout {
                            ForEach(tags, id: \.self) { tag in
                                if let action = tagAction(tag) {
                                    Button(action: action) {
                                        HStack(spacing: 4) {
                                            Text(tag).lineLimit(1)
                                            Image(systemName: "chevron.forward")
                                                .font(.system(size: 10, weight: .semibold))
                                                .foregroundStyle(.secondary)
                                        }
                                        .shioriMacGlassPill(.regular, horizontalPadding: 12)
                                    }
                                    .buttonStyle(.plain)
                                    .help("在\(libraryEntry.sourceName)浏览「\(tag)」")
                                } else {
                                    ShioriMacGlassTag(text: tag, size: .regular)
                                }
                            }
                        }
                    }
                }
                .padding(20)
                .frame(maxWidth: .infinity, alignment: .leading)
                .background(ShioriMacPalette.cardSurface(for: colorScheme), in: cardShape)
                .overlay {
                    cardShape.strokeBorder(
                        ShioriMacPalette.cardBorder(for: colorScheme, contrast: colorSchemeContrast),
                        lineWidth: colorSchemeContrast == .increased ? 1.0 : 0.5
                    )
                }
            }
        }
    }

    private func metaKVRow(_ key: String, value: String) -> some View {
        HStack {
            Text(key)
                .font(ShioriMacGlass.controlFont(weight: .regular))
                .foregroundStyle(.tertiary)
            Spacer(minLength: 8)
            Text(value)
                .font(ShioriMacGlass.controlFont(weight: .medium))
                .foregroundStyle(.primary)
                .lineLimit(1)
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

                    if let savedEntry = library.entries.first(where: { $0.id == libraryEntry.id }) {
                        Button {
                            migrationScope = .init(books: [savedEntry])
                        } label: {
                            Image(systemName: "arrow.triangle.2.circlepath")
                                .shioriMacGlassCircle()
                        }
                        .buttonStyle(.plain)
                        .accessibilityLabel("迁移到其他图源")
                        .help("迁移到其他图源")
                    }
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
                        ShioriMacGlassTag(text: "\(local.count.formatted()) 话", size: .regular)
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
                    ShioriMacGlassTag(text: "\(chapters.count.formatted()) 话", size: .regular)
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
            VStack(alignment: .leading, spacing: 10) {
                Text(
                    libraryEntry.sourceID == CommunityTokenLogin.copy.rawValue
                        ? "图源当前没有返回可在线打开的章节（可能是当前网络节点触发了站点限流，切换节点或稍后可重试）。"
                        : "图源当前没有返回可在线打开的章节。"
                )
                .font(ShioriMacGlass.controlFont(weight: .regular))
                .foregroundStyle(.secondary)
                retryButton
            }
            .padding(20)
            .frame(maxWidth: .infinity, alignment: .leading)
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
        let rowBackground: Color = if isCurrent {
            Color.primary.opacity(colorScheme == .dark ? (isHovered ? 0.11 : 0.07) : (isHovered ? 0.08 : 0.05))
        } else if isHovered && !chapter.locked {
            Color.primary.opacity(colorScheme == .dark ? 0.055 : 0.035)
        } else {
            .clear
        }

        Button(action: onOpen) {
            HStack(spacing: 12) {
                VStack(alignment: .leading, spacing: 3) {
                    HStack(spacing: 8) {
                        Text(chapter.communityDisplayTitle)
                            .font(.system(size: 14, weight: isCurrent ? .semibold : (isCompleted ? .regular : .medium)))
                            .foregroundStyle(isCurrent ? Color.primary : (isCompleted ? Color.secondary : Color.primary))
                            .lineLimit(1)

                        if isCurrent {
                            ShioriMacGlassTag(text: "在读", size: .regular)
                        }
                    }

                    if let subtitle {
                        Text(subtitle)
                            .font(.system(size: 12.5))
                            .foregroundStyle(.secondary)
                            .lineLimit(1)
                    }
                }
                .frame(maxWidth: .infinity, alignment: .leading)

                chapterStatus
            }
            .padding(.horizontal, 18)
            .padding(.vertical, 12)
            .background(rowBackground)
            .overlay(alignment: .leading) {
                if isCurrent {
                    Rectangle()
                        .fill(Color.primary)
                        .frame(width: 3)
                        .padding(.vertical, 10)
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
        HStack(spacing: 10) {
            if isLatestUpdate {
                ShioriMacGlassTag(text: "本次新章", size: .regular)
                    .help("最近一次手动检查发现的新增章节")
            }
            if chapter.locked {
                Label("锁定", systemImage: "lock.fill")
                    .foregroundStyle(.secondary)
            }
            readingStatus
            if isDownloaded {
                Image(systemName: "arrow.down.circle.fill")
                    .foregroundStyle(.secondary)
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
        .font(ShioriMacGlass.controlFont(weight: .regular))
        .fixedSize(horizontal: true, vertical: false)
    }

    @ViewBuilder
    private var readingStatus: some View {
        if isCompleted {
            Label("已读", systemImage: "checkmark.circle.fill")
                .foregroundStyle(.secondary)
        } else if savedPageIndex != nil {
            Label("阅读中", systemImage: "book.fill")
                .foregroundStyle(.primary)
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

private struct DetailTagFlowLayout: Layout {
    func sizeThatFits(proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) -> CGSize {
        layout(width: proposal.width, subviews: subviews).size
    }

    func placeSubviews(in bounds: CGRect, proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) {
        let layout = layout(width: bounds.width, subviews: subviews)
        for (subview, frame) in zip(subviews, layout.frames) {
            subview.place(
                at: CGPoint(x: bounds.minX + frame.minX, y: bounds.minY + frame.minY),
                anchor: .topLeading,
                proposal: ProposedViewSize(frame.size)
            )
        }
    }

    private func layout(width: CGFloat?, subviews: Subviews) -> CommunityMangaTagLayout {
        let limit = CommunityMangaTagLayout.widthLimit(width)
        let sizes = subviews.map { subview in
            let ideal = subview.sizeThatFits(.unspecified)
            guard let limit, ideal.width > limit else { return ideal }
            return subview.sizeThatFits(ProposedViewSize(width: limit, height: nil))
        }
        return CommunityMangaTagLayout(sizes: sizes, width: limit)
    }
}
