import AidokuMacRunner
import SwiftUI

struct MobileSourcesView: View {
    private enum Scope: String, CaseIterable {
        case installed = "已安装"
        case catalog = "社区目录"
        case opds = "OPDS"
    }

    @State private var scope: Scope = .installed
    @State private var installed: [InstalledCommunitySource] = []
    @State private var removing: InstalledCommunitySource?
    @State private var catalogEntries: [CommunitySourceCatalog.Entry] = []
    @State private var searchText = ""
    @State private var isLoadingCatalog = false
    @State private var activeSourceIDs: Set<String> = []
    @State private var errorMessage: String?
    @State private var openingSource: LoadedCommunitySource?

    var body: some View {
        VStack(spacing: 0) {
            Picker("图源范围", selection: $scope) {
                ForEach(Scope.allCases, id: \.self) { item in
                    Text(item.rawValue).tag(item)
                }
            }
            .pickerStyle(.segmented)
            .padding(.horizontal)
            .padding(.vertical, 8)

            Group {
                switch scope {
                case .installed:
                    installedList
                case .catalog:
                    catalogList
                case .opds:
                    MobileOPDSView()
                }
            }
        }
        .navigationTitle("浏览")
        .searchable(text: $searchText, prompt: scope == .installed ? "搜索已安装图源" : "搜索社区图源")
        .toolbar {
            ToolbarItem(placement: .topBarTrailing) {
                Button {
                    Task { await refreshAll() }
                } label: {
                    if isLoadingCatalog {
                        ProgressView()
                    } else {
                        Image(systemName: "arrow.clockwise")
                    }
                }
                .disabled(isLoadingCatalog)
            }
        }
        .navigationDestination(item: Binding(
            get: { openingSource.map(MobileOpenedSourceRoute.init) },
            set: { if $0 == nil { openingSource = nil } }
        )) { route in
            MobileSourceContentView(loaded: route.loaded)
        }
        .task {
            reloadInstalled()
            if catalogEntries.isEmpty {
                await fetchCatalog()
            }
        }
        .alert("卸载图源？", isPresented: Binding(get: { removing != nil }, set: { if !$0 { removing = nil } }), presenting: removing) { source in
            Button("取消", role: .cancel) {}
            Button("卸载", role: .destructive) {
                guard !activeSourceIDs.contains(source.id) else { return }
                uninstall(source.id)
            }
        } message: { source in
            Text("将移除「\(source.name)」。收藏、历史、阅读进度和已下载章节会保留。重新安装前无法在线阅读或检查新章。")
        }
        .alert("图源操作失败", isPresented: Binding(
            get: { errorMessage != nil },
            set: { if !$0 { errorMessage = nil } }
        )) {
            Button("好", role: .cancel) { errorMessage = nil }
        } message: {
            Text(errorMessage ?? "")
        }
    }

    @ViewBuilder
    private var installedList: some View {
        let filtered = filteredInstalled()
        if installed.isEmpty {
            ContentUnavailableView {
                Label("尚未安装图源", systemImage: "puzzlepiece.extension")
            } description: {
                Text("切换到「社区目录」安装需要的漫画或轻小说图源。")
            } actions: {
                Button("去社区目录安装") { scope = .catalog }
                    .buttonStyle(.borderedProminent)
            }
        } else if filtered.isEmpty {
            ContentUnavailableView.search(text: searchText)
        } else {
            List {
                ForEach(filtered) { source in
                    let catalogMatch = catalogEntries.first { $0.id == source.id }
                    let hasUpdate = (catalogMatch?.version ?? 0) > source.version
                    let isBusy = activeSourceIDs.contains(source.id)

                    HStack(spacing: 12) {
                        sourceIcon(url: source.iconURL)

                        VStack(alignment: .leading, spacing: 3) {
                            Text(source.name)
                                .font(.headline)
                            HStack(spacing: 6) {
                                Text("v\(source.version)")
                                if !source.languages.isEmpty {
                                    Text("·")
                                    Text(source.languages.joined(separator: ", "))
                                }
                            }
                            .font(.caption)
                            .foregroundStyle(.secondary)
                        }

                        Spacer()

                        if isBusy {
                            ProgressView()
                        } else if hasUpdate, let entry = catalogMatch {
                            Button("更新") {
                                Task { await updateSource(entry) }
                            }
                            .buttonStyle(.borderedProminent)
                            .controlSize(.small)
                        } else {
                            Image(systemName: "chevron.right")
                                .font(.footnote.weight(.semibold))
                                .foregroundStyle(.tertiary)
                        }
                    }
                    .contentShape(Rectangle())
                    .onTapGesture {
                        guard !isBusy else { return }
                        Task { await openInstalled(source.id) }
                    }
                    .swipeActions(edge: .trailing, allowsFullSwipe: false) {
                        Button("卸载", role: .destructive) {
                            removing = source
                        }
                        .disabled(isBusy)
                    }
                }
            }
            .listStyle(.insetGrouped)
            .refreshable { await refreshAll() }
        }
    }

