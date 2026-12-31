import AidokuMacRunner
import SwiftUI

struct MobileSourcesView: View {
    enum BrowseTab: Hashable {
        case sources
        case mihon
        case updates
        case server(ReadingServer)
        case opds
    }

    private enum SourceLanguageFilter: Hashable {
        case all
        case chinese
        case multilingual
    }

    @Environment(\.colorScheme) private var colorScheme
    @Environment(\.horizontalSizeClass) private var horizontalSizeClass
    @Environment(MobileTabCoordinator.self) private var tabCoordinator
    @EnvironmentObject private var library: CommunityLibrary
    @EnvironmentObject private var coverOverrides: CommunityCoverOverrides
    @State private var activeTab: BrowseTab = .sources
    @State private var languageFilter: SourceLanguageFilter = .all
    @State private var adultRatingFilter: CommunitySourceAdultRating? = nil
    @State private var hasShownMihon = false
    @State private var hasShownOPDS = false
    @State private var shownServers: Set<ReadingServer> = []
    @State private var selectingPackage = false
    @State private var showsIndexes = false
    @State private var searchText = ""
    @State private var mihonSearchText = ""

    @State private var installed: [InstalledCommunitySource] = []
    @State private var removing: InstalledCommunitySource?
    @State private var disableCandidate: InstalledCommunitySource?
    @State private var policy = CommunitySourcePolicy()
    @State private var catalogEntries: [CommunitySourceCatalog.Entry] = []
    @State private var isLoadingCatalog = false
    @State private var isUpdatingAll = false
    @State private var catalogLoadFailed = false
    @State private var catalogTask: Task<Void, Never>?
    @State private var activeSourceIDs: Set<String> = []
    @State private var errorMessage: String?
    @State private var openingSourceRoute: MobileOpenedSourceRoute?
    @State private var migrationScope: CommunityMigrationScope?

    private let bentoColumns = [
        GridItem(.flexible(), spacing: 12),
        GridItem(.flexible(), spacing: 12)
    ]

    private var catalogByID: [String: CommunitySourceCatalog.Entry] {
        Dictionary(catalogEntries.map { ($0.id, $0) }, uniquingKeysWith: { first, _ in first })
    }

    private var updatableEntries: [CommunitySourceCatalog.Entry] {
        installed.compactMap { local in
            guard local.allowsCommunityUpdates, !policy.disabled.contains(local.id), let entry = catalogByID[local.id], entry.version > local.version else { return nil }
            return entry
        }
    }

    private var swipeableTabs: [BrowseTab] {
        var tabs: [BrowseTab] = [.sources, .mihon]
        if !updatableEntries.isEmpty || activeTab == .updates {
            tabs.append(.updates)
        }
        tabs.append(contentsOf: [.server(.komga), .server(.kavita), .server(.suwayomi), .opds])
        return tabs
    }

    private var canSwipeBackward: Bool {
        MobileHorizontalSwipePolicy.adjacentItem(in: swipeableTabs, from: activeTab, step: -1) != nil
    }

    private var canSwipeForward: Bool {
        MobileHorizontalSwipePolicy.adjacentItem(in: swipeableTabs, from: activeTab, step: 1) != nil
    }

    private func stepBrowseTab(by step: Int) {
        guard let next = MobileHorizontalSwipePolicy.adjacentItem(in: swipeableTabs, from: activeTab, step: step) else {
            return
        }
        selectBrowseTab(next)
    }

    private func selectBrowseTab(_ next: BrowseTab) {
        withAnimation(.snappy(duration: 0.2)) {
            activeTab = next
        }
    }

    private var navigationTitleText: String {
        switch activeTab {
        case .sources, .updates: "浏览"
        case .mihon: "Mihon 扩展"
        case .server(let service): service.rawValue
        case .opds: "OPDS 书库"
        }
    }

    private var activeSearchBinding: Binding<String> {
        activeTab == .mihon ? $mihonSearchText : $searchText
    }

    private var activeSearchPrompt: String {
        activeTab == .mihon ? "搜索 Mihon 扩展或已装图源" : "查找图源名称或语言"
    }

