import AidokuMacRunner
import Foundation
import SwiftUI
import UniformTypeIdentifiers

extension UTType {
    nonisolated static var aidokuMacBackup: UTType {
        .init(importedAs: CommunityMacBackup.identifier, conformingTo: .propertyList)
    }
}

private nonisolated struct CommunityMacBackupDocument: FileDocument {
    static var readableContentTypes: [UTType] { [.aidokuBackup] }
    let data: Data

    init(data: Data) { self.data = data }

    init(configuration: ReadConfiguration) throws {
        guard let data = configuration.file.regularFileContents else { throw CommunityMacBackup.Failure.invalid }
        self.data = data
    }

    func fileWrapper(configuration: WriteConfiguration) throws -> FileWrapper { FileWrapper(regularFileWithContents: data) }
}

struct CommunityMacBackupControls: View {
    @EnvironmentObject private var library: CommunityLibrary
    @EnvironmentObject private var covers: CommunityCoverOverrides
    @EnvironmentObject private var history: CommunityReadingHistory
    @State private var selectedCopy: CommunityBackupArchive.Item?
    @State private var isPreparing = false
    @State private var showsExporter = false
    @State private var showsRestore = false
    @State private var document: CommunityMacBackupDocument?
    @State private var filename = "Shiori-书库备份"
    @State private var includeSourcePreferences = false
    @State private var message: String?
    @State private var failed = false

    var body: some View {
        Toggle("导出时包含图源置顶与停用偏好（仅稳定 ID，不含账号或插件）", isOn: $includeSourcePreferences)
            .font(.callout)
            .disabled(isPreparing)
        Button("导出 Shiori 备份…", systemImage: "square.and.arrow.up") { export() }
            .disabled(isPreparing)
            .fileExporter(isPresented: $showsExporter, document: document, contentType: .aidokuBackup, defaultFilename: filename) { result in
                switch result {
                case .success(let url): feedback("已导出：\(url.lastPathComponent)")
                case .failure: feedback("无法写入所选位置，未导出备份。", failed: true)
                }
            }
            .onChange(of: showsExporter) { _, showing in if !showing { document = nil } }
            .sheet(isPresented: $showsRestore) { CommunityMacBackupRestoreView() }
        .sheet(item: $selectedCopy) { item in CommunityMacBackupRestoreView(initialURL: item.url) }
        Button("预览并恢复 Shiori 备份…", systemImage: "arrow.counterclockwise") { showsRestore = true }
            .disabled(isPreparing)
        CommunityLocalBackupControls { url in
            selectedCopy = CommunityLocalBackups.shared.items.first { $0.url == url }
        } export: { data, name in
            document = .init(data: data)
            filename = name
            showsExporter = true
        }
        .disabled(isPreparing)
        if isPreparing { ProgressView("正在准备备份…").controlSize(.small) }
        if let message { Text(message).font(.caption).foregroundStyle(failed ? Color.red : Color.secondary) }
#if DEBUG
        if CommunityShelfFixture.isActive {
            Button("为模拟 A 设置本机封面", action: setFixtureCover).disabled(isPreparing)
            Button("导出到验收沙盒") { export(to: Self.fixtureBackupURL) }.disabled(isPreparing)
        }
#endif
    }

    private func export(to fixtureURL: URL? = nil) {
        guard !isPreparing else { return }
        isPreparing = true
        message = nil
        Task {
            defer { isPreparing = false }
            do {
                let prefs: CommunityMacBackup.SourcePreferences? = if includeSourcePreferences {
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
                if let fixtureURL {
                    try data.write(to: fixtureURL, options: .atomic)
                    feedback("已将 Mac 备份写入验收沙盒。")
                } else {
                    let date = DateFormatter()
                    date.locale = Locale(identifier: "en_US_POSIX")
                    date.dateFormat = "yyyy-MM-dd_HH-mm-ss"
                    filename = "Shiori-\(date.string(from: .now)).\(CommunityMacBackup.fileExtension)"
                    document = .init(data: data)
                    showsExporter = true
                }
            } catch {
                feedback((error as? LocalizedError)?.errorDescription ?? "备份失败，未更改书库。", failed: true)
            }
        }
    }

    private func feedback(_ text: String, failed: Bool = false) {
        self.failed = failed
        message = text
    }

#if DEBUG
    fileprivate static var fixtureBackupURL: URL {
        CommunityShelfFixture.root.appendingPathComponent("验收书库.\(CommunityMacBackup.fileExtension)")
    }

    private func setFixtureCover() {
        guard CommunityShelfFixture.isActive else { return }
        do {
            let book = CommunityShelfFixture.Book.stable
            try covers.replace(.init(sourceID: book.source.rawValue, mangaKey: book.rawValue),
                               with: CommunityCoverAsset(data: CommunityShelfFixture.image))
            feedback("已为验收 A 设置本机封面。")
        } catch { feedback("无法准备模拟封面。", failed: true) }
    }
#endif
}

struct CommunityMacBackupRestoreView: View {
    var initialURL: URL? = nil
    private struct Request: Identifiable { let id = UUID(); let url: URL }
    private enum Stage {
        case empty, reading, upstream(URL), preview(CommunityMacBackupRestore), finished(CommunityMacBackupRestore.Summary), failed(String)
    }

