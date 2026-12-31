import AidokuMacRunner
import SwiftUI
#if os(macOS)
import AppKit
#elseif os(iOS)
import UIKit
#endif

extension OAuthChapterTracker {
    func finished(sourceID: String, mangaKey: String, chapter: AidokuMacRunner.Chapter, policy: CommunityReadingPolicy) {
        finished(
            work: Work(sourceID: sourceID, mangaKey: mangaKey),
            number: chapter.chapterNumber,
            volume: chapter.volumeNumber,
            title: chapter.title,
            policy: policy
        )
    }
}

@MainActor
enum ReadingTrackerDispatch {
    static func finished(sourceID: String, mangaKey: String, chapter: AidokuMacRunner.Chapter, policy: CommunityReadingPolicy) {
        BangumiTracker.shared.finished(sourceID: sourceID, mangaKey: mangaKey, chapter: chapter, policy: policy)
        AniListTracker.shared.finished(sourceID: sourceID, mangaKey: mangaKey, chapter: chapter, policy: policy)
        MyAnimeListClient.shared.finished(sourceID: sourceID, mangaKey: mangaKey, chapter: chapter, policy: policy)
        ShikimoriClient.shared.finished(sourceID: sourceID, mangaKey: mangaKey, chapter: chapter, policy: policy)
    }
}

struct OAuthTrackerDescriptor: Identifiable {
    let id: String
    let title: String
    let systemImage: String
    let registerTitle: String
    let registerURL: URL
    let catalogTitle: String
    let catalogURL: URL
    let redirectURI: String
    let callbackScheme: String
    let pkceSummary: String
    let setupFooter: String
    let idFieldPlaceholder: String
    let idHelpFooter: String
    let itemURL: (Int) -> URL

    static let myAnimeList = OAuthTrackerDescriptor(
        id: "myanimelist",
        title: "MyAnimeList 追踪",
        systemImage: "list.star",
        registerTitle: "在 MyAnimeList 创建公开原生应用（获取 Client ID）",
        registerURL: URL(string: "https://myanimelist.net/apiconfig")!,
        catalogTitle: "打开 MyAnimeList 漫画目录",
        catalogURL: URL(string: "https://myanimelist.net/topmanga.php")!,
        redirectURI: "shiori://oauth/mal",
        callbackScheme: "shiori",
        pkceSummary: "官方 OAuth2 PKCE（plain）公开客户端 · 无需 Client Secret",
        setupFooter: "请填写你自己在 MyAnimeList 创建的公开应用 Client ID（应用类型选择 Other / 移动端，不内嵌密钥，不借用第三方 ID），并将回调地址设为 shiori://oauth/mal。授权仅在系统浏览器完成，令牌保存在本机钥匙串。",
        idFieldPlaceholder: "或输入 MyAnimeList 漫画数字 ID",
        idHelpFooter: "ID 是网址 /manga/ 后的数字。章末仅上报 num_chapters_read，不修改评分、状态或备注；无痕阅读、分卷、番外与小数章不上报。",
        itemURL: { URL(string: "https://myanimelist.net/manga/\($0)")! }
    )

    static let shikimori = OAuthTrackerDescriptor(
        id: "shikimori",
        title: "Shikimori 追踪",
        systemImage: "sparkles.rectangle.stack",
        registerTitle: "在 Shikimori 创建 Public（公开）OAuth 应用",
        registerURL: URL(string: "https://shikimori.one/oauth/applications")!,
        catalogTitle: "打开 Shikimori 漫画目录",
        catalogURL: URL(string: "https://shikimori.one/mangas")!,
        redirectURI: "com.astrolithia.shiori://oauth/shikimori",
        callbackScheme: "com.astrolithia.shiori",
        pkceSummary: "官方 OAuth2 PKCE（S256）公开客户端 · 无需 Client Secret",
        setupFooter: "请填写你在 Shikimori 创建的 Public 客户端 Client ID（不要勾选 Confidential，不内嵌密钥），回调地址设为 com.astrolithia.shiori://oauth/shikimori，权限包含 user_rates。授权仅在系统浏览器完成，令牌保存在本机钥匙串。",
        idFieldPlaceholder: "或输入 Shikimori 漫画数字 ID",
        idHelpFooter: "ID 是网址 /mangas/ 后的数字。章末仅更新 user_rates 章节数，不修改评分或备注；无痕阅读、分卷、番外与小数章不上报。",
        itemURL: { URL(string: "https://shikimori.one/mangas/\($0)")! }
    )
}

