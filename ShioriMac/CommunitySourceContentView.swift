import AidokuMacRunner
import SwiftUI

struct CommunitySourceContentView: View {
    private enum ResultLayout: String {
        case coverCards
        case compactList
    }

    private enum Tab: Hashable {
        case home
        case browse
        case search
        case listing(AidokuMacRunner.Listing)
    }

    private struct Request: Equatable {
        enum Kind: Equatable {
            case search(query: String?, filters: [FilterValue])
            case listing(AidokuMacRunner.Listing)
        }

        let kind: Kind
        let page: Int
        let id = UUID()
    }

    private struct SearchReturnPoint {
        let tab: Tab
        let filterOverrides: [String: FilterValue]
        let request: Request?
        let results: [AidokuMacRunner.Manga]
        let nextPage: Int?
        let consecutiveEmptyPages: Int
        let resultError: String?
        let wasLoading: Bool
    }

    let loaded: LoadedCommunitySource
    private let detailsSearch: CommunityMangaDetailsSearch<FilterValue>?
    private let backTitle: String
    let onBack: () -> Void

    @Environment(\.colorScheme) private var colorScheme
    @EnvironmentObject private var library: CommunityLibrary
    @ObservedObject private var sourceSession: CommunitySourceSession
    @AppStorage("browse.community.resultLayout") private var resultLayout = ResultLayout.coverCards
    @AppStorage("browse.community.coverColumns.v2") private var coverColumnSelection = CommunitySourceCoverColumns.standard.storedValue
    @AppStorage private var searchPresetData: Data?
    @State private var tab: Tab
    @State private var home: AidokuMacRunner.Home?
    @State private var homeError: String?
    @State private var homeRequest: UUID? = UUID()
    @State private var listings: [AidokuMacRunner.Listing] = []
    @State private var searchFilters: [CommunityBrowseFilter] = []
    @State private var filterOverrides: [String: FilterValue] = [:]
    @State private var isLoadingFilters = false
    @State private var didLoadSearchFilters = false
    @State private var filterError: String?
    @State private var query = ""
    @State private var openedSearchExplicitly = false
    @State private var focusWhenSearchAppears = false
    @State private var searchReturnPoint: SearchReturnPoint?
    @State private var pendingTitle: String?
    @State private var filterRetryCount = 0
    @FocusState private var searchFieldFocused: Bool
    @State private var showsSettings = false
    @State private var showsSearchPreset = false
    @State private var lastSearch: String?
    @State private var request: Request?
    @State private var results: [AidokuMacRunner.Manga] = []
    @State private var nextPage: Int?
    @State private var consecutiveEmptyPages = 0
    @State private var isLoadingListings = false
    @State private var isLoadingResults = false
    @State private var listingError: String?
    @State private var resultError: String?
    @State private var selectedManga: AidokuMacRunner.Manga?

    // Some sources advertise a next page even when they are repeating results.
    private static let emptyPageLimit = 3

    private var canDismissResults: Bool {
        selectedManga == nil && !showsSettings && !showsSearchPreset
    }

    private var canBrowseByFilter: Bool {
        !searchFilters.isEmpty && listings.isEmpty && !loaded.source.features.providesHome
    }

    private var acceptsTitleFilters: Bool {
        loaded.source.config?.hidesFiltersWhileSearching != true
    }

    private var searchMode: CommunitySourceSearchMode {
        .init(hasFilters: !searchFilters.isEmpty, hidesFiltersWithTitle: !acceptsTitleFilters)
    }

    private var activeFilters: [FilterValue] {
        searchFilters.compactMap { filterOverrides[$0.id] }
    }

    private var coverColumnChoice: CommunitySourceCoverColumns {
        .init(storedValue: coverColumnSelection)
    }

    private func coverColumns(in width: CGFloat) -> [GridItem] {
        switch coverColumnChoice {
        case .standard:
            return ShioriMacShelfGrid.columns
        case .compact:
            return [GridItem(.adaptive(minimum: 142, maximum: 176), spacing: 18, alignment: .top)]
        case .custom:
            return Array(repeating: GridItem(.flexible(minimum: 0, maximum: 280), spacing: 20, alignment: .top),
                         count: coverColumnChoice.customCount(in: max(0, width - 56)) ?? 1)
        }
    }

