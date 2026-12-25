import AidokuMacRunner
import SwiftUI

struct MobileLibraryView: View {
    private enum ShelfScope: String, CaseIterable {
        case community = "社区书库"
        case local = "本地书架"
    }

    @EnvironmentObject private var library: CommunityLibrary
    @EnvironmentObject private var history: CommunityReadingHistory
    @EnvironmentObject private var libraryUpdates: CommunityLibraryUpdates
    @EnvironmentObject private var downloads: CommunityDownloads
    @EnvironmentObject private var coverOverrides: CommunityCoverOverrides

    @State private var shelfScope: ShelfScope = .community
    @State private var searchText = ""
    @State private var selectedCategoryID: UUID?
    @State private var selectedSourceID: String?
    @State private var sortOrder: CommunityLibraryQuery.Order = .recentRead
    @State private var chapterFilter: CommunityLibraryQuery.ChapterFilter = .all
    @State private var showsCategoryManager = false
    @State private var assigningEntry: CommunityLibraryEntry?
    @State private var feedback: String?

    private let gridColumns = [
        GridItem(.adaptive(minimum: 104, maximum: 140), spacing: 12)
    ]

    var body: some View {
        let displayedEntries = filteredEntries()
        let unreadCounts = libraryUpdates.unreadCounts(for: displayedEntries.map(\.id))

        VStack(spacing: 0) {
            Picker("书库范围", selection: $shelfScope) {
                ForEach(ShelfScope.allCases, id: \.self) { scope in
                    Text(scope.rawValue).tag(scope)
                }
            }
            .pickerStyle(.segmented)
            .padding(.horizontal)
            .padding(.vertical, 8)

            if shelfScope == .local {
                MobileLocalShelfView(searchText: $searchText)
            } else if let error = library.loadError {
                ContentUnavailableView(
                    "无法读取书库",
                    systemImage: "exclamationmark.triangle",
                    description: Text(error.localizedDescription)
                )
            } else if library.entries.isEmpty {
                ContentUnavailableView(
                    "书库还是空的",
                    systemImage: "books.vertical",
                    description: Text("前往「浏览」安装图源并收藏作品，或从设置中导入 AidokuMac 的 .aib 备份。")
                )
            } else {
                ScrollView {
                    VStack(alignment: .leading, spacing: 12) {
                        if !library.categoryIndex.categories.isEmpty {
                            categoryBar
                        }

                        statusBanner

                        if displayedEntries.isEmpty {
                            ContentUnavailableView(
                                "没有符合条件的作品",
                                systemImage: "line.3.horizontal.decrease.circle",
                                description: Text("尝试切换分类、来源筛选或清空搜索关键词。")
                            )
                            .padding(.top, 40)
                        } else {
                            LazyVGrid(columns: gridColumns, spacing: 16) {
                                ForEach(displayedEntries) { entry in
                                    NavigationLink {
                                        MobileMangaDetailView(
                                            sourceID: entry.sourceID,
                                            sourceName: entry.sourceName,
                                            manga: entry.manga
                                        )
                                    } label: {
                                        libraryCard(
                                            entry,
                                            unreadCount: unreadCounts[entry.id],
                                            newCount: libraryUpdates.newChapterCount(for: entry.id),
                                            isUnavailable: libraryUpdates.unavailableWorks.contains(entry.id)
                                        )
                                    }
                                    .buttonStyle(.plain)
                                    .contextMenu {
                                        Button("设置分类", systemImage: "folder") {
                                            assigningEntry = entry
                                        }
                                        Button("移出书库", systemImage: "trash", role: .destructive) {
                                            removeFromLibrary(entry)
                                        }
                                    }
                                }
                            }
                            .padding(.horizontal)
                        }
                    }
                    .padding(.vertical, 8)
                }
                .refreshable {
                    guard libraryUpdates.canRefresh else { return }
                    await libraryUpdates.refresh(library)
                }
            }
        }
        .navigationTitle("书库")
        .searchable(text: $searchText, prompt: shelfScope == .local ? "搜索本地漫画或 EPUB" : "筛选书库作品")
        .toolbar {
            ToolbarItem(placement: .topBarLeading) {
                NavigationLink {
                    MobileHistoryView()
                } label: {
                    Image(systemName: "clock")
                }
                .accessibilityLabel("阅读历史")
            }

            ToolbarItemGroup(placement: .topBarTrailing) {
                Button {
                    Task { await libraryUpdates.refresh(library) }
                } label: {
                    if libraryUpdates.isRefreshing {
                        ProgressView()
                    } else {
                        Image(systemName: "arrow.clockwise")
                    }
                }
                .disabled(!libraryUpdates.canRefresh || library.entries.isEmpty)
                .accessibilityLabel("检查更新")

                Menu {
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
                            enqueueLatestNewChapters()
                        }
                    }

                    if library.entries.contains(where: { !libraryUpdates.hasCatalogue(for: $0.id) }) {
                        Button("补齐缺失章节目录", systemImage: "list.bullet.rectangle") {
                            Task { await libraryUpdates.fillMissingCatalogues(in: library) }
                        }
                    }
                } label: {
                    Image(systemName: "ellipsis.circle")
                }
            }
        }
        .sheet(isPresented: $showsCategoryManager) {
            MobileCategoryManagementView()
        }
        .sheet(item: $assigningEntry) { entry in
            MobileCategoryAssignmentSheet(entry: entry)
        }
        .alert("操作失败", isPresented: Binding(
            get: { feedback != nil },
            set: { if !$0 { feedback = nil } }
        )) {
            Button("好", role: .cancel) { feedback = nil }
        } message: {
            Text(feedback ?? "")
        }
    }

    private var categoryBar: some View {
        ScrollView(.horizontal, showsIndicators: false) {
            HStack(spacing: 8) {
                categoryChip(title: "全部", isSelected: selectedCategoryID == nil) {
                    selectedCategoryID = nil
                }
                ForEach(library.categoryIndex.categories) { category in
                    categoryChip(title: category.name, isSelected: selectedCategoryID == category.id) {
                        selectedCategoryID = category.id
                    }
                }
            }
            .padding(.horizontal)
        }
    }

    private func categoryChip(title: String, isSelected: Bool, action: @escaping () -> Void) -> some View {
        Button(title, action: action)
            .font(.subheadline.weight(isSelected ? .semibold : .regular))
            .padding(.horizontal, 14)
            .padding(.vertical, 7)
            .background(
                Capsule()
                    .fill(isSelected ? Color.accentColor : Color.secondary.opacity(0.14))
            )
            .foregroundStyle(isSelected ? .white : .primary)
    }

    @ViewBuilder
    private var statusBanner: some View {
        if let activity = libraryUpdates.activityTitle {
            HStack(spacing: 8) {
                ProgressView()
                Text(activity)
                    .font(.footnote)
                    .foregroundStyle(.secondary)
                Spacer()
            }
            .padding(.horizontal)
        } else if let summary = libraryUpdates.summary {
            HStack(spacing: 8) {
                Text(summary)
                    .font(.footnote)
                    .foregroundStyle(.secondary)
                Spacer()
                if !libraryUpdates.chapterCheckFailures.isEmpty {
                    Button("重试") {
                        Task { await libraryUpdates.retryFailedChapterChecks(in: library) }
                    }
                    .font(.footnote.weight(.medium))
                }
            }
            .padding(.horizontal)
        }
    }

    private func libraryCard(
        _ entry: CommunityLibraryEntry,
        unreadCount: Int?,
        newCount: Int,
        isUnavailable: Bool
    ) -> some View {
        VStack(alignment: .leading, spacing: 6) {
            ZStack(alignment: .topTrailing) {
                CommunityMangaCover(
                    cover: entry.cover,
                    cornerRadius: 10,
                    placeholderFont: .title2,
                    workID: entry.id
                )

                VStack(alignment: .trailing, spacing: 4) {
                    if isUnavailable {
                        badge(text: "失效", color: .orange)
                    } else if newCount > 0 {
                        badge(text: "+\(newCount)", color: .accentColor)
                    } else if let unreadCount, unreadCount > 0 {
                        badge(text: "\(unreadCount)", color: .black.opacity(0.72))
                    }
                }
                .padding(6)
            }

            Text(entry.title)
                .font(.caption.weight(.medium))
                .lineLimit(2, reservesSpace: true)
                .multilineTextAlignment(.leading)

            Text(entry.sourceName)
                .font(.caption2)
                .foregroundStyle(.secondary)
                .lineLimit(1)
        }
    }

    private func badge(text: String, color: Color) -> some View {
        Text(text)
            .font(.caption2.weight(.semibold))
            .monospacedDigit()
            .foregroundStyle(.white)
            .padding(.horizontal, 6)
            .padding(.vertical, 2)
            .background(Capsule().fill(color))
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
        let unreadCounts = libraryUpdates.unreadCounts(for: library.entries.map(\.id))
        let query = CommunityLibraryQuery(
            text: searchText,
            sourceID: selectedSourceID,
            order: sortOrder,
            categoryID: selectedCategoryID,
            chapterFilter: chapterFilter
        )
        let indices = query.matchingIndices(in: items) { index in
            let id = library.entries[index].id
            guard let count = unreadCounts[id] else { return .unknown }
            return count > 0 ? .hasUnread : .noUnread
        }
        return indices.map { library.entries[$0] }
    }

    private func removeFromLibrary(_ entry: CommunityLibraryEntry) {
        do {
            try library.remove(entry.id)
        } catch {
            feedback = error.localizedDescription
        }
    }

    private func enqueueLatestNewChapters() {
        var batches: [CommunityDownloads.Chapters] = []
        for entry in library.entries {
            let newChapters = libraryUpdates.latestReadableNewChapters(for: entry.id).filter { chapter in
                !CommunityChapterProgress(sourceID: entry.sourceID, mangaKey: entry.mangaKey, chapterKey: chapter.key).isCompleted
            }
            if !newChapters.isEmpty {
                batches.append(.init(entry: entry, chapters: newChapters))
            }
        }
        guard !batches.isEmpty else {
            feedback = "本次检查出的新章节均已读或暂无可下载章节。"
            return
        }
        if let added = downloads.enqueue(batches) {
            feedback = added > 0 ? "已将 \(added) 话新未读章节加入离线下载队列。" : "新章节均已离线或在下载队列中。"
        } else {
            feedback = "无法写入下载队列，请检查存储后重试。"
        }
    }
}
