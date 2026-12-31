import Combine
import Foundation
import Observation
import SwiftUI

@MainActor
@Observable
final class CommunityMacShelfState {
    struct Selection {
        let entry: CommunityLibraryEntry
        let showsLatestUpdates: Bool
    }

    enum CategorySheet: Identifiable {
        enum ID: Hashable {
            case manage
            case assign(CommunityLibraryEntry.ID)
        }

        case manage
        case assign(CommunityLibraryEntry)

        var id: ID {
            switch self {
            case .manage: .manage
            case .assign(let entry): .assign(entry.id)
            }
        }
    }

    var sortOrder: CommunityLibraryQuery.Order
    var librarySearchText = ""
    var historySearchText = ""
    var sourceFilter: String?
    var chapterFilter: CommunityLibraryQuery.ChapterFilter = .all
    var categoryFilter: UUID?
    var unreadCounts: [CommunityLibraryEntry.ID: Int] = [:]
    var selection: Selection?
    var bangumiEntry: CommunityLibraryEntry?
    var aniListEntry: CommunityLibraryEntry?
    var malEntry: CommunityLibraryEntry?
    var shikimoriEntry: CommunityLibraryEntry?
    var migrationScope: CommunityMigrationScope?
    var categorySheet: CategorySheet?
    var latestDownloadScope: CommunityLatestDownloadSelectionView.Scope?
    var latestDownloadNotice: String?
    var coverExportRequest: CommunityCoverExportRequest?
    var errorMessage: String?

    @ObservationIgnored let hoverCoordinator = ShioriMacShelfHoverCoordinator()

    init(sortOrder: CommunityLibraryQuery.Order) {
        self.sortOrder = sortOrder
    }

    func clearScopeFilters() {
        librarySearchText = ""
        sourceFilter = nil
        categoryFilter = nil
    }

    func clearFilters() {
        clearScopeFilters()
        chapterFilter = .all
    }
}

struct CommunityLibraryView: View {

    enum ShelfScope {
        case community, local
    }

    private struct UnreadRequest: Equatable {
        let shelfRevision: Int
        let catalogueRevision: Int
        let progressRevision: Int
        let showingLibrary: Bool
    }

    @EnvironmentObject private var library: CommunityLibrary
    @EnvironmentObject private var updates: CommunityLibraryUpdates
    @EnvironmentObject private var downloads: CommunityDownloads
    @EnvironmentObject private var history: CommunityReadingHistory
    @EnvironmentObject private var coverOverrides: CommunityCoverOverrides
    @Environment(CommunityReaderPresentation.self) private var reader
    @Binding var scope: ShelfScope
    let showingHistory: Bool

    @AppStorage("library.community.sortOrder") private var sortOrder = CommunityLibraryQuery.Order.libraryOrder
    @State private var shelfState: CommunityMacShelfState
    @State private var toolbarSearchText = ""
    @State private var unreadProgressRevision = 0

    private let coverColumns = ShioriMacShelfGrid.columns

    init(scope: Binding<ShelfScope>, showingHistory: Bool) {
        _scope = scope
        self.showingHistory = showingHistory
        let storedOrder = UserDefaults.standard.string(forKey: "library.community.sortOrder")
            .flatMap(CommunityLibraryQuery.Order.init(rawValue:)) ?? .libraryOrder
        _shelfState = State(initialValue: CommunityMacShelfState(sortOrder: storedOrder))
    }

