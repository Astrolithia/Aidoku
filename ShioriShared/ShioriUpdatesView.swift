import SwiftUI

struct ShioriUpdatesView: View {
    let session: OPDSWindowSession
    let client: OPDSClient
    let bookmark: ShioriUpdateBookmark
    @Environment(\.dismiss) private var dismiss
    @State private var refreshID = UUID()
    @State private var state: LoadState = .loading
    @State private var confirmsReload = false

    private enum LoadState {
        case loading
        case loaded(ShioriServerLibrary.Summary, ShioriServerLibrary.Updates)
        case expired(Int64)
        case failed(String)
    }

    var body: some View {
        NavigationStack {
            Group {
                switch state {
                case .loading:
                    ProgressView("正在检查书库更新…")
                case .loaded(let summary, let updates):
                    updateList(summary, updates)
                case .expired(let previous):
                    ContentUnavailableView {
                        Label("更新记录已过期", systemImage: "clock.badge.exclamationmark")
                    } description: {
                        Text("服务端无法继续上次的更新记录。重新载入后，将从现在开始检查更新。")
                    } actions: {
                        Button("重新载入书库") { confirmsReload = true }
                    }
                    .confirmationDialog("将跳过旧更新并返回书库首页，已下载内容不受影响。", isPresented: $confirmsReload, titleVisibility: .visible) {
                        Button("重新载入") {
                            dismiss()
                            session.reloadLibrary(after: previous, bookmark: bookmark)
                        }
                    }
                case .failed(let message):
                    ContentUnavailableView {
                        Label("检查更新失败", systemImage: "exclamationmark.triangle")
                    } description: {
                        Text(message)
                    } actions: {
                        Button("重试") { refreshID = UUID() }
                    }
                }
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)
            .navigationTitle("书库更新")
            .toolbar {
                ToolbarItem(placement: .cancellationAction) { Button("关闭") { dismiss() } }
                ToolbarItem(placement: .primaryAction) {
                    Button("检查更新", systemImage: "arrow.clockwise") { refreshID = UUID() }
                }
            }
        }
#if os(macOS)
        .frame(minWidth: 450, idealWidth: 520, minHeight: 420, idealHeight: 560)
#endif
        .task(id: refreshID) { await check() }
    }

    private func updateList(_ summary: ShioriServerLibrary.Summary, _ updates: ShioriServerLibrary.Updates) -> some View {
        VStack(spacing: 0) {
            List {
                Section {
                    if updates.items.isEmpty {
                        Label("没有待查看的更新", systemImage: "checkmark.circle")
                            .foregroundStyle(.secondary)
                    } else {
                        ForEach(updates.items) { item in
                            Button {
                                dismiss()
                                if item.kind == .deletedSeries {
                                    session.refresh()
                                } else {
                                    session.openUpdatedSeries(item)
                                }
                            } label: {
                                HStack {
                                    VStack(alignment: .leading, spacing: 4) {
                                        Text(item.title).lineLimit(2)
                                        Group {
                                            switch item.kind {
                                            case .series: Text("系列更新")
                                            case .book(let pages, let version): Text("\(pages) 页 · 文件版本 \(version)")
                                            case .deletedSeries: Text("已从云端书库移除系列")
                                            case .deletedBook: Text("已从云端书库移除单卷")
                                            }
                                        }
                                        .font(.caption).foregroundStyle(item.isDeletion ? Color.secondary : Color.secondary)
                                    }
                                    Spacer()
                                    if item.kind != .deletedSeries {
                                        Image(systemName: "chevron.right").foregroundStyle(.tertiary)
                                    }
                                }
                                .contentShape(Rectangle())
                            }
                            .buttonStyle(.plain)
                            .accessibilityHint(item.kind == .deletedSeries ? "刷新书库列表" : "打开所属系列")
                        }
                    }
                } header: {
                    Text("共 \(summary.series) 个系列 · \(summary.books) 卷")
                } footer: {
                    Text("系列、新卷和文件变更按发布顺序显示。标记仅保存在本机，不会更改阅读进度。")
                }
            }
            if !updates.items.isEmpty {
                Divider()
                Button(updates.hasMore ? "标记本页已查看，继续下一页" : "标记本页已查看") {
                    bookmark.acknowledge(updates)
                    refreshID = UUID()
                }
                .buttonStyle(.glassProminent)
                .padding()
            }
        }
    }

    private func check() async {
        state = .loading
        let cursor = bookmark.cursor
        do {
            let summary = try await client.librarySummary()
            try Task.checkCancellation()
            guard summary.changes >= cursor else { state = .expired(cursor); return }
            let updates = try await client.libraryUpdates(after: cursor)
            try Task.checkCancellation()
            // Changes can advance between requests, but a truncated response must not look up to date.
            guard updates.hasMore || updates.next >= summary.changes else { throw ShioriServerLibrary.InvalidPage() }
            state = .loaded(summary, updates)
        } catch {
            guard !Task.isCancelled else { return }
            if case OPDSClient.Failure.status(410) = error {
                state = .expired(cursor)
            } else {
                state = .failed(OPDSClient.failureMessage(for: error))
            }
        }
    }
}
