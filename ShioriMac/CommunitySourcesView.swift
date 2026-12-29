import AppKit
import AidokuMacRunner
import SwiftUI

struct CommunitySourcesView: View {
    @EnvironmentObject private var library: CommunityLibrary
    @EnvironmentObject private var coverOverrides: CommunityCoverOverrides
    @State private var catalog: CommunitySourceCatalog?
    @State private var installedSources: [InstalledCommunitySource] = []
    @State private var catalogError: String?
    @State private var sourceError: String?
    @State private var sourceNotice: String?
    @State private var installError: String?
    @State private var loadingID: String?
    @State private var installingID: String?
    @State private var updatingID: String?
    @State private var isLoadingCatalog = false
    @State private var loadedSource: LoadedCommunitySource?
    @State private var uninstallCandidate: InstalledCommunitySource?
    @State private var disableCandidate: InstalledCommunitySource?
    @State private var policy = CommunitySourcePolicy()
    @State private var showsInstaller = false
    @State private var selectingPackage = false
    @State private var showsIndexes = false
    @State private var installQuery = ""

    private var isBusy: Bool { loadingID != nil || installingID != nil || updatingID != nil }

    var body: some View {
        Group {
            if let loadedSource {
                CommunitySourceContentView(loaded: loadedSource) {
                    self.loadedSource = nil
                }
            } else {
                VStack(alignment: .leading, spacing: 12) {
                    if let sourceError {
                        Text(sourceError).foregroundStyle(.red)
                    } else if let sourceNotice {
                        Text(sourceNotice).foregroundStyle(.secondary)
                    }
                    installedList
                }
                .padding()
            }
        }
        .navigationTitle(loadedSource?.source.name ?? "浏览")
        .toolbar {
            if loadedSource == nil {
                ToolbarItemGroup(placement: .primaryAction) {
                    Button("自定义图源索引", systemImage: "list.bullet.rectangle") { showsIndexes = true }
                        .disabled(isBusy).help("管理自定义图源索引")
                    Button("导入 .aix", systemImage: "square.and.arrow.down") { selectingPackage = true }
                        .disabled(isBusy)
                        .help("从本机导入 .aix 图源包")
                    Button(action: showInstaller) {
                        Label("安装扩展", systemImage: "plus").labelStyle(.iconOnly)
                    }
                    .disabled(isBusy)
                    .help("安装扩展")
                }
            }
        }
        .sheet(isPresented: $showsIndexes) { CommunityCustomIndexesView() }
        .modifier(CommunitySourceImporter(selecting: $selectingPackage))
        .modifier(CommunityDisableSourceConfirmation(candidate: $disableCandidate))
        .sheet(isPresented: $showsInstaller) {
            installer
        }
        .alert(
            "卸载扩展？",
            isPresented: Binding(
                get: { uninstallCandidate != nil },
                set: { if !$0 { uninstallCandidate = nil } }
            ),
            presenting: uninstallCandidate
        ) { source in
            Button("卸载", role: .destructive) { uninstall(source) }
            Button("取消", role: .cancel) { }
        } message: { source in
            Text("\(library.sourceImpact(source.id))\n将移除「\(source.name)」的插件。收藏、历史、进度和下载会保留，重新安装前无法在线阅读。")
        }
        .task {
            refreshInstalled()
#if DEBUG
            if CommunityShelfFixture.isActive { return }
#endif
            // Check for updates without mixing the catalog into the installed list.
            await loadCatalog()
        }
        .onReceive(NotificationCenter.default.publisher(for: CommunitySourcePolicy.changed)) { _ in
            sourceNotice = nil
            refreshInstalled()
        }
        .onReceive(NotificationCenter.default.publisher(for: CommunitySourceLoader.sourcesChanged)) { _ in
            refreshInstalled()
        }
    }

    @ViewBuilder
    private var installedList: some View {
        if installedSources.isEmpty {
            ContentUnavailableView {
                Label("还没有安装扩展", systemImage: "puzzlepiece.extension")
            } description: {
                Text("点右上角的「＋」安装扩展，或使用导入按钮选择本地 .aix。")
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)
        } else {
            let catalogByID = Dictionary(
                (catalog?.sources ?? []).map { ($0.id, $0) },
                uniquingKeysWith: { first, _ in first }
            )
            List {
                Section("已安装") {
                    ForEach(installedSources) { source in
                        let candidate = catalogByID[source.id].flatMap { entry in
                            source.allowsCommunityUpdates && !policy.disabled.contains(source.id) && entry.version > source.version ? entry : nil
                        }
                        installedSourceRow(source, update: candidate)
                    }
                }
            }
            .listStyle(.inset)
        }
    }

