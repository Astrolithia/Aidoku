import Combine
import SwiftUI
import UniformTypeIdentifiers
#if os(macOS)
import AppKit
#else
import UIKit
#endif

struct DAVTriggers: ViewModifier {
    @Environment(\.scenePhase) private var phase
    @EnvironmentObject private var library: CommunityLibrary
    @EnvironmentObject private var history: CommunityReadingHistory
    @EnvironmentObject private var covers: CommunityCoverOverrides
    @EnvironmentObject private var libraryUpdates: CommunityLibraryUpdates

    func body(content: Content) -> some View {
        content
            .onChange(of: phase, initial: true) { _, value in if value == .active { schedule() } }
            .onChange(of: library.entries.map(\.id)) { _, _ in schedule() }
            .onReceive(NotificationCenter.default.publisher(for: CommunityChapterProgress.marksChanged)) { _ in schedule() }
            .onReceive(NotificationCenter.default.publisher(for: CommunityLibraryUpdates.cataloguesDidChange)) { _ in schedule() }
            .onReceive(NotificationCenter.default.publisher(for: CommunitySourceLoader.sourcesChanged)) { note in
                let fromSync = note.userInfo?[CommunitySourceLoader.fromSyncUserInfoKey] as? Bool ?? false
                let sourceID = note.userInfo?[CommunitySourceLoader.sourceIDUserInfoKey] as? String
                if !fromSync, let sourceID, CommunitySourceLoader.isAvailable(sourceID) {
                    library.refreshMissingCovers(overrides: covers, installedSource: sourceID)
                    libraryUpdates.scheduleMissingCataloguesBackfill(in: library, sourceID: sourceID, clearFailures: true)
                }
                guard !fromSync else { return }
                WebDAVSync.shared.handleLocalSourceChange(sourceID: sourceID)
                schedule()
            }
            .onReceive(NotificationCenter.default.publisher(for: CommunitySourcePolicy.changed)) { note in
                if let sourceID = note.object as? String, CommunitySourceLoader.isAvailable(sourceID) {
                    library.refreshMissingCovers(overrides: covers, installedSource: sourceID)
                    libraryUpdates.scheduleMissingCataloguesBackfill(in: library, sourceID: sourceID, clearFailures: true)
                }
            }
            .onReceive(NotificationCenter.default.publisher(for: CommunitySourceSession.sessionChanged)) { note in
                if let sourceID = note.object as? String, CommunitySourceLoader.isAvailable(sourceID) {
                    library.refreshMissingCovers(overrides: covers, installedSource: sourceID)
                    libraryUpdates.scheduleMissingCataloguesBackfill(in: library, sourceID: sourceID, clearFailures: true)
                }
            }
            .onChange(of: library.categoryIndex) { _, _ in schedule() }
            .onChange(of: history.entries.map(\.id)) { _, _ in schedule() }
    }

    private func schedule() {
        guard phase == .active else { return }
        WebDAVSync.shared.schedule(.init(library: library, history: history, covers: covers, updates: libraryUpdates))
    }
}

struct DAVReaderTrigger: ViewModifier {
    let policy: CommunityReadingPolicy
    @State private var id = UUID()
    @EnvironmentObject private var library: CommunityLibrary
    @EnvironmentObject private var history: CommunityReadingHistory
    @EnvironmentObject private var covers: CommunityCoverOverrides
    @EnvironmentObject private var libraryUpdates: CommunityLibraryUpdates

    func body(content: Content) -> some View {
        content.onAppear { WebDAVSync.shared.reader(id, active: true) }
            .onDisappear {
                WebDAVSync.shared.reader(id, active: false)
                guard policy.recordsActivity else { return }
                WebDAVSync.shared.schedule(.init(library: library, history: history, covers: covers, updates: libraryUpdates))
            }
    }
}

private nonisolated struct DAVInitializationFile: FileDocument {
    static var readableContentTypes: [UTType] { [.propertyList] }
    init() {}
    init(configuration: ReadConfiguration) throws { throw DAVFailure.invalid }

    func fileWrapper(configuration: WriteConfiguration) throws -> FileWrapper {
        guard configuration.existingFile == nil else { throw DAVFailure.changed }
        return try FileWrapper(regularFileWithContents: DAVDocument.initializationFile())
    }
}

private struct DAVInitializationExport: View {
    @State private var exporting = false
    @State private var status: String?

