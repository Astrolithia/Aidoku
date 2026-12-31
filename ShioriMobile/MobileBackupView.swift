import AidokuMacRunner
import Foundation
import SwiftUI
import UniformTypeIdentifiers

extension UTType {
    nonisolated static var mobileAidokuBackup: UTType {
        .init(importedAs: "app.aidoku.Aidoku.aib", conformingTo: .propertyList)
    }

    nonisolated static var mobileAidokuMacBackup: UTType {
        .init(importedAs: CommunityMacBackup.identifier, conformingTo: .propertyList)
    }
}

private nonisolated struct MobileAIBBackupDocument: FileDocument {
    static var readableContentTypes: [UTType] { [.mobileAidokuBackup] }
    let data: Data

    init(data: Data) { self.data = data }

    init(configuration: ReadConfiguration) throws {
        guard let data = configuration.file.regularFileContents else { throw CommunityMacBackup.Failure.invalid }
        self.data = data
    }

    func fileWrapper(configuration: WriteConfiguration) throws -> FileWrapper {
        FileWrapper(regularFileWithContents: data)
    }
}

struct MobileBackupView: View {
    private enum RestoreStage {
        case idle
        case reading
        case unifiedPreview(CommunityMacBackupRestore)
        case unifiedFinished(CommunityMacBackupRestore.Summary)
        case upstreamPreview(CommunityBackupPreview)
        case failed(String)
    }

    @EnvironmentObject private var library: CommunityLibrary
    @EnvironmentObject private var history: CommunityReadingHistory
    @EnvironmentObject private var covers: CommunityCoverOverrides
    @EnvironmentObject private var libraryUpdates: CommunityLibraryUpdates

    @State private var isExporting = false
    @State private var includeSourcePreferencesOnExport = false
    @State private var exportDocument: MobileAIBBackupDocument?
    @State private var exportFilename = "Shiori-backup.aib"
    @State private var showsExporter = false
    @State private var exportMessage: String?
    @State private var exportFailed = false

    @State private var showsImporter = false
    @State private var restoreStage: RestoreStage = .idle
    @State private var detectedExternalFormat: String?
    @State private var pendingCatalogues: [CommunityMacBackup.Work: Set<String>] = [:]
    @State private var restoreSourcePreferences = false
    @State private var isApplyingRestore = false
    @State private var upstreamAppliedSections: Set<CommunityBackupImport.Kind> = []
    @State private var reading = false
    @State private var pendingImport: CommunityBackupImport?
    @State private var upstreamFeedback: String?
    @State private var savedSourceLists: [URL] = CommunityCustomIndex.saved()
    @State private var selectedSourceLists: Set<URL> = []
    @State private var showsSourceListConfirmation = false
    @State private var sourceListFeedback: (message: String, isError: Bool)?
    @State private var showsCustomIndexes = false

    private var currentUpstreamPreview: CommunityBackupPreview? {
        if case .upstreamPreview(let preview) = restoreStage { return preview }
        return nil
    }

    private var remainingSourceListCapacity: Int {
        max(0, CommunityCustomIndex.maxCount - savedSourceLists.count)
    }