    var body: some View {
        let isSourcesGalleryActive = activeTab == .sources || activeTab == .updates
        VStack(spacing: 0) {
            smartPillStrip
                .padding(.vertical, 4)

            ZStack {
                Group {
                    if horizontalSizeClass == .regular {
                        padGallery
                            .refreshable { await refreshAll() }
                    } else {
                        sourcesGalleryContent
                    }
                }
                .frame(maxWidth: .infinity, maxHeight: .infinity)
                .opacity(isSourcesGalleryActive ? 1 : 0)
                .allowsHitTesting(isSourcesGalleryActive)
                .accessibilityHidden(!isSourcesGalleryActive)

                if activeTab == .mihon || hasShownMihon {
                    MihonExtensionsView(
                        embedded: true,
                        isEmbeddedActive: activeTab == .mihon,
                        externalSearchQuery: mihonSearchText
                    ) { sourceID in
                        reloadInstalled()
                        Task { await openInstalled(sourceID) }
                    }
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
                    .opacity(activeTab == .mihon ? 1 : 0)
                    .allowsHitTesting(activeTab == .mihon)
                    .accessibilityHidden(activeTab != .mihon)
                }

                ForEach([ReadingServer.komga, .kavita, .suwayomi], id: \.self) { service in
                    let isActive = activeTab == .server(service)
                    if isActive || shownServers.contains(service) {
                        ReadingServerView(service: service, embedded: true)
                            .scrollContentBackground(.hidden)
                            .background(ShioriTheme.canvas)
                            .frame(maxWidth: .infinity, maxHeight: .infinity)
                            .opacity(isActive ? 1 : 0)
                            .allowsHitTesting(isActive)
                            .accessibilityHidden(!isActive)
                    }
                }

                if activeTab == .opds || hasShownOPDS {
                    MobileOPDSView(isActive: activeTab == .opds)
                        .scrollContentBackground(.hidden)
                        .background(ShioriTheme.canvas)
                        .frame(maxWidth: .infinity, maxHeight: .infinity)
                        .opacity(activeTab == .opds ? 1 : 0)
                        .allowsHitTesting(activeTab == .opds)
                        .accessibilityHidden(activeTab != .opds)
                }
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)
            .mobileHorizontalSwipeSwitch(
                isEnabled: true,
                canStepBackward: canSwipeBackward,
                canStepForward: canSwipeForward
            ) { step in
                stepBrowseTab(by: step)
            }
        }
        .onChange(of: activeTab) { _, next in
            switch next {
            case .mihon:
                hasShownMihon = true
            case .opds:
                hasShownOPDS = true
            case .server(let service):
                shownServers.insert(service)
            case .sources, .updates:
                break
            }
        }
        .background(ShioriTheme.canvas)
        .scrollDismissesKeyboard(.interactively)
        .mobileTapBlankToDismissKeyboard()
        .navigationTitle(navigationTitleText)
        .navigationBarTitleDisplayMode(.large)
        .searchable(text: activeSearchBinding, prompt: activeSearchPrompt)
        .toolbar {
            ToolbarItemGroup(placement: .topBarTrailing) {
                if isSourcesGalleryActive {
                    Button("刷新", systemImage: "arrow.clockwise") {
                        Task { await refreshAll() }
                    }
                    .disabled(isLoadingCatalog || isUpdatingAll)
                }
                Menu {
                    CommunityMigrationMenu(entries: library.entries, scope: $migrationScope)
                    Divider()
                    Button("Mihon 图源扩展", systemImage: "puzzlepiece.extension.fill") { selectBrowseTab(.mihon) }
                        .disabled(!activeSourceIDs.isEmpty || isUpdatingAll)
                    Button("导入 .aix 图源包", systemImage: "square.and.arrow.down") { selectingPackage = true }
                        .disabled(!activeSourceIDs.isEmpty || isUpdatingAll)
                    Button("自定义图源索引", systemImage: "list.bullet.rectangle") { showsIndexes = true }
                        .disabled(!activeSourceIDs.isEmpty || isUpdatingAll)
                    Divider()
                    Button("Komga", systemImage: "server.rack") { selectBrowseTab(.server(.komga)) }
                    Button("Kavita", systemImage: "books.vertical.fill") { selectBrowseTab(.server(.kavita)) }
                    Button("Suwayomi", systemImage: "book.pages") { selectBrowseTab(.server(.suwayomi)) }
                    Button("OPDS 书库", systemImage: "externaldrive.connected.to.line.below") { selectBrowseTab(.opds) }
                    if !updatableEntries.isEmpty {
                        Divider()
                        Button("全部更新 (\(updatableEntries.count))", systemImage: "arrow.down.circle") {
                            Task { await updateAllSources() }
                        }
                        .disabled(isUpdatingAll)
                    }
                } label: {
                    Label("图源与服务器", systemImage: "ellipsis.circle")
                }
            }
        }
        .navigationDestination(item: $openingSourceRoute) { route in
            MobileSourceContentView(loaded: route.loaded)
        }
        .onAppear {
            reloadInstalled()
            if catalogEntries.isEmpty && catalogTask == nil {
                triggerCatalogFetch()
            }
        }
        .sheet(isPresented: $showsIndexes) { CommunityCustomIndexesView() }
        .sheet(item: $migrationScope) { scope in
            CommunityMigrationView(scope: scope)
        }
        .modifier(CommunitySourceImporter(selecting: $selectingPackage))
        .modifier(CommunityDisableSourceConfirmation(candidate: $disableCandidate))
        .onReceive(NotificationCenter.default.publisher(for: CommunitySourcePolicy.changed)) { _ in
            reloadInstalled()
        }
        .onReceive(NotificationCenter.default.publisher(for: CommunitySourceLoader.sourcesChanged)) { _ in
            reloadInstalled()
        }
        .onChange(of: updatableEntries.count) { _, count in
            if count == 0, activeTab == .updates {
                activeTab = .sources
            }
        }
        .alert(removing?.isMihon == true ? "从本机移除图源？" : "卸载图源？", isPresented: Binding(get: { removing != nil }, set: { if !$0 { removing = nil } }), presenting: removing) { source in
            Button("取消", role: .cancel) {}
            Button(source.isMihon ? "从本机移除" : "卸载", role: .destructive) {
                guard !activeSourceIDs.contains(source.id) else { return }
                uninstall(source.id)
            }
        } message: { source in
            if source.isMihon {
                Text(source.localRemovalMessage)
            } else {
                Text("\(library.sourceImpact(source.id))\n将移除「\(source.name)」。收藏、历史、阅读进度和已下载章节会保留。重新安装前无法在线阅读或检查新章。")
            }
        }
        .alert("图源操作失败", isPresented: Binding(
            get: { errorMessage != nil },
            set: { if !$0 { errorMessage = nil } }
        )) {
            Button("好", role: .cancel) { errorMessage = nil }
        } message: {
            Text(errorMessage ?? "")
        }
    }