    var body: some View {
        Section("手动初始化（仅限全新目录）") {
            Text("仅在一台设备上操作。先导出到本机，再通过坚果云网页将 AidokuSync-v1.plist 上传到全新的空目录。若已有同名文件，请停止，切勿覆盖。")
                .fixedSize(horizontal: false, vertical: true)
            Button("导出空白初始化文件…") { exporting = true }
                .fileExporter(isPresented: $exporting, document: DAVInitializationFile(),
                              contentType: .propertyList, defaultFilename: DAVEndpoint.filename) { result in
                    switch result {
                    case .success: status = "已导出，不含个人数据。上传完成后请重新检测安全写入。"
                    case .failure: status = "未导出，请选择没有同名文件的本机目录。"
                    }
                }
            if let status { Text(status).foregroundStyle(.secondary) }
        }
    }
}

struct WebDAVSettingsView: View {
    @ObservedObject private var sync = WebDAVSync.shared
    @EnvironmentObject private var library: CommunityLibrary
    @EnvironmentObject private var history: CommunityReadingHistory
    @EnvironmentObject private var covers: CommunityCoverOverrides
    @EnvironmentObject private var libraryUpdates: CommunityLibraryUpdates
    @Environment(\.dismiss) private var dismiss
    @State private var address = ""
    @State private var username = ""
    @State private var password = ""
    @State private var disconnecting = false
    @State private var confirming = false
    @State private var copied = false

    private var device: DAVDevice { .init(library: library, history: history, covers: covers, updates: libraryUpdates) }

    var body: some View {
#if os(macOS)
        VStack(spacing: 0) {
            HStack {
                Label("WebDAV 同步", systemImage: "arrow.triangle.2.circlepath.icloud").font(.headline)
                Spacer()
                Button("完成") { dismiss() }.keyboardShortcut(.cancelAction)
            }.padding()
            Divider()
            settings
        }.frame(width: 530, height: 620)
#else
        settings.navigationTitle("WebDAV 同步").navigationBarTitleDisplayMode(.inline)
#endif
    }