    var body: some View {
        Form {
            Section {
                Toggle("导出时包含图源置顶与停用偏好（仅稳定 ID，不含账号或插件）", isOn: $includeSourcePreferencesOnExport)
                    .disabled(isExporting || isApplyingRestore)

                Button {
                    prepareExport()
                } label: {
                    HStack {
                        Label("导出统一 .aib 备份", systemImage: "square.and.arrow.up")
                        Spacer()
                        if isExporting { ProgressView() }
                    }
                }
                .disabled(isExporting || isApplyingRestore)

                Button {
                    showsImporter = true
                } label: {
                    Label("选择 .aib / Tachimanga (.tmb) / Mihon 备份无损合并…", systemImage: "arrow.counterclockwise")
                }
                .disabled(isExporting || isApplyingRestore)

                if let exportMessage {
                    Text(exportMessage)
                        .font(.footnote)
                        .foregroundStyle(exportFailed ? .red : .secondary)
                }
            } header: {
                Text("Shiori · iPhone 与 Mac 统一备份")
            } footer: {
                Text("导出的 .aib 包含书库、分类、章节进度（含小说 UTF-16 偏移）、收藏作品的阅读历史与自定义封面，不包含账号密码或离线章节。恢复始终采用无损合并，本机已有数据优先，绝不清空现有书库。")
            }

            restoreSection
            Section("本地备份") {
                CommunityLocalBackupControls { url in
                    Task { await inspectBackup(url) }
                } export: { data, name in
                    exportDocument = .init(data: data)
                    exportFilename = name
                    showsExporter = true
                }
                .disabled(isExporting)
            }
        }
        .disabled(reading || isApplyingRestore)
        .navigationTitle("备份与恢复")
        .navigationBarTitleDisplayMode(.inline)
        .alert("确认导入？", isPresented: Binding(get: { pendingImport != nil }, set: { if !$0 { pendingImport = nil } }),
               presenting: pendingImport) { action in
            Button("取消", role: .cancel) {}
            Button("确认导入") { applyUpstream(action) }
        } message: { action in Text(action.confirmation) }
        .alert("确认保存所选图源索引？", isPresented: $showsSourceListConfirmation) {
            Button("取消", role: .cancel) {}
            Button("确认保存") {
                if let preview = currentUpstreamPreview {
                    applySourceLists(preview.sourceLists.reconciled(with: savedSourceLists))
                }
            }
        } message: {
            Text("将把所选 \(selectedSourceLists.count) 个 HTTPS 索引地址追加到本机「自定义图源索引」，不会覆盖已有配置，也不会联网验证、登录或自动安装插件。保存后请前往「自定义图源索引」逐项核验。")
        }
        .sheet(isPresented: $showsCustomIndexes) {
            CommunityCustomIndexesView()
        }
        .onAppear {
            savedSourceLists = CommunityCustomIndex.saved()
        }
        .onReceive(NotificationCenter.default.publisher(for: CommunityCustomIndex.changed)) { _ in
            savedSourceLists = CommunityCustomIndex.saved()
            selectedSourceLists.subtract(Set(savedSourceLists))
        }
        .fileExporter(
            isPresented: $showsExporter,
            document: exportDocument,
            contentType: .mobileAidokuBackup,
            defaultFilename: exportFilename
        ) { result in
            switch result {
            case .success(let url):
                exportFailed = false
                exportMessage = "已导出：\(url.lastPathComponent)"
            case .failure:
                exportFailed = true
                exportMessage = "未能写入所选位置，未导出备份。"
            }
            exportDocument = nil
        }
        .mobileDocumentCopyImporter(
            isPresented: $showsImporter,
            allowedContentTypes: MihonBackupImporter.supportedContentTypes(including: [.mobileAidokuBackup, .mobileAidokuMacBackup]),
            allowsMultipleSelection: false
        ) { urls in
            guard let url = urls.first else { return }
            Task { await inspectBackup(url) }
        }
    }