    var body: some View {
        @Bindable var state = shelfState
        let ids = library.shelfIndex.ids
        let unread = CommunityLibraryUnreadSummary(ids.lazy.map { state.unreadCounts[$0] })
        let showingCommunityGrid = !showingHistory && scope == .community && state.selection == nil
        let usesCommunityToolbarSearch = showingHistory || showingCommunityGrid
        let activePane: ShioriMacRetainedPane = if showingHistory {
            .secondary
        } else if showingCommunityGrid {
            .primary
        } else {
            .none
        }
        let request = UnreadRequest(
            shelfRevision: library.shelfRevision,
            catalogueRevision: updates.catalogueRevision,
            progressRevision: unreadProgressRevision,
            showingLibrary: showingCommunityGrid
        )

        ZStack {
            ShioriMacRetainedPairHost(
                active: activePane,
                makePrimary: {
                    CommunityLibraryShelfPane(state: shelfState)
                        .environmentObject(library)
                        .environmentObject(updates)
                        .environmentObject(downloads)
                        .environmentObject(history)
                        .environmentObject(coverOverrides)
                },
                makeSecondary: {
                    CommunityHistoryView(searchState: shelfState)
                        .environmentObject(library)
                        .environmentObject(downloads)
                        .environmentObject(history)
                        .environmentObject(coverOverrides)
                        .environment(reader)
                }
            )
            .frame(maxWidth: .infinity, maxHeight: .infinity)
            .ignoresSafeArea(.container, edges: .top)

            if !showingHistory && scope == .local {
                LocalComicShelfView(columns: coverColumns)
            }

            if !showingHistory, let selection = state.selection {
                CommunityChaptersView(
                    saved: selection.entry,
                    backTitle: "返回书库",
                    showsLatestUpdates: selection.showsLatestUpdates
                ) {
                    state.selection = nil
                }
            }

            if usesCommunityToolbarSearch {
                Color.clear
                    .frame(width: 0, height: 0)
                    .searchable(
                        text: $toolbarSearchText,
                        placement: .toolbar,
                        prompt: showingHistory ? "搜索历史记录" : "搜索书库标题"
                    )
            }
        }
        .onChange(of: showingHistory) { _, active in
            shelfState.hoverCoordinator.clearAll()
            if active { shelfState.selection = nil }
            let targetText = active ? shelfState.historySearchText : shelfState.librarySearchText
            if toolbarSearchText != targetText {
                toolbarSearchText = targetText
            }
        }
        .onChange(of: toolbarSearchText) { _, newValue in
            if showingHistory {
                if shelfState.historySearchText != newValue {
                    shelfState.historySearchText = newValue
                }
            } else if shelfState.librarySearchText != newValue {
                shelfState.librarySearchText = newValue
            }
        }
        .onChange(of: shelfState.librarySearchText) { _, newValue in
            if !showingHistory, toolbarSearchText != newValue {
                toolbarSearchText = newValue
            }
        }
        .onChange(of: sortOrder) { _, newOrder in
            if shelfState.sortOrder != newOrder {
                shelfState.sortOrder = newOrder
            }
        }
        .onChange(of: shelfState.selection?.entry.id) { _, _ in
            shelfState.hoverCoordinator.clearAll()
        }
        .onChange(of: shelfState.chapterFilter) { _, next in
            if next == .unread {
                updates.scheduleMissingCataloguesBackfill(in: library)
            }
        }
        .navigationTitle(showingHistory ? "历史" : (state.selection?.entry.title ?? "书库"))
        .navigationSubtitle(showingHistory ? "" : navigationSubtitle(workCount: ids.count, unread: unread))
        .toolbar {
            ToolbarItem(placement: .principal) {
                CommunityShelfScopePicker(scope: $scope)
            }
            .hidden(showingHistory || state.selection != nil)

            ToolbarItemGroup(placement: .primaryAction) {
                CommunityCategoryOptionsMenu(state: shelfState)
                CommunityLibraryOptionsMenu(
                    state: shelfState,
                    sortOrder: $sortOrder,
                    hasMissingCatalogues: unread.unknownWorks > 0
                )
                CommunityCheckUpdatesToolbarButton()
            }
            .hidden(!showingCommunityGrid)
        }
        .modifier(CommunityCoverExport(request: $state.coverExportRequest))
        .onChange(of: updates.latestChapterCheckID) { _, _ in shelfState.latestDownloadNotice = nil }
        .onChange(of: library.categoryIndex.categories.map(\.id)) { _, categoryIDs in
            if let categoryFilter = shelfState.categoryFilter, !categoryIDs.contains(categoryFilter) {
                shelfState.categoryFilter = nil
            }
        }
        .onReceive(NotificationCenter.default.publisher(for: UserDefaults.didChangeNotification, object: UserDefaults.standard)
            .debounce(for: .milliseconds(180), scheduler: RunLoop.main)) { _ in
            if !showingHistory, scope == .community, shelfState.selection == nil {
                unreadProgressRevision &+= 1
            }
        }
        .onReceive(NotificationCenter.default.publisher(for: .shioriManageCategories)) { _ in
            if scope == .community {
                shelfState.selection = nil
                shelfState.categorySheet = .manage
            }
        }
        .task(id: request) {
            // Returning from details also refreshes counts if progress changed while the grid was hidden.
            guard request.showingLibrary, !Task.isCancelled else { return }
            let counts = updates.unreadCounts(for: library.shelfIndex.ids)
            if counts != shelfState.unreadCounts { shelfState.unreadCounts = counts }
        }
        .sheet(item: $state.bangumiEntry) { entry in
            BangumiView(entry: entry)
        }
        .sheet(item: $state.aniListEntry) { entry in
            AniListView(entry: entry)
        }
        .sheet(item: $state.malEntry) { entry in
            OAuthTrackerView(descriptor: .myAnimeList, tracker: MyAnimeListClient.shared, entry: entry)
        }
        .sheet(item: $state.shikimoriEntry) { entry in
            OAuthTrackerView(descriptor: .shikimori, tracker: ShikimoriClient.shared, entry: entry)
        }
        .sheet(item: $state.migrationScope) { scope in
            CommunityMigrationView(scope: scope)
        }
        .sheet(item: $state.latestDownloadScope) { scope in
            CommunityLatestDownloadSelectionView(scope: scope) { count in
                shelfState.latestDownloadNotice = "已将 \(count.formatted()) 话新章加入队列，可在「下载」查看。"
            }
        }
        .sheet(item: $state.categorySheet) { sheet in
            switch sheet {
            case .manage:
                CommunityLibraryCategoryManager()
            case .assign(let entry):
                CommunityLibraryCategoryAssignment(entry: entry, selected: library.categoryIndex.categoryIDs(for: entry.id))
            }
        }
    }

    private func navigationSubtitle(workCount: Int, unread: CommunityLibraryUnreadSummary) -> String {
        guard scope == .community, shelfState.selection == nil, workCount > 0 else { return "" }
        let works = "\(workCount.formatted()) 部作品"
        if unread.knownWorks == 0 {
            return works
        } else if unread.unknownWorks > 0 {
            return "\(works) · 已统计 \(unread.chapterCount.formatted()) 话未读"
        } else if unread.chapterCount > 0 {
            return "\(works) · 未读 \(unread.chapterCount.formatted()) 话"
        } else {
            return "\(works) · 全部已读"
        }
    }
}

private struct CommunityShelfScopePicker: View {
    @Binding var scope: CommunityLibraryView.ShelfScope

    var body: some View {
        Picker("书库范围", selection: $scope) {
            Text("图源").tag(CommunityLibraryView.ShelfScope.community)
            Text("本地").tag(CommunityLibraryView.ShelfScope.local)
        }
        .pickerStyle(.segmented)
        .labelsHidden()
        .frame(width: 148)
        .accessibilityLabel("书库范围")
    }
}

private struct CommunityCategoryOptionsMenu: View {
    let state: CommunityMacShelfState
    @EnvironmentObject private var library: CommunityLibrary

    private var activeCategory: CommunityLibraryCategories.Category? {
        library.categoryIndex.categories.first { $0.id == state.categoryFilter }
    }

