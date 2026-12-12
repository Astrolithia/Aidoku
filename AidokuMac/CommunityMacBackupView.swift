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
    @State private var isPreparing = false
    @State private var showsExporter = false
    @State private var showsRestore = false
    @State private var document: CommunityMacBackupDocument?
    @State private var filename = "AidokuMac-书库备份"
    @State private var message: String?
    @State private var failed = false

    var body: some View {
        Button("导出 Aidoku 备份…", systemImage: "square.and.arrow.up") { export() }
            .disabled(isPreparing)
            .fileExporter(isPresented: $showsExporter, document: document, contentType: .aidokuBackup, defaultFilename: filename) { result in
                switch result {
                case .success(let url): feedback("已导出：\(url.lastPathComponent)")
                case .failure: feedback("无法写入所选位置，未导出备份。", failed: true)
                }
            }
            .onChange(of: showsExporter) { _, showing in if !showing { document = nil } }
            .sheet(isPresented: $showsRestore) { CommunityMacBackupRestoreView() }
        Button("预览并恢复 Aidoku 备份…", systemImage: "arrow.counterclockwise") { showsRestore = true }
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
                let state = try library.macBackupState()
                let books = state.entries.map {
                    CommunityMacBackup.Book(id: $0.id, title: $0.title, sourceName: $0.sourceName, viewer: Int($0.viewer.rawValue))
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
                let data = try await CommunityMacBackup.encode(books: books, categories: categories, progress: progress, coverURLs: customFiles,
                                                               appVersion: Bundle.main.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String)
                if let fixtureURL {
                    try data.write(to: fixtureURL, options: .atomic)
                    feedback("已将 Mac 备份写入验收沙盒。")
                } else {
                    let date = DateFormatter()
                    date.locale = Locale(identifier: "en_US_POSIX")
                    date.dateFormat = "yyyy-MM-dd_HH-mm-ss"
                    filename = "AidokuMac-\(date.string(from: .now)).\(CommunityMacBackup.fileExtension)"
                    document = .init(data: data)
                    showsExporter = true
                }
            } catch {
                feedback((error as? CommunityMacBackup.Failure)?.localizedDescription ?? "备份失败，未更改书库。", failed: true)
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

private struct CommunityMacBackupRestoreView: View {
    private struct Request: Identifiable { let id = UUID(); let url: URL }
    private enum Stage {
        case empty, reading, upstream(URL), preview(CommunityMacBackupRestore), finished(CommunityMacBackupRestore.Summary), failed(String)
    }

    @EnvironmentObject private var library: CommunityLibrary
    @EnvironmentObject private var covers: CommunityCoverOverrides
    @EnvironmentObject private var history: CommunityReadingHistory
    @Environment(\.dismiss) private var dismiss
    @State private var request: Request?
    @State private var stage: Stage = .empty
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
                Text("恢复 Aidoku 备份").font(.headline)
                Spacer()
                Button("完成") { dismiss() }.keyboardShortcut(.cancelAction).disabled(isRestoring)
            }
            Divider()
            switch stage {
            case .upstream:
                EmptyView()
            case .empty:
                ContentUnavailableView("选择 .aib 备份", systemImage: "doc",
                                       description: Text("先预览可补回的资料，再决定是否恢复。"))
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
                        LabeledContent("自定义封面", value: report.covers.formatted())
                    }
                    if !report.failures.isEmpty {
                        Section("未能保存的内容") {
                            ForEach(report.failures, id: \.self) { Text($0).foregroundStyle(.secondary) }
                        }
                    }
                }.formStyle(.grouped)
            }
            HStack {
                Button("选择备份…", systemImage: "folder") { showsImporter = true }
                    .disabled(isRestoring)
#if DEBUG
                if CommunityShelfFixture.isActive {
                    Button("打开验收沙盒备份") { select(CommunityMacBackupControls.fixtureBackupURL) }
                        .disabled(isRestoring)
                }
#endif
                Spacer()
                if isRestoring { ProgressView("正在恢复…").controlSize(.small) }
                if case .preview(let plan) = stage {
                    Button("恢复缺失项", systemImage: "arrow.down.to.line") { restore(plan) }
                        .buttonStyle(.borderedProminent)
                        .disabled(isRestoring || !plan.hasChanges)
                }
            }
        }
        .padding(16)
        .frame(minWidth: 510, minHeight: 475)
        .interactiveDismissDisabled(isRestoring)
        .fileImporter(isPresented: $showsImporter, allowedContentTypes: [.aidokuBackup, .aidokuMacBackup]) { result in
            switch result {
            case .success(let url): select(url)
            case .failure: stage = .failed("无法打开所选文件。")
            }
        }
        .task(id: request?.id) { if let request { await inspect(request.url) } }
    }

    private func summary(_ plan: CommunityMacBackupRestore) -> some View {
        Form {
            Section("恢复预览") {
                LabeledContent("备份时间", value: plan.createdAt.formatted(date: .abbreviated, time: .shortened))
                LabeledContent("将新增作品", value: plan.books.count.formatted())
                LabeledContent("将新增分类", value: plan.categories.filter(\.canCreate).count.formatted())
                LabeledContent("将补回作品归类", value: plan.categories.reduce(0) { $0 + $1.members.count }.formatted())
                LabeledContent("将补回章节进度", value: plan.progress.count.formatted())
                LabeledContent("将补回自定义封面", value: plan.covers.count.formatted())
                if plan.keptProgress > 0 || plan.keptCovers > 0 {
                    Text("不会恢复 \(plan.keptProgress.formatted()) 条受保护的进度和 \(plan.keptCovers.formatted()) 张已有封面。")
                        .font(.caption).foregroundStyle(.secondary)
                }
                if plan.historyUnavailable {
                    Text("本机历史不可读，为保护现有阅读状态，章节进度不会恢复。")
                        .font(.caption).foregroundStyle(.secondary)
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
        stage = .reading
        request = .init(url: url)
    }

    private func inspect(_ url: URL) async {
        do {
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
        Task {
            defer { isRestoring = false }
            do { stage = .finished(try await plan.apply(library: library, history: history, covers: covers)) }
            catch { stage = .failed((error as? CommunityMacBackup.Failure)?.localizedDescription ?? "无法写入本机书库，请检查存储后重试。") }
        }
    }
}