    init(
        loaded: LoadedCommunitySource,
        searchSeed: CommunitySourceSearchSeed<AidokuMacRunner.Manga>? = nil,
        detailsSearch: CommunityMangaDetailsSearch<FilterValue>? = nil,
        backTitle: String = "返回扩展列表",
        onBack: @escaping () -> Void
    ) {
        self.loaded = loaded
        _sourceSession = ObservedObject(wrappedValue: loaded.session)
        self.detailsSearch = detailsSearch
        self.backTitle = backTitle
        self.onBack = onBack
        _searchPresetData = AppStorage(CommunitySourceSearchPreset.storageKey(for: loaded.source.key))
        if let detailsSearch {
            _tab = State(initialValue: .search)
            _openedSearchExplicitly = State(initialValue: true)
            _homeRequest = State(initialValue: nil)
            let kind = Request.Kind.search(query: nil, filters: detailsSearch.filters)
            _request = State(initialValue: Request(kind: kind, page: 1))
            _isLoadingResults = State(initialValue: true)
        } else if let searchSeed {
            _tab = State(initialValue: .search)
            _openedSearchExplicitly = State(initialValue: true)
            _homeRequest = State(initialValue: nil)
            _query = State(initialValue: searchSeed.query)
            _lastSearch = State(initialValue: searchSeed.query)
            _request = State(initialValue: Request(kind: .search(query: searchSeed.query, filters: []), page: 1))
            _results = State(initialValue: searchSeed.entries)
            _nextPage = State(initialValue: searchSeed.nextPage)
        } else {
            _tab = State(initialValue: loaded.source.features.providesHome ? .home : .search)
        }
    }

    var body: some View {
        ZStack {
            // Preserve the same home shelves, grid, or compact list while details are displayed.
            sourceResults
                .frame(maxWidth: .infinity, maxHeight: .infinity)
                .opacity(selectedManga == nil ? 1 : 0)
                .allowsHitTesting(selectedManga == nil)
                .accessibilityHidden(selectedManga != nil)
                .disabled(selectedManga != nil)

            if let selectedManga {
                CommunityChaptersView(loaded: loaded, manga: selectedManga) {
                    self.selectedManga = nil
                }
            }
        }
        .task(id: loaded.source.key) {
            // This destination already has its request; don't fetch unrelated source UI metadata.
            guard detailsSearch == nil else { return }
            if loaded.source.key != CommunityTokenLogin.copy.rawValue { await loadListings() }
            guard !Task.isCancelled else { return }
            await loadSearchFilters()
        }
        .task(id: sourceSession.copySessionVersion) {
            guard loaded.source.key == CommunityTokenLogin.copy.rawValue, detailsSearch == nil else { return }
            await loadListings()
        }
        .onChange(of: sourceSession.copySessionVersion) {
            let favorites = CommunityTokenLogin.copyFavoritesListing
            if case .listing(let listing)? = searchReturnPoint?.tab, listing.id == favorites {
                searchReturnPoint = SearchReturnPoint(tab: .home, filterOverrides: [:], request: nil, results: [],
                                                      nextPage: nil, consecutiveEmptyPages: 0, resultError: nil, wasLoading: false)
                if homeRequest == nil { retryHome() }
            }
            if case .listing(let listing) = tab, listing.id == favorites {
                if sourceSession.isSignedIn { start(.listing(listing)) } else { select(.home) }
            }
            if !sourceSession.isSignedIn { listings.removeAll { $0.id == favorites } }
        }
        .task(id: filterRetryCount) { [retry = filterRetryCount] in
            if retry > 0 { await loadSearchFilters() }
        }
        .task(id: pendingTitle) { [draft = pendingTitle] in
            guard let draft else { return }
            do { try await Task.sleep(for: .seconds(1)) } catch { return }
            guard !Task.isCancelled, pendingTitle == draft, tab == .search, selectedManga == nil else { return }
            submitSearch()
        }
        .onChange(of: query) { _, draft in updateSearchDraft(draft) }
        .onChange(of: selectedManga?.key) { _, key in
            if key != nil {
                pendingTitle = nil
                searchFieldFocused = false
            }
        }
        .task(id: homeRequest) { [active = homeRequest] in
            if let active { await loadHome(active) }
        }
        .task(id: request) { [active = request] in
            if let active { await loadResults(active) }
        }
    }

