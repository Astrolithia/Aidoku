import AidokuMacRunner
import SwiftUI

struct MobileSourceContentView: View {
    private enum Mode: Hashable {
        case home
        case listing(String)
        case search
    }

    private enum RequestKind: Equatable {
        case listing(AidokuMacRunner.Listing)
        case search(query: String?, filters: [FilterValue])
    }

    private typealias Pagination = CommunitySourcePagination<RequestKind, AidokuMacRunner.Manga>

    private typealias HomeLink = AidokuMacRunner.HomeComponent.Value.Link

    private struct HomeShelf: Identifiable {
        let id: Int
        let title: String?
        let subtitle: String?
        let links: [HomeLink]
        let listing: AidokuMacRunner.Listing?
        let bannerAspect: CGFloat?
        let bannerAutoScroll: TimeInterval?
        let featured: [AidokuMacRunner.Manga]?
        let featuredAutoScroll: TimeInterval?
        let isRanking: Bool

        init?(id: Int, component: AidokuMacRunner.HomeComponent) {
            self.id = id
            title = component.title
            subtitle = component.subtitle
            switch component.value {
            case .imageScroller(let images, let interval, let width, let height):
                links = images
                listing = nil
                featured = nil
                featuredAutoScroll = nil
                bannerAutoScroll = interval
                isRanking = false
                if let width, let height, width > 0, height > 0 {
                    bannerAspect = min(max(CGFloat(width) / CGFloat(height), 1.5), 2.25)
                } else {
                    bannerAspect = 1.9
                }
            case .bigScroller(let entries, let interval):
                links = []
                listing = nil
                bannerAspect = nil
                bannerAutoScroll = nil
                featured = entries
                featuredAutoScroll = interval
                isRanking = false
            case .scroller(let entries, let destination):
                links = entries
                listing = destination
                bannerAspect = nil
                bannerAutoScroll = nil
                featured = nil
                featuredAutoScroll = nil
                isRanking = false
            case .mangaList(let ranking, _, let entries, let destination):
                links = entries
                listing = destination
                bannerAspect = nil
                bannerAutoScroll = nil
                featured = nil
                featuredAutoScroll = nil
                isRanking = ranking
            case .mangaChapterList(_, let entries, let destination):
                links = entries.map { item in
                    var link = item.manga.intoLink()
                    link.subtitle = item.chapter.communityDisplayTitle
                    return link
                }
                listing = destination
                bannerAspect = nil
                bannerAutoScroll = nil
                featured = nil
                featuredAutoScroll = nil
                isRanking = false
            case .links(let entries):
                links = entries
                listing = nil
                bannerAspect = nil
                bannerAutoScroll = nil
                featured = nil
                featuredAutoScroll = nil
                isRanking = false
            case .filters:
                return nil
            }
            guard !links.isEmpty || featured?.isEmpty == false else { return nil }
        }
    }

    let loaded: LoadedCommunitySource
    var initialSearchSeed: CommunitySourceSearchSeed<AidokuMacRunner.Manga>?

    @Environment(\.colorScheme) private var colorScheme
    @EnvironmentObject private var library: CommunityLibrary
    @ObservedObject private var session: CommunitySourceSession
    @State private var mode: Mode
    @State private var listings: [AidokuMacRunner.Listing] = []
    @State private var activeListing: AidokuMacRunner.Listing?
    @State private var searchFilters: [CommunityBrowseFilter] = []
    @State private var filterOverrides: [String: FilterValue] = [:]
    @State private var query = ""
    @State private var submittedQuery: String?

    @State private var home: AidokuMacRunner.Home?
    @State private var isLoadingHome = false
    @State private var homeError: String?

    @State private var pagination: Pagination
    @State private var activeFetchID: UUID?
    @State private var showsSettings = false

    init(
        loaded: LoadedCommunitySource,
        initialSearchSeed: CommunitySourceSearchSeed<AidokuMacRunner.Manga>? = nil
    ) {
        self.loaded = loaded
        self.initialSearchSeed = initialSearchSeed
        _session = ObservedObject(wrappedValue: loaded.session)
        if let seed = initialSearchSeed {
            _mode = State(initialValue: .search)
            _query = State(initialValue: seed.query)
            _submittedQuery = State(initialValue: seed.query)
            _pagination = State(initialValue: Pagination(
                seededKind: .search(query: seed.query, filters: []),
                entries: seed.entries,
                nextPage: seed.nextPage
            ))
        } else {
            _pagination = State(initialValue: Pagination())
            _mode = State(initialValue: loaded.source.features.providesHome ? .home : .search)
        }
    }

