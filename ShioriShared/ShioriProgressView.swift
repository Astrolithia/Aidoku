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
            .accessibilityLabel("进度与书签")
            .help("比较跨设备阅读进度与书签")
            .sheet(isPresented: $presented) {
                ShioriProgressView(session: session, shelf: shelf, acquisition: acquisition, title: title, client: client)
            }
            #else
            Button("进度与书签", systemImage: "bookmark.circle") { presented = true }
                .labelStyle(.iconOnly)
                .buttonStyle(.glass)
                .help("比较跨设备阅读进度与书签")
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
    @ObservedObject private var bookmarkStore = ShioriBookmarkStore.shared
    @AppStorage(CommunityReadingPolicy.key) private var isPrivate = false

    private enum StateOfComparison {
        case loading, ready(Reading, Reading.Remote), failed(String), finished(String)
    }
    @State private var state = StateOfComparison.loading
    @State private var requestID = UUID()
    @State private var pending: Reading.Action?
    @State private var confirmed: Reading.Action?
    @State private var remoteBookmarks: [ShioriRemoteBookmarks.RemoteItem] = []
    @State private var localBookKey = ""
    @State private var newBookmarkLabel = ""
    @State private var bookmarkNotice: String?
    @State private var isUpdatingBookmark = false

    var body: some View {
        NavigationStack {
            Form {
                Section {
                    HStack {
                        Text(title).font(.headline)
                        Spacer()
                        if acquisition.format == .epub {
                            Text("轻小说 EPUB")
                                .font(.callout)
                                .foregroundStyle(.secondary)
                        }
                    }
                }
                switch state {
                case .loading:
                    ProgressView("正在读取阅读进度与书签…")
                case .ready(let local, let remote):
                    comparison(local, remote)
                    bookmarksSection(local)
                case .failed(let message):
                    Text(message)
                    Button("重新比较") { restart() }
                        .buttonStyle(.glass)
                case .finished(let message):
                    Label(message, systemImage: "checkmark.circle")
                }
            }
            .formStyle(.grouped)
            .navigationTitle("阅读进度与书签")
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("关闭") { dismiss() }
                        .buttonStyle(.glass)
                        .disabled(confirmed != nil || isUpdatingBookmark)
                }
            }
        }
#if os(macOS)
        .frame(minWidth: 440, idealWidth: 500, minHeight: 440, idealHeight: 540)