    var body: some View {
        @Bindable var bindableState = state
        Menu {
            if !library.categoryIndex.categories.isEmpty {
                Picker("分类", selection: $bindableState.categoryFilter) {
                    Text("全部分类").tag(nil as UUID?)
                    ForEach(library.categoryIndex.categories) { category in
                        Text(category.name).tag(Optional(category.id))
                    }
                }
                Divider()
            }
            Button("管理分类…", systemImage: "tag") { state.categorySheet = .manage }
        } label: {
            Label(activeCategory?.name ?? "全部分类", systemImage: "tag")
        }
        .help(activeCategory.map { "当前分类：\($0.name)" } ?? "筛选或管理书库分类")
    }
}

private struct CommunityLibraryOptionsMenu: View {
    let state: CommunityMacShelfState
    @Binding var sortOrder: CommunityLibraryQuery.Order
    let hasMissingCatalogues: Bool
    @EnvironmentObject private var library: CommunityLibrary
    @EnvironmentObject private var updates: CommunityLibraryUpdates

    var body: some View {
        @Bindable var bindableState = state
        let index = library.shelfIndex
        let sources = index.sources
        Menu {
            Picker("排序", selection: $sortOrder) {
                ForEach(CommunityLibraryQuery.Order.allCases, id: \.self) { order in
                    Text(order.title).tag(order)
                }
            }
            Picker("图源", selection: $bindableState.sourceFilter) {
                Text("全部图源").tag(nil as String?)
                ForEach(sources) { source in
                    Text(source.title).tag(Optional(source.id))
                }
            }
            Divider()
            Picker("章节筛选", selection: $bindableState.chapterFilter) {
                ForEach(CommunityLibraryQuery.ChapterFilter.allCases, id: \.self) { filter in
                    Text(filter.title).tag(filter)
                }
            }
            CommunityMigrationMenu(
                entries: library.entries,
                precomputedSources: sources,
                precomputedCounts: index.sourceCounts,
                scope: $bindableState.migrationScope
            )
            if hasMissingCatalogues {
                Button("补齐章节目录", systemImage: "list.bullet") {
                    Task { await updates.fillMissingCatalogues(in: library) }
                }
                .disabled(!updates.canRefresh)
            }
        } label: {
            Label(
                "书库排序与筛选",
                systemImage: state.chapterFilter != .all
                    ? "line.3.horizontal.decrease.circle.fill"
                    : "line.3.horizontal.decrease.circle"
            )
        }
        .disabled(sources.isEmpty || library.loadError != nil)
        .help("排序、图源和章节筛选")
        .onChange(of: sources.map(\.id)) { _, sourceIDs in
            if let sourceFilter = state.sourceFilter, !sourceIDs.contains(sourceFilter) {
                state.sourceFilter = nil
            }
        }
    }
}

private struct CommunityCheckUpdatesToolbarButton: View {
    @EnvironmentObject private var library: CommunityLibrary
    @EnvironmentObject private var updates: CommunityLibraryUpdates

    var body: some View {
        Button {
            Task { await updates.refresh(library) }
        } label: {
            Label("检查新章", systemImage: "arrow.clockwise")
        }
        .disabled(!updates.canRefresh || library.entries.isEmpty)
        .help("检查书库中的新章节，并尝试补齐缺失封面")
    }
}

private struct CommunityLibraryShelfPane: View {
    private struct ContinueReadingItem: Identifiable {
        let entry: CommunityLibraryEntry
        let chapterTitle: String
        let lastReadAt: Date

        var id: CommunityLibraryEntry.ID { entry.id }
    }

    let state: CommunityMacShelfState

    @Environment(\.colorScheme) private var colorScheme
    @EnvironmentObject private var library: CommunityLibrary
    @EnvironmentObject private var updates: CommunityLibraryUpdates
    @EnvironmentObject private var downloads: CommunityDownloads
    @EnvironmentObject private var history: CommunityReadingHistory
    @EnvironmentObject private var coverOverrides: CommunityCoverOverrides

    private let coverColumns = ShioriMacShelfGrid.columns

    private var activeCategory: CommunityLibraryCategories.Category? {
        library.categoryIndex.categories.first { $0.id == state.categoryFilter }
    }

    private var continueReadingItems: [ContinueReadingItem] {
        let booksByID = library.shelfIndex.byID
        return history.latestWorks.compactMap { item in
            guard let entry = booksByID[item.manga.id] else { return nil }
            return ContinueReadingItem(entry: entry, chapterTitle: item.chapterTitle, lastReadAt: item.lastReadAt)
        }.prefix(3).map { $0 }
    }

    private var showsContinueReading: Bool {
        state.librarySearchText.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
            && state.sourceFilter == nil
            && activeCategory == nil
            && state.chapterFilter == .all
            && !continueReadingItems.isEmpty
    }

    private var visibleEntries: [CommunityLibraryEntry] {
        let query = CommunityLibraryQuery(
            text: state.librarySearchText,
            sourceID: state.sourceFilter,
            order: state.sortOrder,
            categoryID: activeCategory?.id,
            chapterFilter: state.chapterFilter
        )
        let updated: Set<CommunityLibraryEntry.ID> = state.chapterFilter == .latestUpdates
            ? Set(updates.latestChapterCheck?.newChaptersByWork.keys.map { $0 } ?? [])
            : []
        return library.shelfIndex.matches(
            query,
            dates: history.latestReadAtByWork,
            updated: updated,
            unread: state.unreadCounts
        )
    }

