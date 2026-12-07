import AidokuRunner
import SwiftUI

struct CommunitySourceContentView: View {
    private enum ResultLayout: String {
        case coverCards
        case compactList
    }

    private enum Tab: Hashable {
        case search
        case listing(AidokuRunner.Listing)
    }

    private struct Request: Equatable {
        enum Kind: Equatable {
            case search(String)
            case listing(AidokuRunner.Listing)
        }

        let kind: Kind
        let page: Int
        let id = UUID()
    }

    let loaded: LoadedCommunitySource

    @AppStorage("browse.community.resultLayout") private var resultLayout = ResultLayout.coverCards
    @State private var tab: Tab = .search
    @State private var listings: [AidokuRunner.Listing] = []
    @State private var query = ""
    @State private var isSearchPresented = false
    @State private var showsSettings = false
    @State private var lastSearch: String?
    @State private var request: Request?
    @State private var results: [AidokuRunner.Manga] = []
    @State private var nextPage: Int?
    @State private var consecutiveEmptyPages = 0
    @State private var isLoadingListings = false
    @State private var isLoadingResults = false
    @State private var listingError: String?
    @State private var resultError: String?
    @State private var selectedManga: AidokuRunner.Manga?

    // Some sources advertise a next page even when they are repeating results.
    private static let emptyPageLimit = 3

    private let coverColumns = [
        GridItem(.adaptive(minimum: 120, maximum: 184), spacing: 10, alignment: .top)
    ]

    var body: some View {
        VStack(spacing: 0) {
            if let selectedManga {
                CommunityChaptersView(loaded: loaded, manga: selectedManga) {
                    self.selectedManga = nil
                }
            } else {
                sourceResults
            }
        }
        .task(id: loaded.source.key) {
            await loadListings()
        }
        .task(id: request) {
            if let request { await loadResults(request) }
        }
    }

    private var sourceResults: some View {
        VStack(alignment: .leading, spacing: 8) {
            if !listings.isEmpty {
                if listings.count <= 3 {
                    listingPicker.pickerStyle(.segmented)
                } else {
                    listingPicker.pickerStyle(.menu)
                }
            }
            if let listingError {
                Text(listingError).foregroundStyle(.secondary)
            }

            resultsContent
        }
        .searchable(
            text: $query,
            isPresented: $isSearchPresented,
            placement: .toolbar,
            prompt: "搜索标题"
        )
        .onSubmit(of: .search, submitSearch)
        .toolbar {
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
            ToolbarItem(placement: .primaryAction) {
                Button {
                    showsSettings = true
                } label: {
                    Label("图源配置", systemImage: "gearshape").labelStyle(.iconOnly)
                }
                .help("图源配置")
            }
        }
        .sheet(isPresented: $showsSettings) {
            CommunitySourceSettingsView(source: loaded.source, onSignIn: retryAfterSignIn, session: loaded.session)
        }
    }

    private func retryAfterSignIn() {
        // Keep the current tab and already loaded pages. If it failed, try that
        // same request once more with the newly authenticated session.
        if resultError != nil { retryResults() }
    }

