import CoreGraphics
import SwiftUI

struct OPDSView: View {
    @Bindable var session: OPDSWindowSession
    let onShowLocalShelf: () -> Void

    private let columns = [GridItem(.adaptive(minimum: 122, maximum: 172), spacing: 16, alignment: .top)]

    @EnvironmentObject private var shelf: LocalComicShelf
    @EnvironmentObject private var servers: OPDSServerStore
    @AppStorage(ComicVolumeLayout.storageKey) private var volumeLayout = ComicVolumeLayout.list
    @State private var grouping: OPDSDirectoryIdentity?
    @State private var dissolving: LocalComicShelfIndex.Group?
    @State private var removingServer: OPDSSavedServer?

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            if let status = session.status {
                HStack {
                    ProgressView(status).controlSize(.small)
                    Button("取消", action: session.cancelWork)
                }
            }
            if let failure = session.failure {
                Label(failure, systemImage: "exclamationmark.circle").foregroundStyle(.secondary)
            }
            if let page = session.route.last, let client = session.client {
                catalogue(page, client: client)
                    .id(page.id)
                    .task(id: page.id) {
                        if !Task.isCancelled { session.classifyExistingDownloads(in: shelf) }
                    }
            } else {
                connectionForm
            }
        }
        .padding()
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
        .navigationTitle(navigationTitle)
        .toolbar {
            if let page = session.route.last, isVolumeDetail(page) {
                ToolbarItem(placement: .primaryAction) { ComicVolumeLayoutPicker(layout: $volumeLayout) }
            }
        }
        .alert("按 OPDS 目录归组？", isPresented: Binding(get: { grouping != nil }, set: { if !$0 { grouping = nil } }), presenting: grouping) { directory in
            Button("归为一组") { session.group(directory, into: shelf) }
            Button("取消", role: .cancel) { }
        } message: { directory in
            Text("「\(directory.title)」中已记录来源且未分组的卷，以及后续从此目录下载的卷，会在本地书库合为一张卡片。已手动归组的卷不变。")
        }
        .confirmationDialog("解散 OPDS 归组？", isPresented: Binding(get: { dissolving != nil }, set: { if !$0 { dissolving = nil } }), presenting: dissolving) { group in
            Button("解散归组", role: .destructive) { session.dissolve(group, in: shelf) }
            Button("取消", role: .cancel) { }
        } message: { _ in
            Text("此目录后续下载将不再自动归组。已下载的各卷会回到本地书库，文件和页码不变。")
        }
        .confirmationDialog("移除已保存的服务器？", isPresented: Binding(
            get: { removingServer != nil }, set: { if !$0 { removingServer = nil } }
        ), presenting: removingServer) { server in
            Button("移除服务器", role: .destructive) { session.removeServer(server.id, using: servers) }
            Button("取消", role: .cancel) { }
        } message: { server in
            Text("「\(server.name)」和保存的密码会被移除，已下载漫画和阅读进度不变。")
        }
    }

    private var connectionForm: some View {
        let hasSavedPassword = servers.servers.contains(where: session.canUsePassword(from:))
        return ScrollView {
            VStack(alignment: .leading, spacing: 18) {
                if servers.loadFailed {
                    Label("无法读取已保存的服务器。仍可临时连接。", systemImage: "exclamationmark.circle")
                        .foregroundStyle(.secondary)
                } else if !servers.servers.isEmpty {
                    savedServers
                }
                Form {
                    TextField("目录地址", text: $session.address, prompt: Text("https://example.org/opds/index.xml"))
                    TextField("账号", text: $session.username)
                    SecureField("密码", text: $session.password, prompt: Text(hasSavedPassword ? "留空则使用钥匙串密码" : "若服务器要求登录"))
                    if session.canSaveInputAddress, !servers.loadFailed {
                        Toggle("保存服务器", isOn: $session.savesServer)
                        if session.savesServer {
                            TextField("显示名称", text: $session.serverName, prompt: Text("留空则使用目录名称"))
                            Toggle("将密码存入 macOS 钥匙串", isOn: $session.remembersPassword)
                                .disabled(session.username.isEmpty)
                        }
                    } else if !session.canSaveInputAddress {
                        Text("含查询参数的地址可能带有令牌，只临时连接，不保存地址或密码。")
                            .font(.callout)
                            .foregroundStyle(.secondary)
                    }
                    Text("支持 OPDS 1.x 和 HTTP Basic。新登录默认保存服务器，密码仅存入本机钥匙串。可以取消勾选。")
                        .font(.callout)
                        .foregroundStyle(.secondary)
                    Button("连接", systemImage: "link") { session.connect(using: servers) }
                        .buttonStyle(.glassProminent)
                        .disabled(session.address.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
                }
            }
            .frame(maxWidth: 520, alignment: .leading)
            .frame(maxWidth: .infinity, alignment: .leading)
        }
        .disabled(session.isWorking || servers.isUpdating)
    }

    private var savedServers: some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack {
                Text("已保存的服务器")
                    .font(.headline)
                    .accessibilityAddTraits(.isHeader)
                Spacer()
                Button("新连接", systemImage: "plus", action: session.newServer)
                    .buttonStyle(.glass)
            }
            ForEach(servers.servers) { server in
                HStack(spacing: 8) {
                    Button { session.selectServer(server) } label: {
                        HStack(spacing: 8) {
                            Image(systemName: session.selectedServerID == server.id ? "checkmark.circle.fill" : "server.rack")
                                .foregroundStyle(.tint)
                            VStack(alignment: .leading, spacing: 3) {
                                Text(server.name).lineLimit(1)
                                Text(server.address.absoluteString)
                                    .font(.caption)
                                    .foregroundStyle(.secondary)
                                    .lineLimit(1)
                                    .truncationMode(.middle)
                            }
                            Spacer(minLength: 0)
                        }
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .padding(6)
                        .contentShape(Rectangle())
                    }
                    .buttonStyle(.plain)
                    .help("填入服务器地址和账号")
                    Menu {
                        if server.remembersPassword {
                            Button("忘记密码", systemImage: "key.slash") { session.forgetServerPassword(server.id, using: servers) }
                        }
                        Button("移除服务器…", systemImage: "trash", role: .destructive) { removingServer = server }
                    } label: {
                        Label("管理服务器", systemImage: "ellipsis.circle")
                            .labelStyle(.iconOnly)
                    }
                    .menuStyle(.borderlessButton)
                    .menuIndicator(.hidden)
                }
                Divider()
            }
        }
    }

    private var navigationTitle: String {
        guard let page = session.route.last else { return "OPDS" }
        return isVolumeDetail(page) ? page.directory?.title ?? page.feed.title : page.feed.title
    }

    private func isVolumeDetail(_ page: OPDSWindowSession.Page) -> Bool {
        guard !page.isCatalogueRoot, let directory = page.directory else { return false }
        return shelf.index.group(forDirectory: directory.key) != nil || session.route.contains { related in
            !related.isCatalogueRoot && related.directory?.key == directory.key
                && related.feed.entries.contains { $0.archive != nil }
        }
    }

    private func catalogue(_ page: OPDSWindowSession.Page, client: OPDSClient) -> some View {
        let feed = page.feed
        return VStack(alignment: .leading, spacing: 8) {
            HStack {
                if session.route.count > 1 {
                    Button("返回", systemImage: "chevron.left", action: session.goBack)
                    .buttonStyle(.glass)
                    .keyboardShortcut(.cancelAction)
                    .disabled(session.isWorking)
                }
                if let title = session.downloads.lastCompletedTitle {
                    let notice = "《\(title)》已在本地书库"
                    Label(notice, systemImage: "checkmark.circle")
                        .font(.callout)
                        .lineLimit(1)
                        .help(notice)
                    Button("查看本地书库", action: onShowLocalShelf)
                        .buttonStyle(.glass)
                }
                Spacer()
                if session.downloads.scheduledCount > 0 || !session.downloads.failures.isEmpty { downloadQueueMenu }
                if let directory = session.route.last?.directory,
                   feed.entries.contains(where: { $0.archive != nil }) {
                    if let group = shelf.index.group(forDirectory: directory.key) {
                        Button(group.inferred == true ? "已自动归组" : "已按目录归组", systemImage: "books.vertical") { dissolving = group }
                            .buttonStyle(.glass)
                            .disabled(session.isWorking)
                            .help("此目录下载的卷会进入同一个本地作品；点击可解散归组")
                    } else {
                        Button("按目录归组…", systemImage: "books.vertical") { grouping = directory }
                            .buttonStyle(.glass)
                            .disabled(session.isWorking)
                    }
                }
                Button("断开连接") { session.disconnect(using: servers) }
                    .buttonStyle(.glass)
            }
            if let directory = page.directory, isVolumeDetail(page) {
                volumes(feed, in: directory, client: client, inferred: session.recognizedSeries != nil)
            } else {
                catalogueGrid(feed, client: client)
            }
        }
    }

    private func catalogueGrid(_ feed: OPDSCatalogue, client: OPDSClient) -> some View {
        ScrollView {
            if feed.entries.isEmpty {
                ContentUnavailableView("此目录没有书目", systemImage: "books.vertical")
                    .frame(maxWidth: .infinity)
            } else {
                LazyVGrid(columns: columns, alignment: .leading, spacing: 22) {
                    ForEach(Array(feed.entries.enumerated()), id: \.offset) { _, entry in
                        card(entry, client: client)
                    }
                }
            }
            if let next = feed.next {
                nextPage(next)
                    .padding(.top, 10)
                    .frame(maxWidth: .infinity, alignment: .leading)
            }
        }
    }

    private struct VolumeRow: Identifiable {
        let id: Int
        let entry: OPDSCatalogue.Entry
        let number: Int?
        var title: String { number.map { "卷 \($0.formatted())" } ?? entry.title }
    }

    @ViewBuilder
    private func volumes(_ feed: OPDSCatalogue, in directory: OPDSDirectoryIdentity, client: OPDSClient, inferred: Bool) -> some View {
        let rows = feed.entries.enumerated().map { index, entry in
            VolumeRow(id: index, entry: entry,
                      number: entry.archive == nil ? nil : LocalComicVolumeTitle.number(in: entry.title, work: directory.title))
        }
        let numbered = rows.filter { $0.number != nil }.sorted { lhs, rhs in
            let first = lhs.number ?? 0
            let second = rhs.number ?? 0
            return first == second ? lhs.id < rhs.id : first < second
        }
        let others = rows.filter { $0.number == nil }
        let primary = inferred ? numbered : numbered + others
        let secondary = inferred ? others : []
        let header = volumeHeader(in: directory, client: client)
        if volumeLayout == .cards {
            ScrollView {
                header.padding(.bottom, 10)
                if rows.isEmpty {
                    Text("此目录没有书目。").foregroundStyle(.secondary)
                        .frame(maxWidth: .infinity, alignment: .leading)
                } else {
                    LazyVGrid(columns: columns, alignment: .leading, spacing: 22) {
                        ForEach(primary) { row in card(row.entry, client: client, title: row.title) }
                        if !secondary.isEmpty {
                            Section("其他条目") {
                                ForEach(secondary) { row in card(row.entry, client: client, title: row.title) }
                            }
                        }
                    }
                }
                if let next = feed.next { nextPage(next).frame(maxWidth: .infinity, alignment: .leading) }
            }
        } else {
            List {
                Section { header }
                if rows.isEmpty {
                    Text("此目录没有书目。").foregroundStyle(.secondary)
                }
                if !primary.isEmpty {
                    let count = primary.filter { $0.entry.archive != nil }.count
                    let heading = feed.next == nil && count == primary.count ? "\(count.formatted()) 册" : "卷册"
                    Section(heading) {
                        ForEach(primary) { row in volumeRow(row.entry, title: row.title) }
                    }
                }
                if !secondary.isEmpty {
                    Section("其他条目") {
                        ForEach(secondary) { row in volumeRow(row.entry, title: row.title) }
                    }
                }
                if let next = feed.next { nextPage(next) }
            }
            .listStyle(.inset)
        }
    }

    private func volumeHeader(in directory: OPDSDirectoryIdentity, client: OPDSClient) -> some View {
        let books = session.route.filter { !$0.isCatalogueRoot && $0.directory?.key == directory.key }
            .flatMap { $0.feed.entries }.filter { $0.archive != nil }
        let numbered = books.compactMap { book in
            LocalComicVolumeTitle.number(in: book.title, work: directory.title).map { (book, $0) }
        }
        let cover = numbered.first { $0.1 == 1 }?.0 ?? numbered.min { $0.1 < $1.1 }?.0 ?? books.first
        return ComicVolumeDetailsHeader(title: directory.title, source: "OPDS", sourceIcon: "externaldrive.connected.to.line.below") {
            if let cover {
                OPDSCoverArtwork(entry: cover, client: client, standalone: true)
                    .id(cover)
            } else {
                CommunityMangaCover(cover: nil)
            }
        }
    }

    private func nextPage(_ next: URL) -> some View {
        Button("下一页", systemImage: "chevron.right") { session.browseNext(next) }
            .buttonStyle(.glass)
            .disabled(session.isWorking)
    }

    private func volumeRow(_ entry: OPDSCatalogue.Entry, title: String) -> some View {
        HStack(spacing: 10) {
            if let directory = entry.directory {
                Button { session.browseDirectory(directory, title: entry.title) } label: {
                    Label(title, systemImage: "folder")
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .disabled(session.isWorking)
            } else {
                Text(title).lineLimit(2)
                Spacer(minLength: 8)
            }
            VStack(alignment: .leading, spacing: 3) { downloadControls(for: entry) }
        }
        .padding(.vertical, 3)
        .listRowSeparator(.visible, edges: .bottom)
        .help(entry.title)
    }

    private func card(_ entry: OPDSCatalogue.Entry, client: OPDSClient, title: String? = nil) -> some View {
        let title = title ?? entry.title
        return VStack(alignment: .leading, spacing: 5) {
            if let directory = entry.directory {
                Button { session.browseDirectory(directory, title: entry.title) } label: {
                    cardFace(entry, client: client, title: title)
                        .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .disabled(session.isWorking)
                .help("打开目录：\(entry.title)")
            } else {
                cardFace(entry, client: client, title: title)
            }
            downloadControls(for: entry)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }

    private var downloadQueueMenu: some View {
        let queue = session.downloads
        return Menu {
            if let active = queue.active {
                Section("当前下载") {
                    Text("\(active.title) · \(active.acquisition.format.label)")
                    Button("取消当前下载", systemImage: "xmark") { queue.cancel(active.id) }
                        .disabled(queue.isCancelling)
                }
            }
            if !queue.pending.isEmpty {
                Section("排队中（\(queue.pending.count.formatted())）") {
                    ForEach(queue.pending) { job in
                        Button("取消《\(job.title)》的 \(job.acquisition.format.label)", systemImage: "xmark") { queue.cancel(job.id) }
                    }
                }
            }
            if !queue.failures.isEmpty {
                Section("下载失败") {
                    ForEach(queue.failures) { failure in
                        Button("重试《\(failure.job.title)》的 \(failure.job.acquisition.format.label)", systemImage: "arrow.clockwise") {
                            session.retryDownload(failure.id, into: shelf)
                        }
                        .help(failure.reason)
                    }
                }
            }
        } label: {
            Label("下载队列 \(queue.scheduledCount.formatted())", systemImage: queue.failures.isEmpty ? "arrow.down.circle" : "exclamationmark.circle")
        }
        .menuStyle(.borderlessButton)
        .help("查看、取消或重试当前 OPDS 窗口的下载")
    }

    @ViewBuilder
    private func downloadControls(for entry: OPDSCatalogue.Entry) -> some View {
        if !entry.acquisitions.isEmpty {
            ForEach(entry.acquisitions, id: \.self) { acquisition in
                downloadControl(acquisition, title: entry.title)
            }
        } else if entry.directory == nil {
            Text("未提供可下载的 CBZ 或 EPUB")
                .font(.caption)
                .foregroundStyle(.secondary)
        }
    }

    private func downloadControl(_ acquisition: OPDSAcquisition, title: String) -> some View {
        let state = session.acquisitionKey(for: acquisition).map { session.downloads.state(for: $0, shelf: shelf) } ?? .available
        return Group {
            switch state {
            case .waiting(let job):
                queueStatus("排队中", symbol: "clock", job: job)
            case .active(let job):
                queueStatus("下载中", symbol: nil, job: job)
            case .cancelling:
                Label("正在取消", systemImage: "xmark.circle")
                    .font(.caption)
                    .foregroundStyle(.secondary)
            case .complete:
                downloadButton(acquisition, title: title, downloaded: true)
            case .failed(let failure, let downloaded):
                downloadButton(acquisition, title: title, downloaded: downloaded, failure: failure.reason)
            case .available:
                downloadButton(acquisition, title: title, downloaded: false)
            }
        }
        .frame(minHeight: 24, alignment: .leading)
    }

    private func queueStatus(_ status: String, symbol: String?, job: OPDSDownloadQueue.Job) -> some View {
        HStack(spacing: 5) {
            if let symbol {
                Image(systemName: symbol).font(.caption)
            } else {
                ProgressView().controlSize(.small)
            }
            Text(status).font(.caption).lineLimit(1)
            Button("取消《\(job.title)》的 \(job.acquisition.format.label) 下载", systemImage: "xmark") { session.downloads.cancel(job.id) }
                .labelStyle(.iconOnly)
                .buttonStyle(.glass)
                .controlSize(.mini)
        }
    }

    private func downloadButton(_ acquisition: OPDSAcquisition, title: String, downloaded: Bool, failure: String? = nil) -> some View {
        let format = acquisition.format.label
        return HStack(spacing: 4) {
            if downloaded {
                Image(systemName: "checkmark.circle.fill")
                    .font(.caption)
                    .foregroundStyle(.tint)
                    .accessibilityLabel("已下载")
                    .help(failure.map { "旧副本仍可用：\($0)" } ?? "已下载到本地书库")
            }
            Button(failure != nil ? "重试 \(format)" : downloaded ? "重新下载 \(format)" : "下载 \(format)",
                   systemImage: downloaded || failure != nil ? "arrow.clockwise" : "arrow.down.circle") {
                session.download(acquisition, title: title, into: shelf)
            }
            .buttonStyle(.glass)
            .controlSize(.small)
            .help(failure ?? (downloaded ? "重新下载《\(title)》，成功后替换本地副本" : "下载《\(title)》到本地书库"))
        }
    }

    private func cardFace(_ entry: OPDSCatalogue.Entry, client: OPDSClient, title: String) -> some View {
        VStack(alignment: .leading, spacing: 5) {
            OPDSCoverArtwork(entry: entry, client: client)
            Text(title)
                .font(.callout.weight(.medium))
                .lineLimit(2, reservesSpace: true)
                .multilineTextAlignment(.leading)
                .frame(maxWidth: .infinity, alignment: .topLeading)
        }
    }
}

private struct OPDSCoverArtwork: View {
    let entry: OPDSCatalogue.Entry
    let client: OPDSClient
    var standalone = false
    @State private var image: CGImage?
    @State private var preview: OPDSDirectoryPreview?

    private var shape: RoundedRectangle { RoundedRectangle(cornerRadius: 8) }
    private var step: CGFloat { standalone ? 0 : 5 }

    var body: some View {
        let folder = preview ?? client.cachedPreview(for: entry)
        let backBooks = standalone ? 0 : (folder?.backgroundBooks ?? 0)
        let badge = standalone || entry.directory == nil ? nil : (folder?.stackLabel ?? "目录")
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
