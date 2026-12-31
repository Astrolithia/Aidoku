import AidokuMacRunner
import SwiftUI

struct MobileOPDSView: View {
    var isActive: Bool = true
    @Environment(MobileReaderPresentation.self) private var readerPresentation
    @EnvironmentObject private var opdsServers: OPDSServerStore
    @EnvironmentObject private var localShelf: LocalComicShelf

    @State private var session = OPDSWindowSession()
    @State private var showsLibraryUpdates = false
    @State private var serverCategories: [ShioriServerLibrary.CategoryItem] = []

    @State private var openReaderError: String?
    @State private var selectedCategoryFilter = ""
    @State private var selectedFormatFilter: OPDSAcquisition.Format?
    @State private var editingCategorySeriesID: String?
    @State private var editingCategoryDraft = ""
    @State private var pendingDelete: ShioriDeleteTarget?
    @AppStorage("mobile.opds.gridMode") private var prefersGrid = true

    var body: some View {
        Group {
            if session.client != nil, let currentPage = session.route.last {
                catalogueView(page: currentPage)
            } else {
                connectionView
            }
        }
        .onChange(of: session.client.map(ObjectIdentifier.init)) { _, _ in
            serverCategories = []
            selectedCategoryFilter = ""
            selectedFormatFilter = nil
            editingCategorySeriesID = nil
            pendingDelete = nil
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
        .alert("无法打开书籍", isPresented: Binding(
            get: { openReaderError != nil },
            set: { if !$0 { openReaderError = nil } }
        )) {
            Button("好", role: .cancel) { openReaderError = nil }
        } message: {
            Text(openReaderError ?? "")
        }
        .alert("设置系列分类", isPresented: Binding(
            get: { editingCategorySeriesID != nil },
            set: { if !$0 { editingCategorySeriesID = nil } }
        )) {
            TextField("分类名称（留空则清除）", text: $editingCategoryDraft)
            Button("保存") {
                if let sid = editingCategorySeriesID {
                    session.saveCategory(editingCategoryDraft, for: sid)
                    editingCategorySeriesID = nil
                }
            }
            .disabled(session.isWorking || session.client?.access.canWrite != true)
            Button("取消", role: .cancel) { editingCategorySeriesID = nil }
        } message: {
            Text("分类保存在 Shiori Server 中，不会影响网盘原路径或旧版 OPDS 客户端。")
        }
    }

    private var connectionView: some View {
        Form {
            if !opdsServers.servers.isEmpty {
                Section("已保存的 OPDS / Shiori Server") {
                    ForEach(opdsServers.servers) { server in
                        Button {
                            session.selectServer(server)
                        } label: {
                            HStack {
                                VStack(alignment: .leading, spacing: 3) {
                                    Text(server.name)
                                        .font(.headline)
                                        .foregroundStyle(.primary)
                                    Text(server.subtitle)
                                        .font(.caption)
                                        .foregroundStyle(.secondary)
                                        .lineLimit(1)
                                }
                                Spacer()
                                if session.selectedServerID == server.id {
                                    Image(systemName: "checkmark.circle.fill")
                                        .foregroundStyle(.tint)
                                }
                            }
                        }
                        .swipeActions(edge: .trailing, allowsFullSwipe: false) {
                            Button("删除", role: .destructive) {
                                session.removeServer(server.id, using: opdsServers)
                            }
                            if server.remembersPassword {
                                Button("忘记\(server.mode.secretLabel)") {
                                    session.forgetServerPassword(server.id, using: opdsServers)
                                }
                                .tint(.orange)
                            }
                        }
                    }

                    if let previous = opdsServers.previousServer, previous.remembersPassword || (previous.mode == .standard && previous.username.isEmpty) {
                        Button("快速连接上次服务器：\(previous.name)", systemImage: "bolt.fill") {
                            session.selectServer(previous)
                            session.connect(using: opdsServers, restoring: true)
                        }
                        .disabled(session.isWorking)
                    }
                }
            }

            Section("连接配置") {
                TextField("目录地址（https://…/opds/index.xml 或 /api/v1）", text: $session.address)
                    .textInputAutocapitalization(.never)
                    .autocorrectionDisabled()
                    .keyboardType(.URL)
                TextField("显示名称（可选）", text: $session.serverName)
                OPDSLoginFields(session: session, hasSavedSecret: opdsServers.servers.contains(where: session.canUsePassword(from:)))

                if session.canSaveInputAddress && !opdsServers.loadFailed {
                    Toggle("保存此服务器", isOn: $session.savesServer)
                    if session.savesServer && session.usesSecret {
                        Toggle("将\(session.authentication.secretLabel)存入钥匙串", isOn: $session.remembersPassword)
                    }
                } else {
                    Text(opdsServers.loadFailed ? "无法读取已保存的服务器，仅临时连接。" : "含查询参数的地址仅临时连接，不保存地址或凭据。")
                        .font(.footnote)
                        .foregroundStyle(.secondary)
                }

                Button {
                    session.connect(using: opdsServers)
                } label: {
                    HStack {
                        Spacer()
                        if session.isWorking {
                            ProgressView()
                        } else {
                            Text("连接书库目录")
                                .fontWeight(.semibold)
                        }
                        Spacer()
                    }
                }
                .buttonStyle(.glassProminent)
                .disabled(session.isWorking || session.address.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
            }
            .disabled(session.isWorking || opdsServers.isUpdating)

            if let status = session.status {
                Section {
                    HStack(spacing: 8) {
                        ProgressView()
                        Text(status)
                            .font(.footnote)
                            .foregroundStyle(.secondary)
                    }
                }
            }

            if let failure = session.failure {
                Section {
                    Text(failure)
                        .font(.footnote)
                        .foregroundStyle(.red)
                }
            }
        }
        .scrollContentBackground(.hidden)
        .background(ShioriTheme.canvas)
    }

    private func catalogueView(page: OPDSWindowSession.Page) -> some View {
        let feed = page.visibleFeed
        let gapSummary: String? = {
            if !feed.missingVolumes.isEmpty {
                return ShioriMissingVolumes.Analysis(missing: feed.missingVolumes, hasUnnumbered: feed.hasUnnumberedVolumes).summaryText
            }
            guard !page.isCatalogueRoot, let dir = page.directory else { return nil }
            let titles = feed.entries.filter { !$0.acquisitions.isEmpty }.map(\.title)
            return ShioriMissingVolumes.analyze(titles: titles, seriesTitle: dir.title).summaryText
        }()

        return GeometryReader { proxy in
            ScrollView {
                VStack(alignment: .leading, spacing: 14) {
                    headerControlsBar(feed: feed, gapSummary: gapSummary)
                        .padding(.horizontal, 16)

                    if session.canSearchLibrary {
                        ShioriSeriesSearch(session: session)
                            .padding(.horizontal, 16)
                        serverFilterChips
                    }

                    if session.downloads.active != nil || !session.downloads.pending.isEmpty || !session.downloads.failures.isEmpty {
                        opdsQueueCard
                            .padding(.horizontal, 16)
                    }

                    if let failure = session.failure {
                        Label(failure, systemImage: "exclamationmark.triangle")
                            .font(.footnote)
                            .foregroundStyle(.red)
                            .padding(.horizontal, 16)
                    }

                    if feed.entries.isEmpty {
                        ContentUnavailableView(page.emptyMessage, systemImage: "books.vertical")
                            .padding(.top, 36)
                    } else if prefersGrid {
                        LazyVGrid(columns: ShioriTheme.evenShelfColumns(for: proxy.size.width), spacing: 18) {
                            ForEach(Array(feed.entries.enumerated()), id: \.offset) { _, entry in
                                opdsGridTile(entry).id(entry)
                            }
                        }
                        .padding(.horizontal, 16)
                    } else {
                        LazyVStack(spacing: 10) {
                            ForEach(Array(feed.entries.enumerated()), id: \.offset) { _, entry in
                                opdsEntryRow(entry)
                                    .padding(12)
                                    .background(.regularMaterial, in: RoundedRectangle(cornerRadius: 14, style: .continuous))
                                    .id(entry)
                            }
                        }
                        .padding(.horizontal, 16)
                    }

                    if let nextURL = page.feed.next {
                        HStack {
                            Spacer()
                            Button {
                                session.browseNext(nextURL)
                            } label: {
                                if session.isWorking {
                                    ProgressView()
                                } else {
                                    Label("加载下一页", systemImage: "chevron.down")
                                }
                            }
                            .buttonStyle(.glass)
                            .disabled(session.isWorking)
                            Spacer()
                        }
                        .padding(.top, 8)
                    }
                }
                .padding(.top, 8)
                .padding(.bottom, 28)
            }
            .background(ShioriTheme.canvas)
            .modifier(MobileOPDSActiveSearchModifier(isActive: isActive, session: session))
            .refreshable { await session.pullToRefresh() }
            .task(id: page.id) {
                if let client = session.client, client.library != nil {
                    await session.refreshAccess(for: page, client: client)
                    guard !Task.isCancelled, session.client === client else { return }
                    if let cats = try? await client.fetchCategories(), !Task.isCancelled, session.client === client {
                        serverCategories = cats
                    }
                } else {
                    serverCategories = []
                }
            }
        }
    }

    @ViewBuilder
    private func headerControlsBar(feed: OPDSCatalogue, gapSummary: String?) -> some View {
        VStack(alignment: .leading, spacing: 10) {
            GlassEffectContainer(spacing: 8) {
                HStack(spacing: 8) {
                    if session.route.count > 1 {
                        Button("返回", systemImage: "chevron.backward") {
                            session.goBack()
                        }
                        .buttonStyle(.glass)
                        .disabled(session.isWorking)
                    } else {
                        Label(session.displayName, systemImage: "externaldrive.connected.to.line.below")
                            .font(.subheadline.weight(.semibold))
                            .lineLimit(1)
                        if let client = session.client, client.library != nil, let label = client.access.label {
                            ShioriTagPill(
                                text: label,
                                tone: client.access.canWrite ? .teal : .indigo,
                                showDot: false
                            )
                        }
                    }

                    Spacer()

                    if session.canSearchLibrary {
                        Button {
                            showsLibraryUpdates = true
                        } label: {
                            Image(systemName: "clock.arrow.circlepath")
                        }
                        .buttonStyle(.glass)
                        .accessibilityLabel("书库更新")
                    }

                    Button {
                        prefersGrid.toggle()
                    } label: {
                        Image(systemName: prefersGrid ? "list.bullet" : "square.grid.2x2")
                    }
                    .buttonStyle(.glass)
                    .accessibilityLabel(prefersGrid ? "切换列表视图" : "切换封面墙视图")

                    Button("断开", role: .destructive) {
                        session.disconnect(using: opdsServers)
                    }
                    .buttonStyle(.glass)
                }
            }

            if let status = session.status {
                HStack(spacing: 8) {
                    ProgressView()
                    Text(status).font(.footnote).foregroundStyle(.secondary)
                    Spacer()
                    Button("取消", action: session.cancelWork)
                        .buttonStyle(.glass)
                }
            }

            if let series = session.recognizedSeries {
                HStack {
                    Label("连载系列：\(series.title)", systemImage: "square.stack.3d.up")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                    Spacer()
                    Button("归组已下载卷") {
                        session.classifyExistingDownloads(in: localShelf)
                    }
                    .buttonStyle(.glass)
                    .font(.caption.weight(.semibold))
                }
            }

            let undownloadedBatch = batchDownloadCandidates(in: feed)
            if feed.seriesID != nil || gapSummary != nil || feed.seriesCategory != nil || !undownloadedBatch.isEmpty {
                ScrollView(.horizontal, showsIndicators: false) {
                    GlassEffectContainer(spacing: 8) {
                        HStack(spacing: 8) {
                            if !undownloadedBatch.isEmpty {
                                Button {
                                    for item in undownloadedBatch {
                                        session.download(item.acquisition, title: item.title, into: localShelf)
                                    }
                                } label: {
                                    Label("下载未下载（\(undownloadedBatch.count) 册）", systemImage: "arrow.down.to.line")
                                        .font(.caption.weight(.semibold))
                                }
                                .buttonStyle(.glassProminent)
                                .disabled(session.isWorking)
                            }
                            if let cat = feed.seriesCategory, !cat.isEmpty {
                                ShioriTagPill(text: cat, tone: .indigo, showDot: false)
                            }
                            if let sid = feed.seriesID, session.client?.access.canWrite == true {
                                Button {
                                    editingCategoryDraft = feed.seriesCategory ?? ""
                                    editingCategorySeriesID = sid
                                } label: {
                                    Label(feed.seriesCategory == nil ? "设置分类" : "修改分类", systemImage: "tag")
                                        .font(.caption.weight(.semibold))
                                }
                                .buttonStyle(.glass)

                                Button(role: .destructive) {
                                    pendingDelete = ShioriDeleteTarget(kind: .series(seriesID: sid), title: feed.title)
                                } label: {
                                    Label("删除系列", systemImage: "trash")
                                        .font(.caption.weight(.semibold))
                                }
                                .buttonStyle(.glass)
                                .disabled(session.isWorking)
                            }
                            if let gapSummary {
                                ShioriTagPill(text: gapSummary, tone: .amber, showDot: true)
                            }
                        }
                    }
                }
            }
        }
    }

    @ViewBuilder
    private func filterChip(_ title: String, isSelected: Bool, action: @escaping () -> Void) -> some View {
        if isSelected {
            Button(title, action: action)
                .buttonStyle(.glassProminent)
                .font(.footnote.weight(.semibold))
        } else {
            Button(title, action: action)
                .buttonStyle(.glass)
                .font(.footnote.weight(.semibold))
        }
    }

    private var serverFilterChips: some View {
        ScrollView(.horizontal, showsIndicators: false) {
            GlassEffectContainer(spacing: 8) {
                HStack(spacing: 8) {
                    filterChip("全部", isSelected: selectedFormatFilter == nil) {
                        applyFilter(category: selectedCategoryFilter, format: nil)
                    }
                    filterChip("漫画 CBZ", isSelected: selectedFormatFilter == .cbz) {
                        applyFilter(category: selectedCategoryFilter, format: .cbz)
                    }
                    filterChip("轻小说 EPUB", isSelected: selectedFormatFilter == .epub) {
                        applyFilter(category: selectedCategoryFilter, format: .epub)
                    }

                    if !serverCategories.isEmpty || !selectedCategoryFilter.isEmpty {
                        filterChip("全部分类", isSelected: selectedCategoryFilter.isEmpty) {
                            applyFilter(category: "", format: selectedFormatFilter)
                        }
                        ForEach(serverCategories) { cat in
                            filterChip("\(cat.name) (\(cat.series))", isSelected: selectedCategoryFilter == cat.name) {
                                applyFilter(category: cat.name, format: selectedFormatFilter)
                            }
                        }
                    }
                }
                .padding(.horizontal, 16)
            }
        }
    }

    private func applyFilter(category: String, format: OPDSAcquisition.Format?) {
        selectedCategoryFilter = category
        selectedFormatFilter = format
        session.searchLibrary("", category: category.isEmpty ? nil : category, format: format)
    }

    private var opdsQueueCard: some View {
        VStack(alignment: .leading, spacing: 8) {
            Text("下载队列（存入本地书架）")
                .font(.caption.weight(.semibold))
                .foregroundStyle(.secondary)
            if let active = session.downloads.active {
                HStack {
                    ProgressView()
                    Text("正在下载：\(active.title)")
                        .font(.footnote)
                        .lineLimit(1)
                    Spacer()
                    Button("取消", role: .destructive) {
                        session.downloads.cancel(active.id)
                    }
                    .buttonStyle(.glass)
                }
            }
            ForEach(session.downloads.pending) { job in
                HStack {
                    Text(job.title).font(.footnote).lineLimit(1)
                    Spacer()
                    Button("取消", role: .destructive) {
                        session.downloads.cancel(job.id)
                    }
                    .buttonStyle(.glass)
                }
            }
            ForEach(session.downloads.failures) { failed in
                HStack {
                    VStack(alignment: .leading, spacing: 2) {
                        Text(failed.job.title).font(.footnote.weight(.medium)).lineLimit(1)
                        Text(failed.reason).font(.caption2).foregroundStyle(.red)
                    }
                    Spacer()
                    Button("重试") {
                        session.retryDownload(failed.id, into: localShelf)
                    }
                    .buttonStyle(.glass)
                }
            }
        }
        .padding(12)
        .background(.regularMaterial, in: RoundedRectangle(cornerRadius: 14, style: .continuous))
    }

    @ViewBuilder
    private func opdsGridTile(_ entry: OPDSCatalogue.Entry) -> some View {
        let missingBadge = ShioriMissingVolumes.Analysis(missing: entry.missingVolumes, hasUnnumbered: false).compactBadgeText
        let subtitle: String = {
            if let cat = entry.category {
                return entry.mediaFormat == .epub ? "轻小说 · \(cat)" : cat
            }
            if entry.mediaFormat == .epub { return "轻小说 EPUB" }
            if entry.directory != nil { return "目录" }
            return entry.acquisitions.map(\.format.label).joined(separator: " / ")
        }()

        VStack(alignment: .leading, spacing: 8) {
            ZStack(alignment: .topTrailing) {
                if let client = session.client {
                    MobileOPDSCoverView(client: client, entry: entry)
                        .aspectRatio(2.0 / 3.0, contentMode: .fit)
                }
                if let missingBadge {
                    Text(missingBadge)
                        .font(.caption2.weight(.bold))
                        .foregroundStyle(.white)
                        .padding(.horizontal, 7)
                        .padding(.vertical, 3)
                        .background(Color.red.opacity(0.88), in: Capsule())
                        .padding(6)
                }
            }
            .contentShape(Rectangle())
            .onTapGesture {
                if let directory = entry.directory, !session.isWorking {
                    session.browseDirectory(directory, title: entry.title)
                }
            }

            Text(entry.title)
                .font(.footnote.weight(.semibold))
                .lineLimit(2)

            Text(subtitle)
                .font(.caption2)
                .foregroundStyle(.secondary)
                .lineLimit(1)

            if !entry.acquisitions.isEmpty {
                HStack(spacing: 6) {
                    ForEach(entry.acquisitions, id: \.self) { acquisition in
                        if let key = session.acquisitionKey(for: acquisition) {
                            downloadActionButton(acquisition: acquisition, key: key, title: entry.title)
                        }
                    }
                }
            }
        }
        .contextMenu {
            mobileDeleteContextMenu(for: entry)
        }
    }

    private func mobileDeleteTarget(for entry: OPDSCatalogue.Entry) -> ShioriDeleteTarget? {
        guard session.client?.access.canWrite == true, let library = session.client?.library else { return nil }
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
    private func mobileDeleteContextMenu(for entry: OPDSCatalogue.Entry) -> some View {
        if let target = mobileDeleteTarget(for: entry) {
            Button(target.isSeries ? "从云端书库删除整个系列…" : "从云端书库删除此卷…", systemImage: "trash", role: .destructive) {
                pendingDelete = target
            }
            .disabled(session.isWorking)
        }
    }

    @ViewBuilder
    private func opdsEntryRow(_ entry: OPDSCatalogue.Entry) -> some View {
        HStack(spacing: 12) {
            if let client = session.client {
                MobileOPDSCoverView(client: client, entry: entry)
                    .frame(width: 48, height: 72)
            }

            VStack(alignment: .leading, spacing: 4) {
                Text(entry.title)
                    .font(.subheadline.weight(.medium))
                    .lineLimit(2)
                HStack(spacing: 6) {
                    if let cat = entry.category {
                        Text(cat).font(.caption).foregroundStyle(.secondary)
                    } else if entry.directory != nil {
                        Text(entry.mediaFormat == .epub ? "轻小说系列" : "目录")
                            .font(.caption)
                            .foregroundStyle(.secondary)
                    } else if !entry.acquisitions.isEmpty {
                        Text(entry.acquisitions.map(\.format.label).joined(separator: " / "))
                            .font(.caption)
                            .foregroundStyle(.secondary)
                    }
                    if let missing = ShioriMissingVolumes.Analysis(missing: entry.missingVolumes, hasUnnumbered: false).compactBadgeText {
                        Text(missing)
                            .font(.caption2.weight(.semibold))
                            .foregroundStyle(.red)
                    }
                }
            }

            Spacer(minLength: 8)

            if let directory = entry.directory {
                Button {
                    session.browseDirectory(directory, title: entry.title)
                } label: {
                    Image(systemName: "chevron.right")
                        .font(.footnote.weight(.semibold))
                        .foregroundStyle(.secondary)
                }
                .buttonStyle(.plain)
            } else if !entry.acquisitions.isEmpty {
                HStack(spacing: 6) {
                    ForEach(entry.acquisitions, id: \.self) { acquisition in
                        if let key = session.acquisitionKey(for: acquisition) {
                            downloadActionButton(acquisition: acquisition, key: key, title: entry.title)
                        }
                    }
                }
            }
        }
        .contentShape(Rectangle())
        .contextMenu {
            mobileDeleteContextMenu(for: entry)
        }
        .onTapGesture {
            if let directory = entry.directory, !session.isWorking {
                session.browseDirectory(directory, title: entry.title)
            }
        }
    }

    @ViewBuilder
    private func downloadActionButton(acquisition: OPDSAcquisition, key: String, title: String) -> some View {
        let state = session.downloads.state(for: key, shelf: localShelf)
        switch state {
        case .available:
            Button(acquisition.format == .epub ? "下载 EPUB" : "下载") {
                session.download(acquisition, title: title, into: localShelf)
            }
            .buttonStyle(.glassProminent)
            .font(.caption.weight(.semibold))
        case .waiting:
            Text("排队中")
                .font(.caption)
                .foregroundStyle(.secondary)
        case .active, .cancelling:
            ProgressView()
                .controlSize(.small)
        case .complete:
            HStack(spacing: 4) {
                Button("阅读") {
                    openDownloadedEntry(for: key)
                }
                .buttonStyle(.glassProminent)
                .font(.caption.weight(.semibold))

                if acquisition.edition != nil {
                    ShioriProgressButton(session: session, shelf: localShelf, acquisition: acquisition, title: title)
                }
                Menu {
                    Button("重新下载这一册", systemImage: "arrow.clockwise") {
                        session.download(acquisition, title: title, into: localShelf)
                    }
                } label: {
                    Label("更多", systemImage: "ellipsis.circle")
                        .labelStyle(.iconOnly)
                }
                .buttonStyle(.glass)
            }
        case .failed(let failed, _):
            Button("重试") {
                session.retryDownload(failed.id, into: localShelf)
            }
            .buttonStyle(.glass)
            .font(.caption)
        }
    }

    private func batchDownloadCandidates(in feed: OPDSCatalogue) -> [(acquisition: OPDSAcquisition, title: String)] {
        guard session.route.last?.isCatalogueRoot == false else { return [] }
        return feed.entries.compactMap { entry in
            guard let acquisition = entry.acquisitions.first,
                  let key = session.acquisitionKey(for: acquisition) else { return nil }
            switch session.downloads.state(for: key, shelf: localShelf) {
            case .available, .failed(_, false):
                return (acquisition, entry.title)
            default:
                return nil
            }
        }
    }

    private func openDownloadedEntry(for key: String) {
        guard let entry = localShelf.index.opdsDownload(for: key) else {
            openReaderError = "本地书架中未找到已下载副本，请重新下载。"
            return
        }
        Task { @MainActor in
            do {
                let doc = try await localShelf.loadDocument(for: entry)
                let chapter = AidokuMacRunner.Chapter(key: "local-\(entry.id.uuidString)", title: entry.title)
                readerPresentation.open(
                    origin: .local(document: doc, shelfID: entry.id, groupID: entry.groupID),
                    manga: AidokuMacRunner.Manga(
                        sourceKey: LocalComicDocument.sourceID,
                        key: doc.readingKey,
                        title: doc.title
                    ),
                    initialChapter: chapter,
                    chapters: [chapter]
                )
            } catch {
                openReaderError = "无法打开本地文件：\(error.localizedDescription)"
            }
        }
    }
}

private struct MobileOPDSCoverView: View {
    let client: OPDSClient
    let entry: OPDSCatalogue.Entry
    @State private var image: CGImage?

    var body: some View {
        CommunityCoverFrame(cornerRadius: 8) {
            if let image = image ?? client.cachedCover(for: entry) {
                GeometryReader { proxy in
                    Image(decorative: image, scale: 1)
                        .resizable()
                        .scaledToFill()
                        .frame(width: proxy.size.width, height: proxy.size.height)
                }
            } else {
                CommunityCoverPlaceholder(font: .callout)
            }
        }
        .task(id: entry) {
            await client.loadCard(for: entry) { _, loadedImage in
                if let loadedImage { image = loadedImage }
            }
        }
    }
}

private struct MobileOPDSActiveSearchModifier: ViewModifier {
    let isActive: Bool
    let session: OPDSWindowSession

    @ViewBuilder
    func body(content: Content) -> some View {
        if isActive {
            content.opdsPageSearch(session)
        } else {
            content
        }
    }
}