    private var settings: some View {
        Form {
            if sync.busy || sync.installingSources || sync.message != nil {
                Section {
                    if sync.busy {
                        ProgressView("正在处理…")
                    } else if sync.installingSources {
                        if let progress = sync.sourceSyncProgress {
                            ProgressView("正在补装同步书源（\(progress.completed) / \(progress.total)）…")
                        } else {
                            ProgressView("正在补装同步书源…")
                        }
                    }
                    if let message = sync.message {
                        Label(message, systemImage: sync.failed ? "exclamationmark.triangle" : "info.circle")
                            .fixedSize(horizontal: false, vertical: true)
                            .textSelection(.enabled)
                            .foregroundStyle(sync.failed ? Color.orange : Color.secondary)
                    }
                }
            }
            if let report = sync.diagnostics {
                Section("安全写入诊断") {
                    Text(report).font(.callout).textSelection(.enabled).fixedSize(horizontal: false, vertical: true)
                    Button(copied ? "已复制诊断报告" : "复制诊断报告", systemImage: copied ? "checkmark" : "doc.on.doc") {
#if os(macOS)
                        NSPasteboard.general.clearContents()
                        copied = NSPasteboard.general.setString(report, forType: .string)
#else
                        UIPasteboard.general.string = report
                        copied = true
#endif
                    }
                }
            }
            if sync.offersInitialization { DAVInitializationExport() }
            if let plan = sync.preview { preview(plan) }
            let missingSources = sync.missingSyncedSources
            if !missingSources.isEmpty {
                Section {
                    ForEach(missingSources, id: \.self) { id in
                        VStack(alignment: .leading, spacing: 2) {
                            Text(sourceLabel(id))
                            if let reason = sync.sourceSyncFailures[id] {
                                Text(reason).font(.caption).foregroundStyle(.orange)
                            } else if sync.installingSources {
                                Text("等待补装…").font(.caption).foregroundStyle(.secondary)
                            } else {
                                Text("尚未安装，可点击下方按钮从社区目录补装")
                                    .font(.caption)
                                    .foregroundStyle(.secondary)
                            }
                        }
                    }
                    Button("补装缺失书源", systemImage: "arrow.down.circle") {
                        sync.installMissingSources(device)
                    }
                    .disabled(sync.busy || sync.installingSources)
                } header: {
                    Text("待补装书源（\(missingSources.count)）")
                } footer: {
                    Text("从社区官方目录下载并校验插件，安装完成后自动补全对应作品封面。未安装成功的书源不会反删云端清单。")
                }
            }
            if let account = sync.account {
                Section {
                    LabeledContent("上次同步", value: account.lastSync?.formatted(date: .abbreviated, time: .shortened) ?? "尚未同步")
                    Button("预览同步差异", systemImage: "arrow.triangle.2.circlepath") { sync.sync(device) }
                        .disabled(sync.installingSources)
                    if account.lastSync != nil {
                        Toggle("自动同步", isOn: Binding(get: { account.automatic }, set: sync.setAutomatic))
                            .disabled(sync.installingSources)
                    }
                } header: { Text("双向同步") } footer: {
                    Text("首次同步必须确认。开启自动同步后，回到前台、书库或书源变化及退出阅读时会尝试同步。冲突、清空或卸载书源需在此确认；离线更改保留到下次同步。")
                }
            }
            connection
            Section("同步范围") {
                Label("图源收藏、分类与归属", systemImage: "books.vertical")
                Label("已安装社区书源清单（自动补装，不含登录态）", systemImage: "puzzlepiece.extension")
                Label("已读状态、漫画页码、小说位置", systemImage: "bookmark")
                Label("作品章节目录快照（跨设备统计未读，缺失项自动后台补齐）", systemImage: "list.bullet.rectangle")
                Label("收藏作品的近期历史（最多 100 条）", systemImage: "clock")
                Text("两端请使用同一专用目录。服务器可读取书名、书源清单、章节目录和阅读信息，请仅使用可信的私人目录。同步书源时从社区官方目录下载安装并自动补全缺图封面与缺失章节目录，不同步登录会话、Cookie、封面图片、下载或本地文件。")
                    .font(.caption).foregroundStyle(.secondary)
            }
        }
        .formStyle(.grouped)
        .disabled(sync.busy)
        .onDisappear { password = "" }
        .onChange(of: sync.diagnostics) { _, _ in copied = false }
        .confirmationDialog("断开 WebDAV？", isPresented: $disconnecting, titleVisibility: .visible) {
            Button("断开并清除凭据", role: .destructive) {
                password = ""
                address = ""
                username = ""
                sync.disconnect()
            }
        } message: { Text("清除这台设备的连接和同步基线。不会删除云端文件或本机书库。") }
        .alert("确认双向同步？", isPresented: $confirming) {
            Button("取消", role: .cancel) {}
            Button("确认同步") { sync.confirm(device) }
        } message: { Text("将按预览更新两端，包含列出的删除操作。本机有需变更的非空书库时，先保存恢复前副本。") }
    }

    private var connection: some View {
        Section {
            if let account = sync.account {
                if account.endpoint.isJianguoyun {
                    LabeledContent("写入策略", value: "坚果云 · 防覆盖改名与排他锁")
                    if let proof = account.verification, proof.valid(for: account.endpoint, creating: false) {
                        LabeledContent("最近验证", value: proof.checked.formatted(date: .abbreviated, time: .shortened))
                    }
                }
                LabeledContent("目录", value: account.endpoint.directory.absoluteString)
                LabeledContent("账号", value: account.endpoint.username)
            } else {
                TextField("https://服务器/已有目录/", text: $address)
#if os(macOS)
                    .textFieldStyle(.roundedBorder)
#else
                    .keyboardType(.URL).textInputAutocapitalization(.never)
#endif
                    .autocorrectionDisabled()
                TextField("账号", text: $username)
#if os(macOS)
                    .textFieldStyle(.roundedBorder)
#else
                    .textInputAutocapitalization(.never)
#endif
                    .autocorrectionDisabled()
            }
            SecureField(sync.account == nil ? "密码或应用专用密码" : "留空使用已存密码", text: $password)
#if os(macOS)
                .textFieldStyle(.roundedBorder)
#endif
            Button(sync.account == nil ? "测试连接并保存" : "测试连接或更新密码") {
                sync.connect(address: sync.account?.endpoint.directory.absoluteString ?? address,
                             username: sync.account?.endpoint.username ?? username, password: password)
                password = ""
            }
            .disabled(sync.installingSources || (sync.account == nil && (address.isEmpty || username.isEmpty || password.isEmpty)))
            if sync.account != nil {
                Button("检测安全写入（仅临时文件）") { sync.testWrite() }
                    .disabled(sync.preview != nil || sync.installingSources)
                Button("断开连接…", role: .destructive) { disconnecting = true }
            }
        } header: { Text("WebDAV 服务器") } footer: {
            Text("仅支持 HTTPS 与 Basic 认证，密码存入本机钥匙串。坚果云连接时会自动写入并清理随机测试文件，验证结果最多复用 24 小时。其他服务器连接测试只读。正式同步前请先预览。")
        }
    }

