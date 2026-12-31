import AppKit
import CoreGraphics
import SwiftUI
import UniformTypeIdentifiers

struct LocalComicShelfView: View {
    let columns: [GridItem]

    @Environment(\.colorScheme) private var colorScheme
    @EnvironmentObject private var shelf: LocalComicShelf
    @Environment(CommunityReaderPresentation.self) private var reader
    @Environment(ShioriMacMenuRouter.self) private var menuRouter
    @AppStorage(ComicVolumeLayout.storageKey) private var volumeLayout = ComicVolumeLayout.list
    private struct ExportNotice: Equatable {
        let message: String
        let revealURLs: [URL]
    }

    @State private var search = ""
    @State private var errorMessage: String?
    @State private var opening: LocalComicShelf.Entry?
    @State private var groupID: LocalComicShelfIndex.Group.ID?
    @State private var assigning: LocalComicShelf.Entry?
    @State private var pendingRemoval: LocalComicShelf.Entry?
    @State private var dissolving: LocalComicShelfIndex.Group?
    @State private var showsImporter = false
    @State private var importing: Task<Void, Never>?
    @State private var exporting: Task<Void, Never>?
    @State private var exportStatusText: String?
    @State private var exportNotice: ExportNotice?

    private let importTypes: [UTType] = [.folder, .zip, .epub, UTType(filenameExtension: "cbz") ?? .zip]

    private var group: LocalComicShelfIndex.Group? { shelf.index.groups.first { $0.id == groupID } }

    var body: some View {
        ZStack {
            shelfContent
                .opacity(group == nil ? 1 : 0)
                .allowsHitTesting(group == nil)
                .accessibilityHidden(group != nil)
                .disabled(group != nil)
            if let group { volumeList(group) }
        }
            .frame(maxWidth: .infinity, maxHeight: .infinity)
            .onAppear { shelf.reload() }
            .onReceive(NotificationCenter.default.publisher(for: NSApplication.didBecomeActiveNotification)) { _ in shelf.reload() }
            .localShelfRemoval($pendingRemoval, errorMessage: $errorMessage)
            .sheet(item: $assigning) { LocalComicGroupingSheet(anchor: $0) }
            .confirmationDialog("解散多卷作品？", isPresented: Binding(get: { dissolving != nil }, set: { if !$0 { dissolving = nil } }), presenting: dissolving) { group in
                Button("解散归组", role: .destructive) { update { try shelf.dissolveGroup(group.id) } }
                Button("取消", role: .cancel) { }
            } message: { group in
                Text(group.opdsDirectoryKey == nil ? "各卷会回到本地书库，不会删除文件或清除页码。" : "各卷会回到本地书库，文件和页码保留；此目录后续下载将不再自动归组。")
            }
            .onChange(of: shelf.index.groups.map(\.id)) { _, ids in
                if let groupID, !ids.contains(groupID) { self.groupID = nil }
            }
            .toolbar {
                if group != nil {
                    ToolbarItem(placement: .primaryAction) { ComicVolumeLayoutPicker(layout: $volumeLayout) }
                } else {
                    ToolbarItem(placement: .primaryAction) {
                        Button("添加…", systemImage: "plus") { showsImporter = true }
                            .disabled(importing != nil || opening != nil || shelf.loadError != nil)
                            .help("添加本地漫画或轻小说文件（⌘O）")
                    }
                }
            }
            .fileImporter(isPresented: $showsImporter, allowedContentTypes: importTypes, allowsMultipleSelection: true, onCompletion: importFiles)
            .onChange(of: menuRouter.pendingLocalImport, initial: true) { _, _ in
                if menuRouter.consumeLocalImport(), importing == nil, opening == nil, shelf.loadError == nil {
                    groupID = nil
                    showsImporter = true
                }
            }
            .overlay(alignment: .topTrailing) {
                if importing != nil || exporting != nil {
                    ProgressView(exporting != nil ? (exportStatusText ?? "正在导出…") : "正在导入…")
                        .controlSize(.small)
                        .padding(10)
                        .background(.regularMaterial, in: Capsule())
                        .padding(.top, 12)
                        .padding(.trailing, 16)
                }
            }
            .overlay(alignment: .bottom) {
                if let notice = exportNotice {
                    exportNoticeBar(notice)
                        .padding(.horizontal, 20)
                        .padding(.bottom, 16)
                        .transition(.move(edge: .bottom).combined(with: .opacity))
                }
            }
            .onDisappear {
                importing?.cancel()
                exporting?.cancel()
            }
            .task(id: opening?.id) {
                if let opening { await open(opening) }
            }
            .alert("本地书库", isPresented: Binding(get: { errorMessage != nil }, set: { if !$0 { errorMessage = nil } })) {
                Button("好") { errorMessage = nil }
            } message: {
                Text(errorMessage ?? "")
            }
    }