    var body: some View {
        VStack(spacing: 0) {
            sessionNoticeBanner
            modeBar
            if mode == .search && !searchFilters.isEmpty {
                filterBar
            }
            contentArea
        }
        .background(ShioriTheme.canvas)
        .scrollDismissesKeyboard(.immediately)
        .mobileTapBlankToDismissKeyboard()
        .navigationTitle(loaded.source.name)
        .navigationBarTitleDisplayMode(.inline)
        .toolbar(.visible, for: .navigationBar)
        .searchable(text: $query, prompt: "在「\(loaded.source.name)」内搜索")
        .onSubmit(of: .search) {
            MobileKeyboard.dismiss()
            mode = .search
            submittedQuery = CommunitySearchBatch.keyword(query)
            startCurrentResults()
        }
        .toolbar {
            ToolbarItem(placement: .topBarTrailing) {
                Button(
                    "图源配置与登录",
                    systemImage: session.isSignedIn ? "person.crop.circle.badge.checkmark" : "gearshape"
                ) {
                    showsSettings = true
                }
            }
        }
        .sheet(isPresented: $showsSettings) {
            MobileSourceSettingsView(source: loaded.source, onSessionChange: {
                reloadActiveView()
            }, session: session)
        }
        .task {
            await bootstrapSource()
        }
        .task(id: pagination.request) { [active = pagination.request] in
            if let active {
                await loadPage(active)
            }
        }
    }

    @ViewBuilder
    private var sessionNoticeBanner: some View {
        let notice = session.zeroSessionNotice ?? session.tokenSessionNotice
        if let notice {
            HStack(spacing: 10) {
                Image(systemName: "exclamationmark.triangle.fill")
                    .foregroundStyle(.orange)
                Text(notice)
                    .font(.footnote)
                Spacer()
                Button("去登录") { showsSettings = true }
                    .font(.footnote.weight(.semibold))
            }
            .padding(.horizontal, 16)
            .padding(.vertical, 8)
            .background(Color.orange.opacity(0.12))
        }
    }

    private var modeBar: some View {
        ScrollView(.horizontal, showsIndicators: false) {
            HStack(spacing: 8) {
                if loaded.source.features.providesHome {
                    modeChip(title: "首页", selected: mode == .home) {
                        mode = .home
                        pagination.reset()
                        if home == nil { Task { await loadHome() } }
                    }
                }
                ForEach(listings, id: \.id) { listing in
                    modeChip(title: listing.name, selected: mode == .listing(listing.id)) {
                        activeListing = listing
                        mode = .listing(listing.id)
                        startCurrentResults()
                    }
                }
                modeChip(title: "筛选 / 搜索", selected: mode == .search) {
                    // Listings and search share the result buffer, but not their page cursors.
                    guard mode != .search || (pagination.entries.isEmpty && !pagination.isLoading) else { return }
                    mode = .search
                    startCurrentResults()
                }
            }
            .padding(.horizontal, 16)
            .padding(.vertical, 8)
        }
    }

    private func modeChip(title: String, selected: Bool, action: @escaping () -> Void) -> some View {
        ShioriSmartPill(title: title, isSelected: selected, action: action)
    }

    private var filterBar: some View {
        ScrollView(.horizontal, showsIndicators: false) {
            HStack(spacing: 8) {
                ForEach(searchFilters) { filter in
                    filterMenu(filter)
                }
                if !filterOverrides.isEmpty {
                    Button("重置筛选") {
                        filterOverrides = [:]
                        startCurrentResults()
                    }
                    .font(.caption.weight(.semibold))
                    .foregroundStyle(Color.accentColor)
                    .padding(.horizontal, 11)
                    .padding(.vertical, 6)
                    .background(Capsule().fill(ShioriTheme.softCrimsonFill(for: colorScheme)))
                    .buttonStyle(.plain)
                }
            }
            .padding(.horizontal, 16)
            .padding(.bottom, 8)
        }
    }

    @ViewBuilder
    private func filterMenu(_ filter: CommunityBrowseFilter) -> some View {
        switch filter.kind {
        case .select(let options, let defaultID):
            let selected: String = if case .select(_, let value)? = filterOverrides[filter.id] {
                value
            } else {
                defaultID
            }
            let currentTitle = options.first { $0.value == selected }?.title
            Menu {
                ForEach(options.indices, id: \.self) { index in
                    let option = options[index]
                    Button {
                        filterOverrides[filter.id] = option.value == defaultID ? nil : .select(id: filter.id, value: option.value)
                        startCurrentResults()
                    } label: {
                        if option.value == selected {
                            Label(option.title, systemImage: "checkmark")
                        } else {
                            Text(option.title)
                        }
                    }
                }
            } label: {
                filterPill(currentTitle.map { "\(filter.title)：\($0)" } ?? filter.title, active: selected != defaultID)
            }
        case .sort(let options, let canAscend, let defaultIndex, let defaultAscending):
            let selected: SortFilterValue? = if case .sort(let value)? = filterOverrides[filter.id] { value } else { nil }
            let index = selected.map { Int($0.index) } ?? defaultIndex
            let ascending = selected?.ascending ?? defaultAscending
            let title = "\(filter.title)：\(options[index])" + (canAscend ? (ascending ? " ↑" : " ↓") : "")
            Menu {
                ForEach(options.indices, id: \.self) { optionIndex in
                    Button {
                        applySort(filter.id, index: optionIndex, ascending: false,
                                  defaultIndex: defaultIndex, defaultAscending: defaultAscending)
                    } label: {
                        if optionIndex == index {
                            Label(options[optionIndex], systemImage: "checkmark")
                        } else {
                            Text(options[optionIndex])
                        }
                    }
                }
                if canAscend {
                    Divider()
                    Button {
                        applySort(filter.id, index: index, ascending: true,
                                  defaultIndex: defaultIndex, defaultAscending: defaultAscending)
                    } label: {
                        if ascending { Label("升序", systemImage: "checkmark") } else { Text("升序") }
                    }
                    Button {
                        applySort(filter.id, index: index, ascending: false,
                                  defaultIndex: defaultIndex, defaultAscending: defaultAscending)
                    } label: {
                        if !ascending { Label("降序", systemImage: "checkmark") } else { Text("降序") }
                    }
                }
            } label: {
                filterPill(title, active: selected != nil)
            }
        }
    }

