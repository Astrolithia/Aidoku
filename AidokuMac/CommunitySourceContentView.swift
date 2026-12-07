import AidokuRunner
import SwiftUI

struct CommunitySourceContentView: View {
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

    @State private var tab: Tab = .search
    @State private var listings: [AidokuRunner.Listing] = []
    @State private var query = ""
    @State private var lastSearch: String?
    @State private var request: Request?
    @State private var results: [AidokuRunner.Manga] = []
    @State private var nextPage: Int?
    @State private var isLoadingListings = false
    @State private var isLoadingResults = false
    @State private var listingError: String?
    @State private var resultError: String?
    @State private var selectedManga: AidokuRunner.Manga?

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
        .searchable(text: $query, placement: .toolbar, prompt: "搜索漫画标题")
        .onSubmit(of: .search, submitSearch)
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
            List {
                ForEach(results, id: \.key) { manga in
                    resultRow(manga)
                }
                paginationFooter
            }
            .listStyle(.inset)
        } else if isLoadingResults {
            ProgressView(tab == .search ? "正在搜索…" : "正在加载榜单…")
                .frame(maxWidth: .infinity, maxHeight: .infinity)
        } else if let resultError {
            retryMessage(resultError)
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

    @ViewBuilder
    private var paginationFooter: some View {
        if isLoadingResults {
            ProgressView("正在加载更多…")
                .controlSize(.small)
                .frame(maxWidth: .infinity)
                .padding(.vertical, 6)
        } else if let resultError {
            retryMessage(resultError)
                .frame(maxWidth: .infinity)
                .padding(.vertical, 6)
        } else if nextPage != nil {
            HStack {
                Spacer()
                Button("加载更多", systemImage: "chevron.down", action: loadMore)
                    .buttonStyle(.bordered)
                Spacer()
            }
            .padding(.vertical, 6)
        }
    }

    private func retryMessage(_ error: String) -> some View {
        VStack(spacing: 8) {
            Text(error).foregroundStyle(.red)
            Button("重试", action: retryResults)
                .buttonStyle(.bordered)
        }
        .multilineTextAlignment(.center)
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
        enqueue(kind, page: 1)
    }

    private func enqueue(_ kind: Request.Kind, page: Int) {
        resultError = nil
        isLoadingResults = true
        request = Request(kind: kind, page: page)
    }

    private func loadMore() {
        guard !isLoadingResults, let request, let nextPage else { return }
        enqueue(request.kind, page: nextPage)
    }

    private func retryResults() {
        guard !isLoadingResults, let request else { return }
        enqueue(request.kind, page: request.page)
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
            listingError = "读取榜单失败，仍可搜索：\(error.localizedDescription)"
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
            results.append(contentsOf: page.entries.filter { keys.insert($0.key).inserted })
            nextPage = page.hasNextPage ? active.page + 1 : nil
            isLoadingResults = false
        } catch {
            guard !Task.isCancelled, request == active else { return }
            let prefix = if active.page > 1 {
                "加载下一页失败"
            } else {
                tab == .search ? "搜索失败" : "加载榜单失败"
            }
            resultError = "\(prefix)：\(error.localizedDescription)"
            isLoadingResults = false
        }
    }
}
