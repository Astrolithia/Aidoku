import AidokuMacRunner
import SwiftUI
import UniformTypeIdentifiers

extension UTType {
    nonisolated static var mobileCBZArchive: UTType {
        .init(filenameExtension: "cbz") ?? .zip
    }

    nonisolated static var mobileEPUBBook: UTType {
        .init(filenameExtension: "epub") ?? .epub
    }
}

struct MobileLocalShelfView: View {
    @EnvironmentObject private var localShelf: LocalComicShelf

    @Binding var searchText: String
    @State private var showsImporter = false
    @State private var showsGroupingSheet = false
    @State private var isImporting = false
    @State private var feedback: String?
    @State private var pendingRemoval: LocalComicShelf.Entry?
    @State private var openingLaunch: LocalReaderLaunch?

    private let gridColumns = [
        GridItem(.flexible(), spacing: 12),
        GridItem(.flexible(), spacing: 12)
    ]

    var body: some View {
        let tiles = localShelf.index.tiles(matching: searchText)

        Group {
            if let loadError = localShelf.loadError {
                ContentUnavailableView(
                    "无法读取本地书架",
                    systemImage: "exclamationmark.triangle",
                    description: Text(loadError.localizedDescription)
                )
            } else if localShelf.entries.isEmpty {
                ContentUnavailableView {
                    Label("本地书架还是空的", systemImage: "folder.badge.plus")
                } description: {
                    Text("导入 CBZ / ZIP / EPUB，或通过「浏览 → OPDS」下载书籍，也可在系统「文件」App 的 Shiori 目录拖入后扫描导入。")
                } actions: {
                    Button("导入本地漫画 / EPUB", systemImage: "plus") {
                        showsImporter = true
                    }
                    .buttonStyle(.glassProminent)
                    .controlSize(.large)

                    Button("扫描「文件」App 目录", systemImage: "folder") {
                        Task { await importFromDocumentsFolder() }
                    }
                    .buttonStyle(.glass)
                    .controlSize(.large)
                }
            } else if tiles.isEmpty {
                ContentUnavailableView.search(text: searchText)
            } else {
                GeometryReader { proxy in
                    ScrollView {
                        VStack(alignment: .leading, spacing: 16) {
                            ScrollView(.horizontal, showsIndicators: false) {
                                GlassEffectContainer(spacing: 8) {
                                    HStack(spacing: 8) {
                                        Button {
                                            showsImporter = true
                                        } label: {
                                            Label("导入文件", systemImage: "plus")
                                                .font(.footnote.weight(.semibold))
                                        }
                                        .buttonStyle(.glassProminent)
                                        .frame(minHeight: 44)

                                        Button {
                                            Task { await importFromDocumentsFolder() }
                                        } label: {
                                            Label("扫描文件目录", systemImage: "folder")
                                                .font(.footnote.weight(.semibold))
                                        }
                                        .buttonStyle(.glass)
                                        .frame(minHeight: 44)

                                        if localShelf.entries.count >= 2 {
                                            Button {
                                                showsGroupingSheet = true
                                            } label: {
                                                Label("卷分组", systemImage: "square.stack.3d.up")
                                                    .font(.footnote.weight(.semibold))
                                            }
                                            .buttonStyle(.glass)
                                            .frame(minHeight: 44)
                                        }

                                        if isImporting {
                                            ProgressView()
                                                .controlSize(.small)
                                                .padding(.leading, 4)
                                        }
                                    }
                                    .padding(.horizontal, 16)
                                }
                            }

                            LazyVGrid(columns: ShioriTheme.evenShelfColumns(for: proxy.size.width), spacing: 20) {
                                ForEach(tiles) { tile in
                                    tileView(tile)
                                }
                            }
                            .padding(.horizontal, 16)
                        }
                        .padding(.top, 4)
                        .padding(.bottom, 28)
                    }
                    .background(ShioriTheme.canvas)
                }
            }
        }
        .mobileDocumentCopyImporter(
            isPresented: $showsImporter,
            allowedContentTypes: [.mobileCBZArchive, .zip, .mobileEPUBBook],
            allowsMultipleSelection: true
        ) { urls in
            Task { await importURLs(urls) }
        }
        .sheet(isPresented: $showsGroupingSheet) {
            MobileLocalGroupingSheet()
        }
        .fullScreenCover(item: $openingLaunch) { launch in
            MobileImmersiveReader(
                origin: .local(document: launch.document, shelfID: launch.entry.id, groupID: launch.entry.groupID),
                manga: AidokuMacRunner.Manga(
                    sourceKey: LocalComicDocument.sourceID,
                    key: launch.document.readingKey,
                    title: launch.document.title
                ),
                initialChapter: AidokuMacRunner.Chapter(key: "local-\(launch.entry.id.uuidString)", title: launch.entry.title),
                chapters: [AidokuMacRunner.Chapter(key: "local-\(launch.entry.id.uuidString)", title: launch.entry.title)]
            )
        }
        .localShelfRemoval($pendingRemoval, errorMessage: $feedback)
        .alert("本地书架提示", isPresented: Binding(
            get: { feedback != nil },
            set: { if !$0 { feedback = nil } }
        )) {
            Button("好", role: .cancel) { feedback = nil }
        } message: {
            Text(feedback ?? "")
        }
    }