    private func filterPill(_ title: String, active: Bool) -> some View {
        HStack(spacing: 4) {
            Text(title)
            Image(systemName: "chevron.down")
                .font(.caption2)
        }
        .font(.caption.weight(active ? .semibold : .medium))
        .padding(.horizontal, 11)
        .padding(.vertical, 6)
        .foregroundStyle(active ? Color.accentColor : Color.primary)
        .background(
            Capsule()
                .fill(active ? ShioriTheme.softCrimsonFill(for: colorScheme) : ShioriTheme.card)
        )
        .overlay(
            Capsule()
                .strokeBorder(active ? Color.clear : ShioriTheme.cardBorder(for: colorScheme), lineWidth: 0.5)
        )
    }

    private func applySort(_ id: String, index: Int, ascending: Bool, defaultIndex: Int, defaultAscending: Bool) {
        if index == defaultIndex && ascending == defaultAscending {
            filterOverrides[id] = nil
        } else {
            filterOverrides[id] = .sort(SortFilterValue(id: id, index: index, ascending: ascending))
        }
        startCurrentResults()
    }

    private var contentArea: some View {
        GeometryReader { proxy in
            let layout = MobileSourceBookLayout(width: proxy.size.width, isPad: ShioriTheme.isPad)
            switch mode {
            case .home:
                homeView(layout: layout)
            case .listing, .search:
                resultsGridView(layout: layout)
            }
        }
    }

    @ViewBuilder
    private func homeView(layout: MobileSourceBookLayout) -> some View {
        if isLoadingHome && home == nil {
            ProgressView("正在加载图源首页…")
                .frame(maxWidth: .infinity, maxHeight: .infinity)
        } else if let homeError, home == nil {
            ContentUnavailableView {
                Label("首页加载失败", systemImage: "exclamationmark.triangle")
            } description: {
                Text(homeError)
            } actions: {
                Button("重试") { Task { await loadHome() } }
                    .buttonStyle(.glassProminent)
            }
        } else if let home {
            let shelves = home.components.enumerated().compactMap { HomeShelf(id: $0.offset, component: $0.element) }
            if shelves.isEmpty {
                ContentUnavailableView("图源没有返回首页内容", systemImage: "books.vertical")
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
            } else {
                ScrollView {
                    LazyVStack(alignment: .leading, spacing: 22) {
                        ForEach(shelves) { shelf in
                            homeShelfView(shelf, layout: layout)
                        }
                    }
                    .padding(.top, 6)
                    .padding(.bottom, 24)
                }
                .refreshable { await loadHome() }
            }
        } else {
            ProgressView()
                .frame(maxWidth: .infinity, maxHeight: .infinity)
        }
    }

    private func homeShelfView(_ shelf: HomeShelf, layout: MobileSourceBookLayout) -> some View {
        VStack(alignment: .leading, spacing: 12) {
            if let title = shelf.title, !title.isEmpty {
                HStack(alignment: .center) {
                    VStack(alignment: .leading, spacing: 2) {
                        Text(title)
                            .font(.title3.weight(.bold))
                            .foregroundStyle(.primary)
                        if let subtitle = shelf.subtitle, !subtitle.isEmpty {
                            Text(subtitle)
                                .font(.caption)
                                .foregroundStyle(.secondary)
                        }
                    }
                    Spacer()
                    if let listing = shelf.listing {
                        Button {
                            openListing(listing)
                        } label: {
                            HStack(spacing: 3) {
                                Text("查看全部")
                                Image(systemName: "chevron.right")
                                    .font(.caption2.weight(.bold))
                            }
                            .font(.caption.weight(.bold))
                            .foregroundStyle(Color.accentColor)
                            .padding(.horizontal, 11)
                            .padding(.vertical, 5)
                            .background(
                                Capsule()
                                    .fill(ShioriTheme.softCrimsonFill(for: colorScheme))
                            )
                            .frame(minHeight: 44)
                            .contentShape(Rectangle())
                        }
                        .buttonStyle(.plain)
                    }
                }
                .padding(.horizontal, 16)
            }

            if let featured = shelf.featured {
                MobileHomeFeaturedCarousel(
                    loaded: loaded,
                    entries: featured,
                    autoScrollInterval: shelf.featuredAutoScroll
                )
            } else if let bannerAspect = shelf.bannerAspect {
                MobileHomeBannerCarousel(
                    loaded: loaded,
                    links: shelf.links,
                    bannerAspect: bannerAspect,
                    autoScrollInterval: shelf.bannerAutoScroll,
                    onListing: { openListing($0) }
                )
            } else {
                ScrollView(.horizontal, showsIndicators: false) {
                    LazyHStack(alignment: .top, spacing: layout.spacing) {
                        ForEach(shelf.links.indices, id: \.self) { index in
                            let rank = shelf.isRanking ? (index + 1) : nil
                            homeMangaCardLink(shelf.links[index], rank: rank)
                                .frame(width: layout.shelfCardWidth, alignment: .leading)
                        }
                    }
                    .padding(.horizontal, layout.sideMargin)
                    .padding(.vertical, 2)
                }
            }
        }
    }