    @ViewBuilder
    private var shelfContent: some View {
        if let error = shelf.loadError {
            ContentUnavailableView("无法读取本地书库", systemImage: "exclamationmark.triangle", description: Text(error.localizedDescription))
        } else if shelf.entries.isEmpty {
            ContentUnavailableView {
                Label("还没有收藏本地漫画", systemImage: "folder")
            } description: {
                Text("添加 CBZ、EPUB、ZIP 或图片文件夹。只保存文件书签，不复制或移动原文件。")
            } actions: {
                Button("添加本地文件…") { showsImporter = true }.disabled(importing != nil)
            }
        } else {
            let matches = shelf.index.tiles(matching: search)
            Group {
                if matches.isEmpty {
                    ContentUnavailableView("没有符合条件的本地漫画", systemImage: "magnifyingglass")
                } else {
                    ScrollView {
                        LazyVGrid(columns: columns, alignment: .leading, spacing: ShioriMacShelfGrid.rowSpacing) {
                            ForEach(matches) { item in
                                switch item {
                                case .single(let entry): tile(entry)
                                case .group(let group, let volumes): groupTile(group, volumes: volumes)
                                }
                            }
                        }
                        .padding(.horizontal, 30)
                        .padding(.top, 18)
                        .padding(.bottom, 40)
                    }
                    .scrollEdgeEffectStyle(.soft, for: .top)
                    .background(ShioriMacPalette.canvas(for: colorScheme))
                }
            }
            .background {
                if group == nil {
                    Color.clear.frame(width: 0, height: 0)
                        .searchable(text: $search, placement: .toolbar, prompt: "搜索本地漫画")
                }
            }
        }
    }

    private func tile(_ entry: LocalComicShelf.Entry, title: String? = nil) -> some View {
        LocalHardcoverTile(
            entry: entry,
            title: title ?? entry.title,
            isOpening: opening?.id == entry.id,
            disabled: opening != nil
        ) {
            opening = entry
        }
        .contextMenu { volumeActions(entry) }
    }

    @ViewBuilder
    private func volumeActions(_ entry: LocalComicShelf.Entry) -> some View {
        Button("导出副本…", systemImage: "square.and.arrow.up") {
            exportEntry(entry)
        }
        .disabled(exporting != nil)
        Button("在 Finder 中显示", systemImage: "folder") {
            revealEntries([entry])
        }
        Divider()
        Button("归入多卷作品…", systemImage: "books.vertical") { assigning = entry }
        if entry.groupID != nil {
            Button("从多卷作品移出", systemImage: "rectangle.portrait.and.arrow.right") {
                update { try shelf.separateVolume(entry.id) }
            }
        }
        Divider()
        Button(entry.managedArchive == true ? "移除下载" : "移出书库", systemImage: "bookmark.slash", role: .destructive) {
            pendingRemoval = entry
        }
        .help(entry.managedArchive == true ? "删除 App 内的副本、阅读进度和本地书签" : "只会移除书库条目，不会删除本地文件")
    }

