import AidokuMacRunner
import SwiftUI

struct CommunityGlobalSearchView: View {
    private typealias Request = CommunityGlobalSearchRequest

    private enum Destination {
        case manga(LoadedCommunitySource, AidokuMacRunner.Manga)
        case source(LoadedCommunitySource, SearchSeed)

        var title: String {
            switch self {
            case .manga(_, let manga): manga.title
            case .source(let loaded, _): loaded.source.name
            }
        }
    }

    private enum SearchPhase {
        case idle, preparing, noSources, results
        case failed(String)
    }

    private typealias SearchSeed = CommunitySourceSearchSeed<AidokuMacRunner.Manga>

    private nonisolated enum SourcePhase: Sendable {
        case pending, unsupported
        case failed(String)
        case results(LoadedCommunitySource, SearchSeed)
    }

    private struct SourceGroup: Identifiable {
        let source: InstalledCommunitySource
        var phase: SourcePhase = .pending
        var id: String { source.id }
    }

    private let contentInset: CGFloat = 24

    @Environment(CommunityGlobalSearchNavigation.self) private var navigation
    @State private var searchText = ""
    @State private var isSearchPresented = false
    @State private var request: Request?
    @State private var phase: SearchPhase = .idle
    @State private var groups: [SourceGroup] = []
    @State private var destination: Destination?

    var body: some View {
        ZStack {
            // Keep the overview and its scroll positions mounted behind either destination.
            searchBody
                .frame(maxWidth: .infinity, maxHeight: .infinity)
                .opacity(destination == nil ? 1 : 0)
                .allowsHitTesting(destination == nil)
                .accessibilityHidden(destination != nil)
                .disabled(destination != nil)
            switch destination {
            case .manga(let loaded, let manga):
                CommunityChaptersView(loaded: loaded, manga: manga) { destination = nil }
                    .padding()
            case .source(let loaded, let seed):
                CommunitySourceContentView(loaded: loaded, searchSeed: seed, backTitle: "返回跨图源搜索") { destination = nil }
                    .padding()
            case nil:
                searchToolbar
            }
        }
        .navigationTitle(destination?.title ?? "搜索")
        .onChange(of: navigation.pending, initial: true) { _, pending in
            guard let pending, navigation.take(pending) else { return }
            destination = nil
            isSearchPresented = false
            searchText = pending.query
            start(pending)
        }
        .task(id: request?.id) { [active = request] in
            if let active { await performSearch(active) }
        }
    }

    private var searchToolbar: some View {
        // Publish the native toolbar field only on the overview. The source route owns a separate field.
        Color.clear
            .frame(width: 0, height: 0)
            .searchable(text: $searchText, isPresented: $isSearchPresented, placement: .toolbar, prompt: "搜索漫画或小说标题")
            .onSubmit(of: .search, submit)
    }

    @ViewBuilder
    private var searchBody: some View {
        switch phase {
        case .idle:
            ContentUnavailableView {
                Label("搜索漫画与小说", systemImage: "magnifyingglass")
            } description: {
                Text("在已安装的图源中按标题搜索。")
            } actions: {
                Button("开始搜索") { isSearchPresented = true }
            }
        case .preparing:
            ProgressView("正在读取已安装图源…")
        case .noSources:
            ContentUnavailableView("还没有已安装的图源", systemImage: "puzzlepiece.extension", description: Text("先到「浏览」安装扩展，再回来搜索。"))
        case .failed(let message):
            ContentUnavailableView("无法开始搜索", systemImage: "exclamationmark.triangle", description: Text(message))
        case .results:
            resultsPage
        }
    }

    private var resultsPage: some View {
        ScrollView {
            LazyVStack(alignment: .leading, spacing: 20) {
                if let request {
                    VStack(alignment: .leading, spacing: 4) {
                        Text("「\(request.query)」的搜索结果")
                            .font(.title2.weight(.semibold))
                            .lineLimit(2)
                            .accessibilityAddTraits(.isHeader)
                        Text("\(groups.count.formatted()) 个图源")
                            .font(.subheadline)
                            .foregroundStyle(.secondary)
                    }
                }
                ForEach(groups) { group in
                    VStack(alignment: .leading, spacing: 20) {
                        resultGroup(group)
                        if group.id != groups.last?.id { Divider() }
                    }
                }
            }
            .padding(.horizontal, contentInset)
            .padding(.vertical, 20)
        }
        .scrollEdgeEffectStyle(.soft, for: .top)
        .id(request?.id)
    }

