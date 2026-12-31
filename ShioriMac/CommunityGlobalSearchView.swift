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
        case preparing, results
        case noSources(CommunitySourceLoader.GlobalSearchPlan)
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

        var hasMatches: Bool {
            if case .results(_, let seed) = phase {
                return !seed.entries.isEmpty
            }
            return false
        }
    }

    let activeRequest: CommunityGlobalSearchRequest
    let onClose: () -> Void
    var onTitleChange: ((String?) -> Void)? = nil

    private let contentInset: CGFloat = 28

    @Environment(\.colorScheme) private var colorScheme
    @EnvironmentObject private var library: CommunityLibrary
    @State private var searchRevision = UUID()
    @State private var phase: SearchPhase = .preparing
    @State private var groups: [SourceGroup] = []
    @State private var onlyWithResults = false
    @State private var destination: Destination?

    private var matchingGroupCount: Int {
        groups.filter(\.hasMatches).count
    }

    private var visibleGroups: [SourceGroup] {
        onlyWithResults ? groups.filter(\.hasMatches) : groups
    }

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
            case .source(let loaded, let seed):
                CommunitySourceContentView(loaded: loaded, searchSeed: seed, backTitle: "返回跨图源搜索") { destination = nil }
            case nil:
                EmptyView()
            }
        }
        .onChange(of: destination?.title, initial: true) { _, title in
            onTitleChange?(title ?? "搜索：\(activeRequest.query)")
        }
        .onExitCommand(perform: destination == nil ? onClose : nil)
        .onChange(of: activeRequest.id) { _, _ in
            destination = nil
            onlyWithResults = false
        }
        .onReceive(NotificationCenter.default.publisher(for: CommunitySearchScope.changed)) { _ in invalidateSearch() }
        .onReceive(NotificationCenter.default.publisher(for: CommunitySourcePolicy.changed)) { _ in invalidateSearch() }
        .onReceive(NotificationCenter.default.publisher(for: CommunitySourceLoader.sourcesChanged)) { _ in invalidateSearch() }
        .task(id: [activeRequest.id, searchRevision]) {
            await performSearch(activeRequest, revision: searchRevision)
        }
    }

    @ViewBuilder
    private var searchBody: some View {
        switch phase {
        case .preparing:
            VStack(spacing: 0) {
                headerBar
                    .padding(.horizontal, contentInset)
                    .padding(.top, 14)
                ProgressView("正在读取已安装图源…")
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
            }
            .background(ShioriMacPalette.canvas(for: colorScheme))
        case .noSources(let plan):
            VStack(spacing: 0) {
                headerBar
                    .padding(.horizontal, contentInset)
                    .padding(.top, 14)
                ContentUnavailableView(
                    plan.emptyTitle,
                    systemImage: "puzzlepiece.extension",
                    description: Text(plan.emptyMessage)
                )
                .frame(maxWidth: .infinity, maxHeight: .infinity)
            }
            .background(ShioriMacPalette.canvas(for: colorScheme))
        case .failed(let message):
            VStack(spacing: 0) {
                headerBar
                    .padding(.horizontal, contentInset)
                    .padding(.top, 14)
                ContentUnavailableView("无法开始搜索", systemImage: "exclamationmark.triangle", description: Text(message))
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
            }
            .background(ShioriMacPalette.canvas(for: colorScheme))
        case .results:
            resultsPage
        }
    }

    private var headerBar: some View {
        ViewThatFits(in: .horizontal) {
            HStack(spacing: 12) {
                searchSummary.fixedSize()
                Spacer(minLength: 8)
                if !groups.isEmpty { resultFilters }
            }
            VStack(alignment: .leading, spacing: 10) {
                searchSummary
                if !groups.isEmpty { resultFilters }
            }
            .frame(maxWidth: .infinity, alignment: .leading)
        }
        .padding(.horizontal, 14)
        .padding(.vertical, 8)
        .shioriMacGlassPanel(cornerRadius: 16)
    }

    private var searchSummary: some View {
        HStack(spacing: 12) {
            Button(action: onClose) {
                Label("返回图源", systemImage: "chevron.left")
                    .shioriMacGlassPill(.regular)
            }
            .buttonStyle(.plain)
            .fixedSize()
            .help("返回已安装图源（Esc）")

            Text("「\(activeRequest.query)」的跨图源搜索结果")
                .font(.headline)
                .lineLimit(2)
                .fixedSize(horizontal: false, vertical: true)
                .help(activeRequest.query)
                .accessibilityAddTraits(.isHeader)
            if !groups.isEmpty {
                ShioriMacGlassTag(text: "\(groups.count.formatted()) 个图源", tone: .rose)
                    .fixedSize()
            }
        }
    }

    private var resultFilters: some View {
        GlassEffectContainer(spacing: 8) {
            HStack(spacing: 8) {
                Button {
                    onlyWithResults = false
                } label: {
                    Text("全部图源")
                        .shioriMacGlassPill(onlyWithResults ? .regular : .prominent)
                }
                .buttonStyle(.plain)

                Button {
                    onlyWithResults = true
                } label: {
                    Text("仅看有结果 (\(matchingGroupCount.formatted()))")
                        .shioriMacGlassPill(onlyWithResults ? .prominent : .regular)
                }
                .buttonStyle(.plain)
            }
        }
        .fixedSize()
    }

    private var resultsPage: some View {
        ScrollView {
            LazyVStack(alignment: .leading, spacing: 20) {
                headerBar

                if visibleGroups.isEmpty {
                    ContentUnavailableView {
                        Label("暂无匹配结果", systemImage: "magnifyingglass")
                    } description: {
                        Text(onlyWithResults ? "当前还没有图源返回匹配作品，可切回「全部图源」查看各图源状态。" : "未找到匹配的作品。")
                    } actions: {
                        if onlyWithResults {
                            Button {
                                onlyWithResults = false
                            } label: {
                                Text("查看全部图源")
                                    .shioriMacGlassPill(.regular)
                            }
                            .buttonStyle(.plain)
                        }
                    }
                    .frame(maxWidth: .infinity)
                    .padding(.top, 48)
                } else {
                    ForEach(visibleGroups) { group in
                        VStack(alignment: .leading, spacing: 20) {
                            resultGroup(group)
                            if group.id != visibleGroups.last?.id { Divider() }
                        }
                    }
                }
            }
            .padding(.horizontal, contentInset)
            .padding(.vertical, 16)
        }
        .background(ShioriMacPalette.canvas(for: colorScheme))
        .scrollEdgeEffectStyle(.soft, for: .top)
        .id(activeRequest.id)
    }

    private func resultGroup(_ group: SourceGroup) -> some View {
        let tone = ShioriMacPalette.SourceTone.forSource(id: group.source.id, name: group.source.name)
        return VStack(alignment: .leading, spacing: 12) {
            HStack(alignment: .center, spacing: 10) {
                Text(group.source.name)
                    .font(.title3.weight(.bold))
                    .lineLimit(1)
                    .accessibilityAddTraits(.isHeader)
                if case .results(_, let seed) = group.phase {
                    ShioriMacGlassTag(text: "\(seed.entries.count.formatted()) 项", tone: tone)
                        .monospacedDigit()
                }
                Spacer()
                if case .results(let loaded, let seed) = group.phase, seed.canOpenFullResults {
                    Button {
                        destination = .source(loaded, seed)
                    } label: {
                        HStack(spacing: 5) {
                            Text("展示更多")
                            Image(systemName: "chevron.right")
                                .font(.system(size: 11, weight: .bold))
                        }
                        .shioriMacGlassPill(.regular)
                    }
                    .buttonStyle(.plain)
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
                    ScrollView(.horizontal, showsIndicators: false) {
                        LazyHStack(alignment: .top, spacing: 20) {
                            ForEach(seed.entries, id: \.key) { manga in
                                resultTile(manga, loaded: loaded)
                            }
                        }
                        .padding(.vertical, 6)
                    }
                }
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }

    private func resultTile(_ manga: AidokuMacRunner.Manga, loaded: LoadedCommunitySource) -> some View {
        let workID = CommunityLibraryEntry.ID(sourceID: loaded.source.key, mangaKey: manga.key)
        return GlobalSearchPosterTile(
            manga: manga,
            workID: workID,
            sourceName: loaded.source.name,
            inLibrary: library.contains(workID)
        ) {
            destination = .manga(loaded, manga)
        }
    }

    private func invalidateSearch() {
        groups = []
        phase = .preparing
        searchRevision = UUID()
    }

    private func performSearch(_ active: Request, revision: UUID) async {
        guard !Task.isCancelled else { return }
        groups = []
        phase = .preparing
        let plan: CommunitySourceLoader.GlobalSearchPlan
        do {
            plan = try CommunitySourceLoader.GlobalSearchPlan()
        } catch {
            phase = .failed("读取已安装图源失败，请稍后重试。")
            return
        }
        let installed = plan.sources
        guard !installed.isEmpty else {
            phase = .noSources(plan)
            return
        }
        groups = installed.map { SourceGroup(source: $0) }
        phase = .results
        let query = active.query
        await CommunitySearchBatch.run(installed, search: { source in
            await Self.searchSource(id: source.id, query: query)
        }) { source, result in
            guard activeRequest.id == active.id, revision == searchRevision, !Task.isCancelled else { return }
            guard let index = groups.firstIndex(where: { $0.id == source.id }) else { return }
            groups[index].phase = result
        }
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

private struct GlobalSearchPosterTile: View {
    let manga: AidokuMacRunner.Manga
    let workID: CommunityLibraryEntry.ID
    let sourceName: String
    let inLibrary: Bool
    let action: () -> Void

    @State private var isHovered = false

    var body: some View {
        let tone = ShioriMacPalette.SourceTone.forSource(id: workID.sourceID, name: sourceName)
        Button(action: action) {
            ShioriMacHardcoverTile(
                title: manga.title,
                tagText: sourceName,
                tagTone: tone,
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
            .frame(width: 176)
        }
        .buttonStyle(.plain)
        .onHover { isHovered = $0 }
        .accessibilityLabel(inLibrary ? "\(manga.title)，已在书库" : manga.title)
        .help(manga.title)
    }
}
