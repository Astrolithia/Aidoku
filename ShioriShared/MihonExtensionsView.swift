import Foundation
import SwiftUI
import UniformTypeIdentifiers

private nonisolated final class MihonIconMemoryCache: @unchecked Sendable {
    static let shared = MihonIconMemoryCache()
    private let cache = NSCache<NSString, NSData>()

    private init() {
        cache.countLimit = 400
        cache.totalCostLimit = 24 * 1024 * 1024
    }

    func data(for key: String) -> Data? {
        cache.object(forKey: key as NSString) as Data?
    }

    func insert(_ data: Data, for key: String) {
        cache.setObject(data as NSData, forKey: key as NSString, cost: data.count)
    }
}

private struct MihonRemoteIconView: View {
    let iconPath: String
    let size: CGFloat
    let client: MihonExtensionClient?

    @State private var loadedData: Data?

    var body: some View {
        let shape = RoundedRectangle(cornerRadius: max(8, size * 0.23), style: .continuous)
        Group {
            if let data = loadedData, let platformImg = ReaderPlatformImage(imageData: data) {
                Image(platformImage: platformImg)
                    .resizable()
                    .scaledToFit()
            } else {
                shape
                    .fill(Color.secondary.opacity(0.12))
                    .overlay {
                        Image(systemName: "puzzlepiece.extension")
                            .font(.system(size: size * 0.42, weight: .medium))
                            .foregroundStyle(.secondary)
                    }
            }
        }
        .frame(width: size, height: size)
        .clipShape(shape)
        .accessibilityHidden(true)
        .task(id: "\(client?.origin.host ?? ""):\(iconPath)") {
            guard !iconPath.isEmpty, let client else {
                loadedData = nil
                return
            }
            let cacheKey = "\(client.origin.scheme)://\(client.origin.host):\(client.origin.port)|\(iconPath)"
            if let hit = MihonIconMemoryCache.shared.data(for: cacheKey) {
                loadedData = hit
                return
            }
            if let fetched = try? await client.fetchIconData(iconPath: iconPath),
               MihonSourceStore.isValidImageData(fetched) {
                MihonIconMemoryCache.shared.insert(fetched, for: cacheKey)
                loadedData = fetched
            }
        }
    }
}

/// Native dual-platform Mihon extension marketplace, repository manager, `.apk` uploader,
/// and runtime connection/managed-server controller.
struct MihonExtensionsView: View {
    private enum SectionTab: String, CaseIterable, Identifiable {
        case extensions
        case sources
        case runtime

        var id: String { rawValue }

        var title: String {
            switch self {
            case .extensions: "扩展市场"
            case .sources: "已装图源"
            case .runtime: "运行时与仓库"
            }
        }

        var systemImage: String {
            switch self {
            case .extensions: "puzzlepiece.extension"
            case .sources: "globe"
            case .runtime: "server.rack"
            }
        }
    }

    private typealias LanguageBucket = MihonExtensionMarket.LanguageBucket
    private typealias InstallScope = MihonExtensionMarket.InstallScope

    var embedded: Bool = false
    var isEmbeddedActive: Bool = true
    var externalSearchQuery: String = ""
    var onOpenInstalledSource: ((String) -> Void)? = nil

    @Environment(\.dismiss) private var dismiss
    @Environment(\.colorScheme) private var colorScheme
    @EnvironmentObject private var library: CommunityLibrary
    @EnvironmentObject private var coverOverrides: CommunityCoverOverrides

#if os(macOS)
    @State private var managedRuntime = MihonManagedRuntime.shared
    @State private var portText = ""
    @FocusState private var searchFocused: Bool
#endif

    @State private var activeTab: SectionTab = .extensions
    @State private var selectedLanguage: LanguageBucket = .chinese
    @State private var hasPickedInitialLanguage = false
    @State private var installScope: InstallScope = .all
    @State private var includeNSFW = false
    @State private var marketQuery = ""
    @State private var sourceQuery = ""
    @State private var confirmRestore = false
    @State private var isUploading = false
    @State private var syncScope: MihonSourceStore.SyncLanguageScope = MihonSourceStore.currentSyncLanguageScope()

    // Connection Form State
    @State private var serverAddress = "http://127.0.0.1:4567"
    @State private var username = ""
    @State private var password = ""
    @State private var repoInput = ""

    // Live Runtime State
    private let connections = SuwayomiConnections.shared
    private var activeClient: MihonExtensionClient? { connections.runtime }
    @State private var savedLogin: SuwayomiConnections.Login?
    @State private var rememberRuntime = true
    private var connectionBusy: Bool {
        isSavingConnection || isRefreshing || isSyncingSources || !busyPkgNames.isEmpty || isUpdatingAll || isAddingRepo || removingRepoURL != nil || isUploading || isImportingAPK
    }
    private var connectionLabel: String {
        if isRefreshing { return "同步中" }
        if connections.status == .unknown { return activeClient == nil ? "未连接" : "待验证" }
        return connections.status.rawValue
    }

    @State private var pendingRemoval: ServerRemoval?

    private struct ServerRemoval {
        let item: MihonExtensionClient.ExtensionItem
        let connection: UUID
        let message: String
    }

    private func requestRemoval(_ item: MihonExtensionClient.ExtensionItem) {
        guard let client = activeClient else { return }
        let installed = extensions.filter(\.installed)
        let names = liveSources.filter {
            MihonSourceStore.matchExtension(for: $0, in: installed)?.pkgName == item.pkgName
        }.map(\.displayName)
        let impact = names.isEmpty ? "此扩展提供的全部图源" : names.joined(separator: "、")
        pendingRemoval = ServerRemoval(
            item: item, connection: client.connectionID,
            message: "服务器：\(client.root.absoluteString)\n将卸载「\(item.name)」及其所有语言版本。\n受影响的图源：\(impact)。使用该服务器的其他设备也将无法使用这些图源。若只想从本机移除，请在浏览页操作。"
        )
    }
    @State private var aboutServer: MihonExtensionClient.ServerAbout?
    @State private var repositories: [MihonExtensionClient.Repository] = []
    @State private var extensions: [MihonExtensionClient.ExtensionItem] = []
    @State private var liveSources: [MihonExtensionClient.SourceItem] = []
    @State private var cachedSourceIDs: Set<String> = []

    // Progress & Feedback State
    @State private var isRefreshing = false
    @State private var isSavingConnection = false
    @State private var isSyncingSources = false
    @State private var isAddingRepo = false
    @State private var removingRepoURL: String?
    @State private var busyPkgNames: Set<String> = []
    @State private var isUpdatingAll = false
    @State private var isImportingAPK = false
    @State private var showsBackupImportSheet = false
    @State private var errorMessage: String?
    @State private var noticeMessage: String?
    @State private var preferencesTarget: MihonSourcePreferencesSheet?

    private static var apkContentTypes: [UTType] {
        var types: [UTType] = []
        if let apk = UTType("com.android.package-archive") {
            types.append(apk)
        }
        if let byExt = UTType(filenameExtension: "apk"), !types.contains(byExt) {
            types.append(byExt)
        }
        types.append(.zip)
        types.append(.data)
        return types
    }

    private var updatableExtensions: [MihonExtensionClient.ExtensionItem] {
        extensions.filter { $0.installed && $0.hasUpdate }
    }

    private var hasKeiyoushiRepo: Bool {
        repositories.contains { MihonExtensionClient.isKeiyoushiRepository($0.indexUrl) }
    }

    private var extensionMarket: MihonExtensionMarket {
        MihonExtensionMarket(
            extensions: activeTab == .extensions ? extensions : [],
            query: marketQuery, language: selectedLanguage, includeNSFW: includeNSFW
        )
    }

    private var sourceEmptyTitle: String {
        if activeClient == nil { return "尚未连接 Mihon 运行时" }
        if connections.needsAttention { return connectionLabel }
        if isRefreshing { return "正在获取图源…" }
        return liveSources.isEmpty ? "暂无已装 Mihon 图源" : "没有匹配的已装图源"
    }

    private var sourceEmptyHint: String {
        if activeClient == nil { return "请先在「运行时与仓库」连接服务器。" }
        if connections.needsAttention { return "请检查连接或重试图源同步。" }
        if isRefreshing { return "" }
        return liveSources.isEmpty ? "请在扩展市场安装扩展，或导入本地 .apk。" : "请更换关键词或清空搜索。"
    }

    private func tabTitle(_ tab: SectionTab) -> String {
        switch tab {
        case .extensions where !updatableExtensions.isEmpty:
            return "\(tab.title) (\(updatableExtensions.count))"
        case .sources where !liveSources.isEmpty:
            return "\(tab.title) (\(filteredLiveSources.count))"
        default: return tab.title
        }
    }

    private var filteredLiveSources: [MihonExtensionClient.SourceItem] {
        let trimmed = sourceQuery.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return liveSources }
        return liveSources.filter { src in
            src.name.localizedStandardContains(trimmed)
                || src.displayName.localizedStandardContains(trimmed)
                || src.lang.localizedStandardContains(trimmed)
                || src.id.localizedStandardContains(trimmed)
        }
    }

    var body: some View {
        Group {
#if os(macOS)
            macOSContainer
#else
            iOSContainer
#endif
        }
        .alert("从服务器卸载扩展？", isPresented: Binding(
            get: { pendingRemoval != nil }, set: { if !$0 { pendingRemoval = nil } }
        ), presenting: pendingRemoval) { removal in
            Button("取消", role: .cancel) {}
            Button("从服务器卸载", role: .destructive) {
                Task { await performExtensionAction(removal.item, action: .uninstall(removal.connection)) }
            }
        } message: { removal in
            Text(removal.message)
        }
        .alert("恢复本机移除的图源？", isPresented: $confirmRestore) {
            Button("取消", role: .cancel) {}
            Button("恢复图源") { Task { await syncSourcesNow(resetExclusions: true) } }
        } message: {
            Text("将清除本机的图源移除记录，并按当前语言范围重新同步。不会在服务器上安装或卸载扩展。")
        }
        .fileImporter(
            isPresented: $isImportingAPK,
            allowedContentTypes: Self.apkContentTypes,
            allowsMultipleSelection: false
        ) { result in
            switch result {
            case .success(let urls):
                if let first = urls.first {
                    Task { await uploadLocalAPK(first) }
                }
            case .failure(let error):
                errorMessage = "读取本地 .apk 文件失败：\(error.localizedDescription)"
            }
        }
        .sheet(item: $preferencesTarget) { sheet in
            sheet
        }
        .sheet(isPresented: $showsBackupImportSheet) {
            MihonBackupRestoreSheet { syncedRepos in
                repositories = syncedRepos
                Task { await refreshRuntimeData(syncToBrowse: false) }
            }
        }
        .task {
            await initializeAndLoad()
        }
    }

    // MARK: - macOS Native Liquid Glass Layout

