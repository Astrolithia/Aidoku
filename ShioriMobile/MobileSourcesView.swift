import AidokuMacRunner
import SwiftUI

struct MobileSourcesView: View {
    private enum BrowseFilter: Hashable {
        case all
        case updates
        case opds
        case chinese
        case multilingual
    }

    @State private var readingServer: ReadingServer?
    @Environment(\.colorScheme) private var colorScheme
    @EnvironmentObject private var library: CommunityLibrary
    @EnvironmentObject private var coverOverrides: CommunityCoverOverrides
    @State private var filter: BrowseFilter = .all
    @State private var showsSearchField = false
    @State private var selectingPackage = false
    @State private var showsIndexes = false
    @State private var searchText = ""
    @FocusState private var isSearchFocused: Bool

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
    @State private var openingSource: LoadedCommunitySource?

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

    var body: some View {
        Group {
            if ShioriTheme.isPad {
                padBrowse
            } else {
                ZStack {
                    ShioriTheme.canvas.ignoresSafeArea()

                    VStack(spacing: 0) {
                        headerBar

                        if showsSearchField && filter != .opds {
                            ShioriInlineSearchField(
                                text: $searchText,
                                placeholder: "搜索图源名称或语言",
                                isFocused: $isSearchFocused
                            )
                            .padding(.horizontal, 16)
                            .padding(.top, 4)
                            .padding(.bottom, 6)
                            .transition(.move(edge: .top).combined(with: .opacity))
                        }

                        smartPillStrip
                            .padding(.vertical, 8)

                        Group {
                            if filter == .opds {
                                MobileOPDSView()
                                    .scrollContentBackground(.hidden)
                                    .background(ShioriTheme.canvas)
                            } else {
                                sourcesGalleryContent
                            }
                        }
                        .overlay {
                            if isSearchFocused {
                                Color.black.opacity(0.001)
                                    .contentShape(Rectangle())
                                    .onTapGesture {
                                        isSearchFocused = false
                                        MobileKeyboard.dismiss()
                                    }
                            }
                        }
                    }
                }
                .toolbar(.hidden, for: .navigationBar)
            }
        }
        .navigationDestination(item: $readingServer) { service in
            ReadingServerView(service: service).id(service).toolbar(.visible, for: .navigationBar)
        }
        .navigationDestination(item: Binding(
            get: { openingSource.map(MobileOpenedSourceRoute.init) },
            set: { if $0 == nil { openingSource = nil } }
        )) { route in
            MobileSourceContentView(loaded: route.loaded)
        }
        .onAppear {
            reloadInstalled()
            if catalogEntries.isEmpty && catalogTask == nil {
                triggerCatalogFetch()
            }
        }
        .sheet(isPresented: $showsIndexes) { CommunityCustomIndexesView() }
        .modifier(CommunitySourceImporter(selecting: $selectingPackage))
        .modifier(CommunityDisableSourceConfirmation(candidate: $disableCandidate))
        .onReceive(NotificationCenter.default.publisher(for: CommunitySourcePolicy.changed)) { _ in
            reloadInstalled()
        }
        .onReceive(NotificationCenter.default.publisher(for: CommunitySourceLoader.sourcesChanged)) { _ in
            reloadInstalled()
        }
        .onChange(of: updatableEntries.count) { _, count in
            if count == 0, filter == .updates {
                filter = .all
            }
        }
        .alert("卸载图源？", isPresented: Binding(get: { removing != nil }, set: { if !$0 { removing = nil } }), presenting: removing) { source in
            Button("取消", role: .cancel) {}
            Button("卸载", role: .destructive) {
                guard !activeSourceIDs.contains(source.id) else { return }
                uninstall(source.id)
            }
        } message: { source in
            Text("\(library.sourceImpact(source.id))\n将移除「\(source.name)」。收藏、历史、阅读进度和已下载章节会保留。重新安装前无法在线阅读或检查新章。")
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

    private var padBrowse: some View {
        Group {
            if filter == .opds {
                MobileOPDSView()
            } else {
                padGallery
                    .searchable(text: $searchText, prompt: "查找图源名称或语言")
                    .refreshable { await refreshAll() }
            }
        }
        .navigationTitle(filter == .opds ? "OPDS 书库" : "浏览")
        .navigationBarTitleDisplayMode(.large)
        .toolbar {
            ToolbarItemGroup(placement: .topBarTrailing) {
                if filter != .opds {
                    Button("刷新", systemImage: "arrow.clockwise") { triggerCatalogFetch(force: true) }
                        .disabled(isLoadingCatalog || isUpdatingAll)
                }
                Menu {
                    Button("自定义图源索引", systemImage: "list.bullet.rectangle") { showsIndexes = true }
                        .disabled(!activeSourceIDs.isEmpty || isUpdatingAll)
                    Button("导入 .aix 图源包", systemImage: "square.and.arrow.down") { selectingPackage = true }
                        .disabled(!activeSourceIDs.isEmpty || isUpdatingAll)
                    Button("Komga", systemImage: "server.rack") { readingServer = .komga }
                    Button("Kavita", systemImage: "books.vertical.fill") { readingServer = .kavita }
                    Button("Suwayomi", systemImage: "book.pages") { readingServer = .suwayomi }
                    Picker("筛选", selection: $filter) {
                        Text("全部图源").tag(BrowseFilter.all)
                        Text("可更新 (\(updatableEntries.count))").tag(BrowseFilter.updates)
                        Text("中文").tag(BrowseFilter.chinese)
                        Text("多语言").tag(BrowseFilter.multilingual)
                        Text("OPDS 书库").tag(BrowseFilter.opds)
                    }
                    if !updatableEntries.isEmpty {
                        Button("全部更新", systemImage: "arrow.down.circle") { Task { await updateAllSources() } }
                            .disabled(isUpdatingAll)
                    }
                } label: { Label("图源与筛选", systemImage: "line.3.horizontal.decrease") }
            }
        }
    }

    private var padGallery: some View {
        GeometryReader { proxy in
            padGallery(width: proxy.size.width)
        }
    }

    private func padGallery(width: CGFloat) -> some View {
        let sources = filteredInstalled().filter { source in
            filter != .updates || (source.allowsCommunityUpdates && !policy.disabled.contains(source.id) && (catalogByID[source.id]?.version ?? 0) > source.version)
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
                    Text(filter == .updates ? "可更新" : "我的图源").font(.title2.bold()).foregroundStyle(.primary)
                }
            }
            if filter != .updates || sources.isEmpty {
                Section {
                    if isLoadingCatalog && catalogEntries.isEmpty {
                        ProgressView("正在加载社区图源索引…")
                    } else if catalogLoadFailed && catalogEntries.isEmpty {
                        Button("重新加载图源目录", systemImage: "arrow.clockwise") { triggerCatalogFetch(force: true) }
                    } else if filter == .updates || entries.isEmpty {
                        Text(filter == .updates ? "暂无匹配的更新" : "没有更多匹配的图源").foregroundStyle(.secondary)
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
                    if filter != .updates { Text("社区目录").font(.title2.bold()).foregroundStyle(.primary) }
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
                }
            }.buttonStyle(.plain).disabled(disabled)
            if activeSourceIDs.contains(source.id) {
                ProgressView().controlSize(.small)
            } else {
                Menu {
                    CommunitySourceActions(source: source, policy: policy) { disableCandidate = source }
                    if !disabled, let entry, entry.version > source.version {
                        Button("更新到 v\(entry.version)", systemImage: "arrow.down.circle") { Task { await updateSource(entry) } }
                    }
                    Button("卸载图源", systemImage: "trash", role: .destructive) { removing = source }
                } label: {
                    Text(disabled ? "已停用" : ((entry?.version ?? 0) > source.version ? "可更新" : "v\(source.version)"))
                    Image(systemName: "ellipsis")
                }.font(.subheadline).buttonStyle(.borderless)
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
        .buttonStyle(.bordered)
        .buttonBorderShape(.capsule)
    }

    private var headerBar: some View {
        ShioriPageHeader(title: "浏览") {
            if filter != .opds {
                Menu {
                    Button("导入 .aix 图源包", systemImage: "square.and.arrow.down") { selectingPackage = true }
                    Button("自定义图源索引", systemImage: "list.bullet.rectangle") { showsIndexes = true }
                } label: {
                    Image(systemName: "square.and.arrow.down").frame(width: 36, height: 36)
                        .background(.regularMaterial, in: Circle()).accessibilityLabel("添加图源")
                }
                .disabled(!activeSourceIDs.isEmpty || isUpdatingAll)

                ShioriCircleIconButton(
                    systemImage: "magnifyingglass",
                    isActive: showsSearchField || !searchText.isEmpty,
                    accessibilityLabel: "搜索图源"
                ) {
                    withAnimation(.snappy(duration: 0.22)) {
                        if showsSearchField {
                            isSearchFocused = false
                            MobileKeyboard.dismiss()
                            searchText = ""
                            showsSearchField = false
                        } else {
                            showsSearchField = true
                            isSearchFocused = true
                        }
                    }
                }

                ShioriCircleIconButton(
                    systemImage: "arrow.clockwise",
                    isLoading: isLoadingCatalog || isUpdatingAll,
                    accessibilityLabel: "刷新图源目录"
                ) {
                    Task { await refreshAll() }
                }
                .disabled(isLoadingCatalog || isUpdatingAll)
            }
        }
    }

    private var smartPillStrip: some View {
        ScrollView(.horizontal, showsIndicators: false) {
            HStack(spacing: 8) {
                ShioriSmartPill(
                    title: "全部图源",
                    isSelected: filter == .all
                ) {
                    withAnimation(.snappy(duration: 0.2)) { filter = .all }
                }

                if !updatableEntries.isEmpty || filter == .updates {
                    ShioriSmartPill(
                        title: "待更新 \(updatableEntries.count)",
                        isSelected: filter == .updates,
                        style: .alertDot
                    ) {
                        withAnimation(.snappy(duration: 0.2)) { filter = .updates }
                    }
                }

                ForEach([ReadingServer.komga, .kavita, .suwayomi], id: \.self) { service in
                    ShioriSmartPill(title: service.rawValue, isSelected: false) {
                        isSearchFocused = false
                        MobileKeyboard.dismiss()
                        readingServer = service
                    }
                }

                ShioriSmartPill(
                    title: "OPDS 书库",
                    isSelected: filter == .opds
                ) {
                    isSearchFocused = false
                    MobileKeyboard.dismiss()
                    withAnimation(.snappy(duration: 0.2)) { filter = .opds }
                }

                ShioriSmartPill(
                    title: "中文",
                    isSelected: filter == .chinese
                ) {
                    withAnimation(.snappy(duration: 0.2)) {
                        filter = (filter == .chinese) ? .all : .chinese
                    }
                }

                ShioriSmartPill(
                    title: "多语言",
                    isSelected: filter == .multilingual
                ) {
                    withAnimation(.snappy(duration: 0.2)) {
                        filter = (filter == .multilingual) ? .all : .multilingual
                    }
                }
            }
            .padding(.horizontal, 16)
        }
    }

    private var sourcesGalleryContent: some View {
        let matchingInstalled = filteredInstalled()
        let discoveryCatalog = filteredDiscoveryCatalog()
        let hasKeyword = !searchText.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty

        return ScrollView {
            VStack(alignment: .leading, spacing: 20) {
                if filter == .updates {
                    updatesOnlySection(matchingInstalled)
                } else {
                    if !matchingInstalled.isEmpty {
                        installedBentoSection(matchingInstalled)
                    } else if installed.isEmpty && !hasKeyword && filter == .all {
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
    }

    private var emptyInstalledPromptCard: some View {
        HStack(spacing: 12) {
            ZStack {
                Circle()
                    .fill(ShioriTheme.softCrimsonFill(for: colorScheme))
                    .frame(width: 42, height: 42)
                Image(systemName: "puzzlepiece.extension.fill")
                    .font(.system(size: 18, weight: .semibold))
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
                        .font(.caption.bold()).buttonStyle(.bordered).controlSize(.small)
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
                    }
                    .buttonStyle(.plain)
                } else {
                    ZStack {
                        Circle()
                            .fill(Color.primary.opacity(colorScheme == .dark ? 0.10 : 0.05))
                            .frame(width: 26, height: 26)
                        Image(systemName: "arrow.up.right")
                            .font(.system(size: 11, weight: .bold))
                            .foregroundStyle(.secondary)
                    }
                }
            }

            Text(source.name)
                .font(.subheadline.weight(.bold))
                .foregroundStyle(.primary)
                .lineLimit(1)

            HStack(spacing: 6) {
                ShioriTagPill(
                    text: sourceBadgeText(id: source.id, name: source.name, languages: source.languages),
                    tone: .forSource(id: source.id, name: source.name)
                )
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
            if hasUpdate, let entry = catalogMatch {
                Button("更新到 v\(entry.version)", systemImage: "arrow.down.circle") {
                    guard !isBusy else { return }
                    Task { await updateSource(entry) }
                }
            }
            Button("卸载图源", systemImage: "trash", role: .destructive) {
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
                                    ShioriTagPill(
                                        text: mediaKindLabel(id: entry.id, name: entry.name),
                                        tone: .forSource(id: entry.id, name: entry.name)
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
        switch filter {
        case .all, .updates, .opds:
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

    private func filteredInstalled() -> [InstalledCommunitySource] {
        let keyword = searchText.trimmingCharacters(in: .whitespacesAndNewlines)
        return installed.filter { source in
            guard matchesLanguageFilter(source.languages) else { return false }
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
        activeSourceIDs.insert(sourceID)
        defer { activeSourceIDs.remove(sourceID) }
        do {
            openingSource = try await CommunitySourceLoader.openInstalled(sourceID)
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
            openingSource = loaded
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
