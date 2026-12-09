import AidokuRunner
import SwiftUI

struct CommunityGlobalSearchView: View {
    private struct Request: Identifiable {
        let id = UUID()
        let query: String
    }

    private struct Selection {
        let loaded: LoadedCommunitySource
        let manga: AidokuRunner.Manga
    }

    private enum SearchPhase {
        case idle, preparing, noSources, results
        case failed(String)
    }

    private typealias Pagination = CommunitySearchPagination<AidokuRunner.Manga>

    private nonisolated enum SourcePhase: Sendable {
        case pending, unsupported
        case failed(String)
        case results(LoadedCommunitySource, Pagination)
    }

    private struct SourceGroup: Identifiable {
        let source: InstalledCommunitySource
        var phase: SourcePhase = .pending
        var id: String { source.id }
    }

    @State private var searchText = ""
    @State private var request: Request?
    @State private var phase: SearchPhase = .idle
    @State private var groups: [SourceGroup] = []
    @State private var pageTasks: [String: Task<Void, Never>] = [:]
    @State private var selection: Selection?

    var body: some View {
        ZStack {
            // Leave the results and their scroll positions intact while the detail is open.
            searchPage
                .opacity(selection == nil ? 1 : 0)
                .allowsHitTesting(selection == nil)
                .accessibilityHidden(selection != nil)
                .disabled(selection != nil)
            if let selection {
                CommunityChaptersView(loaded: selection.loaded, manga: selection.manga) { self.selection = nil }
            }
        }
        .padding()
        .navigationTitle(selection?.manga.title ?? "搜索")
        .task(id: request?.id) { [active = request] in
            if let active { await performSearch(active) }
        }
        .onDisappear(perform: cancelPageLoads)
    }

    private var searchPage: some View {
        VStack(alignment: .leading, spacing: 12) {
            HStack(spacing: 8) {
                TextField("输入漫画或小说标题", text: $searchText)
                    .textFieldStyle(.roundedBorder)
                    .onSubmit(submit)
                Button("搜索", systemImage: "magnifyingglass", action: submit)
                    .buttonStyle(.glassProminent)
                    .disabled(CommunitySearchBatch.keyword(searchText) == nil)
            }
            searchBody
        }
    }

    @ViewBuilder
    private var searchBody: some View {
        switch phase {
        case .idle:
            ContentUnavailableView("搜索漫画", systemImage: "magnifyingglass", description: Text("输入标题，在已安装的图源中搜索。"))
        case .preparing:
            ProgressView("正在读取已安装图源…")
                .frame(maxWidth: .infinity, maxHeight: .infinity)
        case .noSources:
            ContentUnavailableView("还没有已安装的图源", systemImage: "puzzlepiece.extension", description: Text("先到「浏览」安装扩展，再回来搜索。"))
        case .failed(let message):
            ContentUnavailableView("无法开始搜索", systemImage: "exclamationmark.triangle", description: Text(message))
        case .results:
            ScrollView {
                LazyVStack(alignment: .leading, spacing: 16) {
                    if let request {
                        Text("「\(request.query)」的搜索结果")
                            .font(.headline)
                            .lineLimit(2)
                    }
                    ForEach(groups) { group in
                        resultGroup(group)
                    }
                }
                .padding(.vertical, 4)
            }
            .id(request?.id)
        }
    }

