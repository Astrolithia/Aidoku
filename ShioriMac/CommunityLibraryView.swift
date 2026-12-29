import Combine
import Foundation
import SwiftUI

struct CommunityLibraryView: View {

    enum ShelfScope {
        case community, local
    }

    private struct Selection {
        let entry: CommunityLibraryEntry
        let showsLatestUpdates: Bool
    }

    private enum CategorySheet: Identifiable {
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

    private struct UnreadRequest: Equatable {
        let ids: [CommunityLibraryEntry.ID]
        let catalogueRevision: Int
        let progressRevision: Int
        let showingLibrary: Bool
    }

    @Environment(\.colorScheme) private var colorScheme
    @EnvironmentObject private var library: CommunityLibrary
    @EnvironmentObject private var updates: CommunityLibraryUpdates
    @EnvironmentObject private var downloads: CommunityDownloads
    @EnvironmentObject private var history: CommunityReadingHistory
    @EnvironmentObject private var coverOverrides: CommunityCoverOverrides
    @Binding var scope: ShelfScope
    @AppStorage("library.community.sortOrder") private var sortOrder = CommunityLibraryQuery.Order.libraryOrder
    @State private var searchText = ""
    @State private var bangumiEntry: CommunityLibraryEntry?
    @State private var migrationScope: CommunityMigrationScope?
    @State private var sourceFilter: String?
    @State private var chapterFilter: CommunityLibraryQuery.ChapterFilter = .all
    @State private var unreadProgressRevision = 0
    @State private var unreadCounts: [CommunityLibraryEntry.ID: Int] = [:]
    @State private var categoryFilter: UUID?
    @State private var categorySheet: CategorySheet?
    @State private var latestDownloadScope: CommunityLatestDownloadSelectionView.Scope?
    @State private var latestDownloadNotice: String?
    @State private var coverExportRequest: CommunityCoverExportRequest?
    @State private var selection: Selection?
    @State private var errorMessage: String?

    private struct ContinueReadingItem: Identifiable {
        let entry: CommunityLibraryEntry
        let chapterTitle: String
        let lastReadAt: Date

        var id: CommunityLibraryEntry.ID { entry.id }
    }

    private let coverColumns = ShioriMacShelfGrid.columns

    init(scope: Binding<ShelfScope>) {
        _scope = scope
    }