    var body: some View {
        let matches = visibleEntries
        let historyByWork = history.latestWorkByID
        let continueItems = showsContinueReading ? continueReadingItems : []
        Group {
            if let loadError = library.loadError {
                ContentUnavailableView(
                    "读取书库失败",
                    systemImage: "exclamationmark.triangle",
                    description: Text(loadError.localizedDescription)
                )
            } else if library.entries.isEmpty {
                ContentUnavailableView(
                    "书库还是空的",
                    systemImage: "books.vertical",
                    description: Text("在「浏览」中打开一本漫画，再点「加入书库」。")
                )
            } else {
                let withoutCatalogue = state.chapterFilter == .unread ? library.entries.filter {
                    !updates.hasCatalogue(for: $0.id) || updates.unavailableWorks.contains($0.id)
                }.count : 0

                let showsHero = !continueItems.isEmpty
                ScrollView {
                    VStack(alignment: .leading, spacing: 0) {
                        if showsHero {
                            continueReadingSection(continueItems)
                        }

                        VStack(alignment: .leading, spacing: 22) {
                            if let errorMessage = state.errorMessage {
                                Text(errorMessage).foregroundStyle(.red)
                            }

                            libraryFilterShelf

                            updateStatus

                            if state.chapterFilter == .unread { unreadFilterStatus(withoutCatalogue: withoutCatalogue) }
                            if state.chapterFilter == .latestUpdates { latestUpdateFilterStatus(for: matches) }

                            if matches.isEmpty && state.chapterFilter == .latestUpdates {
                                latestUpdateEmpty
                                    .padding(.top, 48)
                            } else if matches.isEmpty && state.chapterFilter == .unread {
                                ContentUnavailableView {
                                    Label(
                                        updates.isBackfillingCatalogues
                                            ? "正在补齐章节目录"
                                            : (withoutCatalogue > 0 ? "未读状态尚未查全" : "没有符合条件的未读作品"),
                                        systemImage: "book.closed"
                                    )
                                } description: {
                                    Text(
                                        updates.isBackfillingCatalogues
                                            ? "正在后台拉取缺失的章节目录，有未读章节的作品会自动显示在列表中。"
                                            : (withoutCatalogue > 0
                                               ? "已获取的目录中没有符合条件的作品。补齐章节目录后，可以判断其余作品是否有未读。"
                                               : "已获取的可读章节中，没有符合当前搜索和筛选条件的未读作品。")
                                    )
                                } actions: {
                                    if withoutCatalogue > 0, !updates.isBackfillingCatalogues {
                                        Button("补齐章节目录") {
                                            Task { await updates.fillMissingCatalogues(in: library) }
                                        }
                                        .disabled(!updates.canRefresh)
                                    }
                                    Button("清除搜索与筛选", action: state.clearFilters)
                                }
                                .frame(maxWidth: .infinity)
                                .padding(.top, 48)
                            } else if matches.isEmpty {
                                let isEmptyCategory = activeCategory != nil && state.librarySearchText.isEmpty && state.sourceFilter == nil
                                ContentUnavailableView {
                                    Label(
                                        isEmptyCategory ? "这个分类还没有作品" : "没有符合条件的作品",
                                        systemImage: isEmptyCategory ? "tag" : "magnifyingglass"
                                    )
                                } description: {
                                    Text(isEmptyCategory ? "在全部分类中右键点击作品，选择「归类…」。" : "试试其他标题，或清除图源和分类筛选。")
                                } actions: {
                                    Button(isEmptyCategory ? "显示全部分类" : "清除搜索与筛选", action: state.clearFilters)
                                }
                                .frame(maxWidth: .infinity)
                                .padding(.top, 48)
                            } else {
                                VStack(alignment: .leading, spacing: 16) {
                                    HStack(alignment: .center, spacing: 10) {
                                        Text(shelfHeadingTitle)
                                            .font(.title2.weight(.bold))
                                        Spacer()
                                        ShioriMacGlassTag(text: "共 \(matches.count.formatted()) 部", size: .regular)
                                    }

                                    LazyVGrid(columns: coverColumns, alignment: .leading, spacing: ShioriMacShelfGrid.rowSpacing) {
                                        ForEach(matches) { entry in
                                            coverTile(entry, lastChapterTitle: historyByWork[entry.id]?.chapterTitle)
                                        }
                                    }
                                }
                            }
                        }
                        .padding(.horizontal, 30)
                        .padding(.top, showsHero ? 14 : 16)
                        .padding(.bottom, 44)
                    }
                }
                .onScrollPhaseChange { _, newPhase in
                    if newPhase.isScrolling {
                        state.hoverCoordinator.clearAll()
                    }
                }
                .ignoresSafeArea(.container, edges: showsHero ? .top : [])
                .scrollEdgeEffectStyle(.soft, for: .top)
                .background(ShioriMacPalette.canvas(for: colorScheme))
            }
        }
    }

    private var shelfHeadingTitle: String {
        if let activeCategory { return activeCategory.name }
        switch state.chapterFilter {
        case .all: return "书架"
        case .unread: return "未读作品"
        case .latestUpdates: return "本次新章"
        }
    }

    private var libraryFilterShelf: some View {
        let categories = library.categoryIndex.categories
        return ScrollView(.horizontal, showsIndicators: false) {
            GlassEffectContainer(spacing: 8) {
                HStack(spacing: 8) {
                    filterPill("全部", systemImage: "books.vertical", selected: state.chapterFilter == .all && state.categoryFilter == nil) {
                        state.chapterFilter = .all
                        state.categoryFilter = nil
                    }
                    filterPill("有未读", systemImage: "book.closed", selected: state.chapterFilter == .unread) {
                        state.chapterFilter = state.chapterFilter == .unread ? .all : .unread
                    }
                    filterPill("本次新章", systemImage: "sparkle", selected: state.chapterFilter == .latestUpdates) {
                        state.chapterFilter = state.chapterFilter == .latestUpdates ? .all : .latestUpdates
                    }

                    if !categories.isEmpty {
                        Capsule()
                            .fill(Color.primary.opacity(0.14))
                            .frame(width: 1, height: 18)
                            .padding(.horizontal, 4)
                            .accessibilityHidden(true)

                        ForEach(categories) { category in
                            filterPill(category.name, systemImage: nil, selected: state.categoryFilter == category.id) {
                                state.categoryFilter = state.categoryFilter == category.id ? nil : category.id
                            }
                        }
                    }
                }
                .padding(.vertical, 2)
            }
        }
    }

