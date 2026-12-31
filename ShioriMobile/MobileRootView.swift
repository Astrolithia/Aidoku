import AidokuMacRunner
import SwiftUI

struct MobileRootView: View {
    enum Destination: String, Hashable, CaseIterable {
        case library
        case browse
        case downloads
        case settings
        case search

        var title: String {
            switch self {
            case .library: "书库"
            case .browse: "浏览"
            case .downloads: "下载"
            case .settings: "设置"
            case .search: "搜索"
            }
        }

        var icon: String {
            switch self {
            case .library: "books.vertical"
            case .browse: "square.grid.2x2"
            case .downloads: "arrow.down.circle"
            case .settings: "gearshape"
            case .search: "magnifyingglass"
            }
        }
    }

    private enum RootSelection: Hashable {
        case main(Destination)
        case shelf(MobileLibraryView.SmartScope)
        case vocabulary

        var isCategory: Bool {
            if case .shelf(.category) = self { return true }
            return false
        }

        var isShortcut: Bool {
            if case .vocabulary = self { return true }
            if case .shelf = self { return !isCategory }
            return false
        }
    }

    @Environment(\.horizontalSizeClass) private var horizontalSizeClass
    @ObservedObject private var sync = WebDAVSync.shared
    @EnvironmentObject private var library: CommunityLibrary
    @State private var selection = RootSelection.main(.library)
    @State private var globalSearchNavigation = CommunityGlobalSearchNavigation()
    @State private var tabCoordinator = MobileTabCoordinator()
    @State private var readerPresentation = MobileReaderPresentation()

    private var selectionBinding: Binding<RootSelection> {
        Binding(
            get: { selection },
            set: { next in
                if next == selection {
                    if case .main(let destination) = next {
                        tabCoordinator.handleReselect(of: destination)
                    }
                } else {
                    MobileKeyboard.dismiss()
                    selection = next
                    MobileHaptics.selection()
                }
            }
        )
    }

    var body: some View {
        GeometryReader { window in
            TabView(selection: selectionBinding) {
                ForEach(Destination.allCases.filter { $0 != .search }, id: \.self) { destination in
                    Tab(destination.title, systemImage: destination.icon, value: RootSelection.main(destination)) {
                        destinationView(for: destination)
                    }
                    .badge(destination == .settings && sync.preview != nil ? 1 : 0)

                    if destination == .browse && horizontalSizeClass == .regular {
                        Tab("生词", systemImage: "text.book.closed", value: RootSelection.vocabulary) {
                            NavigationStack { CommunityVocabularyView() }
                        }
                    }
                }

                TabSection("快捷访问") {
                    Tab("阅读历史", systemImage: "clock", value: RootSelection.shelf(.history)) {
                        NavigationStack { MobileLibraryView(initialScope: .history) }
                    }
                    if horizontalSizeClass != .regular {
                        Tab("生词与笔记", systemImage: "text.book.closed", value: RootSelection.vocabulary) {
                            NavigationStack { CommunityVocabularyView() }
                        }
                    }
                    Tab("本地书架", systemImage: "folder", value: RootSelection.shelf(.local)) {
                        NavigationStack { MobileLibraryView(initialScope: .local) }
                    }
                    Tab("有新章", systemImage: "sparkles", value: RootSelection.shelf(.updates)) {
                        NavigationStack { MobileLibraryView(initialScope: .updates) }
                    }
                }
                .defaultVisibility(.hidden, for: .tabBar)
                .hidden(horizontalSizeClass == .compact && !selection.isShortcut)

                if !library.categoryIndex.categories.isEmpty {
                    TabSection("我的分类") {
                        ForEach(library.categoryIndex.categories, id: \.id) { category in
                            Tab(category.name, systemImage: "bookmark", value: RootSelection.shelf(.category(category.id))) {
                                NavigationStack { MobileLibraryView(initialScope: .category(category.id)) }
                            }
                        }
                    }
                    .defaultVisibility(.hidden, for: .tabBar)
                    .hidden(horizontalSizeClass == .compact && !selection.isCategory)
                }

                Tab(value: RootSelection.main(.search), role: .search) {
                    destinationView(for: .search)
                }
            }
            .tabViewStyle(.sidebarAdaptable)
            .tabViewSearchActivation(.searchTabSelection)
            .tabBarMinimizeBehavior(.onScrollDown)
            .tabViewSidebarHeader {
                Text(CommunityAppIdentity.displayName)
                    .font(.title2.bold())
                    .frame(maxWidth: .infinity, alignment: .leading)
            }
            .onChange(of: library.categoryIndex.categories.map(\.id)) { _, ids in
                if case .shelf(.category(let id)) = selection, !ids.contains(id) {
                    selection = .main(.library)
                }
            }
        }
        .environment(globalSearchNavigation)
        .environment(tabCoordinator)
        .environment(readerPresentation)
        .fullScreenCover(item: readerPresentation.sessionBinding, onDismiss: {
            readerPresentation.finishDismiss()
        }) { session in
            MobileImmersiveReader(
                origin: session.origin,
                manga: session.manga,
                initialChapter: session.initialChapter,
                chapters: session.chapters,
                preloader: session.preloader,
                originForChapter: session.originForChapter
            )
        }
        .onChange(of: globalSearchNavigation.pending?.id) { _, id in
            guard id != nil else { return }
            selection = .main(.search)
        }
    }