    private var padGallery: some View {
        GeometryReader { proxy in
            padGallery(width: proxy.size.width)
        }
    }

    private func padGallery(width: CGFloat) -> some View {
        let sources = filteredInstalled().filter { source in
            activeTab != .updates || (source.allowsCommunityUpdates && !policy.disabled.contains(source.id) && (catalogByID[source.id]?.version ?? 0) > source.version)
        }
        let entries = filteredDiscoveryCatalog()
        let layout = MobileSourceBookLayout(width: width, isPad: true)
        let columns = Array(repeating: GridItem(.flexible(), spacing: layout.spacing, alignment: .top), count: layout.columns)
        return List {
            if !sources.isEmpty {
                Section {
                    LazyVGrid(columns: columns, spacing: layout.rowSpacing) {
                        ForEach(sources, id: \.id) { source in
                            padInstalledSource(source, iconSize: layout.directoryIconSize)
                        }
                    }
                    .padding(.horizontal, layout.sideMargin)
                    .padding(.vertical, 12)
                    .listRowInsets(EdgeInsets())
                } header: {
                    Text(activeTab == .updates ? "可更新" : "我的图源").font(.title2.bold()).foregroundStyle(.primary)
                }
            }
            if activeTab != .updates || sources.isEmpty {
                Section {
                    if isLoadingCatalog && catalogEntries.isEmpty {
                        ProgressView("正在加载社区图源索引…")
                    } else if catalogLoadFailed && catalogEntries.isEmpty {
                        Button("重新加载图源目录", systemImage: "arrow.clockwise") { triggerCatalogFetch(force: true) }
                    } else if activeTab == .updates || entries.isEmpty {
                        Text(activeTab == .updates ? "暂无匹配的更新" : "没有更多匹配的图源").foregroundStyle(.secondary)
                    } else {
                        LazyVGrid(columns: columns, spacing: layout.rowSpacing) {
                            ForEach(entries, id: \.id) { entry in
                                padCatalogTile(entry, iconSize: layout.directoryIconSize)
                            }
                        }
                        .padding(.horizontal, layout.sideMargin)
                        .padding(.vertical, 12)
                        .listRowInsets(EdgeInsets())
                    }
                } header: {
                    if activeTab != .updates { Text("社区目录").font(.title2.bold()).foregroundStyle(.primary) }
                }
            }
        }.listStyle(.plain)
    }

    private func padInstalledSource(_ source: InstalledCommunitySource, iconSize: CGFloat = 88) -> some View {
        let entry = source.allowsCommunityUpdates ? catalogByID[source.id] : nil
        let disabled = policy.disabled.contains(source.id)
        return VStack(spacing: 6) {
            Button { Task { await openInstalled(source.id) } } label: {
                VStack(spacing: 8) {
                    sourceIcon(url: source.iconURL, size: iconSize)
                        .overlay(alignment: .topTrailing) { pinBadge(source.id) }
                    Text(source.name).font(.headline).lineLimit(1)
                    if source.isMihon {
                        ShioriTagPill(text: SuwayomiConnections.shared.browseLabel, tone: .indigo)
                    }
                }
            }.buttonStyle(.plain).disabled(disabled)
            if activeSourceIDs.contains(source.id) {
                ProgressView().controlSize(.small)
            } else {
                Menu {
                    CommunitySourceActions(source: source, policy: policy) { disableCandidate = source }
                    let sourceBooks = library.entries.filter { $0.sourceID == source.id }
                    if !sourceBooks.isEmpty {
                        Button("迁移此图源的漫画（\(sourceBooks.count) 部）…", systemImage: "arrow.triangle.2.circlepath") {
                            migrationScope = .init(books: sourceBooks)
                        }
                    }
                    if !disabled, let entry, entry.version > source.version {
                        Button("更新到 v\(entry.version)", systemImage: "arrow.down.circle") { Task { await updateSource(entry) } }
                    }
                    Button(source.isMihon ? "从本机移除" : "卸载图源", systemImage: "trash", role: .destructive) { removing = source }
                } label: {
                    Text(disabled ? "已停用" : ((entry?.version ?? 0) > source.version ? "可更新" : "v\(source.version)"))
                    Image(systemName: "ellipsis")
                }.font(.subheadline).buttonStyle(.glass)
            }
        }.disabled(activeSourceIDs.contains(source.id))
    }

    private func padCatalogTile(_ entry: CommunitySourceCatalog.Entry, iconSize: CGFloat) -> some View {
        let local = installed.first { $0.id == entry.id }
        return VStack(alignment: .leading, spacing: 9) {
            HStack {
                Spacer(minLength: 0)
                sourceIcon(url: entry.iconAddress(relativeTo: CommunitySourceLoader.catalogURL), size: iconSize)
                Spacer(minLength: 0)
            }

            Text(entry.name)
                .font(.headline)
                .lineLimit(2)
                .frame(maxWidth: .infinity, alignment: .leading)

            Text("v\(entry.version) · \(languageDisplay(entry.languages))")
                .font(.subheadline)
                .foregroundStyle(.secondary)
                .lineLimit(1)

            ShioriTagPill(
                text: effectiveCatalogRating(entry).shortTitle,
                tone: adultRatingTone(effectiveCatalogRating(entry))
            )

            if activeSourceIDs.contains(entry.id) {
                ProgressView()
                    .frame(maxWidth: .infinity)
            } else if let local {
                Button(entry.version > local.version ? "更新" : "打开") {
                    Task {
                        if entry.version > local.version {
                            await updateSource(entry)
                        } else {
                            await openInstalled(entry.id)
                        }
                    }
                }
                .frame(maxWidth: .infinity)
            } else {
                Button("获取") { Task { await installSource(entry) } }
                    .frame(maxWidth: .infinity)
            }
        }
        .padding(10)
        .shioriCardTray(cornerRadius: 16)
        .buttonStyle(.glass)
    }

