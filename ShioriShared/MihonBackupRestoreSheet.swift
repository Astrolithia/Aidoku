import Foundation
import SwiftUI
import UniformTypeIdentifiers

/// Dedicated sheet for importing Tachimanga (`.tmb`) and Mihon / Tachiyomi (`.tachibk` / `.proto.gz`)
/// backups directly from `MihonExtensionsView`, including optional 1-click extension repository sync.
struct MihonBackupRestoreSheet: View {
    var onRepositoriesSynced: (([MihonExtensionClient.Repository]) -> Void)? = nil

    private enum Stage {
        case empty
        case reading
        case preview(MihonBackupImporter.ParsedBackup, CommunityMacBackupRestore)
        case finished(MihonBackupImporter.Format, CommunityMacBackupRestore.Summary, syncedRepos: Int)
        case failed(String)
    }

    @Environment(\.dismiss) private var dismiss
    @Environment(\.colorScheme) private var colorScheme
    @EnvironmentObject private var library: CommunityLibrary
    @EnvironmentObject private var history: CommunityReadingHistory
    @EnvironmentObject private var covers: CommunityCoverOverrides
    @EnvironmentObject private var libraryUpdates: CommunityLibraryUpdates

    @State private var stage: Stage = .empty
    @State private var showsPicker = false
    @State private var isRestoring = false
    @State private var syncReposIfOnline = true

    private var pickerTypes: [UTType] {
        MihonBackupImporter.supportedContentTypes()
    }

