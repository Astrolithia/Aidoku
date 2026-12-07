import SwiftUI
import AidokuRunner

private struct CommunityCatalog: Decodable {
    let name: String
    let sources: [Entry]

    struct Entry: Decodable, Identifiable {
        let id: String
        let name: String
        let downloadURL: String
        let version: Int
    }
}

struct CommunitySourcesView: View {
    @State private var catalog: CommunityCatalog?
    @State private var installedSources: [InstalledCommunitySource] = []
    @State private var catalogError: String?
    @State private var sourceError: String?
    @State private var sourceNotice: String?
    @State private var loadingID: String?
    @State private var updatingID: String?
    @State private var isLoadingCatalog = false
    @State private var loadedSource: LoadedCommunitySource?
    @State private var uninstallCandidate: InstalledCommunitySource?

    private var isBusy: Bool { loadingID != nil || updatingID != nil }

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            if let loadedSource {
                Button("返回图源列表", systemImage: "chevron.left") {
                    self.loadedSource = nil
                }
                CommunitySearchView(loaded: loadedSource)
            } else {
                if let sourceError {
                    Text(sourceError).foregroundStyle(.red)
                } else if let sourceNotice {
                    Text(sourceNotice).foregroundStyle(.secondary)
                }
                sourcesList
            }
        }
        .padding()
        .navigationTitle(loadedSource?.source.name ?? "浏览")
        .toolbar {
            if loadedSource == nil {
                ToolbarItem(placement: .primaryAction) {
                    Button("刷新图源列表", systemImage: "arrow.clockwise") {
                        refreshInstalled()
                        Task { await loadCatalog() }
                    }
                    .disabled(isBusy || isLoadingCatalog)
                    .help("刷新社区索引并查看可更新的图源")
                }
            }
        }
        .alert(
            "卸载图源？",
            isPresented: Binding(
                get: { uninstallCandidate != nil },
                set: { if !$0 { uninstallCandidate = nil } }
            ),
            presenting: uninstallCandidate
        ) { source in
            Button("卸载", role: .destructive) { uninstall(source) }
            Button("取消", role: .cancel) { }
        } message: { source in
            Text("将移除「\(source.name)」的插件。收藏、阅读历史和进度会保留。")
        }
        .task {
            refreshInstalled()
            await loadCatalog()
        }
    }

    private var sourcesList: some View {
        let installedIDs = Set(installedSources.map(\.id))
        let catalogByID = Dictionary(
            (catalog?.sources ?? []).map { ($0.id, $0) },
            uniquingKeysWith: { first, _ in first }
        )

        return List {
            Section("已安装") {
                if installedSources.isEmpty {
                    Text("还没有安装图源。").foregroundStyle(.secondary)
                }
                ForEach(installedSources) { source in
                    let candidate = catalogByID[source.id].flatMap { entry in
                        entry.version > source.version ? entry : nil
                    }
                    installedSourceRow(source, update: candidate)
                }
            }

            Section(catalog?.name ?? "社区图源") {
                if let catalogError {
                    Text(catalogError).foregroundStyle(.red)
                }
                if let catalog {
                    let available = catalog.sources.filter { !installedIDs.contains($0.id) }
                    ForEach(available) { source in
                        sourceRow(
                            id: source.id,
                            name: source.name,
                            downloadPath: source.downloadURL
                        )
                    }
                } else if catalogError == nil {
                    ProgressView("正在加载图源列表…")
                }
            }
        }
        .listStyle(.inset)
    }

    private func installedSourceRow(
        _ source: InstalledCommunitySource,
        update: CommunityCatalog.Entry?
    ) -> some View {
        HStack {
            VStack(alignment: .leading, spacing: 3) {
                Text(source.name)
                Text("v\(source.version)")
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }
            Spacer()
            if let update {
                Button(updatingID == source.id ? "更新中…" : "更新到 v\(update.version)") {
                    Task { await updateSource(source, using: update) }
                }
                .disabled(isBusy)
            }
            Button(loadingID == source.id ? "加载中…" : "打开") {
                Task { await openSource(id: source.id, downloadPath: nil) }
            }
            .disabled(isBusy)
        }
        .buttonStyle(.bordered)
        .contentShape(Rectangle())
        .contextMenu {
            Button(role: .destructive) {
                uninstallCandidate = source
            } label: {
                Label("卸载图源…", systemImage: "trash")
            }
            .disabled(isBusy)
        }
    }

    private func updateSource(_ source: InstalledCommunitySource, using entry: CommunityCatalog.Entry) async {
        guard !isBusy else { return }
        updatingID = source.id
        sourceError = nil
        sourceNotice = nil
        defer { updatingID = nil }

        do {
            try await CommunitySourceLoader.update(
                downloadPath: entry.downloadURL,
                sourceID: source.id,
                expectedVersion: entry.version
            )
            refreshInstalled()
            sourceNotice = "已将「\(source.name)」更新到 v\(entry.version)。"
        } catch {
            sourceError = "更新失败，未替换已安装的插件：\(error.localizedDescription)"
            refreshInstalled()
        }
    }

    private func sourceRow(
        id: String,
        name: String,
        downloadPath: String
    ) -> some View {
        let title = loadingID == id ? "加载中…" : "安装"
        return HStack {
            Text(name)
            Spacer()
            Button(title) {
                Task { await openSource(id: id, downloadPath: downloadPath) }
            }
            .disabled(isBusy)
        }
    }

    private func openSource(id: String, downloadPath: String?) async {
        guard !isBusy else { return }
        loadingID = id
        sourceError = nil
        sourceNotice = nil
        defer { loadingID = nil }

        do {
            if let downloadPath {
                loadedSource = try await CommunitySourceLoader.load(
                    downloadPath: downloadPath,
                    sourceID: id
                )
                refreshInstalled()
            } else {
                loadedSource = try await CommunitySourceLoader.openInstalled(id)
            }
        } catch {
            sourceError = "加载失败：\(error.localizedDescription)"
        }
    }

    private func uninstall(_ source: InstalledCommunitySource) {
        guard !isBusy else { return }
        sourceError = nil
        sourceNotice = nil
        do {
            try CommunitySourceLoader.uninstall(source.id)
            refreshInstalled()
        } catch {
            sourceError = "卸载图源失败：\(error.localizedDescription)"
        }
    }

    private func refreshInstalled() {
        do {
            installedSources = try CommunitySourceLoader.installedSources()
        } catch {
            sourceError = "读取已安装图源失败：\(error.localizedDescription)"
        }
    }

    private func loadCatalog() async {
        guard !isLoadingCatalog else { return }
        isLoadingCatalog = true
        catalogError = nil
        defer { isLoadingCatalog = false }

        let request = URLRequest(
            url: CommunitySourceLoader.catalogURL,
            cachePolicy: .reloadIgnoringLocalCacheData
        )
        do {
            let (data, response) = try await URLSession.shared.data(for: request)
            guard let http = response as? HTTPURLResponse,
                  (200..<300).contains(http.statusCode) else {
                throw URLError(.badServerResponse)
            }

            catalog = try JSONDecoder().decode(
                CommunityCatalog.self,
                from: data
            )
        } catch {
            guard !Task.isCancelled else { return }
            catalogError = "加载图源列表失败：\(error.localizedDescription)"
        }
    }
}