    @ViewBuilder
    private func filterPill(_ title: String, systemImage: String?, selected: Bool, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            HStack(spacing: 5) {
                if let systemImage {
                    Image(systemName: systemImage)
                        .font(.system(size: 12, weight: selected ? .semibold : .medium))
                }
                Text(title)
            }
            .shioriMacGlassPill(selected ? .tinted : .regular)
        }
        .buttonStyle(.plain)
        .accessibilityAddTraits(selected ? .isSelected : [])
    }

    private func continueReadingSection(_ items: [ContinueReadingItem]) -> some View {
        let heroItems = items.map { item -> CinemaHeroEntry in
            let total = updates.readableChapterKeys(for: item.entry.id).count
            let unread = state.unreadCounts[item.entry.id]
            let unavailable = updates.unavailableWorks.contains(item.entry.id)
            return CinemaHeroEntry(
                entry: item.entry,
                chapterTitle: item.chapterTitle,
                lastReadAt: item.lastReadAt,
                totalChapters: unavailable ? 0 : total,
                unreadCount: unavailable ? nil : unread,
                unavailable: unavailable
            )
        }
        return CinemaHeroBanner(
            items: heroItems,
            hoverCoordinator: state.hoverCoordinator,
            onOpen: { entry in
                state.errorMessage = nil
                state.selection = .init(entry: entry, showsLatestUpdates: false)
            },
            onBangumi: { entry in
                state.bangumiEntry = entry
            },
            contextMenu: { entry in
                entryContextMenu(for: entry)
            }
        )
    }

    private func unreadFilterStatus(withoutCatalogue: Int) -> some View {
        VStack(alignment: .leading, spacing: 6) {
            HStack {
                Label("有未读章节", systemImage: "book.closed")
                    .font(.subheadline.weight(.medium))
                Spacer()
                Button("清除未读筛选") { state.chapterFilter = .all }
            }
            if let progress = updates.backfillProgress {
                HStack(spacing: 8) {
                    ProgressView()
                        .controlSize(.small)
                    Text("正在后台补齐章节目录（\(progress.completed) / \(progress.total)），完成后会自动纳入筛选…")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                    Spacer()
                }
            } else if withoutCatalogue > 0 {
                HStack {
                    Text("书库有 \(withoutCatalogue) 本作品的目录缺失或原版本不可用，未读状态未知。")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                    Spacer()
                    Button("补齐章节目录") {
                        Task { await updates.fillMissingCatalogues(in: library) }
                    }
                    .disabled(!updates.canRefresh)
                }
            }
        }
    }

    private func latestUpdateFilterStatus(for entries: [CommunityLibraryEntry]) -> some View {
        VStack(alignment: .leading, spacing: 6) {
            HStack(spacing: 8) {
                Label("本次有新章", systemImage: "sparkle")
                    .font(.subheadline.weight(.medium))
                Spacer()
                Button("批量下载新章…", systemImage: "arrow.down.circle") {
                    state.latestDownloadNotice = nil
                    state.latestDownloadScope = .init(checkID: updates.latestChapterCheckID, workIDs: entries.map(\.id))
                }
                .buttonStyle(.glass)
                .disabled(entries.isEmpty || !downloads.canSchedule)
                .help("为当前筛选中的作品选择要加入队列的未读新章")
                Button("清除新章筛选") { state.chapterFilter = .all }
            }
            if let latestDownloadNotice = state.latestDownloadNotice {
                Text(latestDownloadNotice).font(.caption).foregroundStyle(.secondary)
            }
        }
    }

    private var latestUpdateEmpty: some View {
        let report = updates.latestChapterCheck
        let hasFailures = !liveChapterCheckFailures.isEmpty
        let title: String
        let message: String
        if report == nil, updates.isRefreshing {
            title = "正在检查书库"
            message = "检查完成后会显示本次发现的新章。"
        } else if let report, report.newChaptersByWork.isEmpty {
            title = report.comparedExisting ? "已检查的作品暂无新章" : "已记录现有章节"
            if hasFailures {
                message = "还有作品未检查成功，可用「重试失败项」继续本次检查。"
            } else {
                message = report.comparedExisting
                    ? "仍可在书架查看未读作品，或等图源更新后再次检查。"
                    : "首次检查只记录基准，下一次检查才会发现新增章节。"
            }
        } else if report != nil {
            title = "当前筛选没有符合的更新"
            message = "可清除书库搜索、图源或分类筛选，查看本次发现的新章。"
        } else {
            title = hasFailures ? "本次检查未完成" : "暂没有新章检查结果"
            message = hasFailures
                ? "可用「重试失败项」继续本次检查。"
                : "点「检查新章」，查看这次从图源发现的更新。"
        }
        return ContentUnavailableView {
            Label(title, systemImage: "book.closed")
        } description: {
            Text(message)
        } actions: {
            if report == nil, !updates.isRefreshing, !hasFailures {
                Button("检查新章", action: checkNewChapters)
                    .disabled(!updates.canRefresh)
            }
            if report?.newChaptersByWork.isEmpty == false
                && (activeCategory != nil || state.sourceFilter != nil || !state.librarySearchText.isEmpty) {
                Button("清除其他筛选", action: state.clearScopeFilters)
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
    }

    private func checkNewChapters() {
        Task { await updates.refresh(library) }
    }

    private var liveChapterCheckFailures: [CommunityLibraryUpdates.ChapterCheck.Failure] {
        let live = Set(library.entries.map(\.id))
        return updates.chapterCheckFailures.filter { live.contains($0.id) }
    }

    @ViewBuilder
    private var updateStatus: some View {
        if let title = updates.activityTitle {
            ProgressView(title).controlSize(.small)
        } else {
            if state.chapterFilter != .unread, let progress = updates.backfillProgress {
                HStack(spacing: 8) {
                    ProgressView().controlSize(.small)
                    Text("正在后台补齐章节目录（\(progress.completed) / \(progress.total)）…")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }
            }
            if let summary = updates.summary {
                HStack(spacing: 10) {
                    Text(summary).foregroundStyle(.secondary)
                    if state.chapterFilter != .latestUpdates, updates.latestChapterCheck?.newChaptersByWork.isEmpty == false {
                        Button("只看本次更新") { state.chapterFilter = .latestUpdates }
                            .buttonStyle(.link)
                    }
                }
            }
            if let error = updates.storageError {
                Text(error).foregroundStyle(.red)
            }
            if let error = updates.coverSaveError {
                Text(error).foregroundStyle(.red)
            }
            let failedChecks = liveChapterCheckFailures
            if !failedChecks.isEmpty {
                HStack(alignment: .top, spacing: 10) {
                    failureDetails("\(failedChecks.count) 本作品检查新章失败", failures: failedChecks)
                        .frame(maxWidth: .infinity, alignment: .leading)
                    Button("重试失败项", systemImage: "arrow.clockwise") {
                        Task { await updates.retryFailedChapterChecks(in: library) }
                    }
                    .buttonStyle(.glass)
                    .disabled(!updates.canRefresh)
                    .help("只重查仍在书架中的失败作品，保留本次已找到的新章")
                }
            }
            if !updates.catalogueFailures.isEmpty {
                failureDetails("\(updates.catalogueFailures.count) 本作品未能补齐章节目录", failures: updates.catalogueFailures)
            }
        }
    }

    private func failureDetails(_ title: String, failures: [CommunityLibraryUpdates.ChapterCheck.Failure]) -> some View {
        DisclosureGroup(title) {
            ScrollView {
                VStack(alignment: .leading, spacing: 4) {
                    ForEach(failures) { failure in
                        Text(failure.message)
                    }
                }
                .frame(maxWidth: .infinity, alignment: .leading)
            }
            .frame(maxHeight: 100)
            .font(.caption)
            .foregroundStyle(.secondary)
        }
    }

    private func coverTile(_ entry: CommunityLibraryEntry, lastChapterTitle: String?) -> some View {
        let newCount = updates.newChapterCount(for: entry.id)
        let badgeCount = state.chapterFilter == .latestUpdates
            ? updates.latestChapterCheck?.newChaptersByWork[entry.id]?.count ?? 0
            : newCount
        let unreadCount = state.unreadCounts[entry.id]
        let totalChapters = updates.readableChapterKeys(for: entry.id).count
        let unavailable = updates.unavailableWorks.contains(entry.id)
        let progressFraction: Double? = if !unavailable, totalChapters > 0, let unreadCount {
            Double(max(0, min(totalChapters, totalChapters - unreadCount))) / Double(totalChapters)
        } else {
            nil
        }
        let unreadLabel = unavailable ? "原版本不可用" : unreadCount.map { "\($0.formatted()) 话未读" } ?? "未读章节待统计"
        return LibraryCoverTile(
            entry: entry,
            badgeCount: unavailable ? 0 : badgeCount,
            unreadCount: unavailable ? nil : unreadCount,
            progressFraction: progressFraction,
            unavailable: unavailable,
            lastChapterTitle: lastChapterTitle,
            unreadLabel: unreadLabel,
            hoverCoordinator: state.hoverCoordinator
        ) {
            state.errorMessage = nil
            state.selection = .init(entry: entry, showsLatestUpdates: false)
        }
        .contextMenu {
            entryContextMenu(for: entry)
        }
    }

    @ViewBuilder
    private func entryContextMenu(for entry: CommunityLibraryEntry) -> some View {
        let newCount = updates.newChapterCount(for: entry.id)
        let coverURL = coverOverrides.customURL(for: entry.id) ?? CommunityImageURL.coverAddress(entry.cover)
        Button("保存封面原图…", systemImage: "square.and.arrow.down") {
            if let coverURL { state.coverExportRequest = .init(title: entry.title, url: coverURL) }
        }
        .disabled(coverURL == nil || state.coverExportRequest != nil)
        Divider()
        Button("Bangumi 追踪…", systemImage: "bookmark.circle") { state.bangumiEntry = entry }
        Button("AniList 追踪…", systemImage: "chart.line.uptrend.xyaxis.circle") { state.aniListEntry = entry }
        Button("MyAnimeList 追踪…", systemImage: "list.star") { state.malEntry = entry }
        Button("Shikimori 追踪…", systemImage: "sparkles.rectangle.stack") { state.shikimoriEntry = entry }
        Button("更换书源…", systemImage: "arrow.triangle.2.circlepath") { state.migrationScope = .init(books: [entry]) }
        Button("归类…", systemImage: "tag") { state.categorySheet = .assign(entry) }
        if newCount > 0 {
            Button("清除累计新章提示", systemImage: "checkmark.circle") {
                updates.clearBadge(for: entry.id)
            }
        }
        Button(role: .destructive) {
            remove(entry)
        } label: {
            Label("移出书库", systemImage: "bookmark.slash")
        }
    }

    private func remove(_ entry: CommunityLibraryEntry) {
        state.errorMessage = nil
        do {
            try library.remove(entry.id)
            updates.setOriginalUnavailable(false, for: entry.id)
        } catch {
            state.errorMessage = "移出书库失败：\(error.localizedDescription)"
        }
    }
}

private struct CinemaHeroEntry: Identifiable {
    let entry: CommunityLibraryEntry
    let chapterTitle: String
    let lastReadAt: Date
    let totalChapters: Int
    let unreadCount: Int?
    let unavailable: Bool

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
        if unavailable { return "原版本不可用" }
        if totalChapters > 0, let unreadCount {
            if unreadCount == 0 { return "共 \(totalChapters.formatted()) 话 · 已全部读完" }
            let pct = Int((progressFraction * 100).rounded())
            return "已读 \(readChapters.formatted()) / \(totalChapters.formatted()) 话 · \(pct)%"
        }
        return lastReadAt.formatted(.relative(presentation: .named))
    }

    var statusPillText: String {
        if unavailable { return "原版本不可用" }
        if let unreadCount {
            return unreadCount > 0 ? "余 \(unreadCount.formatted()) 话" : "已全部读完"
        }
        return lastReadAt.formatted(.relative(presentation: .named))
    }
}