    private func installedSourceRow(
        _ source: InstalledCommunitySource,
        update: CommunitySourceCatalog.Entry?
    ) -> some View {
        let disabled = policy.disabled.contains(source.id)
        return Button {
            if disabled {
                sourceError = nil
                sourceNotice = "「\(source.name)」已停用。右键点按此图源，选择“启用图源”即可恢复。"
            } else {
                Task { await openSource(source) }
            }
        } label: {
            HStack(spacing: 10) {
                sourceIcon(source.iconURL)
                    .accessibilityHidden(true)
                VStack(alignment: .leading, spacing: 2) {
                    HStack(alignment: .firstTextBaseline, spacing: 5) {
                        if policy.pinned.contains(source.id) { Image(systemName: "pin.fill").accessibilityLabel("已置顶") }
                        Text(source.name).lineLimit(1)
                        Text("v\(source.version)")
                            .font(.caption)
                            .foregroundStyle(.secondary)
                    }
                    if !source.languages.isEmpty {
                        Text(source.languages.map { Locale.current.localizedString(forIdentifier: $0) ?? $0 }
                            .joined(separator: "、"))
                            .font(.caption)
                            .foregroundStyle(.secondary)
                            .lineLimit(1)
                    }
                }
                Spacer()
                if disabled {
                    Text("已停用").font(.caption).foregroundStyle(.secondary)
                        .padding(.trailing, 56)
                } else if loadingID == source.id || updatingID == source.id {
                    ProgressView().controlSize(.small)
                } else {
                    if update != nil {
                        Text("有更新").font(.caption).foregroundStyle(.secondary)
                    }
                    Image(systemName: "chevron.right")
                        .font(.caption)
                        .foregroundStyle(.tertiary)
                        .accessibilityHidden(true)
                }
            }
            .padding(.vertical, 3)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .overlay(alignment: .trailing) {
            if disabled {
                Button("启用") { CommunitySourcePolicy.apply(.disable(false), to: source.id) }
                    .controlSize(.small)
            }
        }
        .disabled(isBusy)
        .contextMenu {
            CommunitySourceActions(source: source, policy: policy) { disableCandidate = source }
                .disabled(isBusy)
            Divider()
            if let update {
                Button("更新到 v\(update.version)", systemImage: "arrow.clockwise") {
                    Task { await updateSource(source, using: update) }
                }
                .disabled(isBusy)
                Divider()
            }
            Button(role: .destructive) {
                uninstallCandidate = source
            } label: {
                Label("卸载扩展…", systemImage: "trash")
            }
            .disabled(isBusy)
        }
    }

    private func sourceIcon(_ url: URL) -> some View {
        Group {
            if let icon = NSImage(contentsOf: url) {
                Image(nsImage: icon).resizable().scaledToFit()
            } else {
                sourceIconPlaceholder
            }
        }
        .frame(width: 32, height: 32)
        .clipShape(RoundedRectangle(cornerRadius: 7))
    }

    private var sourceIconPlaceholder: some View {
        RoundedRectangle(cornerRadius: 8)
            .fill(.quaternary)
            .overlay {
                Image(systemName: "puzzlepiece.extension").foregroundStyle(.secondary)
            }
    }

    private var installer: some View {
        let installedIDs = Set(installedSources.map(\.id))
        let query = installQuery.trimmingCharacters(in: .whitespacesAndNewlines)
        let available = (catalog?.sources ?? []).filter { source in
            !installedIDs.contains(source.id) && (query.isEmpty
                || source.name.localizedStandardContains(query) || source.id.localizedStandardContains(query))
        }

        return VStack(alignment: .leading, spacing: 14) {
            installerHeader
            HStack(spacing: 8) {
                Image(systemName: "magnifyingglass")
                    .foregroundStyle(.secondary)
                    .accessibilityHidden(true)
                TextField("搜索扩展名称或 ID", text: $installQuery)
                    .textFieldStyle(.plain)
            }
            .padding(.horizontal, 12)
            .frame(height: 32)
            .background(.quaternary, in: Capsule())

            if let error = installError ?? (catalog != nil ? catalogError : nil) {
                Label(error, systemImage: "exclamationmark.triangle").foregroundStyle(.red)
            }
            if catalog == nil {
                if let catalogError {
                    ContentUnavailableView {
                        Label("无法加载扩展目录", systemImage: "puzzlepiece.extension")
                    } description: {
                        Text(catalogError)
                    } actions: {
                        Button("重试") { Task { await loadCatalog() } }
                            .buttonStyle(.glass)
                    }
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
                } else {
                    ProgressView("正在加载扩展目录…")
                        .frame(maxWidth: .infinity, maxHeight: .infinity)
                }
            } else if available.isEmpty {
                ContentUnavailableView(
                    query.isEmpty ? "没有可安装的扩展" : "没有匹配的扩展",
                    systemImage: "puzzlepiece.extension"
                )
            } else {
                List {
                    Section(catalog?.name ?? "社区扩展") {
                        ForEach(available) { source in
                            catalogSourceRow(source)
                                .listRowInsets(.init(top: 8, leading: 14, bottom: 8, trailing: 14))
                        }
                    }
                }
                .listStyle(.inset)
            }
        }
        .padding(16)
        .frame(minWidth: 520, idealWidth: 600, minHeight: 460, idealHeight: 540)
        .task {
            if catalog == nil { await loadCatalog() }
        }
    }

    private var installerHeader: some View {
        ZStack {
            Text("添加扩展")
                .font(.headline)
                .accessibilityAddTraits(.isHeader)
            HStack {
                Button("关闭", systemImage: "xmark") { showsInstaller = false }
                    .keyboardShortcut(.cancelAction)
                    .help("关闭扩展安装页")
                Spacer()
                Button("刷新扩展目录", systemImage: "arrow.clockwise") {
                    Task { await loadCatalog() }
                }
                .help("刷新扩展目录")
                .disabled(isBusy || isLoadingCatalog)
            }
            .labelStyle(.iconOnly)
            .buttonStyle(.glass)
            .buttonBorderShape(.circle)
        }
    }

    private func catalogSourceRow(_ source: CommunitySourceCatalog.Entry) -> some View {
        HStack(spacing: 12) {
            AsyncImage(url: source.iconAddress(relativeTo: CommunitySourceLoader.catalogURL)) { phase in
                if let image = phase.image {
                    image.resizable().scaledToFit()
                } else {
                    sourceIconPlaceholder
                }
            }
            .frame(width: 36, height: 36)
            .clipShape(RoundedRectangle(cornerRadius: 8))
            .accessibilityHidden(true)

            VStack(alignment: .leading, spacing: 4) {
                HStack(alignment: .firstTextBaseline, spacing: 5) {
                    Text(source.name).lineLimit(1)
                    Text("v\(source.version)").foregroundStyle(.secondary).font(.caption)
                }
                if let languages = source.languages, !languages.isEmpty {
                    Text(languages.map { Locale.current.localizedString(forIdentifier: $0) ?? $0 }.joined(separator: "、"))
                        .font(.caption)
                        .foregroundStyle(.secondary)
                        .lineLimit(1)
                }
            }
            Spacer()
            Button {
                Task { await install(source) }
            } label: {
                HStack(spacing: 5) {
                    if installingID == source.id {
                        ProgressView().controlSize(.small)
                        Text("安装中…")
                    } else {
                        Text("安装")
                    }
                }
                .frame(minWidth: 54)
            }
            .buttonStyle(.glass)
            .buttonBorderShape(.capsule)
            .disabled(isBusy)
        }
        .frame(minHeight: 36)
    }

    private func showInstaller() {
        refreshInstalled()
        installQuery = ""
        installError = nil
        showsInstaller = true
    }

    private func openSource(_ source: InstalledCommunitySource) async {
        guard !isBusy else { return }
        loadingID = source.id
        sourceError = nil
        sourceNotice = nil
        defer { loadingID = nil }
        do {
            loadedSource = try await CommunitySourceLoader.openInstalled(source.id)
        } catch {
            sourceError = "打开扩展失败：\(error.localizedDescription)"
            refreshInstalled()
        }
    }

    private func install(_ entry: CommunitySourceCatalog.Entry) async {
        guard !isBusy else { return }
        installingID = entry.id
        installError = nil
        defer { installingID = nil }
        do {
            _ = try await CommunitySourceLoader.load(downloadPath: entry.downloadURL, sourceID: entry.id)
            refreshInstalled()
            library.refreshMissingCovers(overrides: coverOverrides, installedSource: entry.id)
        } catch {
            installError = "安装「\(entry.name)」失败：\(error.localizedDescription)"
        }
    }

    private func updateSource(_ source: InstalledCommunitySource, using entry: CommunitySourceCatalog.Entry) async {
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
            library.refreshMissingCovers(overrides: coverOverrides, installedSource: source.id)
            sourceNotice = "已将「\(source.name)」更新到 v\(entry.version)。"
        } catch {
            sourceError = "更新失败，未替换已安装的插件：\(error.localizedDescription)"
            refreshInstalled()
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
            sourceError = "卸载扩展失败：\(error.localizedDescription)"
        }
    }

    private func refreshInstalled() {
        do {
            policy = CommunitySourcePolicy()
            installedSources = policy.ordered(try CommunitySourceLoader.installedSources())
        } catch {
            sourceError = "读取已安装扩展失败：\(error.localizedDescription)"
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
            catalog = try JSONDecoder().decode(CommunitySourceCatalog.self, from: data)
        } catch {
            guard !Task.isCancelled else { return }
            catalogError = "加载扩展目录失败：\(error.localizedDescription)"
        }
    }
}