    @ViewBuilder
    private func homeMangaCardLink(_ link: HomeLink, rank: Int?) -> some View {
        switch link.value {
        case .manga(let manga):
            NavigationLink {
                MobileMangaDetailView(
                    sourceID: loaded.source.key,
                    sourceName: loaded.source.name,
                    manga: manga,
                    preloadedSource: loaded
                )
            } label: {
                homeMangaCardTray(link, workKey: manga.key, rank: rank)
            }
            .buttonStyle(.plain)
        case .listing(let listing):
            Button {
                openListing(listing)
            } label: {
                homeMangaCardTray(link, workKey: nil, rank: rank)
            }
            .buttonStyle(.plain)
        case .url(let address):
            if let url = Self.validWebURL(address) {
                Link(destination: url) {
                    homeMangaCardTray(link, workKey: nil, rank: rank)
                }
                .buttonStyle(.plain)
            } else {
                homeMangaCardTray(link, workKey: nil, rank: rank)
            }
        case nil:
            homeMangaCardTray(link, workKey: nil, rank: rank)
        }
    }

    /// Concept C white card tray matching `MobileLibraryView` book cards.
    private func homeMangaCardTray(_ link: HomeLink, workKey: String?, rank: Int?) -> some View {
        let fallback = workKey.flatMap {
            CommunityWenkuCover.canonical(sourceID: loaded.source.key, mangaKey: $0)?.absoluteString
        }
        let workID = workKey.map { CommunityLibraryEntry.ID(sourceID: loaded.source.key, mangaKey: $0) }
        let isSaved = workID.map { library.contains($0) } ?? false
        let cleanedTitle = CommunityMangaTitle.cleaned(link.title, sourceID: loaded.source.key)
        let subtitle = link.subtitle?.trimmingCharacters(in: .whitespacesAndNewlines)

        return VStack(alignment: .leading, spacing: 8) {
            ZStack {
                CommunityMangaCover(
                    cover: link.imageUrl,
                    cornerRadius: 11,
                    placeholderFont: .title3,
                    workID: workID,
                    fallbackCover: fallback
                )

                VStack {
                    HStack {
                        if let rank {
                            ShioriCornerBadge(
                                text: "TOP \(rank)",
                                style: rank <= 3 ? .crimson : .darkGlass
                            )
                        }
                        Spacer(minLength: 4)
                        if isSaved {
                            ShioriCornerBadge(text: "已在书库", style: .crimson)
                        }
                    }
                    Spacer()
                }
                .padding(6)
            }

            VStack(alignment: .leading, spacing: 6) {
                Text(cleanedTitle.isEmpty ? loaded.source.name : cleanedTitle)
                    .font(.subheadline.weight(.semibold))
                    .foregroundStyle(.primary)
                    .lineLimit(ShioriTheme.isPad ? 2 : 1, reservesSpace: ShioriTheme.isPad)
                    .frame(maxWidth: .infinity, alignment: .leading)

                HStack(spacing: 5) {
                    ShioriTagPill(
                        text: loaded.source.name,
                        tone: .forSource(id: loaded.source.key, name: loaded.source.name)
                    )

                    Spacer(minLength: 2)

                    if let subtitle, !subtitle.isEmpty {
                        Text(subtitle)
                            .font(.caption2)
                            .foregroundStyle(.secondary)
                            .lineLimit(1)
                    }
                }
            }
            .padding(.horizontal, 2)
            .padding(.bottom, 2)
        }
        .padding(7)
        .shioriCardTray(cornerRadius: 17)
    }

