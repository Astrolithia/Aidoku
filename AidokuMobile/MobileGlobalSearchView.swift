import AidokuMacRunner
import SwiftUI

struct MobileGlobalSearchView: View {
    private typealias SearchSeed = CommunitySourceSearchSeed<AidokuMacRunner.Manga>

    private nonisolated enum SourcePhase: Sendable {
        case pending
        case unsupported
        case failed(String)
        case results(LoadedCommunitySource, SearchSeed)
    }

    private struct SourceGroup: Identifiable {
        let source: InstalledCommunitySource
        var phase: SourcePhase = .pending
        var id: String { source.id }
    }

    @Environment(CommunityGlobalSearchNavigation.self) private var navigation
    @State private var searchText = ""
    @State private var activeRequest: CommunityGlobalSearchRequest?
    @State private var groups: [SourceGroup] = []
    @State private var hasNoSources = false
    @State private var loadError: String?

    var body: some View {
        Group {
            if let loadError {
                ContentUnavailableView(
                    "无法开始搜索",
                    systemImage: "exclamationmark.triangle",
                    description: Text(loadError)
                )
            } else if hasNoSources {
                ContentUnavailableView(
                    "尚未安装图源",
                    systemImage: "puzzlepiece.extension",
                    description: Text("请先前往「浏览」安装图源，再来跨源搜索。")
                )
            } else if activeRequest == nil {
                ContentUnavailableView(
                    "跨图源搜索",
                    systemImage: "magnifyingglass",
                    description: Text("输入漫画、轻小说标题或作者名，并发检索所有已安装图源。")
                )
            } else {
                ScrollView {
                    LazyVStack(alignment: .leading, spacing: 20) {
                        ForEach(groups) { group in
                            resultSection(group)
                        }
                    }
                    .padding(.vertical, 12)
                }
            }
        }
        .navigationTitle("搜索")
        .searchable(text: $searchText, prompt: "搜索漫画、小说或作者")
        .onSubmit(of: .search) {
            if let request = CommunityGlobalSearchRequest(searchText) {
                activeRequest = request
            }
        }
        .onChange(of: navigation.pending, initial: true) { _, pending in
            guard let pending, navigation.take(pending) else { return }
            searchText = pending.query
            activeRequest = pending
        }
        .task(id: activeRequest?.id) {
            guard let request = activeRequest else { return }
            await performSearch(request)
        }
    }

    private func resultSection(_ group: SourceGroup) -> some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack {
                Text(group.source.name)
                    .font(.headline)
                Spacer()
                if case .results(let loaded, let seed) = group.phase, seed.canOpenFullResults {
                    NavigationLink("查看全部") {
                        MobileSourceContentView(loaded: loaded, initialSearchSeed: seed)
                    }
                    .font(.subheadline)
                }
            }
            .padding(.horizontal)

            switch group.phase {
            case .pending:
                HStack(spacing: 8) {
                    ProgressView()
                    Text("正在搜索…")
                        .font(.footnote)
                        .foregroundStyle(.secondary)
                }
                .padding(.horizontal)
            case .unsupported:
                Text("此图源不支持关键词搜索。")
                    .font(.footnote)
                    .foregroundStyle(.secondary)
                    .padding(.horizontal)
            case .failed(let message):
                Text(message)
                    .font(.footnote)
                    .foregroundStyle(.secondary)
                    .padding(.horizontal)
            case .results(let loaded, let seed):
                if seed.entries.isEmpty {
                    Text("无匹配结果")
                        .font(.footnote)
                        .foregroundStyle(.secondary)
                        .padding(.horizontal)
                } else {
                    ScrollView(.horizontal, showsIndicators: false) {
                        LazyHStack(alignment: .top, spacing: 12) {
                            ForEach(seed.entries.prefix(12), id: \.key) { manga in
                                NavigationLink {
                                    MobileMangaDetailView(
                                        sourceID: loaded.source.key,
                                        sourceName: loaded.source.name,
                                        manga: manga,
                                        preloadedSource: loaded
                                    )
                                } label: {
                                    VStack(alignment: .leading, spacing: 5) {
                                        CommunityMangaCover(
                                            cover: manga.cover,
                                            cornerRadius: 8,
                                            placeholderFont: .title3,
                                            workID: .init(sourceID: loaded.source.key, mangaKey: manga.key),
                                            fallbackCover: CommunityWenkuCover.canonical(sourceID: loaded.source.key, mangaKey: manga.key)?.absoluteString
                                        )
                                        .frame(width: 100, height: 150)

                                        Text(CommunityMangaTitle.cleaned(manga.title, sourceID: loaded.source.key))
                                            .font(.caption.weight(.medium))
                                            .lineLimit(2, reservesSpace: true)
                                            .multilineTextAlignment(.leading)
                                    }
                                    .frame(width: 100, alignment: .leading)
                                }
                                .buttonStyle(.plain)
                            }
                        }
                        .padding(.horizontal)
                    }
                }
            }
        }
    }

    private func performSearch(_ request: CommunityGlobalSearchRequest) async {
        loadError = nil
        hasNoSources = false
        let installed: [InstalledCommunitySource]
        do {
            installed = try CommunitySourceLoader.installedSources()
        } catch {
            loadError = error.localizedDescription
            return
        }
        guard !installed.isEmpty else {
            hasNoSources = true
            groups = []
            return
        }
        groups = installed.map { SourceGroup(source: $0) }
        let query = request.query
        await CommunitySearchBatch.run(installed, maximumConcurrent: 3) { source -> SourcePhase in
            do {
                try Task.checkCancellation()
                let loaded = try await CommunitySourceLoader.openInstalled(source.id)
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
                return .failed("该图源未能完成搜索。")
            }
        } receive: { source, phase in
            guard activeRequest?.id == request.id,
                  let index = groups.firstIndex(where: { $0.id == source.id }) else { return }
            groups[index].phase = phase
        }
    }
}
