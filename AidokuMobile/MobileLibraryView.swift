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

    private enum PadFilter: String, CaseIterable {
        case all = "全部作品"
        case reading = "阅读中"
        case unread = "有未读章节"
        case downloaded = "已下载"
        case updates = "本次有新章"

        var chapterFilter: CommunityLibraryQuery.ChapterFilter {
            switch self {
            case .unread: .unread
            case .updates: .latestUpdates
            default: .all
            }
        }
    }

    private struct QuickReadLaunch: Identifiable {
        let id = UUID()
        let entry: CommunityLibraryEntry
        let origin: MobileReaderOrigin
        let initialChapter: AidokuMacRunner.Chapter
        let chapters: [AidokuMacRunner.Chapter]
    }

    @EnvironmentObject private var library: CommunityLibrary
    @EnvironmentObject private var history: CommunityReadingHistory
    @EnvironmentObject private var libraryUpdates: CommunityLibraryUpdates
    @EnvironmentObject private var downloads: CommunityDownloads
    @EnvironmentObject private var localShelf: LocalComicShelf

    @State private var smartScope: SmartScope
    @AppStorage("shiori.pad.library.list") private var padList = false
    private let initialScope: SmartScope

    init(initialScope: SmartScope = .all) {
        self.initialScope = initialScope
        _smartScope = State(initialValue: initialScope)
    }
    @State private var showsSearchField = false
    @State private var searchText = ""
    @FocusState private var isSearchFocused: Bool
    @State private var selectedSourceID: String?
    @AppStorage("library.community.sortOrder") private var sortOrder = CommunityLibraryQuery.Order.recentRead
    @State private var downloadScope: CommunityLatestDownloadSelectionView.Scope?
    @State private var padFilter = PadFilter.all
    @State private var chapterFilter: CommunityLibraryQuery.ChapterFilter = .all
    @State private var showsCategoryManager = false
    @State private var showsVocabulary = false
    @State private var bangumiEntry: CommunityLibraryEntry?
    @State private var migrationScope: CommunityMigrationScope?
    @State private var assigningEntry: CommunityLibraryEntry?
    @State private var resumingWorkID: CommunityLibraryEntry.ID?
    @State private var quickLaunch: QuickReadLaunch?
    @State private var progressRevision = 0
    @State private var feedback: String?

    private let gridColumns = [
        GridItem(.flexible(), spacing: 12),
        GridItem(.flexible(), spacing: 12)
    ]

    private var updatedWorksCount: Int {
        library.entries.reduce(into: 0) { acc, entry in
            if libraryUpdates.newChapterCount(for: entry.id) > 0 {
                acc += 1
            }
        }
    }

    var body: some View {
        let _ = progressRevision
        let displayedEntries = filteredEntries()
        let unreadCounts = libraryUpdates.unreadCounts(for: displayedEntries.map(\.id))
        let latestHistoryByWork = Dictionary(
            history.latestWorks.map { ($0.manga.id, $0) },
            uniquingKeysWith: { first, _ in first }
        )

        Group {
            if ShioriTheme.isPad {
                padShelf(displayedEntries, counts: unreadCounts, historyByWork: latestHistoryByWork)
            } else {
                ZStack {
                    ShioriTheme.canvas.ignoresSafeArea()

                    VStack(spacing: 0) {
                        headerBar

                        if showsSearchField {
                            ShioriInlineSearchField(
                                text: $searchText,
                                placeholder: smartScope == .local ? "搜索本地漫画或 EPUB" : "筛选书库作品",
                                isFocused: $isSearchFocused
                            )
                            .padding(.horizontal, 16)
                            .padding(.top, 4)
                            .padding(.bottom, 6)
                            .transition(.move(edge: .top).combined(with: .opacity))
                        }

                        smartPillStrip
                            .padding(.vertical, 8)

                        Group {
                            switch smartScope {
                            case .local:
                                MobileLocalShelfView(searchText: $searchText)
                            case .history:
                                MobileHistoryView(embedded: true, filterText: searchText)
                            case .all, .updates, .category:
                                communityShelfContent(
                                    displayedEntries: displayedEntries,
                                    unreadCounts: unreadCounts,
                                    latestHistoryByWork: latestHistoryByWork
                                )
                            }
                        }
                        .overlay {
                            if isSearchFocused {
                                Color.black.opacity(0.001)
                                    .contentShape(Rectangle())
                                    .onTapGesture {
                                        isSearchFocused = false
                                        MobileKeyboard.dismiss()
                                    }
                            }
                        }
                    }
                }
                .toolbar(.hidden, for: .navigationBar)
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
        .sheet(item: $bangumiEntry) { entry in
            BangumiView(entry: entry)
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
        .fullScreenCover(item: $quickLaunch, onDismiss: {
            progressRevision &+= 1
        }) { launch in
            MobileImmersiveReader(
                origin: launch.origin,
                manga: launch.entry.manga,
                initialChapter: launch.initialChapter,
                chapters: launch.chapters,
                originForChapter: { chapter in
                    if let copy = downloads.completed(for: launch.entry.id, chapterKey: chapter.key) {
                        return .downloaded(copy)
                    }
                    if case .online = launch.origin {
                        return launch.origin
                    }
                    return nil
                }
            )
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

    private var scopeTitle: String {
        switch smartScope {
        case .all: "书库"
        case .updates: "有新章"
        case .history: "阅读历史"
        case .local: "本地书架"
        case .category(let id): library.categoryIndex.categories.first { $0.id == id }?.name ?? "书库"
        }
    }

    private func padShelf(
        _ entries: [CommunityLibraryEntry], counts: [CommunityLibraryEntry.ID: Int],
        historyByWork: [CommunityLibraryEntry.ID: CommunityHistoryEntry]
    ) -> some View {
        Group {
            switch smartScope {
            case .history: MobileHistoryView(embedded: false, filterText: searchText)
            case .local: MobileLocalShelfView(searchText: $searchText)
            default:
                communityShelfContent(displayedEntries: entries, unreadCounts: counts, latestHistoryByWork: historyByWork)
            }
        }
        .navigationTitle(scopeTitle)
        .navigationBarTitleDisplayMode(.large)
        .toolbar(.visible, for: .navigationBar)
        .searchable(text: $searchText, prompt: "搜索\(scopeTitle)")
        .toolbar {
            ToolbarItemGroup(placement: .topBarTrailing) {
                if smartScope != .local && smartScope != .history {
                    Button("检查更新", systemImage: "arrow.clockwise") {
                        Task { await libraryUpdates.refresh(library) }
                    }.disabled(!libraryUpdates.canRefresh || library.entries.isEmpty)
                    Button(padList ? "宫格视图" : "列表视图", systemImage: padList ? "square.grid.2x2" : "list.bullet") {
                        padList.toggle()
                    }
                }
                filterAndMoreMenu
            }
        }
    }

    private var padShelfControls: some View {
        HStack {
            Picker(selection: $padFilter) {
                ForEach(PadFilter.allCases, id: \.self) { Text($0.rawValue).tag($0) }
            } label: { Text("章节筛选") }
            .pickerStyle(.menu).buttonStyle(.glass)
            Spacer()
            Menu {
                Picker("排序方式", selection: $sortOrder) {
                    ForEach(CommunityLibraryQuery.Order.allCases, id: \.self) { Text($0.title).tag($0) }
                }
            } label: {
                Label(sortOrder.title, systemImage: "arrow.up.arrow.down").font(.subheadline.weight(.medium))
            }
        }.padding(.horizontal, 24).padding(.vertical, 6)
    }

    private func padBook(
        _ entry: CommunityLibraryEntry, unreadCount: Int?, newCount: Int,
        isUnavailable: Bool, latestHistory: CommunityHistoryEntry?
    ) -> some View {
        let progress = latestHistory?.chapterTitle ?? progressLabel(
            unreadCount: unreadCount, newCount: newCount, latestHistory: latestHistory
        )
        let subtitle = isUnavailable ? "原作品失效" : newCount > 0 ? "新增 \(newCount) 话" : progress
        let layout = padList ? AnyLayout(HStackLayout(spacing: 16)) : AnyLayout(VStackLayout(alignment: .leading, spacing: 10))
        return layout {
            NavigationLink {
                MobileMangaDetailView(sourceID: entry.sourceID, sourceName: entry.sourceName, manga: entry.manga)
            } label: {
                CommunityLibraryCover(entry: entry, cornerRadius: 6, placeholderFont: .title2)
                    .frame(width: padList ? 52 : nil)
                    .shadow(color: .black.opacity(0.14), radius: 4, y: 3)
            }.buttonStyle(.plain).accessibilityLabel(entry.title)
            HStack(alignment: .top, spacing: 4) {
                NavigationLink {
                    MobileMangaDetailView(sourceID: entry.sourceID, sourceName: entry.sourceName, manga: entry.manga)
                } label: {
                    VStack(alignment: .leading, spacing: 4) {
                        Text(entry.title).font(padList ? .headline : .subheadline.weight(.semibold)).lineLimit(padList ? 2 : 1)
                        Text("\(entry.sourceName) · \(subtitle)")
                            .font(padList ? .subheadline : .caption).foregroundStyle(.secondary).lineLimit(1)
                    }.frame(maxWidth: .infinity, alignment: .leading)
                }.buttonStyle(.plain)
                if resumingWorkID == entry.id {
                    ProgressView().controlSize(.small)
                } else {
                    Menu { bookActions(entry, latestHistory: latestHistory) } label: {
                        Label("作品操作", systemImage: "ellipsis").labelStyle(.iconOnly).fontWeight(.bold)
                    }.tint(.secondary)
                }
            }
        }.contextMenu { bookActions(entry, latestHistory: latestHistory) }
    }

    private var headerBar: some View {
        ShioriPageHeader(title: "书库") {
            ShioriCircleIconButton(
                systemImage: "magnifyingglass",
                isActive: showsSearchField || !searchText.isEmpty,
                accessibilityLabel: "筛选书库"
            ) {
                withAnimation(.snappy(duration: 0.22)) {
                    if showsSearchField {
                        isSearchFocused = false
                        MobileKeyboard.dismiss()
                        searchText = ""
                        showsSearchField = false
                    } else {
                        showsSearchField = true
                        isSearchFocused = true
                    }
                }
            }

            if smartScope != .local && smartScope != .history {
                ShioriCircleIconButton(
                    systemImage: "arrow.clockwise",
                    isLoading: libraryUpdates.isRefreshing,
                    accessibilityLabel: "检查更新"
                ) {
                    guard libraryUpdates.canRefresh, !library.entries.isEmpty else { return }
                    Task { await libraryUpdates.refresh(library) }
                }
                .disabled(!libraryUpdates.canRefresh || library.entries.isEmpty)
            }

            filterAndMoreMenu
        }
    }

    private var filterAndMoreMenu: some View {
        Menu {
            if ShioriTheme.isPad && initialScope == .all {
                Picker("书架", selection: $smartScope) {
                    Text("全部作品").tag(SmartScope.all)
                    Text("阅读历史").tag(SmartScope.history)
                    Text("本地书架").tag(SmartScope.local)
                    Text("有新章").tag(SmartScope.updates)
                    ForEach(library.categoryIndex.categories, id: \.id) { category in
                        Text(category.name).tag(SmartScope.category(category.id))
                    }
                }
            }
            if !ShioriTheme.isPad {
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
            }

            let sources = CommunityLibraryQuery.sourceOptions(
                from: library.entries.map { ($0.sourceID, $0.sourceName) }
            )
            if sources.count > 1 {
                Picker("按图源筛选", selection: $selectedSourceID) {
                    Text("全部图源").tag(Optional<String>.none)
                    ForEach(sources) { option in
                        Text(option.title).tag(Optional(option.id))
                    }
                }
            }

            Divider()

            CommunityMigrationMenu(entries: library.entries, scope: $migrationScope)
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
                    downloadScope = .init(checkID: libraryUpdates.latestChapterCheckID, workIDs: filteredEntries().map(\.id))
                }
            }

            if library.entries.contains(where: { !libraryUpdates.hasCatalogue(for: $0.id) }) {
                Button("补齐缺失章节目录", systemImage: "list.bullet.rectangle") {
                    Task { await libraryUpdates.fillMissingCatalogues(in: library) }
                }
            }
        } label: {
            if ShioriTheme.isPad {
                Label("更多", systemImage: "ellipsis")
            } else {
                ShioriCircleMenuLabel(systemImage: "line.3.horizontal.decrease")
            }
        }
        .accessibilityLabel("书库筛选与分类管理")
    }

    private var smartPillStrip: some View {
        ScrollView(.horizontal, showsIndicators: false) {
            HStack(spacing: 8) {
                ShioriSmartPill(
                    title: library.entries.isEmpty ? "全部" : "全部 \(library.entries.count)",
                    isSelected: smartScope == .all
                ) {
                    withAnimation(.snappy(duration: 0.2)) { smartScope = .all }
                }

                if updatedWorksCount > 0 || smartScope == .updates {
                    ShioriSmartPill(
                        title: "有新章 \(updatedWorksCount)",
                        isSelected: smartScope == .updates,
                        style: .alertDot
                    ) {
                        withAnimation(.snappy(duration: 0.2)) { smartScope = .updates }
                    }
                }

                ShioriSmartPill(
                    title: localShelf.entries.isEmpty ? "本地书架" : "本地书架 \(localShelf.entries.count)",
                    isSelected: smartScope == .local
                ) {
                    withAnimation(.snappy(duration: 0.2)) { smartScope = .local }
                }

                ShioriSmartPill(
                    title: "阅读历史",
                    isSelected: smartScope == .history
                ) {
                    withAnimation(.snappy(duration: 0.2)) { smartScope = .history }
                }

                ForEach(library.categoryIndex.categories) { category in
                    ShioriSmartPill(
                        title: category.name,
                        isSelected: smartScope == .category(category.id)
                    ) {
                        withAnimation(.snappy(duration: 0.2)) { smartScope = .category(category.id) }
                    }
                }
            }
            .padding(.horizontal, 16)
        }
    }

    @ViewBuilder
    private func communityShelfContent(
        displayedEntries: [CommunityLibraryEntry],
        unreadCounts: [CommunityLibraryEntry.ID: Int],
        latestHistoryByWork: [CommunityLibraryEntry.ID: CommunityHistoryEntry]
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
            ScrollView {
                VStack(alignment: .leading, spacing: 12) {
                    if ShioriTheme.isPad { padShelfControls }
                    statusBanner

                    if activeFilterSummary != nil {
                        activeFilterChipRow
                    }

                    if displayedEntries.isEmpty {
                        ContentUnavailableView(
                            "没有符合条件的作品",
                            systemImage: "line.3.horizontal.decrease.circle",
                            description: Text("尝试切换筛选条件、清空图源筛选或搜索关键词。")
                        )
                        .padding(.top, 44)
                    } else {
                        if ShioriTheme.isPad {
                            let grid = padList ? [GridItem(.flexible())] : ShioriTheme.padBookColumns
                            LazyVGrid(columns: grid, spacing: padList ? 18 : 28) {
                                ForEach(displayedEntries) { entry in
                                    padBook(entry, unreadCount: unreadCounts[entry.id],
                                            newCount: libraryUpdates.newChapterCount(for: entry.id),
                                            isUnavailable: libraryUpdates.unavailableWorks.contains(entry.id),
                                            latestHistory: latestHistoryByWork[entry.id])
                                }
                            }.padding(.horizontal, 24)
                        } else {
                            LazyVGrid(columns: gridColumns, spacing: 14) {
                                ForEach(displayedEntries) { entry in
                                    libraryCardTray(
                                        entry,
                                        unreadCount: unreadCounts[entry.id],
                                        newCount: libraryUpdates.newChapterCount(for: entry.id),
                                        isUnavailable: libraryUpdates.unavailableWorks.contains(entry.id),
                                        latestHistory: latestHistoryByWork[entry.id]
                                    )
                                }
                            }
                            .padding(.horizontal, 16)
                        }
                    }
                }
                .padding(.top, 4)
                .padding(.bottom, 24)
            }
            .refreshable {
                guard libraryUpdates.canRefresh else { return }
                await libraryUpdates.refresh(library)
            }
        }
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
                    .font(.caption.weight(.medium))
                    .foregroundStyle(.secondary)
            }
            Spacer()
            Button("清除筛选") {
                chapterFilter = .all
                selectedSourceID = nil
            }
            .font(.caption.weight(.semibold))
            .foregroundStyle(Color.accentColor)
        }
        .padding(.horizontal, 14)
        .padding(.vertical, 9)
        .shioriCardTray(cornerRadius: 14)
        .padding(.horizontal, 16)
    }

    @ViewBuilder
    private var statusBanner: some View {
        if let activity = libraryUpdates.activityTitle {
            HStack(spacing: 8) {
                ProgressView()
                    .controlSize(.small)
                Text(activity)
                    .font(.caption.weight(.medium))
                    .foregroundStyle(.secondary)
                Spacer()
            }
            .padding(.horizontal, 14)
            .padding(.vertical, 10)
            .shioriCardTray(cornerRadius: 14)
            .padding(.horizontal, 16)
        } else if let summary = libraryUpdates.summary, !libraryUpdates.chapterCheckFailures.isEmpty {
            HStack(spacing: 8) {
                Text(summary)
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    .lineLimit(1)
                Spacer()
                Button("重试") {
                    Task { await libraryUpdates.retryFailedChapterChecks(in: library) }
                }
                .font(.caption.weight(.semibold))
                .foregroundStyle(Color.accentColor)
            }
            .padding(.horizontal, 14)
            .padding(.vertical, 10)
            .shioriCardTray(cornerRadius: 14)
            .padding(.horizontal, 16)
        }
    }

    private func libraryCardTray(
        _ entry: CommunityLibraryEntry,
        unreadCount: Int?,
        newCount: Int,
        isUnavailable: Bool,
        latestHistory: CommunityHistoryEntry?
    ) -> some View {
        VStack(alignment: .leading, spacing: 8) {
            NavigationLink {
                MobileMangaDetailView(
                    sourceID: entry.sourceID,
                    sourceName: entry.sourceName,
                    manga: entry.manga
                )
            } label: {
                ZStack(alignment: .topTrailing) {
                    CommunityLibraryCover(entry: entry, cornerRadius: 12, placeholderFont: .title2)

                    if isUnavailable {
                        ShioriCornerBadge(text: "失效", style: .warning)
                            .padding(7)
                    } else if newCount > 0 {
                        ShioriCornerBadge(text: "+\(newCount)", style: .crimson)
                            .padding(7)
                    }
                }
            }
            .buttonStyle(.plain)

            VStack(alignment: .leading, spacing: 7) {
                HStack(alignment: .center, spacing: 6) {
                    NavigationLink {
                        MobileMangaDetailView(
                            sourceID: entry.sourceID,
                            sourceName: entry.sourceName,
                            manga: entry.manga
                        )
                    } label: {
                        Text(entry.title)
                            .font(.subheadline.weight(.semibold))
                            .foregroundStyle(.primary)
                            .lineLimit(1)
                            .frame(maxWidth: .infinity, alignment: .leading)
                    }
                    .buttonStyle(.plain)

                    ShioriQuickPlayButton(
                        size: 27,
                        isLoading: resumingWorkID == entry.id,
                        accessibilityLabel: "快速续读\(entry.title)"
                    ) {
                        guard resumingWorkID == nil else { return }
                        Task { await quickRead(entry, latestHistory: latestHistory) }
                    }
                }

                HStack(spacing: 6) {
                    ShioriTagPill(
                        text: entry.sourceName,
                        tone: .forSource(id: entry.sourceID, name: entry.sourceName)
                    )

                    Spacer(minLength: 4)

                    Text(progressLabel(unreadCount: unreadCount, newCount: newCount, latestHistory: latestHistory))
                        .font(.caption2)
                        .foregroundStyle(.secondary)
                        .monospacedDigit()
                        .lineLimit(1)
                }
            }
            .padding(.horizontal, 3)
            .padding(.bottom, 2)
        }
        .padding(8)
        .shioriCardTray(cornerRadius: 18)
        .contextMenu { bookActions(entry, latestHistory: latestHistory) }
    }

    @ViewBuilder private func bookActions(_ entry: CommunityLibraryEntry, latestHistory: CommunityHistoryEntry?) -> some View {
        Button("继续阅读", systemImage: "play.fill") {
            guard resumingWorkID == nil else { return }
            Task { await quickRead(entry, latestHistory: latestHistory) }
        }
        Button("Bangumi 追踪…", systemImage: "bookmark.circle") { bangumiEntry = entry }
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

    private func filteredEntries() -> [CommunityLibraryEntry] {
        let latestReadByWork = Dictionary(
            history.latestWorks.map { ($0.manga.id, $0.lastReadAt) },
            uniquingKeysWith: { first, _ in first }
        )
        let membership = library.categoryIndex.membershipByWork
        let updatedWorks: Set<CommunityLibraryEntry.ID> = libraryUpdates.latestChapterCheck.map {
            Set($0.newChaptersByWork.keys)
        } ?? []
        let items = library.entries.map { entry in
            CommunityLibraryQuery.Item(
                title: entry.title,
                sourceID: entry.sourceID,
                lastReadAt: latestReadByWork[entry.id],
                categoryIDs: membership[entry.id] ?? [],
                updatedInLatestCheck: updatedWorks.contains(entry.id)
            )
        }
        let activeCategoryID: UUID? = if case .category(let id) = smartScope { id } else { nil }
        let unreadCounts = libraryUpdates.unreadCounts(for: library.entries.map(\.id))
        let query = CommunityLibraryQuery(
            text: searchText,
            sourceID: selectedSourceID,
            order: sortOrder,
            categoryID: activeCategoryID,
            chapterFilter: ShioriTheme.isPad ? padFilter.chapterFilter : chapterFilter
        )
        let indices = query.matchingIndices(in: items) { index in
            let id = library.entries[index].id
            guard let count = unreadCounts[id] else { return .unknown }
            return count > 0 ? .hasUnread : .noUnread
        }
        var results = indices.map { library.entries[$0] }
        if padFilter == .downloaded {
            let offline = Set(downloads.entries.map { $0.manga.id })
            results.removeAll { !offline.contains($0.id) }
        } else if padFilter == .reading {
            results.removeAll { latestReadByWork[$0.id] == nil || unreadCounts[$0.id] == 0 }
        }
        if smartScope == .updates {
            results = results.filter { libraryUpdates.newChapterCount(for: $0.id) > 0 }
        }
        return results
    }

    private func quickRead(_ entry: CommunityLibraryEntry, latestHistory: CommunityHistoryEntry?) async {
        resumingWorkID = entry.id
        defer { resumingWorkID = nil }

        // 1. Offline continuation first when a matching downloaded copy exists
        if let latestHistory,
           CommunityDownloadContinuation.canResume(latestHistory, in: history),
           let copy = downloads.completed(for: entry.id, chapterKey: latestHistory.chapterKey),
           let verified = try? downloads.readableCopy(folderID: copy.folderID) {
            CommunityReadingPolicy().record { libraryUpdates.clearBadge(for: entry.id) }
            quickLaunch = QuickReadLaunch(
                entry: entry,
                origin: .downloaded(verified),
                initialChapter: verified.chapter,
                chapters: [verified.chapter]
            )
            return
        }

        // 2. Online source fetch for exact history chapter or first unread chapter in reading order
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
                        quickLaunch = QuickReadLaunch(
                            entry: entry,
                            origin: .downloaded(verified),
                            initialChapter: verified.chapter,
                            chapters: chapters
                        )
                    } else {
                        quickLaunch = QuickReadLaunch(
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
                // Fall back to local offline copies if available
                let offlineCopies = downloads.completed(for: entry.id)
                if let fallback = offlineCopies.first(where: { !$0.isRead }) ?? offlineCopies.first,
                   let verified = try? downloads.readableCopy(folderID: fallback.folderID) {
                    quickLaunch = QuickReadLaunch(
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

        // 3. Offline-only fallback when source plugin is uninstalled
        let offlineCopies = downloads.completed(for: entry.id)
        if let fallback = offlineCopies.first(where: { !$0.isRead }) ?? offlineCopies.first,
           let verified = try? downloads.readableCopy(folderID: fallback.folderID) {
            quickLaunch = QuickReadLaunch(
                entry: entry,
                origin: .downloaded(verified),
                initialChapter: verified.chapter,
                chapters: offlineCopies.map(\.chapter)
            )
            return
        }

        feedback = "请先在「浏览」中安装图源「\(entry.sourceName)」后再在线阅读。"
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

        // Aidoku sources return chapters newest-first; reading order is reversed (oldest-first).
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