    @EnvironmentObject private var library: CommunityLibrary
    @EnvironmentObject private var covers: CommunityCoverOverrides
    @EnvironmentObject private var history: CommunityReadingHistory
    @EnvironmentObject private var libraryUpdates: CommunityLibraryUpdates
    @Environment(\.dismiss) private var dismiss
    @State private var request: Request?
    @State private var stage: Stage = .empty
    @State private var detectedExternalFormat: String?
    @State private var pendingCatalogues: [CommunityMacBackup.Work: Set<String>] = [:]
    @State private var restoreSourcePreferences = false
    @State private var showsImporter = false
    @State private var isRestoring = false

    var body: some View {
        Group {
            if case .upstream(let url) = stage {
                CommunityBackupPreviewView(initialURL: url, onSelectBackup: select)
            } else {
                restoreContent
            }
        }
    }

    private var restoreContent: some View {
        VStack(alignment: .leading, spacing: 12) {
            HStack {
                Text("恢复 Shiori 备份").font(.headline)
                Spacer()
                Button("完成") { dismiss() }
                    .font(.callout)
                    .frame(minHeight: ShioriMacGlass.controlHeight)
                    .buttonStyle(.glass)
                    .keyboardShortcut(.cancelAction)
                    .disabled(isRestoring)
            }
            Divider()
            switch stage {
            case .upstream:
                EmptyView()
            case .empty:
                ContentUnavailableView("选择备份文件", systemImage: "doc",
                                       description: Text("支持 Shiori / Aidoku (.aib)、Tachimanga (.tmb) 与 Mihon (.tachibk / .proto.gz)。"))
            case .reading:
                ProgressView("正在读取并验证备份…").frame(maxWidth: .infinity, maxHeight: .infinity)
            case .failed(let error):
                ContentUnavailableView("无法处理备份", systemImage: "exclamationmark.triangle", description: Text(error))
            case .preview(let plan):
                summary(plan)
            case .finished(let report):
                Form {
                    Section("已补回的内容") {
                        LabeledContent("书架作品", value: report.books.formatted())
                        LabeledContent("分类", value: report.categories.formatted())
                        LabeledContent("作品归类", value: report.memberships.formatted())
                        LabeledContent("章节进度", value: report.progress.formatted())
                        LabeledContent("阅读历史", value: report.recent.formatted())
                        LabeledContent("自定义封面", value: report.covers.formatted())
                        if report.pinnedSources > 0 {
                            LabeledContent("补回置顶图源", value: report.pinnedSources.formatted())
                        }
                        if report.disabledSources > 0 {
                            LabeledContent("补回停用图源", value: report.disabledSources.formatted())
                        }
                    }
                    if !report.failures.isEmpty {
                        Section("未能保存的内容") {
                            ForEach(report.failures, id: \.self) { Text($0).foregroundStyle(.secondary) }
                        }
                    }
                }.formStyle(.grouped)
            }
            GlassEffectContainer(spacing: 10) {
                HStack(spacing: 10) {
                    Button("选择备份…", systemImage: "folder") { showsImporter = true }
                        .font(.callout)
                        .frame(minHeight: ShioriMacGlass.controlHeight)
                        .buttonStyle(.glass)
                        .disabled(isRestoring)
#if DEBUG
                    if CommunityShelfFixture.isActive {
                        Button("打开验收沙盒备份") { select(CommunityMacBackupControls.fixtureBackupURL) }
                            .font(.callout)
                            .frame(minHeight: ShioriMacGlass.controlHeight)
                            .buttonStyle(.glass)
                            .disabled(isRestoring)
                    }
#endif
                    Spacer()
                    if isRestoring { ProgressView("正在恢复…") }
                    if case .preview(let plan) = stage {
                        Button("恢复缺失项", systemImage: "arrow.down.to.line") { restore(plan) }
                            .font(.callout)
                            .frame(minHeight: ShioriMacGlass.controlHeight)
                            .buttonStyle(.glassProminent)
                            .disabled(isRestoring || !plan.hasChanges(includeSourcePreferences: restoreSourcePreferences) || plan.historyUnavailable)
                    }
                }
            }
        }
        .padding(16)
        .frame(minWidth: 510, minHeight: 475)
        .interactiveDismissDisabled(isRestoring)
        .fileImporter(
            isPresented: $showsImporter,
            allowedContentTypes: MihonBackupImporter.supportedContentTypes(including: [.aidokuBackup, .aidokuMacBackup])
        ) { result in
            switch result {
            case .success(let url): select(url)
            case .failure: stage = .failed("无法打开所选文件。")
            }
        }
        .onAppear { if let initialURL, request == nil { select(initialURL) } }
        .task(id: request?.id) { if let request { await inspect(request.url) } }
    }