    private func groupTile(_ group: LocalComicShelfIndex.Group, volumes: [LocalComicShelf.Entry]) -> some View {
        LocalGroupHardcoverTile(
            group: group,
            front: coverVolume(in: group, volumes: volumes),
            volumeCount: volumes.count,
            disabled: opening != nil
        ) {
            groupID = group.id
        }
        .contextMenu {
            if !volumes.isEmpty {
                Button("批量导出全部卷…", systemImage: "square.and.arrow.up") {
                    exportGroup(group, volumes: volumes)
                }
                .disabled(exporting != nil)
                Button("在 Finder 中显示", systemImage: "folder") {
                    revealEntries(volumes)
                }
                Divider()
            }
            Button("解散归组…", systemImage: "rectangle.portrait.on.rectangle.portrait.slash") { dissolving = group }
        }
    }

    private func coverVolume(in group: LocalComicShelfIndex.Group, volumes: [LocalComicShelf.Entry]) -> LocalComicShelf.Entry? {
        volumes.first { LocalComicVolumeTitle.number(in: $0.title, work: group.title) == 1 } ?? volumes.first
    }

    private func volumeList(_ group: LocalComicShelfIndex.Group) -> some View {
        let volumes = shelf.index.volumes(in: group.id)
        let front = coverVolume(in: group, volumes: volumes)
        let missingSummary = ShioriMissingVolumes.analyze(titles: volumes.map(\.title), seriesTitle: group.title).summaryText
        let header = VStack(alignment: .leading, spacing: 8) {
            ComicVolumeDetailsHeader(title: group.title,
                                     source: group.opdsDirectoryKey == nil ? "本地多卷" : "OPDS · 本地书库",
                                     sourceIcon: "books.vertical", count: volumes.count) {
                if let front { LocalShelfCover(entry: front).id(front.id) }
                else { CommunityMangaCover(cover: nil) }
            }
            if let missingSummary {
                Label(missingSummary, systemImage: "exclamationmark.triangle")
                    .shioriMacGlassPill(.tinted)
            }
        }
        return VStack(alignment: .leading, spacing: 10) {
            GlassEffectContainer(spacing: 10) {
                HStack(spacing: 10) {
                    Button("返回本地书库", systemImage: "chevron.left") { groupID = nil }
                        .font(ShioriMacGlass.controlFont())
                        .frame(height: ShioriMacGlass.controlHeight)
                        .buttonStyle(.glass)
                        .keyboardShortcut(reader.session == nil ? .cancelAction : nil)
                        .disabled(opening != nil)
                    Spacer()
                    if !volumes.isEmpty {
                        Button("在 Finder 中显示", systemImage: "folder") { revealEntries(volumes) }
                            .font(ShioriMacGlass.controlFont())
                            .frame(height: ShioriMacGlass.controlHeight)
                            .buttonStyle(.glass)
                            .disabled(opening != nil)
                        Button("导出全部卷…", systemImage: "square.and.arrow.up") {
                            exportGroup(group, volumes: volumes)
                        }
                        .font(ShioriMacGlass.controlFont())
                        .frame(height: ShioriMacGlass.controlHeight)
                        .buttonStyle(.glass)
                        .disabled(opening != nil || exporting != nil)
                    }
                    Button("解散归组…") { dissolving = group }
                        .font(ShioriMacGlass.controlFont())
                        .frame(height: ShioriMacGlass.controlHeight)
                        .buttonStyle(.glass)
                        .disabled(opening != nil || exporting != nil)
                }
            }
            if volumeLayout == .cards {
                ScrollView {
                    VStack(alignment: .leading, spacing: 4) {
                        header
                        continuation(for: group, volumes: volumes)
                    }
                    .padding(.bottom, 10)
                    if volumes.isEmpty {
                        Text("这组还没有下载卷。").foregroundStyle(.secondary)
                            .frame(maxWidth: .infinity, alignment: .leading)
                    } else {
                        LazyVGrid(columns: columns, alignment: .leading, spacing: 24) {
                            ForEach(volumes) { entry in
                                tile(entry, title: LocalComicVolumeTitle.display(entry.title, in: group.title))
                            }
                        }
                        .padding(.vertical, 6)
                    }
                }
            } else {
                List {
                    Section {
                        header
                        continuation(for: group, volumes: volumes)
                    }
                    Section("卷册") {
                        if volumes.isEmpty { Text("这组还没有下载卷。").foregroundStyle(.secondary) }
                        ForEach(volumes) { volumeRow($0, in: group.title) }
                    }
                }
                .listStyle(.inset)
            }
        }
    }

