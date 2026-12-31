import AidokuMacRunner
import SwiftUI

extension BangumiTracker {
    func finished(sourceID: String, mangaKey: String, chapter: AidokuMacRunner.Chapter, policy: CommunityReadingPolicy) {
        finished(work: Work(sourceID: sourceID, mangaKey: mangaKey), number: chapter.chapterNumber,
                 volume: chapter.volumeNumber, title: chapter.title, policy: policy)
    }
}

struct BangumiSettingsButton: View {
    @ObservedObject private var tracker = BangumiTracker.shared
    @State private var presented = false

    var body: some View {
        Button {
            presented = true
        } label: {
            HStack {
                Label("Bangumi 追踪", systemImage: "bookmark.circle")
                Spacer()
                let pending = tracker.account?.books.filter { $0.pending != nil }.count ?? 0
                if pending > 0 {
                    Text("\(pending) 本待上报").foregroundStyle(.orange)
                } else {
                    Text(tracker.account == nil ? "未连接" : "已连接").foregroundStyle(.secondary)
                }
            }
            .contentShape(Rectangle())
        }
        .sheet(isPresented: $presented) { BangumiView() }
    }
}

struct BangumiView: View {
    var entry: CommunityLibraryEntry? = nil
    @Environment(\.dismiss) private var dismiss
    @ObservedObject private var tracker = BangumiTracker.shared
    @State private var token = ""
    @State private var subjectID = ""
    @State private var preview: BangumiTracker.Preview?
    @State private var working = false
    @State private var message: String?
    @State private var confirmLogout = false
    @State private var removing: BangumiTracker.BindingRecord?
    @State private var renewing = false

    var body: some View {
        NavigationStack {
            Form {
                if let entry {
                    Section("书库作品") {
                        Text(entry.title).font(.headline)
                        Text(entry.sourceName).foregroundStyle(.secondary)
                    }
                }
                if let account = tracker.account {
                    Section("Bangumi 账号") {
                        LabeledContent(account.user.nickname, value: "@" + account.user.username)
                        if entry == nil {
                            #if os(macOS)
                            GlassEffectContainer(spacing: 8) {
                                HStack(spacing: 8) {
                                    Button(renewing ? "取消更新" : "更新令牌") { renewing.toggle(); token = "" }
                                        .font(.callout)
                                        .frame(minHeight: 32)
                                        .buttonStyle(.glass)
                                    Button("退出账号", role: .destructive) { confirmLogout = true }
                                        .font(.callout)
                                        .frame(minHeight: 32)
                                        .buttonStyle(.glass)
                                }
                            }
                            #else
                            Button(renewing ? "取消更新" : "更新令牌") { renewing.toggle(); token = "" }
                            Button("退出账号", role: .destructive) { confirmLogout = true }
                            #endif
                        }
                    }
                    if renewing { credentials }
                    if let entry {
                        if let book = account.books.first(where: { $0.work == entry.id }) {
                            Section("已绑定") { row(book) }
                        } else {
                            bindingForm(entry)
                        }
                    } else {
                        Section("已绑定作品 · \(account.books.count)") {
                            if account.books.isEmpty {
                                Text("在书库中打开作品的快捷菜单，选择「Bangumi 追踪」以绑定书籍。")
                                    .foregroundStyle(.secondary)
                            }
                            ForEach(account.books) { book in row(book) }
                        }
                    }
                } else {
                    credentials
                }
            }
            .formStyle(.grouped)
            .disabled(working || tracker.changingAccount)
            .navigationTitle("Bangumi 追踪")
            #if os(iOS)
            .navigationBarTitleDisplayMode(.inline)
            #endif
            .toolbar {
                ToolbarItem(placement: .confirmationAction) {
                    Button("完成") { dismiss() }
                        #if os(macOS)
                        .font(.callout)
                        .frame(minHeight: 32)
                        .buttonStyle(.glass)
                        #endif
                        .disabled(working)
                }
            }
            .overlay { if working { ProgressView().padding().background(.regularMaterial, in: RoundedRectangle(cornerRadius: 14)) } }
        }
        #if os(macOS)
        .frame(minWidth: 480, idealWidth: 520, minHeight: 480, idealHeight: 580)
        #endif
        .interactiveDismissDisabled(working)
        .onChange(of: tracker.account?.key) { _, _ in preview = nil; token = ""; renewing = false }
        .alert("Bangumi", isPresented: Binding(get: { message != nil }, set: { if !$0 { message = nil } })) {
            Button("好", role: .cancel) {}
        } message: { Text(message ?? "") }
        .alert("退出 Bangumi？", isPresented: $confirmLogout) {
            Button("取消", role: .cancel) {}
            Button("退出", role: .destructive) { run { try await tracker.disconnect() } }
        } message: { Text("删除本机令牌、所有绑定和待上报进度，不删除 Bangumi 收藏。") }
        .alert("解除绑定？", isPresented: Binding(get: { removing != nil }, set: { if !$0 { removing = nil } }), presenting: removing) { book in
            Button("取消", role: .cancel) {}
            Button("解绑", role: .destructive) { tracker.unbind(book.id) }
        } message: { book in Text("停止追踪《\(book.book)》并丢弃待上报进度。远端收藏不变。") }
    }

