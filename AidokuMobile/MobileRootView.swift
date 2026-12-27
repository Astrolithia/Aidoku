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
            case .downloads: "icloud.and.arrow.down"
            case .settings: "gearshape"
            case .search: "magnifyingglass"
            }
        }
    }

    @Environment(\.horizontalSizeClass) private var horizontalSizeClass
    @ObservedObject private var sync = WebDAVSync.shared
    @EnvironmentObject private var library: CommunityLibrary
    @State private var padSelection = PadDestination.main(.library)
    @State private var selectedTab: Destination = .library
    @State private var sidebarSelection: Destination? = .library
    @State private var globalSearchNavigation = CommunityGlobalSearchNavigation()
    @State private var searchKeyboardTrigger = 0

    var body: some View {
        Group {
            if ShioriTheme.isPad {
                padTabs
            } else if horizontalSizeClass == .regular {
                NavigationSplitView {
                    List(Destination.allCases, id: \.self, selection: $sidebarSelection) { destination in
                        Label(destination.title, systemImage: destination.icon)
                            .badge(destination == .settings && sync.preview != nil ? 1 : 0)
                            .tag(destination)
                    }
                    .navigationTitle(CommunityAppIdentity.displayName)
                } detail: {
                    destinationView(for: sidebarSelection ?? .library)
                }
            } else {
                TabView(selection: $selectedTab) {
                    Tab(Destination.library.title, systemImage: Destination.library.icon, value: .library) {
                        destinationView(for: .library)
                            .background(tabBarDoubleTapMonitor)
                    }
                    Tab(Destination.browse.title, systemImage: Destination.browse.icon, value: .browse) {
                        destinationView(for: .browse)
                            .background(tabBarDoubleTapMonitor)
                    }
                    Tab(Destination.downloads.title, systemImage: Destination.downloads.icon, value: .downloads) {
                        destinationView(for: .downloads)
                            .background(tabBarDoubleTapMonitor)
                    }
                    Tab(Destination.settings.title, systemImage: Destination.settings.icon, value: .settings) {
                        destinationView(for: .settings)
                            .background(tabBarDoubleTapMonitor)
                    }
                    .badge(sync.preview == nil ? 0 : 1)
                    Tab(Destination.search.title, systemImage: Destination.search.icon, value: .search, role: .search) {
                        destinationView(for: .search)
                            .background(tabBarDoubleTapMonitor)
                    }
                }
            }
        }
        .environment(globalSearchNavigation)
        .onChange(of: globalSearchNavigation.pending?.id) { _, id in
            guard id != nil else { return }
            selectedTab = .search
            sidebarSelection = .search
            padSelection = .main(.search)
        }
    }

    private enum PadDestination: Hashable {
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

    private var padTabs: some View {
        GeometryReader { window in
            TabView(selection: $padSelection) {
                ForEach(Destination.allCases.filter { $0 != .search }, id: \.self) { destination in
                    Tab(destination.title, systemImage: destination == .downloads ? "arrow.down.circle" : destination.icon,
                        value: PadDestination.main(destination)) {
                        destinationView(for: destination)
                    }
                    .badge(destination == .settings && sync.preview != nil ? 1 : 0)
                }
                TabSection("快捷访问") {
                    Tab("阅读历史", systemImage: "clock", value: PadDestination.shelf(.history)) {
                        NavigationStack { MobileLibraryView(initialScope: .history) }
                    }
                    Tab("生词与笔记", systemImage: "text.book.closed", value: PadDestination.vocabulary) {
                        NavigationStack { CommunityVocabularyView() }
                    }
                    Tab("本地书架", systemImage: "folder", value: PadDestination.shelf(.local)) {
                        NavigationStack { MobileLibraryView(initialScope: .local) }
                    }
                    Tab("有新章", systemImage: "sparkles", value: PadDestination.shelf(.updates)) {
                        NavigationStack { MobileLibraryView(initialScope: .updates) }
                    }
                }
                .defaultVisibility(.hidden, for: .tabBar)
                .hidden(horizontalSizeClass == .compact && !padSelection.isShortcut)
                if !library.categoryIndex.categories.isEmpty {
                    TabSection("我的分类") {
                        ForEach(library.categoryIndex.categories, id: \.id) { category in
                            Tab(category.name, systemImage: "bookmark", value: PadDestination.shelf(.category(category.id))) {
                                NavigationStack { MobileLibraryView(initialScope: .category(category.id)) }
                            }
                        }
                    }
                    .defaultVisibility(.hidden, for: .tabBar)
                    .hidden(horizontalSizeClass == .compact && !padSelection.isCategory)
                }
                Tab("搜索", systemImage: "magnifyingglass", value: PadDestination.main(.search), role: .search) {
                    destinationView(for: .search)
                }
            }
            .tabViewStyle(.sidebarAdaptable)
            .defaultAdaptableTabBarPlacement(window.size.width >= 1000 ? .sidebar : .tabBar)
            .tabViewSidebarHeader {
                Text(CommunityAppIdentity.displayName).font(.title.bold())
                    .frame(maxWidth: .infinity, alignment: .leading)
            }
            .onChange(of: library.categoryIndex.categories.map(\.id)) { _, ids in
                if case .shelf(.category(let id)) = padSelection, !ids.contains(id) {
                    padSelection = .main(.library)
                }
            }
        }
    }

    private var tabBarDoubleTapMonitor: some View {
        ShioriSearchTabDoubleTapObserver(searchTabIndex: 4) {
            selectedTab = .search
            searchKeyboardTrigger &+= 1
        }
        .frame(width: 0, height: 0)
    }

    @ViewBuilder
    private func destinationView(for destination: Destination) -> some View {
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
                MobileGlobalSearchView(keyboardTrigger: $searchKeyboardTrigger)
            }
        case .settings:
            NavigationStack {
                MobileSettingsView()
            }
        }
    }
}