    private func resultGroup(_ group: SourceGroup) -> some View {
        VStack(alignment: .leading, spacing: 7) {
            Text(group.source.name)
                .font(.headline)
                .accessibilityAddTraits(.isHeader)
            switch group.phase {
            case .pending:
                ProgressView("正在搜索或等待图源…").controlSize(.small)
            case .unsupported:
                Text("此图源不支持标题搜索").foregroundStyle(.secondary)
            case .failed(let message):
                Label(message, systemImage: "exclamationmark.circle").foregroundStyle(.secondary)
            case .results(let loaded, let pagination):
                if pagination.entries.isEmpty {
                    Text(pagination.nextPage == nil ? "未找到结果" : "当前页没有作品")
                        .foregroundStyle(.secondary)
                } else {
                    ScrollView(.horizontal) {
                        LazyHStack(alignment: .top, spacing: 12) {
                            ForEach(pagination.entries, id: \.key) { manga in
                                resultTile(manga, loaded: loaded)
                            }
                        }
                        .padding(.bottom, 5)
                    }
                }
                paginationControls(pagination, source: group.source)
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }

    @ViewBuilder
    private func paginationControls(_ pagination: Pagination, source: InstalledCommunitySource) -> some View {
        if pagination.loading != nil {
            ProgressView("正在加载下一页…").controlSize(.small)
        } else if pagination.nextPage != nil || pagination.lastPageHadNoNewResults && !pagination.entries.isEmpty {
            HStack(spacing: 8) {
                if pagination.nextPage != nil {
                    let title = pagination.error == nil ? "加载更多" : "重试加载更多"
                    Button(title) { loadMore(source.id) }
                        .accessibilityLabel("\(source.name)：\(title)")
                }
                if let error = pagination.error {
                    Label(error, systemImage: "exclamationmark.circle").foregroundStyle(.secondary)
                } else if pagination.lastPageHadNoNewResults, !pagination.entries.isEmpty {
                    Text("这一页没有新作品").foregroundStyle(.secondary)
                }
            }
        }
    }

    private func resultTile(_ manga: AidokuRunner.Manga, loaded: LoadedCommunitySource) -> some View {
        Button {
            selection = Selection(loaded: loaded, manga: manga)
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

    private func submit() {
        guard let query = CommunitySearchBatch.keyword(searchText) else { return }
        if request?.query == query, groups.contains(where: { if case .pending = $0.phase { true } else { false } }) { return }
        cancelPageLoads()
        groups = []
        phase = .preparing
        request = Request(query: query)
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

    private func loadMore(_ sourceID: String) {
        guard let active = request, let index = groupIndex(sourceID, for: active),
              case .results(let loaded, var pagination) = groups[index].phase,
              let page = pagination.begin() else { return }
        groups[index].phase = .results(loaded, pagination)
        pageTasks[sourceID] = Task {
            guard !Task.isCancelled else { return }
            // Use the submitted query, not any unsubmitted edits in the search field.
            let result = try? await loaded.source.getSearchMangaList(query: active.query, page: page.page, filters: [])
            guard let current = groupIndex(sourceID, for: active),
                  case .results(let source, var updated) = groups[current].phase, updated.loading == page else { return }
            if let result {
                updated.receive(result.entries, hasNextPage: result.hasNextPage, for: page, key: \.key)
            } else {
                updated.fail("下一页加载失败，已有结果已保留。", for: page)
            }
            groups[current].phase = .results(source, updated)
            pageTasks[sourceID] = nil
        }
    }

    private func groupIndex(_ sourceID: String, for active: Request) -> Int? {
        guard request?.id == active.id, !Task.isCancelled else { return nil }
        return groups.firstIndex { $0.id == sourceID }
    }

    private func cancelPageLoads() {
        for task in pageTasks.values { task.cancel() }
        for index in groups.indices where pageTasks[groups[index].id] != nil {
            if case .results(let loaded, var pagination) = groups[index].phase {
                pagination.cancel()
                groups[index].phase = .results(loaded, pagination)
            }
        }
        pageTasks.removeAll()
    }

    private static func searchSource(id: String, query: String) async -> SourcePhase {
        do {
            try Task.checkCancellation()
            let loaded = try await CommunitySourceLoader.openInstalled(id)
            try Task.checkCancellation()
            let page = try await loaded.source.getSearchMangaList(query: query, page: 1, filters: [])
            try Task.checkCancellation()
            let pagination = Pagination(firstPage: page.entries, hasNextPage: page.hasNextPage, key: \.key)
            return .results(loaded, pagination)
        } catch is CancellationError {
            return .failed("此图源的搜索已中断。")
        } catch AidokuRunner.SourceError.unimplemented {
            return .unsupported
        } catch AidokuRunner.SourceError.networkError {
            return .failed("无法连接图源。")
        } catch {
            // The plugin can put request details in errors; never show them on the results page.
            return .failed("该图源未能完成搜索。")
        }
    }
}
