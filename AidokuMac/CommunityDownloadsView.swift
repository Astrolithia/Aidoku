import SwiftUI

struct CommunityDownloadsView: View {
    @EnvironmentObject private var downloads: CommunityDownloads
    @State private var selection: CommunityChapterDownload?
    @State private var deletionCandidate: CommunityChapterDownload?
    @State private var deletionError: String?

    var body: some View {
        CommunityReaderPresentation(isPresented: selection != nil) {
            downloadsList
        } reader: {
            if let selection {
                CommunityPageView(
                    origin: .downloaded(selection),
                    manga: selection.manga.manga,
                    chapter: selection.chapter,
                    chapters: [selection.chapter],
                    backTitle: "返回下载",
                    onSelectChapter: { _ in }
                ) {
                    self.selection = nil
                }
                .id(selection.folderID)
            }
        }
        .padding()
        .navigationTitle(selection?.manga.title ?? "下载")
        .alert(
            "删除下载？",
            isPresented: Binding(
                get: { deletionCandidate != nil },
                set: { if !$0 { deletionCandidate = nil } }
            ),
            presenting: deletionCandidate
        ) { entry in
            Button("删除下载", role: .destructive) { delete(entry) }
            Button("取消", role: .cancel) { }
        } message: { entry in
            Text("将删除「\(entry.manga.title) · \(entry.chapter.communityDisplayTitle)」的离线文件。收藏、历史和阅读进度会保留。")
        }
    }

    private var downloadsList: some View {
        VStack(alignment: .leading, spacing: 8) {
            if let error = deletionError ?? downloads.storageError {
                Text(error).foregroundStyle(.red)
            }
            if let error = downloads.queueError {
                Text(error).foregroundStyle(.red)
            }
            if downloads.showsResume {
                HStack {
                    if !downloads.pending.isEmpty {
                        Text("下载队列已暂停。").foregroundStyle(.secondary)
                    }
                    Spacer()
                    Button(downloads.pending.isEmpty ? "重试保存队列" : "继续下载", action: downloads.resume)
                        .buttonStyle(.borderedProminent)
                        .disabled(!downloads.canSchedule)
                }
            }

            if downloads.active == nil && downloads.pending.isEmpty
                && downloads.failures.isEmpty && downloads.entries.isEmpty {
                ContentUnavailableView(
                    "还没有下载",
                    systemImage: "arrow.down.circle",
                    description: Text("在漫画详情的章节列表中下载一话，即可在这里离线阅读。")
                )
            } else {
                List {
                    if let active = downloads.active {
                        Section("正在下载") {
                            activeRow(active)
                        }
                    }
                    if !downloads.pending.isEmpty {
                        Section("等待下载") {
                            ForEach(downloads.pending) { item in
                                HStack {
                                    Text(itemTitle(item))
                                    Spacer()
                                    Button("移出队列") { downloads.cancel(item.id) }
                                        .buttonStyle(.bordered)
                                        .disabled(!downloads.canSchedule)
                                }
                            }
                        }
                    }
                    if !downloads.failures.isEmpty {
                        Section("下载失败") {
                            ForEach(downloads.failures) { failure in
                                HStack {
                                    VStack(alignment: .leading, spacing: 4) {
                                        Text(itemTitle(failure.item))
                                        Text(failure.reason)
                                            .font(.caption)
                                            .foregroundStyle(.secondary)
                                    }
                                    Spacer()
                                    Button("重试", systemImage: "arrow.clockwise") {
                                        downloads.retry(failure.id)
                                    }
                                    .buttonStyle(.bordered)
                                    .disabled(!downloads.canSchedule)
                                }
                            }
                        }
                    }
                    if !downloads.entries.isEmpty {
                        Section("已下载") {
                            ForEach(downloads.entries) { entry in
                                downloadedRow(entry)
                            }
                        }
                    }
                }
                .listStyle(.inset)
            }
        }
    }

    private func downloadedRow(_ entry: CommunityChapterDownload) -> some View {
        Button {
            selection = entry
        } label: {
            VStack(alignment: .leading, spacing: 4) {
                Text(entry.manga.title)
                Text("\(entry.chapter.communityDisplayTitle) · \(entry.pageKinds.count) 页")
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .contextMenu {
            Button(role: .destructive) {
                deletionCandidate = entry
            } label: {
                Label("删除下载…", systemImage: "trash")
            }
        }
    }

    private func delete(_ entry: CommunityChapterDownload) {
        deletionError = nil
        do {
            try downloads.deleteDownload(folderID: entry.folderID)
        } catch {
            deletionError = "删除下载失败：\(error.localizedDescription)"
        }
    }

    private func activeRow(_ active: CommunityDownloads.ActiveDownload) -> some View {
        HStack(alignment: .center, spacing: 12) {
            VStack(alignment: .leading, spacing: 6) {
                Text(itemTitle(active.item))
                if active.isCancelling {
                    ProgressView("正在取消…").controlSize(.small)
                } else if let total = active.totalPages {
                    ProgressView(value: Double(active.savedPages), total: Double(total)) {
                        Text("\(active.savedPages) / \(total) 页")
                    }
                } else {
                    ProgressView("正在获取章节…").controlSize(.small)
                }
            }
            .frame(maxWidth: .infinity, alignment: .leading)

            Button("取消下载") { downloads.cancel(active.item.id) }
                .buttonStyle(.bordered)
                .disabled(active.isCancelling)
        }
    }

    private func itemTitle(_ item: CommunityDownloads.QueueItem) -> String {
        "\(item.mangaTitle) · \(item.chapterTitle)"
    }
}
