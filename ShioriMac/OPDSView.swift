import CoreGraphics
import SwiftUI
import UniformTypeIdentifiers

struct OPDSView: View {
    @Bindable var session: OPDSWindowSession
    var workspace: OPDSWorkspace? = nil
    let onShowLocalShelf: () -> Void

    private let columns = ShioriMacPosterGrid.columns

    @Environment(\.colorScheme) private var colorScheme
    @EnvironmentObject private var shelf: LocalComicShelf
    @EnvironmentObject private var servers: OPDSServerStore
    @Environment(CommunityReaderPresentation.self) private var reader
    @AppStorage(ComicVolumeLayout.storageKey) private var volumeLayout = ComicVolumeLayout.list
    @State private var grouping: OPDSDirectoryIdentity?
    @State private var dissolving: LocalComicShelfIndex.Group?
    @State private var removingServer: OPDSSavedServer?
    @State private var showsIngestSheet = false
    @State private var stagedIngestURLs: [URL] = []
    @State private var isIngestDropTargeted = false
    @State private var showsLibraryUpdates = false
    @State private var librarySearchQuery = ""
    @State private var serverCategories: [ShioriServerLibrary.CategoryItem] = []
    private var canWrite: Bool { session.client?.access.canWrite == true }
    @State private var openingDownloadError: String?
    @State private var selectedCategoryFilter = ""
    @State private var selectedFormatFilter: OPDSAcquisition.Format?
    @State private var editingCategorySeriesID: String?
    @State private var editingCategoryDraft = ""
    @State private var pendingDelete: ShioriDeleteTarget?

    private var activeLibraryQuery: String? {
        guard session.canSearchLibrary, let url = session.route.last?.url else { return nil }
        let value = URLComponents(url: url, resolvingAgainstBaseURL: false)?
            .queryItems?
            .first { $0.name == "q" }?
            .value?
            .trimmingCharacters(in: .whitespacesAndNewlines)
        return (value?.isEmpty == false) ? value : nil
    }

    var body: some View {
        opdsMainContent
            .modifier(opdsDialogModifier)
            .dropDestination(for: URL.self) { items, _ in
                let files = items.filter(\.isFileURL)
                guard canWrite, !files.isEmpty else { return false }
                stagedIngestURLs = files
                showsIngestSheet = true
                return true
            } isTargeted: { targeted in
                isIngestDropTargeted = targeted
            }
            .overlay {
                if isIngestDropTargeted, canWrite {
                    RoundedRectangle(cornerRadius: 16, style: .continuous)
                        .strokeBorder(Color.primary.opacity(0.45), style: StrokeStyle(lineWidth: 2, dash: [8, 6]))
                        .padding(12)
                        .allowsHitTesting(false)
                }
            }
            .onChange(of: workspace?.pendingIngestRevision, initial: true) { _, _ in receiveIngestFiles() }
            .onChange(of: session.client.map(ObjectIdentifier.init)) { _, _ in
                serverCategories = []
                selectedCategoryFilter = ""
                selectedFormatFilter = nil
                editingCategorySeriesID = nil
                stagedIngestURLs = []
                showsIngestSheet = false
            }
    }

    private func receiveIngestFiles() {
        guard let client = session.client, let incoming = workspace?.consumePendingIngestURLs(for: client), !incoming.isEmpty else { return }
        stagedIngestURLs.append(contentsOf: incoming)
        showsIngestSheet = true
    }

