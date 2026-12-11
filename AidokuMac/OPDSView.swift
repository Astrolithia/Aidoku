import CoreGraphics
import SwiftUI

struct OPDSView: View {
    let onShowLocalShelf: () -> Void

    private struct Page: Identifiable {
        let id = UUID()
        let feed: OPDSCatalogue
    }

    private let columns = [GridItem(.adaptive(minimum: 122, maximum: 172), spacing: 16, alignment: .top)]

    @EnvironmentObject private var shelf: LocalComicShelf
    @State private var address = ""
    @State private var username = ""
    @State private var password = ""
    @State private var client: OPDSClient?
    @State private var route: [Page] = []
    @State private var work: Task<Void, Never>?
    @State private var status: String?
    @State private var downloadingCard: Int?
    @State private var notice: String?
    @State private var failure: String?

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            if let status, downloadingCard == nil {
                HStack {
                    ProgressView(status).controlSize(.small)
                    Button("取消", action: cancelWork)
                }
            }
            if let failure {
                Label(failure, systemImage: "exclamationmark.circle").foregroundStyle(.secondary)
            }
            if let page = route.last, let client {
                catalogue(page.feed, client: client).id(page.id)
            } else {
                connectionForm
            }
        }
        .padding()
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
        .navigationTitle(route.last?.feed.title ?? "OPDS")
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

    private func catalogue(_ feed: OPDSCatalogue, client: OPDSClient) -> some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack {
                if route.count > 1 {
                    Button("返回", systemImage: "chevron.left") {
                        _ = route.popLast()
                        failure = nil
                    }
                    .buttonStyle(.glass)
                    .keyboardShortcut(.cancelAction)
                    .disabled(work != nil)
                }
                if let notice {
                    Label(notice, systemImage: "checkmark.circle")
                        .font(.callout)
                        .lineLimit(1)
                        .help(notice)
                    Button("查看本地书库", action: onShowLocalShelf)
                        .buttonStyle(.glass)
                }
                Spacer()
                Button("断开连接", action: disconnect)
                    .buttonStyle(.glass)
            }
            ScrollView {
                if feed.entries.isEmpty {
                    ContentUnavailableView("此目录没有书目", systemImage: "books.vertical")
                        .frame(maxWidth: .infinity)
                } else {
                    LazyVGrid(columns: columns, alignment: .leading, spacing: 22) {
                        ForEach(Array(feed.entries.enumerated()), id: \.offset) { index, entry in
                            card(entry, index: index, client: client)
                        }
                    }
                }
                if let next = feed.next {
                    Button("下一页", systemImage: "chevron.right") { browse(next) }
                        .buttonStyle(.glass)
                        .disabled(work != nil)
                        .padding(.top, 10)
                        .frame(maxWidth: .infinity, alignment: .leading)
                }
            }
        }
    }

    private func card(_ entry: OPDSCatalogue.Entry, index: Int, client: OPDSClient) -> some View {
        VStack(alignment: .leading, spacing: 5) {
            if let directory = entry.directory {
                Button { browse(directory) } label: {
                    cardFace(entry, client: client)
                        .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .disabled(work != nil)
                .help("打开目录：\(entry.title)")
            } else {
                cardFace(entry, client: client)
            }
            if let archive = entry.archive {
                downloadControl(archive, title: entry.title, index: index)
            } else if entry.directory == nil {
                Text("未提供可下载的 CBZ")
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }

    private func downloadControl(_ archive: URL, title: String, index: Int) -> some View {
        Group {
            if downloadingCard == index {
                HStack(spacing: 5) {
                    ProgressView()
                        .controlSize(.small)
                        .accessibilityLabel("正在下载《\(title)》")
                    Text("下载中")
                        .font(.caption)
                        .lineLimit(1)
                    Button("取消下载", systemImage: "xmark", action: cancelWork)
                        .labelStyle(.iconOnly)
                        .buttonStyle(.glass)
                        .controlSize(.mini)
                }
            } else {
                Button("下载 CBZ", systemImage: "arrow.down.circle") { download(archive, title: title, index: index) }
                    .buttonStyle(.glass)
                    .controlSize(.small)
                    .disabled(work != nil)
                    .help("下载《\(title)》到本地书库")
            }
        }
        .frame(minHeight: 24, alignment: .leading)
    }

    private func cardFace(_ entry: OPDSCatalogue.Entry, client: OPDSClient) -> some View {
        VStack(alignment: .leading, spacing: 5) {
            OPDSCoverArtwork(entry: entry, client: client)
            Text(entry.title)
                .font(.callout.weight(.medium))
                .lineLimit(2, reservesSpace: true)
                .multilineTextAlignment(.leading)
                .frame(maxWidth: .infinity, alignment: .topLeading)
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
                route = [Page(feed: feed)]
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
            route.append(Page(feed: feed))
        }
    }

    private func download(_ url: URL, title: String, index: Int) {
        guard let client, work == nil else { return }
        downloadingCard = index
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
                downloadingCard = nil
                work = nil
            }
            do { try await action() }
            catch {
                if !Task.isCancelled {
                    // Foundation transport errors may embed the original URL, so do not display those verbatim.
                    if let error = error as? OPDSClient.Failure { failure = error.localizedDescription }
                    else if let error = error as? OPDSCatalogue.Failure { failure = error.localizedDescription }
                    else if let error = error as? OPDSDownloadRoute.Failure { failure = error.localizedDescription }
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

private struct OPDSCoverArtwork: View {
    let entry: OPDSCatalogue.Entry
    let client: OPDSClient
    @State private var image: CGImage?
    @State private var preview: OPDSDirectoryPreview?

    private let shape = RoundedRectangle(cornerRadius: 8)
    private let step: CGFloat = 5

    var body: some View {
        let folder = preview ?? client.cachedPreview(for: entry)
        let backBooks = folder?.backgroundBooks ?? 0
        let badge = entry.directory == nil ? nil : (folder?.stackLabel ?? "目录")
        Color.clear
            .aspectRatio(2.0 / 3.0, contentMode: .fit)
            .overlay {
                GeometryReader { geometry in
                    // Every card reserves the same space, so loading a stack never shifts its title or neighbors.
                    let top = step * 2
                    let width = max(0, geometry.size.width - top)
                    let height = width * 1.5
                    ZStack(alignment: .topLeading) {
                        ForEach([2, 1], id: \.self) { layer in
                            if layer <= backBooks {
                                backCover(layer)
                                    .frame(width: width, height: height)
                                    .offset(x: step * CGFloat(layer), y: top - step * CGFloat(layer))
                            }
                        }
                        frontCover(badge: badge, isStack: backBooks > 0)
                            .frame(width: width, height: height)
                            .offset(y: top)
                    }
                    .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
                }
            }
            .accessibilityElement(children: .ignore)
            .accessibilityLabel(badge ?? "")
            .accessibilityHidden(badge == nil)
            .task(id: entry) {
                await client.loadCard(for: entry) { preview, image in
                    self.preview = preview
                    self.image = image
                }
            }
    }

    private func backCover(_ layer: Int) -> some View {
        shape
            .fill(.background)
            .overlay { shape.fill(.secondary.opacity(layer == 1 ? 0.19 : 0.11)) }
            .overlay { shape.strokeBorder(.secondary.opacity(0.38), lineWidth: 1) }
    }

    private func frontCover(badge: String?, isStack: Bool) -> some View {
        shape
            .fill(.background)
            .overlay { shape.fill(.quaternary) }
            .overlay {
                if let image = image ?? client.cachedCover(for: entry) {
                    GeometryReader { geometry in
                        Image(decorative: image, scale: 1)
                            .resizable()
                            .scaledToFill()
                            .frame(width: geometry.size.width, height: geometry.size.height)
                    }
                } else {
                    Image(systemName: entry.directory == nil ? "book.closed" : isStack ? "books.vertical" : "folder")
                        .font(.largeTitle)
                        .foregroundStyle(.secondary)
                }
            }
            .overlay(alignment: .bottomLeading) {
                if let badge {
                    Label(badge, systemImage: isStack ? "books.vertical" : "folder")
                        .font(.caption.weight(.semibold))
                        .padding(.horizontal, 8)
                        .padding(.vertical, 4)
                        .background(.regularMaterial, in: Capsule())
                        .padding(7)
                }
            }
            .clipShape(shape)
    }
}