    @ViewBuilder
    private var restoreSection: some View {
        switch restoreStage {
        case .idle:
            EmptyView()
        case .reading:
            Section("恢复预览") {
                HStack(spacing: 10) {
                    ProgressView()
                    Text("正在验证备份并比对本机数据…")
                        .foregroundStyle(.secondary)
                }
            }
        case .failed(let message):
            Section("无法处理备份") {
                Text(message)
                    .font(.footnote)
                    .foregroundStyle(.red)
            }
        case .unifiedPreview(let plan):
            Section("无损合并预览（\(detectedExternalFormat ?? "Shiori 统一备份")）") {
                LabeledContent("备份时间", value: plan.createdAt.formatted(date: .abbreviated, time: .shortened))
                LabeledContent("将新增作品", value: "\(plan.books.count)")
                LabeledContent("将新增分类", value: "\(plan.categories.filter(\.canCreate).count)")
                LabeledContent("将补回作品归类", value: "\(plan.categories.reduce(0) { $0 + $1.members.count })")
                LabeledContent("将补回章节进度", value: "\(plan.progress.count)")
                LabeledContent("将补回阅读历史", value: plan.recent.additions.count.formatted())
                LabeledContent("将补回自定义封面", value: "\(plan.covers.count)")

                CommunityBackupSourceNotice(missing: plan.missingSources)
                if plan.keptProgress > 0 || plan.keptCovers > 0 {
                    Text("已自动保护本机 \(plan.keptProgress) 条阅读进度和 \(plan.keptCovers) 张已有封面，不会被覆盖。")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }
                if plan.historyUnavailable {
                    Text("本机历史不可读，无法创建安全副本，暂不能恢复。")
                        .font(.caption)
                        .foregroundStyle(.orange)
                }

                Button {
                    applyUnifiedRestore(plan)
                } label: {
                    HStack {
                        Spacer()
                        if isApplyingRestore {
                            ProgressView()
                        } else {
                            Text(plan.hasChanges(includeSourcePreferences: restoreSourcePreferences) ? "确认无损合并恢复" : "本机已包含全部内容")
                                .fontWeight(.semibold)
                        }
                        Spacer()
                    }
                }
                .disabled(!plan.hasChanges(includeSourcePreferences: restoreSourcePreferences) || isApplyingRestore || plan.historyUnavailable)
            }

            if let prefs = plan.sourcePreferences {
                Section {
                    Toggle("同时补回图源置顶与停用偏好（默认关闭）", isOn: $restoreSourcePreferences)
                        .disabled(!prefs.hasAdditions || isApplyingRestore)
                    LabeledContent("将补回置顶图源", value: "\(prefs.addPinned.count)")
                    LabeledContent("将补回停用图源", value: "\(prefs.addDisabled.count)")
                    if prefs.keptLocalCount > 0 {
                        Text("已自动保留 \(prefs.keptLocalCount) 项本机已有置顶或停用选择。")
                            .font(.caption)
                            .foregroundStyle(.secondary)
                    }
                } header: {
                    Text("图源偏好（可选，不含账号或插件）")
                } footer: {
                    Text("仅按稳定图源 ID 追加缺失的置顶或停用状态，不会覆盖本机选择，也不会迁移凭据、插件或私密网址。")
                }
            }

            if !plan.books.isEmpty {
                Section("将新增的作品（预览前 12 部）") {
                    ForEach(plan.books.prefix(12)) { book in
                        Text("\(book.title) · \(book.sourceName)")
                            .font(.footnote)
                    }
                    if plan.books.count > 12 {
                        Text("还有 \(plan.books.count - 12) 部作品。")
                            .font(.caption)
                            .foregroundStyle(.secondary)
                    }
                }
            }

        case .unifiedFinished(let report):
            Section("恢复完成") {
                LabeledContent("新增书库作品", value: "\(report.books)")
                LabeledContent("新增分类", value: "\(report.categories)")
                LabeledContent("补回作品归类", value: "\(report.memberships)")
                LabeledContent("补回章节进度", value: "\(report.progress)")
                LabeledContent("补回阅读历史", value: report.recent.formatted())
                LabeledContent("补回自定义封面", value: "\(report.covers)")
                if report.pinnedSources > 0 {
                    LabeledContent("补回置顶图源", value: "\(report.pinnedSources)")
                }
                if report.disabledSources > 0 {
                    LabeledContent("补回停用图源", value: "\(report.disabledSources)")
                }
                if !report.failures.isEmpty {
                    ForEach(report.failures, id: \.self) { failure in
                        Text(failure)
                            .font(.caption)
                            .foregroundStyle(.orange)
                    }
                }
            }

        case .upstreamPreview(let preview):
            Section("原版 Aidoku .aib 备份预览") {
                LabeledContent("备份时间", value: preview.date.formatted(date: .abbreviated, time: .shortened))
                LabeledContent("书库作品数", value: "\(preview.counts.library)")
                LabeledContent("历史记录数", value: "\(preview.counts.history)")
                if !preview.categories.isEmpty {
                    DisclosureGroup("普通分类（\(preview.categories.count)）") {
                        ForEach(preview.categories, id: \.name) { item in
                            LabeledContent(item.name, value: "\(item.members.count) 部")
                        }
                    }
                }
                LabeledContent("涉及图源", value: "\(preview.sourceCount)")
            }

            if let reconciliation = preview.reconciliation {
                Section("按需无损导入") {
                    let actions: [CommunityBackupImport] = [
                        .library(reconciliation.libraryMerge), .categories(preview.categories),
                        .readMarks(reconciliation.readMarks),
                        .resumePages(reconciliation.resumePages), .history(reconciliation.historyMerge)
                    ]
                    ForEach(actions, id: \.kind) { action in
                        Button("导入\(action.kind.name)（\(action.count)）") { pendingImport = action }
                            .disabled(action.count == 0 || upstreamAppliedSections.contains(action.kind))
                    }
                    Text("先导入书库，再导入分类。同名分类复用，不修改已有归类。如需补回进度，请先导入已读标记和续读页码，最后再导入历史。")
                        .font(.caption).foregroundStyle(.secondary)
                    if isApplyingRestore { ProgressView("正在导入…") }

                    if let upstreamFeedback {
                        Text(upstreamFeedback)
                            .font(.footnote)
                            .foregroundStyle(.secondary)
                    }
                }
            }

            let lists = preview.sourceLists.reconciled(with: savedSourceLists)
            if !lists.isEmpty {
                upstreamSourceListsSection(lists)
            }

            if !preview.unsupportedSourceIDs.isEmpty || !preview.unsupportedSections.isEmpty {
                Section("暂不导入") {
                    ForEach(preview.unsupportedSections, id: \.self) { Text($0) }
                    ForEach(preview.unsupportedSourceIDs, id: \.self) { Text("内置或自定义服务：\($0)") }
                }
            }
            if let missing = preview.missingSourceIDs, !missing.isEmpty {
                Section("本机尚未安装的图源") {
                    ForEach(missing, id: \.self) { id in
                        Text(id)
                            .font(.footnote)
                            .foregroundStyle(.secondary)
                    }
                }
            }
        }
    }

