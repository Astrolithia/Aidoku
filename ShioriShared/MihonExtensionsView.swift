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

    private enum LanguageBucket: String, CaseIterable, Identifiable {
        case chinese
        case all
        case japanese
        case english
        case multi

        var id: String { rawValue }

        var title: String {
            switch self {
            case .chinese: "中文"
            case .all: "全部语言"
            case .japanese: "日文"
            case .english: "英文"
            case .multi: "多语言"
            }
        }

        func matches(_ langCode: String) -> Bool {
            let lower = langCode.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
            switch self {
            case .all:
                return true
            case .chinese:
                return lower == "zh" || lower.hasPrefix("zh-") || lower.hasPrefix("zh_") || lower == "all"
            case .japanese:
                return lower == "ja" || lower.hasPrefix("ja-") || lower.hasPrefix("ja_")
            case .english:
                return lower == "en" || lower.hasPrefix("en-") || lower.hasPrefix("en_")
            case .multi:
                return lower == "all" || lower == "multi" || lower == "other"
            }
        }
    }

    private enum InstallScope: String, CaseIterable, Identifiable {
        case all
        case installed
        case updates

        var id: String { rawValue }

        var title: String {
            switch self {
            case .all: "全部"
            case .installed: "已安装"
            case .updates: "可更新"
            }
        }
    }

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
    @State private var searchQuery = ""
    @State private var syncScope: MihonSourceStore.SyncLanguageScope = MihonSourceStore.currentSyncLanguageScope()

    // Connection Form State
    @State private var serverAddress = "http://127.0.0.1:4567"
    @State private var username = ""
    @State private var password = ""
    @State private var repoInput = ""

    // Live Runtime State
    @State private var activeClient: MihonExtensionClient?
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

    private var filteredExtensions: [MihonExtensionClient.ExtensionItem] {
        let trimmed = searchQuery.trimmingCharacters(in: .whitespacesAndNewlines)
        return extensions.filter { item in
            if !includeNSFW && item.isNsfw && !item.installed {
                return false
            }
            switch installScope {
            case .all:
                if !selectedLanguage.matches(item.lang) { return false }
            case .installed:
                if !item.installed { return false }
            case .updates:
                if !(item.installed && item.hasUpdate) { return false }
            }
            guard !trimmed.isEmpty else { return true }
            return item.name.localizedStandardContains(trimmed)
                || item.pkgName.localizedStandardContains(trimmed)
                || item.lang.localizedStandardContains(trimmed)
        }
        .sorted { lhs, rhs in
            if lhs.hasUpdate != rhs.hasUpdate { return lhs.hasUpdate && !rhs.hasUpdate }
            if lhs.installed != rhs.installed { return lhs.installed && !rhs.installed }
            return lhs.name.localizedStandardCompare(rhs.name) == .orderedAscending
        }
    }

    private var filteredLiveSources: [MihonExtensionClient.SourceItem] {
        let trimmed = searchQuery.trimmingCharacters(in: .whitespacesAndNewlines)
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
        VStack(alignment: .leading, spacing: 0) {
            macOSHeader
                .padding(.horizontal, 22)
                .padding(.top, 18)
                .padding(.bottom, 14)

            macOSTopControlBar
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
                    macOSExtensionsTab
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
                    Text("已连接 \(aboutServer.name) \(aboutServer.version) · \(liveSources.count.formatted()) 个活跃图源")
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
                        if aboutServer != nil {
                            ShioriMacGlassTag(text: "在线", systemImage: "checkmark.circle.fill", tone: .teal, size: .regular)
                        } else {
                            ShioriMacGlassTag(text: "未连接", systemImage: "bolt.slash", tone: .amber, size: .regular)
                        }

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
                        .disabled(isRefreshing || isSyncingSources || activeClient == nil)
                        .accessibilityLabel("刷新并同步图源")
                        .help("刷新扩展列表并将已装图源同步到 Shiori 浏览页")
                    }
                }
            }
        }
    }

    private var macOSTopControlBar: some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack(spacing: 10) {
                GlassEffectContainer(spacing: 8) {
                    HStack(spacing: 8) {
                        ForEach(SectionTab.allCases) { tab in
                            let selected = activeTab == tab
                            let title: String = {
                                switch tab {
                                case .extensions where !updatableExtensions.isEmpty:
                                    return "\(tab.title) (\(updatableExtensions.count))"
                                case .sources where !liveSources.isEmpty:
                                    return "\(tab.title) (\(liveSources.count))"
                                default:
                                    return tab.title
                                }
                            }()
                            Button {
                                activeTab = tab
                            } label: {
                                Label(title, systemImage: tab.systemImage)
                                    .shioriMacGlassPill(selected ? .prominent : .regular)
                            }
                            .buttonStyle(.plain)
                            .accessibilityAddTraits(selected ? .isSelected : [])
                        }
                    }
                }

                Spacer(minLength: 8)

                if activeTab != .runtime {
                    ShioriMacGlassSearchBar(
                        prompt: activeTab == .extensions ? "搜索 Mihon 扩展名称或包名" : "搜索已装图源名称或 ID",
                        text: $searchQuery,
                        isFocused: $searchFocused
                    )
                    .frame(maxWidth: 270)
                }
            }

            if activeTab == .extensions && aboutServer != nil {
                ScrollView(.horizontal, showsIndicators: false) {
                    GlassEffectContainer(spacing: 8) {
                        HStack(spacing: 8) {
                            ForEach(InstallScope.allCases) { scope in
                                let selected = installScope == scope
                                let label: String = {
                                    switch scope {
                                    case .all: return "全部 (\(extensions.count.formatted()))"
                                    case .installed: return "已装 (\(extensions.filter(\.installed).count.formatted()))"
                                    case .updates: return "可更新 (\(updatableExtensions.count.formatted()))"
                                    }
                                }()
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
    private var macOSExtensionsTab: some View {
        let boxShape = RoundedRectangle(cornerRadius: 16, style: .continuous)
        if aboutServer == nil {
            VStack(spacing: 14) {
                Image(systemName: "server.rack")
                    .font(.system(size: 30, weight: .medium))
                    .foregroundStyle(.secondary)
                Text(isRefreshing ? "正在连接 Mihon 运行时…" : "尚未连接 Mihon 运行时")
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
            let list = filteredExtensions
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
                    } else if item.installed {
                        if item.hasUpdate {
                            Button {
                                Task { await performExtensionAction(item, action: .update) }
                            } label: {
                                Text("更新")
                                    .shioriMacGlassPill(.prominent, minWidth: 76)
                            }
                            .buttonStyle(.plain)
                        } else {
                            ShioriMacGlassTag(text: "已安装", systemImage: "checkmark", tone: .teal, size: .regular)
                        }

                        Button {
                            Task { await performExtensionAction(item, action: .uninstall) }
                        } label: {
                            Text("卸载")
                                .shioriMacGlassPill(.regular)
                        }
                        .buttonStyle(.plain)
                    } else {
                        Button {
                            Task { await performExtensionAction(item, action: .install) }
                        } label: {
                            Text("安装")
                                .shioriMacGlassPill(.regular, minWidth: 82)
                        }
                        .buttonStyle(.plain)
                    }
                }
            }
        }
        .padding(.horizontal, 16)
        .padding(.vertical, 12)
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

                Spacer()

                Button {
                    Task { await syncSourcesNow(resetExclusions: true) }
                } label: {
                    Label(isSyncingSources ? "同步中…" : "重新同步全部到浏览", systemImage: "arrow.triangle.2.circlepath")
                        .shioriMacGlassPill(.regular)
                }
                .buttonStyle(.plain)
                .disabled(isSyncingSources || activeClient == nil)
            }

            if filteredLiveSources.isEmpty {
                VStack(spacing: 12) {
                    Image(systemName: "globe")
                        .font(.system(size: 28))
                        .foregroundStyle(.secondary)
                    Text(aboutServer == nil ? "尚未连接 Mihon 运行时" : "当前没有已安装的 Mihon 图源")
                        .font(.headline)
                    Text("在「扩展市场」安装任意 Mihon 扩展或导入本地 .apk 后，图源会自动出现在这里和「浏览」页。")
                        .font(ShioriMacGlass.controlFont(weight: .regular))
                        .foregroundStyle(.secondary)
                }
                .frame(maxWidth: .infinity, maxHeight: .infinity)
                .background(ShioriMacPalette.cardSurface(for: colorScheme), in: boxShape)
                .overlay { boxShape.strokeBorder(ShioriMacPalette.cardBorder(for: colorScheme), lineWidth: 0.75) }
            } else {
                ScrollView {
                    LazyVStack(spacing: 0) {
                        ForEach(Array(filteredLiveSources.enumerated()), id: \.element.id) { index, src in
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

                            if index < filteredLiveSources.count - 1 {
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

                    GlassEffectContainer(spacing: 8) {
                        HStack(spacing: 8) {
                            Button {
                                Task { await saveAndConnectManualAccount() }
                            } label: {
                                Label(isSavingConnection ? "正在验证…" : "保存并连接", systemImage: "checkmark.circle")
                                    .shioriMacGlassPill(.prominent)
                            }
                            .buttonStyle(.plain)
                            .disabled(isSavingConnection || serverAddress.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)

                            if activeClient != nil {
                                Button {
                                    Task { await disconnectRuntime() }
                                } label: {
                                    Label("断开并清除凭据", systemImage: "trash")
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
                    .disabled(aboutServer == nil || isRefreshing)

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
                        .disabled(isUpdatingAll)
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
            await reloadSavedAccountIntoForm()
            aboutServer = info
            await refreshRuntimeData(syncToBrowse: true)
            noticeMessage = "本机 Mihon 运行时已就绪（\(info.name) \(info.version)）。"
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
            ScrollView(.horizontal, showsIndicators: false) {
                GlassEffectContainer(spacing: 8) {
                    HStack(spacing: 8) {
                        ForEach(SectionTab.allCases) { tab in
                            let title: String = {
                                switch tab {
                                case .extensions where !updatableExtensions.isEmpty:
                                    return "\(tab.title) (\(updatableExtensions.count))"
                                case .sources where !liveSources.isEmpty:
                                    return "\(tab.title) (\(liveSources.count))"
                                default:
                                    return tab.title
                                }
                            }()
                            ShioriSmartPill(title: title, isSelected: activeTab == tab) {
                                withAnimation(.snappy(duration: 0.2)) { activeTab = tab }
                            }
                        }
                    }
                    .padding(.horizontal, 16)
                }
            }
            .padding(.vertical, 6)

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
                iOSExtensionsTab
            case .sources:
                iOSSourcesTab
            case .runtime:
                iOSRuntimeTab
            }
        }
        .background(ShioriTheme.canvas)
        .navigationTitle("Mihon 图源扩展")
        .navigationBarTitleDisplayMode(.inline)
        .searchable(
            text: $searchQuery,
            prompt: activeTab == .sources ? "搜索已装 Mihon 图源" : "搜索 Mihon 扩展名称或包名"
        )
        .toolbar {
            ToolbarItemGroup(placement: .topBarTrailing) {
                Button("导入备份", systemImage: "arrow.down.doc") {
                    showsBackupImportSheet = true
                }
                if aboutServer != nil {
                    Button("导入 .apk", systemImage: "square.and.arrow.down") {
                        isImportingAPK = true
                    }
                    Button("刷新并同步", systemImage: "arrow.clockwise") {
                        Task { await refreshRuntimeData(syncToBrowse: true) }
                    }
                    .disabled(isRefreshing || isSyncingSources)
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
        ScrollView {
            VStack(alignment: .leading, spacing: 14) {
                if aboutServer == nil {
                    VStack(spacing: 12) {
                        Image(systemName: "server.rack")
                            .font(.largeTitle)
                            .foregroundStyle(.secondary)
                        Text(isRefreshing ? "正在连接 Mihon 运行时…" : "尚未连接 Mihon 运行时")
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
                                    ShioriSmartPill(title: scope.title, isSelected: installScope == scope) {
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
                            .disabled(isUpdatingAll)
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
                        let list = filteredExtensions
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
                                                Button("卸载", role: .destructive) {
                                                    Task { await performExtensionAction(item, action: .uninstall) }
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
                    .onChange(of: syncScope) { _, newScope in
                        MihonSourceStore.setSyncLanguageScope(newScope)
                        Task { await syncSourcesNow(resetExclusions: false) }
                    }
                }

                Button {
                    Task { await syncSourcesNow(resetExclusions: true) }
                } label: {
                    Label(isSyncingSources ? "正在同步…" : "重新同步全部图源到浏览", systemImage: "arrow.triangle.2.circlepath")
                        .frame(maxWidth: .infinity)
                }
                .buttonStyle(.glass)
                .disabled(isSyncingSources || activeClient == nil)

                if filteredLiveSources.isEmpty {
                    ContentUnavailableView(
                        "暂无已装 Mihon 图源",
                        systemImage: "globe",
                        description: Text("在「扩展市场」安装 .apk 扩展后，图源会自动同步到 Shiori 浏览页。")
                    )
                    .padding(.vertical, 24)
                } else {
                    LazyVStack(spacing: 0) {
                        ForEach(Array(filteredLiveSources.enumerated()), id: \.element.id) { idx, src in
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

                            if idx < filteredLiveSources.count - 1 {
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
                    LabeledContent("连接状态", value: "在线 · \(aboutServer.name) \(aboutServer.version)")
                    LabeledContent("已缓存图源", value: "\(cachedSourceIDs.count) 个")
                } else {
                    LabeledContent("连接状态", value: "未连接")
                }

                TextField("https://mihon.example.com", text: $serverAddress)
                    .textInputAutocapitalization(.never)
                    .autocorrectionDisabled()
                    .keyboardType(.URL)

                TextField("Basic Auth 用户名（可选）", text: $username)
                    .textInputAutocapitalization(.never)
                    .autocorrectionDisabled()

                SecureField("Basic Auth 密码（可选）", text: $password)

                Button(isSavingConnection ? "正在连接…" : "保存并连接") {
                    Task { await saveAndConnectManualAccount() }
                }
                .disabled(isSavingConnection || serverAddress.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)

                if activeClient != nil {
                    Button("断开并清除凭据", role: .destructive) {
                        Task { await disconnectRuntime() }
                    }
                }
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
        case uninstall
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

    private func reloadSavedAccountIntoForm() async {
        let store = MihonRuntimeAccountStore()
        if let saved = try? await store.load() {
            serverAddress = saved.address
            username = saved.email
            password = saved.secret
            activeClient = try? MihonExtensionClient(account: saved)
            MihonRuntimeActiveOrigin.update(account: saved)
            return
        }
        if let fallback = try? await ReadingServerAccountStore(service: .suwayomi).load() {
            serverAddress = fallback.address
            username = fallback.email
            password = fallback.secret
            activeClient = try? MihonExtensionClient(account: fallback)
            MihonRuntimeActiveOrigin.update(account: fallback)
        }
    }

    private func initializeAndLoad() async {
#if os(macOS)
        managedRuntime.refreshBookmarkState()
        portText = String(managedRuntime.port)
#endif
        refreshCachedManifests()
        await reloadSavedAccountIntoForm()
        if activeClient != nil {
            await refreshRuntimeData(syncToBrowse: true)
        } else {
            activeTab = .runtime
        }
    }

    private func saveAndConnectManualAccount() async {
        isSavingConnection = true
        errorMessage = nil
        noticeMessage = nil
        defer { isSavingConnection = false }

        let account = ReadingServerClient.Account(
            address: serverAddress.trimmingCharacters(in: .whitespacesAndNewlines),
            email: username.trimmingCharacters(in: .whitespacesAndNewlines),
            secret: password,
            apiKey: false
        )
        do {
            let client = try MihonExtensionClient(account: account)
            let info = try await client.about()
            try await MihonRuntimeAccountStore().save(account)
            MihonRuntimeActiveOrigin.update(account: account)
            activeClient = client
            aboutServer = info
            await refreshRuntimeData(syncToBrowse: true)
            noticeMessage = "已连接 \(info.name) \(info.version)，并同步图源至浏览页。"
            activeTab = .extensions
        } catch is CancellationError {
            return
        } catch {
            errorMessage = "连接失败：\(error.localizedDescription)"
        }
    }

    private func disconnectRuntime() async {
        errorMessage = nil
        noticeMessage = nil
        do {
            try await MihonRuntimeAccountStore().forget()
            MihonRuntimeActiveOrigin.clear()
            activeClient = nil
            aboutServer = nil
            repositories = []
            extensions = []
            liveSources = []
            password = ""
            noticeMessage = "已断开运行时连接并清除保存的钥匙串凭据。"
        } catch {
            errorMessage = "清除凭据失败：\(error.localizedDescription)"
        }
    }

    private func refreshRuntimeData(syncToBrowse: Bool) async {
        guard let client = activeClient else { return }
        isRefreshing = true
        defer { isRefreshing = false }

        do {
            let info = try await client.about()
            aboutServer = info
            async let reposTask = client.listRepositories()
            async let extsTask = client.listExtensions()
            async let srcsTask = client.listSources()

            let (fetchedRepos, fetchedExts, fetchedSrcs) = try await (
                (try? reposTask) ?? [],
                extsTask,
                srcsTask
            )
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
                    extensions: fetchedExts
                )
                cachedSourceIDs = Set(synced.map(\.shioriID))
                for item in synced {
                    library.refreshMissingCovers(overrides: coverOverrides, installedSource: item.shioriID)
                }
            } else {
                refreshCachedManifests()
            }
        } catch is CancellationError {
            return
        } catch {
            aboutServer = nil
            errorMessage = "无法从 Mihon 运行时获取数据：\(error.localizedDescription)"
        }
    }

    private func syncSourcesNow(resetExclusions: Bool) async {
        guard let client = activeClient else { return }
        isSyncingSources = true
        errorMessage = nil
        defer { isSyncingSources = false }
        do {
            let synced = try await MihonSourceStore.syncInstalledSources(
                using: client,
                extensions: extensions.isEmpty ? nil : extensions,
                languageScope: syncScope,
                resetExclusions: resetExclusions
            )
            liveSources = (try? await client.listSources()) ?? liveSources
            cachedSourceIDs = Set(synced.map(\.shioriID))
            for item in synced {
                library.refreshMissingCovers(overrides: coverOverrides, installedSource: item.shioriID)
            }
            noticeMessage = "已同步 \(synced.count) 个 Mihon 图源到 Shiori 浏览页。"
        } catch is CancellationError {
            return
        } catch {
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
        guard let client = activeClient, !busyPkgNames.contains(item.pkgName) else { return }
        busyPkgNames.insert(item.pkgName)
        errorMessage = nil
        noticeMessage = nil
        defer { busyPkgNames.remove(item.pkgName) }

        do {
            switch action {
            case .install:
                MihonSourceStore.clearExcludedRawSourceIDs()
                try await client.installExtension(pkgName: item.pkgName)
            case .update:
                try await client.updateExtension(pkgName: item.pkgName)
            case .uninstall:
                try await client.uninstallExtension(pkgName: item.pkgName)
            }
            async let extsTask = client.listExtensions()
            async let srcsTask = client.listSources()
            let (updatedExts, updatedSrcs) = try await (extsTask, srcsTask)
            extensions = updatedExts
            liveSources = updatedSrcs
            let synced = try await MihonSourceStore.syncInstalledSources(
                using: client,
                extensions: updatedExts,
                languageScope: syncScope
            )
            cachedSourceIDs = Set(synced.map(\.shioriID))
            for manifest in synced {
                library.refreshMissingCovers(overrides: coverOverrides, installedSource: manifest.shioriID)
            }
            switch action {
            case .install:
                noticeMessage = "已安装「\(item.name)」，对应图源已融入浏览页。"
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
        isRefreshing = true
        defer { isRefreshing = false }

        do {
            let access = fileURL.startAccessingSecurityScopedResource()
            defer { if access { fileURL.stopAccessingSecurityScopedResource() } }
            guard fileURL.pathExtension.lowercased() == "apk" else {
                throw MihonExtensionClient.Failure.invalidAPKPackage("所选文件不是有效的 .apk 扩展包。")
            }
            let apkData = try Data(contentsOf: fileURL)
            MihonSourceStore.clearExcludedRawSourceIDs()
            try await client.installAPKFile(data: apkData, filename: fileURL.lastPathComponent)
            await refreshRuntimeData(syncToBrowse: true)
            noticeMessage = "已上传并安装本地扩展包「\(fileURL.lastPathComponent)」。"
        } catch {
            if Task.isCancelled { return }
            errorMessage = "安装本地 .apk 失败：\(error.localizedDescription)"
        }
    }
}
