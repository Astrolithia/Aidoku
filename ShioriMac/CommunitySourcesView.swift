import AppKit
import AidokuMacRunner
import SwiftUI

struct CommunitySourcesView: View {
    private enum CatalogLanguageFilter: String, CaseIterable, Identifiable {
        case chinese
        case all
        case english
        case japanese
        case multi

        var id: String { rawValue }

        var title: String {
            switch self {
            case .chinese: "中文"
            case .all: "全部语言"
            case .english: "英文"
            case .japanese: "日文"
            case .multi: "多语言"
            }
        }

        func matches(_ entry: CommunitySourceCatalog.Entry) -> Bool {
            let langs = (entry.languages ?? []).map { $0.lowercased() }
            switch self {
            case .all:
                return true
            case .chinese:
                return langs.contains { $0 == "zh" || $0.hasPrefix("zh-") || $0.hasPrefix("zh_") }
            case .english:
                return langs.contains { $0 == "en" || $0.hasPrefix("en-") || $0.hasPrefix("en_") }
            case .japanese:
                return langs.contains { $0 == "ja" || $0.hasPrefix("ja-") || $0.hasPrefix("ja_") }
            case .multi:
                return langs.contains("multi") || langs.count > 1
            }
        }
    }

    @Environment(\.colorScheme) private var colorScheme
    @Environment(\.colorSchemeContrast) private var colorSchemeContrast
    @Environment(\.accessibilityReduceTransparency) private var reduceTransparency
    @EnvironmentObject private var library: CommunityLibrary
    @EnvironmentObject private var coverOverrides: CommunityCoverOverrides
    @Environment(CommunityGlobalSearchNavigation.self) private var globalSearchNavigation
    @Environment(ShioriMacMenuRouter.self) private var menuRouter

    @AppStorage("browse.community.recentGlobalSearches") private var recentSearchesRaw = ""

    @State private var catalog: CommunitySourceCatalog?
    @State private var installedSources: [InstalledCommunitySource] = []
    @State private var catalogError: String?
    @State private var sourceError: String?
    @State private var sourceNotice: String?
    @State private var installError: String?
    @State private var loadingID: String?
    @State private var installingID: String?
    @State private var updatingID: String?
    @State private var isLoadingCatalog = false
    @State private var loadedSource: LoadedCommunitySource?
    @State private var uninstallCandidate: InstalledCommunitySource?
    @State private var disableCandidate: InstalledCommunitySource?
    @State private var migrationScope: CommunityMigrationScope?
    @State private var policy = CommunitySourcePolicy()
    @State private var showsInstaller = false
    @State private var showsMihonExtensions = false
    @State private var selectingPackage = false
    @State private var showsIndexes = false
    @State private var installQuery = ""
    @State private var selectedCatalogLanguage: CatalogLanguageFilter = .chinese
    @State private var hasInitializedCatalogLanguage = false
    @FocusState private var installSearchFocused: Bool

    @State private var globalSearchText = ""
    @State private var isGlobalSearchPresented = false
    @State private var showsSearchScope = false
    @State private var activeGlobalSearch: CommunityGlobalSearchRequest?
    @State private var globalSearchTitle: String?

    private var isBusy: Bool { loadingID != nil || installingID != nil || updatingID != nil }

    private var enabledSourceCount: Int {
        installedSources.filter { !policy.disabled.contains($0.id) }.count
    }

    private var recentSearches: [String] {
        recentSearchesRaw
            .split(separator: "\n")
            .map(String.init)
            .filter { !$0.isEmpty }
    }

    private var navigationTitle: String {
        if let loadedSource { return loadedSource.source.name }
        if activeGlobalSearch != nil { return globalSearchTitle ?? "跨图源搜索" }
        return "浏览"
    }

    private var navigationSubtitle: String {
        guard loadedSource == nil, activeGlobalSearch == nil, !installedSources.isEmpty else { return "" }
        return "\(enabledSourceCount.formatted()) 个已启用图源"
    }