    private func prepareExport() {
        guard !isExporting else { return }
        isExporting = true
        exportMessage = nil
        Task {
            defer { isExporting = false }
            do {
                let prefs: CommunityMacBackup.SourcePreferences? = if includeSourcePreferencesOnExport {
                    {
                        let policy = CommunitySourcePolicy()
                        return CommunityMacBackup.SourcePreferences.sanitized(pinned: policy.pinned, disabled: policy.disabled)
                    }()
                } else {
                    nil
                }
                let data = try await CommunityLocalBackups.shared.export(
                    library: library, history: history, covers: covers, sourcePreferences: prefs
                )
                let formatter = DateFormatter()
                formatter.locale = Locale(identifier: "en_US_POSIX")
                formatter.dateFormat = "yyyy-MM-dd_HH-mm-ss"
                exportFilename = "Shiori-\(formatter.string(from: .now)).\(CommunityMacBackup.fileExtension)"
                exportDocument = MobileAIBBackupDocument(data: data)
                showsExporter = true
            } catch {
                exportFailed = true
                exportMessage = (error as? CommunityMacBackup.Failure)?.localizedDescription ?? "导出备份失败：\(error.localizedDescription)"
            }
        }
    }

    private func inspectBackup(_ url: URL) async {
        guard !reading, !isApplyingRestore else { return }
        reading = true
        defer { reading = false }
        restoreStage = .reading
        detectedExternalFormat = nil
        pendingCatalogues = [:]
        restoreSourcePreferences = false
        upstreamAppliedSections.removeAll()
        upstreamFeedback = nil
        selectedSourceLists.removeAll()
        showsSourceListConfirmation = false
        sourceListFeedback = nil
        let currentSaved = CommunityCustomIndex.saved()
        savedSourceLists = currentSaved
        let accessed = url.startAccessingSecurityScopedResource()
        defer {
            if accessed { url.stopAccessingSecurityScopedResource() }
        }
        do {
            if let mihonParsed = try await MihonBackupImporter.openIfSupported(url) {
                detectedExternalFormat = mihonParsed.format.rawValue
                pendingCatalogues = mihonParsed.catalogues
                let plan = try CommunityMacBackupRestore(mihonParsed.snapshot, library: library, history: history, covers: covers)
                restoreStage = .unifiedPreview(plan)
            } else if let unified = try await CommunityMacBackup.openIfSupported(url) {
                let plan = try CommunityMacBackupRestore(unified, library: library, history: history, covers: covers)
                restoreStage = .unifiedPreview(plan)
            } else {
                let installed = (try? CommunitySourceLoader.installedSources()).map { Set($0.map(\.id)) }
                let localBooks = (try? library.backupBooks()) ?? []
                let local = CommunityBackupReconciliation.LocalSnapshot(
                    library: library.loadError == nil ? Set(library.entries.compactMap {
                        CommunityBackupReconciliation.WorkID(sourceID: $0.sourceID, mangaKey: $0.mangaKey)
                    }) : nil,
                    history: history.backupChapterIDs,
                    historyCount: history.entries.count,
                    libraryMetadata: Dictionary(localBooks.map { ($0.id, $0) }, uniquingKeysWith: { first, _ in first })
                )
                let preview = try await CommunityBackupPreview.read(
                    from: url, installedSourceIDs: installed, local: local, savedSourceLists: currentSaved
                )
                restoreStage = .upstreamPreview(preview)
            }
        } catch {
            restoreStage = .failed((error as? CommunityMacBackup.Failure)?.localizedDescription ?? error.localizedDescription)
        }
    }