private struct MobileSettingsView: View {
    @Environment(\.colorScheme) private var colorScheme
    @EnvironmentObject private var library: CommunityLibrary
    @EnvironmentObject private var history: CommunityReadingHistory
    @EnvironmentObject private var coverOverrides: CommunityCoverOverrides
    @EnvironmentObject private var libraryUpdates: CommunityLibraryUpdates
    @EnvironmentObject private var downloads: CommunityDownloads

    @AppStorage("library.community.sortOrder") private var order = CommunityLibraryQuery.Order.recentRead
    @AppStorage("reader.mobile.novelCustomFontID") private var customFontID = ""

    @ObservedObject private var sync = WebDAVSync.shared
    @ObservedObject private var backups = CommunityLocalBackups.shared
    @ObservedObject private var vocabulary = CommunityVocabularyStore.shared
    private var mangaPrefs = CommunityMangaPreferences()

    @State private var measuredDownloadBytes: Int64 = 0
    @State private var isMeasuringDownloads = true

    private let bentoColumns = [
        GridItem(.flexible(), spacing: 12),
        GridItem(.flexible(), spacing: 12)
    ]

    var body: some View {
        Group {
            if ShioriTheme.isPad {
                padSettings
            } else {
                ZStack {
                    ShioriTheme.canvas.ignoresSafeArea()

                    VStack(spacing: 0) {
                        ShioriPageHeader(title: "设置") {
                            brandVersionPill
                        }

                        ScrollView {
                            VStack(alignment: .leading, spacing: 20) {
                                LazyVGrid(columns: bentoColumns, spacing: 12) {
                                    readerBentoCard
                                    webdavBentoCard
                                    backupBentoCard
                                    downloadsBentoCard
                                }

                                preferencesTraySection
                            }
                            .padding(.horizontal, 16)
                            .padding(.top, 10)
                            .padding(.bottom, 28)
                        }
                    }
                }
                .toolbar(.hidden, for: .navigationBar)
            }
        }
        .task {
            await backups.refresh()
        }
        .task(id: downloads.entries.map(\.folderID)) {
            await measureDownloads()
        }
    }