    @ViewBuilder
    private var catalogList: some View {
        let installedByID = Dictionary(installed.map { ($0.id, $0) }, uniquingKeysWith: { first, _ in first })
        let filtered = filteredCatalog()

        if isLoadingCatalog && catalogEntries.isEmpty {
            ProgressView("正在加载社区图源索引…")
                .frame(maxWidth: .infinity, maxHeight: .infinity)
        } else if catalogEntries.isEmpty {
            ContentUnavailableView {
                Label("无法加载社区图源", systemImage: "wifi.exclamationmark")
            } description: {
                Text("请检查网络连接后重试。")
            } actions: {
                Button("重试") { Task { await fetchCatalog() } }
                    .buttonStyle(.borderedProminent)
            }
        } else if filtered.isEmpty {
            ContentUnavailableView.search(text: searchText)
        } else {
            List {
                ForEach(filtered) { entry in
                    let local = installedByID[entry.id]
                    let isBusy = activeSourceIDs.contains(entry.id)
                    let iconURL = entry.iconAddress(relativeTo: CommunitySourceLoader.catalogURL)

                    HStack(spacing: 12) {
                        sourceIcon(url: iconURL)

                        VStack(alignment: .leading, spacing: 3) {
                            Text(entry.name)
                                .font(.headline)
                            HStack(spacing: 6) {
                                Text("v\(entry.version)")
                                if let languages = entry.languages, !languages.isEmpty {
                                    Text("·")
                                    Text(languages.joined(separator: ", "))
                                }
                            }
                            .font(.caption)
                            .foregroundStyle(.secondary)
                        }

                        Spacer()

                        if isBusy {
                            ProgressView()
                        } else if let local {
                            if entry.version > local.version {
                                Button("更新") {
                                    Task { await updateSource(entry) }
                                }
                                .buttonStyle(.borderedProminent)
                                .controlSize(.small)
                            } else {
                                Button("打开") {
                                    Task { await openInstalled(entry.id) }
                                }
                                .buttonStyle(.bordered)
                                .controlSize(.small)
                            }
                        } else {
                            Button("安装") {
                                Task { await installSource(entry) }
                            }
                            .buttonStyle(.borderedProminent)
                            .controlSize(.small)
                        }
                    }
                    .padding(.vertical, 2)
                }
            }
            .listStyle(.insetGrouped)
            .refreshable { await refreshAll() }
        }
    }

    @ViewBuilder
    private func sourceIcon(url: URL?) -> some View {
        Group {
            if let url {
                if url.isFileURL, let data = try? Data(contentsOf: url), let image = ReaderPlatformImage(imageData: data) {
                    Image(platformImage: image)
                        .resizable()
                        .scaledToFill()
                } else {
                    AsyncImage(url: url) { phase in
                        switch phase {
                        case .success(let image):
                            image.resizable().scaledToFill()
                        default:
                            Image(systemName: "puzzlepiece.extension")
                                .foregroundStyle(.secondary)
                        }
                    }
                }
            } else {
                Image(systemName: "puzzlepiece.extension")
                    .foregroundStyle(.secondary)
            }
        }
        .frame(width: 40, height: 40)
        .background(Color.secondary.opacity(0.12))
        .clipShape(RoundedRectangle(cornerRadius: 10, style: .continuous))
    }