    private var opdsMainContent: some View {
        let activeIngest = ShioriIngestController.existing(for: session)
        return VStack(alignment: .leading, spacing: 0) {
            if let activeIngest, activeIngest.isWorking, !showsIngestSheet {
                HStack(spacing: 10) {
                    ProgressView()
                        .controlSize(.small)
                    VStack(alignment: .leading, spacing: 2) {
                        Text(activeIngest.statusMessage ?? activeIngest.toolbarBadgeTitle)
                            .font(.callout.weight(.medium))
                            .lineLimit(1)
                        if !activeIngest.transferLabel.isEmpty {
                            Text(activeIngest.transferLabel)
                                .font(.callout)
                                .foregroundStyle(.secondary)
                                .monospacedDigit()
                                .lineLimit(1)
                        }
                    }
                    Spacer(minLength: 8)
                    if let progress = activeIngest.transferProgress {
                        ProgressView(value: progress)
                            .frame(width: 120)
                    }
                    GlassEffectContainer(spacing: 8) {
                        HStack(spacing: 8) {
                            Button("查看进度") {
                                showsIngestSheet = true
                            }
                            .buttonStyle(.glass)
                            .font(.callout)
                            .frame(height: 32)

                            Button("停止上传", role: .destructive) {
                                activeIngest.cancelActiveWork()
                            }
                            .buttonStyle(.glass)
                            .font(.callout)
                            .frame(height: 32)
                        }
                    }
                }
                .padding(.horizontal, 14)
                .padding(.vertical, 10)
                .glassEffect(.regular, in: RoundedRectangle(cornerRadius: 14, style: .continuous))
                .padding(.horizontal, 28)
                .padding(.top, 10)
                .padding(.bottom, 4)
            }
            if session.status != nil || session.failure != nil {
                VStack(alignment: .leading, spacing: 8) {
                    if let status = session.status {
                        HStack(spacing: 10) {
                            ProgressView(status).controlSize(.small)
                            Button(action: session.cancelWork) {
                                Text("取消")
                                    .shioriMacGlassPill(.regular)
                            }
                            .buttonStyle(.plain)
                        }
                    }
                    if let failure = session.failure {
                        Label(failure, systemImage: "exclamationmark.circle").foregroundStyle(.secondary)
                    }
                }
                .padding(.horizontal, 28)
                .padding(.top, 12)
                .padding(.bottom, 6)
            }
            if let page = session.route.last, let client = session.client {
                catalogue(page, client: client)
                    .id(page.id)
                    .modifier(OPDSMacToolbarSearch(
                        session: session,
                        librarySearchQuery: $librarySearchQuery,
                        onSubmitLibrarySearch: submitLibrarySearch,
                        onClearLibrarySearch: clearLibrarySearch
                    ))
                    .task(id: page.id) {
                        if !Task.isCancelled { session.classifyExistingDownloads(in: shelf) }
                        if client.library != nil {
                            await session.refreshAccess(for: page, client: client)
                            guard !Task.isCancelled, session.client === client else { return }
                            if let cats = try? await client.fetchCategories(), !Task.isCancelled, session.client === client {
                                serverCategories = cats
                            }
                        } else {
                            serverCategories = []
                        }
                    }
                    .onChange(of: page.id, initial: true) { _, _ in
                        librarySearchQuery = activeLibraryQuery ?? ""
                    }
            } else {
                connectionForm
                    .padding()
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
        .background(session.route.last != nil ? ShioriMacPalette.canvas(for: colorScheme) : Color.clear)
        .navigationTitle(navigationTitle)
        .toolbar {
            if let page = session.route.last {
                if session.canSearchLibrary {
                    ToolbarItem(placement: .primaryAction) {
                        Button("书库更新…", systemImage: "clock.arrow.circlepath") {
                            showsLibraryUpdates = true
                        }
                        .disabled(session.isWorking)
                        .help("查看书库更新")
                    }
                }
                ToolbarItem(placement: .primaryAction) {
                    Button("刷新目录", systemImage: "arrow.clockwise", action: session.refresh)
                        .disabled(session.isWorking)
                        .help("刷新当前目录")
                }
                if isVolumeDetail(page) {
                    ToolbarItem(placement: .primaryAction) { ComicVolumeLayoutPicker(layout: $volumeLayout) }
                }
                if session.downloads.scheduledCount > 0 || !session.downloads.failures.isEmpty {
                    ToolbarItem(placement: .primaryAction) { downloadQueueMenu }
                }
                if let directory = page.directory,
                   page.feed.entries.contains(where: { $0.archive != nil }) {
                    ToolbarItem(placement: .primaryAction) {
                        if let group = shelf.index.group(forDirectory: directory.key) {
                            Button(group.inferred == true ? "已自动归组" : "已按目录归组", systemImage: "books.vertical") { dissolving = group }
                                .disabled(session.isWorking)
                                .help("此目录下载的卷会进入同一个本地作品；点击可解散归组")
                        } else {
                            Button("按目录归组…", systemImage: "books.vertical") { grouping = directory }
                                .disabled(session.isWorking)
                        }
                    }
                }
                if session.client?.library != nil {
                    ToolbarItem(placement: .primaryAction) {
                        let activeIngest = ShioriIngestController.existing(for: session)
                        Button {
                            stagedIngestURLs = []
                            showsIngestSheet = true
                        } label: {
                            Label(
                                activeIngest?.toolbarBadgeTitle ?? "入库…",
                                systemImage: activeIngest?.toolbarBadgeIcon ?? "doc.badge.plus"
                            )
                            .labelStyle(.titleAndIcon)
                            .monospacedDigit()
                            .fixedSize(horizontal: true, vertical: false)
                        }
                        .disabled(!canWrite || (session.isWorking && activeIngest?.isWorking != true))
                        .help(!canWrite
                              ? "请确认服务器允许写入，并使用有写入权限的设备令牌"
                              : (activeIngest?.toolbarHelpText ?? "批量或单卷预检 CBZ / EPUB 并通过 Shiori Server 核验发布（⇧⌘I）"))
                    }
                }
                ToolbarItem(placement: .primaryAction) {
                    Button("断开连接") {
                        ShioriIngestController.reset(for: session)
                        session.disconnect(using: servers)
                    }
                }
            }
        }
        .focusedSceneValue(\.shioriOPDSMenuActions, session.route.last == nil ? nil : ShioriOPDSMenuActions(
            isWorking: session.isWorking,
            refresh: session.refresh,
            showLibraryUpdates: session.canSearchLibrary ? { showsLibraryUpdates = true } : nil,
            showIngest: canWrite ? { showsIngestSheet = true } : nil,
            disconnect: {
                ShioriIngestController.reset(for: session)
                session.disconnect(using: servers)
            }
        ))
    }

    private var opdsDialogModifier: OPDSDialogPresentations {
        OPDSDialogPresentations(
            session: session,
            shelf: shelf,
            servers: servers,
            grouping: $grouping,
            dissolving: $dissolving,
            removingServer: $removingServer,
            showsIngestSheet: $showsIngestSheet,
            stagedIngestURLs: $stagedIngestURLs,
            showsLibraryUpdates: $showsLibraryUpdates,
            editingCategorySeriesID: $editingCategorySeriesID,
            editingCategoryDraft: $editingCategoryDraft,
            openingDownloadError: $openingDownloadError,
            pendingDelete: $pendingDelete
        )
    }

    private var connectionForm: some View {
        let hasSavedPassword = servers.servers.contains(where: session.canUsePassword(from:))
        return ScrollView {
            VStack(alignment: .leading, spacing: 18) {
                if servers.loadFailed {
                    Label("无法读取已保存的服务器。仍可临时连接。", systemImage: "exclamationmark.circle")
                        .foregroundStyle(.secondary)
                } else if !servers.servers.isEmpty {
                    savedServers
                }
                Form {
                    TextField("目录地址", text: $session.address, prompt: Text("https://example.org/opds/index.xml"))
                    OPDSLoginFields(session: session, hasSavedSecret: hasSavedPassword)
                    if session.canSaveInputAddress, !servers.loadFailed {
                        Toggle("保存服务器", isOn: $session.savesServer)
                        if session.savesServer {
                            TextField("显示名称", text: $session.serverName, prompt: Text("留空则使用目录名称"))
                            Toggle("将\(session.authentication.secretLabel)存入 macOS 钥匙串", isOn: $session.remembersPassword)
                                .disabled(!session.usesSecret)
                        }
                    } else if !session.canSaveInputAddress {
                        Text("含查询参数的地址可能带有令牌，只临时连接，不保存地址或凭据。")
                            .font(.callout)
                            .foregroundStyle(.secondary)
                    }
                    Text("支持 OPDS 1.x。登录凭据仅存入本机钥匙串。")
                        .font(.callout)
                        .foregroundStyle(.secondary)
                    Button {
                        session.connect(using: servers)
                    } label: {
                        Label("连接", systemImage: "link")
                            .shioriMacGlassPill(.prominent)
                    }
                    .buttonStyle(.plain)
                    .disabled(session.address.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
                }
            }
            .frame(maxWidth: 520, alignment: .leading)
            .frame(maxWidth: .infinity, alignment: .leading)
        }
        .disabled(session.isWorking || servers.isUpdating)
    }

    private var savedServers: some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack {
                Text("已保存的服务器")
                    .font(.headline)
                    .accessibilityAddTraits(.isHeader)
                Spacer()
                Button(action: session.newServer) {
                    Label("新连接", systemImage: "plus")
                        .shioriMacGlassPill(.regular)
                }
                .buttonStyle(.plain)
            }
            ForEach(servers.servers) { server in
                HStack(spacing: 8) {
                    Button { session.selectServer(server) } label: {
                        HStack(spacing: 8) {
                            Image(systemName: session.selectedServerID == server.id ? "checkmark.circle.fill" : "server.rack")
                                .foregroundStyle(.tint)
                            VStack(alignment: .leading, spacing: 3) {
                                Text(server.name).lineLimit(1)
                                Text(server.subtitle)
                                    .font(.caption)
                                    .foregroundStyle(.secondary)
                                    .lineLimit(1)
                                    .truncationMode(.middle)
                            }
                            Spacer(minLength: 0)
                        }
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .padding(6)
                        .contentShape(Rectangle())
                    }
                    .buttonStyle(.plain)
                    .help("填入服务器地址和账号")
                    Menu {
                        if server.remembersPassword {
                            Button("忘记\(server.mode.secretLabel)", systemImage: "key.slash") { session.forgetServerPassword(server.id, using: servers) }
                        }
                        Button("移除服务器…", systemImage: "trash", role: .destructive) { removingServer = server }
                    } label: {
                        Label("管理服务器", systemImage: "ellipsis.circle")
                            .labelStyle(.iconOnly)
                    }
                    .menuStyle(.borderlessButton)
                    .menuIndicator(.hidden)
                }
                Divider()
            }
        }
    }

    private var navigationTitle: String {
        guard let page = session.route.last else { return "OPDS" }
        return isVolumeDetail(page) ? page.directory?.title ?? page.feed.title : page.feed.title
    }

    private func isVolumeDetail(_ page: OPDSWindowSession.Page) -> Bool {
        guard !page.isCatalogueRoot, let directory = page.directory else { return false }
        if page.feed.seriesID != nil { return true }
        return shelf.index.group(forDirectory: directory.key) != nil || session.route.contains { related in
            !related.isCatalogueRoot && related.directory?.key == directory.key
                && related.feed.entries.contains { !$0.acquisitions.isEmpty }
        }
    }

    private func catalogue(_ page: OPDSWindowSession.Page, client: OPDSClient) -> some View {
        let feed = page.visibleFeed
        return VStack(alignment: .leading, spacing: 0) {
            opdsBreadcrumbBar(feed: feed, total: page.feed.entries.count)
                .padding(.horizontal, 28)
                .padding(.top, 14)
                .padding(.bottom, 10)

            if session.canSearchLibrary {
                shioriServerFilterBar
                    .padding(.horizontal, 28)
                    .padding(.bottom, 10)
            }

            if let directory = page.directory, isVolumeDetail(page) {
                volumes(feed, in: directory, client: client, inferred: session.recognizedSeries != nil || feed.seriesID != nil)
            } else {
                catalogueGrid(feed, client: client)
            }
        }
    }

    private var shioriServerFilterBar: some View {
        ScrollView(.horizontal, showsIndicators: false) {
            GlassEffectContainer(spacing: 8) {
                HStack(spacing: 8) {
                    Button {
                        applyServerFilter(category: selectedCategoryFilter, format: nil)
                    } label: {
                        Text("全部媒体")
                            .shioriMacGlassPill(selectedFormatFilter == nil ? .prominent : .regular)
                    }
                    .buttonStyle(.plain)
                    .disabled(session.isWorking)

                    Button {
                        applyServerFilter(category: selectedCategoryFilter, format: .cbz)
                    } label: {
                        Text("漫画 CBZ")
                            .shioriMacGlassPill(selectedFormatFilter == .cbz ? .prominent : .regular)
                    }
                    .buttonStyle(.plain)
                    .disabled(session.isWorking)

                    Button {
                        applyServerFilter(category: selectedCategoryFilter, format: .epub)
                    } label: {
                        Text("轻小说 EPUB")
                            .shioriMacGlassPill(selectedFormatFilter == .epub ? .prominent : .regular)
                    }
                    .buttonStyle(.plain)
                    .disabled(session.isWorking)

                    if !serverCategories.isEmpty || !selectedCategoryFilter.isEmpty {
                        Divider().frame(height: 18)
                        Button {
                            applyServerFilter(category: "", format: selectedFormatFilter)
                        } label: {
                            Text("全部分类")
                                .shioriMacGlassPill(selectedCategoryFilter.isEmpty ? .tinted : .regular)
                        }
                        .buttonStyle(.plain)
                        .disabled(session.isWorking)

                        ForEach(serverCategories) { cat in
                            Button {
                                applyServerFilter(category: cat.name, format: selectedFormatFilter)
                            } label: {
                                Text("\(cat.name) (\(cat.series))")
                                    .shioriMacGlassPill(selectedCategoryFilter == cat.name ? .prominent : .regular)
                            }
                            .buttonStyle(.plain)
                            .disabled(session.isWorking)
                        }
                    }
                }
            }
        }
    }

    private func applyServerFilter(category: String, format: OPDSAcquisition.Format?) {
        selectedCategoryFilter = category
        selectedFormatFilter = format
        session.searchLibrary(
            librarySearchQuery.trimmingCharacters(in: .whitespacesAndNewlines),
            category: category.isEmpty ? nil : category,
            format: format
        )
    }

    private func submitLibrarySearch() {
        let trimmed = librarySearchQuery.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else {
            clearLibrarySearch()
            return
        }
        session.searchLibrary(
            trimmed,
            category: selectedCategoryFilter.isEmpty ? nil : selectedCategoryFilter,
            format: selectedFormatFilter
        )
    }

    private func clearLibrarySearch() {
        guard activeLibraryQuery != nil else { return }
        librarySearchQuery = ""
        session.searchLibrary(
            "",
            category: selectedCategoryFilter.isEmpty ? nil : selectedCategoryFilter,
            format: selectedFormatFilter
        )
    }

    private func opdsBreadcrumbBar(feed: OPDSCatalogue, total: Int) -> some View {
        let crimson = ShioriMacPalette.crimson(for: colorScheme)
        let crumbs = session.route.map { $0.directory?.title ?? $0.feed.title }
        return HStack(spacing: 12) {
            GlassEffectContainer(spacing: 8) {
                HStack(spacing: 10) {
                    if session.route.count > 1 {
                        Button(action: session.goBack) {
                            Label("返回", systemImage: "chevron.left")
                                .shioriMacGlassPill(.regular)
                        }
                        .buttonStyle(.plain)
                        .keyboardShortcut(.cancelAction)
                        .disabled(session.isWorking)
                    } else if activeLibraryQuery != nil {
                        Button(action: clearLibrarySearch) {
                            Label("全部系列", systemImage: "chevron.left")
                                .shioriMacGlassPill(.regular)
                        }
                        .buttonStyle(.plain)
                        .keyboardShortcut(.cancelAction)
                        .disabled(session.isWorking)
                    }

                    HStack(spacing: 6) {
                        ForEach(Array(crumbs.enumerated()), id: \.offset) { index, crumb in
                            if index > 0 {
                                Image(systemName: "chevron.right")
                                    .font(.caption2.weight(.semibold))
                                    .foregroundStyle(.tertiary)
                            }
                            Text(crumb)
                                .font(ShioriMacGlass.controlFont(weight: index == crumbs.count - 1 ? .semibold : .regular))
                                .foregroundStyle(index == crumbs.count - 1 ? .primary : .secondary)
                                .lineLimit(1)
                        }
                    }

                    if let query = activeLibraryQuery {
                        Button(action: clearLibrarySearch) {
                            HStack(spacing: 6) {
                                Text("搜索：\(query)")
                                Image(systemName: "xmark")
                                    .font(.system(size: 10, weight: .bold))
                            }
                            .shioriMacGlassPill(.tinted)
                        }
                        .buttonStyle(.plain)
                        .disabled(session.isWorking)
                        .help("清除全库搜索，返回全部系列")
                    }

                    ShioriMacGlassTag(
                        text: feed.entries.count == total ? "\(total.formatted()) 项书目" : "匹配 \(feed.entries.count) / \(total) 项",
                        size: .compact
                    )
                    .monospacedDigit()

                    if let client = session.client, client.library != nil, let label = client.access.label {
                        ShioriMacGlassTag(
                            text: label,
                            tone: client.access.canWrite ? .teal : .indigo,
                            size: .compact
                        )
                    }
                }
            }

            Spacer(minLength: 8)

            if let title = session.downloads.lastCompletedTitle {
                let notice = "《\(title)》已在本地书库"
                HStack(spacing: 10) {
                    Label(notice, systemImage: "checkmark.circle.fill")
                        .font(ShioriMacGlass.controlFont(weight: .medium))
                        .foregroundStyle(crimson)
                        .lineLimit(1)
                        .help(notice)
                    Button(action: onShowLocalShelf) {
                        Text("查看本地书库")
                            .shioriMacGlassPill(.prominent)
                    }
                    .buttonStyle(.plain)
                }
            }
        }
        .padding(.horizontal, 14)
        .padding(.vertical, 8)
        .shioriMacGlassPanel(cornerRadius: 16)
    }

    private func catalogueGrid(_ feed: OPDSCatalogue, client: OPDSClient) -> some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 20) {
                if feed.entries.isEmpty {
                    if canWrite, activeLibraryQuery == nil {
                        ContentUnavailableView {
                            Label(session.route.last?.emptyMessage ?? "此目录没有书目", systemImage: "books.vertical")
                        } description: {
                            Text("可从本地选择 CBZ 漫画进行预检、登记，并在服务端核验后发布到此书库。")
                        } actions: {
                            Button {
                                showsIngestSheet = true
                            } label: {
                                Label("入库 CBZ…", systemImage: "doc.badge.plus")
                                    .shioriMacGlassPill(.prominent)
                            }
                            .buttonStyle(.plain)
                            .disabled(session.isWorking)
                        }
                        .frame(maxWidth: .infinity)
                        .padding(.top, 48)
                    } else {
                        ContentUnavailableView(session.route.last?.emptyMessage ?? "此目录没有书目", systemImage: "books.vertical")
                            .frame(maxWidth: .infinity)
                            .padding(.top, 48)
                    }
                } else {
                    LazyVGrid(columns: columns, alignment: .leading, spacing: ShioriMacPosterGrid.rowSpacing) {
                        ForEach(Array(feed.entries.enumerated()), id: \.offset) { _, entry in
                            card(entry, client: client).id(entry)
                        }
                    }
                }
                if let next = feed.next {
                    nextPage(next)
                        .frame(maxWidth: .infinity, alignment: .leading)
                }
            }
            .padding(.horizontal, 28)
            .padding(.top, 8)
            .padding(.bottom, 32)
        }
    }

    private struct VolumeRow: Identifiable {
        let id: Int
        let entry: OPDSCatalogue.Entry
        let number: Int?
        var title: String { number.map { "卷 \($0.formatted())" } ?? entry.title }
    }

    @ViewBuilder
    private func volumes(_ feed: OPDSCatalogue, in directory: OPDSDirectoryIdentity, client: OPDSClient, inferred: Bool) -> some View {
        let rows = feed.entries.enumerated().map { index, entry in
            VolumeRow(id: index, entry: entry,
                      number: entry.acquisitions.isEmpty ? nil : LocalComicVolumeTitle.number(in: entry.title, work: directory.title))
        }
        let numbered = rows.filter { $0.number != nil }.sorted { lhs, rhs in
            let first = lhs.number ?? 0
            let second = rhs.number ?? 0
            return first == second ? lhs.id < rhs.id : first < second
        }
        let others = rows.filter { $0.number == nil }
        let primary = inferred ? numbered : numbered + others
        let secondary = inferred ? others : []
        let gapAnalysis: ShioriMissingVolumes.Analysis = !feed.missingVolumes.isEmpty
            ? .init(missing: feed.missingVolumes, hasUnnumbered: feed.hasUnnumberedVolumes)
            : ShioriMissingVolumes.analyze(volumeNumbers: rows.map(\.number))
        let undownloadedBatch = batchDownloadCandidates(in: feed)
        let header = VStack(alignment: .leading, spacing: 10) {
            volumeHeader(in: directory, client: client)
            if feed.seriesID != nil || !gapAnalysis.isEmpty || feed.seriesCategory != nil || !undownloadedBatch.isEmpty {
                GlassEffectContainer(spacing: 8) {
                    HStack(spacing: 8) {
                        if !undownloadedBatch.isEmpty {
                            Button {
                                enqueueBatchDownloads(undownloadedBatch)
                            } label: {
                                Label("下载本页未下载（\(undownloadedBatch.count) 册）", systemImage: "arrow.down.to.line")
                                    .shioriMacGlassPill(.prominent)
                            }
                            .buttonStyle(.plain)
                            .disabled(session.isWorking)
                            .help("将当前目录尚未下载的卷按顺序加入下载队列")
                        }
                        if let cat = feed.seriesCategory, !cat.isEmpty {
                            Text("分类：\(cat)")
                                .shioriMacGlassPill(.tinted)
                        }
                        if let sid = feed.seriesID, canWrite {
                            Button {
                                editingCategoryDraft = feed.seriesCategory ?? ""
                                editingCategorySeriesID = sid
                            } label: {
                                Label(feed.seriesCategory == nil ? "设置分类…" : "修改分类…", systemImage: "tag")
                                    .shioriMacGlassPill(.regular)
                            }
                            .buttonStyle(.plain)
                            .disabled(session.isWorking)

                            Button {
                                pendingDelete = ShioriDeleteTarget(kind: .series(seriesID: sid), title: directory.title)
                            } label: {
                                Label("删除系列…", systemImage: "trash")
                                    .shioriMacGlassPill(.regular)
                            }
                            .buttonStyle(.plain)
                            .disabled(session.isWorking)
                        }
                        if let missingSummary = gapAnalysis.summaryText {
                            Label(missingSummary, systemImage: "exclamationmark.triangle")
                                .shioriMacGlassPill(.tinted)
                        }
                    }
                }
            }
        }
        if volumeLayout == .cards {
            ScrollView {
                VStack(alignment: .leading, spacing: 18) {
                    header
                    if rows.isEmpty {
                        Text(session.route.last?.emptyMessage ?? "此目录没有书目").foregroundStyle(.secondary)
                            .frame(maxWidth: .infinity, alignment: .leading)
                    } else {
                        LazyVGrid(columns: columns, alignment: .leading, spacing: ShioriMacPosterGrid.rowSpacing) {
                            ForEach(primary) { row in card(row.entry, client: client, title: row.title).id(row.entry) }
                            if !secondary.isEmpty {
                                Section("其他条目") {
                                    ForEach(secondary) { row in card(row.entry, client: client, title: row.title).id(row.entry) }
                                }
                            }
                        }
                    }
                    if let next = feed.next { nextPage(next).frame(maxWidth: .infinity, alignment: .leading) }
                }
                .padding(.horizontal, 28)
                .padding(.top, 8)
                .padding(.bottom, 32)
            }
        } else {
            List {
                Section { header }
                if rows.isEmpty {
                    Text(session.route.last?.emptyMessage ?? "此目录没有书目").foregroundStyle(.secondary)
                }
                if !primary.isEmpty {
                    let count = primary.filter { $0.entry.archive != nil }.count
                    let heading = feed.next == nil && count == primary.count ? "\(count.formatted()) 册" : "卷册"
                    Section(heading) {
                        ForEach(primary) { row in volumeRow(row.entry, title: row.title) }
                    }
                }
                if !secondary.isEmpty {
                    Section("其他条目") {
                        ForEach(secondary) { row in volumeRow(row.entry, title: row.title) }
                    }
                }
                if let next = feed.next { nextPage(next) }
            }
            .listStyle(.inset)
        }
    }

    private func volumeHeader(in directory: OPDSDirectoryIdentity, client: OPDSClient) -> some View {
        let books = session.route.filter { !$0.isCatalogueRoot && $0.directory?.key == directory.key }
            .flatMap { $0.feed.entries }.filter { !$0.acquisitions.isEmpty }
        let numbered = books.compactMap { book in
            LocalComicVolumeTitle.number(in: book.title, work: directory.title).map { (book, $0) }
        }
        let cover = numbered.first { $0.1 == 1 }?.0 ?? numbered.min { $0.1 < $1.1 }?.0 ?? books.first
        return ComicVolumeDetailsHeader(title: directory.title, source: "OPDS", sourceIcon: "externaldrive.connected.to.line.below") {
            if let cover {
                OPDSCoverArtwork(entry: cover, client: client, standalone: true)
                    .id(cover)
            } else {
                CommunityMangaCover(cover: nil)
            }
        }
    }

    private func nextPage(_ next: URL) -> some View {
        Button {
            session.browseNext(next)
        } label: {
            Label("下一页", systemImage: "chevron.right")
                .shioriMacGlassPill(.regular)
        }
        .buttonStyle(.plain)
        .disabled(session.isWorking)
    }

    private func volumeRow(_ entry: OPDSCatalogue.Entry, title: String) -> some View {
        HStack(spacing: 10) {
            if let directory = entry.directory {
                Button { session.browseDirectory(directory, title: entry.title) } label: {
                    Label(title, systemImage: "folder")
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .disabled(session.isWorking)
            } else {
                Text(title).lineLimit(2)
                Spacer(minLength: 8)
            }
            VStack(alignment: .leading, spacing: 3) { downloadControls(for: entry) }
        }
        .padding(.vertical, 3)
        .listRowSeparator(.visible, edges: .bottom)
        .help(entry.title)
        .contextMenu {
            deleteContextMenuButton(for: entry)
        }
    }

    private func deleteTarget(for entry: OPDSCatalogue.Entry) -> ShioriDeleteTarget? {
        guard canWrite, let library = session.client?.library else { return nil }
        if let directory = entry.directory, let sid = library.seriesID(from: directory) {
            return ShioriDeleteTarget(kind: .series(seriesID: sid), title: entry.title)
        }
        if let bid = entry.acquisitions.first?.edition?.id
            ?? entry.acquisitions.first.flatMap({ library.bookID(from: $0.url) }) {
            return ShioriDeleteTarget(kind: .book(bookID: bid), title: entry.title)
        }
        return nil
    }

    @ViewBuilder
    private func deleteContextMenuButton(for entry: OPDSCatalogue.Entry) -> some View {
        if let target = deleteTarget(for: entry) {
            Button(target.isSeries ? "从云端书库删除整个系列…" : "从云端书库删除此卷…", systemImage: "trash", role: .destructive) {
                pendingDelete = target
            }
            .disabled(session.isWorking)
        }
    }

    private func isDownloaded(_ entry: OPDSCatalogue.Entry) -> Bool {
        entry.acquisitions.contains { acquisition in
            guard let key = session.acquisitionKey(for: acquisition) else { return false }
            if case .complete = session.downloads.state(for: key, shelf: shelf) { return true }
            return false
        }
    }

    private func card(_ entry: OPDSCatalogue.Entry, client: OPDSClient, title: String? = nil) -> some View {
        let title = title ?? entry.title
        let downloaded = isDownloaded(entry)
        return VStack(alignment: .leading, spacing: 8) {
            if let directory = entry.directory {
                OPDSPosterTile(
                    entry: entry,
                    client: client,
                    title: title,
                    isDirectory: true,
                    isDownloaded: downloaded,
                    disabled: session.isWorking
                ) {
                    session.browseDirectory(directory, title: entry.title)
                }
            } else {
                OPDSPosterTile(
                    entry: entry,
                    client: client,
                    title: title,
                    isDirectory: false,
                    isDownloaded: downloaded,
                    disabled: false,
                    action: nil
                )
            }
            if !entry.acquisitions.isEmpty || entry.directory == nil {
                downloadControls(for: entry)
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .contextMenu {
            deleteContextMenuButton(for: entry)
        }
    }

    private var downloadQueueMenu: some View {
        let queue = session.downloads
        return Menu {
            if let active = queue.active {
                Section("当前下载") {
                    Text("\(active.title) · \(active.acquisition.format.label)")
                    Button("取消当前下载", systemImage: "xmark") { queue.cancel(active.id) }
                        .disabled(queue.isCancelling)
                }
            }
            if !queue.pending.isEmpty {
                Section("排队中（\(queue.pending.count.formatted())）") {
                    ForEach(queue.pending) { job in
                        Button("取消《\(job.title)》的 \(job.acquisition.format.label)", systemImage: "xmark") { queue.cancel(job.id) }
                    }
                }
            }
            if !queue.failures.isEmpty {
                Section("下载失败") {
                    ForEach(queue.failures) { failure in
                        Button("重试《\(failure.job.title)》的 \(failure.job.acquisition.format.label)", systemImage: "arrow.clockwise") {
                            session.retryDownload(failure.id, into: shelf)
                        }
                        .help(failure.reason)
                    }
                }
            }
        } label: {
            Label("下载队列 \(queue.scheduledCount.formatted())", systemImage: queue.failures.isEmpty ? "arrow.down.circle" : "exclamationmark.circle")
        }
        .menuStyle(.borderlessButton)
        .help("查看、取消或重试当前 OPDS 窗口的下载")
    }

    @ViewBuilder
    private func downloadControls(for entry: OPDSCatalogue.Entry) -> some View {
        if !entry.acquisitions.isEmpty {
            ForEach(entry.acquisitions, id: \.self) { acquisition in
                downloadControl(acquisition, title: entry.title)
            }
        } else if entry.directory == nil {
            Text("未提供可下载的 CBZ 或 EPUB")
                .font(.caption)
                .foregroundStyle(.secondary)
        }
    }

    private func downloadControl(_ acquisition: OPDSAcquisition, title: String) -> some View {
        let state = session.acquisitionKey(for: acquisition).map { session.downloads.state(for: $0, shelf: shelf) } ?? .available
        return Group {
            switch state {
            case .waiting(let job):
                queueStatus("排队中", symbol: "clock", job: job)
            case .active(let job):
                queueStatus("下载中", symbol: nil, job: job)
            case .cancelling:
                Label("正在取消", systemImage: "xmark.circle")
                    .font(.caption)
                    .foregroundStyle(.secondary)
            case .complete:
                HStack(spacing: 6) {
                    Button {
                        openDownloadedAcquisition(acquisition)
                    } label: {
                        Label("阅读", systemImage: "book.fill")
                            .shioriMacGlassPill(.prominent)
                    }
                    .buttonStyle(.plain)
                    .help("直接在阅读器中打开《\(title)》")

                    downloadButton(acquisition, title: title, downloaded: true)
                    ShioriProgressButton(session: session, shelf: shelf, acquisition: acquisition, title: title)
                }
            case .failed(let failure, let downloaded):
                downloadButton(acquisition, title: title, downloaded: downloaded, failure: failure.reason)
            case .available:
                downloadButton(acquisition, title: title, downloaded: false)
            }
        }
        .frame(minHeight: 24, alignment: .leading)
    }

    private func queueStatus(_ status: String, symbol: String?, job: OPDSDownloadQueue.Job) -> some View {
        HStack(spacing: 6) {
            if let symbol {
                Image(systemName: symbol)
                    .font(ShioriMacGlass.controlFont(weight: .medium))
            } else {
                ProgressView().controlSize(.small)
            }
            Text(status)
                .font(ShioriMacGlass.controlFont(weight: .medium))
                .lineLimit(1)
            Button {
                session.downloads.cancel(job.id)
            } label: {
                Image(systemName: "xmark")
                    .shioriMacGlassCircle()
            }
            .buttonStyle(.plain)
            .accessibilityLabel("取消《\(job.title)》的 \(job.acquisition.format.label) 下载")
            .help("取消《\(job.title)》的 \(job.acquisition.format.label) 下载")
        }
    }

    private func downloadButton(_ acquisition: OPDSAcquisition, title: String, downloaded: Bool, failure: String? = nil) -> some View {
        let format = acquisition.format.label
        return HStack(spacing: 6) {
            if downloaded {
                Image(systemName: "checkmark.circle.fill")
                    .font(ShioriMacGlass.controlFont(weight: .medium))
                    .foregroundStyle(.tint)
                    .accessibilityLabel("已下载")
                    .help(failure.map { "旧副本仍可用：\($0)" } ?? "已下载到本地书库")
            }
            Button {
                session.download(acquisition, title: title, into: shelf)
            } label: {
                Label(
                    failure != nil ? "重试 \(format)" : downloaded ? "重新下载 \(format)" : "下载 \(format)",
                    systemImage: downloaded || failure != nil ? "arrow.clockwise" : "arrow.down.circle"
                )
                .shioriMacGlassPill(.regular)
            }
            .buttonStyle(.plain)
            .help(failure ?? (downloaded ? "重新下载《\(title)》，成功后替换本地副本" : "下载《\(title)》到本地书库"))
        }
    }

    private func batchDownloadCandidates(in feed: OPDSCatalogue) -> [(acquisition: OPDSAcquisition, title: String)] {
        feed.entries.compactMap { entry in
            guard let acquisition = entry.acquisitions.first,
                  let key = session.acquisitionKey(for: acquisition) else { return nil }
            switch session.downloads.state(for: key, shelf: shelf) {
            case .available, .failed(_, false):
                return (acquisition, entry.title)
            default:
                return nil
            }
        }
    }

    private func enqueueBatchDownloads(_ items: [(acquisition: OPDSAcquisition, title: String)]) {
        for item in items {
            session.download(item.acquisition, title: item.title, into: shelf)
        }
    }

    private func openDownloadedAcquisition(_ acquisition: OPDSAcquisition) {
        guard let key = session.acquisitionKey(for: acquisition),
              let entry = shelf.index.opdsDownload(for: key) else {
            openingDownloadError = "本地书库中未找到已下载副本，请重新下载。"
            return
        }
        Task { @MainActor in
            do {
                let doc = try await shelf.loadDocument(for: entry)
                reader.openLocal(doc, shelfID: entry.id)
            } catch {
                openingDownloadError = "无法打开本地文件：\(error.localizedDescription)"
            }
        }
    }

}

private struct OPDSDialogPresentations: ViewModifier {
    @Bindable var session: OPDSWindowSession
    @ObservedObject var shelf: LocalComicShelf
    @ObservedObject var servers: OPDSServerStore
    @Binding var grouping: OPDSDirectoryIdentity?
    @Binding var dissolving: LocalComicShelfIndex.Group?
    @Binding var removingServer: OPDSSavedServer?
    @Binding var showsIngestSheet: Bool
    @Binding var stagedIngestURLs: [URL]
    @Binding var showsLibraryUpdates: Bool
    @Binding var editingCategorySeriesID: String?
    @Binding var editingCategoryDraft: String
    @Binding var openingDownloadError: String?
    @Binding var pendingDelete: ShioriDeleteTarget?

    func body(content: Content) -> some View {
        content
            .alert("按 OPDS 目录归组？", isPresented: Binding(get: { grouping != nil }, set: { if !$0 { grouping = nil } }), presenting: grouping) { directory in
                Button("归为一组") { session.group(directory, into: shelf) }
                Button("取消", role: .cancel) { }
            } message: { directory in
                Text("「\(directory.title)」中已记录来源且未分组的卷，以及后续从此目录下载的卷，会在本地书库合为一张卡片。已手动归组的卷不变。")
            }
            .confirmationDialog("解散 OPDS 归组？", isPresented: Binding(get: { dissolving != nil }, set: { if !$0 { dissolving = nil } }), presenting: dissolving) { group in
                Button("解散归组", role: .destructive) { session.dissolve(group, in: shelf) }
                Button("取消", role: .cancel) { }
            } message: { _ in
                Text("此目录后续下载将不再自动归组。已下载的各卷会回到本地书库，文件和页码不变。")
            }
            .confirmationDialog("移除已保存的服务器？", isPresented: Binding(
                get: { removingServer != nil }, set: { if !$0 { removingServer = nil } }
            ), presenting: removingServer) { server in
                Button("移除服务器", role: .destructive) { session.removeServer(server.id, using: servers) }
                Button("取消", role: .cancel) { }
            } message: { server in
                Text("「\(server.name)」和保存的凭据会被移除，已下载漫画和阅读进度不变。")
            }
            .sheet(isPresented: $showsIngestSheet, onDismiss: { stagedIngestURLs = [] }) {
                if let client = session.client, let library = client.library, let store = ShioriIngestStore(library: library) {
                    let controller = ShioriIngestController.controller(for: session, client: client, store: store)
                    ShioriIngestSheet(controller: controller, pendingURLs: $stagedIngestURLs)
                }
            }
            .sheet(isPresented: $showsLibraryUpdates) {
                if let client = session.client, let library = client.library, let bookmark = ShioriUpdateBookmark(library: library) {
                    ShioriUpdatesView(session: session, client: client, bookmark: bookmark)
                }
            }
            .sheet(item: $pendingDelete) { target in
                ShioriDeleteConfirmSheet(target: target) { deleteFile in
                    switch target.kind {
                    case .book(let bookID):
                        session.deleteBook(bookID: bookID, deleteFile: deleteFile)
                    case .series(let seriesID):
                        session.deleteSeries(seriesID: seriesID, deleteFile: deleteFile)
                    }
                }
            }
            .alert("设置系列分类", isPresented: Binding(
                get: { editingCategorySeriesID != nil },
                set: { if !$0 { editingCategorySeriesID = nil } }
            )) {
                TextField("分类名称（留空则清除分类）", text: $editingCategoryDraft)
                Button("保存") {
                    if let sid = editingCategorySeriesID {
                        session.saveCategory(editingCategoryDraft, for: sid)
                        editingCategorySeriesID = nil
                    }
                }
                .disabled(session.isWorking || session.client?.access.canWrite != true)
                Button("取消", role: .cancel) { editingCategorySeriesID = nil }
            } message: {
                Text("分类保存在 Shiori Server 数据库中，不会修改网盘文件路径，也不会影响旧 OPDS 客户端。")
            }
            .alert("无法打开已下载书籍", isPresented: Binding(
                get: { openingDownloadError != nil },
                set: { if !$0 { openingDownloadError = nil } }
            )) {
                Button("好") { openingDownloadError = nil }
            } message: {
                Text(openingDownloadError ?? "")
            }
    }
}

private struct OPDSMacToolbarSearch: ViewModifier {
    @Bindable var session: OPDSWindowSession
    @Binding var librarySearchQuery: String
    let onSubmitLibrarySearch: () -> Void
    let onClearLibrarySearch: () -> Void

    func body(content: Content) -> some View {
        if session.canSearchLibrary {
            content
                .searchable(text: $librarySearchQuery, placement: .toolbar, prompt: "全库搜索系列")
                .onSubmit(of: .search, onSubmitLibrarySearch)
                .onChange(of: librarySearchQuery) { _, newValue in
                    if newValue.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                        onClearLibrarySearch()
                    }
                }
        } else {
            content
                .searchable(text: $session.searchText, placement: .toolbar, prompt: "搜索本页书目")
        }
    }
}

private struct OPDSPosterTile: View {
    let entry: OPDSCatalogue.Entry
    let client: OPDSClient
    let title: String
    let isDirectory: Bool
    let isDownloaded: Bool
    let disabled: Bool
    let action: (() -> Void)?

    @State private var image: CGImage?
    @State private var preview: OPDSDirectoryPreview?
    @State private var isHovered = false

    var body: some View {
        let folder = preview ?? client.cachedPreview(for: entry)
        let backBooks = isDirectory ? (folder?.backgroundBooks ?? 0) : 0
        let stackDepth = isDirectory ? max(1, min(backBooks, 2)) : 0
        let badgeText = isDirectory ? (folder?.stackLabel ?? "目录") : nil
        let isStack = backBooks > 0
        let tagText: String = if isDirectory {
            if let category = entry.category {
                entry.mediaFormat == .epub ? "小说 · \(category)" : category
            } else if entry.mediaFormat == .epub {
                "轻小说系列"
            } else {
                isStack ? "多册合集" : "目录"
            }
        } else if let format = entry.acquisitions.first?.format {
            if format == .epub, let chars = entry.characters {
                "EPUB · \((chars / 1000).formatted())k字"
            } else {
                format.label
            }
        } else {
            "书目"
        }
        let tagTone: ShioriMacPalette.SourceTone? = if isDirectory {
            isStack ? .amber : .indigo
        } else if !entry.acquisitions.isEmpty {
            .teal
        } else {
            nil
        }

        let cardBody = ShioriMacPosterCard(
            title: title,
            tagText: tagText,
            tagTone: tagTone,
            stackDepth: stackDepth,
            reservesStackSpace: true,
            isHovered: action != nil && isHovered,
            artwork: {
                let shape = RoundedRectangle(cornerRadius: 0)
                shape
                    .fill(.quaternary)
                    .aspectRatio(2.0 / 3.0, contentMode: .fit)
                    .overlay {
                        if let cover = image ?? client.cachedCover(for: entry) {
                            GeometryReader { geometry in
                                Image(decorative: cover, scale: 1)
                                    .resizable()
                                    .scaledToFill()
                                    .frame(width: geometry.size.width, height: geometry.size.height)
                            }
                        } else {
                            Image(systemName: !isDirectory ? "book.closed" : isStack ? "books.vertical" : "folder")
                                .font(.largeTitle)
                                .foregroundStyle(.secondary)
                        }
                    }
                    .clipShape(shape)
            },
            topTrailingBadges: {
                let missingBadge = ShioriMissingVolumes.Analysis(missing: entry.missingVolumes, hasUnnumbered: false).compactBadgeText
                if isDownloaded || badgeText != nil || missingBadge != nil {
                    HStack(spacing: 5) {
                        if let missingBadge {
                            ShioriMacCornerBadge(text: missingBadge, style: .crimson)
                        }
                        if isDownloaded {
                            ShioriMacCornerBadge(text: "已入库", style: .crimson)
                        }
                        if let badgeText {
                            ShioriMacCornerBadge(
                                text: badgeText,
                                systemImage: isStack ? "books.vertical" : "folder",
                                style: .darkGlass
                            )
                        }
                    }
                }
            },
            footerAccessory: {
                if isDirectory {
                    ShioriMacActionCircle(systemImage: "chevron.right", fontSize: 9.5, isHovered: isHovered)
                } else if isDownloaded {
                    ShioriMacActionCircle(systemImage: "checkmark", fontSize: 9.5, isHovered: false)
                }
            }
        )
        .task(id: entry) {
            await client.loadCard(for: entry) { preview, image in
                self.preview = preview
                self.image = image
            }
        }

        if let action {
            Button(action: action) {
                cardBody
            }
            .buttonStyle(.plain)
            .disabled(disabled)
            .onHover { isHovered = $0 }
            .help("打开目录：\(entry.title)")
        } else {
            cardBody
        }
    }
}

private struct OPDSCoverArtwork: View {
    let entry: OPDSCatalogue.Entry
    let client: OPDSClient
    var standalone = false
    @State private var image: CGImage?
    @State private var preview: OPDSDirectoryPreview?

    private var shape: RoundedRectangle { RoundedRectangle(cornerRadius: 10, style: .continuous) }

    var body: some View {
        shape
            .fill(.quaternary)
            .aspectRatio(2.0 / 3.0, contentMode: .fit)
            .overlay {
                if let image = image ?? client.cachedCover(for: entry) {
                    GeometryReader { geometry in
                        Image(decorative: image, scale: 1)
                            .resizable()
                            .scaledToFill()
                            .frame(width: geometry.size.width, height: geometry.size.height)
                    }
                } else {
                    Image(systemName: entry.directory == nil ? "book.closed" : "books.vertical")
                        .font(.largeTitle)
                        .foregroundStyle(.secondary)
                }
            }
            .clipShape(shape)
            .task(id: entry) {
                await client.loadCard(for: entry) { preview, image in
                    self.preview = preview
                    self.image = image
                }
            }
    }
}