    private var credentials: some View {
        Section {
            Link("在 Bangumi 创建个人访问令牌", destination: URL(string: "https://next.bgm.tv/demo/access-token")!)
            SecureField("个人访问令牌", text: $token)
                .autocorrectionDisabled()
                #if os(macOS)
                .textFieldStyle(.roundedBorder)
                #else
                .textInputAutocapitalization(.never)
                #endif
            Button(renewing ? "验证并更新" : "连接 Bangumi") {
                run {
                    let value = token
                    token = ""
                    try await tracker.connect(value)
                    renewing = false
                }
            }
            #if os(macOS)
            .font(.callout)
            .frame(minHeight: 32)
            .buttonStyle(.glassProminent)
            #endif
            .disabled(token.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
        } header: { Text("授权") } footer: {
            Text("需要读取和修改收藏的权限。令牌保存在本机钥匙串。只有手动绑定的作品会上报进度。")
        }
    }

    private func bindingForm(_ entry: CommunityLibraryEntry) -> some View {
        Section {
            Link("打开 Bangumi 书籍", destination: URL(string: "https://bgm.tv/book")!)
            TextField("已收藏书籍的数字 ID", text: $subjectID)
                #if os(iOS)
                .keyboardType(.numberPad)
                #endif
                .onChange(of: subjectID) { _, _ in preview = nil }
            Button("核对条目") {
                guard let id = Int(subjectID) else { return }
                preview = nil
                run { preview = try await tracker.preview(id) }
            }
            .disabled((Int(subjectID) ?? 0) < 1)
            if let preview, let subject = preview.item.subject, subject.id == Int(subjectID) {
                Link(subject.title, destination: URL(string: "https://bgm.tv/subject/\(subject.id)")!)
                LabeledContent("Bangumi 已读", value: "\(preview.item.ep_status) 话")
                Button("确认绑定并自动上报") {
                    do { try tracker.bind(preview, work: entry.id, book: entry.title) }
                    catch { message = BangumiTracker.message(error) }
                    self.preview = nil
                }
            }
        } header: { Text("绑定书籍") } footer: {
            Text("ID 是条目网址 /subject/ 后的数字。请确认书源按全书连续编号。绑定后，读到章末会按整数章号推进，包括跳读；无痕阅读、分卷、番外和小数章不自动上报。不回填历史，不改其他收藏信息。")
        }
    }

    private func row(_ book: BangumiTracker.BindingRecord) -> some View {
        VStack(alignment: .leading, spacing: 6) {
            Text(book.book).font(.headline)
            Link("\(book.title) · #\(String(book.subjectID))", destination: URL(string: "https://bgm.tv/subject/\(book.subjectID)")!)
            Text("上次确认：\(book.confirmed) 话").foregroundStyle(.secondary)
            if let pending = book.pending {
                Text("待上报：\(pending) 话").foregroundStyle(.orange)
            }
            if let failure = book.failure { Text(failure).font(.caption).foregroundStyle(.secondary) }
            HStack {
                if tracker.sending.contains(book.id) { ProgressView().controlSize(.small) }
                else if book.pending != nil { Button("重试") { tracker.retry(book.id) } }
                Spacer()
                Button("解除绑定", role: .destructive) { removing = book }
            }
            .buttonStyle(.glass)
        }.padding(.vertical, 4)
    }

    private func run(_ action: @escaping @MainActor () async throws -> Void) {
        working = true
        Task {
            defer { working = false }
            do { try await action() }
            catch { message = BangumiTracker.message(error) }
        }
    }
}
