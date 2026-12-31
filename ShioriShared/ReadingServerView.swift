import SwiftUI

struct ReadingServerView: View {
    let service: ReadingServer
    let embedded: Bool
    private let store: ReadingServerAccountStore

    init(service: ReadingServer, embedded: Bool = false) {
        self.service = service
        self.embedded = embedded
        store = ReadingServerAccountStore(service: service)
    }
    @State private var address = ""
    @State private var email = ""
    @State private var secret = ""
    @State private var apiKey = true
    @State private var anonymous = false
    private var usesKey: Bool { service == .kavita || (service == .komga && apiKey) }
    private var username: String { email.trimmingCharacters(in: .whitespacesAndNewlines) }
    @State private var remember = false
    @State private var saved: ReadingServerClient.Account?
    @State private var borrowed = false
    private let connections = SuwayomiConnections.shared
    @State private var client: ReadingServerClient?
    @State private var libraries: [ReadingServerClient.Library] = []
    @State private var busy = false
    @State private var error: String?
    @State private var loaded = false
    @State private var lastRefreshedAt: Date?

    var body: some View {
        Group {
            if let client {
                Form {
                    Section("书库") {
                        if libraries.isEmpty {
                            VStack(alignment: .leading, spacing: 10) {
                                Label("此账户暂无可访问的书库", systemImage: "books.vertical")
                                    .font(.headline)
                                    .foregroundStyle(.primary)
                                Text(emptyLibraryGuidance)
                                    .font(.callout)
                                    .foregroundStyle(.secondary)
                                    .fixedSize(horizontal: false, vertical: true)
                                HStack(spacing: 10) {
                                    Button {
                                        refreshConnectedLibraries(using: client)
                                    } label: {
                                        if busy {
                                            HStack(spacing: 6) {
                                                ProgressView().controlSize(.small)
                                                Text("正在拉取…")
                                            }
                                        } else {
                                            Label("重新拉取书库", systemImage: "arrow.clockwise")
                                        }
                                    }
                                    #if os(macOS)
                                    .font(.callout)
                                    .frame(minHeight: 32)
                                    .buttonStyle(.glass)
                                    #endif
                                    .disabled(busy)

                                    if let lastRefreshedAt, !busy {
                                        Text("已于 \(lastRefreshedAt.formatted(date: .omitted, time: .standard)) 刷新")
                                            .font(.caption)
                                            .foregroundStyle(.secondary)
                                            .monospacedDigit()
                                    }
                                }
                            }
                            .padding(.vertical, 6)
                        }
                        ForEach(libraries) { library in
                            NavigationLink {
                                ReadingServerSeriesView(client: client, library: library)
                            } label: {
                                Label(library.name, systemImage: "books.vertical")
                            }
                        }
                    }
                    Section("连接信息") {
                        LabeledContent("服务器地址", value: client.root.absoluteString)
                        if let error {
                            Text(error)
                                .font(.callout)
                                .foregroundStyle(.red)
                        }
                        Button("断开连接", role: .destructive) {
                            self.client = nil
                            libraries = []
                            if service == .suwayomi {
                                busy = true
                                Task {
                                    defer { busy = false }
                                    do {
                                        try await connections.disconnect(.library)
                                        await reloadLogin()
                                    } catch { self.error = error.localizedDescription }
                                }
                            }
                        }
                        #if os(macOS)
                        .font(.callout)
                        .frame(minHeight: 32)
                        .buttonStyle(.glass)
                        #endif
                    }
                }
                .formStyle(.grouped)
            } else {
                Form {
                    if let saved {
                        Section(borrowed ? "可复用的 Mihon 连接" : "已保存的连接") {
                            Text(saved.address)
                            Button(borrowed ? "使用 Mihon 连接书库" : "连接书库", systemImage: "network") { connect(saved, save: false) }
                            if !borrowed {
                                Button("移除已保存的连接", role: .destructive) {
                                    busy = true
                                    Task {
                                        defer { busy = false }
                                        do {
                                            if service == .suwayomi {
                                                try await connections.disconnect(.library, forget: true)
                                            } else {
                                                try await store.forget()
                                            }
                                            await reloadLogin()
                                        } catch { self.error = error.localizedDescription }
                                    }
                                }
                            }
                        }
                    }
                    Section {
                        TextField("服务器地址", text: $address, prompt: Text("https://example.org/\(service.identifier)"))
                            #if os(macOS)
                            .textFieldStyle(.roundedBorder)
                            #else
                            .keyboardType(.URL).textInputAutocapitalization(.never)
                            #endif
                        if service == .komga {
                            Picker("登录方式", selection: $apiKey) {
                                Text("API 密钥").tag(true)
                                Text("邮箱与密码").tag(false)
                            }
                            .onChange(of: apiKey) { secret = "" }
                        }
                        if service == .suwayomi {
                            Toggle("匿名连接", isOn: $anonymous)
                                .onChange(of: anonymous) { secret = "" }
                        }
                        if !usesKey && !anonymous {
                            TextField(service == .suwayomi ? "用户名" : "邮箱", text: $email)
                                #if os(macOS)
                                .textFieldStyle(.roundedBorder)
                                #else
                                .keyboardType(service == .suwayomi ? .default : .emailAddress).textInputAutocapitalization(.never)
                                #endif
                        }
                        if !anonymous {
                            SecureField(service == .kavita ? "Auth Key（认证密钥）" : (usesKey ? "API 密钥" : "密码"), text: $secret)
                                #if os(macOS)
                                .textFieldStyle(.roundedBorder)
                                #endif
                        }
                        Toggle(saved == nil || borrowed ? "用钥匙串记住连接" : "用此连接替换钥匙串中的记录", isOn: $remember)
                        Button(anonymous ? "连接并浏览" : "登录并浏览", systemImage: "arrow.right.circle") {
                            connect(.init(address: address.trimmingCharacters(in: .whitespacesAndNewlines),
                                          email: anonymous || usesKey ? "" : username,
                                          secret: anonymous ? "" : secret, apiKey: usesKey), save: remember)
                        }
                        .disabled(address.isEmpty || (!anonymous && (secret.isEmpty || (!usesKey && username.isEmpty))))
                    } header: {
                        Text("连接 \(service.rawValue)")
                    } footer: {
                        if service == .kavita {
                            Text("请填写 HTTPS 根地址，在 Kavita 用户设置中为 Shiori 单独创建 Auth Key。读图接口要求在请求网址中携带密钥，请确认代理日志已隐藏查询参数。")
                        } else if service == .suwayomi {
                            Text("填写 HTTPS 根地址。支持 Basic Auth 用户名与密码；仅在服务器无需认证时选择匿名连接。暂不支持网页登录。")
                        } else {
                            Text("填写 HTTPS 根地址，可包含反向代理路径。仅本机回环地址支持 HTTP。API 密钥可在 Komga 的账户设置中创建。")
                        }
                    }
                    if busy { ProgressView() }
                    if let error { Text(error).foregroundStyle(.red) }
                }
                .formStyle(.grouped)
                .autocorrectionDisabled()
                .disabled(busy)
            }
        }
        .modifier(ReadingServerNavigationTitleModifier(title: service.rawValue, enabled: !embedded))
        .task {
            guard !loaded else { return }
            loaded = true
            busy = true
            await reloadLogin()
            busy = false
            if service == .suwayomi, !connections.isPaused(.library),
               let account = connections.librarySession ?? saved {
                connect(account, save: false)
            }
        }
    }