    @ViewBuilder
    private func resultsGridView(layout: MobileSourceBookLayout) -> some View {
        let entries = pagination.entries
        if pagination.isLoading && entries.isEmpty {
            ProgressView("正在加载内容…")
                .frame(maxWidth: .infinity, maxHeight: .infinity)
        } else if let pageError = pagination.errorMessage, entries.isEmpty {
            ContentUnavailableView {
                Label("加载失败", systemImage: "exclamationmark.triangle")
            } description: {
                Text(pageError)
            } actions: {
                Button("重试") { retryResults() }
                    .buttonStyle(.glassProminent)
            }
        } else if entries.isEmpty && pagination.nextPage == nil {
            ContentUnavailableView(
                "没有找到作品",
                systemImage: "magnifyingglass",
                description: Text("尝试更换关键词或调整筛选条件。")
            )
            .frame(maxWidth: .infinity, maxHeight: .infinity)
        } else {
            let columns = Array(repeating: GridItem(.flexible(), spacing: layout.spacing, alignment: .top), count: layout.columns)
            let prefetchKeys = Set(entries.suffix(max(layout.columns, 4)).map(\.key))
            ScrollView {
                LazyVGrid(columns: columns, spacing: layout.rowSpacing) {
                    ForEach(entries, id: \.key) { manga in
                        let workID = CommunityLibraryEntry.ID(sourceID: loaded.source.key, mangaKey: manga.key)
                        let isSaved = library.contains(workID)
                        NavigationLink {
                            MobileMangaDetailView(
                                sourceID: loaded.source.key,
                                sourceName: loaded.source.name,
                                manga: manga,
                                preloadedSource: loaded
                            )
                        } label: {
                            VStack(alignment: .leading, spacing: 8) {
                                ZStack(alignment: .topTrailing) {
                                    CommunityMangaCover(
                                        cover: manga.cover,
                                        cornerRadius: 12,
                                        placeholderFont: .title2,
                                        workID: workID,
                                        fallbackCover: CommunityWenkuCover.canonical(sourceID: loaded.source.key, mangaKey: manga.key)?.absoluteString
                                    )
                                    if isSaved {
                                        ShioriCornerBadge(text: "已在书库", style: .crimson)
                                            .padding(7)
                                    }
                                }

                                VStack(alignment: .leading, spacing: 6) {
                                    Text(CommunityMangaTitle.cleaned(manga.title, sourceID: loaded.source.key))
                                        .font(.subheadline.weight(.semibold))
                                        .foregroundStyle(.primary)
                                        .lineLimit(ShioriTheme.isPad ? 2 : 1, reservesSpace: ShioriTheme.isPad)
                                        .frame(maxWidth: .infinity, alignment: .leading)

                                    ShioriTagPill(
                                        text: loaded.source.name,
                                        tone: .forSource(id: loaded.source.key, name: loaded.source.name)
                                    )
                                }
                                .padding(.horizontal, 3)
                                .padding(.bottom, 2)
                            }
                            .padding(8)
                            .shioriCardTray(cornerRadius: 18)
                        }
                        .buttonStyle(.plain)
                        .onAppear {
                            if prefetchKeys.contains(manga.key),
                               let completed = pagination.request,
                               let page = pagination.nextPage {
                                loadMore(after: completed, page: page)
                            }
                        }
                    }
                }
                .padding(.horizontal, layout.sideMargin)
                .padding(.vertical, 8)

                paginationFooter
            }
            .refreshable { await refreshResults() }
        }
    }

    @ViewBuilder
    private var paginationFooter: some View {
        if pagination.isLoading {
            ProgressView("正在加载更多…")
                .controlSize(.small)
                .frame(maxWidth: .infinity, minHeight: 40)
                .padding(.bottom, 20)
        } else if let pageError = pagination.errorMessage {
            VStack(spacing: 8) {
                Text(pageError)
                    .font(.footnote)
                    .foregroundStyle(.secondary)
                    .multilineTextAlignment(.center)
                Button("重试加载下一页") {
                    retryResults()
                }
                .buttonStyle(.glass)
            }
            .padding(.horizontal, 16)
            .padding(.bottom, 20)
        } else if let activeRequest = pagination.request, let nextPage = pagination.nextPage {
            Color.clear
                .frame(maxWidth: .infinity, minHeight: 44)
                .overlay {
                    Color.clear
                        .onScrollVisibilityChange(threshold: 0.1) { isVisible in
                            if isVisible {
                                loadMore(after: activeRequest, page: nextPage)
                            }
                        }
                }
                .id(activeRequest.id)
                .accessibilityHidden(true)
        }
    }

    private func openListing(_ listing: AidokuMacRunner.Listing) {
        activeListing = listings.first { $0.id == listing.id } ?? listing
        mode = .listing(listing.id)
        startCurrentResults()
    }

    private func bootstrapSource() async {
        let source = loaded.source
        if source.hasListings && source.features.providesListings {
            if let available = try? await source.getListings() {
                var ids = Set<String>()
                listings = available.filter { ids.insert($0.id).inserted }
            }
        }
        if let declared = try? await source.getSearchFilters() {
            searchFilters = declared.compactMap(CommunityBrowseFilter.init)
        } else if let directory = source.url, directory.isFileURL,
                  let data = try? Data(contentsOf: directory.appendingPathComponent("filters.json")),
                  let bundled = try? JSONDecoder().decode([AidokuMacRunner.Filter].self, from: data) {
            searchFilters = bundled.compactMap(CommunityBrowseFilter.init)
        }
        if mode == .home {
            if home == nil && !isLoadingHome {
                await loadHome()
            }
        } else if pagination.request == nil {
            startCurrentResults()
        }
    }

    private func reloadActiveView() {
        if mode == .home {
            Task { await loadHome() }
        } else {
            startCurrentResults()
        }
    }

    private func loadHome() async {
        guard loaded.source.features.providesHome else { return }
        isLoadingHome = true
        homeError = nil
        defer { isLoadingHome = false }
        do {
            home = try await loaded.source.getHome()
        } catch {
            guard !MobileCancellation.isCancelled(error) else { return }
            homeError = error.localizedDescription
        }
    }

    private var currentRequestKind: RequestKind? {
        switch mode {
        case .listing:
            guard let listing = activeListing else { return nil }
            return .listing(listing)
        case .search, .home:
            let activeFilters = searchFilters.compactMap { filterOverrides[$0.id] }
            return .search(query: submittedQuery, filters: activeFilters)
        }
    }

    @discardableResult
    private func startCurrentResults() -> Pagination.Request? {
        guard let kind = currentRequestKind else {
            pagination.reset()
            return nil
        }
        return pagination.start(kind)
    }