#if os(macOS)
    private var macOSContainer: some View {
        let market = extensionMarket
        return VStack(alignment: .leading, spacing: 0) {
            macOSHeader
                .padding(.horizontal, 22)
                .padding(.top, 18)
                .padding(.bottom, 14)

            macOSTopControlBar(market: market)
                .padding(.horizontal, 22)
                .padding(.bottom, 12)

            if let errorMessage {
                macOSBanner(errorMessage, isError: true)
                    .padding(.horizontal, 22)
                    .padding(.bottom, 12)
            } else if let noticeMessage {
                macOSBanner(noticeMessage, isError: false)
                    .padding(.horizontal, 22)
                    .padding(.bottom, 12)
            }

            Group {
                switch activeTab {
                case .extensions:
                    macOSExtensionsTab(market: market)
                case .sources:
                    macOSSourcesTab
                case .runtime:
                    macOSRuntimeTab
                }
            }
            .padding(.horizontal, 22)
            .frame(maxWidth: .infinity, maxHeight: .infinity)

            macOSFooter
                .padding(.top, 12)
        }
        .background(ShioriMacPalette.canvas(for: colorScheme))
        .frame(minWidth: 740, idealWidth: 830, minHeight: 580, idealHeight: 680)
    }

    private var macOSHeader: some View {
        ZStack {
            VStack(spacing: 2) {
                Text("Mihon 图源扩展")
                    .font(.headline)
                    .accessibilityAddTraits(.isHeader)
                if let aboutServer {
                    Text(connections.status == .syncFailed ? "已连接 \(aboutServer.name) \(aboutServer.version) · 图源同步失败" : "已连接 \(aboutServer.name) \(aboutServer.version) · \(liveSources.count.formatted()) 个活跃图源")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                } else {
                    Text("连接或启动 Mihon 运行时后即可安装 .apk 图源并直接融入「浏览 / 书库 / 下载」")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }
            }

            HStack {
                Button {
                    dismiss()
                } label: {
                    Image(systemName: "xmark")
                        .shioriMacGlassCircle()
                }
                .buttonStyle(.plain)
                .keyboardShortcut(.cancelAction)
                .accessibilityLabel("关闭")
                .help("关闭 Mihon 图源管理（Esc）")

                Spacer()

                GlassEffectContainer(spacing: 8) {
                    HStack(spacing: 8) {
                        ShioriMacGlassTag(text: connectionLabel, systemImage: connections.status == .ready ? "checkmark.circle.fill" : "bolt.slash", tone: connections.status == .ready ? .teal : .amber, size: .regular)
                            .fixedSize(horizontal: true, vertical: false)

                        Button {
                            Task { await refreshRuntimeData(syncToBrowse: true) }
                        } label: {
                            Group {
                                if isRefreshing || isSyncingSources {
                                    ProgressView().controlSize(.small)
                                } else {
                                    Image(systemName: "arrow.clockwise")
                                }
                            }
                            .shioriMacGlassCircle()
                        }
                        .buttonStyle(.plain)
                        .disabled(connectionBusy || activeClient == nil)
                        .accessibilityLabel("刷新并同步图源")
                        .help("刷新扩展列表并将已装图源同步到 Shiori 浏览页")
                    }
                }
            }
        }
    }

    private func macOSTopControlBar(market: MihonExtensionMarket) -> some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack(spacing: 10) {
                GlassEffectContainer(spacing: 8) {
                    HStack(spacing: 8) {
                        ForEach(SectionTab.allCases) { tab in
                            let selected = activeTab == tab
                            let title = tabTitle(tab)
                            Button {
                                activeTab = tab
                            } label: {
                                Label(title, systemImage: tab.systemImage)
                                    .shioriMacGlassPill(selected ? .prominent : .regular)
                                    .fixedSize(horizontal: true, vertical: false)
                            }
                            .buttonStyle(.plain)
                            .accessibilityAddTraits(selected ? .isSelected : [])
                        }
                    }
                }
                .fixedSize(horizontal: true, vertical: false)
                .layoutPriority(1)

                Spacer(minLength: 8)

                if activeTab != .runtime {
                    ShioriMacGlassSearchBar(
                        prompt: activeTab == .extensions ? "搜索 Mihon 扩展名称或包名" : "搜索已装图源名称或 ID",
                        text: activeTab == .sources ? $sourceQuery : $marketQuery,
                        isFocused: $searchFocused
                    )
                    .frame(minWidth: 180, maxWidth: 250)
                }
            }

            if activeTab == .extensions && aboutServer != nil {
                ScrollView(.horizontal, showsIndicators: false) {
                    GlassEffectContainer(spacing: 8) {
                        HStack(spacing: 8) {
                            ForEach(InstallScope.allCases) { scope in
                                let selected = installScope == scope
                                let title = scope == .installed ? "已装" : scope.title
                                let label = "\(title) (\(market.count(in: scope).formatted()))"
                                Button {
                                    installScope = scope
                                } label: {
                                    Text(label)
                                        .shioriMacGlassPill(selected ? .prominent : .regular)
                                }
                                .buttonStyle(.plain)
                            }

                            if installScope == .all {
                                ForEach(LanguageBucket.allCases) { bucket in
                                    let selected = selectedLanguage == bucket
                                    Button {
                                        selectedLanguage = bucket
                                    } label: {
                                        Text(bucket.title)
                                            .shioriMacGlassPill(selected ? .tinted : .regular)
                                    }
                                    .buttonStyle(.plain)
                                }
                            }

                            Button {
                                includeNSFW.toggle()
                            } label: {
                                Label("18+", systemImage: includeNSFW ? "checkmark.circle.fill" : "circle")
                                    .shioriMacGlassPill(includeNSFW ? .tinted : .regular)
                            }
                            .buttonStyle(.plain)
                        }
                        .padding(.vertical, 2)
                    }
                }
            }
        }
    }

    private func macOSBanner(_ message: String, isError: Bool) -> some View {
        HStack(spacing: 8) {
            Image(systemName: isError ? "exclamationmark.triangle.fill" : "info.circle.fill")
                .foregroundStyle(isError ? .red : .secondary)
            Text(message)
                .font(ShioriMacGlass.controlFont(weight: .regular))
                .foregroundStyle(isError ? .red : .primary)
            Spacer(minLength: 8)
            Button {
                errorMessage = nil
                noticeMessage = nil
            } label: {
                Image(systemName: "xmark")
                    .font(.caption.weight(.bold))
                    .foregroundStyle(.secondary)
                    .frame(minWidth: 24, minHeight: 24)
                    .contentShape(Circle())
            }
            .buttonStyle(.plain)
            .accessibilityLabel("关闭提示")
        }
        .padding(.horizontal, 14)
        .padding(.vertical, 9)
        .shioriMacGlassPanel(
            cornerRadius: 12,
            tint: isError ? .red.opacity(0.16) : nil,
            fallbackBorder: isError ? .red.opacity(0.45) : nil
        )
    }

    @ViewBuilder
    private func macOSExtensionsTab(market: MihonExtensionMarket) -> some View {
        let boxShape = RoundedRectangle(cornerRadius: 16, style: .continuous)
        if aboutServer == nil || (connections.status == .syncFailed && extensions.isEmpty) {
            VStack(spacing: 14) {
                Image(systemName: "server.rack")
                    .font(.system(size: 30, weight: .medium))
                    .foregroundStyle(.secondary)
                Text(isRefreshing ? "正在连接 Mihon 运行时…" : sourceEmptyTitle)
                    .font(.headline)
                Text("可在「运行时与仓库」一键启动 macOS 本机托管运行时，或连接自建 HTTPS Suwayomi 实例。")
                    .font(ShioriMacGlass.controlFont(weight: .regular))
                    .foregroundStyle(.secondary)
                    .multilineTextAlignment(.center)
                    .frame(maxWidth: 440)
                GlassEffectContainer(spacing: 10) {
                    HStack(spacing: 10) {
                        Button {
                            activeTab = .runtime
                        } label: {
                            Label("配置运行时", systemImage: "gearshape")
                                .shioriMacGlassPill(.prominent)
                        }
                        .buttonStyle(.plain)

                        if managedRuntime.isReadyToLaunch {
                            Button {
                                Task { await startManagedMacRuntime() }
                            } label: {
                                Label(managedRuntime.isStarting ? "正在启动…" : "启动本机运行时", systemImage: "play.fill")
                                    .shioriMacGlassPill(.regular)
                            }
                            .buttonStyle(.plain)
                            .disabled(managedRuntime.isStarting)
                        }
                    }
                }
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)
            .background(ShioriMacPalette.cardSurface(for: colorScheme), in: boxShape)
            .overlay { boxShape.strokeBorder(ShioriMacPalette.cardBorder(for: colorScheme), lineWidth: 0.75) }
        } else if extensions.isEmpty && repositories.isEmpty && !isRefreshing {
            VStack(spacing: 14) {
                Image(systemName: "shippingbox")
                    .font(.system(size: 30, weight: .medium))
                    .foregroundStyle(.secondary)
                Text("尚未添加 Mihon 扩展仓库")
                    .font(.headline)
                Text("添加扩展仓库（如 Keiyoushi 社区仓库）或直接导入本地 .apk 插件包后，即可一键安装海量漫画图源。")
                    .font(ShioriMacGlass.controlFont(weight: .regular))
                    .foregroundStyle(.secondary)
                    .multilineTextAlignment(.center)
                    .frame(maxWidth: 460)
                GlassEffectContainer(spacing: 10) {
                    HStack(spacing: 10) {
                        Button {
                            Task { await addRepository(url: MihonRuntimeConfig.keiyoushiRepoURL) }
                        } label: {
                            Label(isAddingRepo ? "正在添加…" : "一键添加 Keiyoushi 仓库", systemImage: "sparkles")
                                .shioriMacGlassPill(.prominent)
                        }
                        .buttonStyle(.plain)
                        .disabled(isAddingRepo)

                        Button {
                            isImportingAPK = true
                        } label: {
                            Label("导入本地 .apk…", systemImage: "square.and.arrow.down")
                                .shioriMacGlassPill(.regular)
                        }
                        .buttonStyle(.plain)
                    }
                }
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)
            .background(ShioriMacPalette.cardSurface(for: colorScheme), in: boxShape)
            .overlay { boxShape.strokeBorder(ShioriMacPalette.cardBorder(for: colorScheme), lineWidth: 0.75) }
        } else if isRefreshing && extensions.isEmpty {
            ProgressView("正在同步 Mihon 扩展目录…")
                .frame(maxWidth: .infinity, maxHeight: .infinity)
        } else {
            let list = market.sortedItems(in: installScope)
            if list.isEmpty {
                VStack(spacing: 12) {
                    Image(systemName: "magnifyingglass")
                        .font(.system(size: 28))
                        .foregroundStyle(.secondary)
                    Text("当前筛选条件下没有匹配的 Mihon 扩展")
                        .font(.headline)
                    GlassEffectContainer(spacing: 8) {
                        HStack(spacing: 8) {
                            if selectedLanguage != .all || installScope != .all {
                                Button {
                                    installScope = .all
                                    selectedLanguage = .all
                                } label: {
                                    Text("查看全部语言")
                                        .shioriMacGlassPill(.regular)
                                }
                                .buttonStyle(.plain)
                            }
                            if !includeNSFW {
                                Button {
                                    includeNSFW = true
                                } label: {
                                    Text("显示 18+ 扩展")
                                        .shioriMacGlassPill(.regular)
                                }
                                .buttonStyle(.plain)
                            }
                        }
                    }
                }
                .frame(maxWidth: .infinity, maxHeight: .infinity)
                .background(ShioriMacPalette.cardSurface(for: colorScheme), in: boxShape)
                .overlay { boxShape.strokeBorder(ShioriMacPalette.cardBorder(for: colorScheme), lineWidth: 0.75) }
            } else {
                ScrollView {
                    LazyVStack(spacing: 0) {
                        ForEach(Array(list.enumerated()), id: \.element.id) { index, item in
                            macOSExtensionRow(item)
                            if index < list.count - 1 {
                                Divider().padding(.leading, 70)
                            }
                        }
                    }
                }
                .background(ShioriMacPalette.cardSurface(for: colorScheme), in: boxShape)
                .clipShape(boxShape)
                .overlay { boxShape.strokeBorder(ShioriMacPalette.cardBorder(for: colorScheme), lineWidth: 0.75) }
            }
        }
    }

    private func macOSExtensionRow(_ item: MihonExtensionClient.ExtensionItem) -> some View {
        let isWorking = busyPkgNames.contains(item.pkgName)
        return HStack(spacing: 14) {
            MihonRemoteIconView(iconPath: item.iconUrl, size: 42, client: activeClient)

            VStack(alignment: .leading, spacing: 5) {
                HStack(spacing: 6) {
                    Text(item.name)
                        .font(.system(size: 14, weight: .semibold))
                        .lineLimit(1)

                    GlassEffectContainer(spacing: 6) {
                        HStack(spacing: 6) {
                            ShioriMacGlassTag(text: "v\(item.versionName)", size: .compact)
                            ShioriMacGlassTag(text: localizedLang(item.lang), tone: .sky, size: .compact)
                            if item.isNsfw {
                                ShioriMacGlassTag(text: "18+", tone: .rose, size: .compact)
                            }
                            if item.obsolete {
                                ShioriMacGlassTag(text: "已停更", tone: .amber, size: .compact)
                            }
                        }
                    }
                }

                Text(item.pkgName)
                    .font(.system(size: 11.5, design: .monospaced))
                    .foregroundStyle(.tertiary)
                    .lineLimit(1)
            }

            Spacer(minLength: 8)

            GlassEffectContainer(spacing: 8) {
                HStack(spacing: 8) {
                    if isWorking {
                        HStack(spacing: 6) {
                            ProgressView().controlSize(.small)
                            Text("处理中…")
                        }
                        .shioriMacGlassPill(.tinted, minWidth: 96)
                        .fixedSize(horizontal: true, vertical: false)
                    } else if item.installed {
                        if item.hasUpdate {
                            Button {
                                Task { await performExtensionAction(item, action: .update) }
                            } label: {
                                Text("更新")
                                    .shioriMacGlassPill(.prominent, minWidth: 76)
                                    .fixedSize(horizontal: true, vertical: false)
                            }
                            .buttonStyle(.plain)
                        } else {
                            ShioriMacGlassTag(text: "已安装", systemImage: "checkmark", tone: .teal, size: .regular)
                                .fixedSize(horizontal: true, vertical: false)
                        }

                        Button {
                            requestRemoval(item)
                        } label: {
                            Text("从服务器卸载…")
                                .shioriMacGlassPill(.regular)
                                .fixedSize(horizontal: true, vertical: false)
                        }
                        .buttonStyle(.plain)
                    } else {
                        Button {
                            Task { await performExtensionAction(item, action: .install) }
                        } label: {
                            Text("安装")
                                .shioriMacGlassPill(.regular, minWidth: 82)
                                .fixedSize(horizontal: true, vertical: false)
                        }
                        .buttonStyle(.plain)
                    }
                }
            }
            .fixedSize(horizontal: true, vertical: false)
            .layoutPriority(1)
        }
        .padding(.horizontal, 16)
        .padding(.vertical, 12)
        .disabled(connectionBusy || aboutServer == nil)
    }

    @ViewBuilder
    private var macOSSourcesTab: some View {
        let boxShape = RoundedRectangle(cornerRadius: 16, style: .continuous)
        VStack(alignment: .leading, spacing: 10) {
            HStack(spacing: 10) {
                Text("同步范围：")
                    .font(ShioriMacGlass.controlFont(weight: .semibold))
                    .foregroundStyle(.secondary)

                GlassEffectContainer(spacing: 8) {
                    HStack(spacing: 8) {
                        ForEach(MihonSourceStore.SyncLanguageScope.allCases) { scope in
                            let selected = syncScope == scope
                            Button {
                                syncScope = scope
                                MihonSourceStore.setSyncLanguageScope(scope)
                                Task { await syncSourcesNow(resetExclusions: false) }
                            } label: {
                                Text(scope.title)
                                    .shioriMacGlassPill(selected ? .prominent : .regular)
                            }
                            .buttonStyle(.plain)
                        }
                    }
                }
                .disabled(connectionBusy || aboutServer == nil)

                Spacer()

                Button {
                    confirmRestore = true
                } label: {
                    Label(isSyncingSources ? "同步中…" : "恢复已移除图源…", systemImage: "arrow.uturn.backward")
                        .shioriMacGlassPill(.regular)
                }
                .buttonStyle(.plain)
                .disabled(connectionBusy || aboutServer == nil)
            }

            let results = filteredLiveSources
            if results.isEmpty {
                VStack(spacing: 12) {
                    Image(systemName: "globe")
                        .font(.system(size: 28))
                        .foregroundStyle(.secondary)
                    Text(sourceEmptyTitle)
                        .font(.headline)
                    Text(sourceEmptyHint)
                        .font(ShioriMacGlass.controlFont(weight: .regular))
                        .foregroundStyle(.secondary)
                }
                .frame(maxWidth: .infinity, maxHeight: .infinity)
                .background(ShioriMacPalette.cardSurface(for: colorScheme), in: boxShape)
                .overlay { boxShape.strokeBorder(ShioriMacPalette.cardBorder(for: colorScheme), lineWidth: 0.75) }
            } else {
                ScrollView {
                    LazyVStack(spacing: 0) {
                        ForEach(Array(results.enumerated()), id: \.element.id) { index, src in
                            let isSynced = cachedSourceIDs.contains(src.shioriSourceID)
                            HStack(spacing: 14) {
                                MihonRemoteIconView(iconPath: src.iconUrl, size: 40, client: activeClient)

                                VStack(alignment: .leading, spacing: 4) {
                                    HStack(spacing: 6) {
                                        Text(src.name)
                                            .font(.system(size: 14, weight: .semibold))
                                            .lineLimit(1)
                                        GlassEffectContainer(spacing: 6) {
                                            HStack(spacing: 6) {
                                                ShioriMacGlassTag(text: localizedLang(src.lang), tone: .indigo, size: .compact)
                                                if src.isNsfw {
                                                    ShioriMacGlassTag(text: "18+", tone: .rose, size: .compact)
                                                }
                                                if isSynced {
                                                    ShioriMacGlassTag(text: "已融入浏览", tone: .teal, size: .compact)
                                                }
                                            }
                                        }
                                    }
                                    Text(src.baseUrl ?? src.shioriSourceID)
                                        .font(.system(size: 11.5, design: .monospaced))
                                        .foregroundStyle(.tertiary)
                                        .lineLimit(1)
                                }

                                Spacer(minLength: 8)

                                GlassEffectContainer(spacing: 8) {
                                    HStack(spacing: 8) {
                                        if src.isConfigurable {
                                            Button {
                                                preferencesTarget = MihonSourcePreferencesSheet(
                                                    rawSourceID: src.id,
                                                    sourceName: src.displayName
                                                )
                                            } label: {
                                                Label("偏好…", systemImage: "slider.horizontal.3")
                                                    .shioriMacGlassPill(.regular)
                                            }
                                            .buttonStyle(.plain)
                                        }

                                        if isSynced, let onOpenInstalledSource {
                                            Button {
                                                dismiss()
                                                onOpenInstalledSource(src.shioriSourceID)
                                            } label: {
                                                Label("打开", systemImage: "arrow.up.right")
                                                    .shioriMacGlassPill(.prominent)
                                            }
                                            .buttonStyle(.plain)
                                        }
                                    }
                                }
                            }
                            .padding(.horizontal, 16)
                            .padding(.vertical, 12)

                            if index < results.count - 1 {
                                Divider().padding(.leading, 68)
                            }
                        }
                    }
                }
                .background(ShioriMacPalette.cardSurface(for: colorScheme), in: boxShape)
                .clipShape(boxShape)
                .overlay { boxShape.strokeBorder(ShioriMacPalette.cardBorder(for: colorScheme), lineWidth: 0.75) }
            }
        }
    }

    private var macOSRuntimeTab: some View {
        let cardShape = RoundedRectangle(cornerRadius: 16, style: .continuous)
        return ScrollView {
            VStack(alignment: .leading, spacing: 16) {
                // 1. Local Managed Runtime Card (macOS Sandbox-safe)
                VStack(alignment: .leading, spacing: 12) {
                    HStack {
                        Label("macOS 本机托管运行时（沙盒安全隔离）", systemImage: "desktopcomputer")
                            .font(.callout.weight(.semibold))
                        Spacer()
                        ShioriMacGlassTag(
                            text: managedRuntime.loopbackAddress,
                            systemImage: "lock.shield",
                            tone: .indigo,
                            size: .compact
                        )
                    }

                    Text("无需手动配置服务器配置文件或记忆密码：选择托管目录后，Shiori 可一键校验下载官方 Suwayomi-Server \(MihonManagedRuntime.officialReleaseVersion) 核心，自动生成仅绑定 127.0.0.1 的 Basic Auth 隔离配置并写入系统钥匙串。")
                        .font(ShioriMacGlass.controlFont(weight: .regular))
                        .foregroundStyle(.secondary)

                    HStack(spacing: 10) {
                        Text("托管目录：\(managedRuntime.directoryPath ?? "尚未选择")")
                            .font(.system(size: 12, design: .monospaced))
                            .foregroundStyle(managedRuntime.directoryPath == nil ? .tertiary : .secondary)
                            .lineLimit(1)
                            .truncationMode(.middle)
                        Spacer()
                        Text("核心：\(managedRuntime.jarFileName ?? "未就绪")")
                            .font(.system(size: 12, design: .monospaced))
                            .foregroundStyle(managedRuntime.jarFileName == nil ? .tertiary : .secondary)
                            .lineLimit(1)
                    }

                    if managedRuntime.isDownloading {
                        VStack(alignment: .leading, spacing: 6) {
                            ProgressView(value: managedRuntime.downloadProgress ?? 0)
                            Text("正在下载并校验 SHA-256（已接收 \(ByteCountFormatter.string(fromByteCount: managedRuntime.downloadedBytes, countStyle: .file))）…")
                                .font(.caption)
                                .foregroundStyle(.secondary)
                        }
                    }

                    HStack(spacing: 10) {
                        Text("本机端口：")
                            .font(ShioriMacGlass.controlFont(weight: .medium))
                            .foregroundStyle(.secondary)
                        TextField("4567", text: $portText)
                            .textFieldStyle(.plain)
                            .font(ShioriMacGlass.controlFont(weight: .regular))
                            .padding(.horizontal, 12)
                            .frame(width: 90, height: ShioriMacGlass.controlHeight)
                            .shioriMacGlassPanel(cornerRadius: 10)
                            .onSubmit { applyPortInput() }

                        GlassEffectContainer(spacing: 8) {
                            HStack(spacing: 8) {
                                Button {
                                    do {
                                        if try managedRuntime.selectDirectoryInteractively() != nil {
                                            noticeMessage = "已授权托管目录。"
                                        }
                                    } catch {
                                        errorMessage = error.localizedDescription
                                    }
                                } label: {
                                    Label(managedRuntime.directoryPath == nil ? "选择托管目录…" : "更换目录…", systemImage: "folder")
                                        .shioriMacGlassPill(.regular)
                                }
                                .buttonStyle(.plain)

                                if managedRuntime.directoryPath != nil {
                                    Button {
                                        managedRuntime.revealDirectoryInFinder()
                                    } label: {
                                        Text("在 Finder 显示")
                                            .shioriMacGlassPill(.regular)
                                    }
                                    .buttonStyle(.plain)
                                }
                            }
                        }
                    }

                    GlassEffectContainer(spacing: 8) {
                        HStack(spacing: 8) {
                            Button {
                                applyPortInput()
                                Task { await downloadOfficialMacJAR() }
                            } label: {
                                Label(
                                    managedRuntime.isDownloading ? "正在下载…" : "一键下载官方核心 (\(MihonManagedRuntime.officialReleaseVersion))",
                                    systemImage: "arrow.down.circle"
                                )
                                .shioriMacGlassPill(managedRuntime.jarFileName == nil ? .prominent : .regular)
                            }
                            .buttonStyle(.plain)
                            .disabled(managedRuntime.isDownloading || managedRuntime.isStarting)

                            Button {
                                applyPortInput()
                                Task {
                                    do {
                                        if let imported = try await managedRuntime.importLocalJARInteractively() {
                                            await reloadSavedAccountIntoForm()
                                            noticeMessage = "已导入 \(imported) 并生成隔离配置。"
                                        }
                                    } catch {
                                        errorMessage = error.localizedDescription
                                    }
                                }
                            } label: {
                                Label("导入本地 JAR…", systemImage: "doc.badge.plus")
                                    .shioriMacGlassPill(.regular)
                            }
                            .buttonStyle(.plain)
                            .disabled(managedRuntime.isDownloading || managedRuntime.isStarting)

                            Button {
                                applyPortInput()
                                Task { await startManagedMacRuntime() }
                            } label: {
                                Label(
                                    managedRuntime.isStarting ? "正在启动并探测…" : "启动本机运行时",
                                    systemImage: "play.fill"
                                )
                                .shioriMacGlassPill(.prominent)
                            }
                            .buttonStyle(.plain)
                            .disabled(!managedRuntime.isReadyToLaunch || managedRuntime.isStarting || managedRuntime.isDownloading)

                            if managedRuntime.isReadyToLaunch {
                                Button {
                                    applyPortInput()
                                    Task {
                                        do {
                                            if let plist = try await managedRuntime.installLaunchAgentInteractively() {
                                                await reloadSavedAccountIntoForm()
                                                noticeMessage = "已保存 LaunchAgent：\(plist.lastPathComponent)。可执行 launchctl load -w \"\(plist.path)\" 启用开机静默运行。"
                                            }
                                        } catch {
                                            errorMessage = error.localizedDescription
                                        }
                                    }
                                } label: {
                                    Label("开机静默服务…", systemImage: "bolt.badge.clock")
                                        .shioriMacGlassPill(.regular)
                                }
                                .buttonStyle(.plain)
                            }
                        }
                    }
                }
                .padding(16)
                .background(ShioriMacPalette.cardSurface(for: colorScheme), in: cardShape)
                .overlay { cardShape.strokeBorder(ShioriMacPalette.cardBorder(for: colorScheme), lineWidth: 0.75) }

                // 2. Custom / Remote HTTPS Connection Card
                VStack(alignment: .leading, spacing: 12) {
                    Label("连接已有 / 远程 Mihon 运行时（Suwayomi）", systemImage: "network")
                        .font(.callout.weight(.semibold))

                    Text("支持连接本机 `http://127.0.0.1` 或经过 HTTPS 反向代理的远程 Suwayomi-Server。认证凭据保存在系统钥匙串且严禁跨源重定向。")
                        .font(ShioriMacGlass.controlFont(weight: .regular))
                        .foregroundStyle(.secondary)

                    TextField("https://mihon.example.com 或 http://127.0.0.1:4567", text: $serverAddress)
                        .textFieldStyle(.plain)
                        .font(ShioriMacGlass.controlFont(weight: .regular))
                        .padding(.horizontal, 12)
                        .frame(height: ShioriMacGlass.controlHeight)
                        .shioriMacGlassPanel(cornerRadius: 10)

                    HStack(spacing: 10) {
                        TextField("Basic Auth 用户名（无认证可留空）", text: $username)
                            .textFieldStyle(.plain)
                            .font(ShioriMacGlass.controlFont(weight: .regular))
                            .padding(.horizontal, 12)
                            .frame(height: ShioriMacGlass.controlHeight)
                            .shioriMacGlassPanel(cornerRadius: 10)

                        SecureField("Basic Auth 密码（无认证可留空）", text: $password)
                            .textFieldStyle(.plain)
                            .font(ShioriMacGlass.controlFont(weight: .regular))
                            .padding(.horizontal, 12)
                            .frame(height: ShioriMacGlass.controlHeight)
                            .shioriMacGlassPanel(cornerRadius: 10)
                    }

                    runtimeConnectionControls
                }
                .padding(16)
                .background(ShioriMacPalette.cardSurface(for: colorScheme), in: cardShape)
                .overlay { cardShape.strokeBorder(ShioriMacPalette.cardBorder(for: colorScheme), lineWidth: 0.75) }

                // 3. Extension Repositories Management Card
                VStack(alignment: .leading, spacing: 12) {
                    HStack {
                        Label("扩展仓库（Tachimanga / Mihon index.pb & index.min.json）", systemImage: "shippingbox")
                            .font(.callout.weight(.semibold))
                        Spacer()
                        if !hasKeiyoushiRepo && aboutServer != nil {
                            Button {
                                Task { await addRepository(url: MihonRuntimeConfig.keiyoushiRepoURL) }
                            } label: {
                                Label(isAddingRepo ? "添加中…" : "一键添加 Keiyoushi 仓库", systemImage: "sparkles")
                                    .shioriMacGlassPill(.prominent)
                            }
                            .buttonStyle(.plain)
                            .disabled(isAddingRepo)
                        } else if hasKeiyoushiRepo {
                            ShioriMacGlassTag(text: "已启用 Keiyoushi", systemImage: "checkmark", tone: .teal, size: .compact)
                        }
                    }

                    HStack(spacing: 8) {
                        TextField("https://.../index.pb 或 index.min.json", text: $repoInput)
                            .textFieldStyle(.plain)
                            .font(ShioriMacGlass.controlFont(weight: .regular))
                            .padding(.horizontal, 12)
                            .frame(height: ShioriMacGlass.controlHeight)
                            .shioriMacGlassPanel(cornerRadius: 10)
                            .onSubmit {
                                guard !repoInput.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else { return }
                                Task { await addRepository(url: repoInput) }
                            }

                        Button {
                            Task { await addRepository(url: repoInput) }
                        } label: {
                            Label("添加仓库", systemImage: "plus")
                                .shioriMacGlassPill(.regular)
                        }
                        .buttonStyle(.plain)
                        .disabled(aboutServer == nil || isAddingRepo || repoInput.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
                    }

                    if repositories.isEmpty {
                        Text(aboutServer == nil ? "连接运行时后即可查看和管理 Mihon 扩展仓库。" : "当前未配置任何扩展仓库。")
                            .font(ShioriMacGlass.controlFont(weight: .regular))
                            .foregroundStyle(.secondary)
                    } else {
                        VStack(spacing: 8) {
                            ForEach(repositories) { repo in
                                HStack(spacing: 10) {
                                    VStack(alignment: .leading, spacing: 2) {
                                        Text(repo.name.isEmpty ? "扩展仓库" : repo.name)
                                            .font(ShioriMacGlass.controlFont(weight: .semibold))
                                        Text(repo.indexUrl)
                                            .font(.system(size: 11.5, design: .monospaced))
                                            .foregroundStyle(.secondary)
                                            .lineLimit(1)
                                            .truncationMode(.middle)
                                    }
                                    Spacer(minLength: 8)
                                    Button {
                                        Task { await removeRepository(url: repo.indexUrl) }
                                    } label: {
                                        Text(removingRepoURL == repo.indexUrl ? "移除中…" : "移除")
                                            .shioriMacGlassPill(.regular)
                                    }
                                    .buttonStyle(.plain)
                                    .disabled(removingRepoURL != nil)
                                }
                                .padding(.horizontal, 12)
                                .padding(.vertical, 8)
                                .shioriMacGlassPanel(cornerRadius: 12)
                            }
                        }
                    }
                }
                .padding(16)
                .background(ShioriMacPalette.cardSurface(for: colorScheme), in: cardShape)
                .overlay { cardShape.strokeBorder(ShioriMacPalette.cardBorder(for: colorScheme), lineWidth: 0.75) }
            }
            .padding(.bottom, 10)
        }
    }

    private var macOSFooter: some View {
        HStack(spacing: 10) {
            GlassEffectContainer(spacing: 8) {
                HStack(spacing: 8) {
                    Button {
                        isImportingAPK = true
                    } label: {
                        Label("导入本地 .apk…", systemImage: "square.and.arrow.down")
                            .shioriMacGlassPill(.regular)
                    }
                    .buttonStyle(.plain)
                    .disabled(aboutServer == nil || connectionBusy)

                    Button {
                        showsBackupImportSheet = true
                    } label: {
                        Label("导入 Tachimanga / Mihon 备份…", systemImage: "arrow.down.doc")
                            .shioriMacGlassPill(.regular)
                    }
                    .buttonStyle(.plain)

                    if !updatableExtensions.isEmpty {
                        Button {
                            Task { await updateAllExtensions() }
                        } label: {
                            Label(
                                isUpdatingAll ? "正在批量更新…" : "全部更新 (\(updatableExtensions.count))",
                                systemImage: "arrow.down.circle"
                            )
                            .shioriMacGlassPill(.prominent)
                        }
                        .buttonStyle(.plain)
                        .disabled(connectionBusy)
                    }
                }
            }

            Spacer(minLength: 8)

            Text("已缓存至 Shiori 浏览页：\(cachedSourceIDs.count.formatted()) 个图源")
                .font(.caption)
                .foregroundStyle(.secondary)
                .monospacedDigit()
        }
        .padding(.horizontal, 22)
        .padding(.vertical, 12)
        .background(.ultraThinMaterial)
        .overlay(alignment: .top) { Divider() }
    }

    private func applyPortInput() {
        if let parsed = Int(portText.trimmingCharacters(in: .whitespacesAndNewlines)),
           (1024...65535).contains(parsed) {
            managedRuntime.port = parsed
        }
        portText = String(managedRuntime.port)
    }

    private func reloadSavedAccountIntoForm() async {
        savedLogin = try? await connections.savedLogin(for: .runtime)
        if let savedLogin { showAccount(savedLogin.account) }
    }

    private func downloadOfficialMacJAR() async {
        errorMessage = nil
        noticeMessage = nil
        do {
            try await managedRuntime.downloadOfficialJAR()
            await reloadSavedAccountIntoForm()
            if managedRuntime.jarFileName != nil {
                noticeMessage = "官方核心 \(MihonManagedRuntime.officialReleaseVersion) 下载并通过 SHA-256 校验，点击「启动本机运行时」即可运行。"
            }
        } catch is CancellationError {
            return
        } catch {
            errorMessage = error.localizedDescription
        }
    }

    private func startManagedMacRuntime() async {
        errorMessage = nil
        noticeMessage = nil
        do {
            let info = try await managedRuntime.startRuntimeAndWait()
            guard let account = try await MihonRuntimeAccountStore().load() else { return }
            try await useConnection(MihonExtensionClient(account: account), info: info, remember: false, owner: .runtime)
        } catch is CancellationError {
            return
        } catch {
            errorMessage = error.localizedDescription
        }
    }
#endif

    // MARK: - iOS / iPadOS Native Layout

#if !os(macOS)
    private var iOSContainer: some View {
        VStack(spacing: 0) {
            if embedded {
                iOSEmbeddedSubBar
                    .padding(.horizontal, 16)
                    .padding(.top, 4)
                    .padding(.bottom, 6)
            } else {
                ScrollView(.horizontal, showsIndicators: false) {
                    GlassEffectContainer(spacing: 8) {
                        HStack(spacing: 8) {
                            ForEach(SectionTab.allCases) { tab in
                                let title = tabTitle(tab)
                                ShioriSmartPill(title: title, isSelected: activeTab == tab) {
                                    withAnimation(.snappy(duration: 0.2)) { activeTab = tab }
                                }
                            }
                        }
                        .padding(.horizontal, 16)
                    }
                }
                .padding(.vertical, 6)
            }

            if let errorMessage {
                iOSBanner(errorMessage, isError: true)
                    .padding(.horizontal, 16)
                    .padding(.bottom, 6)
            } else if let noticeMessage {
                iOSBanner(noticeMessage, isError: false)
                    .padding(.horizontal, 16)
                    .padding(.bottom, 6)
            }

            switch activeTab {
            case .extensions:
                if embedded {
                    iOSExtensionsTab
                } else {
                    iOSExtensionsTab
                        .searchable(text: $marketQuery, prompt: "搜索 Mihon 扩展名称或包名")
                }
            case .sources:
                if embedded {
                    iOSSourcesTab
                } else {
                    iOSSourcesTab
                        .searchable(text: $sourceQuery, prompt: "搜索已装图源名称或 ID")
                }
            case .runtime:
                iOSRuntimeTab
            }
        }
        .background(ShioriTheme.canvas)
        .modifier(MihonEmbeddedNavigationModifier(embedded: embedded))
        .onChange(of: externalSearchQuery, initial: true) { _, query in
            guard embedded else { return }
            marketQuery = query
            sourceQuery = query
        }
        .toolbar {
            if !embedded {
                ToolbarItemGroup(placement: .topBarTrailing) {
                    Button("导入备份", systemImage: "arrow.down.doc") {
                        showsBackupImportSheet = true
                    }
                    if activeClient != nil {
                        Button("导入 .apk", systemImage: "square.and.arrow.down") {
                            isImportingAPK = true
                        }
                        .disabled(connectionBusy || aboutServer == nil)
                        Button("刷新并同步", systemImage: "arrow.clockwise") {
                            Task { await refreshRuntimeData(syncToBrowse: true) }
                        }
                        .disabled(connectionBusy)
                    }
                }
            }
        }
    }

    private var iOSEmbeddedSubBar: some View {
        HStack(spacing: 8) {
            ScrollView(.horizontal, showsIndicators: false) {
                HStack(spacing: 2) {
                    ForEach(SectionTab.allCases) { tab in
                        let isSelected = activeTab == tab
                        Button {
                            withAnimation(.snappy(duration: 0.2)) { activeTab = tab }
                        } label: {
                            Text(tabTitle(tab))
                                .font(.caption.weight(isSelected ? .semibold : .medium))
                                .monospacedDigit()
                                .lineLimit(1)
                                .foregroundStyle(isSelected ? .primary : .secondary)
                                .padding(.horizontal, 10)
                                .padding(.vertical, 6)
                                .background {
                                    if isSelected {
                                        RoundedRectangle(cornerRadius: 8, style: .continuous)
                                            .fill(Color.primary.opacity(colorScheme == .dark ? 0.16 : 0.10))
                                    }
                                }
                                .contentShape(Rectangle())
                        }
                        .buttonStyle(.plain)
                    }
                }
                .padding(3)
                .background(
                    RoundedRectangle(cornerRadius: 10, style: .continuous)
                        .fill(Color.primary.opacity(colorScheme == .dark ? 0.07 : 0.045))
                )
            }

            HStack(spacing: 4) {
                Menu {
                    Button("导入备份", systemImage: "arrow.down.doc") {
                        showsBackupImportSheet = true
                    }
                    if activeClient != nil {
                        Button("导入 .apk", systemImage: "square.and.arrow.down") {
                            isImportingAPK = true
                        }
                        .disabled(connectionBusy || aboutServer == nil)
                    }
                } label: {
                    Image(systemName: "square.and.arrow.down")
                        .font(.caption.weight(.semibold))
                        .foregroundStyle(.primary)
                        .frame(width: 30, height: 30)
                        .background(Circle().fill(Color.primary.opacity(colorScheme == .dark ? 0.10 : 0.06)))
                }
                .accessibilityLabel("导入 Mihon 备份或扩展包")

                if activeClient != nil {
                    Button {
                        Task { await refreshRuntimeData(syncToBrowse: true) }
                    } label: {
                        Image(systemName: "arrow.clockwise")
                            .font(.caption.weight(.semibold))
                            .foregroundStyle(connectionBusy ? .tertiary : .primary)
                            .frame(width: 30, height: 30)
                            .background(Circle().fill(Color.primary.opacity(colorScheme == .dark ? 0.10 : 0.06)))
                    }
                    .buttonStyle(.plain)
                    .disabled(connectionBusy)
                    .accessibilityLabel("刷新并同步")
                }
            }
        }
    }

    private func iOSBanner(_ text: String, isError: Bool) -> some View {
        HStack(spacing: 8) {
            Image(systemName: isError ? "exclamationmark.triangle.fill" : "checkmark.circle.fill")
                .foregroundStyle(isError ? .red : .green)
            Text(text)
                .font(.footnote)
                .foregroundStyle(isError ? .red : .primary)
            Spacer(minLength: 4)
            Button {
                errorMessage = nil
                noticeMessage = nil
            } label: {
                Image(systemName: "xmark.circle.fill")
                    .foregroundStyle(.secondary)
            }
            .buttonStyle(.plain)
            .accessibilityLabel("关闭提示")
        }
        .padding(12)
        .shioriCardTray(cornerRadius: 14)
    }

    private var iOSExtensionsTab: some View {
        let market = extensionMarket
        return ScrollView {
            VStack(alignment: .leading, spacing: 14) {
                if aboutServer == nil || (connections.status == .syncFailed && extensions.isEmpty) {
                    VStack(spacing: 12) {
                        Image(systemName: "server.rack")
                            .font(.largeTitle)
                            .foregroundStyle(.secondary)
                        Text(isRefreshing ? "正在连接 Mihon 运行时…" : sourceEmptyTitle)
                            .font(.headline)
                        Text("连接你在 Mac 或自建服务器上运行的 HTTPS Suwayomi / Mihon 运行时后，即可在 iPhone 与 iPad 上安装 .apk 扩展并直接融入「浏览 / 书库 / 下载」。")
                            .font(.footnote)
                            .foregroundStyle(.secondary)
                            .multilineTextAlignment(.center)
                        Button("配置运行时连接") {
                            activeTab = .runtime
                        }
                        .buttonStyle(.glassProminent)
                    }
                    .frame(maxWidth: .infinity)
                    .padding(24)
                    .shioriCardTray(cornerRadius: 18)
                } else {
                    ScrollView(.horizontal, showsIndicators: false) {
                        GlassEffectContainer(spacing: 8) {
                            HStack(spacing: 8) {
                                ForEach(InstallScope.allCases) { scope in
                                    let title = market.isSearching
                                        ? "\(scope.title) (\(market.count(in: scope).formatted()))"
                                        : scope.title
                                    ShioriSmartPill(title: title, isSelected: installScope == scope) {
                                        installScope = scope
                                    }
                                }
                                if installScope == .all {
                                    ForEach(LanguageBucket.allCases) { bucket in
                                        ShioriSmartPill(title: bucket.title, isSelected: selectedLanguage == bucket) {
                                            selectedLanguage = bucket
                                        }
                                    }
                                }
                                ShioriSmartPill(title: "18+", isSelected: includeNSFW) {
                                    includeNSFW.toggle()
                                }
                            }
                        }
                    }

                    if !updatableExtensions.isEmpty {
                        HStack {
                            Text("\(updatableExtensions.count) 个扩展有新版本")
                                .font(.footnote.weight(.semibold))
                            Spacer()
                            Button(isUpdatingAll ? "正在更新…" : "全部更新") {
                                Task { await updateAllExtensions() }
                            }
                            .font(.footnote.weight(.bold))
                            .buttonStyle(.glassProminent)
                            .disabled(connectionBusy)
                        }
                        .padding(12)
                        .shioriCardTray(cornerRadius: 14)
                    }

                    if extensions.isEmpty && repositories.isEmpty && !isRefreshing {
                        VStack(spacing: 12) {
                            Image(systemName: "shippingbox")
                                .font(.title)
                                .foregroundStyle(.secondary)
                            Text("尚未添加 Mihon 扩展仓库")
                                .font(.subheadline.weight(.semibold))
                            Button(isAddingRepo ? "正在添加…" : "一键添加 Keiyoushi 仓库") {
                                Task { await addRepository(url: MihonRuntimeConfig.keiyoushiRepoURL) }
                            }
                            .buttonStyle(.glassProminent)
                            .disabled(isAddingRepo)
                        }
                        .frame(maxWidth: .infinity)
                        .padding(22)
                        .shioriCardTray(cornerRadius: 18)
                    } else if isRefreshing && extensions.isEmpty {
                        HStack(spacing: 10) {
                            ProgressView()
                            Text("正在加载 Mihon 扩展目录…")
                                .font(.subheadline)
                                .foregroundStyle(.secondary)
                            Spacer()
                        }
                        .padding(18)
                        .shioriCardTray(cornerRadius: 18)
                    } else {
                        let list = market.sortedItems(in: installScope)
                        if list.isEmpty {
                            ContentUnavailableView(
                                "没有匹配的 Mihon 扩展",
                                systemImage: "magnifyingglass",
                                description: Text("可尝试切换为「全部语言」或开启 18+ 过滤开关。")
                            )
                            .padding(.vertical, 24)
                        } else {
                            LazyVStack(spacing: 0) {
                                ForEach(Array(list.enumerated()), id: \.element.id) { idx, item in
                                    let isWorking = busyPkgNames.contains(item.pkgName)
                                    HStack(spacing: 12) {
                                        MihonRemoteIconView(iconPath: item.iconUrl, size: 44, client: activeClient)

                                        VStack(alignment: .leading, spacing: 4) {
                                            Text(item.name)
                                                .font(.subheadline.weight(.semibold))
                                                .lineLimit(1)
                                            HStack(spacing: 6) {
                                                ShioriTagPill(text: localizedLang(item.lang), tone: .sky)
                                                if item.isNsfw {
                                                    ShioriTagPill(text: "18+", tone: .crimson)
                                                }
                                                Text("v\(item.versionName)")
                                                    .font(.caption2)
                                                    .foregroundStyle(.secondary)
                                            }
                                        }

                                        Spacer(minLength: 6)

                                        if isWorking {
                                            ProgressView().controlSize(.small)
                                        } else if item.installed {
                                            HStack(spacing: 6) {
                                                if item.hasUpdate {
                                                    Button("更新") {
                                                        Task { await performExtensionAction(item, action: .update) }
                                                    }
                                                    .font(.footnote.weight(.bold))
                                                    .buttonStyle(.glassProminent)
                                                }
                                                Button("从服务器卸载…", role: .destructive) {
                                                    requestRemoval(item)
                                                }
                                                .font(.footnote)
                                                .buttonStyle(.glass)
                                            }
                                        } else {
                                            Button("安装") {
                                                Task { await performExtensionAction(item, action: .install) }
                                            }
                                            .font(.footnote.weight(.bold))
                                            .buttonStyle(.glass)
                                        }
                                    }
                                    .padding(.horizontal, 14)
                                    .padding(.vertical, 12)
                                    .disabled(connectionBusy || aboutServer == nil)

                                    if idx < list.count - 1 {
                                        Divider().padding(.leading, 70)
                                    }
                                }
                            }
                            .shioriCardTray(cornerRadius: 18)
                        }
                    }
                }
            }
            .padding(16)
        }
    }

    private var iOSSourcesTab: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 14) {
                HStack {
                    Picker("同步范围", selection: $syncScope) {
                        ForEach(MihonSourceStore.SyncLanguageScope.allCases) { scope in
                            Text(scope.title).tag(scope)
                        }
                    }
                    .pickerStyle(.segmented)
                    .disabled(connectionBusy || aboutServer == nil)
                    .onChange(of: syncScope) { _, newScope in
                        MihonSourceStore.setSyncLanguageScope(newScope)
                        Task { await syncSourcesNow(resetExclusions: false) }
                    }
                }

                Button {
                    confirmRestore = true
                } label: {
                    Label(isSyncingSources ? "正在同步…" : "恢复已移除图源…", systemImage: "arrow.uturn.backward")
                        .frame(maxWidth: .infinity)
                }
                .buttonStyle(.glass)
                .disabled(connectionBusy || aboutServer == nil)

                let results = filteredLiveSources
                if results.isEmpty {
                    ContentUnavailableView(
                        sourceEmptyTitle,
                        systemImage: "globe",
                        description: Text(sourceEmptyHint)
                    )
                    .padding(.vertical, 24)
                } else {
                    LazyVStack(spacing: 0) {
                        ForEach(Array(results.enumerated()), id: \.element.id) { idx, src in
                            let isSynced = cachedSourceIDs.contains(src.shioriSourceID)
                            HStack(spacing: 12) {
                                MihonRemoteIconView(iconPath: src.iconUrl, size: 42, client: activeClient)

                                VStack(alignment: .leading, spacing: 4) {
                                    Text(src.name)
                                        .font(.subheadline.weight(.semibold))
                                        .lineLimit(1)
                                    HStack(spacing: 6) {
                                        ShioriTagPill(text: localizedLang(src.lang), tone: .indigo)
                                        if isSynced {
                                            ShioriTagPill(text: "已同步", tone: .teal)
                                        }
                                    }
                                }

                                Spacer(minLength: 6)

                                if src.isConfigurable {
                                    Button("偏好") {
                                        preferencesTarget = MihonSourcePreferencesSheet(
                                            rawSourceID: src.id,
                                            sourceName: src.displayName
                                        )
                                    }
                                    .font(.footnote)
                                    .buttonStyle(.glass)
                                }

                                if isSynced, let onOpenInstalledSource {
                                    Button("打开") {
                                        dismiss()
                                        onOpenInstalledSource(src.shioriSourceID)
                                    }
                                    .font(.footnote.weight(.semibold))
                                    .buttonStyle(.glassProminent)
                                }
                            }
                            .padding(.horizontal, 14)
                            .padding(.vertical, 12)

                            if idx < results.count - 1 {
                                Divider().padding(.leading, 68)
                            }
                        }
                    }
                    .shioriCardTray(cornerRadius: 18)
                }
            }
            .padding(16)
        }
    }

    private var iOSRuntimeTab: some View {
        Form {
            Section {
                if let aboutServer {
                    LabeledContent("连接状态", value: "\(connectionLabel) · \(aboutServer.name) \(aboutServer.version)")
                    LabeledContent("已缓存图源", value: "\(cachedSourceIDs.count) 个")
                } else {
                    LabeledContent("连接状态", value: connectionLabel)
                }

                TextField("https://mihon.example.com", text: $serverAddress)
                    .textInputAutocapitalization(.never)
                    .autocorrectionDisabled()
                    .keyboardType(.URL)

                TextField("Basic Auth 用户名（可选）", text: $username)
                    .textInputAutocapitalization(.never)
                    .autocorrectionDisabled()

                SecureField("Basic Auth 密码（可选）", text: $password)

                runtimeConnectionControls
            } header: {
                Text("Mihon 运行时连接（Suwayomi）")
            } footer: {
                Text("远程连接须使用 HTTPS（本机调试可用 127.0.0.1）。认证凭据保存在系统钥匙串，且不会跟随重定向。")
            }

            Section {
                if !hasKeiyoushiRepo && aboutServer != nil {
                    Button {
                        Task { await addRepository(url: MihonRuntimeConfig.keiyoushiRepoURL) }
                    } label: {
                        Label(isAddingRepo ? "正在添加…" : "一键添加 Keiyoushi 社区仓库", systemImage: "sparkles")
                    }
                    .disabled(isAddingRepo)
                }

                TextField("https://.../index.pb 或 index.min.json", text: $repoInput)
                    .textInputAutocapitalization(.never)
                    .autocorrectionDisabled()
                    .keyboardType(.URL)

                Button("添加扩展仓库", systemImage: "plus.circle") {
                    Task { await addRepository(url: repoInput) }
                }
                .disabled(aboutServer == nil || isAddingRepo || repoInput.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)

                ForEach(repositories) { repo in
                    HStack {
                        VStack(alignment: .leading, spacing: 2) {
                            Text(repo.name.isEmpty ? "扩展仓库" : repo.name)
                                .font(.subheadline.weight(.medium))
                            Text(repo.indexUrl)
                                .font(.caption)
                                .foregroundStyle(.secondary)
                                .lineLimit(2)
                        }
                        Spacer()
                        Button(role: .destructive) {
                            Task { await removeRepository(url: repo.indexUrl) }
                        } label: {
                            Image(systemName: "trash")
                        }
                        .disabled(removingRepoURL != nil)
                    }
                }
            } header: {
                Text("Tachimanga / Mihon 扩展仓库")
            }

            Section {
                Button {
                    showsBackupImportSheet = true
                } label: {
                    Label("导入 Tachimanga (.tmb) / Mihon (.tachibk) 备份…", systemImage: "arrow.down.doc")
                }
            } header: {
                Text("书库与历史迁移")
            }
        }
    }
