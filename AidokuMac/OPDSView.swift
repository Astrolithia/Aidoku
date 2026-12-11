import SwiftUI

struct OPDSView: View {
    let onShowLocalShelf: () -> Void

    @EnvironmentObject private var shelf: LocalComicShelf
    @State private var address = ""
    @State private var username = ""
    @State private var password = ""
    @State private var client: OPDSClient?
    @State private var route: [OPDSCatalogue] = []
    @State private var work: Task<Void, Never>?
    @State private var status: String?
    @State private var notice: String?
    @State private var failure: String?

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            if let status {
                HStack {
                    ProgressView(status).controlSize(.small)
                    Button("取消", action: cancelWork)
                }
            }
            if let failure {
                Label(failure, systemImage: "exclamationmark.circle").foregroundStyle(.secondary)
            }
            if let notice {
                HStack {
                    Label(notice, systemImage: "checkmark.circle")
                    Button("查看本地书库", action: onShowLocalShelf)
                }
            }
            if let feed = route.last { catalogue(feed) } else { connectionForm }
        }
        .padding()
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
        .navigationTitle(route.last?.title ?? "OPDS")
        .onDisappear(perform: disconnect)
    }

    private var connectionForm: some View {
        Form {
            TextField("目录地址", text: $address, prompt: Text("https://example.org/opds/index.xml"))
            TextField("账号", text: $username)
            SecureField("密码", text: $password)
            Text("支持 OPDS 1.x 和 HTTP Basic 登录。账号密码仅在本次连接中使用。")
                .font(.callout)
                .foregroundStyle(.secondary)
            Button("连接", systemImage: "link", action: connect)
                .buttonStyle(.glassProminent)
                .disabled(address.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
        }
        .frame(maxWidth: 480)
        .disabled(work != nil)
    }

    private func catalogue(_ feed: OPDSCatalogue) -> some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack {
                if route.count > 1 {
                    Button("返回", systemImage: "chevron.left") {
                        _ = route.popLast()
                        failure = nil
                    }
                    .keyboardShortcut(.cancelAction)
                    .disabled(work != nil)
                }
                Spacer()
                Button("断开连接", action: disconnect)
            }
            List {
                if feed.entries.isEmpty {
                    Text("此目录没有书目。")
                        .foregroundStyle(.secondary)
                }
                ForEach(Array(feed.entries.enumerated()), id: \.offset) { _, entry in
                    HStack {
                        if let directory = entry.directory {
                            Button { browse(directory) } label: {
                                Label(entry.title, systemImage: "folder")
                            }
                            .buttonStyle(.plain)
                        } else {
                            Label(entry.title, systemImage: "book.closed")
                        }
                        Spacer()
                        if let archive = entry.archive {
                            Button("下载 CBZ", systemImage: "arrow.down.circle") { download(archive, title: entry.title) }
                                .buttonStyle(.glass)
                        } else if entry.directory == nil {
                            Text("未提供可下载的 CBZ")
                                .font(.caption)
                                .foregroundStyle(.secondary)
                        }
                    }
                    .padding(.vertical, 4)
                }
                if let next = feed.next {
                    Button("下一页", systemImage: "chevron.right") { browse(next) }
                        .buttonStyle(.glass)
                }
            }
            .listStyle(.inset)
            .disabled(work != nil)
        }
    }

    private func connect() {
        guard work == nil else { return }
        guard let url = URL(string: address.trimmingCharacters(in: .whitespacesAndNewlines)),
              let candidate = OPDSClient(url: url, username: username, password: password) else {
            failure = OPDSClient.Failure.address.localizedDescription
            return
        }
        start("正在连接…") {
            do {
                let feed = try await candidate.catalogue(at: url)
                try Task.checkCancellation()
                client = candidate
                route = [feed]
                password = ""
            } catch {
                candidate.disconnect()
                throw error
            }
        }
    }

    private func browse(_ url: URL) {
        guard let client else { return }
        start("正在读取目录…") {
            let feed = try await client.catalogue(at: url)
            try Task.checkCancellation()
            route.append(feed)
        }
    }

    private func download(_ url: URL, title: String) {
        guard let client else { return }
        start("正在下载 CBZ…") {
            let file = try await client.download(url)
            defer { try? FileManager.default.removeItem(at: file) }
            try Task.checkCancellation()
            try shelf.importOPDSArchive(file, title: title)
            notice = "《\(title)》已加入本地书库。"
        }
    }

    private func start(_ message: String, action: @escaping @MainActor () async throws -> Void) {
        guard work == nil else { return }
        failure = nil
        notice = nil
        status = message
        work = Task { @MainActor in
            defer {
                status = nil
                work = nil
            }
            do { try await action() }
            catch {
                if !Task.isCancelled {
                    // Foundation transport errors may embed the original URL, so do not display those verbatim.
                    if let error = error as? OPDSClient.Failure { failure = error.localizedDescription }
                    else if let error = error as? OPDSCatalogue.Failure { failure = error.localizedDescription }
                    else { failure = "操作失败。请检查网络、目录地址或本地存储后重试。" }
                }
            }
        }
    }

    private func cancelWork() { work?.cancel() }

    private func disconnect() {
        cancelWork()
        client?.disconnect()
        client = nil
        route = []
        username = ""
        password = ""
        notice = nil
        failure = nil
    }
}