    var body: some View {
#if os(macOS)
        macOSBody
            .fileImporter(isPresented: $showsPicker, allowedContentTypes: pickerTypes) { result in
                switch result {
                case .success(let url):
                    Task { await inspect(url) }
                case .failure(let error):
                    stage = .failed("无法读取备份文件：\(error.localizedDescription)")
                }
            }
#else
        iOSBody
            .mobileDocumentCopyImporter(
                isPresented: $showsPicker,
                allowedContentTypes: pickerTypes,
                allowsMultipleSelection: false
            ) { urls in
                guard let first = urls.first else { return }
                Task { await inspect(first) }
            }
#endif
    }

#if os(macOS)
    private var macOSBody: some View {
        VStack(alignment: .leading, spacing: 14) {
            ZStack {
                VStack(spacing: 2) {
                    Text("导入 Tachimanga / Mihon 备份")
                        .font(.headline)
                    Text("支持 Tachimanga (.tmb) 与 Mihon / Tachiyomi (.tachibk / .proto.gz) 无损合并")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }
                HStack {
                    Button {
                        dismiss()
                    } label: {
                        Image(systemName: "xmark")
                            .shioriMacGlassCircle()
                    }
                    .buttonStyle(.plain)
                    .keyboardShortcut(.cancelAction)
                    .disabled(isRestoring)
                    .accessibilityLabel("关闭")
                    Spacer()
                }
            }

            Divider()

            Group {
                switch stage {
                case .empty:
                    VStack(spacing: 12) {
                        Image(systemName: "arrow.down.doc")
                            .font(.system(size: 30))
                            .foregroundStyle(.secondary)
                        Text("选择 Tachimanga 或 Mihon 备份文件")
                            .font(.headline)
                        Text("Shiori 将解析书库作品、分类归属、已读话数、续读页码、阅读历史及扩展仓库地址，不覆盖本机已有记录。")
                            .font(ShioriMacGlass.controlFont(weight: .regular))
                            .foregroundStyle(.secondary)
                            .multilineTextAlignment(.center)
                            .frame(maxWidth: 420)
                        Button {
                            showsPicker = true
                        } label: {
                            Label("选择 .tmb / .tachibk 备份…", systemImage: "folder")
                                .shioriMacGlassPill(.prominent)
                        }
                        .buttonStyle(.plain)
                    }
                    .frame(maxWidth: .infinity, maxHeight: .infinity)

                case .reading:
                    ProgressView("正在解析备份与对账本机书库…")
                        .frame(maxWidth: .infinity, maxHeight: .infinity)

                case .failed(let err):
                    VStack(spacing: 12) {
                        Image(systemName: "exclamationmark.triangle")
                            .font(.system(size: 28))
                            .foregroundStyle(.red)
                        Text("无法解析备份")
                            .font(.headline)
                        Text(err)
                            .font(ShioriMacGlass.controlFont(weight: .regular))
                            .foregroundStyle(.secondary)
                            .multilineTextAlignment(.center)
                    }
                    .frame(maxWidth: .infinity, maxHeight: .infinity)

                case .preview(let parsed, let plan):
                    Form {
                        Section("备份概览") {
                            LabeledContent("识别格式", value: parsed.format.rawValue)
                            LabeledContent("备份时间", value: plan.createdAt.formatted(date: .abbreviated, time: .shortened))
                            LabeledContent("将新增作品", value: plan.books.count.formatted())
                            LabeledContent("将新增分类", value: plan.categories.filter(\.canCreate).count.formatted())
                            LabeledContent("将补回作品归类", value: plan.categories.reduce(0) { $0 + $1.members.count }.formatted())
                            LabeledContent("将补回章节进度", value: plan.progress.count.formatted())
                            LabeledContent("将补回阅读历史", value: plan.recent.additions.count.formatted())
                            if !parsed.repositoryURLs.isEmpty {
                                Toggle("同时将备份中的 \(parsed.repositoryURLs.count) 个扩展仓库同步至运行时", isOn: $syncReposIfOnline)
                            }
                            CommunityBackupSourceNotice(missing: plan.missingSources)
                        }
                        if !plan.books.isEmpty {
                            Section("作品预览（前 10 部）") {
                                ForEach(plan.books.prefix(10)) { book in
                                    Text("\(book.title) · \(book.sourceName)")
                                        .lineLimit(1)
                                }
                            }
                        }
                    }
                    .formStyle(.grouped)

                case .finished(let format, let report, let syncedRepos):
                    Form {
                        Section("导入完成（\(format.rawValue)）") {
                            LabeledContent("新增书架作品", value: report.books.formatted())
                            LabeledContent("新增分类", value: report.categories.formatted())
                            LabeledContent("补回作品归类", value: report.memberships.formatted())
                            LabeledContent("补回章节进度", value: report.progress.formatted())
                            LabeledContent("补回阅读历史", value: report.recent.formatted())
                            if syncedRepos > 0 {
                                LabeledContent("已同步扩展仓库", value: "\(syncedRepos) 个")
                            }
                        }
                    }
                    .formStyle(.grouped)
                }
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)

            HStack {
                GlassEffectContainer(spacing: 8) {
                    HStack(spacing: 8) {
                        Button {
                            showsPicker = true
                        } label: {
                            Label("更换文件…", systemImage: "folder")
                                .shioriMacGlassPill(.regular)
                        }
                        .buttonStyle(.plain)
                        .disabled(isRestoring)
                    }
                }
                Spacer()
                if case .preview(let parsed, let plan) = stage {
                    let canRun = plan.hasChanges || (syncReposIfOnline && !parsed.repositoryURLs.isEmpty)
                    Button {
                        Task { await applyRestore(parsed: parsed, plan: plan) }
                    } label: {
                        Label(isRestoring ? "正在导入…" : "无损合并导入", systemImage: "arrow.down.to.line")
                            .shioriMacGlassPill(.prominent)
                    }
                    .buttonStyle(.plain)
                    .disabled(isRestoring || !canRun || plan.historyUnavailable)
                }
            }
        }
        .padding(20)
        .background(ShioriMacPalette.canvas(for: colorScheme))
        .frame(minWidth: 540, idealWidth: 580, minHeight: 480, idealHeight: 540)
        .interactiveDismissDisabled(isRestoring)
    }
#else
    private var iOSBody: some View {
        NavigationStack {
            Form {
                Section {
                    Button {
                        showsPicker = true
                    } label: {
                        Label("选择 .tmb / .tachibk / .proto.gz 备份…", systemImage: "folder")
                    }
                    .disabled(isRestoring)
                } footer: {
                    Text("支持 Tachimanga (.tmb) 与 Mihon / Tachiyomi (.tachibk / .proto.gz)。无损合并书库作品、分类、章节进度、阅读历史与扩展仓库。")
                }

                switch stage {
                case .empty:
                    EmptyView()
                case .reading:
                    Section {
                        HStack(spacing: 10) {
                            ProgressView()
                            Text("正在解析备份…")
                                .foregroundStyle(.secondary)
                        }
                    }
                case .failed(let message):
                    Section("无法解析备份") {
                        Text(message)
                            .font(.footnote)
                            .foregroundStyle(.red)
                    }
                case .preview(let parsed, let plan):
                    Section("无损合并预览") {
                        LabeledContent("备份格式", value: parsed.format.rawValue)
                        LabeledContent("备份时间", value: plan.createdAt.formatted(date: .abbreviated, time: .shortened))
                        LabeledContent("将新增作品", value: "\(plan.books.count)")
                        LabeledContent("将新增分类", value: "\(plan.categories.filter(\.canCreate).count)")
                        LabeledContent("将补回作品归类", value: "\(plan.categories.reduce(0) { $0 + $1.members.count })")
                        LabeledContent("将补回章节进度", value: "\(plan.progress.count)")
                        LabeledContent("将补回阅读历史", value: plan.recent.additions.count.formatted())
                        if !parsed.repositoryURLs.isEmpty {
                            Toggle("同步备份中的 \(parsed.repositoryURLs.count) 个扩展仓库", isOn: $syncReposIfOnline)
                        }
                        CommunityBackupSourceNotice(missing: plan.missingSources)

                        let canRun = plan.hasChanges || (syncReposIfOnline && !parsed.repositoryURLs.isEmpty)
                        Button {
                            Task { await applyRestore(parsed: parsed, plan: plan) }
                        } label: {
                            HStack {
                                Spacer()
                                if isRestoring {
                                    ProgressView()
                                } else {
                                    Text("确认无损合并导入")
                                        .fontWeight(.semibold)
                                }
                                Spacer()
                            }
                        }
                        .disabled(!canRun || isRestoring || plan.historyUnavailable)
                    }

                    if !plan.books.isEmpty {
                        Section("作品预览（前 10 部）") {
                            ForEach(plan.books.prefix(10)) { book in
                                Text("\(book.title) · \(book.sourceName)")
                                    .font(.footnote)
                            }
                        }
                    }

                case .finished(let format, let report, let syncedRepos):
                    Section("导入完成（\(format.rawValue)）") {
                        LabeledContent("新增书库作品", value: "\(report.books)")
                        LabeledContent("新增分类", value: "\(report.categories)")
                        LabeledContent("补回作品归类", value: "\(report.memberships)")
                        LabeledContent("补回章节进度", value: "\(report.progress)")
                        LabeledContent("补回阅读历史", value: report.recent.formatted())
                        if syncedRepos > 0 {
                            LabeledContent("已同步扩展仓库", value: "\(syncedRepos) 个")
                        }
                    }
                }
            }
            .navigationTitle("导入 Tachimanga / Mihon")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .confirmationAction) {
                    Button("完成") { dismiss() }
                        .disabled(isRestoring)
                }
            }
            .interactiveDismissDisabled(isRestoring)
        }
    }