    var body: some View {
        ZStack {
            if let loadedSource {
                CommunitySourceContentView(loaded: loadedSource) {
                    self.loadedSource = nil
                }
            } else if let activeGlobalSearch {
                CommunityGlobalSearchView(
                    activeRequest: activeGlobalSearch,
                    onClose: clearGlobalSearch,
                    onTitleChange: { globalSearchTitle = $0 }
                )
            } else {
                browseOverview
            }

            if loadedSource == nil {
                Color.clear
                    .frame(width: 0, height: 0)
                    .searchable(
                        text: $globalSearchText,
                        isPresented: $isGlobalSearchPresented,
                        placement: .toolbar,
                        prompt: "跨图源搜索漫画或小说"
                    )
                    .onSubmit(of: .search, submitGlobalSearch)
            }
        }
        .navigationTitle(navigationTitle)
        .navigationSubtitle(navigationSubtitle)
        .toolbar {
            if loadedSource == nil {
                ToolbarItemGroup(placement: .primaryAction) {
                    Button("搜索范围…", systemImage: "line.3.horizontal.decrease.circle") { showsSearchScope = true }
                        .help("设置跨图源搜索范围")
                    Button("Mihon 扩展…", systemImage: "puzzlepiece.extension.fill") { showsMihonExtensions = true }
                        .disabled(isBusy)
                        .help("管理 Mihon 图源扩展仓库、.apk 插件与运行时")
                    Button("自定义图源索引…", systemImage: "list.bullet.rectangle") { showsIndexes = true }
                        .disabled(isBusy)
                        .help("管理自定义图源索引")
                    Button("导入 .aix…", systemImage: "square.and.arrow.down") { selectingPackage = true }
                        .disabled(isBusy)
                        .help("从本机导入 .aix 图源包")
                    Button(action: showInstaller) {
                        Label("安装扩展…", systemImage: "plus").labelStyle(.iconOnly)
                    }
                    .disabled(isBusy)
                    .help("添加扩展")
                }
            }
        }
        .onChange(of: menuRouter.pendingInstallExtension, initial: true) { _, _ in
            if menuRouter.consumeInstallExtension(), !isBusy {
                loadedSource = nil
                showInstaller()
            }
        }
        .onChange(of: menuRouter.pendingMihonExtensions, initial: true) { _, _ in
            if menuRouter.consumeMihonExtensions(), !isBusy {
                loadedSource = nil
                showsMihonExtensions = true
            }
        }
        .onChange(of: menuRouter.pendingImportPackage, initial: true) { _, _ in
            if menuRouter.consumeImportPackage(), !isBusy {
                loadedSource = nil
                selectingPackage = true
            }
        }
        .onChange(of: menuRouter.pendingCustomIndexes, initial: true) { _, _ in
            if menuRouter.consumeCustomIndexes(), !isBusy {
                loadedSource = nil
                showsIndexes = true
            }
        }
        .sheet(isPresented: $showsSearchScope) { CommunitySearchScopeView() }
        .sheet(isPresented: $showsIndexes) { CommunityCustomIndexesView() }
        .sheet(isPresented: $showsMihonExtensions) {
            MihonExtensionsView { sourceID in
                refreshInstalled()
                if let match = installedSources.first(where: { $0.id == sourceID }) {
                    Task { await openSource(match) }
                }
            }
        }
        .sheet(item: $migrationScope) { scope in
            CommunityMigrationView(scope: scope)
        }
        .modifier(CommunitySourceImporter(selecting: $selectingPackage))
        .modifier(CommunityDisableSourceConfirmation(candidate: $disableCandidate))
        .sheet(isPresented: $showsInstaller) {
            installer
        }
        .alert(
            uninstallCandidate?.isMihon == true ? "从本机移除图源？" : "卸载扩展？",
            isPresented: Binding(
                get: { uninstallCandidate != nil },
                set: { if !$0 { uninstallCandidate = nil } }
            ),
            presenting: uninstallCandidate
        ) { source in
            Button(source.isMihon ? "从本机移除" : "卸载", role: .destructive) { uninstall(source) }
            Button("取消", role: .cancel) { }
        } message: { source in
            if source.isMihon {
                Text(source.localRemovalMessage)
            } else {
                Text("\(library.sourceImpact(source.id))\n将移除「\(source.name)」的插件。收藏、历史、进度和下载会保留，重新安装前无法在线阅读。")
            }
        }
        .onChange(of: globalSearchNavigation.pending, initial: true) { _, pending in
            guard let pending, globalSearchNavigation.take(pending) else { return }
            loadedSource = nil
            isGlobalSearchPresented = false
            globalSearchText = pending.query
            recordRecentSearch(pending.query)
            activeGlobalSearch = pending
        }
        .onChange(of: globalSearchText) { _, newValue in
            if activeGlobalSearch != nil, newValue.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                activeGlobalSearch = nil
                globalSearchTitle = nil
            }
        }
        .task {
            refreshInstalled()
#if DEBUG
            if CommunityShelfFixture.isActive { return }
#endif
            // Check for updates without mixing the catalog into the installed list.
            await loadCatalog()
        }
        .onReceive(NotificationCenter.default.publisher(for: CommunitySourcePolicy.changed)) { _ in
            sourceNotice = nil
            refreshInstalled()
        }
        .onReceive(NotificationCenter.default.publisher(for: CommunitySourceLoader.sourcesChanged)) { _ in
            refreshInstalled()
        }
    }

    // MARK: - Browse Overview (Card Grid + Recent Searches)

    private var browseOverview: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 18) {
                if let sourceError {
                    browseNotice(sourceError, isError: true)
                } else if let sourceNotice {
                    browseNotice(sourceNotice, isError: false)
                }

                if !recentSearches.isEmpty && !installedSources.isEmpty {
                    recentSearchBar
                }

                installedGridSection
            }
            .padding(.horizontal, 28)
            .padding(.vertical, 18)
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .background(ShioriMacPalette.canvas(for: colorScheme))
        .scrollEdgeEffectStyle(.soft, for: .top)
    }

    @ViewBuilder
    private func browseNotice(_ message: String, isError: Bool) -> some View {
        let shape = RoundedRectangle(cornerRadius: 14, style: .continuous)
        let content = HStack(spacing: 8) {
            Image(systemName: isError ? "exclamationmark.triangle.fill" : "info.circle.fill")
                .foregroundStyle(isError ? .red : .secondary)
            Text(message)
                .font(ShioriMacGlass.controlFont(weight: .regular))
                .foregroundStyle(isError ? .red : .primary)
            Spacer(minLength: 8)
            Button {
                sourceError = nil
                sourceNotice = nil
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
        .padding(.vertical, 10)

        if reduceTransparency {
            content
                .background(ShioriMacPalette.cardSurface(for: colorScheme), in: shape)
                .overlay {
                    shape.strokeBorder(
                        isError ? Color.red.opacity(0.45) : ShioriMacPalette.cardBorder(for: colorScheme, contrast: colorSchemeContrast),
                        lineWidth: colorSchemeContrast == .increased ? 1.25 : 0.75
                    )
                }
        } else {
            content
                .glassEffect(
                    isError ? .regular.tint(.red.opacity(0.16)) : .regular,
                    in: shape
                )
        }
    }

    private var recentSearchBar: some View {
        HStack(spacing: 10) {
            Text("最近搜索：")
                .font(ShioriMacGlass.controlFont(weight: .semibold))
                .foregroundStyle(.secondary)

            ScrollView(.horizontal, showsIndicators: false) {
                GlassEffectContainer(spacing: 8) {
                    HStack(spacing: 8) {
                        ForEach(recentSearches, id: \.self) { term in
                            Button {
                                runGlobalSearch(term)
                            } label: {
                                Text(term)
                                    .shioriMacGlassPill(.regular)
                            }
                            .buttonStyle(.plain)
                        }
                    }
                    .padding(.vertical, 2)
                }
            }

            Button {
                recentSearchesRaw = ""
            } label: {
                Text("清空")
                    .shioriMacGlassPill(.regular)
            }
            .buttonStyle(.plain)
            .help("清空最近搜索记录")
        }
    }

    @ViewBuilder
    private var installedGridSection: some View {
        if installedSources.isEmpty {
            let crimson = ShioriMacPalette.crimson(for: colorScheme, contrast: colorSchemeContrast)
            let iconShape = RoundedRectangle(cornerRadius: 20, style: .continuous)
            VStack(spacing: 14) {
                Image(systemName: "puzzlepiece.extension")
                    .font(.system(size: 28, weight: .medium))
                    .foregroundStyle(crimson)
                    .frame(width: 68, height: 68)
                    .background(ShioriMacPalette.cardSurface(for: colorScheme), in: iconShape)
                    .overlay {
                        iconShape.strokeBorder(
                            ShioriMacPalette.cardBorder(for: colorScheme, contrast: colorSchemeContrast),
                            lineWidth: colorSchemeContrast == .increased ? 1 : 0.75
                        )
                    }

                Text("还没有安装扩展")
                    .font(.title3.weight(.bold))

                Text("添加社区图源扩展，或直接导入本地 .aix 图源包即可开始浏览与跨源搜索。")
                    .font(ShioriMacGlass.controlFont(weight: .regular))
                    .foregroundStyle(.secondary)
                    .multilineTextAlignment(.center)
                    .frame(maxWidth: 400)

                GlassEffectContainer(spacing: 10) {
                    HStack(spacing: 10) {
                        Button(action: showInstaller) {
                            Label("添加扩展", systemImage: "plus")
                                .shioriMacGlassPill(.prominent)
                        }
                        .buttonStyle(.plain)
                        .disabled(isBusy)

                        Button {
                            showsMihonExtensions = true
                        } label: {
                            Label("Mihon 图源扩展", systemImage: "puzzlepiece.extension.fill")
                                .shioriMacGlassPill(.regular)
                        }
                        .buttonStyle(.plain)
                        .disabled(isBusy)

                        Button {
                            selectingPackage = true
                        } label: {
                            Label("导入本地 .aix", systemImage: "square.and.arrow.down")
                                .shioriMacGlassPill(.regular)
                        }
                        .buttonStyle(.plain)
                        .disabled(isBusy)
                    }
                }
                .padding(.top, 4)
            }
            .frame(maxWidth: .infinity)
            .padding(.top, 90)
        } else {
            let catalogByID = Dictionary(
                (catalog?.sources ?? []).map { ($0.id, $0) },
                uniquingKeysWith: { first, _ in first }
            )
            let gridColumns = [
                GridItem(.adaptive(minimum: 300, maximum: 420), spacing: 14, alignment: .top)
            ]

            VStack(alignment: .leading, spacing: 12) {
                HStack(alignment: .firstTextBaseline) {
                    Text("已安装扩展（\(installedSources.count.formatted())）")
                        .font(ShioriMacGlass.controlFont(weight: .semibold))
                        .foregroundStyle(.secondary)
                    Spacer()
                }

                LazyVGrid(columns: gridColumns, alignment: .leading, spacing: 14) {
                    ForEach(installedSources) { source in
                        let candidate = catalogByID[source.id].flatMap { entry in
                            source.allowsCommunityUpdates && !policy.disabled.contains(source.id) && entry.version > source.version ? entry : nil
                        }
                        InstalledSourceCard(
                            source: source,
                            isPinned: policy.pinned.contains(source.id),
                            isDisabled: policy.disabled.contains(source.id),
                            isLoading: loadingID == source.id || updatingID == source.id,
                            hasUpdate: candidate != nil,
                            isBusy: isBusy,
                            onOpen: {
                                if policy.disabled.contains(source.id) {
                                    sourceError = nil
                                    sourceNotice = "「\(source.name)」已停用。点击「启用」或右键选择“启用图源”即可恢复。"
                                } else {
                                    Task { await openSource(source) }
                                }
                            },
                            onEnable: {
                                CommunitySourcePolicy.apply(.disable(false), to: source.id)
                            }
                        )
                        .contextMenu {
                            CommunitySourceActions(source: source, policy: policy) { disableCandidate = source }
                                .disabled(isBusy)
                            let sourceBooks = library.entries.filter { $0.sourceID == source.id }
                            if !sourceBooks.isEmpty {
                                Button("迁移此图源的漫画（\(sourceBooks.count) 部）…", systemImage: "arrow.triangle.2.circlepath") {
                                    migrationScope = .init(books: sourceBooks)
                                }
                                .disabled(isBusy)
                            }
                            Divider()
                            if let candidate {
                                Button("更新到 v\(candidate.version)", systemImage: "arrow.clockwise") {
                                    Task { await updateSource(source, using: candidate) }
                                }
                                .disabled(isBusy)
                                Divider()
                            }
                            Button(role: .destructive) {
                                uninstallCandidate = source
                            } label: {
                                Label(source.isMihon ? "从本机移除…" : "卸载扩展…", systemImage: "trash")
                            }
                            .disabled(isBusy)
                        }
                    }
                }
            }
        }
    }

    // MARK: - Redesigned Add Extension Sheet

    private var installer: some View {
        let installedIDs = Set(installedSources.map(\.id))
        let allSources = catalog?.sources ?? []
        let installableCount = allSources.filter { !installedIDs.contains($0.id) }.count
        let query = installQuery.trimmingCharacters(in: .whitespacesAndNewlines)

        let languageScoped = allSources.filter { selectedCatalogLanguage.matches($0) }
        let matched = languageScoped.filter { source in
            if query.isEmpty { return true }
            let localizedLangs = (source.languages ?? []).compactMap { Locale.current.localizedString(forIdentifier: $0) }
            return source.name.localizedStandardContains(query)
                || source.id.localizedStandardContains(query)
                || localizedLangs.contains { $0.localizedStandardContains(query) }
        }
        // Show installable sources first, then already-installed matches (for visibility when searching/browsing).
        let availableMatches = matched.filter { !installedIDs.contains($0.id) }
        let installedMatches = query.isEmpty ? [] : matched.filter { installedIDs.contains($0.id) }
        let displayedEntries = availableMatches + installedMatches

        let languageBuckets: [(filter: CatalogLanguageFilter, count: Int)] = CatalogLanguageFilter.allCases.compactMap { bucket in
            let count = allSources.filter { !installedIDs.contains($0.id) && bucket.matches($0) }.count
            if bucket == .all || count > 0 {
                return (bucket, count)
            }
            return nil
        }

        return VStack(alignment: .leading, spacing: 0) {
            installerHeader(installableCount: installableCount)
                .padding(.horizontal, 20)
                .padding(.top, 18)
                .padding(.bottom, 14)

            VStack(alignment: .leading, spacing: 10) {
                ShioriMacGlassSearchBar(
                    prompt: "搜索扩展名称、语言或 ID",
                    text: $installQuery,
                    isFocused: $installSearchFocused
                )

                if !allSources.isEmpty {
                    ScrollView(.horizontal, showsIndicators: false) {
                        GlassEffectContainer(spacing: 8) {
                            HStack(spacing: 8) {
                                ForEach(languageBuckets, id: \.filter.id) { bucket in
                                    let selected = selectedCatalogLanguage == bucket.filter
                                    Button {
                                        selectedCatalogLanguage = bucket.filter
                                    } label: {
                                        Text("\(bucket.filter.title) (\(bucket.count.formatted()))")
                                            .shioriMacGlassPill(selected ? .prominent : .regular)
                                    }
                                    .buttonStyle(.plain)
                                    .accessibilityAddTraits(selected ? .isSelected : [])
                                }
                            }
                            .padding(.vertical, 2)
                        }
                    }
                }
            }
            .padding(.horizontal, 20)
            .padding(.bottom, 14)

            if let error = installError ?? (catalog != nil ? catalogError : nil) {
                HStack(spacing: 8) {
                    Image(systemName: "exclamationmark.triangle.fill")
                        .foregroundStyle(.red)
                    Text(error)
                        .font(ShioriMacGlass.controlFont(weight: .regular))
                        .foregroundStyle(.red)
                }
                .padding(.horizontal, 14)
                .padding(.vertical, 9)
                .frame(maxWidth: .infinity, alignment: .leading)
                .shioriMacGlassPanel(
                    cornerRadius: 12,
                    tint: .red.opacity(0.16),
                    fallbackBorder: .red.opacity(0.45)
                )
                .padding(.horizontal, 20)
                .padding(.bottom, 12)
            }

            installerBody(displayedEntries: displayedEntries, installedIDs: installedIDs, query: query)
                .padding(.horizontal, 20)
                .frame(maxWidth: .infinity, maxHeight: .infinity)

            installerFooter(displayedCount: displayedEntries.count, query: query)
                .padding(.top, 14)
        }
        .background(ShioriMacPalette.canvas(for: colorScheme))
        .frame(minWidth: 660, idealWidth: 740, minHeight: 540, idealHeight: 620)
        .task {
            if catalog == nil { await loadCatalog() }
            syncDefaultCatalogLanguage()
        }
        .onChange(of: catalog?.sources.count) { _, _ in
            syncDefaultCatalogLanguage()
        }
    }

    private func installerHeader(installableCount: Int) -> some View {
        ZStack {
            VStack(spacing: 2) {
                Text("添加扩展")
                    .font(.headline)
                    .accessibilityAddTraits(.isHeader)
                if let catalog {
                    Text("\(catalog.name) · 共 \(installableCount.formatted()) 个可安装扩展")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }
            }
            HStack {
                Button {
                    showsInstaller = false
                } label: {
                    Image(systemName: "xmark")
                        .shioriMacGlassCircle()
                }
                .buttonStyle(.plain)
                .keyboardShortcut(.cancelAction)
                .accessibilityLabel("关闭")
                .help("关闭扩展安装页（Esc）")

                Spacer()

                Button {
                    Task { await loadCatalog() }
                } label: {
                    Group {
                        if isLoadingCatalog {
                            ProgressView().controlSize(.small)
                        } else {
                            Image(systemName: "arrow.clockwise")
                        }
                    }
                    .shioriMacGlassCircle()
                }
                .buttonStyle(.plain)
                .disabled(isBusy || isLoadingCatalog)
                .accessibilityLabel("刷新扩展目录")
                .help("刷新扩展目录")
            }
        }
    }

    @ViewBuilder
    private func installerBody(
        displayedEntries: [CommunitySourceCatalog.Entry],
        installedIDs: Set<String>,
        query: String
    ) -> some View {
        let boxShape = RoundedRectangle(cornerRadius: 16, style: .continuous)
        if catalog == nil {
            if let catalogError {
                VStack(spacing: 12) {
                    Image(systemName: "puzzlepiece.extension")
                        .font(.system(size: 28))
                        .foregroundStyle(.secondary)
                    Text("无法加载扩展目录")
                        .font(.headline)
                    Text(catalogError)
                        .font(ShioriMacGlass.controlFont(weight: .regular))
                        .foregroundStyle(.secondary)
                        .multilineTextAlignment(.center)
                    Button {
                        Task { await loadCatalog() }
                    } label: {
                        Text("重试")
                            .shioriMacGlassPill(.regular)
                    }
                    .buttonStyle(.plain)
                }
                .frame(maxWidth: .infinity, maxHeight: .infinity)
            } else {
                ProgressView("正在加载扩展目录…")
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
            }
        } else if displayedEntries.isEmpty {
            VStack(spacing: 12) {
                Image(systemName: "puzzlepiece.extension")
                    .font(.system(size: 28))
                    .foregroundStyle(.secondary)
                Text(query.isEmpty ? "当前语言下没有可安装的扩展" : "没有匹配的扩展")
                    .font(.headline)
                if selectedCatalogLanguage != .all {
                    Button {
                        selectedCatalogLanguage = .all
                    } label: {
                        Text("查看全部语言")
                            .shioriMacGlassPill(.regular)
                    }
                    .buttonStyle(.plain)
                }
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)
            .background(ShioriMacPalette.cardSurface(for: colorScheme), in: boxShape)
            .overlay { boxShape.strokeBorder(ShioriMacPalette.cardBorder(for: colorScheme), lineWidth: 0.75) }
        } else {
            ScrollView {
                LazyVStack(spacing: 0) {
                    ForEach(Array(displayedEntries.enumerated()), id: \.element.id) { index, source in
                        catalogSourceRow(source, isInstalled: installedIDs.contains(source.id))
                        if index < displayedEntries.count - 1 {
                            Divider()
                                .padding(.leading, 70)
                        }
                    }
                }
            }
            .background(ShioriMacPalette.cardSurface(for: colorScheme), in: boxShape)
            .clipShape(boxShape)
            .overlay {
                boxShape.strokeBorder(ShioriMacPalette.cardBorder(for: colorScheme), lineWidth: 0.75)
            }
        }
    }

    private func installerFooter(displayedCount: Int, query: String) -> some View {
        HStack(spacing: 12) {
            GlassEffectContainer(spacing: 8) {
                HStack(spacing: 8) {
                    Button {
                        showsInstaller = false
                        DispatchQueue.main.async { selectingPackage = true }
                    } label: {
                        Label("导入本地 .aix…", systemImage: "square.and.arrow.down")
                            .shioriMacGlassPill(.regular)
                    }
                    .buttonStyle(.plain)
                    .disabled(isBusy)

                    Button {
                        showsInstaller = false
                        DispatchQueue.main.async { showsMihonExtensions = true }
                    } label: {
                        Label("Mihon 扩展…", systemImage: "puzzlepiece.extension.fill")
                            .shioriMacGlassPill(.regular)
                    }
                    .buttonStyle(.plain)
                    .disabled(isBusy)

                    Button {
                        showsInstaller = false
                        DispatchQueue.main.async { showsIndexes = true }
                    } label: {
                        Label("自定义索引…", systemImage: "list.bullet.rectangle")
                            .shioriMacGlassPill(.regular)
                    }
                    .buttonStyle(.plain)
                    .disabled(isBusy)
                }
            }

            Spacer(minLength: 8)

            Text(
                query.isEmpty && selectedCatalogLanguage == .chinese
                    ? "已优先显示中文扩展（\(displayedCount.formatted())）"
                    : "共显示 \(displayedCount.formatted()) 个扩展"
            )
            .font(.caption)
            .foregroundStyle(.secondary)
            .monospacedDigit()
        }
        .padding(.horizontal, 20)
        .padding(.vertical, 12)
        .background(.ultraThinMaterial)
        .overlay(alignment: .top) {
            Divider()
        }
    }

    private func catalogSourceRow(_ source: CommunitySourceCatalog.Entry, isInstalled: Bool) -> some View {
        HStack(spacing: 14) {
            AsyncImage(url: source.iconAddress(relativeTo: CommunitySourceLoader.catalogURL)) { phase in
                if let image = phase.image {
                    image.resizable().scaledToFit()
                } else {
                    sourceIconPlaceholder
                }
            }
            .frame(width: 40, height: 40)
            .clipShape(RoundedRectangle(cornerRadius: 10, style: .continuous))
            .accessibilityHidden(true)

            VStack(alignment: .leading, spacing: 4) {
                HStack(alignment: .center, spacing: 8) {
                    Text(source.name)
                        .font(.system(size: 14, weight: .semibold))
                        .lineLimit(1)
                    ShioriMacGlassTag(text: "v\(source.version)", size: .compact)
                        .fixedSize(horizontal: true, vertical: false)
                }

                HStack(spacing: 6) {
                    if let languages = source.languages, !languages.isEmpty {
                        Text(
                            languages
                                .map { Locale.current.localizedString(forIdentifier: $0) ?? $0 }
                                .joined(separator: "、")
                        )
                        .font(.caption)
                        .foregroundStyle(.secondary)
                        .lineLimit(1)
                        Text("·")
                            .font(.caption)
                            .foregroundStyle(.tertiary)
                    }
                    Text(source.id)
                        .font(.system(size: 11.5, design: .monospaced))
                        .foregroundStyle(.tertiary)
                        .lineLimit(1)
                }
            }

            Spacer(minLength: 8)

            if isInstalled {
                ShioriMacGlassTag(text: "已安装", systemImage: "checkmark", tone: .teal, size: .regular)
            } else {
                let isInstallingThis = installingID == source.id
                Button {
                    Task { await install(source) }
                } label: {
                    HStack(spacing: 6) {
                        if isInstallingThis {
                            ProgressView().controlSize(.small)
                            Text("安装中…")
                        } else {
                            Text("安装")
                        }
                    }
                    .shioriMacGlassPill(isInstallingThis ? .tinted : .regular, minWidth: isInstallingThis ? 92 : 82)
                }
                .buttonStyle(.plain)
                .disabled(isBusy)
            }
        }
        .padding(.horizontal, 16)
        .padding(.vertical, 12)
        .contentShape(Rectangle())
    }

    private var sourceIconPlaceholder: some View {
        RoundedRectangle(cornerRadius: 10, style: .continuous)
            .fill(.quaternary)
            .overlay {
                Image(systemName: "puzzlepiece.extension").foregroundStyle(.secondary)
            }
    }

    // MARK: - Actions

    private func submitGlobalSearch() {
        runGlobalSearch(globalSearchText)
    }

    private func runGlobalSearch(_ raw: String) {
        guard let submitted = CommunityGlobalSearchRequest(raw) else { return }
        globalSearchText = submitted.query
        isGlobalSearchPresented = false
        recordRecentSearch(submitted.query)
        activeGlobalSearch = submitted
    }

    private func clearGlobalSearch() {
        activeGlobalSearch = nil
        globalSearchTitle = nil
        globalSearchText = ""
        isGlobalSearchPresented = false
    }

    private func recordRecentSearch(_ query: String) {
        let cleaned = query.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !cleaned.isEmpty else { return }
        var list = recentSearches.filter { $0.caseInsensitiveCompare(cleaned) != .orderedSame }
        list.insert(cleaned, at: 0)
        recentSearchesRaw = list.prefix(8).joined(separator: "\n")
    }

    private func syncDefaultCatalogLanguage() {
        guard !hasInitializedCatalogLanguage, let allSources = catalog?.sources, !allSources.isEmpty else { return }
        hasInitializedCatalogLanguage = true
        let installedIDs = Set(installedSources.map(\.id))
        let hasInstallableChinese = allSources.contains { !installedIDs.contains($0.id) && CatalogLanguageFilter.chinese.matches($0) }
        selectedCatalogLanguage = hasInstallableChinese ? .chinese : .all
    }

    private func showInstaller() {
        refreshInstalled()
        installQuery = ""
        installError = nil
        hasInitializedCatalogLanguage = false
        syncDefaultCatalogLanguage()
        showsInstaller = true
    }

    private func openSource(_ source: InstalledCommunitySource) async {
        guard !isBusy else { return }
        if source.isMihon && SuwayomiConnections.shared.needsAttention {
            showsMihonExtensions = true
            return
        }
        loadingID = source.id
        sourceError = nil
        sourceNotice = nil
        defer { loadingID = nil }
        do {
            loadedSource = try await CommunitySourceLoader.openInstalled(source.id)
        } catch {
            sourceError = "打开扩展失败：\(error.localizedDescription)"
            refreshInstalled()
        }
    }

    private func install(_ entry: CommunitySourceCatalog.Entry) async {
        guard !isBusy else { return }
        installingID = entry.id
        installError = nil
        defer { installingID = nil }
        do {
            _ = try await CommunitySourceLoader.load(downloadPath: entry.downloadURL, sourceID: entry.id)
            refreshInstalled()
            library.refreshMissingCovers(overrides: coverOverrides, installedSource: entry.id)
        } catch {
            installError = "安装「\(entry.name)」失败：\(error.localizedDescription)"
        }
    }

    private func updateSource(_ source: InstalledCommunitySource, using entry: CommunitySourceCatalog.Entry) async {
        guard !isBusy else { return }
        updatingID = source.id
        sourceError = nil
        sourceNotice = nil
        defer { updatingID = nil }

        do {
            try await CommunitySourceLoader.update(
                downloadPath: entry.downloadURL,
                sourceID: source.id,
                expectedVersion: entry.version
            )
            refreshInstalled()
            library.refreshMissingCovers(overrides: coverOverrides, installedSource: source.id)
            sourceNotice = "已将「\(source.name)」更新到 v\(entry.version)。"
        } catch {
            sourceError = "更新失败，未替换已安装的插件：\(error.localizedDescription)"
            refreshInstalled()
        }
    }

    private func uninstall(_ source: InstalledCommunitySource) {
        guard !isBusy else { return }
        sourceError = nil
        sourceNotice = nil
        do {
            try CommunitySourceLoader.uninstall(source.id)
            refreshInstalled()
        } catch {
            sourceError = "卸载扩展失败：\(error.localizedDescription)"
        }
    }

    private func refreshInstalled() {
        do {
            policy = CommunitySourcePolicy()
            installedSources = policy.ordered(try CommunitySourceLoader.installedSources())
        } catch {
            sourceError = "读取已安装扩展失败：\(error.localizedDescription)"
        }
    }

    private func loadCatalog() async {
        guard !isLoadingCatalog else { return }
        isLoadingCatalog = true
        catalogError = nil
        defer { isLoadingCatalog = false }

        let request = URLRequest(
            url: CommunitySourceLoader.catalogURL,
            cachePolicy: .reloadIgnoringLocalCacheData
        )
        do {
            let (data, response) = try await URLSession.shared.data(for: request)
            guard let http = response as? HTTPURLResponse,
                  (200..<300).contains(http.statusCode) else {
                throw URLError(.badServerResponse)
            }
            catalog = try JSONDecoder().decode(CommunitySourceCatalog.self, from: data)
        } catch {
            guard !Task.isCancelled else { return }
            catalogError = "加载扩展目录失败：\(error.localizedDescription)"
        }
    }
}

private struct InstalledSourceCard: View {
    let source: InstalledCommunitySource
    let isPinned: Bool
    let isDisabled: Bool
    let isLoading: Bool
    let hasUpdate: Bool
    let isBusy: Bool
    let onOpen: () -> Void
    let onEnable: () -> Void

    @Environment(\.colorScheme) private var colorScheme
    @Environment(\.colorSchemeContrast) private var colorSchemeContrast
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var isHovered = false

    private var subtitleText: String {
        var parts: [String] = []
        if isPinned { parts.append("已置顶") }
        if !source.languages.isEmpty {
            parts.append(
                source.languages
                    .map { Locale.current.localizedString(forIdentifier: $0) ?? $0 }
                    .joined(separator: "、")
            )
        }
        return parts.isEmpty ? source.id : parts.joined(separator: " · ")
    }

    var body: some View {
        let tone = ShioriMacPalette.SourceTone.forSource(id: source.id, name: source.name)
        let crimson = ShioriMacPalette.crimson(for: colorScheme)
        let shape = RoundedRectangle(cornerRadius: 14, style: .continuous)

        HStack(spacing: 12) {
            Button(action: onOpen) {
                HStack(spacing: 12) {
                    Group {
                        if let icon = NSImage(contentsOf: source.iconURL) {
                            Image(nsImage: icon).resizable().scaledToFit()
                        } else {
                            RoundedRectangle(cornerRadius: 10, style: .continuous)
                                .fill(.quaternary)
                                .overlay {
                                    Image(systemName: "puzzlepiece.extension").foregroundStyle(.secondary)
                                }
                        }
                    }
                    .frame(width: 40, height: 40)
                    .clipShape(RoundedRectangle(cornerRadius: 10, style: .continuous))
                    .opacity(isDisabled ? 0.5 : 1)
                    .accessibilityHidden(true)

                    VStack(alignment: .leading, spacing: 6) {
                        HStack(alignment: .center, spacing: 5) {
                            if isPinned {
                                Image(systemName: "pin.fill")
                                    .font(.caption2)
                                    .foregroundStyle(crimson)
                                    .accessibilityLabel("已置顶")
                            }
                            Text(source.name)
                                .font(.system(size: 14, weight: .semibold))
                                .foregroundStyle(isDisabled ? .secondary : .primary)
                                .lineLimit(1)
                                .truncationMode(.tail)
                        }

                        HStack(alignment: .center, spacing: 6) {
                            GlassEffectContainer(spacing: 5) {
                                HStack(spacing: 5) {
                                    if source.isMihon {
                                        ShioriMacGlassTag(text: SuwayomiConnections.shared.browseLabel, tone: .indigo, size: .compact)
                                            .fixedSize(horizontal: true, vertical: false)
                                    }
                                    ShioriMacGlassTag(text: "v\(source.version)", tone: tone, size: .compact)
                                        .fixedSize(horizontal: true, vertical: false)
                                }
                            }
                            .fixedSize(horizontal: true, vertical: false)
                            .layoutPriority(1)

                            Text(subtitleText)
                                .font(.caption)
                                .foregroundStyle(.secondary)
                                .lineLimit(1)
                                .truncationMode(.tail)
                        }
                    }
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .help(source.name)
                }
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .disabled(isBusy)

            if isDisabled {
                Button(action: onEnable) {
                    Text("启用")
                        .shioriMacGlassPill(.regular)
                        .fixedSize(horizontal: true, vertical: false)
                }
                .buttonStyle(.plain)
                .disabled(isBusy)
            } else if isLoading {
                ProgressView().controlSize(.small)
            } else {
                GlassEffectContainer(spacing: 8) {
                    HStack(spacing: 8) {
                        if hasUpdate {
                            ShioriMacGlassTag(text: "有更新", tone: .amber, size: .compact)
                                .fixedSize(horizontal: true, vertical: false)
                        }
                        ShioriMacActionCircle(systemImage: "chevron.right", fontSize: 9.5, isHovered: isHovered)
                    }
                }
                .fixedSize(horizontal: true, vertical: false)
                .allowsHitTesting(false)
            }
        }
        .padding(.horizontal, 14)
        .padding(.vertical, 13)
        .background(ShioriMacPalette.cardSurface(for: colorScheme), in: shape)
        .overlay {
            shape.strokeBorder(
                isHovered && !isDisabled
                    ? crimson.opacity(colorSchemeContrast == .increased ? 0.75 : 0.36)
                    : ShioriMacPalette.cardBorder(for: colorScheme, contrast: colorSchemeContrast),
                lineWidth: colorSchemeContrast == .increased ? 1.25 : 0.75
            )
        }
        .shadow(
            color: .black.opacity(isHovered && !isDisabled ? (colorScheme == .dark ? 0.38 : 0.10) : (colorScheme == .dark ? 0.20 : 0.04)),
            radius: isHovered && !isDisabled ? 12 : 5,
            y: isHovered && !isDisabled ? 5 : 2
        )
        .offset(y: isHovered && !isDisabled && !reduceMotion ? -2 : 0)
        .animation(reduceMotion ? nil : .easeOut(duration: 0.16), value: isHovered)
        .onHover { isHovered = $0 }
    }
}