    @ViewBuilder
    private func destinationView(for destination: Destination) -> some View {
        Group {
            switch destination {
            case .library:
                NavigationStack {
                    MobileLibraryView()
                }
            case .browse:
                NavigationStack {
                    MobileSourcesView()
                }
            case .downloads:
                NavigationStack {
                    MobileDownloadsView()
                }
            case .search:
                NavigationStack {
                    MobileGlobalSearchView()
                }
            case .settings:
                NavigationStack {
                    MobileSettingsView()
                }
            }
        }
        .background {
            MobileTabBarReselectObserver(
                isSearchTabActive: {
                    selection == .main(.search)
                },
                onReselectCurrentTab: {
                    if case .main(let current) = selection {
                        tabCoordinator.handleReselect(of: current)
                    }
                },
                onSearchDoubleTap: {
                    tabCoordinator.requestSearchFocus()
                }
            )
            .frame(width: 0, height: 0)
        }
    }
}

private struct MobileSettingsView: View {
    @EnvironmentObject private var library: CommunityLibrary
    @EnvironmentObject private var history: CommunityReadingHistory
    @EnvironmentObject private var coverOverrides: CommunityCoverOverrides
    @EnvironmentObject private var libraryUpdates: CommunityLibraryUpdates
    @EnvironmentObject private var downloads: CommunityDownloads

    @AppStorage("library.community.sortOrder") private var order = CommunityLibraryQuery.Order.recentRead

    @ObservedObject private var sync = WebDAVSync.shared
    @ObservedObject private var backups = CommunityLocalBackups.shared
    @ObservedObject private var vocabulary = CommunityVocabularyStore.shared

    @State private var measuredDownloadBytes: Int64 = 0
    @State private var isMeasuringDownloads = true