    private var smartPillStrip: some View {
        ScrollViewReader { scrollProxy in
            ScrollView(.horizontal, showsIndicators: false) {
                GlassEffectContainer(spacing: 8) {
                    HStack(spacing: 8) {
                        ShioriSmartPill(
                            title: "全部图源",
                            isSelected: activeTab == .sources && languageFilter == .all
                        ) {
                            MobileHaptics.selection()
                            withAnimation(.snappy(duration: 0.2)) {
                                activeTab = .sources
                                languageFilter = .all
                            }
                        }
                        .id(BrowseTab.sources)

                        ShioriSmartPill(
                            title: "Mihon 扩展",
                            isSelected: activeTab == .mihon
                        ) {
                            MobileHaptics.selection()
                            selectBrowseTab(.mihon)
                        }
                        .id(BrowseTab.mihon)

                        if !updatableEntries.isEmpty || activeTab == .updates {
                            ShioriSmartPill(
                                title: "待更新 \(updatableEntries.count)",
                                isSelected: activeTab == .updates,
                                style: .alertDot
                            ) {
                                MobileHaptics.selection()
                                selectBrowseTab(.updates)
                            }
                            .id(BrowseTab.updates)
                        }

                        ForEach([ReadingServer.komga, .kavita, .suwayomi], id: \.self) { service in
                            let tab = BrowseTab.server(service)
                            ShioriSmartPill(
                                title: service.rawValue,
                                isSelected: activeTab == tab
                            ) {
                                MobileHaptics.selection()
                                selectBrowseTab(tab)
                            }
                            .id(tab)
                        }

                        ShioriSmartPill(
                            title: "OPDS 书库",
                            isSelected: activeTab == .opds
                        ) {
                            MobileHaptics.selection()
                            selectBrowseTab(.opds)
                        }
                        .id(BrowseTab.opds)

                        ShioriSmartPill(
                            title: "中文",
                            isSelected: activeTab == .sources && languageFilter == .chinese
                        ) {
                            MobileHaptics.selection()
                            withAnimation(.snappy(duration: 0.2)) {
                                if activeTab == .sources && languageFilter == .chinese {
                                    languageFilter = .all
                                } else {
                                    activeTab = .sources
                                    languageFilter = .chinese
                                }
                            }
                        }

                        ForEach(CommunitySourceAdultRating.allCases) { rating in
                            ShioriSmartPill(
                                title: rating.shortTitle,
                                isSelected: activeTab == .sources && adultRatingFilter == rating,
                                style: .pastel(adultRatingTone(rating))
                            ) {
                                MobileHaptics.selection()
                                withAnimation(.snappy(duration: 0.2)) {
                                    if activeTab != .sources {
                                        activeTab = .sources
                                        adultRatingFilter = rating
                                    } else {
                                        adultRatingFilter = (adultRatingFilter == rating) ? nil : rating
                                    }
                                }
                            }
                        }

                        ShioriSmartPill(
                            title: "多语言",
                            isSelected: activeTab == .sources && languageFilter == .multilingual
                        ) {
                            MobileHaptics.selection()
                            withAnimation(.snappy(duration: 0.2)) {
                                if activeTab == .sources && languageFilter == .multilingual {
                                    languageFilter = .all
                                } else {
                                    activeTab = .sources
                                    languageFilter = .multilingual
                                }
                            }
                        }
                    }
                    .padding(.horizontal, 16)
                }
            }
            .onChange(of: activeTab) { _, next in
                withAnimation(.snappy(duration: 0.22)) {
                    scrollProxy.scrollTo(next, anchor: .center)
                }
            }
        }
    }

    private var sourcesGalleryContent: some View {
        let matchingInstalled = filteredInstalled()
        let discoveryCatalog = filteredDiscoveryCatalog()
        let hasKeyword = !searchText.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty

        return ScrollViewReader { scrollProxy in
            ScrollView {
                VStack(alignment: .leading, spacing: 20) {
                    Color.clear
                        .frame(height: 0)
                        .id("shiori-browse-top")

                    if activeTab == .updates {
                        updatesOnlySection(matchingInstalled)
                    } else {
                        if !matchingInstalled.isEmpty {
                            installedBentoSection(matchingInstalled)
                        } else if installed.isEmpty && !hasKeyword && languageFilter == .all {
                            emptyInstalledPromptCard
                        }

                        catalogDiscoverySection(entries: discoveryCatalog, hasKeyword: hasKeyword)
                    }
                }
                .padding(.horizontal, 16)
                .padding(.top, 4)
                .padding(.bottom, 24)
            }
            .refreshable {
                await refreshAll()
            }
            .onChange(of: tabCoordinator.scrollToTopRevision[.browse]) { _, _ in
                withAnimation(.easeOut(duration: 0.25)) {
                    scrollProxy.scrollTo("shiori-browse-top", anchor: .top)
                }
            }
        }
    }