    private var listingPicker: some View {
        Picker("图源浏览", selection: Binding(get: { tab }, set: select)) {
            ForEach(listings, id: \.id) { listing in
                Text(listingTitle(listing)).tag(Tab.listing(listing))
            }
            Text("搜索").tag(Tab.search)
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
            ProgressView(tab == .search ? "正在搜索…" : "正在加载榜单…")
                .frame(maxWidth: .infinity, maxHeight: .infinity)
        } else if let resultError {
            retryMessage(resultError, offersSearch: tab != .search)
                .frame(maxWidth: .infinity, maxHeight: .infinity)
        } else {
            let message = if isLoadingListings {
                "正在读取图源榜单…"
            } else if request == nil {
                "输入漫画标题开始搜索。"
            } else if tab == .search {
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
        ScrollView {
            VStack(spacing: 12) {
                LazyVGrid(columns: coverColumns, alignment: .leading, spacing: 12) {
                    ForEach(results, id: \.key) { manga in
                        resultCard(manga)
                    }
                }
                paginationFooter
            }
            .padding(.vertical, 4)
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
        } else if let request, let nextPage {
            Color.clear
                .frame(height: 32)
                .onScrollVisibilityChange(threshold: 0.25) { isVisible in
                    if isVisible { loadMore(after: request, page: nextPage) }
                }
                .id(request.id)
                .accessibilityHidden(true)
        }
    }

    private func retryMessage(_ error: String, offersSearch: Bool = false) -> some View {
        VStack(spacing: 8) {
            Text(error).foregroundStyle(.red)
            HStack {
                Button("重试", action: retryResults)
                if offersSearch {
                    Button("改用标题搜索") {
                        select(.search)
                        isSearchPresented = true
                    }
                }
            }
            .buttonStyle(.bordered)
        }
        .multilineTextAlignment(.center)
    }

    private func sourceErrorDescription(_ error: Error) -> String {
        switch error as? AidokuRunner.SourceError {
        case .networkError:
            return "无法连接到图源网站。网站可能暂时不可用、拒绝访问，或要求登录。"
        case .message(let message):
            return message
        default:
            return error.localizedDescription
        }
    }

    private func resultCard(_ manga: AidokuRunner.Manga) -> some View {
        let shape = RoundedRectangle(cornerRadius: 8)
        return Button {
            selectedManga = manga
        } label: {
            CommunityMangaCover(cover: manga.cover)
                .accessibilityHidden(true)
                .overlay(alignment: .bottomLeading) {
                    Text(manga.title)
                        .font(.caption.weight(.semibold))
                        .foregroundStyle(Color.white)
                        .multilineTextAlignment(.leading)
                        .lineLimit(2)
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .padding(.horizontal, 8)
                        .padding(.top, 18)
                        .padding(.bottom, 8)
                        .background {
                            LinearGradient(
                                stops: [
                                    .init(color: .clear, location: 0),
                                    .init(color: .black.opacity(0.82), location: 0.38),
                                    .init(color: .black.opacity(0.96), location: 1)
                                ],
                                startPoint: .top,
                                endPoint: .bottom
                            )
                        }
                }
                .clipShape(shape)
                .contentShape(shape)
        }
        .buttonStyle(.plain)
        .accessibilityLabel(manga.title)
        .help(manga.title)
    }

    private func resultRow(_ manga: AidokuRunner.Manga) -> some View {
        Button {
            selectedManga = manga
        } label: {
            HStack(spacing: 12) {
                CommunityMangaCover(cover: manga.cover)
                    .frame(width: 48, height: 72)
                    .accessibilityHidden(true)

                Text(manga.title)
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

    private func listingTitle(_ listing: AidokuRunner.Listing) -> String {
        switch listing.name {
        case "Updates": "更新"
        case "Ranking": "排行"
        default: listing.name
        }
    }

    private func select(_ newTab: Tab) {
        tab = newTab
        switch newTab {
        case .listing(let listing):
            start(.listing(listing))
        case .search:
            if let lastSearch {
                start(.search(lastSearch))
            } else {
                request = nil
                results = []
                nextPage = nil
                consecutiveEmptyPages = 0
                resultError = nil
                isLoadingResults = false
            }
        }
    }

    private func submitSearch() {
        let title = query.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !title.isEmpty else { return }
        lastSearch = title
        select(.search)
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
        guard selectedManga == nil, !isLoadingResults, resultError == nil,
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
        isLoadingListings = true
        defer { isLoadingListings = false }

        do {
            let available = try await source.getListings()
            guard !Task.isCancelled else { return }

            var ids: Set<String> = []
            listings = available.filter { ids.insert($0.id).inserted }
            if let first = listings.first, request == nil {
                select(.listing(first))
            }
        } catch {
            guard !Task.isCancelled else { return }
            listingError = "读取榜单失败，仍可搜索：\(sourceErrorDescription(error))"
        }
    }

    private func loadResults(_ active: Request) async {
        do {
            let page: AidokuRunner.MangaPageResult
            switch active.kind {
            case .search(let title):
                page = try await loaded.source.getSearchMangaList(query: title, page: active.page, filters: [])
            case .listing(let listing):
                page = try await loaded.source.getMangaList(listing: listing, page: active.page)
            }

            guard !Task.isCancelled, request == active else { return }
            var keys = Set(results.map(\.key))
            let newEntries = page.entries.filter { keys.insert($0.key).inserted }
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
                tab == .search ? "搜索失败" : "加载榜单失败"
            }
            resultError = "\(prefix)：\(sourceErrorDescription(error))"
            isLoadingResults = false
        }
    }
}