    @ViewBuilder
    private func continuation(for group: LocalComicShelfIndex.Group, volumes: [LocalComicShelf.Entry]) -> some View {
        switch LocalComicReadingPosition.continuation(groupID: group.id, volumeIDs: volumes.map(\.id)) {
        case .resume(let id, let pageIndex):
            continuationButton(id, group: group, volumes: volumes, detail: "第 \((pageIndex + 1).formatted()) 页")
        case .resumeText(let id):
            continuationButton(id, group: group, volumes: volumes, detail: nil)
        case .missingVolume:
            Label("上次阅读的卷已不在这部作品中，请从下方选择。", systemImage: "book.closed")
                .foregroundStyle(.secondary)
        case .none:
            EmptyView()
        }
    }

    @ViewBuilder
    private func continuationButton(_ id: UUID, group: LocalComicShelfIndex.Group, volumes: [LocalComicShelf.Entry], detail: String?) -> some View {
        if let entry = volumes.first(where: { $0.id == id }) {
            let title = LocalComicVolumeTitle.display(entry.title, in: group.title)
            HStack(spacing: 8) {
                Button("继续阅读", systemImage: "book") { resumeVolume(id, in: group.id) }
                    .buttonStyle(.glassProminent)
                    .disabled(opening != nil || reader.session != nil)
                Text(detail.map { "\(title) · \($0)" } ?? title)
                    .foregroundStyle(.secondary)
                    .lineLimit(1)
            }
        }
    }

    private func resumeVolume(_ id: LocalComicShelf.Entry.ID, in group: LocalComicShelfIndex.Group.ID) {
        // Recheck membership at the click: another instance may have moved or removed the volume.
        shelf.reload()
        guard shelf.loadError == nil else {
            errorMessage = "无法读取本地书库，请稍后重试。"
            return
        }
        guard let entry = shelf.entries.first(where: { $0.id == id && $0.groupID == group }) else {
            errorMessage = "上次阅读的卷已不在这部作品中。"
            return
        }
        opening = entry
    }