    private func summary(_ plan: CommunityMacBackupRestore) -> some View {
        Form {
            Section("恢复预览") {
                if let detectedExternalFormat {
                    LabeledContent("识别格式", value: detectedExternalFormat)
                }
                LabeledContent("备份时间", value: plan.createdAt.formatted(date: .abbreviated, time: .shortened))
                LabeledContent("将新增作品", value: plan.books.count.formatted())
                LabeledContent("将新增分类", value: plan.categories.filter(\.canCreate).count.formatted())
                LabeledContent("将补回作品归类", value: plan.categories.reduce(0) { $0 + $1.members.count }.formatted())
                LabeledContent("将补回章节进度", value: plan.progress.count.formatted())
                LabeledContent("将补回阅读历史", value: plan.recent.additions.count.formatted())
                LabeledContent("将补回自定义封面", value: plan.covers.count.formatted())
                CommunityBackupSourceNotice(missing: plan.missingSources)
                if plan.keptProgress > 0 || plan.keptCovers > 0 {
                    Text("不会恢复 \(plan.keptProgress.formatted()) 条受保护的进度和 \(plan.keptCovers.formatted()) 张已有封面。")
                        .font(.caption).foregroundStyle(.secondary)
                }
                if plan.historyUnavailable {
                    Text("本机历史不可读，无法创建安全副本，暂不能恢复。")
                        .font(.caption).foregroundStyle(.secondary)
                }
            }
            if let prefs = plan.sourcePreferences {
                Section {
                    Toggle("同时补回图源置顶与停用偏好（默认关闭）", isOn: $restoreSourcePreferences)
                        .font(.callout)
                        .disabled(!prefs.hasAdditions)
                    LabeledContent("将补回置顶图源", value: prefs.addPinned.count.formatted())
                    LabeledContent("将补回停用图源", value: prefs.addDisabled.count.formatted())
                    if prefs.keptLocalCount > 0 {
                        Text("已自动保留 \(prefs.keptLocalCount.formatted()) 项本机已有置顶或停用选择。")
                            .font(.caption).foregroundStyle(.secondary)
                    }
                } header: {
                    Text("图源偏好（可选，不含账号或插件）")
                } footer: {
                    Text("仅按稳定图源 ID 追加缺失的置顶或停用状态，不会覆盖本机选择，也不会迁移凭据、插件或私密网址。")
                }
            }
            if !plan.books.isEmpty {
                Section("作品预览") {
                    ForEach(plan.books.prefix(12)) { book in Text("\(book.title) · \(book.sourceName)").lineLimit(2) }
                    if plan.books.count > 12 { Text("还有 \((plan.books.count - 12).formatted()) 本作品。").foregroundStyle(.secondary) }
                }
            }
            Section {
                Text("已有作品、分类、进度和封面不会被覆盖。缺少的图源需另外安装，图源原封面可在打开作品或手动检查新章后补齐。原版 Aidoku 只识别通用资料，不保留 Mac 专属扩展。")
                    .font(.caption).foregroundStyle(.secondary)
            }
        }.formStyle(.grouped)
    }

    private func select(_ url: URL) {
        restoreSourcePreferences = false
        stage = .reading
        request = .init(url: url)
    }

    private func inspect(_ url: URL) async {
        detectedExternalFormat = nil
        pendingCatalogues = [:]
        do {
            if let mihonBackup = try await MihonBackupImporter.openIfSupported(url) {
                guard !Task.isCancelled else { return }
                detectedExternalFormat = mihonBackup.format.rawValue
                pendingCatalogues = mihonBackup.catalogues
                stage = .preview(try CommunityMacBackupRestore(mihonBackup.snapshot, library: library, history: history, covers: covers))
                return
            }
            let backup = try await CommunityMacBackup.openIfSupported(url)
            guard !Task.isCancelled else { return }
            if let backup {
                stage = .preview(try CommunityMacBackupRestore(backup, library: library, history: history, covers: covers))
            } else {
                stage = .upstream(url)
            }
        } catch {
            if !Task.isCancelled {
                stage = .failed((error as? CommunityMacBackup.Failure)?.localizedDescription ?? "无法读取备份，请检查文件是否可访问。")
            }
        }
    }

    private func restore(_ plan: CommunityMacBackupRestore) {
        guard !isRestoring else { return }
        isRestoring = true
        let catalogues = pendingCatalogues
        Task {
            defer { isRestoring = false }
            do {
                let summary = try await plan.apply(
                    library: library, history: history, covers: covers,
                    includeSourcePreferences: restoreSourcePreferences
                )
                if !catalogues.isEmpty {
                    libraryUpdates.recordMissingCatalogues(catalogues, allowedWorks: Set(library.entries.map(\.id)))
                }
                libraryUpdates.scheduleMissingCataloguesBackfill(in: library)
                stage = .finished(summary)
            }
            catch { stage = .failed(error.localizedDescription) }
        }
    }
}