    private var sourceResults: some View {
        VStack(alignment: .leading, spacing: 0) {
            VStack(alignment: .leading, spacing: 10) {
                if detailsSearch != nil {
                    sourceHeader
                } else if tab == .search {
                    searchField
                    if let filterError, acceptsTitleFilters || CommunitySourceSearchMode.title(in: query) == nil {
                        HStack(spacing: 10) {
                            Label(filterError, systemImage: "exclamationmark.triangle")
                                .font(ShioriMacGlass.controlFont(weight: .regular))
                                .foregroundStyle(.secondary)
                            Button {
                                filterRetryCount &+= 1
                            } label: {
                                Text("重试筛选")
                                    .shioriMacGlassPill(.regular)
                            }
                            .buttonStyle(.plain)
                            .disabled(isLoadingFilters)
                        }
                    } else if isLoadingFilters, searchFilters.isEmpty, CommunitySourceSearchMode.title(in: query) == nil {
                        ProgressView("正在读取筛选…").controlSize(.small)
                    }
                } else {
                    sourceHeader
                    if !browseTabs.isEmpty { categoryBar }
                    if let listingError {
                        Text(listingError).foregroundStyle(.secondary)
                    }
                }
                if detailsSearch == nil, !searchFilters.isEmpty && (tab == .browse || (tab == .search && searchMode.showsFilters(in: query))) {
                    CommunitySourceFilterBar(
                        filters: searchFilters,
                        overrides: filterOverrides,
                        onChange: setFilter,
                        onReset: resetFilters
                    )
                }
            }
            .padding(.horizontal, 28)
            .padding(.top, 14)
            .padding(.bottom, 12)

            if tab == .home {
                homeContent
            } else {
                resultsContent
            }
        }
        .background(ShioriMacPalette.canvas(for: colorScheme))
        .onExitCommand(perform: canDismissResults && tab == .search && detailsSearch == nil ? { closeSearch() } : nil)
        .toolbar {
            if selectedManga == nil {
                if tab != .search {
                    ToolbarItem(placement: .primaryAction) {
                        Button(action: focusSearch) {
                            Label("搜索此图源", systemImage: "magnifyingglass").labelStyle(.iconOnly)
                        }
                        .keyboardShortcut("f", modifiers: .command)
                        .help("搜索此图源")
                    }
                }
                if tab != .home {
                    ToolbarItem(placement: .primaryAction) {
                        Picker("漫画布局", selection: $resultLayout) {
                            Label("封面卡片", systemImage: "square.grid.2x2")
                                .labelStyle(.iconOnly)
                                .tag(ResultLayout.coverCards)
                            Label("紧凑列表", systemImage: "list.bullet")
                                .labelStyle(.iconOnly)
                                .tag(ResultLayout.compactList)
                        }
                        .pickerStyle(.segmented)
                        .labelsHidden()
                        .help("在封面卡片和紧凑列表之间切换")
                    }
                    if resultLayout == .coverCards {
                        ToolbarItem(placement: .primaryAction) { coverColumnMenu }
                    }
                }
                if detailsSearch == nil {
                    ToolbarItem(placement: .primaryAction) {
                        Button {
                            showsSearchPreset = true
                        } label: {
                            Label("搜索预设", systemImage: "bookmark").labelStyle(.iconOnly)
                        }
                        .help("搜索预设")
                    }
                }
                ToolbarItem(placement: .primaryAction) {
                    Button {
                        showsSettings = true
                    } label: {
                        Label("图源配置", systemImage: "gearshape").labelStyle(.iconOnly)
                    }
                    .help("图源配置")
                }
            }
        }
        .sheet(isPresented: $showsSettings) {
            CommunitySourceSettingsView(source: loaded.source, onSessionChange: refreshAfterSessionChange, session: loaded.session)
        }
        .sheet(isPresented: $showsSearchPreset) { searchPresetSheet }
    }

    private var searchField: some View {
        ShioriMacGlassSearchBar(
            prompt: "搜索标题",
            text: $query,
            isFocused: $searchFieldFocused,
            onSubmit: submitSearch,
            onClose: closeSearch,
            closeHelp: "关闭搜索"
        )
        .frame(maxWidth: 540)
        .frame(maxWidth: .infinity)
        .onAppear {
            if focusWhenSearchAppears {
                focusWhenSearchAppears = false
                searchFieldFocused = true
            }
        }
    }

    private var coverColumnMenu: some View {
        Menu {
            Picker("每行封面数", selection: $coverColumnSelection) {
                ForEach(CommunitySourceCoverColumns.menuChoices, id: \.storedValue) { choice in
                    Text(choice.title).tag(choice.storedValue)
                }
            }
            .pickerStyle(.inline)
        } label: {
            Label("每行封面数", systemImage: "rectangle.grid.3x2")
                .labelStyle(.iconOnly)
        }
        .help("每行封面数：\(coverColumnChoice.title)。窗口过窄时会临时减少列数。")
    }