private struct CinemaHeroBanner<MenuContent: View>: View {
    let items: [CinemaHeroEntry]
    let hoverCoordinator: ShioriMacShelfHoverCoordinator
    let onOpen: (CommunityLibraryEntry) -> Void
    let onBangumi: (CommunityLibraryEntry) -> Void
    @ViewBuilder let contextMenu: (CommunityLibraryEntry) -> MenuContent

    @Environment(\.colorScheme) private var colorScheme
    @Environment(\.colorSchemeContrast) private var colorSchemeContrast
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var selectedIndex = 0
    @State private var isPosterHovered = false

    private var activeIndex: Int {
        min(max(selectedIndex, 0), max(0, items.count - 1))
    }

    private var current: CinemaHeroEntry {
        items[activeIndex]
    }

    var body: some View {
        let isDark = colorScheme == .dark
        let canvasColor = ShioriMacPalette.canvas(for: colorScheme)
        let coverShape = RoundedRectangle(cornerRadius: 14, style: .continuous)

        ZStack(alignment: .bottomLeading) {
            // Full-bleed atmospheric cover backdrop extending beneath macOS 26 Sidebar & Toolbar
            GeometryReader { proxy in
                let fillWidth = max(proxy.size.width, proxy.size.height * (2 / 3))
                let fillHeight = fillWidth * 1.5
                CommunityLibraryCover(entry: current.entry, cornerRadius: 0)
                    .id(current.id)
                    .frame(width: fillWidth, height: fillHeight)
                    .frame(width: proxy.size.width, height: proxy.size.height, alignment: .center)
                    .clipped()
                    .scaleEffect(1.12)
                    .blur(radius: 44, opaque: true)
                    .saturation(isDark ? 1.32 : 1.08)
                    .brightness(isDark ? -0.22 : 0.14)
                    .opacity(isDark ? 0.80 : 0.36)
                    .backgroundExtensionEffect()
            }
            .clipped()
            .allowsHitTesting(false)
            .accessibilityHidden(true)

            // Smooth Cinema Scrims fading seamlessly into pure OLED black / cool-white gallery canvas
            LinearGradient(
                colors: isDark
                    ? [Color.black.opacity(0.45), Color.clear]
                    : [canvasColor.opacity(0.55), Color.clear],
                startPoint: .top,
                endPoint: .center
            )
            .allowsHitTesting(false)

            LinearGradient(
                colors: isDark
                    ? [Color.black.opacity(0.84), Color.black.opacity(0.56), Color.black.opacity(0.18)]
                    : [canvasColor.opacity(0.92), canvasColor.opacity(0.72), canvasColor.opacity(0.28)],
                startPoint: .leading,
                endPoint: .trailing
            )
            .allowsHitTesting(false)

            LinearGradient(
                stops: [
                    .init(color: .clear, location: 0.25),
                    .init(color: canvasColor.opacity(0.82), location: 0.76),
                    .init(color: canvasColor, location: 1)
                ],
                startPoint: .top,
                endPoint: .bottom
            )
            .allowsHitTesting(false)

            // Foreground Cinema Editorial Stage
            HStack(alignment: .bottom, spacing: 32) {
                VStack(alignment: .leading, spacing: 12) {
                    GlassEffectContainer(spacing: 8) {
                        HStack(spacing: 8) {
                            ShioriMacGlassTag(text: "继续阅读", size: .regular)
                            ShioriMacGlassTag(text: current.entry.sourceName, size: .regular)
                            ShioriMacGlassTag(text: current.statusPillText, size: .regular)
                        }
                    }

                    Text(current.entry.title)
                        .font(.system(size: 34, weight: .bold))
                        .foregroundStyle(.primary)
                        .lineLimit(2)
                        .multilineTextAlignment(.leading)

                    Text(current.chapterTitle)
                        .font(.system(size: 14, weight: .medium))
                        .foregroundStyle(.secondary)
                        .lineLimit(1)

                    if current.totalChapters > 0, current.unreadCount != nil {
                        HStack(spacing: 12) {
                            GeometryReader { proxy in
                                ZStack(alignment: .leading) {
                                    Capsule()
                                        .fill(Color.primary.opacity(isDark ? 0.22 : 0.12))
                                    Capsule()
                                        .fill(Color.primary.opacity(0.92))
                                        .frame(width: max(8, proxy.size.width * current.progressFraction))
                                }
                            }
                            .frame(maxWidth: 340, minHeight: 3, maxHeight: 3)

                            Text(current.progressSummary)
                                .font(.system(size: 13, weight: .regular).monospacedDigit())
                                .foregroundStyle(.secondary)
                                .lineLimit(1)
                        }
                        .padding(.top, 2)
                    } else {
                        Text(current.progressSummary)
                            .font(.system(size: 13, weight: .regular))
                            .foregroundStyle(.secondary)
                            .lineLimit(1)
                    }

                    GlassEffectContainer(spacing: 10) {
                        HStack(spacing: 10) {
                            Button {
                                onOpen(current.entry)
                            } label: {
                                HStack(spacing: 6) {
                                    Image(systemName: "play.fill")
                                        .font(.system(size: 11, weight: .bold))
                                    Text("继续阅读")
                                }
                                .shioriMacGlassPill(.prominent, horizontalPadding: 18)
                            }
                            .buttonStyle(.plain)

                            Button {
                                onOpen(current.entry)
                            } label: {
                                Text("作品详情")
                                    .shioriMacGlassPill(.regular)
                            }
                            .buttonStyle(.plain)

                            Button {
                                onBangumi(current.entry)
                            } label: {
                                Text("Bangumi 追踪")
                                    .shioriMacGlassPill(.regular)
                            }
                            .buttonStyle(.plain)
                        }
                    }
                    .padding(.top, 6)
                }
                .frame(maxWidth: .infinity, alignment: .leading)

                // Right-side Sharp Printed Cover Anchor + Recent Queue Switcher
                HStack(alignment: .bottom, spacing: 14) {
                    if items.count > 1 {
                        VStack(spacing: 8) {
                            ForEach(Array(items.enumerated()), id: \.element.id) { index, item in
                                let isSelected = index == activeIndex
                                Button {
                                    withAnimation(reduceMotion ? nil : .easeOut(duration: 0.2)) {
                                        selectedIndex = index
                                    }
                                } label: {
                                    CommunityLibraryCover(entry: item.entry, cornerRadius: 6)
                                        .frame(width: 44, height: 66)
                                        .clipShape(RoundedRectangle(cornerRadius: 6, style: .continuous))
                                        .overlay {
                                            RoundedRectangle(cornerRadius: 6, style: .continuous)
                                                .strokeBorder(
                                                    isSelected
                                                        ? Color.primary.opacity(0.92)
                                                        : ShioriMacPalette.cardBorder(for: colorScheme, contrast: colorSchemeContrast),
                                                    lineWidth: isSelected ? 1.5 : 0.5
                                                )
                                        }
                                        .opacity(isSelected ? 1 : 0.58)
                                }
                                .buttonStyle(.plain)
                                .help("切换预览《\(item.entry.title)》")
                            }
                        }
                    }

                    Button {
                        onOpen(current.entry)
                    } label: {
                        CommunityLibraryCover(entry: current.entry, cornerRadius: 14)
                            .id(current.id)
                            .frame(width: 176, height: 264)
                            .overlay { ShioriBookSpineCrease() }
                            .clipShape(coverShape)
                            .overlay {
                                coverShape.strokeBorder(
                                    isPosterHovered
                                        ? ShioriMacPalette.hoverBorder(for: colorScheme, contrast: colorSchemeContrast)
                                        : ShioriMacPalette.cardBorder(for: colorScheme, contrast: colorSchemeContrast),
                                    lineWidth: isPosterHovered ? 1 : 0.5
                                )
                            }
                            .shadow(
                                color: .black.opacity(isDark ? 0.68 : 0.22),
                                radius: isPosterHovered ? 28 : 20,
                                y: isPosterHovered ? 14 : 10
                            )
                            .offset(y: isPosterHovered && !reduceMotion ? -4 : 0)
                            .animation(reduceMotion ? nil : .easeOut(duration: 0.18), value: isPosterHovered)
                    }
                    .buttonStyle(.plain)
                    .onHover { hovered in
                        isPosterHovered = hovered
                        hoverCoordinator.setHovered(hovered) { isPosterHovered = false }
                    }
                    .onDisappear { isPosterHovered = false }
                    .contextMenu { contextMenu(current.entry) }
                    .help(isPosterHovered ? "继续阅读《\(current.entry.title)》· \(current.chapterTitle)" : "")
                }
            }
            .padding(.horizontal, 30)
            .padding(.top, 78)
            .padding(.bottom, 26)
        }
        .frame(maxWidth: .infinity, minHeight: 386, alignment: .bottomLeading)
        .onChange(of: items.map(\.id)) { _, _ in
            if selectedIndex >= items.count { selectedIndex = 0 }
        }
    }
}