    var body: some View {
        Form {
            Section("书库与阅读") {
                Picker(selection: $order) {
                    ForEach(CommunityLibraryQuery.Order.allCases, id: \.self) { Text($0.title).tag($0) }
                } label: {
                    Label("书库默认排序", systemImage: "arrow.up.arrow.down")
                }

                CommunityChapterSettings(automation: libraryUpdates.automation)

                NavigationLink {
                    MobileReaderSettingsView(scope: .global)
                        .navigationTitle("漫画与小说排版")
                        .navigationBarTitleDisplayMode(.inline)
                } label: {
                    Label("阅读与排版", systemImage: "book.pages")
                }

                NavigationLink {
                    CommunityVocabularyView()
                } label: {
                    LabeledContent {
                        Text("\(vocabulary.book.entries.count) 条")
                            .monospacedDigit()
                    } label: {
                        Label("生词本与阅读笔记", systemImage: "text.book.closed")
                    }
                }

                NavigationLink {
                    CommunityReadingStatisticsView()
                } label: {
                    Label("阅读时长与统计", systemImage: "chart.bar.xaxis")
                }
            }

            Section {
                NavigationLink {
                    WebDAVSettingsView()
                } label: {
                    LabeledContent {
                        ShioriTagPill(
                            text: webdavStatusTag.text,
                            tone: webdavStatusTag.tone,
                            showDot: webdavStatusTag.showDot
                        )
                    } label: {
                        Label("WebDAV 同步", systemImage: "arrow.triangle.2.circlepath")
                    }
                }

                if sync.account != nil {
                    Button {
                        sync.sync(.init(library: library, history: history, covers: coverOverrides, updates: libraryUpdates))
                    } label: {
                        if sync.busy {
                            HStack(spacing: 8) {
                                ProgressView()
                                Text("正在同步…")
                            }
                        } else {
                            Label("立即同步", systemImage: "arrow.clockwise")
                        }
                    }
                    .disabled(sync.busy || sync.preview != nil)
                }

                NavigationLink {
                    MobileBackupView()
                } label: {
                    LabeledContent {
                        Text(backupStatusText)
                            .lineLimit(1)
                    } label: {
                        Label("备份与恢复", systemImage: "externaldrive")
                    }
                }

                NavigationLink {
                    MobileDownloadsView(isPushedFromSettings: true)
                } label: {
                    LabeledContent {
                        Text(isMeasuringDownloads && !downloads.entries.isEmpty
                             ? "计算中…"
                             : "\(downloads.entries.count) 话 · \(formattedBytes(measuredDownloadBytes))")
                            .monospacedDigit()
                    } label: {
                        Label("离线与清理", systemImage: "internaldrive")
                    }
                }
            } header: {
                Text("数据与存储")
            } footer: {
                Text("同步会合并设备间的书库和进度；备份用于无损补回缺失记录；离线章节仅保存在本机。")
            }

            Section("阅读追踪") {
                BangumiSettingsButton()
                AniListSettingsButton()
                OAuthTrackerSettingsButton(descriptor: .myAnimeList, tracker: MyAnimeListClient.shared)
                OAuthTrackerSettingsButton(descriptor: .shikimori, tracker: ShikimoriClient.shared)
            }

            CommunityPrivacySettings()

            Section("关于") {
                LabeledContent(CommunityAppIdentity.displayName, value: "v\(CommunityAppIdentity.version)")
                NavigationLink {
                    MobileAboutDetailView()
                } label: {
                    Label("项目主页与开源致谢", systemImage: "info.circle")
                }
            }
        }
        .scrollContentBackground(.hidden)
        .background(ShioriTheme.canvas)
        .navigationTitle("设置")
        .navigationBarTitleDisplayMode(.large)
        .task {
            await backups.refresh()
        }
        .task(id: downloads.entries.map(\.folderID)) {
            await measureDownloads()
        }
    }

    private func formattedBytes(_ bytes: Int64) -> String {
        guard bytes > 0 else { return "0 MB" }
        return ByteCountFormatter.string(fromByteCount: bytes, countStyle: .file)
    }

    private var webdavStatusTag: (text: String, tone: ShioriPastelTone, showDot: Bool) {
        if sync.preview != nil {
            return ("有变更待确认", .amber, true)
        }
        if sync.failed {
            return ("同步需检查", .crimson, true)
        }
        guard let account = sync.account else {
            return ("未连接", .slate, false)
        }
        if let last = account.lastSync {
            let elapsed = Date().timeIntervalSince(last)
            if elapsed < 120 {
                return ("刚刚已同步", .green, true)
            }
            return ("已同步 \(last.formatted(date: .omitted, time: .shortened))", .green, true)
        }
        return ("待首次同步", .teal, true)
    }

    private var backupStatusText: String {
        if backups.listError != nil {
            return "读取异常"
        }
        if let last = backups.items.first(where: { $0.kind == .automatic }) ?? backups.items.first {
            if Calendar.current.isDateInToday(last.date) {
                return "今日 \(last.date.formatted(date: .omitted, time: .shortened))"
            }
            return last.date.formatted(date: .abbreviated, time: .omitted)
        }
        return "暂无副本"
    }

    private func measureDownloads() async {
        isMeasuringDownloads = true
        let items: [CommunityDownloadStorage.Copy] = downloads.entries.compactMap { entry in
            guard let folder = try? CommunityDownloads.folder(for: entry.folderID) else { return nil }
            return .init(id: entry.folderID, folder: folder, pageExtensions: entry.pageKinds.map(\.rawValue))
        }
        let measured = await CommunityDownloadStorage.measure(items)
        guard !Task.isCancelled else { return }
        let estimate = CommunityDownloadStorage.estimate(for: downloads.entries.map(\.folderID), in: measured)
        measuredDownloadBytes = estimate.bytes
        isMeasuringDownloads = false
    }
}

private struct MobileAboutDetailView: View {
    var body: some View {
        Form {
            CommunityAboutSection()
        }
        .navigationTitle("关于 Shiori")
        .navigationBarTitleDisplayMode(.inline)
    }
}
