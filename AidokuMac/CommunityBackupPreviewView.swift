import SwiftUI
import UniformTypeIdentifiers

struct CommunityBackupPreviewView: View {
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

    @Environment(\.dismiss) private var dismiss
    @EnvironmentObject private var library: CommunityLibrary
    @EnvironmentObject private var history: CommunityReadingHistory
    @State private var showsPicker = false
    @State private var request: Request?
    @State private var phase: Phase = .chooseFile

    private let backupType = UTType(filenameExtension: "aib", conformingTo: .data) ?? .data

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            HStack {
                Text("预览 Aidoku 备份").font(.headline)
                Spacer()
                Button("完成") { dismiss() }
                    .keyboardShortcut(.cancelAction)
            }
            Text("仅查看备份，不会导入或修改本机的数据。")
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

            HStack {
                Button("选择备份…", systemImage: "folder") { showsPicker = true }
                Spacer()
            }
        }
        .padding(16)
        .frame(width: 520, height: 550)
        .fileImporter(isPresented: $showsPicker, allowedContentTypes: [backupType], onCompletion: selectFile)
        .task(id: request?.id) {
            if let request { await inspect(request.url) }
        }
    }

    private func selectFile(_ result: Result<URL, Error>) {
        switch result {
        case .success(let url):
            phase = .loading
            request = Request(url: url)
        case .failure(let error):
            request = nil
            phase = .failed(error.localizedDescription)
        }
    }

    private func inspect(_ url: URL) async {
        let installed = (try? CommunitySourceLoader.installedSources()).map { Set($0.map(\.id)) }
        let local = CommunityBackupReconciliation.LocalSnapshot(
            library: library.loadError == nil ? Set(library.entries.compactMap { entry in
                CommunityBackupReconciliation.WorkID(sourceID: entry.sourceID, mangaKey: entry.mangaKey)
            }) : nil,
            history: history.storageError == nil ? Set(history.entries.compactMap { entry in
                CommunityBackupReconciliation.ChapterID(
                    work: .init(sourceID: entry.manga.sourceID, mangaKey: entry.manga.mangaKey), chapterKey: entry.chapterKey
                )
            }) : nil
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

    private func summary(_ preview: CommunityBackupPreview) -> some View {
        Form {
            Section("备份信息") {
                LabeledContent("名称", value: preview.name ?? request?.url.lastPathComponent ?? "Aidoku")
                    .lineLimit(1)
                LabeledContent("备份时间", value: preview.date.formatted(date: .abbreviated, time: .shortened))
                if let version = preview.version { LabeledContent("原版版本", value: version) }
            }

            if let reconciliation = preview.reconciliation {
                Section {
                    reconciliationSummary("书库作品", reconciliation.library)
                    if !reconciliation.libraryMerge.additions.isEmpty {
                        plannedLibraryAdditions(reconciliation.libraryMerge.additions)
                    }
                    reconciliationSummary("章节进度", reconciliation.progress)
                } header: {
                    Text("导入对账（仅预览）")
                } footer: {
                    Text("保留本机已有记录。只按本机数据估算，不会确认图源上的作品或章节是否仍可用。分类与历史不在本次对账范围内。")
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
        case .missingSource: "本机缺少对应图源"
        case .unsupportedSource: "暂不支持的图源"
        case .missingMetadata: "备份中缺少作品资料"
        case .unknownSourceStatus: "暂无法确认图源安装状态"
        case .unknownLocalStatus: "无法读取本机对应记录"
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