    private func volumeRow(_ entry: LocalComicShelf.Entry, in work: String) -> some View {
        Button { opening = entry } label: {
            HStack(spacing: 10) {
                Text(LocalComicVolumeTitle.display(entry.title, in: work))
                    .lineLimit(2)
                Spacer(minLength: 8)
                if opening?.id == entry.id {
                    ProgressView().controlSize(.small)
                } else if entry.managedArchive == true {
                    Label("已下载", systemImage: "checkmark.circle")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }
            }
            .padding(.vertical, 3)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .disabled(opening != nil)
        .listRowSeparator(.visible, edges: .bottom)
        .help(entry.title)
        .contextMenu { volumeActions(entry) }
    }

    private func update(_ action: () throws -> Void) {
        do { try action() }
        catch { errorMessage = error.localizedDescription }
    }

    private func importFiles(_ result: Result<[URL], Error>) {
        guard importing == nil else { return }
        importing = Task { @MainActor in
            defer { importing = nil }
            do {
                var failures: [String] = []
                for url in try result.get() {
                    try Task.checkCancellation()
                    if shelf.entry(for: url) != nil { continue }
                    let access = url.startAccessingSecurityScopedResource()
                    defer { if access { url.stopAccessingSecurityScopedResource() } }
                    do {
                        let document = try await LocalComicDocument.open(url: url)
                        try Task.checkCancellation()
                        _ = try shelf.add(url: url, title: document.title)
                    } catch is CancellationError { return }
                    catch { failures.append("\(url.lastPathComponent)：\(error.localizedDescription)") }
                }
                if !failures.isEmpty { errorMessage = failures.prefix(5).joined(separator: "\n") }
            } catch is CancellationError { }
            catch { errorMessage = error.localizedDescription }
        }
    }

    private func open(_ entry: LocalComicShelf.Entry) async {
        defer { if !Task.isCancelled, opening?.id == entry.id { opening = nil } }
        do {
            let book = try await shelf.loadDocument(for: entry)
            try Task.checkCancellation()
            guard shelf.contains(entry.id) else { return }
            reader.openLocal(book, shelfID: entry.id)
        } catch {
            guard !Task.isCancelled else { return }
            errorMessage = entry.managedArchive == true ? "无法读取已下载的 \(entry.managedExtension.uppercased())。请从 OPDS 目录重新下载。"
                : "无法读取原文件。请确认文件位置或重新连接存放漫画的磁盘。书库条目与进度仍会保留。"
        }
    }

    @ViewBuilder
    private func exportNoticeBar(_ notice: ExportNotice) -> some View {
        GlassEffectContainer(spacing: 10) {
            HStack(spacing: 10) {
                Image(systemName: "checkmark.circle.fill")
                    .foregroundStyle(.green)
                Text(notice.message)
                    .font(ShioriMacGlass.controlFont())
                    .lineLimit(1)
                if !notice.revealURLs.isEmpty {
                    Button("在 Finder 中显示", systemImage: "folder") {
                        NSWorkspace.shared.activateFileViewerSelecting(notice.revealURLs)
                        exportNotice = nil
                    }
                    .font(ShioriMacGlass.controlFont())
                    .frame(height: ShioriMacGlass.controlHeight)
                    .buttonStyle(.glassProminent)
                }
                Button {
                    exportNotice = nil
                } label: {
                    Image(systemName: "xmark")
                }
                .accessibilityLabel("关闭提示")
                .font(ShioriMacGlass.controlFont())
                .frame(width: ShioriMacGlass.controlHeight, height: ShioriMacGlass.controlHeight)
                .buttonStyle(.glass)
            }
            .padding(.horizontal, 14)
            .padding(.vertical, 8)
            .shioriMacGlassPanel(cornerRadius: 16)
        }
    }

    private func resolveEntryURL(_ entry: LocalComicShelf.Entry) -> (url: URL, requiresScope: Bool, isDirectory: Bool)? {
        guard let resolved = try? shelf.resolve(entry) else { return nil }
        let requiresScope = entry.managedArchive != true
        let accessed = requiresScope ? resolved.url.startAccessingSecurityScopedResource() : false
        defer { if accessed { resolved.url.stopAccessingSecurityScopedResource() } }
        guard FileManager.default.fileExists(atPath: resolved.url.path) else { return nil }
        let isDir = (try? resolved.url.resourceValues(forKeys: [.isDirectoryKey]).isDirectory) == true
        if resolved.isStale, let bookmark = try? LocalComicShelf.bookmark(for: resolved.url) {
            try? shelf.refreshBookmark(bookmark, for: entry.id)
        }
        return (resolved.url, requiresScope, isDir)
    }

    private func revealEntries(_ entries: [LocalComicShelf.Entry]) {
        var urls: [URL] = []
        var scopedURLs: [URL] = []
        defer {
            for url in scopedURLs { url.stopAccessingSecurityScopedResource() }
        }
        for entry in entries {
            guard let resolved = try? shelf.resolve(entry) else { continue }
            let requiresScope = entry.managedArchive != true
            if requiresScope, resolved.url.startAccessingSecurityScopedResource() {
                scopedURLs.append(resolved.url)
            }
            guard FileManager.default.fileExists(atPath: resolved.url.path) else { continue }
            if resolved.isStale, let bookmark = try? LocalComicShelf.bookmark(for: resolved.url) {
                try? shelf.refreshBookmark(bookmark, for: entry.id)
            }
            urls.append(resolved.url)
        }
        guard !urls.isEmpty else {
            if entries.count == 1, let only = entries.first {
                errorMessage = only.managedArchive == true
                    ? "找不到已下载的 \(only.managedExtension.uppercased()) 文件，请从 OPDS 目录重新下载。"
                    : "找不到原文件，请确认文件未被移动或重新连接存放漫画的磁盘。"
            } else {
                errorMessage = "找不到该作品对应的本地文件，请确认文件位置或重新下载。"
            }
            return
        }
        NSWorkspace.shared.activateFileViewerSelecting(urls)
    }

    private func exportEntry(_ entry: LocalComicShelf.Entry) {
        guard exporting == nil else { return }
        guard let resolved = resolveEntryURL(entry) else {
            errorMessage = entry.managedArchive == true
                ? "找不到已下载的 \(entry.managedExtension.uppercased()) 文件，请从 OPDS 目录重新下载。"
                : "找不到原文件，请确认文件未被移动或重新连接存放漫画的磁盘。"
            return
        }

        let managedExt = entry.managedArchive == true ? entry.managedExtension : nil
        let preferredName = LocalComicExport.sanitizedFilename(
            title: entry.title,
            sourceURL: resolved.url,
            managedExtension: managedExt,
            isDirectory: resolved.isDirectory
        )

        if resolved.isDirectory {
            let panel = NSOpenPanel()
            panel.canChooseFiles = false
            panel.canChooseDirectories = true
            panel.canCreateDirectories = true
            panel.allowsMultipleSelection = false
            panel.prompt = "导出到此文件夹"
            panel.message = "选择导出位置，将复制《\(entry.title)》文件夹副本（不会覆盖已有文件夹）。"
            guard panel.runModal() == .OK, let folder = panel.url else { return }

            exportNotice = nil
            exportStatusText = "正在导出文件夹…"
            exporting = Task { @MainActor in
                defer {
                    exporting = nil
                    exportStatusText = nil
                }
                do {
                    let saved = try await Task.detached(priority: .userInitiated) {
                        var reserved: Set<String> = []
                        let destination = LocalComicExport.uniqueDestinationURL(
                            preferredFilename: preferredName,
                            in: folder,
                            isDirectory: true,
                            reservedNames: &reserved
                        )
                        return try LocalComicExport.exportItem(
                            from: resolved.url,
                            to: destination,
                            requiresSecurityScope: resolved.requiresScope,
                            overwrite: false
                        )
                    }.value
                    exportNotice = ExportNotice(
                        message: "已导出「\(saved.lastPathComponent)」",
                        revealURLs: [saved]
                    )
                } catch {
                    errorMessage = "导出失败：\(error.localizedDescription)"
                }
            }
            return
        }

        let ext = LocalComicExport.resolvedExtension(sourceURL: resolved.url, managedExtension: managedExt)
        let panel = NSSavePanel()
        panel.title = "导出副本"
        panel.message = "以作品标题保存副本，不会改动本地书库中的原文件。"
        panel.nameFieldStringValue = preferredName
        panel.canCreateDirectories = true
        panel.allowsOtherFileTypes = false
        if let contentType = UTType(filenameExtension: ext) {
            panel.allowedContentTypes = [contentType]
        }
        guard panel.runModal() == .OK, let destination = panel.url else { return }

        exportNotice = nil
        exportStatusText = "正在导出副本…"
        exporting = Task { @MainActor in
            defer {
                exporting = nil
                exportStatusText = nil
            }
            do {
                let saved = try await Task.detached(priority: .userInitiated) {
                    try LocalComicExport.exportItem(
                        from: resolved.url,
                        to: destination,
                        requiresSecurityScope: resolved.requiresScope,
                        overwrite: true
                    )
                }.value
                exportNotice = ExportNotice(
                    message: "已导出「\(saved.lastPathComponent)」",
                    revealURLs: [saved]
                )
            } catch {
                errorMessage = "导出失败：\(error.localizedDescription)"
            }
        }
    }

    private func exportGroup(_ group: LocalComicShelfIndex.Group, volumes: [LocalComicShelf.Entry]) {
        guard exporting == nil, !volumes.isEmpty else { return }
        var targets: [LocalComicExportTarget] = []
        var missingTitles: [String] = []

        for entry in volumes {
            if let resolved = resolveEntryURL(entry) {
                targets.append(LocalComicExportTarget(
                    title: entry.title,
                    sourceURL: resolved.url,
                    managedExtension: entry.managedArchive == true ? entry.managedExtension : nil,
                    requiresSecurityScope: resolved.requiresScope
                ))
            } else {
                missingTitles.append(entry.title)
            }
        }

        guard !targets.isEmpty else {
            errorMessage = "找不到《\(group.title)》对应的本地文件，请确认文件位置或重新下载。"
            return
        }

        let panel = NSOpenPanel()
        panel.canChooseFiles = false
        panel.canChooseDirectories = true
        panel.canCreateDirectories = true
        panel.allowsMultipleSelection = false
        panel.prompt = "批量导出"
        panel.message = "选择导出位置，将在「\(LocalComicExport.sanitizedBasename(group.title))」文件夹内导出全部 \(targets.count) 卷（不会覆盖已有文件）。"
        guard panel.runModal() == .OK, let baseDirectory = panel.url else { return }

        let destinationDirectory = LocalComicExport.resolvedBatchDirectory(
            baseDirectory: baseDirectory,
            groupTitle: group.title
        )
        exportNotice = nil
        exportStatusText = "正在导出 \(targets.count) 卷…"
        exporting = Task { @MainActor in
            defer {
                exporting = nil
                exportStatusText = nil
            }
            let result = await Task.detached(priority: .userInitiated) {
                LocalComicExport.batchExport(targets, into: destinationDirectory)
            }.value

            if !result.exportedURLs.isEmpty {
                exportNotice = ExportNotice(
                    message: "已导出 \(result.exportedURLs.count) 卷至「\(destinationDirectory.lastPathComponent)」",
                    revealURLs: [destinationDirectory]
                )
            }
            var errors = missingTitles.map { "\($0)：找不到原文件" }
            errors.append(contentsOf: result.failures.map { "\($0.title)：\($0.reason)" })
            if !errors.isEmpty {
                errorMessage = errors.prefix(5).joined(separator: "\n")
            }
        }
    }
}

private struct LocalHardcoverTile: View {
    let entry: LocalComicShelf.Entry
    let title: String
    let isOpening: Bool
    let disabled: Bool
    let action: () -> Void

