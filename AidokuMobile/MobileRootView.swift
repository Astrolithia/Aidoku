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
            case .browse: "globe"
            case .downloads: "arrow.down.circle"
            case .settings: "gearshape"
            case .search: "magnifyingglass"
            }
        }
    }

    @Environment(\.horizontalSizeClass) private var horizontalSizeClass
    @ObservedObject private var sync = WebDAVSync.shared
    @State private var selectedTab: Destination = .library
    @State private var sidebarSelection: Destination? = .library
    @State private var globalSearchNavigation = CommunityGlobalSearchNavigation()

    var body: some View {
        Group {
            if horizontalSizeClass == .regular {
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
                    }
                    Tab(Destination.browse.title, systemImage: Destination.browse.icon, value: .browse) {
                        destinationView(for: .browse)
                    }
                    Tab(Destination.downloads.title, systemImage: Destination.downloads.icon, value: .downloads) {
                        destinationView(for: .downloads)
                    }
                    Tab(Destination.settings.title, systemImage: Destination.settings.icon, value: .settings) {
                        destinationView(for: .settings)
                    }
                    .badge(sync.preview == nil ? 0 : 1)
                    Tab(Destination.search.title, systemImage: Destination.search.icon, value: .search, role: .search) {
                        destinationView(for: .search)
                    }
                }
            }
        }
        .environment(globalSearchNavigation)
        .onChange(of: globalSearchNavigation.pending?.id) { _, id in
            guard id != nil else { return }
            selectedTab = .search
            sidebarSelection = .search
        }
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
                MobileGlobalSearchView()
            }
        case .settings:
            NavigationStack {
                MobileSettingsView()
            }
        }
    }
}

private struct MobileSettingsView: View {
    @EnvironmentObject private var libraryUpdates: CommunityLibraryUpdates
    @AppStorage(CommunityLibraryStartupCheck.enabledKey) private var checksLibraryOnLaunch = false

    @AppStorage("library.community.sortOrder") private var order = CommunityLibraryQuery.Order.recentRead
    @ObservedObject private var backups = CommunityLocalBackups.shared
    @EnvironmentObject private var downloads: CommunityDownloads

    var body: some View {
        Form {
            Section("阅读") {
                NavigationLink {
                    MobileReaderSettingsView(scope: .global)
                } label: {
                    Label("漫画与小说排版", systemImage: "book.pages")
                }
            }
            Section {
                Picker("书库排序", selection: $order) {
                    ForEach(CommunityLibraryQuery.Order.allCases, id: \.self) { Text($0.title).tag($0) }
                }
                Toggle("启动时检查新章", isOn: $checksLibraryOnLaunch)
                    .onChange(of: checksLibraryOnLaunch) { _, enabled in
                        if !enabled { libraryUpdates.cancelStartupCheck() }
                    }
            } header: { Text("书库") } footer: {
                Text("每天启动时最多检查一次已收藏作品，不自动下载或标记已读。")
            }
            Section("下载与存储") {
                NavigationLink { MobileDownloadsView() } label: {
                    Label("离线章节与清理（\(downloads.entries.count) 话）", systemImage: "arrow.down.circle")
                }
            }
            Section {
                NavigationLink { WebDAVSettingsView() } label: {
                    Label("WebDAV 同步", systemImage: "arrow.triangle.2.circlepath.icloud")
                }
                CommunitySyncStatusRows()
                NavigationLink { MobileBackupView() } label: {
                    Label("备份与恢复（.aib）", systemImage: "externaldrive.badge.timemachine")
                }
                if let error = backups.listError {
                    Text(error).foregroundStyle(.red)
                } else {
                    let last = backups.items.first { $0.kind == .automatic }
                    LabeledContent("上次本机备份", value: last?.date.formatted(date: .abbreviated, time: .shortened) ?? "暂无副本")
                }
            } header: { Text("数据与同步") } footer: {
                Text("同步会合并设备间的书库和进度。备份用于补回缺失记录，不覆盖已有内容。离线章节只在本机保存。")
            }
            CommunityAboutSection()
        }
        .task { await backups.refresh() }
        .navigationTitle("设置")
    }
}