    private func reloadLogin() async {
        error = nil
        do {
            if service == .suwayomi {
                let login = try await connections.savedLogin(for: .library)
                saved = login?.account
                borrowed = login?.owner == .runtime
            } else {
                saved = try await store.load()
            }
        } catch { self.error = error.localizedDescription }
    }

    private var emptyLibraryGuidance: String {
        switch service {
        case .suwayomi:
            return "当前 Suwayomi 账号尚未添加任何书库作品。请先在 Suwayomi 服务端或「浏览 → Mihon 图源扩展」中将漫画加入书库，再点击「重新拉取书库」。"
        case .komga:
            return "当前 Komga 账号没有可见书库。请在 Komga 网页端检查该用户的书库访问权限后重新拉取。"
        case .kavita:
            return "当前 Kavita 账号没有可见书库。请在 Kavita 服务端为用户分配至少一个书库后重新拉取。"
        }
    }

    private func refreshConnectedLibraries(using connection: ReadingServerClient) {
        guard !busy else { return }
        busy = true
        error = nil
        Task {
            defer { busy = false }
            do {
                libraries = try await connection.libraries()
                lastRefreshedAt = Date()
            } catch {
                self.error = error.localizedDescription
            }
        }
    }

    private func connect(_ account: ReadingServerClient.Account, save: Bool) {
        busy = true
        error = nil
        Task {
            defer { busy = false }
            do {
                let connection = try ReadingServerClient(service: service, account: account)
                let result = try await connection.libraries()
                if service == .suwayomi {
                    try await connections.connectLibrary(account, remember: save)
                } else if save {
                    try await store.save(account)
                }
                if save { saved = account; borrowed = false }
                secret = ""
                remember = false
                libraries = result
                client = connection
            } catch { self.error = error.localizedDescription }
        }
    }
}

