import SwiftUI

struct ShioriProgressButton: View {
    let session: OPDSWindowSession
    @ObservedObject var shelf: LocalComicShelf
    let acquisition: OPDSAcquisition
    let title: String
    @State private var presented = false
    @AppStorage(CommunityReadingPolicy.key) private var isPrivate = false

    var body: some View {
        if !isPrivate, acquisition.edition != nil, let client = session.client, client.library != nil {
            #if os(macOS)
            Button {
                presented = true
            } label: {
                Image(systemName: "bookmark.circle")
                    .shioriMacGlassCircle()
            }
            .buttonStyle(.plain)
            .accessibilityLabel("比较阅读进度")
            .help("比较本机和服务器的阅读进度")
            .sheet(isPresented: $presented) {
                ShioriProgressView(session: session, shelf: shelf, acquisition: acquisition, title: title, client: client)
            }
            #else
            Button("比较阅读进度", systemImage: "bookmark.circle") { presented = true }
                .labelStyle(.iconOnly)
                .buttonStyle(.borderless)
                .help("比较本机和服务器的阅读进度")
                .sheet(isPresented: $presented) {
                    ShioriProgressView(session: session, shelf: shelf, acquisition: acquisition, title: title, client: client)
                }
            #endif
        }
    }
}

private struct ShioriProgressView: View {
    typealias Reading = ShioriReadingProgress
    let session: OPDSWindowSession
    @ObservedObject var shelf: LocalComicShelf
    let acquisition: OPDSAcquisition
    let title: String
    let client: OPDSClient
    @Environment(\.dismiss) private var dismiss
    @AppStorage(CommunityReadingPolicy.key) private var isPrivate = false

    private enum StateOfComparison {
        case loading, ready(Reading, Reading.Remote), failed(String), finished(String)
    }
    @State private var state = StateOfComparison.loading
    @State private var requestID = UUID()
    @State private var pending: Reading.Action?
    @State private var confirmed: Reading.Action?

    var body: some View {
        NavigationStack {
            Form {
                Section { Text(title).font(.headline) }
                switch state {
                case .loading:
                    ProgressView("正在比较阅读进度…")
                case .ready(let local, let remote):
                    comparison(local, remote)
                case .failed(let message):
                    Text(message)
                    Button("重新比较") { restart() }
                case .finished(let message):
                    Label(message, systemImage: "checkmark.circle")
                }
            }
            .formStyle(.grouped)
            .navigationTitle("阅读进度")
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("关闭") { dismiss() }.disabled(confirmed != nil)
                }
            }
        }
#if os(macOS)
        .frame(minWidth: 390, idealWidth: 440, minHeight: 340, idealHeight: 400)
#endif
        .interactiveDismissDisabled(confirmed != nil)
        .task(id: requestID) { await perform() }
        .onChange(of: isPrivate) { _, value in if value { dismiss() } }
        .confirmationDialog("确认更改阅读进度？", isPresented: Binding(
            get: { pending != nil }, set: { if !$0 { pending = nil } }
        ), titleVisibility: .visible, presenting: pending) { action in
            Button(action == .adopt ? "更新本机书签" : "提交到服务器") {
                confirmed = action
                requestID = UUID()
            }
        } message: { action in
            Text(action == .adopt ? "下次打开本卷时从服务器页码继续，不会更改其他设备。" : "将本机页码和阅读状态写入服务器，其他设备也能看到。需要有写入权限的设备令牌。")
        }
    }

    @ViewBuilder
    private func comparison(_ local: Reading, _ remote: Reading.Remote) -> some View {
        Section("文件版本 \(local.edition.version) · 共 \(local.edition.pages) 页") {
            LabeledContent("本机", value: local.page.map { "第 \($0 + 1) 页" } ?? "暂无书签")
            LabeledContent("服务器", value: remote.revision == 0 ? "暂无记录" :
                "第 \(remote.page + 1) 页" + (remote.status == .completed ? " · 已读完" : ""))
        }
        Section {
            if confirmed != nil {
                ProgressView("正在核对并更新…")
            } else if local.canAdopt(remote) {
                Button("采用服务器第 \(remote.page + 1) 页") { pending = .adopt }
            } else if local.canSubmit(to: remote), let page = local.page {
                Button("提交本机第 \(page + 1) 页") { pending = .submit }
            } else if remote.revision > 0 && local.page == remote.page {
                Text("两边的页码相同。")
            } else if remote.status == .completed {
                Text("服务器已标记读完，不会覆盖完成状态。")
            } else {
                Text("本机还没有当前文件版本的阅读记录。请先在本地书架打开这一卷。")
            }
        } footer: {
            Text("只向前更新。比较不会修改进度，提交末页会标记读完。")
        }
    }

    private func restart() {
        state = .loading
        requestID = UUID()
    }

    private func localProgress() throws -> Reading {
        guard session.client === client, let edition = acquisition.edition,
              let key = session.acquisitionKey(for: acquisition), case .complete = session.downloads.state(for: key, shelf: shelf),
              let entry = shelf.index.opdsDownload(for: key) else { throw Reading.Failure.changed }
        return try Reading(entry: entry, edition: edition, isPrivate: isPrivate)
    }

    private func perform() async {
        defer { confirmed = nil }
        do {
            if let action = confirmed, case .ready(let local, let remote) = state {
                try await local.apply(action, comparedWith: remote, current: localProgress, exchange: client.readingProgress)
                state = .finished(action == .adopt ? "已更新本机书签，下次打开本卷生效。" : "服务器已确认新的阅读进度。")
            } else {
                let local = try localProgress()
                let remote = try await client.readingProgress(local)
                try Task.checkCancellation()
                guard try localProgress() == local else { throw Reading.Failure.changed }
                state = .ready(local, remote)
            }
        } catch {
            if !Task.isCancelled { state = .failed(OPDSClient.failureMessage(for: error)) }
        }
    }
}