    @ViewBuilder
    private func tileView(_ tile: LocalComicShelfIndex.Tile) -> some View {
        switch tile {
        case .single(let entry):
            Button {
                Task { await openEntry(entry) }
            } label: {
                ShioriMobileHardcoverTile(
                    title: entry.title,
                    subtitle: entry.managedEPUB == true ? "EPUB · 本机" : "本地漫画"
                ) {
                    MobileLocalCoverView(entry: entry, cornerRadius: 0)
                } topTrailingBadges: {
                    if entry.managedEPUB == true {
                        ShioriCornerBadge(text: "EPUB", style: .darkGlass)
                    }
                }
            }
            .buttonStyle(.plain)
            .contextMenu {
                Button("移除", systemImage: "trash", role: .destructive) {
                    pendingRemoval = entry
                }
            }

        case .group(let group, let volumes):
            NavigationLink {
                MobileLocalGroupDetailView(group: group)
            } label: {
                ShioriMobileHardcoverTile(
                    title: group.title,
                    subtitle: "共 \(volumes.count) 卷 · 本地"
                ) {
                    if let coverEntry = volumes.first {
                        MobileLocalCoverView(entry: coverEntry, cornerRadius: 0)
                    } else {
                        CommunityCoverFrame(cornerRadius: 0) {
                            CommunityCoverPlaceholder(font: .title2)
                        }
                    }
                } topTrailingBadges: {
                    ShioriCornerBadge(text: "\(volumes.count) 卷", style: .darkGlass)
                }
            }
            .buttonStyle(.plain)
            .contextMenu {
                Button("解散分组", systemImage: "rectangle.split.2x1", role: .destructive) {
                    try? localShelf.dissolveGroup(group.id)
                }
            }
        }
    }

    private func openEntry(_ entry: LocalComicShelf.Entry) async {
        do {
            let document = try await localShelf.loadDocument(for: entry)
            openingLaunch = LocalReaderLaunch(entry: entry, document: document)
        } catch {
            feedback = "无法打开「\(entry.title)」：\(error.localizedDescription)"
        }
    }

    private func importURLs(_ urls: [URL]) async {
        guard !urls.isEmpty else { return }
        isImporting = true
        defer { isImporting = false }
        var imported = 0
        var lastError: String?
        for url in urls {
            do {
                _ = try await localShelf.importLocalArchive(from: url)
                imported += 1
            } catch {
                lastError = "\(url.lastPathComponent)：\(error.localizedDescription)"
            }
        }
        if imported > 0 {
            feedback = lastError == nil ? "已导入 \(imported) 本到本地书架。" : "已导入 \(imported) 本；部分失败：\(lastError!)"
        } else if let lastError {
            feedback = "导入失败：\(lastError)"
        }
    }