    private func resultGroup(_ group: SourceGroup) -> some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack(alignment: .firstTextBaseline, spacing: 12) {
                Text(group.source.name)
                    .font(.headline)
                    .lineLimit(1)
                    .accessibilityAddTraits(.isHeader)
                Spacer()
                if case .results(let loaded, let seed) = group.phase, seed.canOpenFullResults {
                    Button("展示更多") { open(.source(loaded, seed)) }
                        .buttonStyle(.link)
                        .fixedSize()
                        .accessibilityLabel("\(group.source.name)：展示更多")
                }
            }
            switch group.phase {
            case .pending:
                ProgressView("正在搜索或等待图源…").controlSize(.small)
            case .unsupported:
                Text("此图源不支持标题搜索").foregroundStyle(.secondary)
            case .failed(let message):
                Label(message, systemImage: "exclamationmark.circle").foregroundStyle(.secondary)
            case .results(let loaded, let seed):
                if seed.entries.isEmpty {
                    Text(seed.nextPage == nil ? "未找到结果" : "当前页没有作品")
                        .foregroundStyle(.secondary)
                } else {
                    ScrollView(.horizontal) {
                        LazyHStack(alignment: .top, spacing: 12) {
                            ForEach(seed.entries, id: \.key) { manga in
                                resultTile(manga, loaded: loaded)
                            }
                        }
                    }
                }
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }

    private func resultTile(_ manga: AidokuMacRunner.Manga, loaded: LoadedCommunitySource) -> some View {
        Button {
            open(.manga(loaded, manga))
        } label: {
            VStack(alignment: .leading, spacing: 4) {
                CommunityMangaCover(cover: manga.cover)
                    .frame(width: 104, height: 156)
                    .accessibilityHidden(true)
                Text(manga.title)
                    .font(.caption)
                    .multilineTextAlignment(.leading)
                    .lineLimit(2, reservesSpace: true)
            }
            .frame(width: 104, alignment: .leading)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .help(manga.title)
    }

    private func open(_ route: Destination) {
        isSearchPresented = false
        destination = route
    }

    private func submit() {
        guard let submitted = Request(searchText) else { return }
        if request?.query == submitted.query, groups.contains(where: { if case .pending = $0.phase { true } else { false } }) { return }
        start(submitted)
    }

    private func start(_ submitted: Request) {
        groups = []
        phase = .preparing
        request = submitted
    }

    private func performSearch(_ active: Request) async {
        guard request?.id == active.id, !Task.isCancelled else { return }
        let installed: [InstalledCommunitySource]
        do {
            installed = try CommunitySourceLoader.installedSources()
        } catch {
            phase = .failed("读取已安装图源失败，请稍后重试。")
            return
        }
        guard !installed.isEmpty else {
            phase = .noSources
            return
        }
        groups = installed.map { SourceGroup(source: $0) }
        phase = .results
        let query = active.query
        await CommunitySearchBatch.run(installed, search: { source in
            await Self.searchSource(id: source.id, query: query)
        }) { source, result in
            guard let index = groupIndex(source.id, for: active) else { return }
            groups[index].phase = result
        }
    }

    private func groupIndex(_ sourceID: String, for active: Request) -> Int? {
        guard request?.id == active.id, !Task.isCancelled else { return nil }
        return groups.firstIndex { $0.id == sourceID }
    }

    private static func searchSource(id: String, query: String) async -> SourcePhase {
        do {
            try Task.checkCancellation()
            let loaded = try await CommunitySourceLoader.openInstalled(id)
            try Task.checkCancellation()
            let page = try await loaded.source.getSearchMangaList(query: query, page: 1, filters: [])
            try Task.checkCancellation()
            let seed = SearchSeed(query: query, firstPage: page.entries, hasNextPage: page.hasNextPage, key: \.key)
            return .results(loaded, seed)
        } catch is CancellationError {
            return .failed("此图源的搜索已中断。")
        } catch AidokuMacRunner.SourceError.unimplemented {
            return .unsupported
        } catch AidokuMacRunner.SourceError.networkError {
            return .failed("无法连接图源。")
        } catch {
            // The plugin can put request details in errors; never show them on the results page.
            return .failed("该图源未能完成搜索。")
        }
    }
}