#endif

    private func inspect(_ url: URL) async {
        stage = .reading
        do {
            guard let parsed = try await MihonBackupImporter.openIfSupported(url) else {
                stage = .failed("所选文件不是有效的 Tachimanga (.tmb) 或 Mihon (.tachibk / .proto.gz) 备份。")
                return
            }
            let plan = try CommunityMacBackupRestore(
                parsed.snapshot,
                library: library,
                history: history,
                covers: covers
            )
            stage = .preview(parsed, plan)
        } catch is CancellationError {
            return
        } catch {
            stage = .failed((error as? CommunityMacBackup.Failure)?.localizedDescription ?? error.localizedDescription)
        }
    }

    private func applyRestore(parsed: MihonBackupImporter.ParsedBackup, plan: CommunityMacBackupRestore) async {
        guard !isRestoring else { return }
        isRestoring = true
        defer { isRestoring = false }
        do {
            let summary: CommunityMacBackupRestore.Summary
            if plan.hasChanges {
                summary = try await plan.apply(library: library, history: history, covers: covers)
            } else {
                summary = .init(books: 0, categories: 0, memberships: 0, progress: 0, recent: 0, covers: 0, failures: [])
            }
            libraryUpdates.recordMissingCatalogues(parsed.catalogues, allowedWorks: Set(library.entries.map(\.id)))
            libraryUpdates.scheduleMissingCataloguesBackfill(in: library)

            var syncedCount = 0
            if syncReposIfOnline, !parsed.repositoryURLs.isEmpty,
               let client = try? await MihonSourceStore.resolveActiveClient() {
                var latestRepos: [MihonExtensionClient.Repository] = []
                for repoURL in parsed.repositoryURLs {
                    if let updated = try? await client.addRepository(indexURL: repoURL) {
                        latestRepos = updated
                        syncedCount += 1
                    }
                }
                if !latestRepos.isEmpty {
                    onRepositoriesSynced?(latestRepos)
                }
            }
            stage = .finished(parsed.format, summary, syncedRepos: syncedCount)
        } catch {
            stage = .failed(error.localizedDescription)
        }
    }
}
