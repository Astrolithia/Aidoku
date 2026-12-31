import AidokuMacRunner
import SwiftUI

struct MobileLibraryView: View {
    enum SmartScope: Hashable {
        case all
        case updates
        case local
        case history
        case category(UUID)
    }

    private struct ContinueReadingItem: Identifiable {
        let entry: CommunityLibraryEntry
        let history: CommunityHistoryEntry
        var id: CommunityLibraryEntry.ID { entry.id }
    }

    @Environment(\.horizontalSizeClass) private var horizontalSizeClass
    @Environment(\.colorScheme) private var colorScheme
    @Environment(\.colorSchemeContrast) private var colorSchemeContrast
    @Environment(MobileTabCoordinator.self) private var tabCoordinator
    @Environment(MobileReaderPresentation.self) private var readerPresentation
    @EnvironmentObject private var library: CommunityLibrary
    @EnvironmentObject private var history: CommunityReadingHistory
    @EnvironmentObject private var libraryUpdates: CommunityLibraryUpdates
    @EnvironmentObject private var downloads: CommunityDownloads
    @EnvironmentObject private var localShelf: LocalComicShelf
    @EnvironmentObject private var coverOverrides: CommunityCoverOverrides

    @State private var smartScope: SmartScope
    @State private var pagerProgress: CGFloat = 0
    @State private var visitedScopes: Set<SmartScope>
    @State private var isSearching = false
    @State private var showsStatistics = false
    @AppStorage("shiori.pad.library.list") private var usesListLayout = false
    private let initialScope: SmartScope

    init(initialScope: SmartScope = .all) {
        self.initialScope = initialScope
        _smartScope = State(initialValue: initialScope)
        _visitedScopes = State(initialValue: [initialScope])
    }

    @State private var searchText = ""
    @State private var selectedSourceID: String?
    @AppStorage("library.community.sortOrder") private var sortOrder = CommunityLibraryQuery.Order.recentRead
    @State private var downloadScope: CommunityLatestDownloadSelectionView.Scope?
    @State private var chapterFilter: CommunityLibraryQuery.ChapterFilter = .all
    @State private var showsCategoryManager = false
    @State private var showsVocabulary = false
    @State private var bangumiEntry: CommunityLibraryEntry?
    @State private var aniListEntry: CommunityLibraryEntry?
    @State private var malEntry: CommunityLibraryEntry?
    @State private var shikimoriEntry: CommunityLibraryEntry?
    @State private var migrationScope: CommunityMigrationScope?
    @State private var assigningEntry: CommunityLibraryEntry?
    @State private var resumingWorkID: CommunityLibraryEntry.ID?
    @State private var progressRevision = 0
    @State private var feedback: String?

    private var updatedWorksCount: Int {
        let updated = libraryUpdates.worksWithNewChapters
        guard !updated.isEmpty else { return 0 }
        return library.shelfIndex.ids.reduce(into: 0) { acc, id in
            if updated.contains(id) { acc += 1 }
        }
    }

    private func title(for scope: SmartScope) -> String {
        switch scope {
        case .all: "书库"
        case .updates: "有新章"
        case .history: "阅读历史"
        case .local: "本地书架"
        case .category(let id): library.categoryIndex.categories.first { $0.id == id }?.name ?? "书库"
        }
    }

    private var scopeTitle: String {
        title(for: smartScope)
    }

    private var displayedScope: SmartScope {
        let scopes = swipeableScopes
        guard !scopes.isEmpty else { return smartScope }
        let idx = MobileHorizontalSwipePolicy.nearestIndex(progress: pagerProgress, count: scopes.count)
        return scopes[idx]
    }

    private var displayedScopeTitle: String {
        title(for: displayedScope)
    }

    private var pillDescriptors: [MobilePillDescriptor<SmartScope>] {
        swipeableScopes.map { scope in
            switch scope {
            case .all:
                return .init(
                    item: .all,
                    title: library.entries.isEmpty ? "全部" : "全部 \(library.entries.count)"
                )
            case .updates:
                return .init(
                    item: .updates,
                    title: "有新章 \(updatedWorksCount)",
                    showsAlertDot: true
                )
            case .local:
                return .init(
                    item: .local,
                    title: localShelf.entries.isEmpty ? "本地书架" : "本地 \(localShelf.entries.count)"
                )
            case .history:
                return .init(item: .history, title: "历史")
            case .category(let id):
                let name = library.categoryIndex.categories.first { $0.id == id }?.name ?? "分类"
                return .init(item: .category(id), title: name)
            }
        }
    }

    private var hasContinueReadingWork: Bool {
        let booksByID = library.shelfIndex.byID
        return history.latestWorks.contains { booksByID[$0.manga.id] != nil }
    }

    private var continueReadingItems: [ContinueReadingItem] {
        let booksByID = library.shelfIndex.byID
        return history.latestWorks.compactMap { item in
            guard let entry = booksByID[item.manga.id] else { return nil }
            return ContinueReadingItem(entry: entry, history: item)
        }.prefix(3).map { $0 }
    }

    private var swipeableScopes: [SmartScope] {
        var scopes: [SmartScope] = [.all]
        if updatedWorksCount > 0 || smartScope == .updates {
            scopes.append(.updates)
        }
        scopes.append(.local)
        scopes.append(.history)
        if horizontalSizeClass != .regular {
            scopes.append(contentsOf: library.categoryIndex.categories.map { .category($0.id) })
        }
        return scopes
    }

    private func showsContinueStage(for scope: SmartScope) -> Bool {
        scope == .all
            && searchText.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
            && selectedSourceID == nil
            && chapterFilter == .all
            && hasContinueReadingWork
    }