    var body: some View {
        let sources = CommunityLibraryQuery.sourceOptions(from: library.entries.map { ($0.sourceID, $0.sourceName) })
        let ids = library.entries.map(\.id)
        let unread = CommunityLibraryUnreadSummary(ids.lazy.map { unreadCounts[$0] })
        let request = UnreadRequest(ids: ids, catalogueRevision: updates.catalogueRevision,
                                    progressRevision: unreadProgressRevision, showingLibrary: scope == .community && selection == nil)
        Group {
            if scope == .local {
                LocalComicShelfView(columns: coverColumns)
            } else {
                communityContent
            }
        }
        .navigationTitle(selection?.entry.title ?? "书库")
        .navigationSubtitle(navigationSubtitle(workCount: ids.count, unread: unread))
        .toolbar {
            if selection == nil {
                ToolbarItem(placement: .principal) {
                    Picker("书库范围", selection: $scope) {
                        Text("图源").tag(ShelfScope.community)
                        Text("本地").tag(ShelfScope.local)
                    }
                    .pickerStyle(.segmented)
                    .labelsHidden()
                    .frame(width: 148)
                    .accessibilityLabel("书库范围")
                }
            }
            if scope == .community && selection == nil {
                ToolbarItem(placement: .primaryAction) {
                    categoryOptions
                }
                ToolbarItem(placement: .primaryAction) {
                    libraryOptions(sources, hasMissingCatalogues: unread.unknownWorks > 0)
                }
                ToolbarItem(placement: .primaryAction) {
                    Button(action: checkNewChapters) {
                        Label("检查新章", systemImage: "arrow.clockwise")
                    }
                    .disabled(!updates.canRefresh || library.entries.isEmpty)
                    .help("检查书库中的新章节，并尝试补齐缺失封面")
                }
            }
        }
        .modifier(CommunityCoverExport(request: $coverExportRequest))
        .onChange(of: updates.latestChapterCheckID) { _, _ in latestDownloadNotice = nil }
        .onChange(of: sources.map(\.id)) { _, sourceIDs in
            if let sourceFilter, !sourceIDs.contains(sourceFilter) { self.sourceFilter = nil }
        }
        .onChange(of: library.categoryIndex.categories.map(\.id)) { _, categoryIDs in
            if let categoryFilter, !categoryIDs.contains(categoryFilter) { self.categoryFilter = nil }
        }
        .onReceive(NotificationCenter.default.publisher(for: UserDefaults.didChangeNotification, object: UserDefaults.standard)
            .debounce(for: .milliseconds(180), scheduler: RunLoop.main)) { _ in
            if scope == .community, selection == nil { unreadProgressRevision &+= 1 }
        }
        .onReceive(NotificationCenter.default.publisher(for: .shioriManageCategories)) { _ in
            if scope == .community {
                selection = nil
                categorySheet = .manage
            }
        }
        .task(id: request) {
            // Returning from details also refreshes counts if progress changed while the grid was hidden.
            guard request.showingLibrary, !Task.isCancelled else { return }
            unreadCounts = updates.unreadCounts(for: request.ids)
        }
        .sheet(item: $bangumiEntry) { entry in
            BangumiView(entry: entry)
        }
        .sheet(item: $migrationScope) { scope in
            CommunityMigrationView(scope: scope)
        }
        .sheet(item: $latestDownloadScope) { scope in
            CommunityLatestDownloadSelectionView(scope: scope) { count in
                latestDownloadNotice = "已将 \(count.formatted()) 话新章加入队列，可在「下载」查看。"
            }
        }
        .sheet(item: $categorySheet) { sheet in
            switch sheet {
            case .manage:
                CommunityLibraryCategoryManager()
            case .assign(let entry):
                CommunityLibraryCategoryAssignment(entry: entry, selected: library.categoryIndex.categoryIDs(for: entry.id))
            }
        }
    }