    private func loadMore(after completed: Pagination.Request, page: Int) {
        pagination.loadMore(after: completed, page: page)
    }

    private func retryResults() {
        if pagination.retry() == nil {
            startCurrentResults()
        }
    }

    private func refreshResults() async {
        guard let request = startCurrentResults() else { return }
        await loadPage(request)
    }

    private func loadPage(_ active: Pagination.Request) async {
        guard pagination.isLoading, pagination.request == active, activeFetchID != active.id else { return }
        activeFetchID = active.id
        defer {
            if activeFetchID == active.id { activeFetchID = nil }
        }
        do {
            let result: AidokuMacRunner.MangaPageResult
            switch active.kind {
            case .listing(let listing):
                result = try await loaded.source.getMangaList(listing: listing, page: active.page)
            case .search(let query, let filters):
                result = try await loaded.source.getSearchMangaList(query: query, page: active.page, filters: filters)
            }
            guard !Task.isCancelled else {
                pagination.cancel(active)
                return
            }
            pagination.finish(active, fetched: result.entries, hasNextPage: result.hasNextPage, key: \.key)
        } catch {
            guard !MobileCancellation.isCancelled(error) else {
                pagination.cancel(active)
                return
            }
            pagination.fail(active, message: error.localizedDescription)
        }
    }

    fileprivate static func validWebURL(_ address: String?) -> URL? {
        guard let address, let url = URL(string: address), url.host != nil,
              let scheme = url.scheme?.lowercased(), ["https", "http"].contains(scheme) else { return nil }
        return url
    }
}

// MARK: - Top Landscape Image Scroller Carousel (CopyManga / Zaimanhua Hero Banners)

private struct MobileHomeBannerCarousel: View {
    let loaded: LoadedCommunitySource
    let links: [AidokuMacRunner.HomeComponent.Value.Link]
    let bannerAspect: CGFloat
    let autoScrollInterval: TimeInterval?
    let onListing: (AidokuMacRunner.Listing) -> Void

    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var currentPage: Int? = 0
    @State private var isUserScrolling = false
    @State private var containerWidth: CGFloat = 393

    var body: some View {
        let layout = MobileBannerLayout(
            width: containerWidth, aspect: bannerAspect, count: links.count, isPad: ShioriTheme.isPad
        )
        let activeIndex = min(max(currentPage ?? 0, 0), max(0, layout.positions - 1))

        VStack(spacing: 10) {
            if ShioriTheme.isPad && layout.positions <= 1 {
                HStack(spacing: MobileBannerLayout.spacing) { cards(layout) }
                    .padding(.vertical, 3)
                    .frame(maxWidth: .infinity)
            } else {
                ScrollView(.horizontal, showsIndicators: false) {
                    LazyHStack(spacing: MobileBannerLayout.spacing) { cards(layout) }
                        .scrollTargetLayout()
                        .padding(.horizontal, ShioriTheme.isPad ? 0 : layout.sideMargin)
                        .padding(.vertical, 3)
                }
                .contentMargins(.horizontal, ShioriTheme.isPad ? layout.sideMargin : nil, for: .scrollContent)
                .scrollTargetBehavior(.viewAligned)
                .scrollPosition(id: $currentPage, anchor: .leading)
                .onScrollPhaseChange { _, phase in
                    isUserScrolling = phase.isScrolling
                }
            }

            if layout.positions > 1 {
                MobileCarouselPageDots(count: layout.positions, activeIndex: activeIndex) { index in
                    withAnimation(.snappy(duration: 0.25)) {
                        currentPage = index
                    }
                }
            }
        }
        .onGeometryChange(for: CGFloat.self) { proxy in
            proxy.size.width
        } action: { newWidth in
            if newWidth > 0 { containerWidth = newWidth }
        }
        .onChange(of: layout.positions) { _, positions in
            if positions <= 1 { isUserScrolling = false }
            if let currentPage, currentPage >= positions {
                self.currentPage = max(0, positions - 1)
            }
        }
        .task(id: "\(activeIndex)-\(layout.positions)-\(isUserScrolling)") {
            guard !reduceMotion, !isUserScrolling, layout.positions > 1,
                  let raw = autoScrollInterval, raw.isFinite, raw > 0 else { return }
            let delay = min(max(raw, 3.5), 60)
            do {
                try await Task.sleep(for: .seconds(delay))
            } catch {
                return
            }
            guard !Task.isCancelled, !isUserScrolling else { return }
            withAnimation(.snappy(duration: 0.3)) {
                currentPage = (activeIndex + 1) % layout.positions
            }
        }
    }

    private func cards(_ layout: MobileBannerLayout) -> some View {
        ForEach(links.indices, id: \.self) { index in
            bannerDestination(links[index], innerWidth: layout.imageWidth, innerHeight: layout.imageHeight)
                .frame(width: layout.cardWidth, height: layout.cardHeight)
                .id(index)
        }
    }