    private var padSettings: some View {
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
                        .navigationTitle("漫画与小说排版").navigationBarTitleDisplayMode(.inline)
                } label: { Label("阅读与排版", systemImage: "book.pages") }
                NavigationLink {
                    CommunityVocabularyView()
                } label: {
                    LabeledContent {
                        Text("\(vocabulary.book.entries.count) 条")
                    } label: {
                        Label("生词本与阅读笔记", systemImage: "text.book.closed")
                    }
                }
            }
            Section {
                NavigationLink { WebDAVSettingsView() } label: {
                    LabeledContent { Text(webdavStatusTag.text) } label: {
                        Label("WebDAV 同步", systemImage: "arrow.triangle.2.circlepath")
                    }
                }
                if sync.account != nil {
                    Button {
                        sync.sync(.init(library: library, history: history, covers: coverOverrides))
                    } label: {
                        if sync.busy { ProgressView() } else { Label("立即同步", systemImage: "arrow.clockwise") }
                    }.disabled(sync.busy || sync.preview != nil)
                }
                NavigationLink { MobileBackupView() } label: {
                    LabeledContent { Text(backupStatusText) } label: {
                        Label("备份与恢复", systemImage: "externaldrive")
                    }
                }
                NavigationLink { MobileDownloadsView(isPushedFromSettings: true) } label: {
                    LabeledContent { Text(isMeasuringDownloads ? "计算中…" : formattedBytes(measuredDownloadBytes)) } label: {
                        Label("离线与清理", systemImage: "internaldrive")
                    }
                }
            } header: { Text("数据与存储") } footer: {
                Text("同步会合并设备间的书库和进度；备份用于无损补回缺失记录；离线章节仅保存在本机。")
            }
            Section("阅读追踪") { BangumiSettingsButton() }
            CommunityPrivacySettings()
            Section("关于") {
                LabeledContent(CommunityAppIdentity.displayName, value: CommunityAppIdentity.version)
                NavigationLink { MobileAboutDetailView() } label: {
                    Label("项目主页与开源致谢", systemImage: "info.circle")
                }
            }
        }
        .navigationTitle("设置")
        .navigationBarTitleDisplayMode(.large)
    }

    private var brandVersionPill: some View {
        HStack(spacing: 7) {
            ZStack {
                RoundedRectangle(cornerRadius: 6, style: .continuous)
                    .fill(Color.accentColor)
                    .frame(width: 22, height: 22)
                Text("栞")
                    .font(.system(size: 13, weight: .bold, design: .serif))
                    .foregroundStyle(.white)
            }

            Text("v\(CommunityAppIdentity.version)")
                .font(.caption.weight(.semibold))
                .monospacedDigit()
                .foregroundStyle(.primary)
        }
        .padding(.leading, 8)
        .padding(.trailing, 11)
        .frame(height: 36)
        .shioriCardTray(cornerRadius: 18)
    }

    private var readerBentoCard: some View {
        NavigationLink {
            MobileReaderSettingsView(scope: .global)
                .navigationTitle("漫画与小说排版")
                .navigationBarTitleDisplayMode(.inline)
                .toolbar(.visible, for: .navigationBar)
        } label: {
            VStack(alignment: .leading, spacing: 12) {
                HStack {
                    bentoIconCircle(
                        systemName: "book.pages",
                        tone: .crimson
                    )
                    Spacer()
                    Image(systemName: "chevron.right")
                        .font(.caption.weight(.semibold))
                        .foregroundStyle(.tertiary)
                }

                VStack(alignment: .leading, spacing: 3) {
                    Text("阅读与排版")
                        .font(.subheadline.weight(.bold))
                        .foregroundStyle(.primary)
                    Text("漫画与轻小说")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }

                Spacer(minLength: 0)

                ShioriTagPill(
                    text: readerSummaryTag,
                    tone: .amber
                )
            }
            .padding(14)
            .frame(maxWidth: .infinity, minHeight: 150, alignment: .topLeading)
            .shioriCardTray(cornerRadius: 18)
        }
        .buttonStyle(.plain)
    }

    private var webdavBentoCard: some View {
        ZStack(alignment: .topTrailing) {
            NavigationLink {
                WebDAVSettingsView()
                    .toolbar(.visible, for: .navigationBar)
            } label: {
                VStack(alignment: .leading, spacing: 12) {
                    HStack {
                        bentoIconCircle(
                            systemName: "icloud.and.arrow.up",
                            tone: .teal
                        )
                        Spacer()
                        if sync.account == nil {
                            Image(systemName: "chevron.right")
                                .font(.caption.weight(.semibold))
                                .foregroundStyle(.tertiary)
                        }
                    }

                    VStack(alignment: .leading, spacing: 3) {
                        Text("WebDAV 同步")
                            .font(.subheadline.weight(.bold))
                            .foregroundStyle(.primary)
                        Text(webdavSubtitle)
                            .font(.caption)
                            .foregroundStyle(.secondary)
                            .lineLimit(1)
                    }

                    Spacer(minLength: 0)

                    ShioriTagPill(
                        text: webdavStatusTag.text,
                        tone: webdavStatusTag.tone,
                        showDot: webdavStatusTag.showDot
                    )
                }
                .padding(14)
                .frame(maxWidth: .infinity, minHeight: 150, alignment: .topLeading)
                .shioriCardTray(cornerRadius: 18)
            }
            .buttonStyle(.plain)

            if sync.account != nil {
                Button {
                    sync.sync(.init(library: library, history: history, covers: coverOverrides))
                } label: {
                    ZStack {
                        Circle()
                            .fill(Color.primary.opacity(colorScheme == .dark ? 0.12 : 0.06))
                            .frame(width: 28, height: 28)
                        if sync.busy {
                            ProgressView()
                                .controlSize(.mini)
                        } else {
                            Image(systemName: "arrow.clockwise")
                                .font(.system(size: 12, weight: .bold))
                                .foregroundStyle(.secondary)
                        }
                    }
                }
                .buttonStyle(.plain)
                .disabled(sync.busy)
                .padding(14)
                .accessibilityLabel("立即触发 WebDAV 同步")
            }
        }
    }

    private var backupBentoCard: some View {
        NavigationLink {
            MobileBackupView()
                .toolbar(.visible, for: .navigationBar)
        } label: {
            VStack(alignment: .leading, spacing: 12) {
                HStack {
                    bentoIconCircle(
                        systemName: "clock.arrow.trianglehead.counterclockwise.rotate.90",
                        tone: .indigo
                    )
                    Spacer()
                    Image(systemName: "chevron.right")
                        .font(.caption.weight(.semibold))
                        .foregroundStyle(.tertiary)
                }

                VStack(alignment: .leading, spacing: 3) {
                    Text("备份与恢复")
                        .font(.subheadline.weight(.bold))
                        .foregroundStyle(.primary)
                    Text("支持 .aib 归档")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }

                Spacer(minLength: 0)

                ShioriTagPill(
                    text: backupStatusText,
                    tone: backups.listError == nil ? .indigo : .crimson
                )
            }
            .padding(14)
            .frame(maxWidth: .infinity, minHeight: 150, alignment: .topLeading)
            .shioriCardTray(cornerRadius: 18)
        }
        .buttonStyle(.plain)
    }

    private var downloadsBentoCard: some View {
        NavigationLink {
            MobileDownloadsView(isPushedFromSettings: true)
        } label: {
            VStack(alignment: .leading, spacing: 12) {
                HStack {
                    bentoIconCircle(
                        systemName: "arrow.down.to.line.compact",
                        tone: .slate
                    )
                    Spacer()
                    Image(systemName: "chevron.right")
                        .font(.caption.weight(.semibold))
                        .foregroundStyle(.tertiary)
                }

                VStack(alignment: .leading, spacing: 3) {
                    Text("离线与清理")
                        .font(.subheadline.weight(.bold))
                        .foregroundStyle(.primary)
                    Text("共 \(downloads.entries.count) 话已缓存")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                        .monospacedDigit()
                }

                Spacer(minLength: 0)

                ShioriTagPill(
                    text: isMeasuringDownloads && !downloads.entries.isEmpty
                        ? "统计空间中…"
                        : "占用 \(formattedBytes(measuredDownloadBytes))",
                    tone: .slate
                )
            }
            .padding(14)
            .frame(maxWidth: .infinity, minHeight: 150, alignment: .topLeading)
            .shioriCardTray(cornerRadius: 18)
        }
        .buttonStyle(.plain)
    }

    private var preferencesTraySection: some View {
        VStack(alignment: .leading, spacing: 8) {
            Text("书库偏好与关于")
                .font(.footnote.weight(.semibold))
                .foregroundStyle(.secondary)
                .padding(.horizontal, 4)

            VStack(spacing: 0) {
                HStack {
                    Text("书库默认排序")
                        .font(.subheadline.weight(.semibold))
                    Spacer()
                    Menu {
                        Picker("书库默认排序", selection: $order) {
                            ForEach(CommunityLibraryQuery.Order.allCases, id: \.self) { item in
                                Text(item.title).tag(item)
                            }
                        }
                    } label: {
                        HStack(spacing: 4) {
                            Text(order.title)
                            Image(systemName: "chevron.down")
                                .font(.system(size: 10, weight: .bold))
                        }
                        .font(.footnote.weight(.semibold))
                        .foregroundStyle(colorScheme == .dark ? Color.white : Color.black)
                        .padding(.horizontal, 12)
                        .padding(.vertical, 6)
                        .background(
                            Capsule()
                                .fill(Color.primary.opacity(colorScheme == .dark ? 0.12 : 0.06))
                        )
                    }
                    .tint(.primary)
                }
                .padding(.horizontal, 16)
                .padding(.vertical, 13)

                Divider()
                    .padding(.leading, 16)

                VStack(alignment: .leading, spacing: 12) {
                    CommunityChapterSettings(automation: libraryUpdates.automation)
                }
                .font(.subheadline)
                .tint(Color.accentColor)
                .padding(.horizontal, 16)
                .padding(.vertical, 12)

                Divider()
                    .padding(.leading, 16)

                NavigationLink {
                    CommunityVocabularyView()
                        .toolbar(.visible, for: .navigationBar)
                } label: {
                    HStack {
                        Label("生词本与阅读笔记", systemImage: "text.book.closed")
                            .font(.subheadline.weight(.semibold))
                            .foregroundStyle(.primary)
                        Spacer()
                        Text("\(vocabulary.book.entries.count) 条")
                            .font(.footnote)
                            .foregroundStyle(.secondary)
                            .monospacedDigit()
                        Image(systemName: "chevron.right").font(.caption.weight(.semibold)).foregroundStyle(.tertiary)
                    }
                    .padding(.horizontal, 16).padding(.vertical, 14)
                    .contentShape(Rectangle())
                }
                .buttonStyle(.plain)

                Divider()
                    .padding(.leading, 16)

                BangumiSettingsButton()
                    .font(.subheadline.weight(.semibold))
                    .foregroundStyle(.primary)
                    .padding(.horizontal, 16).padding(.vertical, 14)
                Divider().padding(.leading, 16)

                NavigationLink {
                    Form { CommunityPrivacySettings() }
                        .navigationTitle("隐私与安全")
                        .navigationBarTitleDisplayMode(.inline)
                        .toolbar(.visible, for: .navigationBar)
                } label: {
                    HStack {
                        Label("隐私与安全", systemImage: "lock.shield")
                            .font(.subheadline.weight(.semibold))
                            .foregroundStyle(.primary)
                        Spacer()
                        Image(systemName: "chevron.right").font(.caption.weight(.semibold)).foregroundStyle(.tertiary)
                    }
                    .padding(.horizontal, 16).padding(.vertical, 14)
                }
                Divider().padding(.leading, 16)

                NavigationLink {
                    MobileAboutDetailView()
                } label: {
                    HStack {
                        Text("项目主页与开源致谢")
                            .font(.subheadline.weight(.semibold))
                            .foregroundStyle(.primary)
                        Spacer()
                        Text("GPLv3")
                            .font(.footnote)
                            .foregroundStyle(.secondary)
                        Image(systemName: "chevron.right")
                            .font(.caption.weight(.semibold))
                            .foregroundStyle(.tertiary)
                    }
                    .padding(.horizontal, 16)
                    .padding(.vertical, 14)
                    .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
            }
            .shioriCardTray(cornerRadius: 18)

            Text("同步会合并设备间的书库和进度；备份用于无损补回缺失记录；离线章节仅保存在本机。")
                .font(.caption2)
                .foregroundStyle(.secondary)
                .padding(.horizontal, 4)
                .padding(.top, 2)
        }
    }

    private func bentoIconCircle(systemName: String, tone: ShioriPastelTone) -> some View {
        ZStack {
            Circle()
                .fill(tone.fill(for: colorScheme))
                .frame(width: 42, height: 42)
            Image(systemName: systemName)
                .font(.system(size: 18, weight: .semibold))
                .foregroundStyle(tone.foreground(for: colorScheme))
        }
    }

    private var readerSummaryTag: String {
        let modeShort: String
        if mangaPrefs.turnAnimationEnabled {
            modeShort = mangaPrefs.turnAnimationStyle == .pageFlip ? "仿真翻页" : "滑动翻页"
        } else {
            switch mangaPrefs.mode {
            case .automatic: modeShort = "智能排版"
            case .rightToLeft: modeShort = "右翻漫画"
            case .leftToRight: modeShort = "左翻漫画"
            case .webtoon: modeShort = "纵向条漫"
            }
        }
        let fontLabel = customFontID.isEmpty ? "默认字体" : "自定义字体"
        return "\(modeShort) · \(fontLabel)"
    }

    private func formattedBytes(_ bytes: Int64) -> String {
        guard bytes > 0 else { return "0 MB" }
        return ByteCountFormatter.string(fromByteCount: bytes, countStyle: .file)
    }

    private var webdavSubtitle: String {
        guard let account = sync.account else { return "跨设备合并书库" }
        return account.endpoint.isJianguoyun ? "坚果云已连接" : "云端已连接"
    }

    private var webdavStatusTag: (text: String, tone: ShioriPastelTone, showDot: Bool) {
        if sync.preview != nil {
            return ("有变更待确认", .amber, true)
        }
        if sync.failed {
            return ("同步需检查", .crimson, true)
        }
        guard let account = sync.account else {
            return ("未连接云端", .slate, false)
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
            return "读取备份异常"
        }
        if let last = backups.items.first(where: { $0.kind == .automatic }) ?? backups.items.first {
            if Calendar.current.isDateInToday(last.date) {
                return "今日 \(last.date.formatted(date: .omitted, time: .shortened)) 自动备份"
            }
            return "\(last.date.formatted(date: .abbreviated, time: .omitted)) 已备份"
        }
        return "暂无自动副本"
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
        .toolbar(.visible, for: .navigationBar)
    }
}
