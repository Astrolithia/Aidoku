import SwiftUI

/// Restoring Shiori records does not install or execute any source from a backup.
struct CommunityBackupSourceNotice: View {
    let missing: [CommunityMacBackup.MissingSource]?

    var body: some View {
        if let missing {
            if !missing.isEmpty {
                DisclosureGroup {
                    Text("仍可恢复书库和进度。在线阅读前，请另行安装对应 ID 的可信图源。")
                        .font(.footnote).foregroundStyle(.secondary)
                    ForEach(missing) { source in
                        LabeledContent {
                            Text("\(source.bookCount) 部")
                        } label: {
                            Text(verbatim: source.name)
                            Text(verbatim: source.id).font(.caption.monospaced()).textSelection(.enabled)
                        }
                    }
                } label: {
                    Label("缺少 \(missing.count) 个图源，涉及 \(missing.reduce(0) { $0 + $1.bookCount }) 部作品",
                          systemImage: "exclamationmark.triangle")
                }
            }
        } else {
            Label("无法核对本机图源。恢复不会安装图源，请在阅读前另行检查。", systemImage: "exclamationmark.triangle")
                .font(.footnote)
        }
    }
}

struct CommunityLocalBackupControls: View {
    @EnvironmentObject private var library: CommunityLibrary
    @EnvironmentObject private var history: CommunityReadingHistory
    @EnvironmentObject private var covers: CommunityCoverOverrides
    @ObservedObject private var backups = CommunityLocalBackups.shared
    @State private var pendingDeletion: CommunityBackupArchive.Item?
    @State private var exportError = false
    @State private var reading = false
    let preview: (URL) -> Void
    let export: (Data, String) -> Void

    var body: some View {
        Group {
            Picker("自动备份", selection: $backups.days) {
                Text("关闭").tag(0)
                Text("每天").tag(1)
                Text("每 3 天").tag(3)
                Text("每周").tag(7)
            }
            .onChange(of: backups.days) { _, _ in
                backups.check(library: library, history: history, covers: covers)
            }
            .task { await backups.refresh() }
            .alert("删除本地备份？", isPresented: Binding(get: { pendingDeletion != nil }, set: { if !$0 { pendingDeletion = nil } }),
                   presenting: pendingDeletion) { item in
                Button("取消", role: .cancel) {}
                Button("删除", role: .destructive) { Task { await backups.delete(item) } }
            } message: { item in Text("将永久删除 \(item.date.formatted()) 的副本，不影响当前书库。") }
            Picker("保留最近的定期备份", selection: $backups.keep) {
                ForEach([1, 3, 5, 10, 20], id: \.self) { Text("\($0) 份").tag($0) }
            }
            Button("立即备份到本机", systemImage: "clock.arrow.circlepath") {
                backups.check(library: library, history: history, covers: covers, force: true)
            }
            if let last = backups.items.first(where: { $0.kind == .automatic }) {
                LabeledContent("上次本机备份", value: last.date.formatted(date: .abbreviated, time: .shortened))
            }
            Text("启用后在启动或回到前台时检查。立即备份也计入定期份数，下次写入成功后清理旧副本。恢复前另存最近 \(CommunityLocalBackups.safetyLimit) 份非空书库副本。手动导出的文件不受影响。")
                .font(.caption).foregroundStyle(.secondary)
            if backups.busy || reading { ProgressView("正在处理备份…").controlSize(.small) }
            if let error = backups.listError ?? backups.failure { Text(error).font(.caption).foregroundStyle(.red) }
            if let notice = backups.notice { Text(notice).font(.caption).foregroundStyle(.secondary) }
            if exportError { Text("无法读取这份备份，请尝试其他副本。").font(.caption).foregroundStyle(.red) }
            if !backups.items.isEmpty {
                DisclosureGroup("本地副本（\(backups.items.count)）") {
                    ForEach(backups.items) { item in
                        HStack {
                            VStack(alignment: .leading) {
                                Text(item.date.formatted(date: .abbreviated, time: .standard))
                                Text("\(item.kind == .automatic ? "定期备份" : "恢复前副本") · \(item.bytes.formatted(.byteCount(style: .file)))")
                                    .font(.caption).foregroundStyle(.secondary)
                            }
                            Spacer()
                            Menu {
                                Button("预览并恢复…", systemImage: "arrow.counterclockwise") { preview(item.url) }
                                Button("导出副本…", systemImage: "square.and.arrow.up") { exportCopy(item) }
                                Button("删除副本…", systemImage: "trash", role: .destructive) { pendingDeletion = item }
                            } label: {
                                #if os(macOS)
                                Label("管理", systemImage: "ellipsis.circle")
                                    .labelStyle(.titleAndIcon)
                                    .font(.callout)
                                #else
                                Label("管理副本", systemImage: "ellipsis.circle").labelStyle(.iconOnly)
                                #endif
                            }
                            .fixedSize()
                        }
                    }
                }
            }
        }
        .disabled(backups.busy || reading)
    }

    private func exportCopy(_ item: CommunityBackupArchive.Item) {
        reading = true
        exportError = false
        Task {
            defer { reading = false }
            do {
                let data = try await Self.read(item.url)
                export(data, item.url.lastPathComponent)
            } catch { exportError = true }
        }
    }

    @concurrent private static func read(_ url: URL) async throws -> Data {
        let file = try FileHandle(forReadingFrom: url)
        defer { try? file.close() }
        let data = try file.read(upToCount: CommunityBackupPreview.maximumFileSize + 1) ?? Data()
        guard try CommunityMacBackup.decodeIfSupported(data) != nil else { throw CommunityMacBackup.Failure.invalid }
        return data
    }
}
