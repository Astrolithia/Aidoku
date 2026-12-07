import AppKit
import AidokuRunner
import SwiftUI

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
    @State private var installError: String?
    @State private var loadingID: String?
    @State private var installingID: String?
    @State private var updatingID: String?
    @State private var isLoadingCatalog = false
    @State private var loadedSource: LoadedCommunitySource?
    @State private var uninstallCandidate: InstalledCommunitySource?
    @State private var showsInstaller = false
    @State private var installQuery = ""

    private var isBusy: Bool { loadingID != nil || installingID != nil || updatingID != nil }

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            if let loadedSource {
                Button("返回扩展列表", systemImage: "chevron.left") {
                    self.loadedSource = nil
                }
                CommunitySourceContentView(loaded: loadedSource)
            } else {
                if let sourceError {
                    Text(sourceError).foregroundStyle(.red)
                } else if let sourceNotice {
                    Text(sourceNotice).foregroundStyle(.secondary)
                }
                installedList
            }
        }
        .padding()
        .navigationTitle(loadedSource?.source.name ?? "浏览")
        .toolbar {
            if loadedSource == nil {
                ToolbarItem(placement: .primaryAction) {
                    Button(action: showInstaller) {
                        Label("安装扩展", systemImage: "plus").labelStyle(.iconOnly)
                    }
                    .disabled(isBusy)
                    .help("安装扩展")
                }
            }
        }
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
            Text("将移除「\(source.name)」的插件。收藏、阅读历史和进度会保留。")
        }
        .task {
            refreshInstalled()
            // Check for updates without mixing the catalog into the installed list.
            await loadCatalog()
        }
    }

    @ViewBuilder
    private var installedList: some View {
        if installedSources.isEmpty {
            ContentUnavailableView {
                Label("还没有安装扩展", systemImage: "puzzlepiece.extension")
            } description: {
                Text("点右上角的「＋」安装扩展。")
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
                            entry.version > source.version ? entry : nil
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
        update: CommunityCatalog.Entry?
    ) -> some View {
        Button {
            Task { await openSource(source) }
        } label: {
            HStack(spacing: 10) {
                sourceIcon(source.iconURL)
                    .accessibilityHidden(true)
                VStack(alignment: .leading, spacing: 2) {
                    HStack(alignment: .firstTextBaseline, spacing: 5) {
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
                if loadingID == source.id || updatingID == source.id {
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
        .disabled(isBusy)
        .contextMenu {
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
                RoundedRectangle(cornerRadius: 7)
                    .fill(.quaternary)
                    .overlay {
                        Image(systemName: "puzzlepiece.extension").foregroundStyle(.secondary)
                    }
            }
        }
        .frame(width: 32, height: 32)
        .clipShape(RoundedRectangle(cornerRadius: 7))
    }

    private var installer: some View {
        let installedIDs = Set(installedSources.map(\.id))
        let query = installQuery.trimmingCharacters(in: .whitespacesAndNewlines)
        let available = (catalog?.sources ?? []).filter { source in
            !installedIDs.contains(source.id) && (query.isEmpty
                || source.name.localizedStandardContains(query) || source.id.localizedStandardContains(query))
        }

        return VStack(alignment: .leading, spacing: 12) {
            HStack {
                Text("安装扩展").font(.headline)
                Spacer()
                Button("刷新扩展目录", systemImage: "arrow.clockwise") {
                    Task { await loadCatalog() }
                }
                .labelStyle(.iconOnly)
                .help("刷新扩展目录")
                .disabled(isBusy || isLoadingCatalog)
                Button("完成") { showsInstaller = false }
                    .keyboardShortcut(.cancelAction)
            }
            TextField("搜索扩展名称或 ID", text: $installQuery)
                .textFieldStyle(.roundedBorder)

            if let error = installError ?? catalogError {
                Text(error).foregroundStyle(.red)
            }
            if catalog == nil && (isLoadingCatalog || catalogError == nil) {
                ProgressView("正在加载扩展目录…")
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
            } else if available.isEmpty {
                ContentUnavailableView(
                    query.isEmpty ? "没有可安装的扩展" : "没有匹配的扩展",
                    systemImage: "puzzlepiece.extension"
                )
            } else {
                List {
                    Section(catalog?.name ?? "社区扩展") {
                        ForEach(available) { source in
                            HStack {
                                Text(source.name)
                                Spacer()
                                Button(installingID == source.id ? "安装中…" : "安装") {
                                    Task { await install(source) }
                                }
                                .buttonStyle(.bordered)
                                .disabled(isBusy)
                            }
                        }
                    }
                }
                .listStyle(.inset)
            }
        }
        .padding()
        .frame(minWidth: 440, minHeight: 390)
        .task {
            if catalog == nil { await loadCatalog() }
        }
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

    private func install(_ entry: CommunityCatalog.Entry) async {
        guard !isBusy else { return }
        installingID = entry.id
        installError = nil
        defer { installingID = nil }
        do {
            _ = try await CommunitySourceLoader.load(downloadPath: entry.downloadURL, sourceID: entry.id)
            refreshInstalled()
        } catch {
            installError = "安装「\(entry.name)」失败：\(error.localizedDescription)"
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
            installedSources = try CommunitySourceLoader.installedSources()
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
            catalog = try JSONDecoder().decode(CommunityCatalog.self, from: data)
        } catch {
            guard !Task.isCancelled else { return }
            catalogError = "加载扩展目录失败：\(error.localizedDescription)"
        }
    }
}
