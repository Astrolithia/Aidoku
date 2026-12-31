import SwiftUI
import UniformTypeIdentifiers

struct CommunityBackupPreviewView: View {
    var initialURL: URL? = nil
    var onSelectBackup: ((URL) -> Void)? = nil
    private struct Request: Identifiable {
        let id = UUID()
        let url: URL
    }

    private enum Phase {
        case chooseFile
        case loading
        case preview(CommunityBackupPreview)
        case failed(String)
    }

    private typealias ImportAction = CommunityBackupImport

    private enum ImportFeedback {
        case completed(ImportAction.Kind, added: Int, remaining: Int)
        case failed(String)
    }

    @Environment(\.dismiss) private var dismiss
    @EnvironmentObject private var library: CommunityLibrary
    @EnvironmentObject private var history: CommunityReadingHistory
    @EnvironmentObject private var covers: CommunityCoverOverrides
    @EnvironmentObject private var libraryUpdates: CommunityLibraryUpdates
    @State private var importing = false
    @State private var showsPicker = false
    @State private var request: Request?
    @State private var phase: Phase = .chooseFile
    @State private var showsImportConfirmation = false
    @State private var pendingImport: ImportAction?
    @State private var finishedImports: Set<ImportAction.Kind> = []
    @State private var importFeedback: ImportFeedback?
    @State private var savedSourceLists: [URL] = CommunityCustomIndex.saved()
    @State private var selectedSourceLists: Set<URL> = []
    @State private var showsSourceListConfirmation = false
    @State private var sourceListFeedback: (message: String, isError: Bool)?
    @State private var showsCustomIndexes = false

    private let backupType = UTType.aidokuBackup

    private var currentPreview: CommunityBackupPreview? {
        if case .preview(let preview) = phase { return preview }
        return nil
    }

    private func liveSourceLists(_ preview: CommunityBackupPreview) -> CommunityBackupSourceLists {
        preview.sourceLists.reconciled(with: savedSourceLists)
    }

    private var remainingSourceListCapacity: Int {
        max(0, CommunityCustomIndex.maxCount - savedSourceLists.count)
    }

