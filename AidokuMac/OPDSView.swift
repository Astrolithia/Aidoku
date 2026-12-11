import CoreGraphics
import SwiftUI

struct OPDSView: View {
    @Bindable var session: OPDSWindowSession
    let onShowLocalShelf: () -> Void

    private let columns = [GridItem(.adaptive(minimum: 122, maximum: 172), spacing: 16, alignment: .top)]

    @EnvironmentObject private var shelf: LocalComicShelf
    @State private var grouping: OPDSDirectoryIdentity?
    @State private var dissolving: LocalComicShelfIndex.Group?

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            if let status = session.status, session.downloadingCard == nil {
                HStack {
                    ProgressView(status).controlSize(.small)
                    Button("取消", action: session.cancelWork)
                }
            }
            if let failure = session.failure {
                Label(failure, systemImage: "exclamationmark.circle").foregroundStyle(.secondary)
            }
            if let page = session.route.last, let client = session.client {
                catalogue(page.feed, client: client).id(page.id)
            } else {
                connectionForm
            }
        }
        .padding()
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
        .navigationTitle(session.route.last?.feed.title ?? "OPDS")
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
    }

    private var connectionForm: some View {
        Form {
            TextField("目录地址", text: $session.address, prompt: Text("https://example.org/opds/index.xml"))
            TextField("账号", text: $session.username)
            SecureField("密码", text: $session.password)
            Text("支持 OPDS 1.x 和 HTTP Basic 登录。账号密码仅在本次连接中使用。")
                .font(.callout)
                .foregroundStyle(.secondary)
            Button("连接", systemImage: "link", action: session.connect)
                .buttonStyle(.glassProminent)
                .disabled(session.address.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
        }
        .frame(maxWidth: 480)
        .disabled(session.isWorking)
    }

    private func catalogue(_ feed: OPDSCatalogue, client: OPDSClient) -> some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack {
                if session.route.count > 1 {
                    Button("返回", systemImage: "chevron.left", action: session.goBack)
                    .buttonStyle(.glass)
                    .keyboardShortcut(.cancelAction)
                    .disabled(session.isWorking)
                }
                if let notice = session.notice {
                    Label(notice, systemImage: "checkmark.circle")
                        .font(.callout)
                        .lineLimit(1)
                        .help(notice)
                    Button("查看本地书库", action: onShowLocalShelf)
                        .buttonStyle(.glass)
                }
                Spacer()
                if let directory = session.route.last?.directory,
                   feed.entries.contains(where: { $0.archive != nil }) {
                    if let group = shelf.index.group(forDirectory: directory.key) {
                        Button("已按目录归组", systemImage: "books.vertical") { dissolving = group }
                            .buttonStyle(.glass)
                            .disabled(session.isWorking)
                            .help("此目录下载的卷会进入同一个本地作品；点击可解散归组")
                    } else {
                        Button("按目录归组…", systemImage: "books.vertical") { grouping = directory }
                            .buttonStyle(.glass)
                            .disabled(session.isWorking)
                    }
                }
                Button("断开连接", action: session.disconnect)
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
                    Button("下一页", systemImage: "chevron.right") { session.browseNext(next) }
                        .buttonStyle(.glass)
                        .disabled(session.isWorking)
                        .padding(.top, 10)
                        .frame(maxWidth: .infinity, alignment: .leading)
                }
            }
        }
    }

    private func card(_ entry: OPDSCatalogue.Entry, index: Int, client: OPDSClient) -> some View {
        VStack(alignment: .leading, spacing: 5) {
            if let directory = entry.directory {
                Button { session.browseDirectory(directory, title: entry.title) } label: {
                    cardFace(entry, client: client)
                        .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .disabled(session.isWorking)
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
            if session.downloadingCard == index {
                HStack(spacing: 5) {
                    ProgressView()
                        .controlSize(.small)
                        .accessibilityLabel("正在下载《\(title)》")
                    Text("下载中")
                        .font(.caption)
                        .lineLimit(1)
                    Button("取消下载", systemImage: "xmark", action: session.cancelWork)
                        .labelStyle(.iconOnly)
                        .buttonStyle(.glass)
                        .controlSize(.mini)
                }
            } else {
                Button("下载 CBZ", systemImage: "arrow.down.circle") { session.download(archive, title: title, index: index, into: shelf) }
                    .buttonStyle(.glass)
                    .controlSize(.small)
                    .disabled(session.isWorking)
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