struct OAuthTrackerSettingsButton: View {
    let descriptor: OAuthTrackerDescriptor
    @ObservedObject var tracker: OAuthChapterTracker
    @State private var presented = false

    var body: some View {
        Button {
            presented = true
        } label: {
            HStack {
                Label(descriptor.title, systemImage: descriptor.systemImage)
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
        .sheet(isPresented: $presented) {
            OAuthTrackerView(descriptor: descriptor, tracker: tracker)
        }
    }
}

struct OAuthTrackerView: View {
    let descriptor: OAuthTrackerDescriptor
    @ObservedObject var tracker: OAuthChapterTracker
    var entry: CommunityLibraryEntry? = nil

    @Environment(\.dismiss) private var dismiss
    @State private var clientIDInput = ""
    @State private var mediaIDText = ""
    @State private var searchQuery = ""
    @State private var searchResults: [OAuthChapterTracker.Preview] = []
    @State private var preview: OAuthChapterTracker.Preview?
    @State private var working = false
    @State private var message: String?
    @State private var copiedRedirect = false
    @State private var confirmLogout = false
    @State private var removing: ReadingTrackerBinding?
    @State private var browserAuth = ReadingTrackerBrowserAuth()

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
                    Section("\(tracker.client.platformName) 账号") {
                        LabeledContent(account.user.name, value: "#\(account.user.id)")
                        LabeledContent("公开 Client ID", value: maskedClientID(account.clientID))
                        if entry == nil {
                            #if os(macOS)
                            GlassEffectContainer(spacing: 8) {
                                HStack(spacing: 8) {
                                    Button("重新授权") { authorizeInBrowser(clientID: account.clientID) }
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
                            Button("重新授权") { authorizeInBrowser(clientID: account.clientID) }
                            Button("退出账号", role: .destructive) { confirmLogout = true }
                            #endif
                        }
                    }

                    if let entry {
                        if let book = account.books.first(where: { $0.work == entry.id }) {
                            Section("已绑定") { row(book) }
                        } else {
                            bindingForm(entry)
                        }
                    } else {
                        Section("已绑定作品 · \(account.books.count)") {
                            if account.books.isEmpty {
                                Text("在书库中打开作品的快捷菜单，选择「\(descriptor.title)」以绑定作品。")
                                    .foregroundStyle(.secondary)
                            }
                            ForEach(account.books) { book in row(book) }
                        }
                    }
                } else {
                    authorizationSection
                }
            }
            .formStyle(.grouped)
            .disabled(working || tracker.changingAccount)
            .navigationTitle(descriptor.title)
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
            .overlay {
                if working {
                    ProgressView().padding().background(.regularMaterial, in: RoundedRectangle(cornerRadius: 14))
                }
            }
        }
        #if os(macOS)
        .frame(minWidth: 520, idealWidth: 560, minHeight: 520, idealHeight: 620)
        #endif
        .interactiveDismissDisabled(working)
        .onAppear {
            if clientIDInput.isEmpty { clientIDInput = tracker.savedClientID }
            if let entry, searchQuery.isEmpty { searchQuery = entry.title }
        }
        .onChange(of: tracker.account?.key) { _, _ in
            preview = nil
            searchResults = []
        }
        .alert(tracker.client.platformName, isPresented: Binding(get: { message != nil }, set: { if !$0 { message = nil } })) {
            Button("好", role: .cancel) {}
        } message: { Text(message ?? "") }
        .alert("退出 \(tracker.client.platformName)？", isPresented: $confirmLogout) {
            Button("取消", role: .cancel) {}
            Button("退出", role: .destructive) { run { try await tracker.disconnect() } }
        } message: { Text("删除本机钥匙串令牌、所有绑定和待上报进度，不删除远端列表记录。") }
        .alert("解除绑定？", isPresented: Binding(get: { removing != nil }, set: { if !$0 { removing = nil } }), presenting: removing) { book in
            Button("取消", role: .cancel) {}
            Button("解绑", role: .destructive) { tracker.unbind(book.id) }
        } message: { book in Text("停止追踪《\(book.book)》并丢弃待上报进度。远端记录不变。") }
    }