    private func importFromDocumentsFolder() async {
        do {
            let root = try CommunityAppStorage.documentsRoot()
            let files = try FileManager.default.contentsOfDirectory(
                at: root,
                includingPropertiesForKeys: [.isRegularFileKey],
                options: [.skipsHiddenFiles]
            )
            let supported = files.filter { ["cbz", "zip", "epub"].contains($0.pathExtension.lowercased()) }
            guard !supported.isEmpty else {
                feedback = "在「文件 → 我的 iPhone → Shiori」目录下未发现 CBZ / ZIP / EPUB 文件。"
                return
            }
            await importURLs(supported)
        } catch {
            feedback = "扫描目录失败：\(error.localizedDescription)"
        }
    }

    private struct LocalReaderLaunch: Identifiable {
        let id = UUID()
        let entry: LocalComicShelf.Entry
        let document: LocalComicDocument
    }
}

struct MobileLocalCoverView: View {
    let entry: LocalComicShelf.Entry
    var cornerRadius: CGFloat = 10
    @EnvironmentObject private var localShelf: LocalComicShelf
    @State private var image: CGImage?

    var body: some View {
        CommunityCoverFrame(cornerRadius: cornerRadius) {
            if let image = image ?? localShelf.cachedCover(for: entry) {
                GeometryReader { proxy in
                    Image(decorative: image, scale: 1)
                        .resizable()
                        .scaledToFill()
                        .frame(width: proxy.size.width, height: proxy.size.height)
                }
            } else {
                CommunityCoverPlaceholder(font: .title2)
            }
        }
        .task(id: localShelf.coverKey(for: entry)) {
            image = await localShelf.cover(for: entry)
        }
    }
}

private struct MobileLocalGroupDetailView: View {
    let group: LocalComicShelfIndex.Group
    @EnvironmentObject private var localShelf: LocalComicShelf
    @Environment(\.dismiss) private var dismiss

    @State private var pendingRemoval: LocalComicShelf.Entry?
    @State private var openingLaunch: VolumeLaunch?
    @State private var errorMessage: String?

    var body: some View {
        let volumes = localShelf.index.volumes(in: group.id)
        let continuation = LocalComicReadingPosition.continuation(groupID: group.id, volumeIDs: volumes.map(\.id))
        let missingSummary = ShioriMissingVolumes.analyze(titles: volumes.map(\.title), seriesTitle: group.title).summaryText

        List {
            if let first = volumes.first {
                Section {
                    HStack(spacing: 14) {
                        MobileLocalCoverView(entry: first)
                            .frame(width: 84, height: 126)
                        VStack(alignment: .leading, spacing: 8) {
                            Text(group.title)
                                .font(.headline)
                            Text("共 \(volumes.count) 卷")
                                .font(.subheadline)
                                .foregroundStyle(.secondary)
                            if let missingSummary {
                                Label(missingSummary, systemImage: "exclamationmark.triangle")
                                    .font(.caption.weight(.medium))
                                    .foregroundStyle(.orange)
                            }
                            if let resumeTarget = resumeEntry(for: continuation, in: volumes) {
                                Button {
                                    Task { await openVolume(resumeTarget) }
                                } label: {
                                    Label("继续：\(resumeTarget.title)", systemImage: "play.fill")
                                        .lineLimit(1)
                                }
                                .buttonStyle(.glassProminent)
                            }
                        }
                    }
                }
            }

            Section("分卷列表") {
                ForEach(volumes) { volume in
                    Button {
                        Task { await openVolume(volume) }
                    } label: {
                        HStack {
                            Text(volume.title)
                                .foregroundStyle(.primary)
                            Spacer()
                            Image(systemName: "play.circle")
                                .foregroundStyle(.tint)
                        }
                    }
                    .swipeActions(edge: .trailing, allowsFullSwipe: false) {
                        Button("移除", role: .destructive) {
                            pendingRemoval = volume
                        }
                        Button("移出分组") {
                            try? localShelf.separateVolume(volume.id)
                        }
                        .tint(.orange)
                    }
                }
            }
        }
        .listStyle(.insetGrouped)
        .navigationTitle(group.title)
        .navigationBarTitleDisplayMode(.inline)
        .toolbar(.visible, for: .navigationBar)
        .toolbar {
            ToolbarItem(placement: .topBarTrailing) {
                Button("解散分组", role: .destructive) {
                    try? localShelf.dissolveGroup(group.id)
                    dismiss()
                }
            }
        }
        .fullScreenCover(item: $openingLaunch) { launch in
            MobileImmersiveReader(
                origin: .local(document: launch.document, shelfID: launch.entry.id, groupID: group.id),
                manga: AidokuMacRunner.Manga(
                    sourceKey: LocalComicDocument.sourceID,
                    key: launch.document.readingKey,
                    title: group.title
                ),
                initialChapter: AidokuMacRunner.Chapter(key: "local-\(launch.entry.id.uuidString)", title: launch.entry.title),
                chapters: [AidokuMacRunner.Chapter(key: "local-\(launch.entry.id.uuidString)", title: launch.entry.title)]
            )
        }
        .localShelfRemoval($pendingRemoval, errorMessage: $errorMessage)
        .alert("本地书架提示", isPresented: Binding(
            get: { errorMessage != nil },
            set: { if !$0 { errorMessage = nil } }
        )) {
            Button("好", role: .cancel) { errorMessage = nil }
        } message: {
            Text(errorMessage ?? "")
        }
    }