    var body: some View {
        let _ = progressRevision
        Group {
            if initialScope == .all {
                pagedLibraryBody
            } else {
                standaloneScopeBody
            }
        }
        .onChange(of: smartScope) { _, next in
            visitedScopes.insert(next)
        }
        .background(ShioriTheme.canvas)
        .scrollDismissesKeyboard(.interactively)
        .mobileTapBlankToDismissKeyboard {
            if isSearching && searchText.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                withAnimation(.snappy(duration: 0.2)) { isSearching = false }
            }
        }
        .onChange(of: updatedWorksCount) { _, count in
            if initialScope == .all, count == 0, smartScope == .updates {
                smartScope = .all
            }
        }
        .onChange(of: library.categoryIndex.categories.map(\.id)) { _, ids in
            if case .category(let activeID) = smartScope, !ids.contains(activeID) {
                smartScope = .all
            }
        }
        .onChange(of: chapterFilter) { _, next in
            if next == .unread {
                libraryUpdates.scheduleMissingCataloguesBackfill(in: library)
            }
        }
        .sheet(isPresented: $showsStatistics) {
            CommunityReadingStatisticsView()
        }
        .sheet(item: $bangumiEntry) { entry in
            BangumiView(entry: entry)
        }
        .sheet(item: $aniListEntry) { entry in
            AniListView(entry: entry)
        }
        .sheet(item: $malEntry) { entry in
            OAuthTrackerView(descriptor: .myAnimeList, tracker: MyAnimeListClient.shared, entry: entry)
        }
        .sheet(item: $shikimoriEntry) { entry in
            OAuthTrackerView(descriptor: .shikimori, tracker: ShikimoriClient.shared, entry: entry)
        }
        .sheet(item: $migrationScope) { scope in
            CommunityMigrationView(scope: scope)
        }
        .sheet(isPresented: $showsCategoryManager) {
            MobileCategoryManagementView()
        }
        .sheet(isPresented: $showsVocabulary) {
            NavigationStack {
                CommunityVocabularyView(presentedAsSheet: true)
            }
        }
        .sheet(item: $assigningEntry) { entry in
            MobileCategoryAssignmentSheet(entry: entry)
        }
        .sheet(item: $downloadScope) { scope in
            CommunityLatestDownloadSelectionView(scope: scope) { count in
                feedback = "已将 \(count) 话新未读章节加入下载队列。"
            }
        }
        .alert("书库提示", isPresented: Binding(
            get: { feedback != nil },
            set: { if !$0 { feedback = nil } }
        )) {
            Button("好", role: .cancel) { feedback = nil }
        } message: {
            Text(feedback ?? "")
        }
    }

    private var pagedLibraryBody: some View {
        let scopes = swipeableScopes
        let activeIndex = scopes.firstIndex(of: smartScope) ?? 0
        let sidePadding: CGFloat = horizontalSizeClass == .regular ? 28 : 16
        let heroGlowEntry = showsContinueStage(for: .all) && !library.entries.isEmpty && library.loadError == nil
            ? continueReadingItems.first?.entry
            : nil

        return ZStack(alignment: .top) {
            ShioriTheme.canvas.ignoresSafeArea()

            if let heroGlowEntry {
                libraryAmbientBackdrop(entry: heroGlowEntry)
                    .opacity(MobileHorizontalSwipePolicy.heroBackdropOpacity(progress: pagerProgress))
                    .ignoresSafeArea(edges: .top)
                    .allowsHitTesting(false)
                    .accessibilityHidden(true)
            }

            VStack(spacing: 0) {
                MobileCompactHeaderBar(
                    title: displayedScopeTitle,
                    sidePadding: sidePadding,
                    showsSearchButton: true,
                    searchPrompt: "搜索\(displayedScopeTitle)",
                    searchText: $searchText,
                    isSearching: $isSearching
                ) {
                    libraryHeaderTrailingActions
                }

                HStack(spacing: 8) {
                    MobileContinuousPillStrip(
                        items: pillDescriptors,
                        progress: pagerProgress,
                        selected: smartScope,
                        sidePadding: sidePadding
                    ) { next in
                        smartScope = next
                    }
                    if horizontalSizeClass == .regular {
                        padSortMenuPill
                            .padding(.trailing, sidePadding)
                    }
                }
                .padding(.bottom, 2)

                MobileHorizontalPager(
                    items: scopes,
                    selection: $smartScope,
                    progress: $pagerProgress
                ) { scope, index in
                    libraryPage(for: scope, index: index, activeIndex: activeIndex)
                }
                .frame(maxWidth: .infinity, maxHeight: .infinity)
            }
        }
        .toolbar(.hidden, for: .navigationBar)
    }

    private var standaloneScopeBody: some View {
        Group {
            if smartScope == .history {
                MobileHistoryView(embedded: false, filterText: searchText)
            } else if smartScope == .local {
                MobileLocalShelfView(searchText: $searchText)
            } else {
                communityShelfContent(
                    scope: smartScope,
                    displayedEntries: filteredEntries(for: smartScope),
                    unreadCounts: libraryUpdates.unreadCounts(for: library.shelfIndex.ids),
                    latestHistoryByWork: history.latestWorkByID,
                    showsHero: false
                )
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .navigationTitle(scopeTitle)
        .navigationBarTitleDisplayMode(.large)
        .searchable(text: $searchText, prompt: "搜索\(scopeTitle)")
        .toolbar {
            ToolbarItemGroup(placement: .topBarTrailing) {
                if smartScope != .local && smartScope != .history {
                    Button("检查更新", systemImage: "arrow.clockwise") {
                        library.refreshMissingCovers(overrides: coverOverrides, clearFailures: true)
                        guard libraryUpdates.canRefresh, !library.entries.isEmpty else { return }
                        Task { await libraryUpdates.refresh(library) }
                    }
                    .disabled(!libraryUpdates.canRefresh || library.entries.isEmpty)

                    if horizontalSizeClass == .regular {
                        Button(usesListLayout ? "宫格视图" : "列表视图", systemImage: usesListLayout ? "square.grid.2x2" : "list.bullet") {
                            usesListLayout.toggle()
                        }
                    }
                }
                filterAndMoreMenu
            }
        }
    }

    @ViewBuilder
    private func libraryPage(for scope: SmartScope, index: Int, activeIndex: Int) -> some View {
        let shouldMount = MobileHorizontalSwipePolicy.shouldMountPage(
            index: index,
            activeIndex: activeIndex,
            progress: pagerProgress,
            visited: visitedScopes.contains(scope),
            preloadAdjacent: true
        )
        if shouldMount {
            switch scope {
            case .history:
                MobileHistoryView(embedded: true, filterText: smartScope == .history ? searchText : "")
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
            case .local:
                MobileLocalShelfView(searchText: $searchText)
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
            case .all, .updates, .category:
                communityShelfContent(
                    scope: scope,
                    displayedEntries: filteredEntries(for: scope),
                    unreadCounts: libraryUpdates.unreadCounts(for: library.shelfIndex.ids),
                    latestHistoryByWork: history.latestWorkByID,
                    showsHero: showsContinueStage(for: scope)
                )
                .frame(maxWidth: .infinity, maxHeight: .infinity)
            }
        } else {
            Color.clear
                .frame(maxWidth: .infinity, maxHeight: .infinity)
        }
    }

    @ViewBuilder
    private var libraryHeaderTrailingActions: some View {
        if displayedScope == .history {
            MobileHeaderIconButton(label: "阅读统计", systemImage: "chart.bar.fill") {
                showsStatistics = true
            }
        } else if displayedScope != .local {
            MobileHeaderIconButton(
                label: "检查更新",
                systemImage: "arrow.clockwise",
                disabled: !libraryUpdates.canRefresh || library.entries.isEmpty
            ) {
                library.refreshMissingCovers(overrides: coverOverrides, clearFailures: true)
                guard libraryUpdates.canRefresh, !library.entries.isEmpty else { return }
                Task { await libraryUpdates.refresh(library) }
            }
            if horizontalSizeClass == .regular {
                MobileHeaderIconButton(
                    label: usesListLayout ? "宫格视图" : "列表视图",
                    systemImage: usesListLayout ? "square.grid.2x2" : "list.bullet"
                ) {
                    usesListLayout.toggle()
                }
            }
        }

        Menu {
            filterAndMoreMenuContent
        } label: {
            Image(systemName: chapterFilter != .all || selectedSourceID != nil
                  ? "line.3.horizontal.decrease.circle.fill"
                  : "line.3.horizontal.decrease.circle")
                .font(.subheadline.weight(.semibold))
                .foregroundStyle(chapterFilter != .all || selectedSourceID != nil ? Color.accentColor : .primary)
                .frame(width: 36, height: 36)
                .contentShape(Circle())
        }
        .accessibilityLabel("筛选与管理")
    }

    private func libraryAmbientBackdrop(entry: CommunityLibraryEntry) -> some View {
        let isDark = colorScheme == .dark
        let canvas = ShioriTheme.canvas
        return GeometryReader { proxy in
            ZStack(alignment: .top) {
                CommunityLibraryCover(entry: entry, cornerRadius: 0, placeholderFont: .largeTitle)
                    .id(entry.id)
                    .frame(width: proxy.size.width, height: 320)
                    .clipped()
                    .blur(radius: 44, opaque: true)
                    .saturation(isDark ? 1.25 : 1.05)
                    .brightness(isDark ? -0.25 : 0.25)
                    .opacity(isDark ? 0.52 : 0.24)

                LinearGradient(
                    stops: [
                        .init(color: canvas.opacity(isDark ? 0.28 : 0.35), location: 0.0),
                        .init(color: canvas.opacity(0.84), location: 0.62),
                        .init(color: canvas, location: 1.0)
                    ],
                    startPoint: .top,
                    endPoint: .bottom
                )
                .frame(height: 320)
            }
            .frame(maxWidth: .infinity, maxHeight: 320, alignment: .top)
            .clipped()
        }
        .frame(height: 320)
    }

    private var filterAndMoreMenu: some View {
        Menu {
            filterAndMoreMenuContent
        } label: {
            Label("筛选与管理", systemImage: chapterFilter != .all || selectedSourceID != nil
                  ? "line.3.horizontal.decrease.circle.fill"
                  : "line.3.horizontal.decrease.circle")
        }
    }

    @ViewBuilder
    private var filterAndMoreMenuContent: some View {
        if initialScope == .all && horizontalSizeClass == .regular {
            Picker("书架", selection: $smartScope) {
                Text("全部作品").tag(SmartScope.all)
                Text("本地书架").tag(SmartScope.local)
                Text("阅读历史").tag(SmartScope.history)
                Text("有新章").tag(SmartScope.updates)
                ForEach(library.categoryIndex.categories, id: \.id) { category in
                    Text(category.name).tag(SmartScope.category(category.id))
                }
            }
        }

        Picker("排序方式", selection: $sortOrder) {
            ForEach(CommunityLibraryQuery.Order.allCases, id: \.self) { order in
                Text(order.title).tag(order)
            }
        }

        Picker("章节筛选", selection: $chapterFilter) {
            ForEach(CommunityLibraryQuery.ChapterFilter.allCases, id: \.self) { filter in
                Text(filter.title).tag(filter)
            }
        }

        let sources = library.shelfIndex.sources
        if sources.count > 1 {
            Picker("按图源筛选", selection: $selectedSourceID) {
                Text("全部图源").tag(Optional<String>.none)
                ForEach(sources) { option in
                    Text(option.title).tag(Optional(option.id))
                }
            }
        }

        Divider()

        CommunityMigrationMenu(
            entries: library.entries,
            precomputedSources: sources,
            precomputedCounts: library.shelfIndex.sourceCounts,
            scope: $migrationScope
        )
        Button("阅读时长与统计", systemImage: "chart.bar.fill") {
            showsStatistics = true
        }
        Button("生词本与阅读笔记", systemImage: "text.book.closed") {
            showsVocabulary = true
        }
        Button("管理分类", systemImage: "folder.badge.gearshape") {
            showsCategoryManager = true
        }

        if !libraryUpdates.chapterCheckFailures.isEmpty {
            Button("重试失败的更新检查", systemImage: "arrow.clockwise.circle") {
                Task { await libraryUpdates.retryFailedChapterChecks(in: library) }
            }
        }

        if let report = libraryUpdates.latestChapterCheck, !report.newChaptersByWork.isEmpty {
            Button("批量下载本次新未读章节", systemImage: "arrow.down.circle") {
                downloadScope = .init(checkID: libraryUpdates.latestChapterCheckID, workIDs: filteredEntries(for: smartScope).map(\.id))
            }
        }

        if library.entries.contains(where: { !libraryUpdates.hasCatalogue(for: $0.id) }) {
            Button("补齐缺失章节目录", systemImage: "list.bullet.rectangle") {
                Task { await libraryUpdates.fillMissingCatalogues(in: library) }
            }
        }
    }

    private var padSortMenuPill: some View {
        Menu {
            Picker("排序方式", selection: $sortOrder) {
                ForEach(CommunityLibraryQuery.Order.allCases, id: \.self) { order in
                    Text(order.title).tag(order)
                }
            }
        } label: {
            HStack(spacing: 5) {
                Text(sortOrder.title)
                    .font(.footnote.weight(.medium))
                Image(systemName: "chevron.down")
                    .font(.caption2.weight(.semibold))
                    .foregroundStyle(.secondary)
            }
            .foregroundStyle(.primary)
            .padding(.horizontal, 14)
            .frame(minHeight: 36)
            .shioriMobileGlassCapsule(interactive: true)
            .contentShape(Capsule())
        }
    }

    @ViewBuilder
    private func communityShelfContent(
        scope: SmartScope,
        displayedEntries: [CommunityLibraryEntry],
        unreadCounts: [CommunityLibraryEntry.ID: Int],
        latestHistoryByWork: [CommunityLibraryEntry.ID: CommunityHistoryEntry],
        showsHero: Bool
    ) -> some View {
        if let error = library.loadError {
            ContentUnavailableView(
                "无法读取书库",
                systemImage: "exclamationmark.triangle",
                description: Text(error.localizedDescription)
            )
        } else if library.entries.isEmpty {
            ContentUnavailableView(
                "书库还是空的",
                systemImage: "books.vertical",
                description: Text("前往「浏览」安装图源并收藏作品，或从设置中导入 Shiori 或原版 Aidoku 的 .aib 备份。")
            )
        } else {
            GeometryReader { proxy in
                let width = proxy.size.width
                let isRegularList = horizontalSizeClass == .regular && usesListLayout
                let columns = isRegularList
                    ? [GridItem(.flexible())]
                    : ShioriTheme.evenShelfColumns(for: width, spacing: horizontalSizeClass == .regular ? 18 : 12)
                let sidePadding: CGFloat = horizontalSizeClass == .regular ? 28 : 16
                let withoutCatalogue = chapterFilter == .unread ? library.entries.filter {
                    !libraryUpdates.hasCatalogue(for: $0.id) || libraryUpdates.unavailableWorks.contains($0.id)
                }.count : 0

                ScrollViewReader { scrollProxy in
                    ScrollView {
                        VStack(alignment: .leading, spacing: 16) {
                            Color.clear
                                .frame(height: 0)
                                .id("shiori-library-top")

                            if showsHero {
                                continueReadingStage(
                                    items: continueReadingItems,
                                    unreadCounts: unreadCounts,
                                    containerWidth: width,
                                    sidePadding: sidePadding
                                )
                                .padding(.horizontal, sidePadding)
                            }

                            statusBanner

                            if activeFilterSummary != nil {
                                activeFilterChipRow
                                    .padding(.horizontal, sidePadding)
                            }

                            if chapterFilter == .unread && (libraryUpdates.backfillProgress != nil || withoutCatalogue > 0) {
                                unreadCatalogueNotice(withoutCatalogue: withoutCatalogue)
                                    .padding(.horizontal, sidePadding)
                            }

                            if displayedEntries.isEmpty {
                                if chapterFilter == .unread && (libraryUpdates.isBackfillingCatalogues || withoutCatalogue > 0) {
                                    ContentUnavailableView {
                                        Label(
                                            libraryUpdates.isBackfillingCatalogues ? "正在补齐章节目录" : "未读状态尚未查全",
                                            systemImage: "book.closed"
                                        )
                                    } description: {
                                        Text(
                                            libraryUpdates.isBackfillingCatalogues
                                                ? "正在后台拉取缺失的章节目录，有未读章节的作品会自动显示在列表中。"
                                                : "当前有 \(withoutCatalogue) 本作品缺少章节目录。补齐章节目录后即可统计未读章节。"
                                        )
                                    } actions: {
                                        if !libraryUpdates.isBackfillingCatalogues {
                                            Button("补齐缺失章节目录") {
                                                Task { await libraryUpdates.fillMissingCatalogues(in: library) }
                                            }
                                            .disabled(!libraryUpdates.canRefresh)
                                        }
                                        Button("清除筛选") {
                                            chapterFilter = .all
                                            selectedSourceID = nil
                                        }
                                    }
                                    .padding(.top, 44)
                                } else {
                                    ContentUnavailableView(
                                        "没有符合条件的作品",
                                        systemImage: "line.3.horizontal.decrease.circle",
                                        description: Text("尝试切换筛选条件、清空图源筛选或搜索关键词。")
                                    )
                                    .padding(.top, 44)
                                }
                            } else {
                                VStack(alignment: .leading, spacing: 14) {
                                    HStack(alignment: .firstTextBaseline, spacing: 8) {
                                        Text(showsHero ? "全部藏书" : title(for: scope))
                                            .font(horizontalSizeClass == .regular ? .title3.weight(.bold) : .headline.weight(.bold))
                                        Text("\(displayedEntries.count.formatted()) 部")
                                            .font(.footnote.monospacedDigit())
                                            .foregroundStyle(.secondary)
                                        Spacer(minLength: 8)
                                    }
                                    .padding(.horizontal, sidePadding)

                                    if isRegularList {
                                        LazyVGrid(columns: columns, spacing: 14) {
                                            ForEach(displayedEntries) { entry in
                                                regularListRow(
                                                    entry,
                                                    unreadCount: unreadCounts[entry.id],
                                                    newCount: libraryUpdates.newChapterCount(for: entry.id),
                                                    isUnavailable: libraryUpdates.unavailableWorks.contains(entry.id),
                                                    latestHistory: latestHistoryByWork[entry.id]
                                                )
                                            }
                                        }
                                        .padding(.horizontal, sidePadding)
                                    } else {
                                        LazyVGrid(columns: columns, spacing: 18) {
                                            ForEach(displayedEntries) { entry in
                                                hardcoverBookTile(
                                                    entry,
                                                    unreadCount: unreadCounts[entry.id],
                                                    newCount: libraryUpdates.newChapterCount(for: entry.id),
                                                    isUnavailable: libraryUpdates.unavailableWorks.contains(entry.id),
                                                    latestHistory: latestHistoryByWork[entry.id]
                                                )
                                            }
                                        }
                                        .padding(.horizontal, sidePadding)
                                    }
                                }
                            }
                        }
                        .padding(.top, 6)
                        .padding(.bottom, 32)
                    }
                    .refreshable {
                        library.refreshMissingCovers(overrides: coverOverrides, clearFailures: true)
                        guard libraryUpdates.canRefresh else { return }
                        await libraryUpdates.refresh(library)
                    }
                    .onAppear {
                        if library.entries.contains(where: {
                            CommunityImageURL.coverAddress($0.cover) == nil && coverOverrides.customURL(for: $0.id) == nil
                        }) {
                            library.refreshMissingCovers(overrides: coverOverrides)
                        }
                        libraryUpdates.scheduleMissingCataloguesBackfill(in: library)
                    }
                    .onChange(of: tabCoordinator.scrollToTopRevision[.library]) { _, _ in
                        guard smartScope == scope else { return }
                        withAnimation(.easeOut(duration: 0.25)) {
                            scrollProxy.scrollTo("shiori-library-top", anchor: .top)
                        }
                    }
                }
            }
        }
    }

    private func continueReadingStage(
        items: [ContinueReadingItem],
        unreadCounts: [CommunityLibraryEntry.ID: Int],
        containerWidth: CGFloat,
        sidePadding: CGFloat
    ) -> some View {
        let heroEntries = items.map { item -> MobileCinemaHeroEntry in
            let total = libraryUpdates.readableChapterKeys(for: item.entry.id).count
            let unread = unreadCounts[item.entry.id]
            let isUnavailable = libraryUpdates.unavailableWorks.contains(item.entry.id)
            return MobileCinemaHeroEntry(
                entry: item.entry,
                history: item.history,
                totalChapters: isUnavailable ? 0 : total,
                unreadCount: isUnavailable ? nil : unread,
                isUnavailable: isUnavailable
            )
        }
        return MobileCinemaHeroBanner(
            items: heroEntries,
            isRegularWidth: horizontalSizeClass == .regular || containerWidth >= 680,
            sidePadding: sidePadding,
            resumingWorkID: resumingWorkID,
            onResume: { item in
                guard resumingWorkID == nil else { return }
                MobileHaptics.light()
                Task { await quickRead(item.entry, latestHistory: item.history) }
            },
            contextMenu: { item in
                bookActions(item.entry, latestHistory: item.history)
            }
        )
    }

    private func hardcoverBookTile(
        _ entry: CommunityLibraryEntry,
        unreadCount: Int?,
        newCount: Int,
        isUnavailable: Bool,
        latestHistory: CommunityHistoryEntry?
    ) -> some View {
        let totalChapters = libraryUpdates.readableChapterKeys(for: entry.id).count
        let progressFraction: Double? = if !isUnavailable, totalChapters > 0, let unreadCount {
            Double(max(0, min(totalChapters, totalChapters - unreadCount))) / Double(totalChapters)
        } else {
            nil
        }
        let subtitle = progressLabel(unreadCount: unreadCount, newCount: newCount, latestHistory: latestHistory)
        return NavigationLink {
            MobileMangaDetailView(
                sourceID: entry.sourceID,
                sourceName: entry.sourceName,
                manga: entry.manga
            )
        } label: {
            ShioriMobileHardcoverTile(
                title: entry.title,
                subtitle: subtitle,
                progressFraction: progressFraction
            ) {
                CommunityLibraryCover(entry: entry, cornerRadius: 0, placeholderFont: .title2)
            } topTrailingBadges: {
                if isUnavailable {
                    ShioriCornerBadge(text: "失效", style: .warning)
                } else {
                    HStack(spacing: 4) {
                        if newCount > 0 {
                            ShioriCornerBadge(text: "+\(newCount)", style: .crimson)
                        }
                        if let unreadCount, unreadCount > 0 {
                            ShioriCornerBadge(text: "\(unreadCount)", style: .darkGlass)
                        }
                    }
                }
            }
        }
        .buttonStyle(.plain)
        .accessibilityLabel(entry.title)
        .accessibilityValue(isUnavailable ? "原作品失效" : subtitle)
        .contextMenu { bookActions(entry, latestHistory: latestHistory) }
    }

    private func regularListRow(
        _ entry: CommunityLibraryEntry,
        unreadCount: Int?,
        newCount: Int,
        isUnavailable: Bool,
        latestHistory: CommunityHistoryEntry?
    ) -> some View {
        let progress = latestHistory?.chapterTitle ?? progressLabel(
            unreadCount: unreadCount, newCount: newCount, latestHistory: latestHistory
        )
        let subtitle = isUnavailable ? "原作品失效" : newCount > 0 ? "新增 \(newCount) 话" : progress
        return HStack(spacing: 14) {
            NavigationLink {
                MobileMangaDetailView(sourceID: entry.sourceID, sourceName: entry.sourceName, manga: entry.manga)
            } label: {
                HStack(spacing: 14) {
                    CommunityLibraryCover(entry: entry, cornerRadius: 6, placeholderFont: .headline)
                        .frame(width: 52)
                        .overlay { ShioriMobileBookSpineCrease() }
                        .clipShape(RoundedRectangle(cornerRadius: 6, style: .continuous))
                    VStack(alignment: .leading, spacing: 4) {
                        Text(entry.title)
                            .font(.headline)
                            .foregroundStyle(.primary)
                            .lineLimit(2)
                        Text("\(entry.sourceName) · \(subtitle)")
                            .font(.subheadline)
                            .foregroundStyle(.secondary)
                            .lineLimit(1)
                    }
                    Spacer(minLength: 0)
                }
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)

            ShioriQuickPlayButton(
                size: 34,
                isLoading: resumingWorkID == entry.id,
                accessibilityLabel: "快速续读\(entry.title)"
            ) {
                guard resumingWorkID == nil else { return }
                Task { await quickRead(entry, latestHistory: latestHistory) }
            }
        }
        .padding(12)
        .shioriCardTray(cornerRadius: 16)
        .contextMenu { bookActions(entry, latestHistory: latestHistory) }
    }

    private var activeFilterSummary: String? {
        var parts: [String] = []
        if chapterFilter != .all {
            parts.append(chapterFilter.title)
        }
        if let selectedSourceID,
           let name = library.entries.first(where: { $0.sourceID == selectedSourceID })?.sourceName {
            parts.append(name)
        }
        return parts.isEmpty ? nil : parts.joined(separator: " · ")
    }

    private var activeFilterChipRow: some View {
        HStack(spacing: 8) {
            if let summary = activeFilterSummary {
                Label("已筛选：\(summary)", systemImage: "line.3.horizontal.decrease.circle.fill")
                    .font(.footnote.weight(.medium))
                    .foregroundStyle(.secondary)
            }
            Spacer()
            Button("清除筛选") {
                chapterFilter = .all
                selectedSourceID = nil
            }
            .font(.footnote.weight(.semibold))
            .frame(minHeight: 44)
        }
        .padding(.horizontal, 14)
        .shioriCardTray(cornerRadius: 14)
    }

    @ViewBuilder
    private func unreadCatalogueNotice(withoutCatalogue: Int) -> some View {
        HStack(spacing: 10) {
            if let progress = libraryUpdates.backfillProgress {
                ProgressView()
                Text("正在后台补齐章节目录（\(progress.completed) / \(progress.total)），完成后自动纳入筛选…")
                    .font(.footnote)
                    .foregroundStyle(.secondary)
                Spacer()
            } else if withoutCatalogue > 0 {
                Text("有 \(withoutCatalogue) 本作品缺少章节目录，未读状态未知。")
                    .font(.footnote)
                    .foregroundStyle(.secondary)
                Spacer()
                Button("补齐目录") {
                    Task { await libraryUpdates.fillMissingCatalogues(in: library) }
                }
                .font(.footnote.weight(.semibold))
                .frame(minHeight: 44)
                .disabled(!libraryUpdates.canRefresh)
            }
        }
        .padding(.horizontal, 14)
        .padding(.vertical, 8)
        .shioriCardTray(cornerRadius: 14)
    }

    @ViewBuilder
    private var statusBanner: some View {
        if let activityTitle = libraryUpdates.activityTitle {
            HStack(spacing: 10) {
                ProgressView()
                Text(activityTitle)
                    .font(.subheadline)
                    .foregroundStyle(.secondary)
                Spacer()
            }
            .padding(.horizontal, 14)
            .padding(.vertical, 10)
            .shioriCardTray(cornerRadius: 14)
            .padding(.horizontal, 16)
        } else if chapterFilter != .unread, let progress = libraryUpdates.backfillProgress {
            HStack(spacing: 10) {
                ProgressView()
                Text("正在后台补齐章节目录（\(progress.completed) / \(progress.total)）…")
                    .font(.footnote)
                    .foregroundStyle(.secondary)
                Spacer()
            }
            .padding(.horizontal, 14)
            .padding(.vertical, 8)
            .shioriCardTray(cornerRadius: 14)
            .padding(.horizontal, 16)
        } else if let summary = libraryUpdates.summary {
            HStack(spacing: 10) {
                Text(summary)
                    .font(.footnote)
                    .foregroundStyle(.secondary)
                Spacer()
                if !libraryUpdates.chapterCheckFailures.isEmpty {
                    Button("重试失败项") {
                        Task { await libraryUpdates.retryFailedChapterChecks(in: library) }
                    }
                    .font(.footnote.weight(.semibold))
                    .frame(minHeight: 44)
                }
            }
            .padding(.horizontal, 14)
            .padding(.vertical, 8)
            .shioriCardTray(cornerRadius: 14)
            .padding(.horizontal, 16)
        }
    }

    @ViewBuilder private func bookActions(_ entry: CommunityLibraryEntry, latestHistory: CommunityHistoryEntry?) -> some View {
        Button("继续阅读", systemImage: "play.fill") {
            guard resumingWorkID == nil else { return }
            Task { await quickRead(entry, latestHistory: latestHistory) }
        }
        Button("Bangumi 追踪…", systemImage: "bookmark.circle") { bangumiEntry = entry }
        Button("AniList 追踪…", systemImage: "chart.line.uptrend.xyaxis.circle") { aniListEntry = entry }
        Button("MyAnimeList 追踪…", systemImage: "list.star") { malEntry = entry }
        Button("Shikimori 追踪…", systemImage: "sparkles.rectangle.stack") { shikimoriEntry = entry }
        Button("更换书源…", systemImage: "arrow.triangle.2.circlepath") { migrationScope = .init(books: [entry]) }
        Button("设置分类", systemImage: "folder") {
            assigningEntry = entry
        }
        Button("移出书库", systemImage: "trash", role: .destructive) {
            removeFromLibrary(entry)
        }
    }

    private func progressLabel(
        unreadCount: Int?,
        newCount: Int,
        latestHistory: CommunityHistoryEntry?
    ) -> String {
        if let unreadCount {
            return unreadCount > 0 ? "剩 \(unreadCount) 话" : "已读完"
        }
        if newCount > 0 {
            return "新 \(newCount) 话"
        }
        if let latestHistory {
            return latestHistory.chapterTitle
        }
        return "待阅读"
    }

    private func filteredEntries(for scope: SmartScope) -> [CommunityLibraryEntry] {
        let activeCategoryID: UUID? = if case .category(let id) = scope { id } else { nil }
        let updatedWorks: Set<CommunityLibraryEntry.ID> = chapterFilter == .latestUpdates
            ? Set(libraryUpdates.latestChapterCheck?.newChaptersByWork.keys.map { $0 } ?? [])
            : []
        let unreadCounts: [CommunityLibraryEntry.ID: Int] = chapterFilter == .unread
            ? libraryUpdates.unreadCounts(for: library.shelfIndex.ids)
            : [:]
        let query = CommunityLibraryQuery(
            text: searchText,
            sourceID: selectedSourceID,
            order: sortOrder,
            categoryID: activeCategoryID,
            chapterFilter: chapterFilter
        )
        var results = library.shelfIndex.matches(
            query,
            dates: history.latestReadAtByWork,
            updated: updatedWorks,
            unread: unreadCounts
        )
        if scope == .updates {
            let updated = libraryUpdates.worksWithNewChapters
            results = results.filter { updated.contains($0.id) }
        }
        return results
    }

    private func quickRead(_ entry: CommunityLibraryEntry, latestHistory: CommunityHistoryEntry?) async {
        resumingWorkID = entry.id
        defer { resumingWorkID = nil }

        if let latestHistory,
           CommunityDownloadContinuation.canResume(latestHistory, in: history),
           let copy = downloads.completed(for: entry.id, chapterKey: latestHistory.chapterKey),
           let verified = try? downloads.readableCopy(folderID: copy.folderID) {
            CommunityReadingPolicy().record { libraryUpdates.clearBadge(for: entry.id) }
            presentQuickRead(
                entry: entry,
                origin: .downloaded(verified),
                initialChapter: verified.chapter,
                chapters: [verified.chapter]
            )
            return
        }

        if CommunitySourceLoader.isInstalled(entry.sourceID) {
            do {
                let loaded = try await CommunitySourceLoader.openInstalled(entry.sourceID)
                try Task.checkCancellation()
                let update = try await loaded.source.getMangaUpdate(
                    manga: entry.manga,
                    needsDetails: false,
                    needsChapters: true
                )
                try Task.checkCancellation()
                guard let chapters = update.chapters, !chapters.isEmpty else {
                    feedback = "该作品暂无可阅读章节。"
                    return
                }
                libraryUpdates.recordCatalogue(chapters, for: entry.id)
                CommunityReadingPolicy().record { libraryUpdates.clearBadge(for: entry.id) }

                if let target = preferredReadableChapter(in: chapters, for: entry, latestHistory: latestHistory) {
                    if let copy = downloads.completed(for: entry.id, chapterKey: target.key),
                       let verified = try? downloads.readableCopy(folderID: copy.folderID) {
                        presentQuickRead(
                            entry: entry,
                            origin: .downloaded(verified),
                            initialChapter: verified.chapter,
                            chapters: chapters
                        )
                    } else {
                        presentQuickRead(
                            entry: entry,
                            origin: .online(loaded),
                            initialChapter: target,
                            chapters: chapters
                        )
                    }
                    return
                }
            } catch {
                guard !MobileCancellation.isCancelled(error) else { return }
                let offlineCopies = downloads.completed(for: entry.id)
                if let fallback = offlineCopies.first(where: { !$0.isRead }) ?? offlineCopies.first,
                   let verified = try? downloads.readableCopy(folderID: fallback.folderID) {
                    presentQuickRead(
                        entry: entry,
                        origin: .downloaded(verified),
                        initialChapter: verified.chapter,
                        chapters: offlineCopies.map(\.chapter)
                    )
                    return
                }
                feedback = "无法快速打开「\(entry.title)」：\(error.localizedDescription)"
                return
            }
        }

        let offlineCopies = downloads.completed(for: entry.id)
        if let fallback = offlineCopies.first(where: { !$0.isRead }) ?? offlineCopies.first,
           let verified = try? downloads.readableCopy(folderID: fallback.folderID) {
            presentQuickRead(
                entry: entry,
                origin: .downloaded(verified),
                initialChapter: verified.chapter,
                chapters: offlineCopies.map(\.chapter)
            )
            return
        }

        feedback = "请先在「浏览」中安装图源「\(entry.sourceName)」后再在线阅读。"
    }

    private func presentQuickRead(
        entry: CommunityLibraryEntry,
        origin: MobileReaderOrigin,
        initialChapter: AidokuMacRunner.Chapter,
        chapters: [AidokuMacRunner.Chapter]
    ) {
        readerPresentation.open(
            origin: origin,
            manga: entry.manga,
            initialChapter: initialChapter,
            chapters: chapters,
            originForChapter: { chapter in
                if let copy = downloads.completed(for: entry.id, chapterKey: chapter.key) {
                    return .downloaded(copy)
                }
                if case .online = origin {
                    return origin
                }
                return nil
            },
            onDismiss: {
                progressRevision &+= 1
            }
        )
    }

    private func preferredReadableChapter(
        in chapters: [AidokuMacRunner.Chapter],
        for entry: CommunityLibraryEntry,
        latestHistory: CommunityHistoryEntry?
    ) -> AidokuMacRunner.Chapter? {
        let unlocked = chapters.filter { !$0.locked }
        guard !unlocked.isEmpty else { return nil }

        if let latestHistory,
           CommunityDownloadContinuation.canResume(latestHistory, in: history),
           let current = unlocked.first(where: { $0.key == latestHistory.chapterKey }) {
            let progress = CommunityChapterProgress(
                sourceID: entry.sourceID,
                mangaKey: entry.mangaKey,
                chapterKey: current.key
            )
            if !progress.isCompleted {
                return current
            }
        }

        let readingOrder = Array(unlocked.reversed())
        if let firstUnread = readingOrder.first(where: { chapter in
            !CommunityChapterProgress(
                sourceID: entry.sourceID,
                mangaKey: entry.mangaKey,
                chapterKey: chapter.key
            ).isCompleted
        }) {
            return firstUnread
        }
        return readingOrder.last
    }

    private func removeFromLibrary(_ entry: CommunityLibraryEntry) {
        do {
            try library.remove(entry.id)
        } catch {
            feedback = error.localizedDescription
        }
    }
}

private struct MobileCinemaHeroEntry: Identifiable {
    let entry: CommunityLibraryEntry
    let history: CommunityHistoryEntry
    let totalChapters: Int
    let unreadCount: Int?
    let isUnavailable: Bool

    var id: CommunityLibraryEntry.ID { entry.id }

    var readChapters: Int {
        guard totalChapters > 0, let unreadCount else { return 0 }
        return max(0, min(totalChapters, totalChapters - unreadCount))
    }

    var progressFraction: Double {
        guard totalChapters > 0 else { return 0 }
        return Double(readChapters) / Double(totalChapters)
    }

    var progressSummary: String {
        if isUnavailable { return "原版本不可用" }
        if totalChapters > 0, let unreadCount {
            if unreadCount == 0 { return "共 \(totalChapters.formatted()) 话 · 已读完" }
            let pct = Int((progressFraction * 100).rounded())
            return "已读 \(readChapters.formatted()) / \(totalChapters.formatted()) 话 · \(pct)%"
        }
        return history.lastReadAt.formatted(.relative(presentation: .named))
    }
}

private struct MobileCinemaHeroBanner<MenuContent: View>: View {
    let items: [MobileCinemaHeroEntry]
    let isRegularWidth: Bool
    let sidePadding: CGFloat
    let resumingWorkID: CommunityLibraryEntry.ID?
    let onResume: (MobileCinemaHeroEntry) -> Void
    @ViewBuilder let contextMenu: (MobileCinemaHeroEntry) -> MenuContent

    @Environment(\.colorScheme) private var colorScheme
    @Environment(\.colorSchemeContrast) private var colorSchemeContrast
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.accessibilityReduceTransparency) private var reduceTransparency
    @State private var selectedIndex = 0

    private var activeIndex: Int {
        min(max(selectedIndex, 0), max(0, items.count - 1))
    }

    private var current: MobileCinemaHeroEntry {
        items[activeIndex]
    }

    var body: some View {
        let isDark = colorScheme == .dark
        let isResuming = resumingWorkID == current.entry.id
        let cardShape = RoundedRectangle(cornerRadius: 22, style: .continuous)

        ZStack(alignment: .bottomLeading) {
            GeometryReader { proxy in
                CommunityLibraryCover(entry: current.entry, cornerRadius: 0, placeholderFont: .largeTitle)
                    .id(current.id)
                    .frame(width: proxy.size.width, height: proxy.size.height)
                    .clipped()
                    .blur(radius: 30, opaque: true)
                    .saturation(isDark ? 1.22 : 1.08)
                    .brightness(isDark ? -0.26 : 0.22)
                    .opacity(isDark ? 0.65 : 0.26)
            }
            .allowsHitTesting(false)
            .accessibilityHidden(true)

            LinearGradient(
                colors: isDark
                    ? [Color.white.opacity(0.08), Color.black.opacity(0.45)]
                    : [Color.white.opacity(0.76), Color.white.opacity(0.88)],
                startPoint: .topLeading,
                endPoint: .bottomTrailing
            )
            .allowsHitTesting(false)

            if isRegularWidth {
                regularHeroContent(isResuming: isResuming)
            } else {
                compactHeroContent(isResuming: isResuming)
            }
        }
        .clipShape(cardShape)
        .overlay {
            cardShape.strokeBorder(
                ShioriTheme.cardBorder(for: colorScheme, contrast: colorSchemeContrast),
                lineWidth: colorSchemeContrast == .increased ? 1.0 : 0.75
            )
        }
        .shadow(color: ShioriTheme.cardShadow(for: colorScheme), radius: 14, y: 6)
        .onChange(of: items.map(\.id)) { _, _ in
            if selectedIndex >= items.count { selectedIndex = 0 }
        }
    }

    private func compactHeroContent(isResuming: Bool) -> some View {
        let coverShape = RoundedRectangle(cornerRadius: 10, style: .continuous)
        return VStack(alignment: .leading, spacing: 12) {
            HStack(spacing: 6) {
                Circle()
                    .fill(Color.primary)
                    .frame(width: 5, height: 5)
                Text("继续阅读 · \(current.entry.sourceName)")
                    .font(.caption.weight(.semibold))
                    .foregroundStyle(.secondary)
                    .lineLimit(1)
                Spacer(minLength: 8)
                if items.count > 1 {
                    recentSwitcherThumbnails(width: 24, height: 36)
                }
            }

            HStack(alignment: .center, spacing: 13) {
                NavigationLink {
                    MobileMangaDetailView(
                        sourceID: current.entry.sourceID,
                        sourceName: current.entry.sourceName,
                        manga: current.entry.manga
                    )
                } label: {
                    CommunityLibraryCover(entry: current.entry, cornerRadius: 10, placeholderFont: .headline)
                        .id(current.id)
                        .frame(width: 64, height: 96)
                        .overlay { ShioriMobileBookSpineCrease() }
                        .clipShape(coverShape)
                        .overlay {
                            coverShape.strokeBorder(
                                ShioriTheme.cardBorder(for: colorScheme, contrast: colorSchemeContrast),
                                lineWidth: 0.5
                            )
                        }
                        .shadow(color: .black.opacity(colorScheme == .dark ? 0.45 : 0.16), radius: 10, y: 4)
                }
                .buttonStyle(.plain)

                VStack(alignment: .leading, spacing: 5) {
                    Text(current.entry.title)
                        .font(.headline.weight(.bold))
                        .foregroundStyle(.primary)
                        .lineLimit(2)
                        .multilineTextAlignment(.leading)

                    Text(current.history.chapterTitle)
                        .font(.footnote)
                        .foregroundStyle(.secondary)
                        .lineLimit(1)

                    progressBarBlock
                        .padding(.top, 2)
                }
                .frame(maxWidth: .infinity, alignment: .leading)
            }

            GlassEffectContainer(spacing: 10) {
                HStack(spacing: 10) {
                    primaryResumeButton(isResuming: isResuming)

                    NavigationLink {
                        MobileMangaDetailView(
                            sourceID: current.entry.sourceID,
                            sourceName: current.entry.sourceName,
                            manga: current.entry.manga
                        )
                    } label: {
                        Image(systemName: "info.circle")
                            .font(.body.weight(.semibold))
                            .foregroundStyle(.primary)
                            .frame(width: 44, height: 44)
                            .contentShape(Circle())
                            .modifier(MobileCinemaGlassCircleModifier())
                    }
                    .buttonStyle(.plain)
                    .accessibilityLabel("查看《\(current.entry.title)》详情")
                }
            }
        }
        .padding(16)
        .contextMenu { contextMenu(current) }
    }

    private func regularHeroContent(isResuming: Bool) -> some View {
        let coverShape = RoundedRectangle(cornerRadius: 12, style: .continuous)
        return HStack(alignment: .center, spacing: 24) {
            VStack(alignment: .leading, spacing: 10) {
                HStack(spacing: 6) {
                    Circle().fill(Color.primary).frame(width: 5, height: 5)
                    Text("继续阅读 · \(current.entry.sourceName)")
                        .font(.caption.weight(.semibold))
                        .foregroundStyle(.secondary)
                }

                Text(current.entry.title)
                    .font(.title2.bold())
                    .foregroundStyle(.primary)
                    .lineLimit(2)

                Text(current.history.chapterTitle)
                    .font(.callout)
                    .foregroundStyle(.secondary)
                    .lineLimit(1)

                progressBarBlock
                    .frame(maxWidth: 380)

                GlassEffectContainer(spacing: 10) {
                    HStack(spacing: 10) {
                        primaryResumeButton(isResuming: isResuming)
                            .frame(maxWidth: 200)

                        NavigationLink {
                            MobileMangaDetailView(
                                sourceID: current.entry.sourceID,
                                sourceName: current.entry.sourceName,
                                manga: current.entry.manga
                            )
                        } label: {
                            Text("作品详情")
                                .font(.subheadline.weight(.semibold))
                                .foregroundStyle(.primary)
                                .padding(.horizontal, 18)
                                .frame(height: 44)
                                .contentShape(Capsule())
                                .modifier(MobileCinemaGlassCapsuleModifier())
                        }
                        .buttonStyle(.plain)
                    }
                }
                .padding(.top, 2)
            }
            .frame(maxWidth: .infinity, alignment: .leading)

            HStack(alignment: .bottom, spacing: 10) {
                if items.count > 1 {
                    VStack(spacing: 6) {
                        ForEach(Array(items.enumerated()), id: \.element.id) { index, item in
                            thumbnailButton(item: item, index: index, width: 34, height: 51)
                        }
                    }
                }

                NavigationLink {
                    MobileMangaDetailView(
                        sourceID: current.entry.sourceID,
                        sourceName: current.entry.sourceName,
                        manga: current.entry.manga
                    )
                } label: {
                    CommunityLibraryCover(entry: current.entry, cornerRadius: 12, placeholderFont: .largeTitle)
                        .id(current.id)
                        .frame(width: 118, height: 177)
                        .overlay { ShioriMobileBookSpineCrease() }
                        .clipShape(coverShape)
                        .overlay {
                            coverShape.strokeBorder(
                                ShioriTheme.cardBorder(for: colorScheme, contrast: colorSchemeContrast),
                                lineWidth: 0.5
                            )
                        }
                        .shadow(color: .black.opacity(colorScheme == .dark ? 0.55 : 0.20), radius: 14, y: 6)
                }
                .buttonStyle(.plain)
                .contextMenu { contextMenu(current) }
            }
        }
        .padding(20)
    }

    @ViewBuilder
    private var progressBarBlock: some View {
        if current.totalChapters > 0, current.unreadCount != nil {
            HStack(spacing: 10) {
                GeometryReader { proxy in
                    ZStack(alignment: .leading) {
                        Capsule().fill(Color.primary.opacity(colorScheme == .dark ? 0.22 : 0.12))
                        Capsule()
                            .fill(Color.primary.opacity(0.92))
                            .frame(width: max(6, proxy.size.width * current.progressFraction))
                    }
                }
                .frame(height: 3)

                Text(current.progressSummary)
                    .font(.caption.monospacedDigit())
                    .foregroundStyle(.secondary)
                    .lineLimit(1)
            }
        } else {
            Text(current.progressSummary)
                .font(.caption)
                .foregroundStyle(.secondary)
                .lineLimit(1)
        }
    }

    private func primaryResumeButton(isResuming: Bool) -> some View {
        let isDark = colorScheme == .dark
        let fill: Color = isDark ? Color.white : Color(red: 0.08, green: 0.08, blue: 0.10)
        let fg: Color = isDark ? .black : .white
        return Button {
            onResume(current)
        } label: {
            Group {
                if isResuming {
                    ProgressView()
                        .controlSize(.small)
                        .tint(fg)
                } else {
                    Label("继续阅读", systemImage: "play.fill")
                        .font(.subheadline.weight(.semibold))
                        .foregroundStyle(fg)
                }
            }
            .frame(maxWidth: .infinity, minHeight: 48)
            .background(Capsule().fill(fill))
            .shadow(color: .black.opacity(isDark ? 0.45 : 0.14), radius: 14, y: 6)
            .contentShape(Capsule())
        }
        .buttonStyle(.plain)
        .disabled(isResuming)
    }

    private func recentSwitcherThumbnails(width: CGFloat, height: CGFloat) -> some View {
        HStack(spacing: 6) {
            ForEach(Array(items.enumerated()), id: \.element.id) { index, item in
                thumbnailButton(item: item, index: index, width: width, height: height)
            }
        }
    }

    private func thumbnailButton(item: MobileCinemaHeroEntry, index: Int, width: CGFloat, height: CGFloat) -> some View {
        let isSelected = index == activeIndex
        let shape = RoundedRectangle(cornerRadius: 5, style: .continuous)
        return Button {
            withAnimation(reduceMotion ? nil : .snappy(duration: 0.22)) {
                selectedIndex = index
            }
        } label: {
            CommunityLibraryCover(entry: item.entry, cornerRadius: 5, placeholderFont: .caption)
                .frame(width: width, height: height)
                .clipShape(shape)
                .overlay {
                    shape.strokeBorder(
                        isSelected ? Color.primary : ShioriTheme.cardBorder(for: colorScheme, contrast: colorSchemeContrast),
                        lineWidth: isSelected ? 1.5 : 0.5
                    )
                }
                .opacity(isSelected ? 1.0 : 0.55)
        }
        .buttonStyle(.plain)
        .accessibilityLabel("切换预览《\(item.entry.title)》")
    }
}