    private var searchPresetSheet: some View {
        let saved = CommunitySourceSearchPreset(data: searchPresetData)
        let current = currentSearchPreset
        return VStack(alignment: .leading, spacing: 12) {
            HStack {
                Text("搜索预设").font(.headline)
                Spacer()
                Button {
                    showsSearchPreset = false
                } label: {
                    Text("完成")
                        .shioriMacGlassPill(.regular)
                }
                .buttonStyle(.plain)
                .keyboardShortcut(.cancelAction)
            }
            Text(loaded.source.name).foregroundStyle(.secondary)
            Divider()
            if let saved {
                savedSearchControls(saved)
            } else {
                Text("还没有保存搜索预设。").foregroundStyle(.secondary)
            }
            Divider()
            if let current {
                Button {
                    searchPresetData = current.encoded()
                } label: {
                    Text(saved == nil ? "保存当前搜索" : "用当前搜索替换")
                        .shioriMacGlassPill(.regular)
                }
                .buttonStyle(.plain)
                .disabled(current == saved)
                .opacity(current == saved ? 0.5 : 1)
            } else {
                Text("在此图源提交一次搜索或按筛选浏览后，即可保存。")
                    .foregroundStyle(.secondary)
            }
            Text("每个图源保存一套关键词和手动设置的筛选；未修改的筛选仍使用图源默认值。")
                .font(.caption)
                .foregroundStyle(.secondary)
        }
        .padding(20)
        .frame(width: 410, alignment: .leading)
    }

    private var currentSearchPreset: CommunitySourceSearchPreset? {
        guard case .search(let query, let filters)? = request?.kind else { return nil }
        return CommunitySourceSearchPreset(query: query, submitted: filters, filters: searchFilters)
    }

    @ViewBuilder
    private func savedSearchControls(_ preset: CommunitySourceSearchPreset) -> some View {
        let needsFilters = preset.query == nil || (preset.hasFilters && acceptsTitleFilters)
        let waitingForFilters = needsFilters && !didLoadSearchFilters
        let resolution = preset.resolve(against: searchFilters, acceptsTitleFilters: acceptsTitleFilters)
        LabeledContent("关键词", value: preset.query ?? "无关键词")
        if waitingForFilters {
            if filterError == nil {
                ProgressView("正在读取图源筛选…").controlSize(.small)
            } else {
                Text("无法检查已保存的筛选，请重新打开图源后重试。").foregroundStyle(.secondary)
            }
        } else if preset.query == nil && !searchMode.hasFilters {
            Text("此图源已不支持无关键词筛选浏览。").foregroundStyle(.secondary)
        } else {
            if !resolution.selections.isEmpty {
                ScrollView {
                    VStack(alignment: .leading, spacing: 4) {
                        ForEach(resolution.selections) { selection in
                            Text(selection.label)
                        }
                    }
                    .frame(maxWidth: .infinity, alignment: .leading)
                }
                .frame(maxHeight: 96)
            }
            if resolution.omittedCount > 0 {
                Text("有 \(resolution.omittedCount) 项筛选已不适用，应用时会跳过。")
                    .foregroundStyle(.secondary)
            }
        }
        let applyDisabled = waitingForFilters || (preset.query == nil && !searchMode.hasFilters)
        HStack {
            Button {
                applySearchPreset(preset, resolution: resolution)
            } label: {
                Text(preset.query == nil ? "应用并浏览" : "应用并搜索")
                    .shioriMacGlassPill(.prominent)
            }
            .buttonStyle(.plain)
            .disabled(applyDisabled)
            .opacity(applyDisabled ? 0.5 : 1)
            Spacer()
            Button(role: .destructive) {
                searchPresetData = nil
            } label: {
                Text("删除预设")
                    .shioriMacGlassPill(.tinted)
            }
            .buttonStyle(.plain)
        }
    }

    private func applySearchPreset(_ preset: CommunitySourceSearchPreset, resolution: CommunitySourceSearchPreset.Resolution) {
        beginSearch()
        filterOverrides = resolution.overrides
        query = preset.query ?? ""
        showsSearchPreset = false
        submitSearch()
    }

    private func refreshAfterSessionChange() {
        if loaded.source.key == CommunityWenkuLogin.sourceID {
            // Home recommendations may have degraded while account-only detail pages were blocked.
            if tab == .home {
                home = nil
                retryHome()
                return
            }
            if case .listing(let listing) = tab {
                start(.listing(listing))
                return
            }
        }
        if loaded.source.key == CommunityZaimanhuaLogin.sourceID,
           case .listing(let listing) = tab, listing.id == "subscribe" {
            // A guest's subscription list can come back empty rather than as an error.
            start(.listing(listing))
        } else if !loaded.session.isSignedIn {
            return
        } else if tab == .home, homeError != nil {
            retryHome()
        } else if resultError != nil {
            retryResults()
        }
    }