    @State private var isHovered = false

    private var subtitleText: String {
        entry.managedArchive == true ? "OPDS · \(entry.managedExtension.uppercased())" : "本地漫画"
    }

    var body: some View {
        Button(action: action) {
            ShioriMacHardcoverTile(
                title: title,
                titleLineLimit: 2,
                subtitleText: subtitleText,
                isHovered: isHovered
            ) {
                LocalShelfCover(entry: entry, cornerRadius: 0)
                    .overlay {
                        if isOpening {
                            ProgressView().controlSize(.small)
                                .padding(8)
                                .background(.regularMaterial, in: Circle())
                        }
                    }
            } topTrailingBadges: {
                EmptyView()
            }
        }
        .buttonStyle(.plain)
        .disabled(disabled)
        .onHover { isHovered = $0 }
        .help(entry.title)
    }
}

private struct LocalGroupHardcoverTile: View {
    let group: LocalComicShelfIndex.Group
    let front: LocalComicShelf.Entry?
    let volumeCount: Int
    let disabled: Bool
    let action: () -> Void

    @Environment(\.colorScheme) private var colorScheme
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var isHovered = false

    var body: some View {
        Button(action: action) {
            VStack(alignment: .leading, spacing: 9) {
                Group {
                    if let front {
                        LocalVolumeStack(front: front, count: volumeCount)
                    } else {
                        CommunityMangaCover(cover: nil, cornerRadius: 11)
                    }
                }
                .overlay(alignment: .topTrailing) {
                    GlassEffectContainer(spacing: 4) {
                        ShioriMacCornerBadge(text: "\(volumeCount.formatted()) 册", style: .darkGlass)
                    }
                    .padding(8)
                }
                .shadow(
                    color: .black.opacity(isHovered ? (colorScheme == .dark ? 0.68 : 0.22) : (colorScheme == .dark ? 0.45 : 0.10)),
                    radius: isHovered ? 20 : 10,
                    y: isHovered ? 10 : 5
                )
                .offset(y: isHovered && !reduceMotion ? -4 : 0)
                .animation(reduceMotion ? nil : .easeOut(duration: 0.18), value: isHovered)
                .accessibilityHidden(true)

                VStack(alignment: .leading, spacing: 3) {
                    Text(group.title)
                        .font(.system(size: 13.5, weight: .semibold))
                        .foregroundStyle(.primary)
                        .lineLimit(2)
                        .multilineTextAlignment(.leading)
                        .frame(maxWidth: .infinity, alignment: .leading)

                    Text(group.opdsDirectoryKey == nil ? "本地多卷" : "OPDS 多卷")
                        .font(.system(size: 12.5, weight: .regular))
                        .foregroundStyle(Color.primary.opacity(colorScheme == .dark ? 0.72 : 0.66))
                        .lineLimit(1)
                        .frame(maxWidth: .infinity, alignment: .leading)
                }
                .padding(.horizontal, 2)
            }
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .disabled(disabled)
        .onHover { isHovered = $0 }
        .help("打开《\(group.title)》的全部卷")
    }
}

private struct LocalShelfCover: View {
    let entry: LocalComicShelf.Entry
    var cornerRadius: CGFloat = 10
    @EnvironmentObject private var shelf: LocalComicShelf
    @State private var loaded: (key: URL, image: CGImage?)?

