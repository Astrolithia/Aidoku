import AidokuMacRunner
import SwiftUI

struct MobileSourceContentView: View {
    private enum Mode: Hashable {
        case home
        case listing(String)
        case search
    }

    private typealias HomeLink = AidokuMacRunner.HomeComponent.Value.Link

    private struct HomeShelf: Identifiable {
        let id: Int
        let title: String?
        let subtitle: String?
        let links: [HomeLink]
        let listing: AidokuMacRunner.Listing?
        let bannerAspect: CGFloat?
        let featured: [AidokuMacRunner.Manga]?

        init?(id: Int, component: AidokuMacRunner.HomeComponent) {
            self.id = id
            title = component.title
            subtitle = component.subtitle
            switch component.value {
            case .imageScroller(let images, _, let width, let height):
                links = images
                listing = nil
                featured = nil
                if let width, let height, width > 0, height > 0 {
                    bannerAspect = min(max(CGFloat(width) / CGFloat(height), 1.4), 3.0)
                } else {
                    bannerAspect = 2.0
                }
            case .bigScroller(let entries, _):
                links = []
                listing = nil
                bannerAspect = nil
                featured = entries
            case .scroller(let entries, let destination), .mangaList(_, _, let entries, let destination):
                links = entries
                listing = destination
                bannerAspect = nil
                featured = nil
            case .mangaChapterList(_, let entries, let destination):
                links = entries.map { item in
                    var link = item.manga.intoLink()
                    link.subtitle = item.chapter.communityDisplayTitle
                    return link
                }
                listing = destination
                bannerAspect = nil
                featured = nil
            case .links(let entries):
                links = entries
                listing = nil
                bannerAspect = nil
                featured = nil
            case .filters:
                return nil
            }
            guard !links.isEmpty || featured?.isEmpty == false else { return nil }
        }
    }

    let loaded: LoadedCommunitySource
    var initialSearchSeed: CommunitySourceSearchSeed<AidokuMacRunner.Manga>?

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

    @State private var entries: [AidokuMacRunner.Manga] = []
    @State private var nextPage: Int?
    @State private var isLoadingPage = false
    @State private var pageError: String?
    @State private var loadToken = UUID()
    @State private var showsSettings = false

