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

        var hitCount: Int? {
            switch phase {
            case .pending: nil
            case .unsupported, .failed: 0
            case .results(_, let seed): seed.entries.count
            }
        }
    }

    private struct UnifiedHit: Identifiable {
        let id: String
        let sourceID: String
        let sourceName: String
        let loaded: LoadedCommunitySource
        let manga: AidokuMacRunner.Manga
    }

    @Binding var keyboardTrigger: Int

    @Environment(\.colorScheme) private var colorScheme
    @Environment(CommunityGlobalSearchNavigation.self) private var navigation
    @EnvironmentObject private var library: CommunityLibrary

    @State private var searchText = ""
    @FocusState private var isSearchFocused: Bool
    @State private var lastHandledKeyboardTrigger = 0
    @State private var selectedSourceFilterID: String?
    @State private var activeRequest: CommunityGlobalSearchRequest?
    @State private var groups: [SourceGroup] = []
    @State private var installedSourcesCount = 0
    @State private var hasNoSources = false
    @State private var loadError: String?

    private let gridColumns = [
        GridItem(.flexible(), spacing: 12),
        GridItem(.flexible(), spacing: 12)
    ]

    init(keyboardTrigger: Binding<Int> = .constant(0)) {
        _keyboardTrigger = keyboardTrigger
    }

    var body: some View {
        Group {
            if ShioriTheme.isPad {
                VStack(spacing: 0) {
                    if activeRequest != nil && !groups.isEmpty { sourceFilterPillStrip.padding(.vertical, 8) }
                    contentBody.frame(maxWidth: .infinity, maxHeight: .infinity)
                }
                .navigationTitle("搜索")
                .navigationBarTitleDisplayMode(.large)
                .searchable(text: $searchText, prompt: "搜索漫画、小说或作者")
                .searchFocused($isSearchFocused)
                .onSubmit(of: .search) { submitCurrentQuery() }
                .toolbar { ToolbarItem(placement: .topBarTrailing) { statusPill } }
            } else {
                ZStack {
                    ShioriTheme.canvas.ignoresSafeArea()

                    VStack(spacing: 0) {
                        headerBar

                        if activeRequest != nil && !groups.isEmpty {
                            sourceFilterPillStrip
                                .padding(.vertical, 8)
                        }

                        contentBody
                            .frame(maxWidth: .infinity, maxHeight: .infinity)
                            .contentShape(Rectangle())
                            .onTapGesture(count: 2) {
                                isSearchFocused = true
                            }
                            .overlay {
                                // Single-tap anywhere on screen dismisses the keyboard when active
                                if isSearchFocused {
                                    Color.black.opacity(0.001)
                                        .contentShape(Rectangle())
                                        .onTapGesture {
                                            dismissKeyboard()
                                        }
                                }
                            }
                    }
                }
                .toolbar(.hidden, for: .navigationBar)
                .safeAreaInset(edge: .bottom) {
                    ShioriFloatingSearchCapsule(
                        text: $searchText,
                        placeholder: "搜索漫画、小说或作者",
                        isFocused: $isSearchFocused,
                        onDoubleTap: {
                            isSearchFocused = true
                        },
                        onSubmit: {
                            submitCurrentQuery()
                        }
                    )
                    .padding(.horizontal, 16)
                    .padding(.top, 6)
                    .padding(.bottom, 8)
                }
            }
        }
        .onAppear {
            refreshInstalledCount()
        }
        .onReceive(NotificationCenter.default.publisher(for: CommunitySourceLoader.sourcesChanged)) { _ in
            refreshInstalledCount()
        }
        .onReceive(NotificationCenter.default.publisher(for: CommunitySourcePolicy.changed)) { _ in
            refreshInstalledCount()
        }
        .onChange(of: keyboardTrigger, initial: true) { _, trigger in
            guard trigger > lastHandledKeyboardTrigger else { return }
            lastHandledKeyboardTrigger = trigger
            // Double-tapping the Search tab button summons the keyboard immediately,
            // even when transitioning from another tab on first mount.
            Task { @MainActor in
                try? await Task.sleep(for: .milliseconds(65))
                isSearchFocused = true
            }
        }
        .onChange(of: navigation.pending, initial: true) { _, pending in
            guard let pending, navigation.take(pending) else { return }
            searchText = pending.query
            selectedSourceFilterID = nil
            dismissKeyboard()
            activeRequest = pending
        }
        .task(id: activeRequest?.id) {
            guard let request = activeRequest else { return }
            await performSearch(request)
        }
    }

    private var headerBar: some View {
        ShioriPageHeader(title: "搜索") {
            statusPill
        }
        .contentShape(Rectangle())
        .onTapGesture {
            if isSearchFocused {
                dismissKeyboard()
            }
        }
        .onTapGesture(count: 2) {
            isSearchFocused = true
        }
    }

    private var statusPill: some View {
        let pendingCount = groups.filter {
            if case .pending = $0.phase { return true }
            return false
        }.count

        return HStack(spacing: 6) {
            if activeRequest != nil && pendingCount > 0 {
                ProgressView()
                    .controlSize(.mini)
                Text("检索中 \(groups.count - pendingCount)/\(groups.count)")
            } else if activeRequest != nil && !groups.isEmpty {
                Text("已检索 \(groups.count) 个图源")
            } else {
                Text(installedSourcesCount > 0 ? "跨 \(installedSourcesCount) 个图源" : "跨图源检索")
            }
        }
        .font(.caption.weight(.semibold))
        .monospacedDigit()
        .foregroundStyle(.secondary)
        .padding(.horizontal, 12)
        .frame(height: 34)
        .shioriCardTray(cornerRadius: 17)
    }

    private var sourceFilterPillStrip: some View {
        let totalHits = groups.reduce(0) { $0 + ($1.hitCount ?? 0) }

        return ScrollView(.horizontal, showsIndicators: false) {
            HStack(spacing: 8) {
                ShioriSmartPill(
                    title: "全部结果 \(totalHits)",
                    isSelected: selectedSourceFilterID == nil
                ) {
                    withAnimation(.snappy(duration: 0.2)) {
                        selectedSourceFilterID = nil
                    }
                }

                ForEach(groups) { group in
                    let countLabel = group.hitCount.map(String.init) ?? "…"
                    let tone: ShioriPastelTone = (group.hitCount == 0)
                        ? .slate
                        : .forSource(id: group.source.id, name: group.source.name)

                    ShioriSmartPill(
                        title: "\(group.source.name) \(countLabel)",
                        isSelected: selectedSourceFilterID == group.id,
                        style: .pastel(tone)
                    ) {
                        withAnimation(.snappy(duration: 0.2)) {
                            selectedSourceFilterID = (selectedSourceFilterID == group.id) ? nil : group.id
                        }
                    }
                }
            }
            .padding(.horizontal, 16)
        }
    }

    @ViewBuilder
    private var contentBody: some View {
        if let loadError {
            ContentUnavailableView(
                "无法开始搜索",
                systemImage: "exclamationmark.triangle",
                description: Text(loadError)
            )
        } else if hasNoSources {
            ContentUnavailableView(
                "暂无已启用的图源",
                systemImage: "puzzlepiece.extension",
                description: Text("请先前往「浏览」安装或启用图源，再来跨源搜索。")
            )
        } else if activeRequest == nil {
            idlePromptView
        } else {
            resultsGridBody
        }
    }

    private var idlePromptView: some View {
        VStack(spacing: 12) {
            Spacer()
            ZStack {
                Circle()
                    .fill(ShioriTheme.softCrimsonFill(for: colorScheme))
                    .frame(width: 60, height: 60)
                Image(systemName: "magnifyingglass")
                    .font(.system(size: 25, weight: .semibold))
                    .foregroundStyle(Color.accentColor)
            }
            Text("跨图源并发搜索")
                .font(.headline)
            Text("双击底部搜索键或搜索栏可直接唤起键盘\n轻点屏幕空白处或按回车收起键盘")
                .font(.caption)
                .foregroundStyle(.secondary)
                .multilineTextAlignment(.center)
                .lineSpacing(3)
            Spacer()
        }
        .padding(.horizontal, 28)
    }

    private var resultsGridBody: some View {
        let hits = displayedHits()
        let isAnyPending = groups.contains {
            if case .pending = $0.phase { return true }
            return false
        }
        let selectedGroup = selectedSourceFilterID.flatMap { id in groups.first { $0.id == id } }

        return ScrollView {
            VStack(alignment: .leading, spacing: 14) {
                if let selectedGroup {
                    selectedSourceBanner(selectedGroup)
                }

                if hits.isEmpty {
                    if isAnyPending {
                        HStack(spacing: 10) {
                            ProgressView()
                            Text("正在并发检索已启用图源…")
                                .font(.subheadline)
                                .foregroundStyle(.secondary)
                            Spacer()
                        }
                        .padding(18)
                        .shioriCardTray(cornerRadius: 18)
                    } else {
                        ContentUnavailableView(
                            "未找到匹配作品",
                            systemImage: "magnifyingglass",
                            description: Text("尝试更换关键词，或切换顶部图源胶囊查看其他图源状态。")
                        )
                        .padding(.top, 36)
                    }
                } else {
                    LazyVGrid(columns: ShioriTheme.isPad ? ShioriTheme.padBookColumns : gridColumns, spacing: 14) {
                        ForEach(hits) { hit in
                            searchHitCardTray(hit)
                        }
                    }

                    if selectedGroup == nil {
                        moreResultsLinksTray
                    }
                }
            }
            .padding(.horizontal, 16)
            .padding(.top, 4)
            .padding(.bottom, 20)
        }
    }

    @ViewBuilder
    private func selectedSourceBanner(_ group: SourceGroup) -> some View {
        switch group.phase {
        case .pending:
            HStack(spacing: 8) {
                ProgressView().controlSize(.small)
                Text("正在搜索「\(group.source.name)」…")
                    .font(.caption)
                    .foregroundStyle(.secondary)
                Spacer()
            }
            .padding(12)
            .shioriCardTray(cornerRadius: 14)
        case .unsupported:
            Text("「\(group.source.name)」不支持关键词搜索。")
                .font(.caption)
                .foregroundStyle(.secondary)
                .frame(maxWidth: .infinity, alignment: .leading)
                .padding(12)
                .shioriCardTray(cornerRadius: 14)
        case .failed(let message):
            Text("「\(group.source.name)」：\(message)")
                .font(.caption)
                .foregroundStyle(.secondary)
                .frame(maxWidth: .infinity, alignment: .leading)
                .padding(12)
                .shioriCardTray(cornerRadius: 14)
        case .results(let loaded, let seed) where seed.canOpenFullResults:
            NavigationLink {
                MobileSourceContentView(loaded: loaded, initialSearchSeed: seed)
            } label: {
                HStack {
                    Text("在「\(group.source.name)」内浏览完整分页结果")
                        .font(.footnote.weight(.semibold))
                        .foregroundStyle(Color.accentColor)
                    Spacer()
                    Image(systemName: "chevron.right")
                        .font(.caption.weight(.bold))
                        .foregroundStyle(Color.accentColor)
                }
                .padding(.horizontal, 14)
                .padding(.vertical, 11)
                .shioriCardTray(cornerRadius: 14)
            }
            .buttonStyle(.plain)
        case .results:
            EmptyView()
        }
    }

    @ViewBuilder
    private var moreResultsLinksTray: some View {
        let expandable = groups.compactMap { group -> (InstalledCommunitySource, LoadedCommunitySource, SearchSeed)? in
            guard case .results(let loaded, let seed) = group.phase, seed.canOpenFullResults else { return nil }
            return (group.source, loaded, seed)
        }
        if !expandable.isEmpty {
            VStack(spacing: 0) {
                ForEach(Array(expandable.enumerated()), id: \.element.0.id) { index, item in
                    NavigationLink {
                        MobileSourceContentView(loaded: item.1, initialSearchSeed: item.2)
                    } label: {
                        HStack {
                            ShioriTagPill(
                                text: item.0.name,
                                tone: .forSource(id: item.0.id, name: item.0.name)
                            )
                            Text("查看更深分页结果")
                                .font(.caption.weight(.medium))
                                .foregroundStyle(.secondary)
                            Spacer()
                            Image(systemName: "chevron.right")
                                .font(.caption2.weight(.bold))
                                .foregroundStyle(.tertiary)
                        }
                        .padding(.horizontal, 14)
                        .padding(.vertical, 11)
                        .contentShape(Rectangle())
                    }
                    .buttonStyle(.plain)

                    if index < expandable.count - 1 {
                        Divider().padding(.leading, 14)
                    }
                }
            }
            .shioriCardTray(cornerRadius: 16)
        }
    }

    private func searchHitCardTray(_ hit: UnifiedHit) -> some View {
        let workID = CommunityLibraryEntry.ID(sourceID: hit.sourceID, mangaKey: hit.manga.key)
        let isSaved = library.contains(workID)
        let cleanedTitle = CommunityMangaTitle.cleaned(hit.manga.title, sourceID: hit.sourceID)

        return NavigationLink {
            MobileMangaDetailView(
                sourceID: hit.sourceID,
                sourceName: hit.sourceName,
                manga: hit.manga,
                preloadedSource: hit.loaded
            )
        } label: {
            VStack(alignment: .leading, spacing: 8) {
                ZStack(alignment: .topTrailing) {
                    CommunityMangaCover(
                        cover: hit.manga.cover,
                        cornerRadius: 12,
                        placeholderFont: .title2,
                        workID: workID,
                        fallbackCover: CommunityWenkuCover.canonical(
                            sourceID: hit.sourceID,
                            mangaKey: hit.manga.key
                        )?.absoluteString
                    )

                    if isSaved {
                        ShioriCornerBadge(text: "已在书库", style: .crimson)
                            .padding(7)
                    }
                }

                VStack(alignment: .leading, spacing: 7) {
                    Text(cleanedTitle)
                        .font(.subheadline.weight(.semibold))
                        .foregroundStyle(.primary)
                        .lineLimit(1)
                        .frame(maxWidth: .infinity, alignment: .leading)

                    HStack(spacing: 6) {
                        ShioriTagPill(
                            text: hit.sourceName,
                            tone: .forSource(id: hit.sourceID, name: hit.sourceName)
                        )
                        Spacer(minLength: 4)
                        Text(mediaKindHint(sourceID: hit.sourceID, sourceName: hit.sourceName))
                            .font(.caption2)
                            .foregroundStyle(.secondary)
                            .lineLimit(1)
                    }
                }
                .padding(.horizontal, 3)
                .padding(.bottom, 2)
            }
            .padding(8)
            .shioriCardTray(cornerRadius: 18)
        }
        .buttonStyle(.plain)
    }

    private func displayedHits() -> [UnifiedHit] {
        let targetGroups: [SourceGroup]
        if let selectedSourceFilterID {
            targetGroups = groups.filter { $0.id == selectedSourceFilterID }
        } else {
            targetGroups = groups
        }

        let perSourceLists: [[UnifiedHit]] = targetGroups.compactMap { group in
            guard case .results(let loaded, let seed) = group.phase, !seed.entries.isEmpty else { return nil }
            return seed.entries.prefix(16).map { manga in
                UnifiedHit(
                    id: "\(loaded.source.key)::\(manga.key)",
                    sourceID: loaded.source.key,
                    sourceName: loaded.source.name,
                    loaded: loaded,
                    manga: manga
                )
            }
        }

        // Round-robin interleave across sources when viewing "全部结果" so top hits
        // from both manga and light novel sources appear side-by-side immediately.
        guard perSourceLists.count > 1 else {
            return perSourceLists.first ?? []
        }
        var interleaved: [UnifiedHit] = []
        let maxCount = perSourceLists.map(\.count).max() ?? 0
        for row in 0..<maxCount {
            for list in perSourceLists where row < list.count {
                interleaved.append(list[row])
            }
        }
        return interleaved
    }

    private func mediaKindHint(sourceID: String, sourceName: String) -> String {
        let token = (sourceID + " " + sourceName).lowercased()
        if token.contains("wenku") || token.contains("novel") || token.contains("轻小说") || token.contains("小说") {
            return "轻小说"
        }
        if token.contains("webtoon") || token.contains("manwa") || token.contains("漫蛙") || token.contains("条漫") {
            return "条漫"
        }
        return "漫画"
    }

    private func submitCurrentQuery() {
        dismissKeyboard()
        if let request = CommunityGlobalSearchRequest(searchText) {
            selectedSourceFilterID = nil
            activeRequest = request
        }
    }

    private func dismissKeyboard() {
        isSearchFocused = false
        MobileKeyboard.dismiss()
    }

    private func refreshInstalledCount() {
        if let installed = try? CommunitySourceLoader.enabledSources() {
            installedSourcesCount = installed.count
            hasNoSources = installed.isEmpty
        }
    }

    private func performSearch(_ request: CommunityGlobalSearchRequest) async {
        loadError = nil
        hasNoSources = false
        let installed: [InstalledCommunitySource]
        do {
            installed = try CommunitySourceLoader.enabledSources()
        } catch {
            loadError = error.localizedDescription
            return
        }
        installedSourcesCount = installed.count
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
            } catch {
                if MobileCancellation.isCancelled(error) {
                    return .failed("此图源的搜索已中断。")
                }
                if case AidokuMacRunner.SourceError.unimplemented = error {
                    return .unsupported
                }
                if case AidokuMacRunner.SourceError.networkError = error {
                    return .failed("无法连接图源。")
                }
                return .failed("该图源未能完成搜索。")
            }
        } receive: { source, phase in
            guard activeRequest?.id == request.id,
                  let index = groups.firstIndex(where: { $0.id == source.id }) else { return }
            groups[index].phase = phase
        }
    }
}
