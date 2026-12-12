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

    private struct LoadRequest: Equatable {
        let work: CommunityLibraryEntry.ID
        let revision: Int
    }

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
            chapterList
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

    private var chapterList: some View {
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
        return VStack(alignment: .leading, spacing: 8) {
            HStack {
                Button(backTitle, action: onBack)
                    .buttonStyle(.glass)
                    .keyboardShortcut(backShortcut)
                    .help("\(backTitle)（Esc）")
                Spacer()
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
                    HStack(spacing: 6) {
                        Label("下载", systemImage: "arrow.down.circle")
                        Image(systemName: "chevron.down")
                            .font(.caption2.weight(.semibold))
                            .accessibilityHidden(true)
                    }
                    .padding(.horizontal, 8)
                    .padding(.vertical, 4)
                }
                .menuStyle(.borderlessButton)
                .menuIndicator(.hidden)
                .glassEffect(.regular.interactive(canOpenDownloads), in: Capsule())
                .disabled(!canOpenDownloads)
                if isSaved {
                    Button("归类…", systemImage: "tag") { showsCategoryAssignment = true }
                        .labelStyle(.iconOnly)
                        .buttonStyle(.glass)
                        .help("归类到书库分类")
                }
                Button(isSaved ? "移出书库" : "加入书库") {
                    toggleFavorite()
                }
                .buttonStyle(.glass)
            }
            if let libraryError {
                Text(libraryError).foregroundStyle(.red)
            }

            List {
                Section {
                    CommunityMangaDetailsHeader(
                        manga: details ?? manga, sourceID: mangaID.sourceID, sourceName: libraryEntry.sourceName,
                        actionForTitle: globalSearchAction, actionForTag: tagAction, actionForCredit: creditAction,
                        actionForAuthorInSource: { sourceCreditAction(.author, $0) },
                        coverWorkID: mangaID, coverFallback: manga.cover, onOpenCover: { showsCover = true }
                    )
                    if showsOfflineList {
                        offlineContinuation(local)
                    } else if !chapters.isEmpty {
                        continuationControl
                        latestUpdatesControl
                    }
                }

                Section {
                    chapterStatus
                    ForEach(showsOfflineList ? [] : chapters) { chapter in
                        chapterRow(
                            chapter,
                            isDownloaded: downloaded.contains(chapter.key),
                            isScheduled: scheduled.contains(chapter.key),
                            isLatestUpdate: !chapter.locked && latestUpdatePlan.markedKeys.contains(chapter.key),
                            hasPreviousChapters: !chapter.locked && !chapter.key.isEmpty && chapter.key != oldestReadableKey
                        )
                        .listRowSeparator(.visible, edges: .bottom)
                    }
                } header: {
                    Text(showsOfflineList || chapters.isEmpty ? "章节" : "\(chapters.count.formatted()) 话")
                        .font(.subheadline.weight(.semibold))
                        .foregroundStyle(.primary)
                        .accessibilityAddTraits(.isHeader)
                }

                if showsOfflineList {
                    Section("已下载 · 可离线阅读") {
                        ForEach(local) { copy in
                            chapterRow(copy.chapter, isDownloaded: true, isScheduled: false, isLatestUpdate: false,
                                       hasPreviousChapters: false) { openOffline(copy.chapter) }
                        }
                    }
                }
            }
            .listStyle(.inset)
        }
        .sheet(isPresented: $showsDownloadSelection) {
            CommunityDownloadSelectionView(chapters: eligible, onDownload: enqueue)
        }
        .sheet(isPresented: $showsCategoryAssignment) {
            CommunityLibraryCategoryAssignment(entry: libraryEntry, selected: library.categoryIndex.categoryIDs(for: mangaID))
        }
        .sheet(isPresented: $showsCover) {
            CommunityCoverViewer(work: mangaID, title: libraryEntry.title,
                                 sourceCover: CommunityImageURL.coverAddress(details?.cover) ?? CommunityImageURL.coverAddress(manga.cover))
        }
    }

    private var hasOnlineReadableChapters: Bool { chapters.contains { !$0.locked && !$0.key.isEmpty } }

    @ViewBuilder
    private var chapterStatus: some View {
        switch status {
        case .loading:
            ProgressView("正在加载章节…").controlSize(.small)
        case .ready:
            EmptyView()
        case .noReadableChapters:
            Text("图源当前没有返回可在线打开的章节。").foregroundStyle(.secondary)
        case .retry(let message):
            VStack(alignment: .leading, spacing: 8) {
                Text(message).foregroundStyle(.secondary)
                retryButton
            }
        case .unavailable:
            VStack(alignment: .leading, spacing: 8) {
                Label("原作品已不可用", systemImage: "exclamationmark.circle").font(.headline)
                Text("图源已找不到这个作品 ID。收藏和原有阅读进度没有改动。")
                    .foregroundStyle(.secondary)
                HStack {
                    Button("查找当前版本", systemImage: "magnifyingglass") {
                        versionKeyword = CommunityWorkRecovery.suggestedSearch(manga.title, from: libraryEntry.sourceID)
                        showsVersionSearch = true
                    }
                    .buttonStyle(.glassProminent)
                    retryButton
                }
            }
        }
    }

    private var retryButton: some View {
        Button("重新检查", systemImage: "arrow.clockwise") { retryRevision &+= 1 }
            .buttonStyle(.glass)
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
        isDownloaded: Bool,
        isScheduled: Bool,
        isLatestUpdate: Bool,
        hasPreviousChapters: Bool,
        onOpen: (() -> Void)? = nil
    ) -> some View {
        let id = CommunityHistoryEntry.ID(manga: libraryEntry.id, chapterKey: chapter.key)
        return CommunityChapterRow(
            chapter: chapter,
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
    private var continuationControl: some View {
        if let continuation {
            HStack {
                Button(continuation.title, systemImage: "book") {
                    openChapter(continuation.chapter)
                }
                .buttonStyle(.glassProminent)
                Text(continuation.chapter.communityDisplayTitle)
                    .foregroundStyle(.secondary)
                    .lineLimit(1)
            }
        } else {
            let hasUnlocked = chapters.contains { !$0.locked }
            Text(hasUnlocked ? "可阅读的章节都已读完。" : "没有可阅读的章节。")
                .foregroundStyle(.secondary)
        }
    }

    private var latestNewKeys: Set<String> {
        guard showsLatestUpdates else { return [] }
        return updates.latestChapterCheck?.newChaptersByWork[libraryEntry.id] ?? []
    }

    @ViewBuilder
    private var latestUpdatesControl: some View {
        if !latestUpdatePlan.markedKeys.isEmpty {
            if let chapter = earliestUnreadUpdate {
                HStack {
                    Button("读最早未读新章", systemImage: "sparkle", action: openEarliestUnreadUpdate)
                        .buttonStyle(.glass)
                    Text(chapter.communityDisplayTitle)
                        .foregroundStyle(.secondary)
                        .lineLimit(1)
                }
            } else {
                Label("当前可读的新章都已读完", systemImage: "checkmark.circle")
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
    private func offlineContinuation(_ copies: [CommunityChapterDownload]) -> some View {
        let id = libraryEntry.id
        let knownKeys = updates.readableChapterKeys(for: id).union(history.entries.lazy.filter { $0.manga.id == id }.map(\.chapterKey))
        let key = CommunityOfflineChapters.resumeKey(
            knownKeys: knownKeys, downloadedKeys: Set(copies.map { $0.chapter.key }),
            lastReadAt: { progress(forKey: $0).lastReadAt }, isCompleted: { progress(forKey: $0).isCompleted }
        )
        if let copy = copies.first(where: { $0.chapter.key == key }) {
            HStack {
                Button("离线续读", systemImage: "book") { openOffline(copy.chapter) }
                    .buttonStyle(.glassProminent)
                Text(copy.chapter.communityDisplayTitle)
                    .foregroundStyle(.secondary)
                    .lineLimit(1)
            }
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

extension AidokuMacRunner.Chapter {
    var communityDisplayTitle: String {
        CommunityChapterTitle.display(name: title, chapterNumber: chapterNumber, volumeNumber: volumeNumber)
    }
}

private struct CommunityChapterRow: View {
    let chapter: AidokuMacRunner.Chapter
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

    @AppStorage private var savedPageIndex: Int?
    @AppStorage private var importedResume: Data
    @AppStorage private var isCompleted: Bool

    init(
        chapter: AidokuMacRunner.Chapter,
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
        Button(action: onOpen) {
            HStack(spacing: 10) {
                VStack(alignment: .leading, spacing: 2) {
                    Text(chapter.communityDisplayTitle)
                        .foregroundStyle(isCompleted ? Color.secondary : Color.primary)
                        .lineLimit(1)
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
            .padding(.vertical, 3)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .disabled(chapter.locked)
        .contentShape(Rectangle())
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
        HStack(spacing: 8) {
            if isLatestUpdate {
                Text("本次新章")
                    .fontWeight(.semibold)
                    .foregroundStyle(.tint)
                    .help("最近一次手动检查发现的新增章节")
            }
            if chapter.locked {
                Label("锁定", systemImage: "lock")
            }
            readingStatus
            if isDownloaded {
                Image(systemName: "checkmark.circle")
                    .help("已下载")
                    .accessibilityLabel("已下载")
            } else if isDownloading {
                ProgressView()
                    .controlSize(.small)
                    .help("正在下载")
            } else if isScheduled {
                Image(systemName: "clock")
                    .help("等待下载")
                    .accessibilityLabel("等待下载")
            }
        }
        .font(.caption)
        .foregroundStyle(.secondary)
        .fixedSize(horizontal: true, vertical: false)
    }

    private var readingStatus: some View {
        Group {
            if isCompleted {
                Label("已读", systemImage: "checkmark.circle.fill")
            } else if savedPageIndex != nil {
                Label("阅读中", systemImage: "book")
            } else if !importedResume.isEmpty {
                Label("续读待核对", systemImage: "bookmark")
            } else {
                Label("未读", systemImage: "circle")
            }
        }
    }
}