    @ViewBuilder
    private func bannerDestination(
        _ link: AidokuMacRunner.HomeComponent.Value.Link,
        innerWidth: CGFloat,
        innerHeight: CGFloat
    ) -> some View {
        switch link.value {
        case .manga(let manga):
            NavigationLink {
                MobileMangaDetailView(
                    sourceID: loaded.source.key,
                    sourceName: loaded.source.name,
                    manga: manga,
                    preloadedSource: loaded
                )
            } label: {
                bannerCardBody(link, innerWidth: innerWidth, innerHeight: innerHeight)
            }
            .buttonStyle(.plain)
        case .listing(let listing):
            Button {
                onListing(listing)
            } label: {
                bannerCardBody(link, innerWidth: innerWidth, innerHeight: innerHeight)
            }
            .buttonStyle(.plain)
        case .url(let address):
            if let url = MobileSourceContentView.validWebURL(address) {
                Link(destination: url) {
                    bannerCardBody(link, innerWidth: innerWidth, innerHeight: innerHeight)
                }
                .buttonStyle(.plain)
            } else {
                bannerCardBody(link, innerWidth: innerWidth, innerHeight: innerHeight)
            }
        case nil:
            bannerCardBody(link, innerWidth: innerWidth, innerHeight: innerHeight)
        }
    }

    private func bannerCardBody(
        _ link: AidokuMacRunner.HomeComponent.Value.Link,
        innerWidth: CGFloat,
        innerHeight: CGFloat
    ) -> some View {
        let title = link.title.trimmingCharacters(in: .whitespacesAndNewlines)

        return ZStack(alignment: .bottomLeading) {
            MobileLandscapeBannerImage(
                urlString: link.imageUrl,
                width: innerWidth,
                height: innerHeight,
                cornerRadius: 13
            )

            if !title.isEmpty {
                LinearGradient(
                    colors: [.clear, .black.opacity(0.68)],
                    startPoint: .top,
                    endPoint: .bottom
                )
                .frame(width: innerWidth, height: min(56, innerHeight * 0.45))
                .allowsHitTesting(false)

                HStack(spacing: 6) {
                    Text(title)
                        .font(.caption.weight(.semibold))
                        .foregroundStyle(.white)
                        .lineLimit(1)
                    Spacer(minLength: 4)
                    if link.value != nil {
                        Image(systemName: "chevron.right")
                            .font(.caption2.weight(.bold))
                            .foregroundStyle(.white.opacity(0.85))
                    }
                }
                .padding(.horizontal, 12)
                .padding(.bottom, 9)
                .frame(width: innerWidth)
            }
        }
        .frame(width: innerWidth, height: innerHeight)
        .clipShape(RoundedRectangle(cornerRadius: 13, style: .continuous))
        .padding(MobileBannerLayout.inset)
        .shioriCardTray(cornerRadius: 18)
    }
}

private struct MobileLandscapeBannerImage: View {
    let urlString: String?
    let width: CGFloat
    let height: CGFloat
    let cornerRadius: CGFloat

    @State private var image: CGImage?
    @State private var failed = false

    private var resolvedURL: URL? {
        CommunityImageURL.coverAddress(urlString)
    }

    var body: some View {
        let shape = RoundedRectangle(cornerRadius: cornerRadius, style: .continuous)
        let loader = CommunityCoverImages.shared

        shape
            .fill(.quaternary)
            .frame(width: width, height: height)
            .overlay {
                if let url = resolvedURL, let cgImage = image ?? loader.cached(url) {
                    Image(decorative: cgImage, scale: 1)
                        .resizable()
                        .scaledToFill()
                        .frame(width: width, height: height)
                        .clipped()
                } else if failed || resolvedURL == nil {
                    Image(systemName: "photo")
                        .font(.title2)
                        .foregroundStyle(.secondary)
                } else {
                    ProgressView()
                        .controlSize(.small)
                }
            }
            .clipShape(shape)
            .task(id: resolvedURL) {
                guard image == nil, let url = resolvedURL else { return }
                if let cached = loader.cached(url) {
                    image = cached
                    return
                }
                let loadedImage = await loader.load(url)
                guard !Task.isCancelled else { return }
                if let loadedImage {
                    image = loadedImage
                } else {
                    failed = true
                }
            }
    }
}

// MARK: - Featured BigScroller Carousel (Zaimanhua / Wenku8 Featured Recommendations)

private struct MobileHomeFeaturedCarousel: View {
    let loaded: LoadedCommunitySource
    let entries: [AidokuMacRunner.Manga]
    let autoScrollInterval: TimeInterval?

    @Environment(\.colorScheme) private var colorScheme
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @EnvironmentObject private var library: CommunityLibrary
    @State private var currentPage: Int? = 0
    @State private var isUserScrolling = false

    private var activeIndex: Int {
        min(max(currentPage ?? 0, 0), max(0, entries.count - 1))
    }