    private func filteredInstalled() -> [InstalledCommunitySource] {
        let keyword = searchText.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !keyword.isEmpty else { return installed }
        return installed.filter {
            $0.name.localizedCaseInsensitiveContains(keyword)
                || $0.id.localizedCaseInsensitiveContains(keyword)
                || $0.languages.contains { $0.localizedCaseInsensitiveContains(keyword) }
        }
    }

    private func filteredCatalog() -> [CommunitySourceCatalog.Entry] {
        let keyword = searchText.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !keyword.isEmpty else { return catalogEntries }
        return catalogEntries.filter {
            $0.name.localizedCaseInsensitiveContains(keyword)
                || $0.id.localizedCaseInsensitiveContains(keyword)
                || ($0.languages?.contains { $0.localizedCaseInsensitiveContains(keyword) } ?? false)
        }
    }

    private func reloadInstalled() {
        do {
            installed = try CommunitySourceLoader.installedSources()
        } catch {
            errorMessage = "读取已安装图源失败：\(error.localizedDescription)"
        }
    }

    private func refreshAll() async {
        reloadInstalled()
        await fetchCatalog()
    }

    private func fetchCatalog() async {
        guard !isLoadingCatalog else { return }
        isLoadingCatalog = true
        defer { isLoadingCatalog = false }
        do {
            let (data, response) = try await URLSession.shared.data(from: CommunitySourceLoader.catalogURL)
            guard let http = response as? HTTPURLResponse, (200..<300).contains(http.statusCode) else {
                throw URLError(.badServerResponse)
            }
            let catalog = try JSONDecoder().decode(CommunitySourceCatalog.self, from: data)
            catalogEntries = catalog.sources.sorted {
                $0.name.localizedStandardCompare($1.name) == .orderedAscending
            }
        } catch is CancellationError {
            return
        } catch {
            if catalogEntries.isEmpty {
                errorMessage = "获取社区图源目录失败：\(error.localizedDescription)"
            }
        }
    }

    private func openInstalled(_ sourceID: String) async {
        activeSourceIDs.insert(sourceID)
        defer { activeSourceIDs.remove(sourceID) }
        do {
            openingSource = try await CommunitySourceLoader.openInstalled(sourceID)
        } catch is CancellationError {
            return
        } catch {
            errorMessage = "无法打开图源：\(error.localizedDescription)"
        }
    }

    private func installSource(_ entry: CommunitySourceCatalog.Entry) async {
        activeSourceIDs.insert(entry.id)
        defer { activeSourceIDs.remove(entry.id) }
        do {
            let loaded = try await CommunitySourceLoader.load(downloadPath: entry.downloadURL, sourceID: entry.id)
            reloadInstalled()
            openingSource = loaded
        } catch is CancellationError {
            return
        } catch {
            errorMessage = "安装「\(entry.name)」失败：\(error.localizedDescription)"
        }
    }

    private func updateSource(_ entry: CommunitySourceCatalog.Entry) async {
        activeSourceIDs.insert(entry.id)
        defer { activeSourceIDs.remove(entry.id) }
        do {
            try await CommunitySourceLoader.update(
                downloadPath: entry.downloadURL,
                sourceID: entry.id,
                expectedVersion: entry.version
            )
            reloadInstalled()
        } catch is CancellationError {
            return
        } catch {
            errorMessage = "更新「\(entry.name)」失败：\(error.localizedDescription)"
        }
    }

    private func uninstall(_ sourceID: String) {
        do {
            try CommunitySourceLoader.uninstall(sourceID)
            reloadInstalled()
        } catch {
            errorMessage = "卸载图源失败：\(error.localizedDescription)"
        }
    }
}

struct MobileOpenedSourceRoute: Identifiable, Hashable {
    let id = UUID()
    let loaded: LoadedCommunitySource

    static func == (lhs: Self, rhs: Self) -> Bool { lhs.id == rhs.id }
    func hash(into hasher: inout Hasher) { hasher.combine(id) }
}
