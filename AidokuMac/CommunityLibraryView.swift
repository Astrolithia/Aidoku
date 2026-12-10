import Combine
import Foundation
import SwiftUI

struct CommunityLibraryView: View {
    private struct Selection {
        let entry: CommunityLibraryEntry
        let loaded: LoadedCommunitySource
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
    @EnvironmentObject private var history: CommunityReadingHistory
    @AppStorage("library.community.sortOrder") private var sortOrder = CommunityLibraryQuery.Order.libraryOrder
    @State private var searchText = ""
    @State private var sourceFilter: String?
    @State private var unreadOnly = false
    @State private var unreadProgressRevision = 0
    @State private var unreadCounts: [CommunityLibraryEntry.ID: Int] = [:]
    @State private var categoryFilter: UUID?
    @State private var categorySheet: CategorySheet?
    @State private var selection: Selection?
    @State private var openingID: CommunityLibraryEntry.ID?
    @State private var errorMessage: String?

    private let coverColumns = [
        GridItem(.adaptive(minimum: 128, maximum: 184), spacing: 20, alignment: .top)
    ]

    var body: some View {
        let sources = CommunityLibraryQuery.sourceOptions(from: library.entries.map { ($0.sourceID, $0.sourceName) })
        let ids = library.entries.map(\.id)
        let unread = CommunityLibraryUnreadSummary(ids.lazy.map { unreadCounts[$0] })
        let request = UnreadRequest(ids: ids, catalogueRevision: updates.catalogueRevision,
                                    progressRevision: unreadProgressRevision, showingLibrary: selection == nil)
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
                    loaded: selection.loaded,
                    manga: selection.entry.manga,
                    backTitle: "返回书库"
                ) {
                    self.selection = nil
                }
            } else {
                Color.clear
                    .frame(width: 0, height: 0)
                    .searchable(text: $searchText, placement: .toolbar, prompt: "搜索书库标题")
            }
        }
        .padding()
        .navigationTitle(selection?.entry.title ?? "书库")
        .toolbar {
            if selection == nil {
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
                    Button {
                        Task { await updates.refresh(library) }
                    } label: {
                        Label("检查新章", systemImage: "arrow.clockwise")
                    }
                    .disabled(!updates.canRefresh || library.entries.isEmpty)
                    .help("检查书库中的新章节，并尝试补齐缺失封面")
                }
            }
        }
        .onChange(of: sources.map(\.id)) { _, sourceIDs in
            if let sourceFilter, !sourceIDs.contains(sourceFilter) { self.sourceFilter = nil }
        }
        .onChange(of: library.categoryIndex.categories.map(\.id)) { _, categoryIDs in
            if let categoryFilter, !categoryIDs.contains(categoryFilter) { self.categoryFilter = nil }
        }
        .onReceive(NotificationCenter.default.publisher(for: UserDefaults.didChangeNotification, object: UserDefaults.standard)
            .debounce(for: .milliseconds(180), scheduler: RunLoop.main)) { _ in
            if selection == nil { unreadProgressRevision &+= 1 }
        }
        .task(id: request) {
            // Returning from details also refreshes counts if progress changed while the grid was hidden.
            guard request.showingLibrary, !Task.isCancelled else { return }
            unreadCounts = updates.unreadCounts(for: request.ids)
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
            Toggle("有未读章节", isOn: $unreadOnly)
            if hasMissingCatalogues {
                Button("补齐章节目录", systemImage: "list.bullet") {
                    Task { await updates.fillMissingCatalogues(in: library) }
                }
                .disabled(!updates.canRefresh)
            }
        } label: {
            Label("书库排序与筛选", systemImage: unreadOnly ? "line.3.horizontal.decrease.circle.fill" : "line.3.horizontal.decrease.circle")
        }
        .disabled(sources.isEmpty || library.loadError != nil)
        .help("排序、图源和未读筛选")
    }

    private var visibleEntries: [CommunityLibraryEntry] {
        let entries = library.entries
        let lastRead = Dictionary(history.entries.map { ($0.manga.id, $0.lastReadAt) }, uniquingKeysWith: max)
        let membership = library.categoryIndex.membershipByWork
        let items = entries.map { entry in
            CommunityLibraryQuery.Item(title: entry.title, sourceID: entry.sourceID, lastReadAt: lastRead[entry.id],
                                       categoryIDs: membership[entry.id] ?? [])
        }
        let query = CommunityLibraryQuery(text: searchText, sourceID: sourceFilter, order: sortOrder,
                                          categoryID: activeCategory?.id, unreadOnly: unreadOnly)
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
                let withoutCatalogue = unreadOnly ? library.entries.filter {
                    !updates.hasCatalogue(for: $0.id) || updates.unavailableWorks.contains($0.id)
                }.count : 0
                if unreadOnly { unreadFilterStatus(withoutCatalogue: withoutCatalogue) }

                let matches = visibleEntries
                if matches.isEmpty && unreadOnly {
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
                Button("清除未读筛选") { unreadOnly = false }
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

    private func clearFilters() {
        searchText = ""
        sourceFilter = nil
        categoryFilter = nil
        unreadOnly = false
    }

    @ViewBuilder
    private var updateStatus: some View {
        if let title = updates.activityTitle {
            ProgressView(title).controlSize(.small)
        } else {
            if let summary = updates.summary {
                Text(summary).foregroundStyle(.secondary)
            }
            if let error = updates.storageError {
                Text(error).foregroundStyle(.red)
            }
            if !updates.failures.isEmpty {
                DisclosureGroup("\(updates.failures.count) 本作品未能获取章节目录") {
                    ScrollView {
                        VStack(alignment: .leading, spacing: 4) {
                            ForEach(updates.failures.indices, id: \.self) { index in
                                Text(updates.failures[index])
                            }
                        }
                        .frame(maxWidth: .infinity, alignment: .leading)
                    }
                    .frame(maxHeight: 100)
                    .font(.caption)
                    .foregroundStyle(.secondary)
                }
            }
        }
    }

    private func coverTile(_ entry: CommunityLibraryEntry) -> some View {
        let newCount = updates.newChapterCount(for: entry.id)
        let unreadCount = unreadCounts[entry.id]
        let unavailable = updates.unavailableWorks.contains(entry.id)
        let unreadLabel = unavailable ? "原版本不可用" : unreadCount.map { "\($0.formatted()) 话未读" } ?? "未读章节待统计"
        return Button {
            Task { await open(entry) }
        } label: {
            VStack(alignment: .leading, spacing: 5) {
                CommunityMangaCover(cover: entry.cover)
                    .overlay {
                        if openingID == entry.id {
                            ProgressView()
                                .controlSize(.small)
                                .padding(10)
                                .background(.regularMaterial, in: Circle())
                        }
                    }
                    .accessibilityHidden(true)
                    .overlay(alignment: .topLeading) {
                        if newCount > 0 && !unavailable {
                            Text("\(newCount) 话新章")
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
        .disabled(openingID != nil)
        .help("\(entry.title) · \(unreadLabel)")
        .accessibilityValue(unreadLabel)
        .contextMenu {
            Button("归类…", systemImage: "tag") { categorySheet = .assign(entry) }
                .disabled(openingID != nil)
            if newCount > 0 {
                Button("清除新章提示", systemImage: "checkmark.circle") {
                    updates.clearBadge(for: entry.id)
                }
            }
            Button(role: .destructive) {
                remove(entry)
            } label: {
                Label("移出书库", systemImage: "bookmark.slash")
            }
            .disabled(openingID != nil)
        }
    }

    private func open(_ entry: CommunityLibraryEntry) async {
        guard openingID == nil else { return }
        errorMessage = nil

        guard CommunitySourceLoader.isInstalled(entry.sourceID) else {
            errorMessage = "图源「\(entry.sourceName)」未安装，请先到社区图源安装。"
            return
        }

        openingID = entry.id
        defer { openingID = nil }
        do {
            let loaded = try await CommunitySourceLoader.openInstalled(entry.sourceID)
            selection = Selection(entry: entry, loaded: loaded)
        } catch {
            errorMessage = "打开漫画失败：\(error.localizedDescription)"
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
