import SwiftUI

struct CommunityCustomIndexesView: View {
    private typealias Index = CommunityCustomIndex
    private struct Request: Identifiable {
        let id = UUID()
        let url: URL
        let adding: Bool
    }
    private struct Download: Identifiable {
        let url: URL
        let entry: CommunitySourceCatalog.Entry
        let previous: Index.Receipt?
        var id: String { entry.id }
    }

    @Environment(\.dismiss) private var dismiss
    @State private var input = ""
    @State private var saved = Index.saved()
    @State private var request: Request?
    @State private var index: URL?
    @State private var catalog: CommunitySourceCatalog?
    @State private var filter = ""
    @State private var failure: String?
    @State private var download: Download?
    @State private var installed: [String: InstalledCommunitySource] = [:]

    var body: some View {
        NavigationStack {
            List {
                Section {
                    TextField("https://example.org/index.json", text: $input)
                        .autocorrectionDisabled()
#if os(iOS)
                        .keyboardType(.URL).textInputAutocapitalization(.never)
#endif
                    Button("验证并添加索引", systemImage: "plus.circle") {
                        do { open(try Index.address(input), adding: true) }
                        catch { failure = error.localizedDescription }
                    }
                    .disabled(input.isEmpty || request != nil)
                } footer: {
                    Text("仅添加可信的公开 HTTPS 地址。自定义索引保存在本机，按需加载，不参与社区批量更新。移除地址不会卸载插件。")
                }
                if !saved.isEmpty {
                    Section("我的索引") {
                        ForEach(saved, id: \.self) { url in
                            HStack {
                                Button { open(url, adding: false) } label: {
                                    Text(verbatim: url.absoluteString).multilineTextAlignment(.leading)
                                }.disabled(request != nil)
                                Spacer()
                                if index == url { Image(systemName: "checkmark").foregroundStyle(.secondary) }
                                Button("移除地址", systemImage: "minus.circle", role: .destructive) {
                                    do { try Index.set(url, included: false) }
                                    catch { failure = error.localizedDescription }
                                }.labelStyle(.iconOnly).disabled(request != nil)
                            }.buttonStyle(.borderless)
                        }
                    }
                }
                if request != nil { ProgressView("正在读取索引…") }
                if let failure { Text(failure).foregroundStyle(.red) }
                if let index, let catalog {
                    Section {
                        TextField("搜索图源名称或标识", text: $filter)
                        ForEach(catalog.sources.filter(matches)) { entry in
                            HStack {
                                VStack(alignment: .leading) {
                                    Text(verbatim: entry.name).lineLimit(2)
                                    Text(verbatim: "\(entry.id) · v\(entry.version)").font(.caption).foregroundStyle(.secondary)
                                }
                                Spacer()
                                if let current = installed[entry.id] {
                                    if let previous = current.customReceipt,
                                       previous.permits(index: index, id: entry.id, version: entry.version),
                                       CommunitySourcePolicy.isEnabled(entry.id),
                                       (try? Index.download(entry.downloadURL, from: index)) != nil {
                                        Button("预览更新") {
                                            download = Download(url: index, entry: entry, previous: previous)
                                        }.buttonStyle(.bordered)
                                    } else {
                                        Text("已安装 v\(current.version)").font(.caption)
                                    }
                                } else if (try? Index.download(entry.downloadURL, from: index)) == nil {
                                    Text("地址不受支持").font(.caption)
                                } else {
                                    Button("预览") { download = Download(url: index, entry: entry, previous: nil) }.buttonStyle(.bordered)
                                }
                            }
                        }
                    } header: { Text(verbatim: "\(catalog.name.prefix(80)) · \(catalog.sources.count)") }
                }
            }
            .navigationTitle("自定义图源索引")
            .toolbar { ToolbarItem(placement: .confirmationAction) { Button("完成") { dismiss() } } }
        }
#if os(macOS)
        .frame(minWidth: 540, minHeight: 480)
#endif
        .onAppear { refreshInstalled() }
        .onReceive(NotificationCenter.default.publisher(for: CommunitySourceLoader.sourcesChanged)) { _ in refreshInstalled() }
        .onReceive(NotificationCenter.default.publisher(for: Index.changed)) { _ in
            saved = Index.saved()
            if let index, !saved.contains(index) { self.index = nil; catalog = nil }
        }
        .task(id: request?.id) { [request] in
            guard let request else { return }
            defer { if self.request?.id == request.id { self.request = nil } }
            do {
                let result = try await Index.catalog(request.url)
                try Task.checkCancellation()
                if request.adding {
                    try Index.set(request.url, included: true)
                    input = ""
                }
                guard Index.saved().contains(request.url) else { return }
                saved = Index.saved()
                index = request.url
                catalog = result
            } catch is CancellationError { return }
            catch { failure = error.localizedDescription }
        }
        .sheet(item: $download) { choice in
            SourcePackagePreview(url: choice.url, remote: choice.entry, previous: choice.previous)
        }
    }

    private func refreshInstalled() {
        let sources = (try? CommunitySourceLoader.installedSources()) ?? []
        installed = Dictionary(sources.map { ($0.id, $0) }, uniquingKeysWith: { first, _ in first })
    }

    private func open(_ url: URL, adding: Bool) {
        failure = nil
        index = nil
        catalog = nil
        filter = ""
        request = Request(url: url, adding: adding)
    }

    private func matches(_ entry: CommunitySourceCatalog.Entry) -> Bool {
        filter.isEmpty || entry.name.localizedStandardContains(filter) || entry.id.localizedStandardContains(filter)
    }
}