private struct ReadingServerNavigationTitleModifier: ViewModifier {
    let title: String
    let enabled: Bool

    @ViewBuilder
    func body(content: Content) -> some View {
        if enabled {
            content.navigationTitle(title)
        } else {
            content
        }
    }
}

private struct ReadingServerSeriesView: View {
    let client: ReadingServerClient
    let library: ReadingServerClient.Library
    @Environment(\.colorScheme) private var colorScheme
    @State private var search = ""
    @State private var page = 0
    @State private var results: ReadingServerClient.Page<ReadingServerClient.Series>?
    @State private var error: String?
    @State private var retry = 0

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 20) {
                if let results {
                    if results.content.isEmpty {
                        ContentUnavailableView("没有匹配的系列", systemImage: "books.vertical")
                            .frame(maxWidth: .infinity)
                            .padding(.top, 48)
                    } else {
                        #if os(macOS)
                        LazyVGrid(columns: ShioriMacPosterGrid.columns, alignment: .leading, spacing: ShioriMacPosterGrid.rowSpacing) {
                            ForEach(results.content) { series in
                                NavigationLink {
                                    ReadingServerBooksView(client: client, series: series)
                                } label: {
                                    ReadingServerMacPosterCard(client: client, series: series)
                                }
                                .buttonStyle(.plain)
                            }
                        }
                        #else
                        LazyVGrid(columns: [GridItem(.adaptive(minimum: 154, maximum: 250), spacing: 20)], spacing: 20) {
                            ForEach(results.content) { series in
                                NavigationLink {
                                    ReadingServerBooksView(client: client, series: series)
                                } label: {
                                    VStack(alignment: .leading, spacing: 5) {
                                        ReadingServerCover(client: client, id: series.id)
                                        Text(series.title).font(.headline).lineLimit(2, reservesSpace: true)
                                        Text(series.pageSummary ?? "已读 \(series.booksReadCount ?? 0) / \(series.booksCount)")
                                            .font(.caption).foregroundStyle(.secondary)
                                    }
                                }
                                .buttonStyle(.plain)
                            }
                        }
                        #endif
                    }
                    ReadingServerPagination(page: $page, last: results.last)
                } else if let error {
                    VStack(spacing: 10) {
                        Text(error).foregroundStyle(.secondary)
                        #if os(macOS)
                        Button("重试") { retry += 1 }
                            .buttonStyle(.glass)
                            .buttonBorderShape(.capsule)
                        #else
                        Button("重试") { retry += 1 }
                        #endif
                    }
                    .frame(maxWidth: .infinity)
                    .padding(.top, 48)
                } else {
                    ProgressView()
                        .frame(maxWidth: .infinity)
                        .padding(.top, 48)
                }
            }
            #if os(macOS)
            .padding(.horizontal, 28)
            .padding(.top, 18)
            .padding(.bottom, 34)
            #endif
        }
        #if os(macOS)
        .background(ShioriMacPalette.canvas(for: colorScheme))
        #else
        .contentMargins(18, for: .scrollContent)
        #endif
        .id(page)
        .navigationTitle(library.name)
        .searchable(text: $search, prompt: "搜索此书库中的系列")
        .onChange(of: search) { page = 0 }
        .task(id: "\(retry):\(page):\(search)") {
            results = nil
            error = nil
            do {
                let term = search.trimmingCharacters(in: .whitespacesAndNewlines)
                if !term.isEmpty { try await Task.sleep(for: .milliseconds(350)) }
                let value = try await client.series(library: library.id, search: term, page: page)
                try Task.checkCancellation()
                results = value
            } catch { if !Task.isCancelled { self.error = error.localizedDescription } }
        }
    }
}

#if os(macOS)
private struct ReadingServerMacPosterCard: View {
    let client: ReadingServerClient
    let series: ReadingServerClient.Series

    @State private var isHovered = false

    private var summaryTag: String {
        series.pageSummary ?? "已读 \(series.booksReadCount ?? 0) / \(series.booksCount)"
    }

    private var isCompleted: Bool {
        series.booksCount > 0 && (series.booksReadCount ?? 0) >= series.booksCount
    }

    private var unreadCount: Int? {
        guard let read = series.booksReadCount, series.booksCount > 0 else { return nil }
        return max(0, series.booksCount - read)
    }