    private var authorizationSection: some View {
        Section {
            Text(descriptor.pkceSummary)
                .font(.callout)
                .foregroundStyle(.secondary)
            Link(descriptor.registerTitle, destination: descriptor.registerURL)
            HStack {
                VStack(alignment: .leading, spacing: 2) {
                    Text("回调地址（Redirect URI）").font(.caption).foregroundStyle(.secondary)
                    Text(verbatim: descriptor.redirectURI)
                        .font(.callout.monospaced())
                        .textSelection(.enabled)
                }
                Spacer()
                Button(copiedRedirect ? "已复制" : "复制") {
                    copyToPasteboard(descriptor.redirectURI)
                    copiedRedirect = true
                }
                #if os(macOS)
                .font(.callout)
                .frame(minHeight: 32)
                .buttonStyle(.glass)
                #endif
            }
            TextField("你的公开 Client ID", text: $clientIDInput)
                .autocorrectionDisabled()
                #if os(macOS)
                .textFieldStyle(.roundedBorder)
                #else
                .textInputAutocapitalization(.never)
                #endif
            Button("在系统浏览器中授权连接") {
                authorizeInBrowser(clientID: clientIDInput)
            }
            #if os(macOS)
            .font(.callout)
            .frame(minHeight: 32)
            .buttonStyle(.glassProminent)
            #endif
            .disabled(ReadingTrackerPKCE.validClientID(clientIDInput) == nil)
        } header: {
            Text("系统浏览器 OAuth 授权")
        } footer: {
            Text(descriptor.setupFooter)
        }
    }

    private func bindingForm(_ entry: CommunityLibraryEntry) -> some View {
        Section {
            Link(descriptor.catalogTitle, destination: descriptor.catalogURL)
            TextField("按书名搜索漫画", text: $searchQuery)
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
                            Text("ID #\(item.media.id)" + (item.media.totalChapters.map { " · 共 \($0) 话" } ?? ""))
                                .font(.caption)
                                .foregroundStyle(.secondary)
                        }
                        Spacer()
                        Button("核对") {
                            mediaIDText = String(item.media.id)
                            preview = nil
                            run { preview = try await tracker.preview(item.media.id) }
                        }
                        #if os(macOS)
                        .font(.callout)
                        .frame(minHeight: 32)
                        .buttonStyle(.glass)
                        #endif
                    }
                }
            }

            TextField(descriptor.idFieldPlaceholder, text: $mediaIDText)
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
                Link(preview.media.title, destination: descriptor.itemURL(preview.media.id))
                LabeledContent("远端已读", value: preview.media.inList ? "\(preview.media.progress) 话" : "尚未加入列表（0 话）")
                if let total = preview.media.totalChapters, total > 0 {
                    LabeledContent("总章节数", value: "\(total) 话")
                }
                Button("确认绑定并自动上报") {
                    do {
                        try tracker.bind(preview, work: entry.id, book: entry.title)
                        self.preview = nil
                        searchResults = []
                    } catch {
                        message = tracker.message(error)
                    }
                }
                #if os(macOS)
                .font(.callout)
                .frame(minHeight: 32)
                .buttonStyle(.glassProminent)
                #endif
            }
        } header: {
            Text("绑定作品")
        } footer: {
            Text(descriptor.idHelpFooter)
        }
    }

    private func row(_ book: ReadingTrackerBinding) -> some View {
        VStack(alignment: .leading, spacing: 6) {
            Text(book.book).font(.headline)
            Link("\(book.title) · #\(String(book.remoteID))", destination: descriptor.itemURL(book.remoteID))
            Text("上次确认：\(book.confirmed) 话").foregroundStyle(.secondary)
            if let pending = book.pending {
                Text("待上报：\(pending) 话").foregroundStyle(.orange)
            }
            if let failure = book.failure {
                Text(failure).font(.caption).foregroundStyle(.secondary)
            }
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
        }
        .padding(.vertical, 4)
    }

    private func authorizeInBrowser(clientID: String) {
        run {
            let session = try tracker.beginAuthorization(clientID: clientID)
            do {
                let callbackURL = try await browserAuth.authorize(
                    url: session.authorizeURL,
                    callbackScheme: descriptor.callbackScheme
                )
                try await tracker.completeAuthorization(callbackURL: callbackURL)
            } catch {
                tracker.cancelPendingAuthorization()
                throw error
            }
        }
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
            catch ReadingTrackerError.cancelled { return }
            catch { message = tracker.message(error) }
        }
    }

    private func maskedClientID(_ id: String) -> String {
        guard id.count > 8 else { return id }
        return "\(id.prefix(4))…\(id.suffix(4))"
    }

    private func copyToPasteboard(_ text: String) {
        #if os(macOS)
        NSPasteboard.general.clearContents()
        NSPasteboard.general.setString(text, forType: .string)
        #elseif os(iOS)
        UIPasteboard.general.string = text
        #endif
    }
}