    private var emptyInstalledPromptCard: some View {
        HStack(spacing: 12) {
            ZStack {
                Circle()
                    .fill(ShioriTheme.softCrimsonFill(for: colorScheme))
                    .frame(width: 42, height: 42)
                Image(systemName: "puzzlepiece.extension.fill")
                    .font(.headline)
                    .foregroundStyle(Color.accentColor)
            }

            VStack(alignment: .leading, spacing: 3) {
                Text("尚未安装图源")
                    .font(.subheadline.weight(.semibold))
                Text("从下方社区目录点击「获取」即可安装漫画或轻小说图源。")
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }
            Spacer(minLength: 0)
        }
        .padding(14)
        .shioriCardTray(cornerRadius: 18)
    }

    private func updatesOnlySection(_ items: [InstalledCommunitySource]) -> some View {
        let outdated = items.filter { local in
            if let entry = catalogByID[local.id] { return local.allowsCommunityUpdates && !policy.disabled.contains(local.id) && entry.version > local.version }
            return false
        }
        return VStack(alignment: .leading, spacing: 12) {
            HStack {
                Text("待更新图源")
                    .font(.headline)
                Spacer()
                if outdated.count > 1 {
                    Button {
                        Task { await updateAllSources() }
                    } label: {
                        Text(isUpdatingAll ? "正在更新…" : "全部更新 (\(outdated.count))")
                            .font(.footnote.weight(.semibold))
                            .foregroundStyle(Color.accentColor)
                    }
                    .disabled(isUpdatingAll)
                }
            }

            if outdated.isEmpty {
                ContentUnavailableView(
                    "所有图源均为最新",
                    systemImage: "checkmark.seal",
                    description: Text("当前已安装图源没有待安装的新版本。")
                )
                .padding(.vertical, 28)
            } else {
                LazyVGrid(columns: bentoColumns, spacing: 12) {
                    ForEach(outdated) { source in
                        installedBentoTile(source)
                    }
                }
            }
        }
    }

    private func installedBentoSection(_ items: [InstalledCommunitySource]) -> some View {
        let updatesCount = updatableEntries.count
        return VStack(alignment: .leading, spacing: 12) {
            HStack(alignment: .firstTextBaseline) {
                Text("我的图源")
                    .font(.title3.weight(.bold))

                Spacer()

                if updatesCount > 0 {
                    Button {
                        Task { await updateAllSources() }
                    } label: {
                        Text(isUpdatingAll ? "更新中…" : "全部更新 (\(updatesCount))")
                            .font(.footnote.weight(.semibold))
                            .foregroundStyle(Color.accentColor)
                    }
                    .buttonStyle(.plain)
                    .disabled(isUpdatingAll)
                } else {
                    Text("已装 \(items.count) 个")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                        .monospacedDigit()
                }
            }

            LazyVGrid(columns: bentoColumns, spacing: 12) {
                ForEach(items) { source in
                    installedBentoTile(source)
                }
            }
        }
    }

    @ViewBuilder private func pinBadge(_ id: String) -> some View {
        if policy.pinned.contains(id) {
            Image(systemName: "pin.fill").font(.caption2).padding(4)
                .background(.regularMaterial, in: Circle()).accessibilityLabel("已置顶")
        }
    }

    private func installedBentoTile(_ source: InstalledCommunitySource) -> some View {
        let catalogMatch = source.allowsCommunityUpdates ? catalogByID[source.id] : nil
        let disabled = policy.disabled.contains(source.id)
        let hasUpdate = !disabled && (catalogMatch?.version ?? 0) > source.version
        let isBusy = activeSourceIDs.contains(source.id)
        let adultRating = effectiveInstalledRating(source)

        return VStack(alignment: .leading, spacing: 12) {
            HStack(alignment: .top) {
                sourceIcon(url: source.iconURL, size: 42)
                    .overlay(alignment: .topTrailing) { pinBadge(source.id) }

                Spacer(minLength: 6)

                if isBusy {
                    ProgressView()
                        .controlSize(.small)
                        .frame(width: 28, height: 28)
                } else if disabled {
                    Button("启用") { CommunitySourcePolicy.apply(.disable(false), to: source.id) }
                        .font(.caption.bold()).buttonStyle(.glass)
                } else if hasUpdate, let entry = catalogMatch {
                    Button {
                        Task { await updateSource(entry) }
                    } label: {
                        Text("更新")
                            .font(.caption2.weight(.bold))
                            .foregroundStyle(.white)
                            .padding(.horizontal, 10)
                            .padding(.vertical, 5)
                            .background(Capsule().fill(Color.accentColor))
                            .frame(minWidth: 44, minHeight: 44)
                            .contentShape(Rectangle())
                    }
                    .buttonStyle(.plain)
                } else {
                    ZStack {
                        Circle()
                            .fill(Color.primary.opacity(colorScheme == .dark ? 0.10 : 0.05))
                            .frame(width: 26, height: 26)
                        Image(systemName: "arrow.up.right")
                            .font(.caption2.weight(.bold))
                            .foregroundStyle(.secondary)
                    }
                }
            }

            Text(source.name)
                .font(.subheadline.weight(.bold))
                .foregroundStyle(.primary)
                .lineLimit(1)

            HStack(spacing: 5) {
                if source.isMihon {
                    ShioriTagPill(text: SuwayomiConnections.shared.browseLabel, tone: .indigo)
                }
                ShioriTagPill(
                    text: adultRating.shortTitle,
                    tone: adultRatingTone(adultRating)
                )
                Text(languageDisplay(source.languages))
                    .font(.caption2)
                    .foregroundStyle(.secondary)
                    .lineLimit(1)
                Spacer(minLength: 4)
                Text(disabled ? "已停用" : "v\(source.version)")
                    .font(.caption2)
                    .foregroundStyle(.secondary)
                    .monospacedDigit()
            }
        }
        .padding(13)
        .contentShape(RoundedRectangle(cornerRadius: 18, style: .continuous))
        .shioriCardTray(cornerRadius: 18)
        .onTapGesture {
            guard !isBusy, !disabled else { return }
            Task { await openInstalled(source.id) }
        }
        .contextMenu {
            if !disabled {
                Button("打开图源", systemImage: "arrow.up.right.square") {
                    guard !isBusy else { return }
                    Task { await openInstalled(source.id) }
                }
            }
            CommunitySourceActions(source: source, policy: policy) { disableCandidate = source }
                .disabled(isBusy)
            let sourceBooks = library.entries.filter { $0.sourceID == source.id }
            if !sourceBooks.isEmpty {
                Button("迁移此图源的漫画（\(sourceBooks.count) 部）…", systemImage: "arrow.triangle.2.circlepath") {
                    migrationScope = .init(books: sourceBooks)
                }
                .disabled(isBusy)
            }
            if hasUpdate, let entry = catalogMatch {
                Button("更新到 v\(entry.version)", systemImage: "arrow.down.circle") {
                    guard !isBusy else { return }
                    Task { await updateSource(entry) }
                }
            }
            Button(source.isMihon ? "从本机移除" : "卸载图源", systemImage: "trash", role: .destructive) {
                removing = source
            }
            .disabled(isBusy)
        }
    }