    private func applyUnifiedRestore(_ plan: CommunityMacBackupRestore) {
        guard !isApplyingRestore else { return }
        isApplyingRestore = true
        let catalogues = pendingCatalogues
        Task {
            defer { isApplyingRestore = false }
            do {
                let report = try await plan.apply(
                    library: library, history: history, covers: covers,
                    includeSourcePreferences: restoreSourcePreferences
                )
                if !catalogues.isEmpty {
                    libraryUpdates.recordMissingCatalogues(catalogues, allowedWorks: Set(library.entries.map(\.id)))
                }
                libraryUpdates.scheduleMissingCataloguesBackfill(in: library)
                restoreStage = .unifiedFinished(report)
            } catch {
                restoreStage = .failed((error as? CommunityMacBackup.Failure)?.localizedDescription ?? error.localizedDescription)
            }
        }
    }

    @ViewBuilder
    private func upstreamSourceListsSection(_ lists: CommunityBackupSourceLists) -> some View {
        let selectedCount = lists.available.filter { selectedSourceLists.contains($0) }.count
        let remaining = remainingSourceListCapacity
        let exceedsCapacity = selectedCount > remaining

        Section {
            LabeledContent("本机容量", value: "\(savedSourceLists.count) / \(CommunityCustomIndex.maxCount)（还可添加 \(remaining) 个）")
            LabeledContent("可添加地址", value: "\(lists.available.count)")
            if !lists.alreadySaved.isEmpty {
                LabeledContent("本机已有", value: "\(lists.alreadySaved.count)")
            }
            if lists.duplicateCount > 0 {
                LabeledContent("备份中重复（已去重）", value: "\(lists.duplicateCount)")
            }
            if lists.invalidCount > 0 {
                LabeledContent("无效或受限条目（已丢弃）", value: "\(lists.invalidCount)")
            }
            if lists.overflowCount > 0 {
                LabeledContent("超出单次预览上限（未读取）", value: "\(lists.overflowCount)")
            }
            if lists.malformedContainer {
                Text("备份中的 sourceLists 字段格式异常，已安全跳过。")
                    .font(.footnote)
                    .foregroundStyle(.orange)
            }

            ForEach(lists.available, id: \.self) { url in
                Toggle(isOn: Binding(
                    get: { selectedSourceLists.contains(url) },
                    set: { checked in
                        if checked { selectedSourceLists.insert(url) }
                        else { selectedSourceLists.remove(url) }
                    }
                )) {
                    VStack(alignment: .leading, spacing: 2) {
                        Text(verbatim: url.absoluteString)
                            .font(.footnote.monospaced())
                        Text("地址尚未联网验证")
                            .font(.caption2)
                            .foregroundStyle(.secondary)
                    }
                }
            }

            if exceedsCapacity {
                Text("已选 \(selectedCount) 个，超出剩余容量 \(remaining) 个（上限 \(CommunityCustomIndex.maxCount) 个）。请减少选择或先移除旧索引。")
                    .font(.footnote)
                    .foregroundStyle(.red)
            }

            if !lists.available.isEmpty {
                Button("保存所选索引（\(selectedCount)）…") {
                    showsSourceListConfirmation = true
                }
                .disabled(selectedCount == 0 || exceedsCapacity)

                if selectedCount > 0 {
                    Button("清空选择", role: .destructive) {
                        selectedSourceLists.removeAll()
                    }
                }
            }

            if !lists.alreadySaved.isEmpty {
                DisclosureGroup("本机已有索引（\(lists.alreadySaved.count)）") {
                    ForEach(lists.alreadySaved, id: \.self) { url in
                        Text(verbatim: url.absoluteString)
                            .font(.footnote.monospaced())
                            .foregroundStyle(.secondary)
                    }
                }
            }

            Button("管理自定义图源索引…") {
                showsCustomIndexes = true
            }

            if let sourceListFeedback {
                Text(sourceListFeedback.message)
                    .font(.footnote)
                    .foregroundStyle(sourceListFeedback.isError ? .red : .secondary)
            }
        } header: {
            Text("图源索引订阅（可选恢复）")
        } footer: {
            Text("备份内容不可信，预览不联网，默认不勾选。无效或含凭据的地址已直接丢弃且不展示。确认后仅保存公开 HTTPS 地址，不覆盖已有配置，也不自动安装插件或登录；保存后请在「自定义图源索引」中手动打开核验内容。")
        }
    }

