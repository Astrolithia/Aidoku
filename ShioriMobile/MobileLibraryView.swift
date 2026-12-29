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

    private struct QuickReadLaunch: Identifiable {
        let id = UUID()
        let entry: CommunityLibraryEntry
        let origin: MobileReaderOrigin
        let initialChapter: AidokuMacRunner.Chapter
        let chapters: [AidokuMacRunner.Chapter]
    }

    private struct ContinueReadingItem: Identifiable {
        let entry: CommunityLibraryEntry
        let history: CommunityHistoryEntry
        var id: CommunityLibraryEntry.ID { entry.id }
    }

    @Environment(\.horizontalSizeClass) private var horizontalSizeClass
    @Environment(\.colorScheme) private var colorScheme
    @Environment(\.colorSchemeContrast) private var colorSchemeContrast
    @EnvironmentObject private var library: CommunityLibrary
    @EnvironmentObject private var history: CommunityReadingHistory
    @EnvironmentObject private var libraryUpdates: CommunityLibraryUpdates
    @EnvironmentObject private var downloads: CommunityDownloads
    @EnvironmentObject private var localShelf: LocalComicShelf

    @State private var smartScope: SmartScope
    @AppStorage("shiori.pad.library.list") private var usesListLayout = false
    private let initialScope: SmartScope

    init(initialScope: SmartScope = .all) {
        self.initialScope = initialScope
        _smartScope = State(initialValue: initialScope)
    }

    @State private var searchText = ""
    @State private var selectedSourceID: String?
    @AppStorage("library.community.sortOrder") private var sortOrder = CommunityLibraryQuery.Order.recentRead
    @State private var downloadScope: CommunityLatestDownloadSelectionView.Scope?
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

    private var updatedWorksCount: Int {
        library.entries.reduce(into: 0) { acc, entry in
            if libraryUpdates.newChapterCount(for: entry.id) > 0 {
                acc += 1
            }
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

    private var continueReadingItems: [ContinueReadingItem] {
        let booksByID = Dictionary(library.entries.map { ($0.id, $0) }, uniquingKeysWith: { first, _ in first })
        return history.latestWorks.compactMap { item in
            guard let entry = booksByID[item.manga.id] else { return nil }
            return ContinueReadingItem(entry: entry, history: item)
        }.prefix(3).map { $0 }
    }

    private var showsContinueStage: Bool {
        smartScope == .all
            && searchText.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
            && selectedSourceID == nil
            && chapterFilter == .all
            && !continueReadingItems.isEmpty
    }

    var body: some View {
        let _ = progressRevision
        let displayedEntries = filteredEntries()
        let unreadCounts = libraryUpdates.unreadCounts(for: displayedEntries.map(\.id))
        let latestHistoryByWork = Dictionary(
            history.latestWorks.map { ($0.manga.id, $0) },
            uniquingKeysWith: { first, _ in first }
        )

        VStack(spacing: 0) {
            if initialScope == .all && horizontalSizeClass == .compact {
                smartPillStrip
                    .padding(.vertical, 4)
            }

            Group {
                switch smartScope {
                case .local:
                    MobileLocalShelfView(searchText: $searchText)
                case .history:
                    MobileHistoryView(embedded: horizontalSizeClass == .compact, filterText: searchText)
                case .all, .updates, .category:
                    communityShelfContent(
                        displayedEntries: displayedEntries,
                        unreadCounts: unreadCounts,
                        latestHistoryByWork: latestHistoryByWork
                    )
                }
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)
        }
        .background(ShioriTheme.canvas)
        .navigationTitle(scopeTitle)
        .navigationBarTitleDisplayMode(.large)
        .searchable(text: $searchText, prompt: "搜索\(scopeTitle)")
        .toolbar {
            ToolbarItemGroup(placement: .topBarTrailing) {
                if smartScope != .local && smartScope != .history {
                    Button("检查更新", systemImage: "arrow.clockwise") {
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

    private var filterAndMoreMenu: some View {
        Menu {
            if initialScope == .all && horizontalSizeClass == .regular {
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
            Label("筛选与管理", systemImage: chapterFilter != .all || selectedSourceID != nil
                  ? "line.3.horizontal.decrease.circle.fill"
                  : "line.3.horizontal.decrease.circle")
        }
    }

    private var smartPillStrip: some View {
        ScrollView(.horizontal, showsIndicators: false) {
            GlassEffectContainer(spacing: 8) {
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
                        title: localShelf.entries.isEmpty ? "本地书架" : "本地 \(localShelf.entries.count)",
                        isSelected: smartScope == .local
                    ) {
                        withAnimation(.snappy(duration: 0.2)) { smartScope = .local }
                    }

                    ShioriSmartPill(
                        title: "历史",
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
            GeometryReader { proxy in
                let width = proxy.size.width
                let isRegularList = horizontalSizeClass == .regular && usesListLayout
                let columns = isRegularList
                    ? [GridItem(.flexible())]
                    : ShioriTheme.evenShelfColumns(for: width, spacing: horizontalSizeClass == .regular ? 18 : 14)
                let sidePadding: CGFloat = horizontalSizeClass == .regular ? 24 : 16

                ScrollView {
                    VStack(alignment: .leading, spacing: 20) {
                        statusBanner

                        if activeFilterSummary != nil {
                            activeFilterChipRow
                                .padding(.horizontal, sidePadding)
                        }

                        if showsContinueStage {
                            continueReadingStage(
                                items: continueReadingItems,
                                unreadCounts: unreadCounts,
                                containerWidth: width,
                                sidePadding: sidePadding
                            )
                        }

                        if displayedEntries.isEmpty {
                            ContentUnavailableView(
                                "没有符合条件的作品",
                                systemImage: "line.3.horizontal.decrease.circle",
                                description: Text("尝试切换筛选条件、清空图源筛选或搜索关键词。")
                            )
                            .padding(.top, 44)
                        } else {
                            VStack(alignment: .leading, spacing: 14) {
                                HStack(alignment: .firstTextBaseline, spacing: 8) {
                                    Text(showsContinueStage ? "全部书架" : scopeTitle)
                                        .font(.title3.weight(.bold))
                                    Text("\(displayedEntries.count.formatted()) 部")
                                        .font(.subheadline.monospacedDigit())
                                        .foregroundStyle(.secondary)
                                    Spacer()
                                }
                                .padding(.horizontal, sidePadding)

                                LazyVGrid(columns: columns, spacing: isRegularList ? 16 : 22) {
                                    ForEach(displayedEntries) { entry in
                                        let unread = unreadCounts[entry.id]
                                        let newCount = libraryUpdates.newChapterCount(for: entry.id)
                                        let isUnavailable = libraryUpdates.unavailableWorks.contains(entry.id)
                                        let latest = latestHistoryByWork[entry.id]
                                        if isRegularList {
                                            regularListRow(
                                                entry,
                                                unreadCount: unread,
                                                newCount: newCount,
                                                isUnavailable: isUnavailable,
                                                latestHistory: latest
                                            )
                                        } else {
                                            hardcoverBookTile(
                                                entry,
                                                unreadCount: unread,
                                                newCount: newCount,
                                                isUnavailable: isUnavailable,
                                                latestHistory: latest
                                            )
                                        }
                                    }
                                }
                                .padding(.horizontal, sidePadding)
                            }
                        }
                    }
                    .padding(.top, 6)
                    .padding(.bottom, 28)
                }
                .refreshable {
                    guard libraryUpdates.canRefresh else { return }
                    await libraryUpdates.refresh(library)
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
        let cardWidth = items.count == 1
            ? max(280, containerWidth - sidePadding * 2)
            : min(max(300, containerWidth - sidePadding * 2 - 24), 440)

        return VStack(alignment: .leading, spacing: 10) {
            HStack(alignment: .firstTextBaseline) {
                Text("正在阅读")
                    .font(.title3.weight(.bold))
                Spacer()
                if items.count > 1 {
                    Text("左右滑动切换")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }
            }
            .padding(.horizontal, sidePadding)

            ScrollView(.horizontal, showsIndicators: false) {
                HStack(spacing: 14) {
                    ForEach(Array(items.enumerated()), id: \.element.id) { index, item in
                        let total = libraryUpdates.readableChapterKeys(for: item.entry.id).count
                        let unread = unreadCounts[item.entry.id]
                        let isUnavailable = libraryUpdates.unavailableWorks.contains(item.entry.id)
                        MobileBookmarkHeroCard(
                            entry: item.entry,
                            chapterTitle: item.history.chapterTitle,
                            lastReadAt: item.history.lastReadAt,
                            totalChapters: isUnavailable ? 0 : total,
                            unreadCount: isUnavailable ? nil : unread,
                            isUnavailable: isUnavailable,
                            showsRibbon: index == 0,
                            isProminent: index == 0,
                            isResuming: resumingWorkID == item.entry.id,
                            onResume: {
                                guard resumingWorkID == nil else { return }
                                Task { await quickRead(item.entry, latestHistory: item.history) }
                            }
                        )
                        .frame(width: cardWidth)
                        .contextMenu { bookActions(item.entry, latestHistory: item.history) }
                    }
                }
                .scrollTargetLayout()
                .padding(.horizontal, sidePadding)
                .padding(.vertical, 2)
            }
            .scrollTargetBehavior(.viewAligned)
        }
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
                tagText: entry.sourceName,
                tagTone: .forSource(id: entry.sourceID, name: entry.sourceName),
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
            chapterFilter: chapterFilter
        )
        let indices = query.matchingIndices(in: items) { index in
            let id = library.entries[index].id
            guard let count = unreadCounts[id] else { return .unknown }
            return count > 0 ? .hasUnread : .noUnread
        }
        var results = indices.map { library.entries[$0] }
        if smartScope == .updates {
            results = results.filter { libraryUpdates.newChapterCount(for: $0.id) > 0 }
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
            quickLaunch = QuickReadLaunch(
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

private struct MobileBookmarkHeroCard: View {
    let entry: CommunityLibraryEntry
    let chapterTitle: String
    let lastReadAt: Date
    let totalChapters: Int
    let unreadCount: Int?
    let isUnavailable: Bool
    let showsRibbon: Bool
    let isProminent: Bool
    let isResuming: Bool
    let onResume: () -> Void

    @Environment(\.colorScheme) private var colorScheme
    @Environment(\.colorSchemeContrast) private var colorSchemeContrast

    private var readChapters: Int {
        guard totalChapters > 0, let unreadCount else { return 0 }
        return max(0, min(totalChapters, totalChapters - unreadCount))
    }

    private var progressFraction: Double {
        guard totalChapters > 0 else { return 0 }
        return Double(readChapters) / Double(totalChapters)
    }

    private var progressSummary: String {
        if isUnavailable { return "原版本不可用" }
        if totalChapters > 0, let unreadCount {
            if unreadCount == 0 { return "共 \(totalChapters.formatted()) 话 · 已读完" }
            return "已读 \(readChapters.formatted())/\(totalChapters.formatted()) 话 · 余 \(unreadCount.formatted()) 话"
        }
        return lastReadAt.formatted(.relative(presentation: .named))
    }

    var body: some View {
        let tone = ShioriPastelTone.forSource(id: entry.sourceID, name: entry.sourceName)
        let crimson = ShioriTheme.crimsonForeground(for: colorScheme, contrast: colorSchemeContrast)
        let shape = RoundedRectangle(cornerRadius: 20, style: .continuous)
        let coverShape = RoundedRectangle(cornerRadius: 10, style: .continuous)

        HStack(spacing: 14) {
            NavigationLink {
                MobileMangaDetailView(sourceID: entry.sourceID, sourceName: entry.sourceName, manga: entry.manga)
            } label: {
                CommunityLibraryCover(entry: entry, cornerRadius: 10, placeholderFont: .title2)
                    .frame(width: 82, height: 123)
                    .overlay { ShioriMobileBookSpineCrease() }
                    .clipShape(coverShape)
                    .shadow(color: .black.opacity(colorScheme == .dark ? 0.45 : 0.18), radius: 8, y: 4)
            }
            .buttonStyle(.plain)
            .accessibilityLabel("打开《\(entry.title)》详情")

            VStack(alignment: .leading, spacing: 6) {
                HStack(spacing: 6) {
                    ShioriTagPill(text: entry.sourceName, tone: tone)
                    Text(lastReadAt.formatted(.relative(presentation: .named)))
                        .font(.caption2)
                        .foregroundStyle(.secondary)
                        .lineLimit(1)
                }

                NavigationLink {
                    MobileMangaDetailView(sourceID: entry.sourceID, sourceName: entry.sourceName, manga: entry.manga)
                } label: {
                    VStack(alignment: .leading, spacing: 2) {
                        Text(entry.title)
                            .font(.headline.weight(.bold))
                            .foregroundStyle(.primary)
                            .lineLimit(2)
                            .multilineTextAlignment(.leading)
                        Text(chapterTitle)
                            .font(.footnote)
                            .foregroundStyle(.secondary)
                            .lineLimit(1)
                    }
                    .frame(maxWidth: .infinity, alignment: .leading)
                }
                .buttonStyle(.plain)

                if totalChapters > 0, unreadCount != nil {
                    VStack(alignment: .leading, spacing: 4) {
                        GeometryReader { proxy in
                            ZStack(alignment: .leading) {
                                Capsule().fill(Color.primary.opacity(colorScheme == .dark ? 0.14 : 0.08))
                                Capsule()
                                    .fill(crimson)
                                    .frame(width: max(6, proxy.size.width * progressFraction))
                            }
                        }
                        .frame(height: 4)

                        Text(progressSummary)
                            .font(.caption2.monospacedDigit())
                            .foregroundStyle(.secondary)
                            .lineLimit(1)
                    }
                }

                Button(action: onResume) {
                    Group {
                        if isResuming {
                            ProgressView()
                                .controlSize(.small)
                        } else {
                            Label("继续阅读", systemImage: "play.fill")
                                .font(.footnote.weight(.semibold))
                        }
                    }
                    .frame(maxWidth: .infinity, minHeight: 34)
                }
                .modifier(HeroResumeButtonStyle(isProminent: isProminent, scheme: colorScheme, contrast: colorSchemeContrast))
                .disabled(isResuming)
                .padding(.top, 2)
            }
            .frame(maxWidth: .infinity, alignment: .leading)
        }
        .padding(14)
        .background {
            shape.fill(
                LinearGradient(
                    colors: [tone.glow(for: colorScheme), ShioriTheme.card, ShioriTheme.card],
                    startPoint: .topLeading,
                    endPoint: .bottomTrailing
                )
            )
            .background(ShioriTheme.card, in: shape)
        }
        .overlay(alignment: .topTrailing) {
            if showsRibbon {
                ShioriMobileBookmarkRibbon()
                    .padding(.trailing, 18)
            }
        }
        .overlay {
            shape.strokeBorder(
                ShioriTheme.cardBorder(for: colorScheme, contrast: colorSchemeContrast),
                lineWidth: colorSchemeContrast == .increased ? 1.25 : 0.6
            )
        }
        .shadow(color: ShioriTheme.cardShadow(for: colorScheme), radius: 12, y: 5)
    }
}

private struct HeroResumeButtonStyle: ViewModifier {
    let isProminent: Bool
    let scheme: ColorScheme
    let contrast: ColorSchemeContrast

    func body(content: Content) -> some View {
        if isProminent {
            content
                .buttonStyle(.glassProminent)
                .tint(ShioriTheme.prominentCrimson(for: scheme, contrast: contrast))
        } else {
            content
                .buttonStyle(.glass)
        }
    }
}