    var body: some View {
        VStack(spacing: 10) {
            GeometryReader { proxy in
                let horizontalMargin: CGFloat = 16
                let peekGap: CGFloat = entries.count > 1 ? 22 : 0
                let cardWidth = max(240, proxy.size.width - horizontalMargin * 2 - peekGap)

                ScrollView(.horizontal, showsIndicators: false) {
                    LazyHStack(spacing: 12) {
                        ForEach(entries.indices, id: \.self) { index in
                            featuredCard(entries[index])
                                .frame(width: cardWidth, height: 162)
                                .id(index)
                        }
                    }
                    .scrollTargetLayout()
                    .padding(.horizontal, horizontalMargin)
                }
                .scrollTargetBehavior(.viewAligned)
                .scrollPosition(id: $currentPage, anchor: .leading)
                .onScrollPhaseChange { _, phase in
                    isUserScrolling = phase.isScrolling
                }
            }
            .frame(height: 166)

            if entries.count > 1 {
                MobileCarouselPageDots(count: entries.count, activeIndex: activeIndex) { index in
                    withAnimation(reduceMotion ? nil : .snappy(duration: 0.25)) {
                        currentPage = index
                    }
                }
            }
        }
        .task(id: "\(activeIndex)-\(isUserScrolling)") {
            guard !reduceMotion, !isUserScrolling, entries.count > 1,
                  let raw = autoScrollInterval, raw.isFinite, raw > 0 else { return }
            let delay = min(max(raw, 4), 60)
            do {
                try await Task.sleep(for: .seconds(delay))
            } catch {
                return
            }
            guard !Task.isCancelled, !isUserScrolling else { return }
            withAnimation(.snappy(duration: 0.3)) {
                currentPage = (activeIndex + 1) % entries.count
            }
        }
    }

    private func featuredCard(_ manga: AidokuMacRunner.Manga) -> some View {
        let workID = CommunityLibraryEntry.ID(sourceID: loaded.source.key, mangaKey: manga.key)
        let isSaved = library.contains(workID)
        let authors = CommunityMangaTags.displayNames(manga.authors)
        let tags = CommunityMangaTags.displayNames(manga.tags)
        let synopsis = manga.description?
            .replacingOccurrences(of: "\r\n", with: " ")
            .replacingOccurrences(of: "\n", with: " ")
            .trimmingCharacters(in: .whitespacesAndNewlines)

        return NavigationLink {
            MobileMangaDetailView(
                sourceID: loaded.source.key,
                sourceName: loaded.source.name,
                manga: manga,
                preloadedSource: loaded
            )
        } label: {
            HStack(alignment: .top, spacing: 12) {
                ZStack(alignment: .topTrailing) {
                    CommunityMangaCover(
                        cover: manga.cover,
                        cornerRadius: 11,
                        placeholderFont: .title3,
                        workID: workID,
                        fallbackCover: CommunityWenkuCover.canonical(
                            sourceID: loaded.source.key,
                            mangaKey: manga.key
                        )?.absoluteString
                    )
                    .frame(width: 92, height: 138)

                    if isSaved {
                        ShioriCornerBadge(text: "已收", style: .crimson)
                            .padding(5)
                    }
                }

                VStack(alignment: .leading, spacing: 6) {
                    Text(CommunityMangaTitle.cleaned(manga.title, sourceID: loaded.source.key))
                        .font(.subheadline.weight(.bold))
                        .foregroundStyle(.primary)
                        .lineLimit(2)
                        .multilineTextAlignment(.leading)

                    if !authors.isEmpty {
                        Text(authors.joined(separator: " · "))
                            .font(.caption.weight(.medium))
                            .foregroundStyle(.secondary)
                            .lineLimit(1)
                    }

                    if let synopsis, !synopsis.isEmpty {
                        Text(synopsis)
                            .font(.caption)
                            .foregroundStyle(.secondary)
                            .lineLimit(authors.isEmpty ? 3 : 2)
                            .multilineTextAlignment(.leading)
                    }

                    Spacer(minLength: 0)

                    HStack(spacing: 6) {
                        ShioriTagPill(
                            text: loaded.source.name,
                            tone: .forSource(id: loaded.source.key, name: loaded.source.name)
                        )
                        if let firstTag = tags.first {
                            ShioriTagPill(text: firstTag, tone: .slate)
                        }
                        Spacer(minLength: 4)
                        ZStack {
                            Circle()
                                .fill(ShioriTheme.softCrimsonFill(for: colorScheme))
                                .frame(width: 24, height: 24)
                            Image(systemName: "chevron.right")
                                .font(.caption2.weight(.bold))
                                .foregroundStyle(Color.accentColor)
                        }
                    }
                }
                .frame(maxWidth: .infinity, maxHeight: 138, alignment: .topLeading)
            }
            .padding(12)
            .shioriCardTray(cornerRadius: 18)
        }
        .buttonStyle(.plain)
    }
}

private struct MobileCarouselPageDots: View {
    let count: Int
    let activeIndex: Int
    let onSelect: (Int) -> Void

    var body: some View {
        HStack(spacing: 0) {
            ForEach(0..<min(count, 10), id: \.self) { index in
                Button {
                    onSelect(index)
                } label: {
                    Capsule()
                        .fill(index == activeIndex ? Color.accentColor : Color.secondary.opacity(0.28))
                        .frame(width: index == activeIndex ? 16 : 6, height: 6)
                        .padding(.horizontal, 4)
                        .frame(minWidth: 28, minHeight: 44)
                        .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .accessibilityLabel("第 \(index + 1) 项")
                .accessibilityAddTraits(index == activeIndex ? .isSelected : [])
            }
            if count > 10 {
                Text("\(activeIndex + 1)/\(count)")
                    .font(.caption2)
                    .monospacedDigit()
                    .foregroundStyle(.secondary)
                    .padding(.leading, 4)
            }
        }
    }
}