    private func resumeEntry(
        for continuation: LocalComicReadingPosition.GroupContinuation,
        in volumes: [LocalComicShelf.Entry]
    ) -> LocalComicShelf.Entry? {
        switch continuation {
        case .resume(let id, _), .resumeText(let id):
            volumes.first { $0.id == id }
        case .none, .missingVolume:
            volumes.first
        }
    }

    private func openVolume(_ entry: LocalComicShelf.Entry) async {
        do {
            let document = try await localShelf.loadDocument(for: entry)
            openingLaunch = VolumeLaunch(entry: entry, document: document)
        } catch {
            errorMessage = error.localizedDescription
        }
    }

    private struct VolumeLaunch: Identifiable {
        let id = UUID()
        let entry: LocalComicShelf.Entry
        let document: LocalComicDocument
    }
}

private struct MobileLocalGroupingSheet: View {
    @EnvironmentObject private var localShelf: LocalComicShelf
    @Environment(\.dismiss) private var dismiss

    @State private var title = ""
    @State private var selected: Set<UUID> = []
    @State private var targetGroupID: UUID?
    @State private var feedback: String?

    var body: some View {
        NavigationStack {
            Form {
                Section("目标分组") {
                    if !localShelf.index.groups.isEmpty {
                        Picker("加入到", selection: $targetGroupID) {
                            Text("新建卷组").tag(Optional<UUID>.none)
                            ForEach(localShelf.index.groups) { group in
                                Text(group.title).tag(Optional(group.id))
                            }
                        }
                    }
                    if targetGroupID == nil {
                        TextField("新卷组标题（至少勾选 2 卷）", text: $title)
                    }
                }

                Section("选择分卷") {
                    ForEach(localShelf.entries) { entry in
                        Button {
                            if selected.contains(entry.id) { selected.remove(entry.id) } else { selected.insert(entry.id) }
                        } label: {
                            HStack {
                                Image(systemName: selected.contains(entry.id) ? "checkmark.circle.fill" : "circle")
                                    .foregroundStyle(selected.contains(entry.id) ? Color.accentColor : Color.secondary)
                                Text(entry.title)
                                    .foregroundStyle(.primary)
                            }
                        }
                        .buttonStyle(.plain)
                    }
                }

                if let feedback {
                    Section {
                        Text(feedback)
                            .font(.footnote)
                            .foregroundStyle(.red)
                    }
                }
            }
            .navigationTitle("合并为卷组")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("取消") { dismiss() }
                }
                ToolbarItem(placement: .confirmationAction) {
                    Button("保存") { save() }
                        .disabled(selected.isEmpty || (targetGroupID == nil && (selected.count < 2 || title.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)))
                }
            }
        }
    }

    private func save() {
        do {
            try localShelf.groupVolumes(selected, title: title, into: targetGroupID)
            dismiss()
        } catch {
            feedback = error.localizedDescription
        }
    }
}