    var body: some View {
        let tone: ShioriMacPalette.SourceTone = switch client.service {
        case .komga: .indigo
        case .kavita: .teal
        case .suwayomi: .amber
        }
        ShioriMacPosterCard(
            title: series.title,
            tagText: summaryTag,
            tagTone: tone,
            stackDepth: series.booksCount > 1 ? 2 : 0,
            reservesStackSpace: true,
            isHovered: isHovered,
            artwork: {
                ReadingServerCover(client: client, id: series.id, cornerRadius: 0)
            },
            topTrailingBadges: {
                HStack(spacing: 5) {
                    if isCompleted {
                        ShioriMacCornerBadge(text: "已读完", style: .crimson)
                    } else if let unread = unreadCount, unread > 0 {
                        ShioriMacCornerBadge(text: "\(unread.formatted()) 未读", style: .darkGlass)
                    } else if series.booksCount > 0 {
                        ShioriMacCornerBadge(
                            text: "\(series.booksCount.formatted()) 册",
                            systemImage: series.booksCount > 1 ? "books.vertical" : "book.closed",
                            style: .darkGlass
                        )
                    }
                }
            },
            footerAccessory: {
                ShioriMacActionCircle(systemImage: "chevron.right", fontSize: 9.5, isHovered: isHovered)
            }
        )
        .onHover { isHovered = $0 }
    }
}
#endif

private struct ReadingServerCover: View {
    let client: ReadingServerClient
    let id: String
    var cornerRadius: CGFloat = 9
    @State private var image: ReaderPlatformImage?

    var body: some View {
        let shape = RoundedRectangle(cornerRadius: cornerRadius, style: .continuous)
        shape.fill(.secondary.opacity(0.1)).aspectRatio(2.0 / 3.0, contentMode: .fit)
            .overlay {
                if let image {
                    GeometryReader { proxy in
                        Image(platformImage: image)
                            .resizable()
                            .scaledToFill()
                            .frame(width: proxy.size.width, height: proxy.size.height)
                    }
                } else {
                    Image(systemName: "book.closed").font(.largeTitle).foregroundStyle(.secondary)
                }
            }
            .clipShape(shape)
            .task(id: id) {
                guard image == nil, let bytes = try? await client.cover(id), !Task.isCancelled else { return }
                image = ReaderPlatformImage(imageData: bytes)
            }
    }
}

private struct ReadingServerPagination: View {
    @Binding var page: Int
    let last: Bool

    var body: some View {
        if page > 0 || !last {
            HStack {
                Button("上一页", systemImage: "chevron.left") { page -= 1 }.disabled(page == 0)
                Spacer()
                Text("第 \(page + 1) 页")
                    .font(.caption.weight(.medium))
                    .monospacedDigit()
                    .foregroundStyle(.secondary)
                Spacer()
                Button("下一页", systemImage: "chevron.right") { page += 1 }.disabled(last)
            }
            .buttonStyle(.glass)
            .buttonBorderShape(.capsule)
        }
    }
}

private struct ReadingServerBooksView: View {
    let client: ReadingServerClient
    let series: ReadingServerClient.Series
    @State private var page = 0
    @State private var results: ReadingServerClient.Page<ReadingServerClient.Book>?
    @State private var error: String?
    @State private var revision = 0
    @State private var selected: ReadingServerClient.Book?

    var body: some View {
        List {
            if let results {
                if results.content.isEmpty { Text("暂无可用章节") }
                ForEach(results.content) { book in
                    Button {
                        selected = book
                    } label: {
                        HStack {
                            VStack(alignment: .leading, spacing: 4) {
                                Text(book.title).font(.headline)
                                Text(book.status).font(.subheadline).foregroundStyle(.secondary)
                            }
                            Spacer()
                            Image(systemName: book.completed ? "checkmark.circle.fill" : "book")
                                .foregroundStyle(book.completed ? Color.green : Color.secondary)
                        }.contentShape(Rectangle())
                    }
                    .buttonStyle(.plain)
                    .disabled(!book.canOpen)
                }
                ReadingServerPagination(page: $page, last: results.last)
            } else if let error {
                Text(error).foregroundStyle(.secondary)
                Button("重试") { revision += 1 }
            } else { ProgressView() }
        }
        .id(page)
        .navigationTitle(series.title)
        .toolbar {
            Button("刷新进度", systemImage: "arrow.clockwise") { revision += 1 }
        }
        .task(id: "\(page):\(revision)") {
            results = nil
            error = nil
            do {
                let value = try await client.books(series: series.id, page: page)
                try Task.checkCancellation()
                results = value
            } catch { if !Task.isCancelled { self.error = error.localizedDescription } }
        }
        #if os(macOS)
        .sheet(item: $selected, onDismiss: { revision += 1 }) { book in
            ReadingServerReader(client: client, series: series, book: book)
        }
        #else
        .fullScreenCover(item: $selected, onDismiss: { revision += 1 }) { book in
            ReadingServerReader(client: client, series: series, book: book)
        }
        #endif
    }
}