    private func applySourceLists(_ plan: CommunityBackupSourceLists) {
        let chosen = selectedSourceLists
        do {
            let result = try plan.apply(selected: chosen)
            savedSourceLists = CommunityCustomIndex.saved()
            selectedSourceLists.removeAll()
            if result.added.isEmpty {
                sourceListFeedback = ("未新增图源索引：所选地址已在本机列表中。", false)
            } else if result.alreadySavedCount > 0 {
                sourceListFeedback = ("已保存 \(result.added.count) 个图源索引地址（另有 \(result.alreadySavedCount) 个已存在）。地址已保存但内容尚未联网验证，请在「自定义图源索引」中打开核验。", false)
            } else {
                sourceListFeedback = ("已保存 \(result.added.count) 个图源索引地址。地址已保存但内容尚未联网验证，请在「自定义图源索引」中打开核验。", false)
            }
        } catch {
            savedSourceLists = CommunityCustomIndex.saved()
            selectedSourceLists.subtract(Set(savedSourceLists))
            sourceListFeedback = ("未保存任何索引：\(error.localizedDescription)", true)
        }
    }

    private func applyUpstream(_ action: CommunityBackupImport) {
        guard !isApplyingRestore, !upstreamAppliedSections.contains(action.kind) else { return }
        isApplyingRestore = true
        Task {
            defer { isApplyingRestore = false }
            do {
                let added = try await action.apply(library: library, history: history, covers: covers)
                if action.kind == .library, added > 0 {
                    libraryUpdates.scheduleMissingCataloguesBackfill(in: library)
                }
                upstreamAppliedSections.insert(action.kind)
                upstreamFeedback = "已导入 \(added) \(action.kind.unit)。"
            } catch { upstreamFeedback = "导入失败：\(error.localizedDescription)" }
        }
    }
}