    @ViewBuilder private func preview(_ plan: DAVPlan) -> some View {
        let server = plan.remote?.shelf ?? DAVShelf()
        let target = plan.target.shelf
        let localIDs = plan.local.ids
        let remoteIDs = server.ids
        let targetIDs = target.ids
        Section {
            LabeledContent("本机 → 云端", value: "新增 \(targetIDs.subtracting(remoteIDs).count) · 移除 \(remoteIDs.subtracting(targetIDs).count)")
            LabeledContent("云端 → 本机", value: "新增 \(targetIDs.subtracting(localIDs).count) · 移除 \(localIDs.subtracting(targetIDs).count)")
            LabeledContent("书源", value: "\(plan.local.sources.count) / \(server.sources.count) → \(target.sources.count)")
            LabeledContent("分类", value: "\(plan.local.categories.count) / \(server.categories.count) → \(target.categories.count)")
            LabeledContent("章节进度", value: "\(plan.local.progress.count) / \(server.progress.count) → \(target.progress.count)")
            LabeledContent("章节目录", value: "\(plan.local.catalogues.count) / \(server.catalogues.count) → \(target.catalogues.count)")
            LabeledContent("历史", value: "\(plan.local.recent.count) / \(server.recent.count) → \(target.recent.count)")
            if !plan.sourcesToInstall.isEmpty {
                DisclosureGroup("同步后将补装的书源（\(plan.sourcesToInstall.count)）") {
                    ForEach(plan.sourcesToInstall, id: \.self) { id in
                        Text(sourceLabel(id, plan: plan))
                    }
                }
            }
            if !plan.sourcesToUninstall.isEmpty {
                DisclosureGroup("将卸载的书源（\(plan.sourcesToUninstall.count)）") {
                    ForEach(plan.sourcesToUninstall, id: \.self) { id in
                        Text(sourceLabel(id, plan: plan))
                    }
                }.foregroundStyle(.orange)
            }
            let removals = plan.removed + server.books.filter { !targetIDs.contains($0.id) }
            if !removals.isEmpty {
                DisclosureGroup("将移除的收藏（\(removals.count)）") {
                    ForEach(removals) { Text($0.title) }
                }.foregroundStyle(.orange)
            }
            let changes = plan.changes
            if !changes.lines.isEmpty {
                DisclosureGroup("书源、章节与分类变更（\(changes.count)）") {
                    ForEach(changes.lines.indices, id: \.self) { index in
                        Text(changes.lines[index]).font(.callout)
                    }
                    if changes.lines.count < changes.count { Text("仅显示前 50 条").foregroundStyle(.secondary) }
                }
            }
            if plan.conflicts > 0 {
                Text("\(plan.conflicts) 处冲突。并发进度优先最近阅读时间；已删除的旧记录不会自动复活。取消不会改动任何资料。")
                    .foregroundStyle(.orange)
            }
            Button(plan.uploads || plan.downloads || !plan.sourcesToInstall.isEmpty ? "确认并同步…" : "两端一致，确认检查") { confirming = true }
                .disabled(sync.installingSources)
            Button("取消预览", role: .cancel) { sync.dismissPreview() }
        } header: { Text(plan.first ? "首次合并预览" : "同步预览") } footer: {
            Text("数量格式：本机 / 云端 → 合并后。未收藏作品的历史保留在本机；卸载书源会保留收藏、历史与阅读进度。")
        }
    }

    private func sourceLabel(_ id: String, plan: DAVPlan? = nil) -> String {
        if let installed = (try? CommunitySourceLoader.installedSources())?.first(where: { $0.id == id }),
           !installed.name.isEmpty, installed.name != id {
            return "\(installed.name)（\(id)）"
        }
        if let name = plan?.target.shelf.books.first(where: { $0.id.sourceID == id })?.sourceName,
           !name.isEmpty, name != id {
            return "\(name)（\(id)）"
        }
        if let name = library.entries.first(where: { $0.sourceID == id })?.sourceName,
           !name.isEmpty, name != id {
            return "\(name)（\(id)）"
        }
        return id
    }
}