    @ViewBuilder
    private func catalogDiscoverySection(
        entries: [CommunitySourceCatalog.Entry],
        hasKeyword: Bool
    ) -> some View {
        let installedByID = Dictionary(installed.map { ($0.id, $0) }, uniquingKeysWith: { first, _ in first })

        VStack(alignment: .leading, spacing: 12) {
            HStack(alignment: .firstTextBaseline) {
                Text("社区目录发现")
                    .font(.title3.weight(.bold))
                Spacer()
                if !catalogEntries.isEmpty {
                    Text("共 \(entries.count) 个")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                        .monospacedDigit()
                }
            }

            if isLoadingCatalog && catalogEntries.isEmpty {
                HStack(spacing: 10) {
                    ProgressView()
                    Text("正在加载社区图源索引…")
                        .font(.subheadline)
                        .foregroundStyle(.secondary)
                    Spacer()
                }
                .padding(18)
                .shioriCardTray(cornerRadius: 18)
            } else if catalogEntries.isEmpty {
                VStack(spacing: 12) {
                    Image(systemName: catalogLoadFailed ? "wifi.exclamationmark" : "globe")
                        .font(.title2)
                        .foregroundStyle(.secondary)
                    Text(catalogLoadFailed ? "暂时无法连接社区图源目录" : "尚未加载社区图源目录")
                        .font(.subheadline.weight(.semibold))
                    Text("请检查网络连接后点击下方按钮重新获取。")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                    Button {
                        triggerCatalogFetch(force: true)
                    } label: {
                        Text("重新加载")
                            .font(.footnote.weight(.semibold))
                            .foregroundStyle(.white)
                            .padding(.horizontal, 16)
                            .padding(.vertical, 8)
                            .background(Capsule().fill(Color.accentColor))
                    }
                    .buttonStyle(.plain)
                }
                .frame(maxWidth: .infinity)
                .padding(22)
                .shioriCardTray(cornerRadius: 18)
            } else if entries.isEmpty {
                HStack(spacing: 10) {
                    Image(systemName: hasKeyword ? "magnifyingglass" : "checkmark.circle")
                        .foregroundStyle(.secondary)
                    Text(hasKeyword ? "没有匹配的社区图源" : "当前筛选下的社区图源已全部安装")
                        .font(.subheadline)
                        .foregroundStyle(.secondary)
                    Spacer()
                }
                .padding(18)
                .shioriCardTray(cornerRadius: 18)
            } else {
                LazyVStack(spacing: 0) {
                    ForEach(Array(entries.enumerated()), id: \.element.id) { index, entry in
                        let local = installedByID[entry.id]
                        let isBusy = activeSourceIDs.contains(entry.id)
                        let iconURL = entry.iconAddress(relativeTo: CommunitySourceLoader.catalogURL)

                        HStack(spacing: 12) {
                            sourceIcon(url: iconURL, size: 44)

                            VStack(alignment: .leading, spacing: 5) {
                                Text(entry.name)
                                    .font(.subheadline.weight(.semibold))
                                    .foregroundStyle(.primary)
                                    .lineLimit(1)

                                HStack(spacing: 6) {
                                    let entryRating = effectiveCatalogRating(entry)
                                    ShioriTagPill(
                                        text: entryRating.shortTitle,
                                        tone: adultRatingTone(entryRating)
                                    )
                                    Text("v\(entry.version) · \(languageDisplay(entry.languages))")
                                        .font(.caption2)
                                        .foregroundStyle(.secondary)
                                        .lineLimit(1)
                                }
                            }

                            Spacer(minLength: 8)

                            if isBusy {
                                ProgressView()
                                    .controlSize(.small)
                                    .frame(width: 56)
                            } else if let local {
                                if entry.version > local.version {
                                    Button {
                                        Task { await updateSource(entry) }
                                    } label: {
                                        Text("更新")
                                            .font(.footnote.weight(.bold))
                                            .foregroundStyle(.white)
                                            .padding(.horizontal, 14)
                                            .padding(.vertical, 6)
                                            .background(Capsule().fill(Color.accentColor))
                                    }
                                    .buttonStyle(.plain)
                                } else {
                                    Button {
                                        Task { await openInstalled(entry.id) }
                                    } label: {
                                        Text("打开")
                                            .font(.footnote.weight(.semibold))
                                            .foregroundStyle(.primary)
                                            .padding(.horizontal, 14)
                                            .padding(.vertical, 6)
                                            .background(
                                                Capsule()
                                                    .fill(Color.primary.opacity(colorScheme == .dark ? 0.12 : 0.06))
                                            )
                                    }
                                    .buttonStyle(.plain)
                                }
                            } else {
                                Button {
                                    Task { await installSource(entry) }
                                } label: {
                                    Text("获取")
                                        .font(.footnote.weight(.bold))
                                        .foregroundStyle(Color.accentColor)
                                        .padding(.horizontal, 15)
                                        .padding(.vertical, 6)
                                        .background(
                                            Capsule()
                                                .fill(ShioriTheme.softCrimsonFill(for: colorScheme))
                                        )
                                }
                                .buttonStyle(.plain)
                            }
                        }
                        .padding(.horizontal, 14)
                        .padding(.vertical, 12)

                        if index < entries.count - 1 {
                            Divider()
                                .padding(.leading, 70)
                        }
                    }
                }
                .shioriCardTray(cornerRadius: 18)
            }
        }
    }