private struct MobileCinemaGlassCircleModifier: ViewModifier {
    @Environment(\.colorScheme) private var colorScheme
    @Environment(\.colorSchemeContrast) private var colorSchemeContrast
    @Environment(\.accessibilityReduceTransparency) private var reduceTransparency

    func body(content: Content) -> some View {
        if reduceTransparency {
            content
                .background(Circle().fill(ShioriTheme.card))
                .overlay { Circle().strokeBorder(ShioriTheme.cardBorder(for: colorScheme, contrast: colorSchemeContrast), lineWidth: 0.75) }
        } else {
            content.glassEffect(.regular.interactive(), in: .circle)
        }
    }
}

private struct MobileCinemaGlassCapsuleModifier: ViewModifier {
    @Environment(\.colorScheme) private var colorScheme
    @Environment(\.colorSchemeContrast) private var colorSchemeContrast
    @Environment(\.accessibilityReduceTransparency) private var reduceTransparency

    func body(content: Content) -> some View {
        if reduceTransparency {
            content
                .background(Capsule().fill(ShioriTheme.card))
                .overlay { Capsule().strokeBorder(ShioriTheme.cardBorder(for: colorScheme, contrast: colorSchemeContrast), lineWidth: 0.75) }
        } else {
            content.glassEffect(.regular.interactive(), in: .capsule)
        }
    }
}
