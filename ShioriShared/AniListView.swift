import AidokuMacRunner
import SwiftUI

extension AniListTracker {
    func finished(sourceID: String, mangaKey: String, chapter: AidokuMacRunner.Chapter, policy: CommunityReadingPolicy) {
        finished(work: Work(sourceID: sourceID, mangaKey: mangaKey), number: chapter.chapterNumber,
                 volume: chapter.volumeNumber, title: chapter.title, policy: policy)
    }
}

struct AniListSettingsButton: View {
    @ObservedObject private var tracker = AniListTracker.shared
    @State private var presented = false

    var body: some View {
        Button {
            presented = true
        } label: {
            HStack {
                Label("AniList 追踪", systemImage: "chart.line.uptrend.xyaxis.circle")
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
        .sheet(isPresented: $presented) { AniListView() }
    }
}

struct AniListView: View {
    var entry: CommunityLibraryEntry? = nil
    @Environment(\.dismiss) private var dismiss
    @ObservedObject private var tracker = AniListTracker.shared
    @State private var token = ""
    @State private var mediaIDText = ""
    @State private var searchQuery = ""
    @State private var searchResults: [AniListTracker.Preview] = []
    @State private var preview: AniListTracker.Preview?
    @State private var working = false
    @State private var message: String?
    @State private var confirmLogout = false
    @State private var removing: AniListTracker.BindingRecord?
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
                    Section("AniList 账号") {
                        LabeledContent(account.user.name, value: "#\(account.user.id)")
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
                                Text("在书库中打开作品的快捷菜单，选择「AniList 追踪」以绑定漫画或轻小说。")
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
            .navigationTitle("AniList 追踪")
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
        .frame(minWidth: 500, idealWidth: 540, minHeight: 500, idealHeight: 600)
        #endif
        .interactiveDismissDisabled(working)
        .onAppear {
            if let entry, searchQuery.isEmpty { searchQuery = entry.title }
        }
        .onChange(of: tracker.account?.key) { _, _ in
            preview = nil
            searchResults = []
            token = ""
            renewing = false
        }
        .alert("AniList", isPresented: Binding(get: { message != nil }, set: { if !$0 { message = nil } })) {
            Button("好", role: .cancel) {}
        } message: { Text(message ?? "") }
        .alert("退出 AniList？", isPresented: $confirmLogout) {
            Button("取消", role: .cancel) {}
            Button("退出", role: .destructive) { run { try await tracker.disconnect() } }
        } message: { Text("删除本机令牌、所有绑定和待上报进度，不删除 AniList 远端记录。") }
        .alert("解除绑定？", isPresented: Binding(get: { removing != nil }, set: { if !$0 { removing = nil } }), presenting: removing) { book in
            Button("取消", role: .cancel) {}
            Button("解绑", role: .destructive) { tracker.unbind(book.id) }
        } message: { book in Text("停止追踪《\(book.book)》并丢弃待上报进度。远端记录不变。") }
    }

    private var credentials: some View {
        Section {
            Link("在 AniList 开发者设置获取 OAuth 访问令牌", destination: URL(string: "https://anilist.co/settings/developer")!)
            SecureField("AniList OAuth 访问令牌（Bearer Token）", text: $token)
                .autocorrectionDisabled()
                #if os(macOS)
                .textFieldStyle(.roundedBorder)
                #else
                .textInputAutocapitalization(.never)
                #endif
            Button(renewing ? "验证并更新" : "连接 AniList") {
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
            Text("令牌仅保存在本机钥匙串，并只发往固定主机 graphql.anilist.co（拒绝重定向）。不随备份或 WebDAV 同步。只有手动绑定的作品会上报进度。")
        }
    }

    private func bindingForm(_ entry: CommunityLibraryEntry) -> some View {
        Section {
            Link("打开 AniList 漫画目录", destination: URL(string: "https://anilist.co/search/manga")!)
            TextField("按书名搜索 AniList 漫画", text: $searchQuery)
                .onSubmit { performSearch() }
            Button("搜索条目") { performSearch() }
                #if os(macOS)
                .font(.callout)
                .frame(minHeight: 32)
                .buttonStyle(.glass)
                #endif
                .disabled(searchQuery.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
            if !searchResults.isEmpty {
                ForEach(searchResults, id: \.media.id) { item in
                    HStack {
                        VStack(alignment: .leading, spacing: 2) {
                            Text(item.media.title).lineLimit(2)
                            Text("ID #\(item.media.id) · 已读 \(item.media.progress) 话" + (item.media.chapters.map { " / 共 \($0) 话" } ?? ""))
                                .font(.caption)
                                .foregroundStyle(.secondary)
                        }
                        Spacer()
                        Button("选择") {
                            preview = item
                            mediaIDText = String(item.media.id)
                        }
                        #if os(macOS)
                        .font(.callout)
                        .frame(minHeight: 32)
                        .buttonStyle(.glass)
                        #endif
                    }
                }
            }
            TextField("或输入 AniList 漫画数字 ID", text: $mediaIDText)
                #if os(iOS)
                .keyboardType(.numberPad)
                #endif
                .onChange(of: mediaIDText) { _, newValue in
                    if preview?.media.id != Int(newValue) { preview = nil }
                }
            Button("按 ID 核对条目") {
                guard let id = Int(mediaIDText) else { return }
                preview = nil
                run { preview = try await tracker.preview(id) }
            }
            #if os(macOS)
            .font(.callout)
            .frame(minHeight: 32)
            .buttonStyle(.glass)
            #endif
            .disabled((Int(mediaIDText) ?? 0) < 1)

            if let preview {
                Link(preview.media.title, destination: URL(string: "https://anilist.co/manga/\(preview.media.id)")!)
                LabeledContent("AniList 已读", value: preview.media.inList ? "\(preview.media.progress) 话" : "尚未加入列表（0 话）")
                if let total = preview.media.chapters, total > 0 {
                    LabeledContent("总章节数", value: "\(total) 话")
                }
                Button("确认绑定并自动上报") {
                    do {
                        try tracker.bind(preview, work: entry.id, book: entry.title)
                        self.preview = nil
                        searchResults = []
                    } catch {
                        message = AniListTracker.message(error)
                    }
                }
                #if os(macOS)
                .font(.callout)
                .frame(minHeight: 32)
                .buttonStyle(.glassProminent)
                #endif
            }
        } header: { Text("绑定漫画 / 轻小说") } footer: {
            Text("ID 是网址 /manga/ 后的数字。请确认书源按全书连续编号。绑定后，读到章末会按整数章号单向推进；无痕阅读、分卷、番外和小数章不自动上报，且不回填历史。")
        }
    }

    private func row(_ book: AniListTracker.BindingRecord) -> some View {
        VStack(alignment: .leading, spacing: 6) {
            Text(book.book).font(.headline)
            Link("\(book.title) · #\(String(book.mediaID))", destination: URL(string: "https://anilist.co/manga/\(book.mediaID)")!)
            Text("上次确认：\(book.confirmed) 话").foregroundStyle(.secondary)
            if let pending = book.pending {
                Text("待上报：\(pending) 话").foregroundStyle(.orange)
            }
            if let failure = book.failure { Text(failure).font(.caption).foregroundStyle(.secondary) }
            #if os(macOS)
            GlassEffectContainer(spacing: 8) {
                HStack(spacing: 8) {
                    if tracker.sending.contains(book.id) {
                        ProgressView()
                    } else if book.pending != nil {
                        Button("重试") { tracker.retry(book.id) }
                            .font(.callout)
                            .frame(minHeight: 32)
                            .buttonStyle(.glass)
                    }
                    Spacer()
                    Button("解除绑定", role: .destructive) { removing = book }
                        .font(.callout)
                        .frame(minHeight: 32)
                        .buttonStyle(.glass)
                }
            }
            #else
            HStack {
                if tracker.sending.contains(book.id) { ProgressView() }
                else if book.pending != nil { Button("重试") { tracker.retry(book.id) } }
                Spacer()
                Button("解除绑定", role: .destructive) { removing = book }
            }
            .buttonStyle(.glass)
            #endif
        }.padding(.vertical, 4)
    }

    private func performSearch() {
        let query = searchQuery.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !query.isEmpty else { return }
        searchResults = []
        run { searchResults = try await tracker.search(query) }
    }

    private func run(_ action: @escaping @MainActor () async throws -> Void) {
        working = true
        Task {
            defer { working = false }
            do { try await action() }
            catch { message = AniListTracker.message(error) }
        }
    }
}