    @ViewBuilder
    private func sourceIcon(url: URL?, size: CGFloat) -> some View {
        Group {
            if let url {
                if url.isFileURL, let data = try? Data(contentsOf: url), let image = ReaderPlatformImage(imageData: data) {
                    Image(platformImage: image)
                        .resizable()
                        .scaledToFill()
                } else {
                    AsyncImage(url: url) { phase in
                        switch phase {
                        case .success(let image):
                            image.resizable().scaledToFill()
                        default:
                            Image(systemName: "puzzlepiece.extension")
                                .foregroundStyle(.secondary)
                        }
                    }
                }
            } else {
                Image(systemName: "puzzlepiece.extension")
                    .foregroundStyle(.secondary)
            }
        }
        .frame(width: size, height: size)
        .background(Color.secondary.opacity(0.10))
        .clipShape(RoundedRectangle(cornerRadius: 11, style: .continuous))
        .overlay(
            RoundedRectangle(cornerRadius: 11, style: .continuous)
                .strokeBorder(ShioriTheme.cardBorder(for: colorScheme), lineWidth: 0.5)
        )
    }

    private func mediaKindLabel(id: String, name: String) -> String {
        let token = (id + " " + name).lowercased()
        if token.contains("wenku") || token.contains("novel") || token.contains("轻小说") || token.contains("小说") {
            return "轻小说"
        }
        if token.contains("webtoon") || token.contains("manwa") || token.contains("漫蛙") || token.contains("条漫") {
            return "条漫"
        }
        return "漫画"
    }

    private func languageDisplay(_ languages: [String]?) -> String {
        guard let languages, !languages.isEmpty else { return "通用" }
        let normalized = languages.map { code -> String in
            let lower = code.lowercased()
            if lower.hasPrefix("zh") { return "中文" }
            if lower == "multi" { return "多语言" }
            if lower.hasPrefix("ja") { return "日文" }
            if lower.hasPrefix("en") { return "英文" }
            if lower.hasPrefix("ko") { return "韩文" }
            return code
        }
        var seen = Set<String>()
        let unique = normalized.filter { seen.insert($0).inserted }
        return unique.prefix(2).joined(separator: " / ")
    }

    private func sourceBadgeText(id: String, name: String, languages: [String]) -> String {
        "\(mediaKindLabel(id: id, name: name)) · \(languageDisplay(languages))"
    }

    private func matchesLanguageFilter(_ languages: [String]?) -> Bool {
        guard activeTab == .sources else { return true }
        switch languageFilter {
        case .all:
            return true
        case .chinese:
            guard let languages, !languages.isEmpty else { return false }
            return languages.contains {
                let lower = $0.lowercased()
                return lower.hasPrefix("zh") || lower == "multi"
            }
        case .multilingual:
            guard let languages, !languages.isEmpty else { return true }
            return languages.contains {
                let lower = $0.lowercased()
                return !lower.hasPrefix("zh") || lower == "multi"
            }
        }
    }

    private func effectiveInstalledRating(_ source: InstalledCommunitySource) -> CommunitySourceAdultRating {
        policy.effectiveRating(for: source.id, defaultRating: source.defaultAdultRating)
    }

    private func effectiveCatalogRating(_ entry: CommunitySourceCatalog.Entry) -> CommunitySourceAdultRating {
        policy.effectiveRating(for: entry.id, defaultRating: entry.defaultAdultRating)
    }

    private func adultRatingTone(_ rating: CommunitySourceAdultRating) -> ShioriPastelTone {
        switch rating {
        case .safe: .green
        case .partial: .amber
        case .adultOnly: .crimson
        }
    }

    private func filteredInstalled() -> [InstalledCommunitySource] {
        let keyword = searchText.trimmingCharacters(in: .whitespacesAndNewlines)
        return installed.filter { source in
            guard matchesLanguageFilter(source.languages) else { return false }
            if let adultRatingFilter, effectiveInstalledRating(source) != adultRatingFilter {
                return false
            }
            guard !keyword.isEmpty else { return true }
            return source.name.localizedCaseInsensitiveContains(keyword)
                || source.id.localizedCaseInsensitiveContains(keyword)
                || source.languages.contains { $0.localizedCaseInsensitiveContains(keyword) }
        }
    }