private struct LibraryCoverTile: View {
    let entry: CommunityLibraryEntry
    let badgeCount: Int
    let unreadCount: Int?
    let progressFraction: Double?
    let unavailable: Bool
    let lastChapterTitle: String?
    let unreadLabel: String
    let hoverCoordinator: ShioriMacShelfHoverCoordinator
    let action: () -> Void

    @State private var isHovered = false

    private var subtitleSummary: String {
        if unavailable { return "\(entry.sourceName) · 不可用" }
        if let lastChapterTitle, !lastChapterTitle.isEmpty {
            return "\(lastChapterTitle) · \(entry.sourceName)"
        }
        return entry.sourceName
    }

    private var helpText: String {
        lastChapterTitle.map { "\(entry.title) · \(unreadLabel) · 上次读到 \($0)" } ?? "\(entry.title) · \(unreadLabel)"
    }

    var body: some View {
        Button(action: action) {
            ShioriMacHardcoverTile(
                title: entry.title,
                subtitleText: subtitleSummary,
                progressFraction: progressFraction,
                isHovered: isHovered
            ) {
                CommunityLibraryCover(entry: entry, cornerRadius: 0)
            } topTrailingBadges: {
                if badgeCount > 0 || (unreadCount ?? 0) > 0 {
                    HStack(spacing: 5) {
                        if badgeCount > 0 {
                            ShioriMacCornerBadge(text: "+\(badgeCount.formatted()) 新", style: .crimson)
                        }
                        if let unreadCount, unreadCount > 0 {
                            ShioriMacCornerBadge(text: unreadCount.formatted(), style: .darkGlass)
                                .accessibilityHidden(true)
                        }
                    }
                }
            }
        }
        .buttonStyle(.plain)
        .onHover { hovered in
            isHovered = hovered
            hoverCoordinator.setHovered(hovered) { isHovered = false }
        }
        .onDisappear { isHovered = false }
        .help(isHovered ? helpText : "")
        .accessibilityValue(unreadLabel)
    }
}