    private var availableImports: [ImportAction] {
        guard case .preview(let preview) = phase, let reconciliation = preview.reconciliation else { return [] }
        let actions: [ImportAction] = [
            .library(reconciliation.libraryMerge), .categories(preview.categories), .readMarks(reconciliation.readMarks), .resumePages(reconciliation.resumePages),
            .history(reconciliation.historyMerge)
        ]
        return actions.filter { $0.count > 0 && !finishedImports.contains($0.kind) }
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            HStack {
                Text("预览 Aidoku 备份").font(.headline)
                Spacer()
                Button("完成") { dismiss() }
                    .font(.callout)
                    .frame(minHeight: ShioriMacGlass.controlHeight)
                    .buttonStyle(.glass)
                    .keyboardShortcut(.cancelAction)
            }
            Text("选择文件只会预览；确认后才会新增所选数据，不覆盖本机记录。")
                .font(.subheadline)
                .foregroundStyle(.secondary)

            switch phase {
            case .chooseFile:
                ContentUnavailableView("选择 .aib 文件", systemImage: "doc", description: Text("使用原版 Aidoku 导出的备份。"))
            case .loading:
                ProgressView("正在读取备份…")
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
            case .preview(let preview):
                summary(preview)
            case .failed(let message):
                ContentUnavailableView("无法预览备份", systemImage: "exclamationmark.triangle", description: Text(message))
            }

            if let importFeedback { importStatus(importFeedback) }
            GlassEffectContainer(spacing: 10) {
                HStack(spacing: 10) {
                    Button("选择备份…", systemImage: "folder") { showsPicker = true }
                        .font(.callout)
                        .frame(minHeight: ShioriMacGlass.controlHeight)
                        .buttonStyle(.glass)
                    Spacer()
                    if !availableImports.isEmpty {
                        Menu("导入…", systemImage: "square.and.arrow.down") {
                            ForEach(availableImports, id: \.kind) { action in
                                Button(action.title) {
                                    pendingImport = action
                                    showsImportConfirmation = true
                                }
                            }
                        }
                        .font(.callout)
                        .frame(minHeight: ShioriMacGlass.controlHeight)
                        .buttonStyle(.glassProminent)
                    }
                }
            }
        }
        .padding(16)
        .frame(width: 560, height: 600)
        .disabled(importing)
        .interactiveDismissDisabled(importing)
        .overlay { if importing { ProgressView("正在导入…") } }
        .fileImporter(isPresented: $showsPicker, allowedContentTypes: [backupType], onCompletion: selectFile)
        .alert("确认导入？", isPresented: $showsImportConfirmation, presenting: pendingImport) { action in
            Button("取消", role: .cancel) { pendingImport = nil }
            Button("确认导入") { applyImport(action) }
        } message: { action in
            Text(action.confirmation)
        }
        .alert("确认保存所选图源索引？", isPresented: $showsSourceListConfirmation) {
            Button("取消", role: .cancel) {}
            Button("确认保存") {
                if let preview = currentPreview {
                    applySourceLists(liveSourceLists(preview))
                }
            }
        } message: {
            let count = selectedSourceLists.count
            Text("将把所选 \(count.formatted()) 个 HTTPS 索引地址追加到本机「自定义图源索引」，不会覆盖已有配置，也不会联网验证、登录或自动安装插件。保存后请前往「自定义图源索引」逐项核验。")
        }
        .sheet(isPresented: $showsCustomIndexes) {
            CommunityCustomIndexesView()
        }
        .onReceive(NotificationCenter.default.publisher(for: CommunityCustomIndex.changed)) { _ in
            savedSourceLists = CommunityCustomIndex.saved()
            let savedSet = Set(savedSourceLists)
            selectedSourceLists.subtract(savedSet)
        }
        .task {
            if let initialURL, request == nil {
                phase = .loading
                request = Request(url: initialURL)
            }
        }
        .task(id: request?.id) {
            if let request { await inspect(request.url) }
        }
    }

    private func selectFile(_ result: Result<URL, Error>) {
        importFeedback = nil
        pendingImport = nil
        finishedImports.removeAll()
        selectedSourceLists.removeAll()
        showsSourceListConfirmation = false
        sourceListFeedback = nil
        switch result {
        case .success(let url):
            if let onSelectBackup {
                onSelectBackup(url)
            } else {
                phase = .loading
                request = Request(url: url)
            }
        case .failure(let error):
            request = nil
            phase = .failed(error.localizedDescription)
        }
    }

    private func inspect(_ url: URL) async {
        let installed = (try? CommunitySourceLoader.installedSources()).map { Set($0.map(\.id)) }
        let localBooks = (try? library.backupBooks()) ?? []
        let local = CommunityBackupReconciliation.LocalSnapshot(
            library: library.loadError == nil ? Set(library.entries.compactMap { entry in
                CommunityBackupReconciliation.WorkID(sourceID: entry.sourceID, mangaKey: entry.mangaKey)
            }) : nil,
            history: history.backupChapterIDs,
            historyCount: history.entries.count,
            libraryMetadata: Dictionary(localBooks.map { ($0.id, $0) }, uniquingKeysWith: { first, _ in first })
        )
        let currentSaved = CommunityCustomIndex.saved()
        savedSourceLists = currentSaved
        selectedSourceLists.removeAll()
        sourceListFeedback = nil
        do {
            let preview = try await CommunityBackupPreview.read(
                from: url, installedSourceIDs: installed, local: local, savedSourceLists: currentSaved
            )
            guard !Task.isCancelled else { return }
            phase = .preview(preview)
        } catch {
            guard !Task.isCancelled else { return }
            phase = .failed(error.localizedDescription)
        }
    }

    private func applyImport(_ action: ImportAction) {
        pendingImport = nil
        guard !importing, !finishedImports.contains(action.kind) else { return }
        importing = true
        Task {
            defer { importing = false }
            do {
                let added = try await action.apply(library: library, history: history, covers: covers)
                if action.kind == .library, added > 0 {
                    libraryUpdates.scheduleMissingCataloguesBackfill(in: library)
                }
                finishedImports.insert(action.kind)
                importFeedback = .completed(action.kind, added: added, remaining: action.count - added)
            } catch { importFeedback = .failed(error.localizedDescription) }
        }
    }

    @ViewBuilder
    private func importStatus(_ feedback: ImportFeedback) -> some View {
        switch feedback {
        case .completed(let kind, let added, let remaining):
            if added == 0 {
                Text("未新增\(kind.name)：本机已有相关记录，或对应图源已不可用。")
                    .font(.callout)
            } else if remaining > 0 {
                Text("已新增 \(added.formatted()) \(kind.unit)；另有 \(remaining.formatted()) \(kind.unit)在复核时跳过。")
                    .font(.callout)
            } else {
                Text("已新增 \(added.formatted()) \(kind.unit)。")
                    .font(.callout)
            }
        case .failed(let message):
            Text("导入失败：\(message)")
                .font(.callout)
                .foregroundStyle(.red)
        }
    }

    private func summary(_ preview: CommunityBackupPreview) -> some View {
        Form {
            Section("备份信息") {
                LabeledContent("名称", value: preview.name ?? request?.url.lastPathComponent ?? "Aidoku")
                    .lineLimit(1)
                LabeledContent("备份时间", value: preview.date.formatted(date: .abbreviated, time: .shortened))
                if let version = preview.version { LabeledContent("备份版本", value: version) }
            }

            if let reconciliation = preview.reconciliation {
                Section {
                    reconciliationSummary("书库作品", reconciliation.library)
                    if !reconciliation.libraryMerge.additions.isEmpty {
                        plannedLibraryAdditions(reconciliation.libraryMerge.additions)
                    }
                    if !preview.categories.isEmpty {
                        DisclosureGroup("普通分类（\(preview.categories.count)）") {
                            ForEach(preview.categories, id: \.name) { item in
                                LabeledContent(item.name, value: "\(item.members.count) 部")
                            }
                        }
                    }
                    reconciliationSummary("章节进度（仅对账）", reconciliation.progress)
                    reconciliationSummary("已读标记（可导入）", reconciliation.readMarksSummary)
                    reconciliationSummary("续读页码（待核对）", reconciliation.resumeSummary)
                } header: {
                    Text(finishedImports.isEmpty ? "导入对账（仅预览）" : "导入前对账")
                } footer: {
                    Text("先导入书库，再导入分类。同名分类复用，不修改已有归类。打开漫画后核对总页数；原版小说文字位置暂不导入。")
                }
                Section {
                    reconciliationSummary("阅读历史", reconciliation.historySummary)
                    if !reconciliation.historyMerge.additions.isEmpty {
                        plannedHistoryAdditions(reconciliation.historyMerge.additions)
                    }
                } header: {
                    Text("历史迁移")
                } footer: {
                    Text("历史上限 \(CommunityBackupHistoryMerge.capacity) 条。只填补空位，不删除本机历史。如需补回进度，请先导入已读标记和续读页码。")
                }
            }

            Section("备份数据摘要") {
                count("书库作品", preview.counts.library)
                count("分类", preview.counts.categories)
                count("历史记录", preview.counts.history)
                count("有进度或已读的章节", preview.counts.readingProgress)
                count("其中已读的章节", preview.counts.completed)
                count("章节资料", preview.counts.chapterMetadata)
                count("涉及图源", preview.sourceCount)
            }

            if let missing = preview.missingSourceIDs {
                if !missing.isEmpty {
                    Section("本机缺少的图源") { sourceIDs(missing) }
                }
            } else {
                Section("图源检查") {
                    Text("暂时无法读取本机已安装的图源。")
                        .foregroundStyle(.secondary)
                }
            }

            if !preview.unsupportedSourceIDs.isEmpty {
                Section("暂不支持的内建或自定义图源") { sourceIDs(preview.unsupportedSourceIDs) }
            }

            let lists = liveSourceLists(preview)
            if !lists.isEmpty {
                sourceListsSection(lists)
            }

            if !preview.unsupportedSections.isEmpty {
                Section("本次只识别、不读取的数据") {
                    ForEach(preview.unsupportedSections, id: \.self) { Text($0) }
                }
            }
        }
        .formStyle(.grouped)
    }

    private func plannedLibraryAdditions(_ books: [CommunityBackupLibraryMerge.Book]) -> some View {
        DisclosureGroup("预计新增作品") {
            ForEach(books.prefix(10), id: \.id) { book in
                LabeledContent(book.title, value: book.id.sourceID)
            }
            if books.count > 10 {
                Text("此处仅显示预计新增的前 10 部作品。")
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }
        }
    }

    private func plannedHistoryAdditions(_ entries: [CommunityBackupHistoryMerge.Entry]) -> some View {
        DisclosureGroup("预计补入的历史") {
            ForEach(entries.prefix(5), id: \.id) { entry in
                LabeledContent(
                    "\(entry.book.title) · \(entry.chapterTitle)",
                    value: entry.dateRead.formatted(date: .abbreviated, time: .shortened)
                )
                .lineLimit(1)
            }
            if entries.count > 5 {
                Text("此处仅显示预计补入的前 5 条记录。")
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }
        }
    }

    @ViewBuilder
    private func reconciliationSummary(_ title: String, _ summary: CommunityBackupReconciliation.Summary) -> some View {
        let totals = "新增 \(summary[.add].formatted()) · 保留 \(summary[.keepLocal].formatted()) · 跳过 \(summary.skipped.formatted())"
        let breakdown = CommunityBackupReconciliation.Outcome.allCases.filter { $0.isSkipped && summary[$0] > 0 }
        if breakdown.isEmpty {
            LabeledContent(title, value: totals)
        } else {
            DisclosureGroup {
                ForEach(breakdown, id: \.self) { reason in
                    count(reasonLabel(reason), summary[reason])
                }
            } label: {
                LabeledContent(title, value: totals)
            }
        }
    }

    private func reasonLabel(_ reason: CommunityBackupReconciliation.Outcome) -> String {
        switch reason {
        case .add: "预计新增"
        case .keepLocal: "保留本机记录"
        case .duplicate: "备份中重复"
        case .invalidIdentity: "作品或章节标识缺失"
        case .invalidPageRange: "缺少总页数或页码不合法"
        case .missingSource: "本机缺少对应图源"
        case .unsupportedSource: "暂不支持的图源"
        case .missingMetadata: "备份中缺少作品资料"
        case .unknownSourceStatus: "暂无法确认图源安装状态"
        case .unknownLocalStatus: "无法读取本机对应记录"
        case .invalidHistoryDate: "缺少有效的阅读日期"
        case .historyCapacity: "本机历史没有空位"
        }
    }

    private func count(_ title: String, _ value: Int) -> some View {
        LabeledContent(title, value: value.formatted())
    }

    private func sourceListsSection(_ lists: CommunityBackupSourceLists) -> some View {
        let selected = lists.available.filter { selectedSourceLists.contains($0) }
        let selectedCount = selected.count
        let remaining = remainingSourceListCapacity
        let exceedsCapacity = selectedCount > remaining

        return Section {
            LabeledContent("本机容量", value: "\(savedSourceLists.count) / \(CommunityCustomIndex.maxCount)（还可添加 \(remaining) 个）")
            count("可添加地址", lists.available.count)
            if !lists.alreadySaved.isEmpty {
                count("本机已有", lists.alreadySaved.count)
            }
            if lists.duplicateCount > 0 {
                count("备份中重复（已去重）", lists.duplicateCount)
            }
            if lists.invalidCount > 0 {
                count("无效或受限条目（已丢弃）", lists.invalidCount)
            }
            if lists.overflowCount > 0 {
                count("超出单次预览上限（未读取）", lists.overflowCount)
            }
            if lists.malformedContainer {
                Text("备份中的 sourceLists 字段格式异常，已安全跳过。")
                    .font(.callout)
                    .foregroundStyle(.orange)
            }

            if !lists.available.isEmpty {
                ForEach(lists.available, id: \.self) { url in
                    Toggle(isOn: Binding(
                        get: { selectedSourceLists.contains(url) },
                        set: { checked in
                            if checked { selectedSourceLists.insert(url) }
                            else { selectedSourceLists.remove(url) }
                        }
                    )) {
                        HStack(spacing: 8) {
                            Text(verbatim: url.absoluteString)
                                .font(.callout.monospaced())
                                .lineLimit(2)
                                .textSelection(.enabled)
                            Spacer(minLength: 4)
                            ShioriMacGlassTag(text: "未验证", size: .compact)
                        }
                    }
                    .toggleStyle(.checkbox)
                }

                if exceedsCapacity {
                    Text("已选 \(selectedCount) 个，超出剩余容量 \(remaining) 个（上限 \(CommunityCustomIndex.maxCount) 个）。请减少勾选或先移除已有索引。")
                        .font(.callout)
                        .foregroundStyle(.red)
                }

                GlassEffectContainer(spacing: 8) {
                    HStack(spacing: 8) {
                        if selectedCount > 0 {
                            Button("清空选择") {
                                selectedSourceLists.removeAll()
                            }
                            .font(.callout)
                            .frame(minHeight: ShioriMacGlass.controlHeight)
                            .buttonStyle(.glass)
                        }
                        Button("保存所选索引（\(selectedCount)）…") {
                            showsSourceListConfirmation = true
                        }
                        .font(.callout)
                        .frame(minHeight: ShioriMacGlass.controlHeight)
                        .buttonStyle(.glassProminent)
                        .disabled(selectedCount == 0 || exceedsCapacity)
                        Spacer()
                        Button("自定义图源索引…") {
                            showsCustomIndexes = true
                        }
                        .font(.callout)
                        .frame(minHeight: ShioriMacGlass.controlHeight)
                        .buttonStyle(.glass)
                    }
                }
            } else {
                Button("管理自定义图源索引…") {
                    showsCustomIndexes = true
                }
                .font(.callout)
                .frame(minHeight: ShioriMacGlass.controlHeight)
                .buttonStyle(.glass)
            }

            if !lists.alreadySaved.isEmpty {
                DisclosureGroup("本机已有索引（\(lists.alreadySaved.count)）") {
                    ForEach(lists.alreadySaved, id: \.self) { url in
                        Text(verbatim: url.absoluteString)
                            .font(.callout.monospaced())
                            .foregroundStyle(.secondary)
                            .textSelection(.enabled)
                    }
                }
            }

            if let sourceListFeedback {
                Text(sourceListFeedback.message)
                    .font(.callout)
                    .foregroundStyle(sourceListFeedback.isError ? .red : .secondary)
            }
        } header: {
            Text("图源索引订阅（可选恢复）")
        } footer: {
            Text("备份中的索引地址不可信，预览不联网，默认不勾选。无效或含凭据的地址已直接丢弃且不展示。确认后仅保存公开 HTTPS 地址，不覆盖已有配置，也不自动安装插件或登录；地址已保存不代表内容已验证，请在「自定义图源索引」中手动打开核验。")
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

    private func sourceIDs(_ ids: [String]) -> some View {
        ForEach(ids, id: \.self) { id in
            Text(id).font(.callout.monospaced()).textSelection(.enabled)
        }
    }
}