#endif

    // MARK: - Shared Actions & Data Loading

    private enum ExtensionMutation {
        case install
        case update
        case uninstall(UUID)
    }

    private func localizedLang(_ code: String) -> String {
        let lower = code.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        if lower == "all" || lower == "multi" { return "多语言" }
        if lower.hasPrefix("zh") { return "中文" }
        if lower.hasPrefix("ja") { return "日文" }
        if lower.hasPrefix("en") { return "英文" }
        if lower.hasPrefix("ko") { return "韩文" }
        return Locale.current.localizedString(forIdentifier: code) ?? code
    }

    private func refreshCachedManifests() {
        let ids = ((try? MihonSourceStore.installedManifests()) ?? []).map(\.shioriID)
        cachedSourceIDs = Set(ids)
    }

    @ViewBuilder
    private var runtimeConnectionControls: some View {
        if let client = activeClient {
            Text("\(connections.runtimeOwner == .library ? "复用书库" : connections.runtimeOwner == nil ? "临时连接" : "Mihon")：\(client.root.absoluteString)")
                .foregroundStyle(.secondary)
        }
        if connections.needsAttention, activeClient != nil {
            Button(connections.status == .syncFailed ? "重试图源同步" : "重试连接", systemImage: "arrow.clockwise") {
                Task { await refreshRuntimeData(syncToBrowse: true) }
            }
            .buttonStyle(.glass)
            .disabled(connectionBusy)
        }
        Toggle("用钥匙串记住连接", isOn: $rememberRuntime)
        #if os(macOS)
        GlassEffectContainer(spacing: 8) {
            HStack(spacing: 8) { connectionButtons }
                .font(ShioriMacGlass.controlFont(weight: .regular))
                .buttonStyle(.glass)
                .frame(height: ShioriMacGlass.controlHeight)
                .disabled(connectionBusy)
        }
        #else
        Group { connectionButtons }.disabled(connectionBusy)
        #endif
    }

    @ViewBuilder
    private var connectionButtons: some View {
        Button(isSavingConnection ? "正在验证…" : rememberRuntime ? "保存并连接" : "临时连接") {
            Task { await saveAndConnectManualAccount() }
        }
        .disabled(serverAddress.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
        if activeClient != nil {
            Button("断开连接") { Task { await disconnectRuntime(forget: false) } }
        } else if let savedLogin {
            Button(savedLogin.owner == .library ? "复用书库连接" : "重新连接") {
                Task { await reconnect() }
            }
        }
        if savedLogin?.owner == .runtime {
            Button("忘记 Mihon 连接", role: .destructive) { Task { await disconnectRuntime(forget: true) } }
        }
    }

    private func showAccount(_ account: ReadingServerClient.Account) {
        serverAddress = account.address
        username = account.email
        // Never put saved secrets in an editable form that may be pointed at another host.
        password = ""
    }

    private func initializeAndLoad() async {
#if os(macOS)
        managedRuntime.refreshBookmarkState()
        portText = String(managedRuntime.port)
#endif
        refreshCachedManifests()
        do {
            savedLogin = try await connections.savedLogin(for: .runtime)
            if let client = try await connections.restoreRuntime() {
                showAccount(client.account)
                await refreshRuntimeData(syncToBrowse: true)
                if connections.needsAttention { activeTab = .runtime }
            } else {
                if let savedLogin { showAccount(savedLogin.account) }
                activeTab = .runtime
            }
        } catch {
            activeTab = .runtime
            errorMessage = "无法读取已保存的连接：\(error.localizedDescription)"
        }
    }

    private func reconnect() async {
        do {
            guard let login = try await connections.savedLogin(for: .runtime) else {
                savedLogin = nil
                return
            }
            await saveAndConnectManualAccount(login: login)
        } catch { errorMessage = error.localizedDescription }
    }

    private func saveAndConnectManualAccount(login: SuwayomiConnections.Login? = nil) async {
        guard !connectionBusy else { return }
        isSavingConnection = true
        errorMessage = nil
        noticeMessage = nil
        defer { isSavingConnection = false }
        let account = login?.account ?? ReadingServerClient.Account(
            address: serverAddress.trimmingCharacters(in: .whitespacesAndNewlines),
            email: username.trimmingCharacters(in: .whitespacesAndNewlines),
            secret: password, apiKey: false
        )
        if login == nil, rememberRuntime, password.isEmpty,
           let savedLogin, savedLogin.owner == .runtime, !savedLogin.account.secret.isEmpty,
           savedLogin.account.address == account.address, savedLogin.account.email == account.email {
            errorMessage = "如需重新保存此连接，请输入密码；使用原凭据请点重新连接或刷新。"
            return
        }
        do {
            let client = try MihonExtensionClient(account: account)
            let info = try await client.about()
            try await useConnection(client, info: info, remember: login == nil && rememberRuntime, owner: login?.owner)
        } catch is CancellationError {
            return
        } catch {
            errorMessage = "连接失败：\(error.localizedDescription)"
        }
    }

    private func clearDirectory() {
        aboutServer = nil
        repositories = []
        extensions = []
        liveSources = []
        pendingRemoval = nil
        hasPickedInitialLanguage = false
    }

    private func useConnection(_ client: MihonExtensionClient, info: MihonExtensionClient.ServerAbout,
                               remember: Bool, owner: SuwayomiConnections.Entry?) async throws {
        try await connections.connectRuntime(client, remember: remember, owner: owner)
        clearDirectory()
        showAccount(client.account)
        savedLogin = try await connections.savedLogin(for: .runtime)
        await refreshRuntimeData(syncToBrowse: true, verified: info)
        if connections.status == .ready {
            noticeMessage = "已连接 \(info.name) \(info.version)，并同步图源至浏览页。"
            activeTab = .extensions
        }
    }

    private func disconnectRuntime(forget: Bool) async {
        guard !connectionBusy else { return }
        isSavingConnection = true
        defer { isSavingConnection = false }
        errorMessage = nil
        noticeMessage = nil
        do {
            try await connections.disconnect(.runtime, forget: forget)
            clearDirectory()
            password = ""
            savedLogin = try await connections.savedLogin(for: .runtime)
            noticeMessage = forget ? "已忘记 Mihon 连接，不影响独立书库。" : "已断开，不会自动重连。"
        } catch { errorMessage = error.localizedDescription }
    }


    private func refreshRuntimeData(syncToBrowse: Bool, verified: MihonExtensionClient.ServerAbout? = nil) async {
        guard let client = activeClient, !isRefreshing else { return }
        isRefreshing = true
        errorMessage = nil
        noticeMessage = nil
        defer { isRefreshing = false }
        var connected = false
        do {
            let info: MihonExtensionClient.ServerAbout
            if let verified { info = verified } else { info = try await client.about() }
            guard activeClient?.connectionID == client.connectionID else { return }
            aboutServer = info
            connected = true
            async let reposTask = client.listRepositories()
            async let extsTask = client.listExtensions()
            async let srcsTask = client.listSources()

            let (fetchedRepos, fetchedExts, fetchedSrcs) = try await (
                (try? reposTask) ?? [],
                extsTask,
                srcsTask
            )
            guard activeClient?.connectionID == client.connectionID else { return }
            repositories = fetchedRepos
            extensions = fetchedExts
            liveSources = fetchedSrcs

            if !hasPickedInitialLanguage && !fetchedExts.isEmpty {
                hasPickedInitialLanguage = true
                let hasChinese = fetchedExts.contains { LanguageBucket.chinese.matches($0.lang) }
                selectedLanguage = hasChinese ? .chinese : .all
            }

            if syncToBrowse {
                let synced = try await MihonSourceStore.syncInstalledSources(
                    using: client,
                    extensions: fetchedExts, sources: fetchedSrcs,
                    requireActiveConnection: true
                )
                cachedSourceIDs = Set(synced.map(\.shioriID))
                for item in synced {
                    library.refreshMissingCovers(overrides: coverOverrides, installedSource: item.shioriID)
                }
            } else {
                refreshCachedManifests()
            }
            connections.update(.ready, for: client)
        } catch is CancellationError {
            return
        } catch {
            guard activeClient?.connectionID == client.connectionID else { return }
            if connected {
                connections.update(.syncFailed, for: client)
                errorMessage = "已连接，图源同步失败：\(error.localizedDescription)"
            } else {
                aboutServer = nil
                let loginFailed = (error as? ReadingServerClient.Failure) == .login
                connections.update(loginFailed ? .authentication : .unavailable, for: client)
                errorMessage = "连接失败：\(error.localizedDescription)"
            }
        }
    }

    private func syncSourcesNow(resetExclusions: Bool) async {
        guard let client = activeClient, !connectionBusy else { return }
        isSyncingSources = true
        errorMessage = nil
        defer { isSyncingSources = false }
        do {
            let sources = try await client.listSources()
            guard activeClient?.connectionID == client.connectionID else { return }
            let synced = try await MihonSourceStore.syncInstalledSources(
                using: client,
                extensions: extensions.isEmpty ? nil : extensions, sources: sources,
                languageScope: syncScope,
                resetExclusions: resetExclusions,
                requireActiveConnection: true
            )
            guard activeClient?.connectionID == client.connectionID else { return }
            liveSources = sources
            connections.update(.ready, for: client)
            cachedSourceIDs = Set(synced.map(\.shioriID))
            for item in synced {
                library.refreshMissingCovers(overrides: coverOverrides, installedSource: item.shioriID)
            }
            noticeMessage = "已同步 \(synced.count) 个 Mihon 图源到 Shiori 浏览页。"
        } catch is CancellationError {
            return
        } catch {
            connections.update(.syncFailed, for: client)
            errorMessage = "同步图源失败：\(error.localizedDescription)"
        }
    }

    private func addRepository(url: String) async {
        guard let client = activeClient else { return }
        isAddingRepo = true
        errorMessage = nil
        noticeMessage = nil
        defer { isAddingRepo = false }
        do {
            repositories = try await client.addRepository(indexURL: url)
            if url == repoInput { repoInput = "" }
            extensions = try await client.listExtensions()
            if !hasPickedInitialLanguage && !extensions.isEmpty {
                hasPickedInitialLanguage = true
                selectedLanguage = extensions.contains(where: { LanguageBucket.chinese.matches($0.lang) }) ? .chinese : .all
            }
            noticeMessage = "已添加扩展仓库并刷新目录（共 \(extensions.count.formatted()) 个扩展）。"
        } catch {
            if Task.isCancelled { return }
            errorMessage = "添加仓库失败：\(error.localizedDescription)"
        }
    }

    private func removeRepository(url: String) async {
        guard let client = activeClient else { return }
        removingRepoURL = url
        errorMessage = nil
        noticeMessage = nil
        defer { removingRepoURL = nil }
        do {
            repositories = try await client.removeRepository(indexURL: url)
            extensions = (try? await client.listExtensions()) ?? []
            noticeMessage = "已移除扩展仓库。"
        } catch {
            if Task.isCancelled { return }
            errorMessage = "移除仓库失败：\(error.localizedDescription)"
        }
    }

    private func performExtensionAction(_ item: MihonExtensionClient.ExtensionItem, action: ExtensionMutation) async {
        guard let client = activeClient, busyPkgNames.isEmpty, !isRefreshing, !isSyncingSources, !isUploading else { return }
        busyPkgNames.insert(item.pkgName)
        errorMessage = nil
        noticeMessage = nil
        defer { busyPkgNames.remove(item.pkgName) }

        do {
            switch action {
            case .install:
                try await client.installExtension(pkgName: item.pkgName)
            case .update:
                try await client.updateExtension(pkgName: item.pkgName)
            case .uninstall(let connection):
                guard connection == client.connectionID else {
                    errorMessage = "连接已更换，请重新确认卸载。"
                    return
                }
                try await client.uninstallExtension(pkgName: item.pkgName)
            }
            async let extsTask = client.listExtensions()
            async let srcsTask = client.listSources()
            let (updatedExts, updatedSrcs) = try await (extsTask, srcsTask)
            guard activeClient?.connectionID == client.connectionID else { return }
            if case .uninstall = action, updatedExts.contains(where: { $0.pkgName == item.pkgName && $0.installed }) {
                errorMessage = "服务器仍显示该扩展已安装，请刷新后重试。"
                return
            }
            extensions = updatedExts
            liveSources = updatedSrcs
            let synced = try await MihonSourceStore.syncInstalledSources(
                using: client,
                extensions: updatedExts, sources: updatedSrcs,
                languageScope: syncScope,
                requireActiveConnection: true
            )
            guard activeClient?.connectionID == client.connectionID else { return }
            connections.update(.ready, for: client)
            cachedSourceIDs = Set(synced.map(\.shioriID))
            for manifest in synced {
                library.refreshMissingCovers(overrides: coverOverrides, installedSource: manifest.shioriID)
            }
            switch action {
            case .install:
                noticeMessage = "已安装「\(item.name)」，已按当前同步范围更新浏览页。"
            case .update:
                noticeMessage = "已更新「\(item.name)」。"
            case .uninstall:
                noticeMessage = "已卸载「\(item.name)」。"
            }
        } catch is CancellationError {
            return
        } catch {
            errorMessage = "操作「\(item.name)」失败：\(error.localizedDescription)"
        }
    }

    private func updateAllExtensions() async {
        let targets = updatableExtensions
        guard !targets.isEmpty, !isUpdatingAll else { return }
        isUpdatingAll = true
        defer { isUpdatingAll = false }
        for item in targets {
            await performExtensionAction(item, action: .update)
        }
    }

    private func uploadLocalAPK(_ fileURL: URL) async {
        guard let client = activeClient else {
            errorMessage = MihonExtensionClient.Failure.runtimeUnconfigured.localizedDescription
            return
        }
        errorMessage = nil
        noticeMessage = nil
        isUploading = true
        defer { isUploading = false }

        do {
            let access = fileURL.startAccessingSecurityScopedResource()
            defer { if access { fileURL.stopAccessingSecurityScopedResource() } }
            guard fileURL.pathExtension.lowercased() == "apk" else {
                throw MihonExtensionClient.Failure.invalidAPKPackage("所选文件不是有效的 .apk 扩展包。")
            }
            let apkData = try Data(contentsOf: fileURL)
            try await client.installAPKFile(data: apkData, filename: fileURL.lastPathComponent)
            await refreshRuntimeData(syncToBrowse: true)
            guard connections.status == .ready else { return }
            noticeMessage = "已上传并安装本地扩展包「\(fileURL.lastPathComponent)」。"
        } catch {
            if Task.isCancelled { return }
            errorMessage = "安装本地 .apk 失败：\(error.localizedDescription)"
        }
    }
}

#if !os(macOS)
private struct MihonEmbeddedNavigationModifier: ViewModifier {
    let embedded: Bool

    @ViewBuilder
    func body(content: Content) -> some View {
        if embedded {
            content
        } else {
            content
                .navigationTitle("Mihon 图源扩展")
                .navigationBarTitleDisplayMode(.inline)
        }
    }
}
#endif