    private var sourceHeader: some View {
        let tone = ShioriMacPalette.SourceTone.forSource(id: loaded.source.key, name: loaded.source.name)
        return HStack(spacing: 12) {
            Button(action: onBack) {
                Label(backTitle, systemImage: "chevron.left")
                    .shioriMacGlassPill(.regular)
            }
            .buttonStyle(.plain)
            .keyboardShortcut(canDismissResults ? .cancelAction : nil)
            .help("\(backTitle)（Esc）")

            HStack(spacing: 8) {
                Text(detailsSearch?.resultTitle ?? loaded.source.name)
                    .font(.title3.weight(.bold))
                    .lineLimit(1)
                    .accessibilityAddTraits(.isHeader)
                ShioriMacGlassTag(
                    text: detailsSearch != nil ? loaded.source.name : "图源",
                    tone: tone,
                    size: .compact
                )
            }

            Spacer(minLength: 0)
        }
    }

    private var browseTabs: [Tab] {
        var tabs: [Tab] = loaded.source.features.providesHome ? [.home] : []
        if canBrowseByFilter { tabs.append(.browse) }
        tabs += listings.map(Tab.listing)
        if case .listing(let active) = tab, !listings.contains(where: { $0.id == active.id }) {
            tabs.append(tab)
        }
        return tabs
    }

    private var categoryBar: some View {
        ScrollView(.horizontal) {
            GlassEffectContainer(spacing: 8) {
                HStack(spacing: 8) {
                    ForEach(browseTabs, id: \.self) { destination in
                        categoryButton(destination)
                    }
                }
                .padding(.vertical, 2)
            }
        }
        .scrollIndicators(.hidden)
    }

    @ViewBuilder
    private func categoryButton(_ destination: Tab) -> some View {
        let title = switch destination {
        case .home: "首页"
        case .browse: "浏览"
        case .search: "搜索"
        case .listing(let listing): listingTitle(listing)
        }
        let selected = tab == destination
        Button {
            if !selected { select(destination) }
        } label: {
            Text(title)
                .shioriMacGlassPill(selected ? .prominent : .regular)
        }
        .buttonStyle(.plain)
        .accessibilityAddTraits(selected ? .isSelected : [])
    }

    @ViewBuilder
    private var homeContent: some View {
        if let home {
            CommunitySourceHomeView(
                sourceID: loaded.source.key, home: home,
                isEnabled: selectedManga == nil && !showsSettings && !showsSearchPreset,
                onManga: { selectedManga = $0 },
                onListing: { listing in
                    select(.listing(listings.first { $0.id == listing.id } ?? listing))
                }
            )
        } else if let homeError {
            VStack(spacing: 12) {
                Text(homeError).foregroundStyle(.red)
                GlassEffectContainer(spacing: 10) {
                    HStack(spacing: 10) {
                        Button(action: retryHome) {
                            Text("重试").shioriMacGlassPill(.regular)
                        }
                        .buttonStyle(.plain)
                        Button(action: focusSearch) {
                            Text("改用标题搜索").shioriMacGlassPill(.regular)
                        }
                        .buttonStyle(.plain)
                    }
                }
            }
            .multilineTextAlignment(.center)
            .frame(maxWidth: .infinity, maxHeight: .infinity)
        } else {
            ProgressView("正在加载图源首页…")
                .frame(maxWidth: .infinity, maxHeight: .infinity)
        }
    }

    private func beginSearch() {
        openedSearchExplicitly = true
        guard tab != .search else { return }
        searchReturnPoint = SearchReturnPoint(
            tab: tab, filterOverrides: filterOverrides, request: request, results: results, nextPage: nextPage,
            consecutiveEmptyPages: consecutiveEmptyPages, resultError: resultError, wasLoading: isLoadingResults
        )
        tab = .search
        pendingTitle = nil
        query = ""
        lastSearch = nil
        resetResults()
    }

    private func focusSearch() {
        let wasVisible = tab == .search
        beginSearch()
        if request == nil { submitSearch() }
        if wasVisible { searchFieldFocused = true } else { focusWhenSearchAppears = true }
    }

    private func closeSearch() {
        guard tab == .search else { return }
        pendingTitle = nil
        focusWhenSearchAppears = false
        searchFieldFocused = false
        guard let point = searchReturnPoint else {
            onBack()
            return
        }
        searchReturnPoint = nil
        tab = point.tab
        filterOverrides = point.filterOverrides
        results = point.results
        nextPage = point.nextPage
        consecutiveEmptyPages = point.consecutiveEmptyPages
        resultError = point.resultError
        isLoadingResults = point.wasLoading
        // Only resume a request that was still in flight when search opened.
        request = point.wasLoading ? point.request.map { Request(kind: $0.kind, page: $0.page) } : point.request
        query = ""
        lastSearch = nil
    }

