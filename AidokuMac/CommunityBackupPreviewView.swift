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

    private enum ImportAction {
        enum Kind: Hashable {
            case library, readMarks, resumePages

            var name: String {
                switch self {
                case .library: "作品"
                case .readMarks: "已读标记"
                case .resumePages: "续读页码"
                }
            }

            var unit: String { (self == .library ? "部" : "条") + name }
        }

        case library(CommunityBackupLibraryMerge)
        case readMarks(CommunityBackupReadMarks)
        case resumePages(CommunityBackupResumePages)

        var kind: Kind {
            switch self {
            case .library: .library
            case .readMarks: .readMarks
            case .resumePages: .resumePages
            }
        }

        var count: Int {
            switch self {
            case .library(let plan): plan.additions.count
            case .readMarks(let plan): plan.chapters.count
            case .resumePages(let plan): plan.entries.count
            }
        }

        var title: String {
            switch self {
            case .library: "导入书库…"
            case .readMarks: "导入已读标记…"
            case .resumePages: "导入续读页码…"
            }
        }

        var confirmation: String {
            let estimate = "预计最多新增 \(count.formatted()) \(kind.unit)。"
            switch self {
            case .library: return estimate + "不会覆盖本机作品，也不会写入章节进度、历史、分类或设置。"
            case .readMarks: return estimate + "只补充已读标记，保留本机已有进度和历史，不导入续读页码。"
            case .resumePages: return estimate + "只补充本机缺失的续读记录，实际打开时只有漫画总页数一致才会跳页。不会迁移小说文字位置。"
            }
        }
    }

    private enum ImportFeedback {
        case completed(ImportAction.Kind, added: Int, remaining: Int)
        case failed(String)
    }

    @Environment(\.dismiss) private var dismiss
    @EnvironmentObject private var library: CommunityLibrary
    @EnvironmentObject private var history: CommunityReadingHistory
    @State private var showsPicker = false
    @State private var request: Request?
    @State private var phase: Phase = .chooseFile
    @State private var showsImportConfirmation = false
    @State private var pendingImport: ImportAction?
    @State private var finishedImports: Set<ImportAction.Kind> = []
    @State private var importFeedback: ImportFeedback?

    private let backupType = UTType.aidokuBackup

    private var availableImports: [ImportAction] {
        guard case .preview(let preview) = phase, let reconciliation = preview.reconciliation else { return [] }
        let actions: [ImportAction] = [
            .library(reconciliation.libraryMerge), .readMarks(reconciliation.readMarks), .resumePages(reconciliation.resumePages)
        ]
        return actions.filter { $0.count > 0 && !finishedImports.contains($0.kind) }
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            HStack {
                Text("预览 Aidoku 备份").font(.headline)
                Spacer()
                Button("完成") { dismiss() }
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
            HStack {
                Button("选择备份…", systemImage: "folder") { showsPicker = true }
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
                }
            }
        }
        .padding(16)
        .frame(width: 520, height: 550)
        .fileImporter(isPresented: $showsPicker, allowedContentTypes: [backupType], onCompletion: selectFile)
        .alert("确认导入？", isPresented: $showsImportConfirmation, presenting: pendingImport) { action in
            Button("取消", role: .cancel) { pendingImport = nil }
            Button("确认导入") { applyImport(action) }
        } message: { action in
            Text(action.confirmation)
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
        do {
            let preview = try await CommunityBackupPreview.read(from: url, installedSourceIDs: installed, local: local)
            guard !Task.isCancelled else { return }
            phase = .preview(preview)
        } catch {
            guard !Task.isCancelled else { return }
            phase = .failed(error.localizedDescription)
        }
    }

    private func applyImport(_ action: ImportAction) {
        defer { pendingImport = nil }
        guard !finishedImports.contains(action.kind) else { return }
        do {
            let added: Int
            switch action {
            case .library(let plan):
                added = try library.importBackup(plan)
            case .readMarks(let plan):
                let installed = try Set(CommunitySourceLoader.installedSources().map(\.id))
                added = try plan.apply(installedSources: installed, localHistory: history.backupChapterIDs, in: .standard)
            case .resumePages(let plan):
                let installed = try Set(CommunitySourceLoader.installedSources().map(\.id))
                added = try plan.apply(installedSources: installed, localHistory: history.backupChapterIDs, in: .standard)
            }
            finishedImports.insert(action.kind)
            importFeedback = .completed(action.kind, added: added, remaining: action.count - added)
        } catch {
            importFeedback = .failed(error.localizedDescription)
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
                    reconciliationSummary("章节进度（仅对账）", reconciliation.progress)
                    reconciliationSummary("已读标记（可导入）", reconciliation.readMarksSummary)
                    reconciliationSummary("续读页码（待核对）", reconciliation.resumeSummary)
                } header: {
                    Text(finishedImports.isEmpty ? "导入对账（仅预览）" : "导入前对账")
                } footer: {
                    Text("保留本机已有记录。打开漫画后才核对总页数；小说文字位置和分类暂不导入。")
                }
                Section {
                    reconciliationSummary("阅读历史", reconciliation.historySummary)
                    if !reconciliation.historyMerge.additions.isEmpty {
                        plannedHistoryAdditions(reconciliation.historyMerge.additions)
                    }
                } header: {
                    Text("历史迁移（仅预览）")
                } footer: {
                    Text("历史上限 \(CommunityBackupHistoryMerge.capacity) 条。只用备份里较新的记录填补空位，不会删除本机历史，也不写入续读进度。")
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

    private func sourceIDs(_ ids: [String]) -> some View {
        ForEach(ids, id: \.self) { id in
            Text(id).font(.callout.monospaced()).textSelection(.enabled)
        }
    }
}
