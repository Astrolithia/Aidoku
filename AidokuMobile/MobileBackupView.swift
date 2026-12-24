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

    @State private var isExporting = false
    @State private var exportDocument: MobileAIBBackupDocument?
    @State private var exportFilename = "AidokuPlus-backup.aib"
    @State private var showsExporter = false
    @State private var exportMessage: String?
    @State private var exportFailed = false

    @State private var showsImporter = false
    @State private var restoreStage: RestoreStage = .idle
    @State private var isApplyingRestore = false
    @State private var upstreamAppliedSections: Set<String> = []
    @State private var upstreamFeedback: String?

    var body: some View {
        Form {
            Section {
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
                    Label("选择 .aib 备份预览并无损合并…", systemImage: "arrow.counterclockwise")
                }
                .disabled(isExporting || isApplyingRestore)

                if let exportMessage {
                    Text(exportMessage)
                        .font(.footnote)
                        .foregroundStyle(exportFailed ? .red : .secondary)
                }
            } header: {
                Text("Aidoku+ ↔ AidokuMac 统一备份")
            } footer: {
                Text("导出的 .aib 包含书库、分类、章节进度（含小说 UTF-16 偏移）与自定义封面，不包含账号密码或离线章节。恢复始终采用无损合并，本机已有数据优先，绝不清空现有书库。")
            }

            restoreSection
        }
        .navigationTitle("备份与恢复")
        .navigationBarTitleDisplayMode(.inline)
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
        .fileImporter(
            isPresented: $showsImporter,
            allowedContentTypes: [.mobileAidokuBackup, .mobileAidokuMacBackup]
        ) { result in
            switch result {
            case .success(let url):
                Task { await inspectBackup(url) }
            case .failure(let error):
                restoreStage = .failed("无法打开备份文件：\(error.localizedDescription)")
            }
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
            Section("无损合并预览（AidokuMac / Aidoku+ 格式）") {
                LabeledContent("备份时间", value: plan.createdAt.formatted(date: .abbreviated, time: .shortened))
                LabeledContent("将新增作品", value: "\(plan.books.count)")
                LabeledContent("将新增分类", value: "\(plan.categories.filter(\.canCreate).count)")
                LabeledContent("将补回作品归类", value: "\(plan.categories.reduce(0) { $0 + $1.members.count })")
                LabeledContent("将补回章节进度", value: "\(plan.progress.count)")
                LabeledContent("将补回自定义封面", value: "\(plan.covers.count)")

                if plan.keptProgress > 0 || plan.keptCovers > 0 {
                    Text("已自动保护本机 \(plan.keptProgress) 条阅读进度和 \(plan.keptCovers) 张已有封面，不会被覆盖。")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }
                if plan.historyUnavailable {
                    Text("本机历史记录暂不可读，为保护现有进度，本次不会写入章节进度。")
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
                            Text(plan.hasChanges ? "确认无损合并恢复" : "本机已包含全部内容")
                                .fontWeight(.semibold)
                        }
                        Spacer()
                    }
                }
                .disabled(!plan.hasChanges || isApplyingRestore)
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
                LabeledContent("补回自定义封面", value: "\(report.covers)")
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
                LabeledContent("涉及图源", value: "\(preview.sourceCount)")
            }

            if let reconciliation = preview.reconciliation {
                Section("按需无损导入") {
                    let newBooks = reconciliation.libraryMerge.additions.count
                    Button("导入缺失的书库作品（\(newBooks) 部）") {
                        applyUpstreamLibrary(reconciliation.libraryMerge)
                    }
                    .disabled(newBooks == 0 || upstreamAppliedSections.contains("library"))

                    let newReadMarks = reconciliation.readMarks.chapters.count
                    Button("补回已读章节标记（\(newReadMarks) 话）") {
                        applyUpstreamReadMarks(reconciliation.readMarks)
                    }
                    .disabled(newReadMarks == 0 || upstreamAppliedSections.contains("readMarks"))

                    let newResumes = reconciliation.resumePages.entries.count
                    Button("补回漫画续读页码（\(newResumes) 话）") {
                        applyUpstreamResumePages(reconciliation.resumePages)
                    }
                    .disabled(newResumes == 0 || upstreamAppliedSections.contains("resumePages"))

                    if let upstreamFeedback {
                        Text(upstreamFeedback)
                            .font(.footnote)
                            .foregroundStyle(.secondary)
                    }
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
                let state = try library.macBackupState()
                let books = state.entries.map {
                    CommunityMacBackup.Book(
                        id: $0.id,
                        title: $0.title,
                        sourceName: $0.sourceName,
                        viewer: Int($0.viewer.rawValue)
                    )
                }
                let ids = Set(books.map(\.id))
                let categories = state.categories.categories.map {
                    CommunityMacBackup.Category(id: $0.id, name: $0.name, members: Array($0.members.intersection(ids)))
                }
                let progress = CommunityChapterProgress.macBackupProgress(for: ids)
                covers.reload()
                var customFiles: [CommunityMacBackup.Work: URL] = [:]
                for id in ids {
                    if let file = covers.customURL(for: id) { customFiles[id] = file }
                }
                let version = Bundle.main.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String
                let data = try await CommunityMacBackup.encode(
                    books: books,
                    categories: categories,
                    progress: progress,
                    coverURLs: customFiles,
                    appVersion: version
                )
                let formatter = DateFormatter()
                formatter.locale = Locale(identifier: "en_US_POSIX")
                formatter.dateFormat = "yyyy-MM-dd_HH-mm-ss"
                exportFilename = "AidokuPlus-\(formatter.string(from: .now)).\(CommunityMacBackup.fileExtension)"
                exportDocument = MobileAIBBackupDocument(data: data)
                showsExporter = true
            } catch {
                exportFailed = true
                exportMessage = (error as? CommunityMacBackup.Failure)?.localizedDescription ?? "导出备份失败：\(error.localizedDescription)"
            }
        }
    }

    private func inspectBackup(_ url: URL) async {
        restoreStage = .reading
        upstreamAppliedSections.removeAll()
        upstreamFeedback = nil
        let accessed = url.startAccessingSecurityScopedResource()
        defer {
            if accessed { url.stopAccessingSecurityScopedResource() }
        }
        do {
            if let unified = try await CommunityMacBackup.openIfSupported(url) {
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
                let preview = try await CommunityBackupPreview.read(from: url, installedSourceIDs: installed, local: local)
                restoreStage = .upstreamPreview(preview)
            }
        } catch {
            restoreStage = .failed((error as? CommunityMacBackup.Failure)?.localizedDescription ?? error.localizedDescription)
        }
    }

    private func applyUnifiedRestore(_ plan: CommunityMacBackupRestore) {
        guard !isApplyingRestore else { return }
        isApplyingRestore = true
        Task {
            defer { isApplyingRestore = false }
            do {
                let report = try await plan.apply(library: library, history: history, covers: covers)
                restoreStage = .unifiedFinished(report)
            } catch {
                restoreStage = .failed((error as? CommunityMacBackup.Failure)?.localizedDescription ?? error.localizedDescription)
            }
        }
    }

    private func applyUpstreamLibrary(_ plan: CommunityBackupLibraryMerge) {
        do {
            let added = try library.importBackup(plan)
            upstreamAppliedSections.insert("library")
            upstreamFeedback = "已无损新增 \(added) 部作品到书库。"
        } catch {
            upstreamFeedback = "导入书库失败：\(error.localizedDescription)"
        }
    }

    private func applyUpstreamReadMarks(_ plan: CommunityBackupReadMarks) {
        do {
            let installed = try Set(CommunitySourceLoader.installedSources().map(\.id))
            let added = try plan.apply(installedSources: installed, localHistory: history.backupChapterIDs, in: .standard)
            upstreamAppliedSections.insert("readMarks")
            upstreamFeedback = "已补回 \(added) 话已读标记。"
        } catch {
            upstreamFeedback = "导入已读标记失败：\(error.localizedDescription)"
        }
    }

    private func applyUpstreamResumePages(_ plan: CommunityBackupResumePages) {
        do {
            let installed = try Set(CommunitySourceLoader.installedSources().map(\.id))
            let added = try plan.apply(installedSources: installed, localHistory: history.backupChapterIDs, in: .standard)
            upstreamAppliedSections.insert("resumePages")
            upstreamFeedback = "已补回 \(added) 话续读页码。"
        } catch {
            upstreamFeedback = "导入续读页码失败：\(error.localizedDescription)"
        }
    }
}