    private func retryHome() {
        homeError = nil
        homeRequest = UUID()
    }

    private func loadHome(_ active: UUID) async {
        guard loaded.source.features.providesHome else { return }
        do {
            let response = try await loaded.source.getHome()
            guard !Task.isCancelled, homeRequest == active else { return }
            home = response
        } catch {
            guard !Task.isCancelled, homeRequest == active else { return }
            homeError = "加载首页失败：\(sourceErrorDescription(error))"
        }
    }

    @ViewBuilder
    private var resultsContent: some View {
        if !results.isEmpty || nextPage != nil {
            switch resultLayout {
            case .coverCards: resultGrid
            case .compactList: resultList
            }
        } else if isLoadingResults {
            let title = switch tab {
            case .search: "正在搜索…"
            case .browse: "正在加载漫画…"
            case .listing, .home: "正在加载榜单…"
            }
            ProgressView(title)
                .frame(maxWidth: .infinity, maxHeight: .infinity)
        } else if let resultError {
            retryMessage(resultError, offersSearch: tab != .search)
                .frame(maxWidth: .infinity, maxHeight: .infinity)
        } else {
            let message = if isLoadingListings {
                "正在读取图源榜单…"
            } else if isLoadingFilters, request == nil {
                "正在读取图源筛选…"
            } else if request == nil {
                "输入漫画标题开始搜索。"
            } else if let detailsSearch {
                detailsSearch.emptyMessage
            } else if tab == .search || tab == .browse {
                "没找到匹配的漫画。"
            } else {
                "这个榜单没有返回漫画。"
            }
            Text(message)
                .foregroundStyle(.secondary)
                .frame(maxWidth: .infinity, maxHeight: .infinity)
        }
    }

    private var resultGrid: some View {
        GeometryReader { geometry in
            ScrollView {
                VStack(spacing: 20) {
                    LazyVGrid(columns: coverColumns(in: geometry.size.width), alignment: .leading, spacing: ShioriMacShelfGrid.rowSpacing) {
                        ForEach(results, id: \.key) { manga in
                            resultCard(manga)
                        }
                    }
                    paginationFooter
                }
                .padding(.horizontal, 28)
                .padding(.top, 6)
                .padding(.bottom, 32)
            }
            .scrollEdgeEffectStyle(.soft, for: .top)
        }
    }

    private var resultList: some View {
        List {
            ForEach(results, id: \.key) { manga in
                resultRow(manga)
            }
            paginationFooter
        }
        .listStyle(.inset)
        .scrollContentBackground(.hidden)
        .background(ShioriMacPalette.canvas(for: colorScheme))
        .scrollEdgeEffectStyle(.soft, for: .top)
    }

    @ViewBuilder
    private var paginationFooter: some View {
        if isLoadingResults {
            ProgressView("正在加载更多…")
                .controlSize(.small)
                .frame(maxWidth: .infinity, minHeight: 32)
        } else if let resultError {
            retryMessage(resultError)
                .frame(maxWidth: .infinity)
                .padding(.vertical, 6)
        } else if pendingTitle == nil, let request, let nextPage {
            Color.clear
                .frame(height: 32)
                .overlay {
                    // Restore the observer on return without replacing the scroll view or changing its height.
                    if selectedManga == nil {
                        Color.clear.onScrollVisibilityChange(threshold: 0.25) { isVisible in
                            if isVisible { loadMore(after: request, page: nextPage) }
                        }
                    }
                }
                .id(request.id)
                .accessibilityHidden(true)
        }
    }

    private func retryMessage(_ error: String, offersSearch: Bool = false) -> some View {
        VStack(spacing: 10) {
            Text(error).foregroundStyle(.red)
            GlassEffectContainer(spacing: 10) {
                HStack(spacing: 10) {
                    Button(action: retryResults) {
                        Text("重试").shioriMacGlassPill(.regular)
                    }
                    .buttonStyle(.plain)
                    if offersSearch {
                        Button(action: focusSearch) {
                            Text("改用标题搜索").shioriMacGlassPill(.regular)
                        }
                        .buttonStyle(.plain)
                    }
                }
            }
        }
        .multilineTextAlignment(.center)
    }

    private func sourceErrorDescription(_ error: Error) -> String {
        switch error as? AidokuMacRunner.SourceError {
        case .networkError:
            return "无法连接到图源网站。网站可能暂时不可用、拒绝访问，或要求登录。"
        case .message(let message):
            return message
        default:
            return error.localizedDescription
        }
    }

