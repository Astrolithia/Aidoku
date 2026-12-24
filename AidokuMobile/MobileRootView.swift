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
    @State private var searchText = ""

    var body: some View {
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

    @ViewBuilder
    private func destinationView(for destination: Destination) -> some View {
        switch destination {
        case .library:
            NavigationStack {
                MobilePlaceholderScreen(
                    title: "书库",
                    symbol: "books.vertical",
                    description: "M2 将接入与 AidokuMac 同源的书库、分类、更新检查与离线续读。"
                )
            }
        case .browse:
            NavigationStack {
                MobilePlaceholderScreen(
                    title: "浏览",
                    symbol: "globe",
                    description: "M2 将接入社区图源目录、.aix 安装以及再漫画 / 拷贝 / Zero / 文库登录态。"
                )
            }
        case .downloads:
            NavigationStack {
                MobilePlaceholderScreen(
                    title: "下载",
                    symbol: "arrow.down.circle",
                    description: "M4 将接入离线队列、精准续读与已读副本勾选清理。"
                )
            }
        case .search:
            NavigationStack {
                MobilePlaceholderScreen(
                    title: "搜索",
                    symbol: "magnifyingglass",
                    description: "M2 将接入跨图源全局搜索与详情直达跳转。"
                )
                .searchable(text: $searchText, prompt: "搜索已安装图源")
            }
        case .settings:
            NavigationStack {
                MobileSettingsPlaceholderView()
            }
        }
    }
}

private struct MobilePlaceholderScreen: View {
    let title: String
    let symbol: String
    let description: String

    var body: some View {
        ContentUnavailableView {
            Label(title, systemImage: symbol)
        } description: {
            Text(description)
        }
        .navigationTitle(title)
    }
}

private struct MobileSettingsPlaceholderView: View {
    private var appVersion: String {
        let short = Bundle.main.infoDictionary?["CFBundleShortVersionString"] as? String ?? "0.1"
        let build = Bundle.main.infoDictionary?["CFBundleVersion"] as? String ?? "1"
        return "\(short) (\(build))"
    }

    private var storageStatus: String {
        (try? CommunityAppStorage.root().lastPathComponent) ?? "不可用"
    }

    var body: some View {
        List {
            Section("应用信息") {
                LabeledContent("名称", value: CommunityAppIdentity.displayName)
                LabeledContent("标识", value: CommunityAppIdentity.bundleIdentifier)
                LabeledContent("版本", value: appVersion)
                LabeledContent("共享存储目录", value: storageStatus)
            }

            Section("AidokuShared 共享核状态") {
                LabeledContent("支持登录源策略", value: "再漫画 · 拷贝 · Zero · 文库")
                LabeledContent("文库源标识", value: CommunityWenkuLogin.sourceID)
                LabeledContent("阅读缓存档位", value: "\(CommunityReaderCacheLimit.allCases.count) 档")
                LabeledContent("备份格式", value: "统一 .aib（与 AidokuMac 互通）")
            }
        }
        .navigationTitle("设置")
    }
}