#endif
        .interactiveDismissDisabled(confirmed != nil || isUpdatingBookmark)
        .task(id: requestID) { await perform() }
        .onChange(of: isPrivate) { _, value in if value { dismiss() } }
        .confirmationDialog("确认更改阅读进度？", isPresented: Binding(
            get: { pending != nil }, set: { if !$0 { pending = nil } }
        ), titleVisibility: .visible, presenting: pending) { action in
            Button(action == .adopt ? "采用服务器位置" : "提交到服务器") {
                confirmed = action
                requestID = UUID()
            }
            .disabled(action == .submit && !client.access.canWrite)
        } message: { action in
            Text(action == .adopt ? "下次打开本册时从服务器记录的位置继续，不会更改其他设备。" : "将本机进度和阅读状态写入服务器，其他设备也能同步接续。需要具有写入权限的设备令牌。")
        }
    }

    @ViewBuilder
    private func comparison(_ local: Reading, _ remote: Reading.Remote) -> some View {
        let headerText = local.isNovel
            ? "文件版本 \(local.edition.version) · 轻小说共 \(local.edition.characters.formatted()) 字"
            : "文件版本 \(local.edition.version) · 漫画共 \(local.edition.pages) 页"
        Section(headerText) {
            LabeledContent("本机", value: localDisplay(local))
            LabeledContent("服务器", value: remoteDisplay(local, remote))
        }
        Section {
            if confirmed != nil {
                ProgressView("正在核对并更新…")
            } else if local.exceedsServerLength {
                Text("本机位置超出服务器声明的正文长度，仅保留在本机。仍可查看和导入服务器书签。")
            } else if local.canAdopt(remote) {
                Button(adoptButtonLabel(local, remote)) { pending = .adopt }
                    .buttonStyle(.glassProminent)
            } else if local.canSubmit(to: remote) {
                if client.access.canWrite {
                    Button(submitButtonLabel(local)) { pending = .submit }
                        .buttonStyle(.glassProminent)
                } else {
                    Text("本机进度领先，当前连接不能提交进度。")
                }
            } else if remote.revision > 0 && isSamePosition(local, remote) {
                Text("本机与服务器的阅读位置一致。")
            } else if remote.status == .completed {
                Text("服务器已标记读完，不会回退覆盖完成状态。")
            } else {
                Text("本机还没有当前文件版本的阅读记录。请先在本地书架打开阅读。")
            }
        } footer: {
            Text(local.isNovel ? "轻小说按字符偏移独立同步（不与漫画页码混用），只向前更新。" : "只向前更新。比较不会修改进度，提交末页会标记读完。")
        }
    }

    @ViewBuilder
    private func bookmarksSection(_ local: Reading) -> some View {
        let unsynced = client.access.canWrite
            ? bookmarkStore.unsyncedPayloads(bookKey: localBookKey, edition: local.edition, existingRemote: remoteBookmarks)
            : []
        let localCount = localBookKey.isEmpty ? 0 : bookmarkStore.bookmarks(sourceID: ShioriBookmarkStore.localSourceID, bookKey: localBookKey).count
        let unimportedCount = localBookKey.isEmpty ? 0 : remoteBookmarks.filter { remote in
            switch remote.format {
            case .cbz:
                bookmarkStore.hasPageBookmark(sourceID: ShioriBookmarkStore.localSourceID, bookKey: localBookKey, chapterKey: "local-pages", page: remote.page) == nil
            case .epub:
                bookmarkStore.hasNovelBookmark(sourceID: ShioriBookmarkStore.localSourceID, bookKey: localBookKey, chapterKey: "local-pages", nearOffset: remote.resolvedTextOffset, tolerance: 24) == nil
            }
        }.count

        Section {
            if !localBookKey.isEmpty, (!unsynced.isEmpty || unimportedCount > 0) {
                HStack(spacing: 8) {
                    if !unsynced.isEmpty {
                        Button("上传本机书签（\(unsynced.count)）") {
                            Task { await pushLocalBookmarks(unsynced, local: local) }
                        }
                        .buttonStyle(.glassProminent)
                        .disabled(isUpdatingBookmark)
                    }
                    if unimportedCount > 0 {
                        Button("导入到阅读器（\(unimportedCount)）") {
                            importRemoteIntoReader(local: local)
                        }
                        .buttonStyle(.glass)
                        .disabled(isUpdatingBookmark)
                    }
                }
            }
            if !client.access.canWrite {
                Text("当前连接可查看和导入书签，不能修改服务器书签。")
                    .foregroundStyle(.secondary)
            } else if hasLocalPosition(local), !local.exceedsServerLength {
                HStack(spacing: 8) {
                    TextField("为当前本机阅读位置添加书签备注（可选）", text: $newBookmarkLabel)
                    Button("保存书签") {
                        Task { await addRemoteBookmark(from: local) }
                    }
                    .buttonStyle(.glassProminent)
                    .disabled(isUpdatingBookmark)
                }
            }
            if let bookmarkNotice {
                Text(bookmarkNotice)
                    .font(.callout)
                    .foregroundStyle(.secondary)
            }
            if remoteBookmarks.isEmpty {
                Text("暂无服务端书签。")
                    .foregroundStyle(.secondary)
            } else {
                ForEach(remoteBookmarks) { bm in
                    HStack(spacing: 10) {
                        VStack(alignment: .leading, spacing: 3) {
                            Text(bm.label?.isEmpty == false ? bm.label! : bm.displayLocator)
                                .font(.callout.weight(.medium))
                            if bm.label?.isEmpty == false {
                                Text(bm.displayLocator)
                                    .font(.callout)
                                    .foregroundStyle(.secondary)
                            }
                            if let excerpt = bm.excerpt, !excerpt.isEmpty {
                                Text(excerpt)
                                    .font(.callout)
                                    .foregroundStyle(.secondary)
                                    .lineLimit(2)
                            }
                        }
                        Spacer()
                        Button("跳转至此") {
                            jumpToBookmark(bm, local: local)
                        }
                        .buttonStyle(.glass)
                        .disabled(isUpdatingBookmark)

                        if client.access.canWrite {
                            Button(role: .destructive) {
                                Task { await removeRemoteBookmark(id: bm.id, local: local) }
                            } label: {
                                Image(systemName: "trash")
                            }
                            .accessibilityLabel("删除服务器书签")
                            .buttonStyle(.glass)
                            .disabled(isUpdatingBookmark)
                        }
                    }
                }
            }
        } header: {
            Text(localCount > 0 ? "服务端书签（版本绑定 · 本机阅读器 \(localCount) 条）" : "服务端书签（版本绑定）")
        }
    }

    private func hasLocalPosition(_ local: Reading) -> Bool {
        local.isNovel ? (local.textOffset != nil) : (local.page != nil)
    }

    private func localDisplay(_ local: Reading) -> String {
        if local.isNovel {
            guard let offset = local.textOffset else { return "暂无记录" }
            if local.exceedsServerLength { return "位置 \(offset.formatted())（仅本机）" }
            let pct = local.edition.characters > 0 ? min(100, Int(Double(offset) * 100.0 / Double(local.edition.characters))) : 0
            return "第 \(offset.formatted()) 字（\(pct)%）"
        }
        return local.page.map { "第 \($0 + 1) 页" } ?? "暂无书签"
    }

    private func remoteDisplay(_ local: Reading, _ remote: Reading.Remote) -> String {
        guard remote.revision > 0 else { return "暂无记录" }
        let suffix = remote.status == .completed ? " · 已读完" : ""
        if local.isNovel {
            let offset = remote.resolvedTextOffset
            let pct = local.edition.characters > 0 ? min(100, Int(Double(offset) * 100.0 / Double(local.edition.characters))) : 0
            return "第 \(offset.formatted()) 字（\(pct)%）" + suffix
        }
        return "第 \(remote.page + 1) 页" + suffix
    }

    private func adoptButtonLabel(_ local: Reading, _ remote: Reading.Remote) -> String {
        if local.isNovel {
            return "采用服务器进度（第 \(remote.resolvedTextOffset.formatted()) 字）"
        }
        return "采用服务器第 \(remote.page + 1) 页"
    }

    private func submitButtonLabel(_ local: Reading) -> String {
        if local.isNovel, let offset = local.textOffset {
            return "提交本机进度（第 \(offset.formatted()) 字）"
        }
        if let page = local.page {
            return "提交本机第 \(page + 1) 页"
        }
        return "提交本机进度"
    }

    private func isSamePosition(_ local: Reading, _ remote: Reading.Remote) -> Bool {
        if local.isNovel {
            return local.textOffset == remote.resolvedTextOffset
        }
        return local.page == remote.page
    }

    private func checkBookmarkTarget(_ local: Reading) throws {
        try Task.checkCancellation()
        guard try localProgress() == local else { throw Reading.Failure.changed }
    }

    private func loadBookmarks(for local: Reading) async throws -> [ShioriRemoteBookmarks.RemoteItem] {
        try checkBookmarkTarget(local)
        let bookmarks = try await client.listBookmarks(bookID: local.edition.id)
        try checkBookmarkTarget(local)
        return bookmarks.filter { $0.isValid(for: local.edition) }
    }

    private func jumpToBookmark(_ bm: ShioriRemoteBookmarks.RemoteItem, local: Reading) {
        do {
            try checkBookmarkTarget(local)
            try local.jump(to: bm)
        } catch {
            bookmarkNotice = OPDSClient.failureMessage(for: error)
            return
        }
        if !localBookKey.isEmpty {
            _ = bookmarkStore.importRemoteBookmarks([bm], bookKey: localBookKey, edition: local.edition, isPrivate: isPrivate)
        }
        state = .finished("已将本机打开位置定位到 \(bm.displayLocator)，下次打开生效。")
    }

    private func importRemoteIntoReader(local: Reading) {
        guard !localBookKey.isEmpty else { return }
        do { try checkBookmarkTarget(local) }
        catch { bookmarkNotice = OPDSClient.failureMessage(for: error); return }
        let added = bookmarkStore.importRemoteBookmarks(remoteBookmarks, bookKey: localBookKey, edition: local.edition, isPrivate: isPrivate)
        bookmarkNotice = added > 0 ? "已导入 \(added) 条服务端书签到本机阅读器。" : "所有服务端书签均已在本机阅读器中。"
    }

    private func pushLocalBookmarks(
        _ batch: [(localID: UUID, payload: ShioriRemoteBookmarks.CreatePayload)],
        local: Reading
    ) async {
        guard !batch.isEmpty else { return }
        isUpdatingBookmark = true
        defer { isUpdatingBookmark = false }
        var uploaded = 0
        do {
            for item in batch {
                try checkBookmarkTarget(local)
                let created = try await client.createBookmark(bookID: local.edition.id, payload: item.payload)
                try checkBookmarkTarget(local)
                guard created.isValid(for: local.edition) else { throw ShioriRemoteBookmarks.Failure.invalidResponse }
                bookmarkStore.markSynced(id: item.localID, remoteID: created.id, editionVersion: created.asset_version)
                uploaded += 1
            }
            remoteBookmarks = (try? await loadBookmarks(for: local)) ?? remoteBookmarks
            bookmarkNotice = "已同步 \(uploaded) 条本机阅读器书签到服务器。"
        } catch {
            if uploaded > 0 {
                remoteBookmarks = (try? await loadBookmarks(for: local)) ?? remoteBookmarks
            }
            bookmarkNotice = OPDSClient.failureMessage(for: error)
        }
    }

    private func addRemoteBookmark(from local: Reading) async {
        isUpdatingBookmark = true
        defer { isUpdatingBookmark = false }
        let cleanLabel = newBookmarkLabel
        let payload = ShioriRemoteBookmarks.CreatePayload(
            edition: local.edition,
            page: local.page ?? 0,
            textOffset: local.textOffset ?? 0,
            label: cleanLabel
        )
        do {
            try checkBookmarkTarget(local)
            let created = try await client.createBookmark(bookID: local.edition.id, payload: payload)
            try checkBookmarkTarget(local)
            guard created.isValid(for: local.edition) else { throw ShioriRemoteBookmarks.Failure.invalidResponse }
            if !localBookKey.isEmpty {
                _ = bookmarkStore.importRemoteBookmarks([created], bookKey: localBookKey, edition: local.edition, isPrivate: isPrivate)
            }
            newBookmarkLabel = ""
            remoteBookmarks = (try? await loadBookmarks(for: local)) ?? remoteBookmarks
            bookmarkNotice = "已保存书签到服务器并同步至本机阅读器。"
        } catch {
            bookmarkNotice = OPDSClient.failureMessage(for: error)
        }
    }

    private func removeRemoteBookmark(id: String, local: Reading) async {
        isUpdatingBookmark = true
        defer { isUpdatingBookmark = false }
        do {
            try checkBookmarkTarget(local)
            try await client.deleteBookmark(bookID: local.edition.id, bookmarkID: id)
            remoteBookmarks.removeAll { $0.id == id }
            bookmarkNotice = "已删除书签。"
        } catch {
            bookmarkNotice = OPDSClient.failureMessage(for: error)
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
                state = .finished(action == .adopt ? "已更新本机阅读位置，下次打开本册生效。" : "服务器已确认新的阅读进度。")
            } else {
                let local = try localProgress()
                let resolvedKey: String = {
                    guard let entry = shelf.entries.first(where: { $0.id == local.shelfID }),
                          let resolved = try? shelf.resolve(entry) else { return "" }
                    return resolved.url.standardizedFileURL.path
                }()
                let remote = try await client.readingProgress(local)
                let bms = (try? await loadBookmarks(for: local)) ?? []
                try Task.checkCancellation()
                guard try localProgress() == local else { throw Reading.Failure.changed }
                localBookKey = resolvedKey
                remoteBookmarks = bms
                state = .ready(local, remote)
            }
        } catch {
            if !Task.isCancelled { state = .failed(OPDSClient.failureMessage(for: error)) }
        }
    }
}