    private func navigationSubtitle(workCount: Int, unread: CommunityLibraryUnreadSummary) -> String {
        guard scope == .community, selection == nil, workCount > 0 else { return "" }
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

    private var communityContent: some View {
        ZStack {
            // Keep the grid and its native scroll view mounted while details are open.
            libraryList
                .frame(maxWidth: .infinity, maxHeight: .infinity)
                .opacity(selection == nil ? 1 : 0)
                .allowsHitTesting(selection == nil)
                .accessibilityHidden(selection != nil)
                .disabled(selection != nil)

            if let selection {
                CommunityChaptersView(
                    saved: selection.entry,
                    backTitle: "返回书库",
                    showsLatestUpdates: selection.showsLatestUpdates
                ) {
                    self.selection = nil
                }
                .padding()
            } else {
                Color.clear
                    .frame(width: 0, height: 0)
                    .searchable(text: $searchText, placement: .toolbar, prompt: "搜索书库标题")
            }
        }
    }

    private var activeCategory: CommunityLibraryCategories.Category? {
        library.categoryIndex.categories.first { $0.id == categoryFilter }
    }

    private var categoryOptions: some View {
        Menu {
            if !library.categoryIndex.categories.isEmpty {
                Picker("分类", selection: $categoryFilter) {
                    Text("全部分类").tag(nil as UUID?)
                    ForEach(library.categoryIndex.categories) { category in
                        Text(category.name).tag(Optional(category.id))
                    }
                }
                Divider()
            }
            Button("管理分类…", systemImage: "tag") { categorySheet = .manage }
        } label: {
            Label(activeCategory?.name ?? "全部分类", systemImage: "tag")
        }
        .help(activeCategory.map { "当前分类：\($0.name)" } ?? "筛选或管理书库分类")
    }

    private var latestHistoryByWork: [CommunityLibraryEntry.ID: CommunityHistoryEntry] {
        Dictionary(history.latestWorks.map { ($0.manga.id, $0) }, uniquingKeysWith: { first, _ in first })
    }

    private var continueReadingItems: [ContinueReadingItem] {
        let booksByID = Dictionary(library.entries.map { ($0.id, $0) }, uniquingKeysWith: { first, _ in first })
        return history.latestWorks.compactMap { item in
            guard let entry = booksByID[item.manga.id] else { return nil }
            return ContinueReadingItem(entry: entry, chapterTitle: item.chapterTitle, lastReadAt: item.lastReadAt)
        }.prefix(3).map { $0 }
    }

    private var showsContinueReading: Bool {
        searchText.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
            && sourceFilter == nil
            && activeCategory == nil
            && chapterFilter == .all
            && !continueReadingItems.isEmpty
    }

    private func libraryOptions(_ sources: [CommunityLibraryQuery.SourceOption], hasMissingCatalogues: Bool) -> some View {
        Menu {
            Picker("排序", selection: $sortOrder) {
                ForEach(CommunityLibraryQuery.Order.allCases, id: \.self) { order in
                    Text(order.title).tag(order)
                }
            }
            Picker("图源", selection: $sourceFilter) {
                Text("全部图源").tag(nil as String?)
                ForEach(sources) { source in
                    Text(source.title).tag(Optional(source.id))
                }
            }
            Divider()
            Picker("章节筛选", selection: $chapterFilter) {
                ForEach(CommunityLibraryQuery.ChapterFilter.allCases, id: \.self) { filter in
                    Text(filter.title).tag(filter)
                }
            }
            CommunityMigrationMenu(entries: library.entries, scope: $migrationScope)
            if hasMissingCatalogues {
                Button("补齐章节目录", systemImage: "list.bullet") {
                    Task { await updates.fillMissingCatalogues(in: library) }
                }
                .disabled(!updates.canRefresh)
            }
        } label: {
            Label("书库排序与筛选", systemImage: chapterFilter != .all ? "line.3.horizontal.decrease.circle.fill" : "line.3.horizontal.decrease.circle")
        }
        .disabled(sources.isEmpty || library.loadError != nil)
        .help("排序、图源和章节筛选")
    }

    private var visibleEntries: [CommunityLibraryEntry] {
        let entries = library.entries
        let lastRead = Dictionary(history.entries.map { ($0.manga.id, $0.lastReadAt) }, uniquingKeysWith: max)
        let membership = library.categoryIndex.membershipByWork
        let latest = updates.latestChapterCheck?.newChaptersByWork ?? [:]
        let items = entries.map { entry in
            CommunityLibraryQuery.Item(title: entry.title, sourceID: entry.sourceID, lastReadAt: lastRead[entry.id],
                                       categoryIDs: membership[entry.id] ?? [], updatedInLatestCheck: latest[entry.id] != nil)
        }
        let query = CommunityLibraryQuery(text: searchText, sourceID: sourceFilter, order: sortOrder,
                                          categoryID: activeCategory?.id, chapterFilter: chapterFilter)
        return query.matchingIndices(in: items) { index in
            guard let count = unreadCounts[entries[index].id] else { return .unknown }
            return count > 0 ? .hasUnread : .noUnread
        }.map { entries[$0] }
    }

    private var libraryList: some View {
        let matches = visibleEntries
        let historyByWork = latestHistoryByWork
        let continueItems = showsContinueReading ? continueReadingItems : []
        return Group {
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
                let withoutCatalogue = chapterFilter == .unread ? library.entries.filter {
                    !updates.hasCatalogue(for: $0.id) || updates.unavailableWorks.contains($0.id)
                }.count : 0

                ScrollView {
                    VStack(alignment: .leading, spacing: 26) {
                        if let errorMessage {
                            Text(errorMessage).foregroundStyle(.red)
                        }

                        libraryFilterShelf

                        updateStatus

                        if chapterFilter == .unread { unreadFilterStatus(withoutCatalogue: withoutCatalogue) }
                        if chapterFilter == .latestUpdates { latestUpdateFilterStatus(for: matches) }

                        if matches.isEmpty && chapterFilter == .latestUpdates {
                            latestUpdateEmpty
                                .padding(.top, 48)
                        } else if matches.isEmpty && chapterFilter == .unread {
                            ContentUnavailableView {
                                Label(withoutCatalogue > 0 ? "未读状态尚未查全" : "没有符合条件的未读作品", systemImage: "book.closed")
                            } description: {
                                Text(withoutCatalogue > 0
                                     ? "已获取的目录中没有符合条件的作品。补齐章节目录后，可以判断其余作品是否有未读。"
                                     : "已获取的可读章节中，没有符合当前搜索和筛选条件的未读作品。")
                            } actions: {
                                Button("清除搜索与筛选", action: clearFilters)
                            }
                            .frame(maxWidth: .infinity)
                            .padding(.top, 48)
                        } else if matches.isEmpty {
                            let isEmptyCategory = activeCategory != nil && searchText.isEmpty && sourceFilter == nil
                            ContentUnavailableView {
                                Label(isEmptyCategory ? "这个分类还没有作品" : "没有符合条件的作品",
                                      systemImage: isEmptyCategory ? "tag" : "magnifyingglass")
                            } description: {
                                Text(isEmptyCategory ? "在全部分类中右键点击作品，选择「归类…」。" : "试试其他标题，或清除图源和分类筛选。")
                            } actions: {
                                Button(isEmptyCategory ? "显示全部分类" : "清除搜索与筛选", action: clearFilters)
                            }
                            .frame(maxWidth: .infinity)
                            .padding(.top, 48)
                        } else {
                            if !continueItems.isEmpty {
                                continueReadingSection(continueItems)
                            }

                            VStack(alignment: .leading, spacing: 16) {
                                HStack(alignment: .firstTextBaseline, spacing: 10) {
                                    Text(shelfHeadingTitle)
                                        .font(.title2.weight(.bold))
                                    Text("\(matches.count.formatted()) 部")
                                        .font(.callout.monospacedDigit())
                                        .foregroundStyle(.secondary)
                                    Spacer()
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
                    .padding(.top, 16)
                    .padding(.bottom, 40)
                }
                .scrollEdgeEffectStyle(.soft, for: .top)
                .background(ShioriMacPalette.canvas(for: colorScheme))
            }
        }
    }

    private var shelfHeadingTitle: String {
        if let activeCategory { return activeCategory.name }
        switch chapterFilter {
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
                    filterPill("全部", systemImage: "books.vertical", selected: chapterFilter == .all && categoryFilter == nil) {
                        chapterFilter = .all
                        categoryFilter = nil
                    }
                    filterPill("有未读", systemImage: "book.closed", selected: chapterFilter == .unread) {
                        chapterFilter = chapterFilter == .unread ? .all : .unread
                    }
                    filterPill("本次新章", systemImage: "sparkle", selected: chapterFilter == .latestUpdates) {
                        chapterFilter = chapterFilter == .latestUpdates ? .all : .latestUpdates
                    }

                    if !categories.isEmpty {
                        Capsule()
                            .fill(Color.primary.opacity(0.14))
                            .frame(width: 1, height: 18)
                            .padding(.horizontal, 4)
                            .accessibilityHidden(true)

                        ForEach(categories) { category in
                            filterPill(category.name, systemImage: nil, selected: categoryFilter == category.id) {
                                categoryFilter = categoryFilter == category.id ? nil : category.id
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
        let lead = items[0]
        let queue = Array(items.dropFirst())
        return VStack(alignment: .leading, spacing: 14) {
            HStack(alignment: .firstTextBaseline) {
                Text("正在阅读")
                    .font(.title2.weight(.bold))
                Spacer()
                Text("书签续读")
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }

            if queue.isEmpty {
                featuredBookmarkCard(for: lead)
            } else {
                ViewThatFits(in: .horizontal) {
                    HStack(alignment: .top, spacing: 18) {
                        featuredBookmarkCard(for: lead)
                            .frame(minWidth: 460, maxWidth: .infinity)
                        VStack(spacing: 12) {
                            ForEach(queue) { item in
                                recentQueueCard(for: item)
                            }
                        }
                        .frame(width: 316)
                    }

                    VStack(spacing: 14) {
                        featuredBookmarkCard(for: lead)
                        ForEach(queue) { item in
                            recentQueueCard(for: item)
                        }
                    }
                }
            }
        }
    }

    private func featuredBookmarkCard(for item: ContinueReadingItem) -> some View {
        let total = updates.readableChapterKeys(for: item.entry.id).count
        let unread = unreadCounts[item.entry.id]
        let unavailable = updates.unavailableWorks.contains(item.entry.id)
        return FeaturedBookmarkCard(
            entry: item.entry,
            chapterTitle: item.chapterTitle,
            lastReadAt: item.lastReadAt,
            totalChapters: unavailable ? 0 : total,
            unreadCount: unavailable ? nil : unread,
            unavailable: unavailable
        ) {
            errorMessage = nil
            selection = Selection(entry: item.entry, showsLatestUpdates: false)
        }
        .contextMenu { entryContextMenu(for: item.entry) }
    }

    private func recentQueueCard(for item: ContinueReadingItem) -> some View {
        let total = updates.readableChapterKeys(for: item.entry.id).count
        let unread = unreadCounts[item.entry.id]
        let unavailable = updates.unavailableWorks.contains(item.entry.id)
        return RecentQueueCard(
            entry: item.entry,
            chapterTitle: item.chapterTitle,
            lastReadAt: item.lastReadAt,
            totalChapters: unavailable ? 0 : total,
            unreadCount: unavailable ? nil : unread,
            unavailable: unavailable
        ) {
            errorMessage = nil
            selection = Selection(entry: item.entry, showsLatestUpdates: false)
        }
        .contextMenu { entryContextMenu(for: item.entry) }
    }

    private func unreadFilterStatus(withoutCatalogue: Int) -> some View {
        VStack(alignment: .leading, spacing: 6) {
            HStack {
                Label("有未读章节", systemImage: "book.closed")
                    .font(.subheadline.weight(.medium))
                Spacer()
                Button("清除未读筛选") { chapterFilter = .all }
            }
            if withoutCatalogue > 0 {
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
                    latestDownloadNotice = nil
                    latestDownloadScope = .init(checkID: updates.latestChapterCheckID, workIDs: entries.map(\.id))
                }
                .buttonStyle(.glass)
                .disabled(entries.isEmpty || !downloads.canSchedule)
                .help("为当前筛选中的作品选择要加入队列的未读新章")
                Button("清除新章筛选") { chapterFilter = .all }
            }
            if let latestDownloadNotice {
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
            if report?.newChaptersByWork.isEmpty == false && (activeCategory != nil || sourceFilter != nil || !searchText.isEmpty) {
                Button("清除其他筛选", action: clearScopeFilters)
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
    }

    private func checkNewChapters() {
        Task { await updates.refresh(library) }
    }

    private func clearScopeFilters() {
        searchText = ""
        sourceFilter = nil
        categoryFilter = nil
    }

    private func clearFilters() {
        clearScopeFilters()
        chapterFilter = .all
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
            if let summary = updates.summary {
                HStack(spacing: 10) {
                    Text(summary).foregroundStyle(.secondary)
                    if chapterFilter != .latestUpdates, updates.latestChapterCheck?.newChaptersByWork.isEmpty == false {
                        Button("只看本次更新") { chapterFilter = .latestUpdates }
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
        let badgeCount = chapterFilter == .latestUpdates ? updates.latestChapterCheck?.newChaptersByWork[entry.id]?.count ?? 0 : newCount
        let unreadCount = unreadCounts[entry.id]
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
            unreadLabel: unreadLabel
        ) {
            errorMessage = nil
            selection = Selection(entry: entry, showsLatestUpdates: false)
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
            if let coverURL { coverExportRequest = .init(title: entry.title, url: coverURL) }
        }
        .disabled(coverURL == nil || coverExportRequest != nil)
        Divider()
        Button("Bangumi 追踪…", systemImage: "bookmark.circle") { bangumiEntry = entry }
        Button("更换书源…", systemImage: "arrow.triangle.2.circlepath") { migrationScope = .init(books: [entry]) }
        Button("归类…", systemImage: "tag") { categorySheet = .assign(entry) }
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
        errorMessage = nil
        do {
            try library.remove(entry.id)
            updates.setOriginalUnavailable(false, for: entry.id)
        } catch {
            errorMessage = "移出书库失败：\(error.localizedDescription)"
        }
    }
}

private struct FeaturedBookmarkCard: View {
    let entry: CommunityLibraryEntry
    let chapterTitle: String
    let lastReadAt: Date
    let totalChapters: Int
    let unreadCount: Int?
    let unavailable: Bool
    let action: () -> Void

    @Environment(\.colorScheme) private var colorScheme
    @Environment(\.colorSchemeContrast) private var colorSchemeContrast
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var isHovered = false

    private var readChapters: Int {
        guard totalChapters > 0, let unreadCount else { return 0 }
        return max(0, min(totalChapters, totalChapters - unreadCount))
    }

    private var progressFraction: Double {
        guard totalChapters > 0 else { return 0 }
        return Double(readChapters) / Double(totalChapters)
    }

    private var progressSummary: String {
        if unavailable { return "原版本不可用" }
        if totalChapters > 0, let unreadCount {
            if unreadCount == 0 { return "共 \(totalChapters.formatted()) 话 · 已全部读完" }
            return "已读 \(readChapters.formatted()) / \(totalChapters.formatted()) 话 · 余 \(unreadCount.formatted()) 话"
        }
        return lastReadAt.formatted(.relative(presentation: .named))
    }

    var body: some View {
        let tone = ShioriMacPalette.SourceTone.forSource(id: entry.sourceID, name: entry.sourceName)
        let crimson = ShioriMacPalette.crimson(for: colorScheme, contrast: colorSchemeContrast)
        let surface = ShioriMacPalette.cardSurface(for: colorScheme)
        let shape = RoundedRectangle(cornerRadius: 20, style: .continuous)
        let coverShape = RoundedRectangle(cornerRadius: 11, style: .continuous)

        Button(action: action) {
            HStack(spacing: 22) {
                CommunityLibraryCover(entry: entry, cornerRadius: 11)
                    .frame(width: 128, height: 192)
                    .overlay { ShioriBookSpineCrease() }
                    .clipShape(coverShape)
                    .overlay {
                        coverShape.strokeBorder(.white.opacity(colorScheme == .dark ? 0.16 : 0.55), lineWidth: 0.75)
                    }
                    .shadow(color: .black.opacity(colorScheme == .dark ? 0.52 : 0.22), radius: 14, y: 7)
                    .accessibilityHidden(true)

                VStack(alignment: .leading, spacing: 8) {
                    HStack(spacing: 8) {
                        ShioriMacGlassTag(text: entry.sourceName, tone: tone, size: .compact)
                        Text(lastReadAt.formatted(.relative(presentation: .named)))
                            .font(.caption)
                            .foregroundStyle(.secondary)
                            .lineLimit(1)
                    }

                    Text(entry.title)
                        .font(.title2.weight(.bold))
                        .foregroundStyle(.primary)
                        .lineLimit(2)
                        .multilineTextAlignment(.leading)
                        .padding(.top, 2)

                    Text(chapterTitle)
                        .font(.callout)
                        .foregroundStyle(.secondary)
                        .lineLimit(1)

                    Spacer(minLength: 10)

                    if totalChapters > 0, unreadCount != nil {
                        VStack(alignment: .leading, spacing: 6) {
                            GeometryReader { proxy in
                                ZStack(alignment: .leading) {
                                    Capsule()
                                        .fill(Color.primary.opacity(colorScheme == .dark ? 0.14 : 0.08))
                                    Capsule()
                                        .fill(crimson)
                                        .frame(width: max(8, proxy.size.width * progressFraction))
                                }
                            }
                            .frame(height: 5)

                            Text(progressSummary)
                                .font(.caption.monospacedDigit())
                                .foregroundStyle(.secondary)
                                .lineLimit(1)
                        }
                    } else {
                        Text(progressSummary)
                            .font(.caption)
                            .foregroundStyle(.secondary)
                            .lineLimit(1)
                    }

                    HStack(spacing: 10) {
                        HStack(spacing: 6) {
                            Image(systemName: "play.fill")
                                .font(.system(size: 10, weight: .bold))
                            Text("继续阅读")
                        }
                        .shioriMacGlassPill(.prominent, horizontalPadding: 18)

                        Spacer(minLength: 0)
                    }
                    .padding(.top, 4)
                }
                .frame(maxWidth: .infinity, minHeight: 192, alignment: .leading)
            }
            .padding(.horizontal, 20)
            .padding(.vertical, 18)
            .background {
                shape.fill(
                    LinearGradient(
                        colors: [tone.glow(for: colorScheme), surface, surface],
                        startPoint: .topLeading,
                        endPoint: .bottomTrailing
                    )
                )
                .background(surface, in: shape)
            }
            .overlay(alignment: .topTrailing) {
                ShioriBookmarkRibbon()
                    .padding(.trailing, 24)
            }
            .overlay {
                shape.strokeBorder(
                    isHovered
                        ? crimson.opacity(colorSchemeContrast == .increased ? 0.65 : 0.38)
                        : ShioriMacPalette.cardBorder(for: colorScheme, contrast: colorSchemeContrast),
                    lineWidth: colorSchemeContrast == .increased ? 1.25 : 0.75
                )
            }
            .shadow(
                color: .black.opacity(isHovered ? (colorScheme == .dark ? 0.50 : 0.14) : (colorScheme == .dark ? 0.30 : 0.07)),
                radius: isHovered ? 18 : 10,
                y: isHovered ? 9 : 4
            )
            .offset(y: isHovered && !reduceMotion ? -3 : 0)
            .animation(reduceMotion ? nil : .easeOut(duration: 0.18), value: isHovered)
            .contentShape(shape)
        }
        .buttonStyle(.plain)
        .onHover { isHovered = $0 }
        .help("继续阅读《\(entry.title)》· \(chapterTitle)")
    }
}

private struct RecentQueueCard: View {
    let entry: CommunityLibraryEntry
    let chapterTitle: String
    let lastReadAt: Date
    let totalChapters: Int
    let unreadCount: Int?
    let unavailable: Bool
    let action: () -> Void

    @Environment(\.colorScheme) private var colorScheme
    @Environment(\.colorSchemeContrast) private var colorSchemeContrast
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var isHovered = false

    private var readChapters: Int {
        guard totalChapters > 0, let unreadCount else { return 0 }
        return max(0, min(totalChapters, totalChapters - unreadCount))
    }

    private var progressFraction: Double {
        guard totalChapters > 0 else { return 0 }
        return Double(readChapters) / Double(totalChapters)
    }

    private var statusText: String {
        if unavailable { return "原版本不可用" }
        if let unreadCount {
            return unreadCount > 0 ? "余 \(unreadCount.formatted()) 话" : "已读完"
        }
        return lastReadAt.formatted(.relative(presentation: .named))
    }

    var body: some View {
        let crimson = ShioriMacPalette.crimson(for: colorScheme, contrast: colorSchemeContrast)
        let surface = ShioriMacPalette.cardSurface(for: colorScheme)
        let shape = RoundedRectangle(cornerRadius: 16, style: .continuous)
        let coverShape = RoundedRectangle(cornerRadius: 7, style: .continuous)

        Button(action: action) {
            HStack(spacing: 14) {
                CommunityLibraryCover(entry: entry, cornerRadius: 7)
                    .frame(width: 54, height: 81)
                    .overlay { ShioriBookSpineCrease() }
                    .clipShape(coverShape)
                    .shadow(color: .black.opacity(colorScheme == .dark ? 0.36 : 0.15), radius: 5, y: 2)
                    .accessibilityHidden(true)

                VStack(alignment: .leading, spacing: 5) {
                    Text(entry.title)
                        .font(.callout.weight(.semibold))
                        .foregroundStyle(.primary)
                        .lineLimit(1)

                    Text(chapterTitle)
                        .font(.caption)
                        .foregroundStyle(.secondary)
                        .lineLimit(1)

                    Spacer(minLength: 4)

                    if totalChapters > 0, unreadCount != nil {
                        GeometryReader { proxy in
                            ZStack(alignment: .leading) {
                                Capsule()
                                    .fill(Color.primary.opacity(colorScheme == .dark ? 0.14 : 0.08))
                                Capsule()
                                    .fill(crimson)
                                    .frame(width: max(5, proxy.size.width * progressFraction))
                            }
                        }
                        .frame(height: 3.5)
                    }

                    HStack(spacing: 6) {
                        Text(entry.sourceName)
                            .font(.caption2)
                            .foregroundStyle(.secondary)
                            .lineLimit(1)
                        Text("·")
                            .font(.caption2)
                            .foregroundStyle(.tertiary)
                        Text(statusText)
                            .font(.caption2.monospacedDigit())
                            .foregroundStyle(.secondary)
                            .lineLimit(1)
                    }
                }
                .frame(maxWidth: .infinity, minHeight: 81, alignment: .leading)

                Image(systemName: "chevron.right")
                    .font(.system(size: 11, weight: .semibold))
                    .foregroundStyle(isHovered ? crimson : .secondary)
                    .accessibilityHidden(true)
            }
            .padding(.horizontal, 14)
            .padding(.vertical, 13)
            .background(surface, in: shape)
            .overlay {
                shape.strokeBorder(
                    isHovered
                        ? crimson.opacity(colorSchemeContrast == .increased ? 0.65 : 0.34)
                        : ShioriMacPalette.cardBorder(for: colorScheme, contrast: colorSchemeContrast),
                    lineWidth: colorSchemeContrast == .increased ? 1.25 : 0.75
                )
            }
            .shadow(
                color: .black.opacity(isHovered ? (colorScheme == .dark ? 0.42 : 0.10) : (colorScheme == .dark ? 0.22 : 0.05)),
                radius: isHovered ? 12 : 6,
                y: isHovered ? 6 : 2
            )
            .offset(y: isHovered && !reduceMotion ? -2 : 0)
            .animation(reduceMotion ? nil : .easeOut(duration: 0.18), value: isHovered)
            .contentShape(shape)
        }
        .buttonStyle(.plain)
        .onHover { isHovered = $0 }
        .help("继续阅读《\(entry.title)》· \(chapterTitle)")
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
    let action: () -> Void

    @State private var isHovered = false

    var body: some View {
        let tone = ShioriMacPalette.SourceTone.forSource(id: entry.sourceID, name: entry.sourceName)
        Button(action: action) {
            ShioriMacHardcoverTile(
                title: entry.title,
                tagText: unavailable ? "\(entry.sourceName) · 不可用" : entry.sourceName,
                tagTone: unavailable ? nil : tone,
                tagHelp: unavailable ? "原作品已不可用，可打开详情查找当前版本。" : entry.sourceName,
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
        .onHover { isHovered = $0 }
        .help(lastChapterTitle.map { "\(entry.title) · \(unreadLabel) · 上次读到 \($0)" } ?? "\(entry.title) · \(unreadLabel)")
        .accessibilityValue(unreadLabel)
    }
}
