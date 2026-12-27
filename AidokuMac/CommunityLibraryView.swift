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

    private let coverColumns = [
        GridItem(.adaptive(minimum: 128, maximum: 184), spacing: 20, alignment: .top)
    ]

    init(scope: Binding<ShelfScope>) {
        _scope = scope
    }

    var body: some View {
        let sources = CommunityLibraryQuery.sourceOptions(from: library.entries.map { ($0.sourceID, $0.sourceName) })
        let ids = library.entries.map(\.id)
        let unread = CommunityLibraryUnreadSummary(ids.lazy.map { unreadCounts[$0] })
        let request = UnreadRequest(ids: ids, catalogueRevision: updates.catalogueRevision,
                                    progressRevision: unreadProgressRevision, showingLibrary: scope == .community && selection == nil)
        VStack(spacing: 8) {
            if selection == nil {
                shelfScopeBar
            }

            if scope == .local {
                LocalComicShelfView(columns: coverColumns)
            } else {
                communityContent
            }
        }
        .padding()
        .navigationTitle(selection?.entry.title ?? "书库")
        .toolbar {
            if scope == .community && selection == nil {
                if !ids.isEmpty {
                    ToolbarItem(placement: .primaryAction) { unreadTotal(unread) }
                        .sharedBackgroundVisibility(.hidden)
                }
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

    private var shelfScopeBar: some View {
        HStack(spacing: 6) {
            shelfScopeButton("图源", .community)
            shelfScopeButton("本地", .local)
        }
        .accessibilityElement(children: .contain)
        .accessibilityLabel("书库范围")
        .frame(maxWidth: .infinity, alignment: .leading)
    }

    @ViewBuilder
    private func shelfScopeButton(_ title: String, _ destination: ShelfScope) -> some View {
        if scope == destination {
            Button(title) { }
                .buttonStyle(.glassProminent)
                .buttonBorderShape(.capsule)
                .controlSize(.small)
                .accessibilityAddTraits(.isSelected)
        } else {
            Button(title) { scope = destination }
                .buttonStyle(.glass)
                .buttonBorderShape(.capsule)
                .controlSize(.small)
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

    private func unreadTotal(_ unread: CommunityLibraryUnreadSummary) -> some View {
        let title = if unread.knownWorks == 0 {
            "未读章节待统计"
        } else if unread.unknownWorks > 0 {
            "已统计 \(unread.chapterCount.formatted()) 话未读"
        } else {
            "未读 \(unread.chapterCount.formatted()) 话"
        }
        let hint = if unread.unknownWorks > 0 {
            "还有 \(unread.unknownWorks) 本作品的目录缺失或原版本不可用。可在书库筛选菜单重新检查。"
        } else {
            "整个书库的未读章节数，不随当前筛选变化。"
        }
        return Text(title)
            .font(.caption.weight(.medium))
            .monospacedDigit()
            .foregroundStyle(.secondary)
            .help(hint)
            .accessibilityHint(hint)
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
        VStack(alignment: .leading, spacing: 8) {
            if let errorMessage {
                Text(errorMessage).foregroundStyle(.red)
            }

            if let loadError = library.loadError {
                Text("读取书库失败：\(loadError.localizedDescription)")
                    .foregroundStyle(.red)
            } else if library.entries.isEmpty {
                ContentUnavailableView(
                    "书库还是空的",
                    systemImage: "books.vertical",
                    description: Text("在「浏览」中打开一本漫画，再点「加入书库」。")
                )
            } else {
                updateStatus
                let withoutCatalogue = chapterFilter == .unread ? library.entries.filter {
                    !updates.hasCatalogue(for: $0.id) || updates.unavailableWorks.contains($0.id)
                }.count : 0
                let matches = visibleEntries
                if chapterFilter == .unread { unreadFilterStatus(withoutCatalogue: withoutCatalogue) }
                if chapterFilter == .latestUpdates { latestUpdateFilterStatus(for: matches) }
                if matches.isEmpty && chapterFilter == .latestUpdates {
                    latestUpdateEmpty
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
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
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
                } else {
                    ScrollView {
                        LazyVGrid(columns: coverColumns, alignment: .leading, spacing: 24) {
                            ForEach(matches) { entry in
                                coverTile(entry)
                            }
                        }
                        .padding(.vertical, 6)
                    }
                }
            }
        }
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

    private func coverTile(_ entry: CommunityLibraryEntry) -> some View {
        let newCount = updates.newChapterCount(for: entry.id)
        let badgeCount = chapterFilter == .latestUpdates ? updates.latestChapterCheck?.newChaptersByWork[entry.id]?.count ?? 0 : newCount
        let unreadCount = unreadCounts[entry.id]
        let unavailable = updates.unavailableWorks.contains(entry.id)
        let unreadLabel = unavailable ? "原版本不可用" : unreadCount.map { "\($0.formatted()) 话未读" } ?? "未读章节待统计"
        return Button {
            errorMessage = nil
            selection = Selection(entry: entry, showsLatestUpdates: chapterFilter == .latestUpdates)
        } label: {
            VStack(alignment: .leading, spacing: 5) {
                CommunityLibraryCover(entry: entry)
                    .accessibilityHidden(true)
                    .overlay(alignment: .topLeading) {
                        if badgeCount > 0 && !unavailable {
                            Text("\(badgeCount) 话新章")
                                .font(.caption2.weight(.semibold))
                                .padding(.horizontal, 7)
                                .padding(.vertical, 4)
                                .background(.regularMaterial, in: Capsule())
                                .padding(5)
                        }
                    }
                    .overlay(alignment: .topTrailing) {
                        if let unreadCount, unreadCount > 0, !unavailable {
                            Text(unreadCount.formatted())
                                .font(.caption2.weight(.semibold).monospacedDigit())
                                .foregroundStyle(.white)
                                .padding(.horizontal, 7)
                                .padding(.vertical, 4)
                                .background(.blue, in: Capsule())
                                .padding(5)
                                .accessibilityHidden(true)
                        }
                    }

                Text(entry.title)
                    .font(.callout.weight(.medium))
                    .lineLimit(2, reservesSpace: true)
                Text(unavailable ? "\(entry.sourceName) · 原版本不可用" : entry.sourceName)
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    .lineLimit(1)
                    .help(unavailable ? "原作品已不可用，可打开详情查找当前版本。" : entry.sourceName)
            }
            .multilineTextAlignment(.leading)
            .frame(maxWidth: .infinity, alignment: .leading)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .help("\(entry.title) · \(unreadLabel)")
        .accessibilityValue(unreadLabel)
        .contextMenu {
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
