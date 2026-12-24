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
    @State private var selectedTab: Destination = .library
    @State private var sidebarSelection: Destination? = .library
    @State private var globalSearchNavigation = CommunityGlobalSearchNavigation()

    var body: some View {
        Group {
            if horizontalSizeClass == .regular {
                NavigationSplitView {
                    List(Destination.allCases, id: \.self, selection: $sidebarSelection) { destination in
                        Label(destination.title, systemImage: destination.icon)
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
                ContentUnavailableView(
                    "下载管理",
                    systemImage: "arrow.down.circle",
                    description: Text("M4 将接入离线队列、精准续读与已读副本勾选清理。")
                )
                .navigationTitle("下载")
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

    private var appVersion: String {
        let short = Bundle.main.infoDictionary?["CFBundleShortVersionString"] as? String ?? "0.1"
        let build = Bundle.main.infoDictionary?["CFBundleVersion"] as? String ?? "1"
        return "\(short) (\(build))"
    }

    private var storageStatus: String {
        (try? CommunityAppStorage.root().lastPathComponent) ?? "不可用"
    }

    var body: some View {
        Form {
            Section {
                Toggle("启动时检查书架更新", isOn: $checksLibraryOnLaunch)
                    .onChange(of: checksLibraryOnLaunch) { _, enabled in
                        if !enabled { libraryUpdates.cancelStartupCheck() }
                    }
            } header: {
                Text("书库更新")
            } footer: {
                Text("开启后，每天最多在后台自动检查一次已收藏作品的新章节，不自动下载也不标记已读。")
            }

            Section("阅读器") {
                NavigationLink {
                    MobileReaderSettingsView(scope: .global)
                } label: {
                    Label("阅读与排版设置", systemImage: "book.pages")
                }
            }

            Section("应用信息") {
                LabeledContent("名称", value: CommunityAppIdentity.displayName)
                LabeledContent("标识", value: CommunityAppIdentity.bundleIdentifier)
                LabeledContent("版本", value: appVersion)
                LabeledContent("共享存储目录", value: storageStatus)
            }

            Section("功能进度") {
                LabeledContent("M1 共享核与 CI 骨架", value: "已完成")
                LabeledContent("M2 书库 / 社区图源 / 登录与文库验证", value: "已完成")
                LabeledContent("M3 原生阅读器（漫画 / 条漫 / 小说）", value: "已完成")
                LabeledContent("M4 离线下载清理与 .aib 备份互通", value: "待接入")
            }
        }
        .navigationTitle("设置")
    }
}
