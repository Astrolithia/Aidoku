import SwiftUI

struct MobileOPDSView: View {
    @EnvironmentObject private var opdsServers: OPDSServerStore
    @EnvironmentObject private var localShelf: LocalComicShelf

    @State private var session = OPDSWindowSession()

    var body: some View {
        Group {
            if session.client != nil, let currentPage = session.route.last {
                catalogueView(page: currentPage)
            } else {
                connectionView
            }
        }
    }

    private var connectionView: some View {
        Form {
            if !opdsServers.servers.isEmpty {
                Section("已保存的 OPDS 服务器") {
                    ForEach(opdsServers.servers) { server in
                        Button {
                            session.selectServer(server)
                        } label: {
                            HStack {
                                VStack(alignment: .leading, spacing: 3) {
                                    Text(server.name)
                                        .font(.headline)
                                        .foregroundStyle(.primary)
                                    Text(server.subtitle)
                                        .font(.caption)
                                        .foregroundStyle(.secondary)
                                        .lineLimit(1)
                                }
                                Spacer()
                                if session.selectedServerID == server.id {
                                    Image(systemName: "checkmark.circle.fill")
                                        .foregroundStyle(.tint)
                                }
                            }
                        }
                        .swipeActions(edge: .trailing, allowsFullSwipe: false) {
                            Button("删除", role: .destructive) {
                                session.removeServer(server.id, using: opdsServers)
                            }
                            if server.remembersPassword {
                                Button("忘记\(server.mode.secretLabel)") {
                                    session.forgetServerPassword(server.id, using: opdsServers)
                                }
                                .tint(.orange)
                            }
                        }
                    }

                    if let previous = opdsServers.previousServer, previous.remembersPassword || (previous.mode == .standard && previous.username.isEmpty) {
                        Button("快速连接上次服务器：\(previous.name)", systemImage: "bolt.fill") {
                            session.selectServer(previous)
                            session.connect(using: opdsServers, restoring: true)
                        }
                        .disabled(session.isWorking)
                    }
                }
            }

            Section("连接配置") {
                TextField("OPDS 目录地址（https://…）", text: $session.address)
                    .textInputAutocapitalization(.never)
                    .autocorrectionDisabled()
                    .keyboardType(.URL)
                TextField("显示名称（可选）", text: $session.serverName)
                OPDSLoginFields(session: session, hasSavedSecret: opdsServers.servers.contains(where: session.canUsePassword(from:)))

                if session.canSaveInputAddress && !opdsServers.loadFailed {
                    Toggle("保存此服务器", isOn: $session.savesServer)
                    if session.savesServer && session.usesSecret {
                        Toggle("将\(session.authentication.secretLabel)存入钥匙串", isOn: $session.remembersPassword)
                    }
                } else {
                    Text(opdsServers.loadFailed ? "无法读取已保存的服务器，仅临时连接。" : "含查询参数的地址仅临时连接，不保存地址或凭据。")
                        .font(.footnote)
                        .foregroundStyle(.secondary)
                }

                Button {
                    session.connect(using: opdsServers)
                } label: {
                    HStack {
                        Spacer()
                        if session.isWorking {
                            ProgressView()
                        } else {
                            Text("连接 OPDS 目录")
                                .fontWeight(.semibold)
                        }
                        Spacer()
                    }
                }
                .disabled(session.isWorking || session.address.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
            }
            .disabled(session.isWorking || opdsServers.isUpdating)

            if let status = session.status {
                Section {
                    HStack(spacing: 8) {
                        ProgressView()
                        Text(status)
                            .font(.footnote)
                            .foregroundStyle(.secondary)
                    }
                }
            }

            if let failure = session.failure {
                Section {
                    Text(failure)
                        .font(.footnote)
                        .foregroundStyle(.red)
                }
            }
        }
    }

    private func catalogueView(page: OPDSWindowSession.Page) -> some View {
        let feed = page.visibleFeed
        return List {
            Section {
                HStack {
                    if session.route.count > 1 {
                        Button("返回上级", systemImage: "chevron.backward") {
                            session.goBack()
                        }
                        .disabled(session.isWorking)
                    } else {
                        Label(session.displayName, systemImage: "externaldrive.connected.to.line.below")
                            .font(.subheadline.weight(.semibold))
                    }
                    Spacer()
                    Button("断开", role: .destructive) {
                        session.disconnect(using: opdsServers)
                    }
                    .font(.subheadline)
                }
                .buttonStyle(.borderless)

                if session.canSearchLibrary { ShioriSeriesSearch(session: session) }
                if let status = session.status {
                    HStack {
                        ProgressView(status)
                        Spacer()
                        Button("取消", action: session.cancelWork).buttonStyle(.borderless)
                    }
                }
                if let series = session.recognizedSeries {
                    HStack {
                        Label("识别为连载系列：\(series.title)", systemImage: "square.stack.3d.up")
                            .font(.caption)
                            .foregroundStyle(.secondary)
                        Spacer()
                        Button("归组已下载卷") {
                            session.classifyExistingDownloads(in: localShelf)
                        }
                        .font(.caption.weight(.semibold))
                    }
                }
            }

            if session.downloads.active != nil || !session.downloads.pending.isEmpty || !session.downloads.failures.isEmpty {
                opdsQueueSection
            }

            if let failure = session.failure {
                Section {
                    Text(failure)
                        .font(.footnote)
                        .foregroundStyle(.red)
                }
            }

            Section(feed.entries.count == page.feed.entries.count ? feed.title : "\(feed.title) · 匹配 \(feed.entries.count) / \(page.feed.entries.count)") {
                if feed.entries.isEmpty {
                    Text(page.emptyMessage)
                        .foregroundStyle(.secondary)
                } else {
                    ForEach(Array(feed.entries.enumerated()), id: \.offset) { _, entry in
                        opdsEntryRow(entry).id(entry)
                    }
                }

                if let nextURL = page.feed.next {
                    Button {
                        session.browseNext(nextURL)
                    } label: {
                        HStack {
                            Spacer()
                            if session.isWorking {
                                ProgressView()
                            } else {
                                Text("加载下一页")
                            }
                            Spacer()
                        }
                    }
                    .disabled(session.isWorking)
                }
            }
        }
        .listStyle(.insetGrouped)
        .opdsPageSearch(session)
        .refreshable { await session.pullToRefresh() }
    }

    private var opdsQueueSection: some View {
        Section("OPDS 下载队列（存入本地书架）") {
            if let active = session.downloads.active {
                HStack {
                    ProgressView()
                    Text("正在下载：\(active.title)")
                        .font(.footnote)
                        .lineLimit(1)
                    Spacer()
                    Button("取消", role: .destructive) {
                        session.downloads.cancel(active.id)
                    }
                    .font(.caption)
                }
            }
            ForEach(session.downloads.pending) { job in
                HStack {
                    Text(job.title)
                        .font(.footnote)
                        .lineLimit(1)
                    Spacer()
                    Text("等待中")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }
                .swipeActions(edge: .trailing) {
                    Button("取消", role: .destructive) {
                        session.downloads.cancel(job.id)
                    }
                }
            }
            ForEach(session.downloads.failures) { failed in
                HStack {
                    VStack(alignment: .leading, spacing: 2) {
                        Text(failed.job.title)
                            .font(.footnote.weight(.medium))
                            .lineLimit(1)
                        Text(failed.reason)
                            .font(.caption2)
                            .foregroundStyle(.red)
                    }
                    Spacer()
                    Button("重试") {
                        session.retryDownload(failed.id, into: localShelf)
                    }
                    .buttonStyle(.bordered)
                    .controlSize(.small)
                }
            }
        }
    }

    @ViewBuilder
    private func opdsEntryRow(_ entry: OPDSCatalogue.Entry) -> some View {
        HStack(spacing: 12) {
            if let client = session.client {
                MobileOPDSCoverView(client: client, entry: entry)
                    .frame(width: 44, height: 66)
            }

            VStack(alignment: .leading, spacing: 4) {
                Text(entry.title)
                    .font(.subheadline.weight(.medium))
                    .lineLimit(2)
                if entry.directory != nil {
                    Text("目录")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                } else if !entry.acquisitions.isEmpty {
                    Text(entry.acquisitions.map(\.format.label).joined(separator: " / "))
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }
            }

            Spacer(minLength: 8)

            if let directory = entry.directory {
                Button {
                    session.browseDirectory(directory, title: entry.title)
                } label: {
                    Image(systemName: "chevron.right")
                        .font(.footnote.weight(.semibold))
                        .foregroundStyle(.secondary)
                }
                .buttonStyle(.plain)
            } else if !entry.acquisitions.isEmpty {
                HStack(spacing: 6) {
                    ForEach(entry.acquisitions, id: \.self) { acquisition in
                        if let key = session.acquisitionKey(for: acquisition) {
                            downloadActionButton(acquisition: acquisition, key: key, title: entry.title)
                        }
                    }
                }
            }
        }
        .contentShape(Rectangle())
        .onTapGesture {
            if let directory = entry.directory, !session.isWorking {
                session.browseDirectory(directory, title: entry.title)
            }
        }
    }

    @ViewBuilder
    private func downloadActionButton(acquisition: OPDSAcquisition, key: String, title: String) -> some View {
        let state = session.downloads.state(for: key, shelf: localShelf)
        switch state {
        case .available:
            Button(acquisition.format == .epub ? "下载 EPUB" : "下载") {
                session.download(acquisition, title: title, into: localShelf)
            }
            .buttonStyle(.borderedProminent)
            .controlSize(.small)
        case .waiting:
            Text("排队中")
                .font(.caption)
                .foregroundStyle(.secondary)
        case .active, .cancelling:
            ProgressView()
                .controlSize(.small)
        case .complete:
            if acquisition.edition != nil {
                ShioriProgressButton(session: session, shelf: localShelf, acquisition: acquisition, title: title)
                Menu {
                    Button("重新下载这一卷", systemImage: "arrow.clockwise") {
                        session.download(acquisition, title: title, into: localShelf)
                    }
                } label: {
                    Label("已入书架，下载选项", systemImage: "checkmark.circle.fill").labelStyle(.iconOnly)
                }
                .foregroundStyle(.green)
            } else {
                Label("已入书架", systemImage: "checkmark.circle.fill")
                    .font(.caption)
                    .foregroundStyle(.green)
            }
        case .failed(let failed, _):
            Button("重试") {
                session.retryDownload(failed.id, into: localShelf)
            }
            .buttonStyle(.bordered)
            .controlSize(.small)
        }
    }
}

private struct MobileOPDSCoverView: View {
    let client: OPDSClient
    let entry: OPDSCatalogue.Entry
    @State private var image: CGImage?

    var body: some View {
        CommunityCoverFrame(cornerRadius: 6) {
            if let image = image ?? client.cachedCover(for: entry) {
                GeometryReader { proxy in
                    Image(decorative: image, scale: 1)
                        .resizable()
                        .scaledToFill()
                        .frame(width: proxy.size.width, height: proxy.size.height)
                }
            } else {
                CommunityCoverPlaceholder(font: .callout)
            }
        }
        .task(id: entry) {
            await client.loadCard(for: entry) { _, loadedImage in
                if let loadedImage { image = loadedImage }
            }
        }
    }
}