    var body: some View {
        let key = shelf.coverKey(for: entry)
        let image = loaded?.key == key ? loaded?.image : nil
        CommunityCoverFrame(cornerRadius: cornerRadius) {
            if let image = image ?? shelf.cachedCover(for: entry) {
                GeometryReader { proxy in
                    Image(decorative: image, scale: 1).resizable().scaledToFill()
                        .frame(width: proxy.size.width, height: proxy.size.height)
                }
            } else {
                CommunityCoverPlaceholder(font: .largeTitle)
            }
        }
        .task(id: key) {
            let image = await shelf.cover(for: entry)
            if !Task.isCancelled { loaded = (key, image) }
        }
    }
}

private struct LocalVolumeStack: View {
    let front: LocalComicShelf.Entry
    let count: Int
    private let step: CGFloat = 5
    private let shape = RoundedRectangle(cornerRadius: 8)

    var body: some View {
        if count < 2 {
            LocalShelfCover(entry: front)
        } else {
            Color.clear.aspectRatio(2.0 / 3.0, contentMode: .fit)
                .overlay {
                    GeometryReader { geometry in
                        let inset = step * 2
                        let width = max(0, geometry.size.width - inset)
                        let height = width * 1.5
                        ZStack(alignment: .topLeading) {
                            ForEach([2, 1], id: \.self) { layer in
                                if layer < count {
                                    shape.fill(.background)
                                        .overlay { shape.fill(.secondary.opacity(layer == 1 ? 0.19 : 0.11)) }
                                        .overlay { shape.strokeBorder(.secondary.opacity(0.38), lineWidth: 1) }
                                        .frame(width: width, height: height)
                                        .offset(x: step * CGFloat(layer), y: inset - step * CGFloat(layer))
                                }
                            }
                            LocalShelfCover(entry: front)
                                .frame(width: width, height: height)
                                .offset(y: inset)
                        }
                        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
                    }
                }
        }
    }
}