private struct CommunitySearchView: View {
    let loaded: LoadedCommunitySource

    @State private var query = ""
    @State private var results: [AidokuRunner.Manga] = []
    @State private var status = "输入漫画标题开始搜索。"
    @State private var isSearching = false
    @State private var selectedManga: AidokuRunner.Manga?

    var body: some View {
        if let selectedManga {
            CommunityChaptersView(loaded: loaded, manga: selectedManga) {
                self.selectedManga = nil
            }
        } else {
            searchResults
        }
    }

    private var searchResults: some View {
        VStack(alignment: .leading, spacing: 8) {
            if !status.isEmpty {
                Text(status).foregroundStyle(.secondary)
            }

            List(results, id: \.key) { manga in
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
            .listStyle(.inset)
        }
        .searchable(text: $query, placement: .toolbar, prompt: "搜索漫画标题")
        .onSubmit(of: .search) {
            Task { await search() }
        }
    }

    private func search() async {
        let title = query.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !title.isEmpty, !isSearching else { return }

        isSearching = true
        status = "正在搜索…"
        results = []
        defer { isSearching = false }

        do {
            let page = try await loaded.source.getSearchMangaList(
                query: title,
                page: 1,
                filters: []
            )
            results = page.entries
            status = results.isEmpty ? "没找到匹配的漫画。" : ""
        } catch {
            status = "搜索失败：\(error.localizedDescription)"
        }
    }
}