    private let gridColumns = [
        GridItem(.flexible(), spacing: 12),
        GridItem(.flexible(), spacing: 12)
    ]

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
            _entries = State(initialValue: seed.entries)
            _nextPage = State(initialValue: seed.nextPage)
        } else if loaded.source.features.providesHome {
            _mode = State(initialValue: .home)
        } else {
            _mode = State(initialValue: .search)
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
        .navigationTitle(loaded.source.name)
        .navigationBarTitleDisplayMode(.inline)
        .toolbar(.visible, for: .navigationBar)
        .searchable(text: $query, prompt: "在「\(loaded.source.name)」内搜索")
        .onSubmit(of: .search) {
            MobileKeyboard.dismiss()
            mode = .search
            submittedQuery = CommunitySearchBatch.keyword(query)
            Task { await reloadResults() }
        }
        .toolbar {
            ToolbarItem(placement: .topBarTrailing) {
                Button {
                    showsSettings = true
                } label: {
                    Image(systemName: session.isSignedIn ? "person.crop.circle.badge.checkmark" : "gearshape")
                }
                .accessibilityLabel("图源配置与登录")
            }
        }
        .sheet(isPresented: $showsSettings) {
            MobileSourceSettingsView(source: loaded.source, onSessionChange: {
                Task { await reloadActiveView() }
            }, session: session)
        }
        .task {
            await bootstrapSource()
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
            .padding(.horizontal)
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
                        if home == nil { Task { await loadHome() } }
                    }
                }
                ForEach(listings, id: \.id) { listing in
                    modeChip(title: listing.name, selected: mode == .listing(listing.id)) {
                        activeListing = listing
                        mode = .listing(listing.id)
                        Task { await reloadResults() }
                    }
                }
                modeChip(title: "筛选 / 搜索", selected: mode == .search) {
                    mode = .search
                    if entries.isEmpty && !isLoadingPage {
                        Task { await reloadResults() }
                    }
                }
            }
            .padding(.horizontal)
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
                        Task { await reloadResults() }
                    }
                    .font(.caption.weight(.medium))
                    .padding(.horizontal, 10)
                    .padding(.vertical, 6)
                    .background(Capsule().fill(Color.secondary.opacity(0.14)))
                }
            }
            .padding(.horizontal)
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
                        Task { await reloadResults() }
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
        .font(.caption.weight(active ? .semibold : .regular))
        .padding(.horizontal, 10)
        .padding(.vertical, 6)
        .background(Capsule().fill(active ? Color.accentColor.opacity(0.18) : Color.secondary.opacity(0.12)))
        .foregroundStyle(active ? Color.accentColor : Color.primary)
    }

    private func applySort(_ id: String, index: Int, ascending: Bool, defaultIndex: Int, defaultAscending: Bool) {
        if index == defaultIndex && ascending == defaultAscending {
            filterOverrides[id] = nil
        } else {
            filterOverrides[id] = .sort(SortFilterValue(id: id, index: index, ascending: ascending))
        }
        Task { await reloadResults() }
    }

    @ViewBuilder
    private var contentArea: some View {
        switch mode {
        case .home:
            homeView
        case .listing, .search:
            resultsGridView
        }
    }

    @ViewBuilder
    private var homeView: some View {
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
                    .buttonStyle(.borderedProminent)
            }
        } else if let home {
            let shelves = home.components.enumerated().compactMap { HomeShelf(id: $0.offset, component: $0.element) }
            if shelves.isEmpty {
                ContentUnavailableView("图源没有返回首页内容", systemImage: "books.vertical")
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
            } else {
                ScrollView {
                    LazyVStack(alignment: .leading, spacing: 20) {
                        ForEach(shelves) { shelf in
                            homeShelfView(shelf)
                        }
                    }
                    .padding(.vertical, 10)
                }
                .refreshable { await loadHome() }
            }
        } else {
            ProgressView()
                .frame(maxWidth: .infinity, maxHeight: .infinity)
        }
    }

    private func homeShelfView(_ shelf: HomeShelf) -> some View {
        VStack(alignment: .leading, spacing: 10) {
            if let title = shelf.title, !title.isEmpty {
                HStack {
                    VStack(alignment: .leading, spacing: 2) {
                        Text(title)
                            .font(.headline)
                        if let subtitle = shelf.subtitle, !subtitle.isEmpty {
                            Text(subtitle)
                                .font(.caption)
                                .foregroundStyle(.secondary)
                        }
                    }
                    Spacer()
                    if let listing = shelf.listing {
                        Button("查看全部") {
                            openListing(listing)
                        }
                        .font(.subheadline)
                    }
                }
                .padding(.horizontal)
            }

            if let featured = shelf.featured {
                TabView {
                    ForEach(featured.indices, id: \.self) { index in
                        let manga = featured[index]
                        NavigationLink {
                            MobileMangaDetailView(
                                sourceID: loaded.source.key,
                                sourceName: loaded.source.name,
                                manga: manga,
                                preloadedSource: loaded
                            )
                        } label: {
                            HStack(spacing: 14) {
                                CommunityMangaCover(
                                    cover: manga.cover,
                                    cornerRadius: 10,
                                    placeholderFont: .title2,
                                    workID: .init(sourceID: loaded.source.key, mangaKey: manga.key),
                                    fallbackCover: CommunityWenkuCover.canonical(sourceID: loaded.source.key, mangaKey: manga.key)?.absoluteString
                                )
                                .frame(width: 96, height: 144)

                                VStack(alignment: .leading, spacing: 6) {
                                    Text(CommunityMangaTitle.cleaned(manga.title, sourceID: loaded.source.key))
                                        .font(.headline)
                                        .lineLimit(2)
                                        .multilineTextAlignment(.leading)
                                    if let desc = manga.description, !desc.isEmpty {
                                        Text(desc)
                                            .font(.caption)
                                            .foregroundStyle(.secondary)
                                            .lineLimit(4)
                                            .multilineTextAlignment(.leading)
                                    }
                                    Spacer(minLength: 0)
                                }
                                Spacer(minLength: 0)
                            }
                            .padding(12)
                            .background(RoundedRectangle(cornerRadius: 14).fill(Color.secondary.opacity(0.1)))
                            .padding(.horizontal)
                        }
                        .buttonStyle(.plain)
                    }
                }
                .tabViewStyle(.page(indexDisplayMode: .automatic))
                .frame(height: 186)
            } else {
                ScrollView(.horizontal, showsIndicators: false) {
                    LazyHStack(alignment: .top, spacing: 12) {
                        ForEach(shelf.links.indices, id: \.self) { index in
                            homeLinkTile(shelf.links[index], bannerAspect: shelf.bannerAspect)
                        }
                    }
                    .padding(.horizontal)
                }
            }
        }
    }

    @ViewBuilder
    private func homeLinkTile(_ link: HomeLink, bannerAspect: CGFloat?) -> some View {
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
                homeLinkVisual(link, workKey: manga.key, bannerAspect: bannerAspect)
            }
            .buttonStyle(.plain)
        case .listing(let listing):
            Button {
                openListing(listing)
            } label: {
                homeLinkVisual(link, workKey: nil, bannerAspect: bannerAspect)
            }
            .buttonStyle(.plain)
        default:
            homeLinkVisual(link, workKey: nil, bannerAspect: bannerAspect)
        }
    }

    @ViewBuilder
    private func homeLinkVisual(_ link: HomeLink, workKey: String?, bannerAspect: CGFloat?) -> some View {
        let fallback = workKey.flatMap { CommunityWenkuCover.canonical(sourceID: loaded.source.key, mangaKey: $0)?.absoluteString }
        let workID = workKey.map { CommunityLibraryEntry.ID(sourceID: loaded.source.key, mangaKey: $0) }
        if let bannerAspect {
            let width = 104 * bannerAspect
            CommunityMangaCover(cover: link.imageUrl, cornerRadius: 10, workID: workID, fallbackCover: fallback)
                .frame(width: width, height: 104)
        } else {
            VStack(alignment: .leading, spacing: 5) {
                CommunityMangaCover(cover: link.imageUrl, cornerRadius: 8, placeholderFont: .title3, workID: workID, fallbackCover: fallback)
                    .frame(width: 104, height: 156)
                Text(CommunityMangaTitle.cleaned(link.title, sourceID: loaded.source.key))
                    .font(.caption.weight(.medium))
                    .lineLimit(2, reservesSpace: true)
                    .multilineTextAlignment(.leading)
                if let subtitle = link.subtitle, !subtitle.isEmpty {
                    Text(subtitle)
                        .font(.caption2)
                        .foregroundStyle(.secondary)
                        .lineLimit(1)
                }
            }
            .frame(width: 104, alignment: .leading)
        }
    }

    @ViewBuilder
    private var resultsGridView: some View {
        if isLoadingPage && entries.isEmpty {
            ProgressView("正在加载内容…")
                .frame(maxWidth: .infinity, maxHeight: .infinity)
        } else if let pageError, entries.isEmpty {
            ContentUnavailableView {
                Label("加载失败", systemImage: "exclamationmark.triangle")
            } description: {
                Text(pageError)
            } actions: {
                Button("重试") { Task { await reloadResults() } }
                    .buttonStyle(.borderedProminent)
            }
        } else if entries.isEmpty {
            ContentUnavailableView(
                "没有找到作品",
                systemImage: "magnifyingglass",
                description: Text("尝试更换关键词或调整筛选条件。")
            )
            .frame(maxWidth: .infinity, maxHeight: .infinity)
        } else {
            ScrollView {
                LazyVGrid(columns: gridColumns, spacing: 14) {
                    ForEach(entries.indices, id: \.self) { index in
                        let manga = entries[index]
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
                                        .lineLimit(1)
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
                            if index >= entries.count - 4, let page = nextPage, !isLoadingPage {
                                Task { await fetchPage(page) }
                            }
                        }
                    }
                }
                .padding(.horizontal, 16)
                .padding(.vertical, 8)

                if isLoadingPage {
                    ProgressView()
                        .padding(.bottom, 20)
                } else if let pageError {
                    VStack(spacing: 8) {
                        Text(pageError)
                            .font(.footnote)
                            .foregroundStyle(.secondary)
                        Button("重试加载下一页") {
                            if let page = nextPage { Task { await fetchPage(page) } }
                        }
                    }
                    .padding(.bottom, 20)
                }
            }
            .refreshable { await reloadResults() }
        }
    }

    private func openListing(_ listing: AidokuMacRunner.Listing) {
        activeListing = listings.first { $0.id == listing.id } ?? listing
        mode = .listing(listing.id)
        Task { await reloadResults() }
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

        if initialSearchSeed != nil { return }
        if mode == .home {
            await loadHome()
        } else if let first = listings.first {
            activeListing = first
            mode = .listing(first.id)
            await reloadResults()
        } else {
            await reloadResults()
        }
    }

    private func reloadActiveView() async {
        if mode == .home {
            await loadHome()
        } else {
            await reloadResults()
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

    private func reloadResults() async {
        loadToken = UUID()
        entries = []
        nextPage = nil
        pageError = nil
        await fetchPage(1)
    }

    private func fetchPage(_ page: Int) async {
        let token = loadToken
        isLoadingPage = true
        pageError = nil
        defer {
            if loadToken == token { isLoadingPage = false }
        }
        do {
            let result: AidokuMacRunner.MangaPageResult
            switch mode {
            case .listing:
                guard let listing = activeListing else { return }
                result = try await loaded.source.getMangaList(listing: listing, page: page)
            case .search, .home:
                let activeFilters = searchFilters.compactMap { filterOverrides[$0.id] }
                result = try await loaded.source.getSearchMangaList(query: submittedQuery, page: page, filters: activeFilters)
            }
            guard !Task.isCancelled, loadToken == token else { return }
            let existingKeys = Set(entries.map(\.key))
            let added = CommunitySearchBatch.uniqueResults(result.entries, excluding: existingKeys, key: \.key)
            entries.append(contentsOf: added)
            nextPage = result.hasNextPage && !added.isEmpty ? page + 1 : nil
        } catch {
            guard !MobileCancellation.isCancelled(error), loadToken == token else { return }
            pageError = error.localizedDescription
        }
    }
}