    private func filteredDiscoveryCatalog() -> [CommunitySourceCatalog.Entry] {
        let keyword = searchText.trimmingCharacters(in: .whitespacesAndNewlines)
        let installedIDs = Set(installed.map(\.id))
        let custom = Set(installed.filter { !$0.allowsCommunityUpdates }.map(\.id))
        return catalogEntries.filter { entry in
            guard !custom.contains(entry.id) else { return false }
            guard matchesLanguageFilter(entry.languages), !policy.disabled.contains(entry.id) else { return false }
            if let adultRatingFilter, effectiveCatalogRating(entry) != adultRatingFilter {
                return false
            }
            if keyword.isEmpty {
                // In the default gallery view, installed sources already live in "我的图源" above.
                return !installedIDs.contains(entry.id)
            }
            return entry.name.localizedCaseInsensitiveContains(keyword)
                || entry.id.localizedCaseInsensitiveContains(keyword)
                || (entry.languages?.contains { $0.localizedCaseInsensitiveContains(keyword) } ?? false)
        }
    }

    private func reloadInstalled() {
        do {
            policy = CommunitySourcePolicy()
            installed = policy.ordered(try CommunitySourceLoader.installedSources())
        } catch {
            errorMessage = "读取已安装图源失败：\(error.localizedDescription)"
        }
    }

    private func triggerCatalogFetch(force: Bool = false) {
        if force {
            catalogTask?.cancel()
            catalogTask = nil
        }
        guard catalogTask == nil else { return }
        catalogTask = Task {
            await fetchCatalog()
            catalogTask = nil
        }
    }

    private func refreshAll() async {
        reloadInstalled()
        catalogTask?.cancel()
        catalogTask = nil
        await fetchCatalog()
    }

    private func fetchCatalog() async {
        isLoadingCatalog = true
        catalogLoadFailed = false
        defer { isLoadingCatalog = false }
        do {
            let (data, response) = try await URLSession.shared.data(from: CommunitySourceLoader.catalogURL)
            guard let http = response as? HTTPURLResponse, (200..<300).contains(http.statusCode) else {
                throw URLError(.badServerResponse)
            }
            let catalog = try JSONDecoder().decode(CommunitySourceCatalog.self, from: data)
            catalogEntries = catalog.sources.sorted {
                $0.name.localizedStandardCompare($1.name) == .orderedAscending
            }
        } catch {
            guard !MobileCancellation.isCancelled(error) else { return }
            catalogLoadFailed = true
        }
    }

    private func updateAllSources() async {
        let targets = updatableEntries
        guard !targets.isEmpty, !isUpdatingAll else { return }
        isUpdatingAll = true
        defer { isUpdatingAll = false }
        for entry in targets where !activeSourceIDs.contains(entry.id) {
            await updateSource(entry)
        }
    }

    private func openInstalled(_ sourceID: String) async {
        if MihonSourceStore.isMihonSourceID(sourceID), SuwayomiConnections.shared.needsAttention {
            selectBrowseTab(.mihon)
            return
        }
        activeSourceIDs.insert(sourceID)
        defer { activeSourceIDs.remove(sourceID) }
        do {
            openingSourceRoute = MobileOpenedSourceRoute(loaded: try await CommunitySourceLoader.openInstalled(sourceID))
        } catch {
            guard !MobileCancellation.isCancelled(error) else { return }
            errorMessage = "无法打开图源：\(error.localizedDescription)"
        }
    }

    private func installSource(_ entry: CommunitySourceCatalog.Entry) async {
        activeSourceIDs.insert(entry.id)
        defer { activeSourceIDs.remove(entry.id) }
        do {
            let loaded = try await CommunitySourceLoader.load(downloadPath: entry.downloadURL, sourceID: entry.id)
            reloadInstalled()
            library.refreshMissingCovers(overrides: coverOverrides, installedSource: entry.id)
            openingSourceRoute = MobileOpenedSourceRoute(loaded: loaded)
        } catch {
            guard !MobileCancellation.isCancelled(error) else { return }
            errorMessage = "安装「\(entry.name)」失败：\(error.localizedDescription)"
        }
    }

    private func updateSource(_ entry: CommunitySourceCatalog.Entry) async {
        activeSourceIDs.insert(entry.id)
        defer { activeSourceIDs.remove(entry.id) }
        do {
            try await CommunitySourceLoader.update(
                downloadPath: entry.downloadURL,
                sourceID: entry.id,
                expectedVersion: entry.version
            )
            reloadInstalled()
            library.refreshMissingCovers(overrides: coverOverrides, installedSource: entry.id)
        } catch {
            guard !MobileCancellation.isCancelled(error) else { return }
            errorMessage = "更新「\(entry.name)」失败：\(error.localizedDescription)"
        }
    }

    private func uninstall(_ sourceID: String) {
        do {
            try CommunitySourceLoader.uninstall(sourceID)
            reloadInstalled()
        } catch {
            errorMessage = "卸载图源失败：\(error.localizedDescription)"
        }
    }
}

struct MobileOpenedSourceRoute: Identifiable, Hashable {
    let id = UUID()
    let loaded: LoadedCommunitySource

    static func == (lhs: Self, rhs: Self) -> Bool { lhs.id == rhs.id }
    func hash(into hasher: inout Hasher) { hasher.combine(id) }
}