    private func resultCard(_ manga: AidokuMacRunner.Manga) -> some View {
        let workID = CommunityLibraryEntry.ID(sourceID: loaded.source.key, mangaKey: manga.key)
        return SourcePosterTile(
            manga: manga,
            workID: workID,
            sourceName: loaded.source.name,
            inLibrary: library.contains(workID)
        ) {
            selectedManga = manga
        }
    }

    private func resultRow(_ manga: AidokuMacRunner.Manga) -> some View {
        let coverShape = RoundedRectangle(cornerRadius: 6, style: .continuous)
        return Button {
            selectedManga = manga
        } label: {
            HStack(spacing: 12) {
                CommunityMangaCover(cover: manga.cover, cornerRadius: 0, workID: .init(sourceID: loaded.source.key, mangaKey: manga.key))
                    .frame(width: 48, height: 72)
                    .overlay { ShioriBookSpineCrease() }
                    .clipShape(coverShape)
                    .accessibilityHidden(true)

                Text(manga.title)
                    .font(.system(size: 13.5, weight: .medium))
                    .lineLimit(2)
                    .multilineTextAlignment(.leading)
                Spacer()
                Image(systemName: "chevron.right")
                    .font(.caption)
                    .foregroundStyle(.tertiary)
                    .accessibilityHidden(true)
            }
            .contentShape(Rectangle())
            .padding(.vertical, 3)
        }
        .buttonStyle(.plain)
    }

    private func listingTitle(_ listing: AidokuMacRunner.Listing) -> String {
        switch listing.name {
        case "Updates": "更新"
        case "Ranking": "排行"
        default: listing.name
        }
    }

    private func select(_ newTab: Tab) {
        if newTab == .search {
            focusSearch()
            return
        }
        tab = newTab
        switch newTab {
        case .home:
            resetResults()
            if homeRequest == nil { retryHome() }
        case .browse:
            start(.search(query: nil, filters: activeFilters))
        case .listing(let listing):
            start(.listing(listing))
        case .search:
            break // Dedicated search is entered through focusSearch.
        }
    }

    private func resetResults() {
        request = nil
        results = []
        nextPage = nil
        consecutiveEmptyPages = 0
        resultError = nil
        isLoadingResults = false
    }

    private func updateSearchDraft(_ draft: String) {
        guard tab == .search, selectedManga == nil else { return }
        let title = CommunitySourceSearchMode.title(in: draft)
        guard title != lastSearch else {
            pendingTitle = nil
            return
        }
        if let title {
            pendingTitle = title
        } else {
            submitSearch() // Clearing restores the unqualified filter results immediately.
        }
    }

    private func submitSearch() {
        guard tab == .search else { return }
        pendingTitle = nil
        let kind: Request.Kind
        switch searchMode.intent(for: query) {
        case .promptForTitle:
            lastSearch = nil
            resetResults()
            return
        case .browseByFilter:
            lastSearch = nil
            kind = .search(query: nil, filters: activeFilters)
        case .title(let title, let includesFilters):
            lastSearch = title
            kind = .search(query: title, filters: includesFilters ? activeFilters : [])
        }
        if request?.kind != kind || resultError != nil { start(kind) }
    }

    private func setFilter(_ id: String, _ value: FilterValue?) {
        guard filterOverrides[id] != value else { return }
        filterOverrides[id] = value
        reloadFilteredResults()
    }

    private func resetFilters() {
        guard !filterOverrides.isEmpty else { return }
        filterOverrides = [:]
        reloadFilteredResults()
    }

    private func reloadFilteredResults() {
        if tab == .browse {
            select(.browse)
        } else if tab == .search, searchMode.showsFilters(in: query) {
            submitSearch()
        }
    }

    private func start(_ kind: Request.Kind) {
        results = []
        nextPage = nil
        consecutiveEmptyPages = 0
        enqueue(kind, page: 1)
    }

    private func enqueue(_ kind: Request.Kind, page: Int) {
        resultError = nil
        isLoadingResults = true
        request = Request(kind: kind, page: page)
    }

    private func loadMore(after completed: Request, page: Int) {
        guard selectedManga == nil, pendingTitle == nil, !isLoadingResults, resultError == nil,
              request == completed, nextPage == page else { return }
        enqueue(completed.kind, page: page)
    }

    private func retryResults() {
        guard !isLoadingResults, let request else { return }
        consecutiveEmptyPages = 0
        enqueue(request.kind, page: nextPage ?? request.page)
    }

    private func loadListings() async {
        let source = loaded.source
        guard source.hasListings, source.features.providesListings else { return }
        let copyVersion = sourceSession.copySessionVersion
        isLoadingListings = true
        listingError = nil
        defer { if copyVersion == sourceSession.copySessionVersion { isLoadingListings = false } }

        do {
            let available = try await source.getListings()
            guard !Task.isCancelled, copyVersion == sourceSession.copySessionVersion else { return }

            var ids: Set<String> = []
            listings = available.filter { ids.insert($0.id).inserted }
            if let first = listings.first, !source.features.providesHome,
               request == nil, !openedSearchExplicitly {
                select(.listing(first))
            }
        } catch {
            guard !Task.isCancelled, copyVersion == sourceSession.copySessionVersion else { return }
            listingError = "读取榜单失败，仍可搜索：\(sourceErrorDescription(error))"
        }
    }

    private func loadSearchFilters() async {
        guard !isLoadingFilters else { return }
        isLoadingFilters = true
        filterError = nil
        defer { isLoadingFilters = false }
        let source = loaded.source
        do {
            let declared = try await source.getSearchFilters()
            guard !Task.isCancelled else { return }
            installSearchFilters(declared)
        } catch {
            guard !Task.isCancelled else { return }
            // Dynamic genres can fail independently. Keep the plugin's bundled filter menus usable.
            if searchFilters.isEmpty, let directory = source.url, directory.isFileURL,
               let data = try? Data(contentsOf: directory.appendingPathComponent("filters.json")),
               let filters = try? JSONDecoder().decode([AidokuMacRunner.Filter].self, from: data) {
                installSearchFilters(filters)
            }
            filterError = "部分筛选未能加载：\(sourceErrorDescription(error))"
        }
    }

    private func installSearchFilters(_ declared: [AidokuMacRunner.Filter]) {
        var seen: Set<String> = []
        searchFilters = declared.compactMap { CommunityBrowseFilter($0) }.filter { seen.insert($0.id).inserted }
        didLoadSearchFilters = true
        guard tab == .search, request == nil, CommunitySourceSearchMode.title(in: query) == nil else { return }
        if canBrowseByFilter, !openedSearchExplicitly {
            select(.browse)
        } else if searchMode.hasFilters {
            submitSearch()
        }
    }

    private func loadResults(_ active: Request) async {
        // A search handed off from the overview already has a completed first page.
        guard isLoadingResults, !Task.isCancelled, request == active else { return }
        do {
            let page: AidokuMacRunner.MangaPageResult
            switch active.kind {
            case .search(let query, let filters):
                page = try await loaded.source.getSearchMangaList(query: query, page: active.page, filters: filters)
            case .listing(let listing):
                page = try await loaded.source.getMangaList(listing: listing, page: active.page)
            }

            guard !Task.isCancelled, request == active else { return }
            let newEntries = CommunitySearchBatch.uniqueResults(page.entries, excluding: Set(results.map(\.key)), key: \.key)
            results.append(contentsOf: newEntries)
            nextPage = page.hasNextPage ? active.page + 1 : nil
            consecutiveEmptyPages = newEntries.isEmpty ? consecutiveEmptyPages + 1 : 0
            if nextPage != nil, consecutiveEmptyPages >= Self.emptyPageLimit {
                resultError = "图源连续返回空白或重复结果，已暂停自动加载。"
            }
            isLoadingResults = false
        } catch {
            guard !Task.isCancelled, request == active else { return }
            let prefix = if active.page > 1 {
                "加载下一页失败"
            } else {
                switch tab {
                case .search: "搜索失败"
                case .browse: "加载漫画失败"
                case .listing, .home: "加载榜单失败"
                }
            }
            resultError = "\(prefix)：\(sourceErrorDescription(error))"
            isLoadingResults = false
        }
    }
}

private struct SourcePosterTile: View {
    let manga: AidokuMacRunner.Manga
    let workID: CommunityLibraryEntry.ID
    let sourceName: String
    let inLibrary: Bool
    let action: () -> Void

    @State private var isHovered = false

    var body: some View {
        Button(action: action) {
            ShioriMacHardcoverTile(
                title: manga.title,
                isHovered: isHovered,
                artwork: {
                    CommunityMangaCover(cover: manga.cover, cornerRadius: 0, workID: workID)
                },
                topTrailingBadges: {
                    if inLibrary {
                        ShioriMacCornerBadge(text: "已在书库", style: .crimson)
                    }
                }
            )
        }
        .buttonStyle(.plain)
        .onHover { isHovered = $0 }
        .accessibilityLabel(inLibrary ? "\(manga.title)，已在书库" : manga.title)
        .help(manga.title)
    }
}
