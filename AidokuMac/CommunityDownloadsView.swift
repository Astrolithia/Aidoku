import SwiftUI

struct CommunityDownloadsView: View {
    @EnvironmentObject private var downloads: CommunityDownloads
    @State private var selection: CommunityChapterDownload?

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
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
            } else {
                downloadsList
            }
        }
        .padding()
        .navigationTitle(selection?.manga.title ?? "下载")
    }

    private var downloadsList: some View {
        VStack(alignment: .leading, spacing: 8) {
            if let error = downloads.storageError {
                Text(error).foregroundStyle(.red)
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
                            VStack(alignment: .leading, spacing: 6) {
                                Text("\(active.item.mangaTitle) · \(active.item.chapterTitle)")
                                if let total = active.totalPages {
                                    ProgressView(value: Double(active.savedPages), total: Double(total)) {
                                        Text("\(active.savedPages) / \(total) 页")
                                    }
                                } else {
                                    ProgressView("正在获取章节…")
                                        .controlSize(.small)
                                }
                            }
                        }
                    }
                    if !downloads.pending.isEmpty {
                        Section("等待下载") {
                            ForEach(downloads.pending) { item in
                                Text("\(item.mangaTitle) · \(item.chapterTitle)")
                            }
                        }
                    }
                    if !downloads.failures.isEmpty {
                        Section("下载失败") {
                            ForEach(downloads.failures) { failure in
                                VStack(alignment: .leading, spacing: 4) {
                                    Text("\(failure.item.mangaTitle) · \(failure.item.chapterTitle)")
                                    Text(failure.reason)
                                        .font(.caption)
                                        .foregroundStyle(.secondary)
                                }
                            }
                        }
                    }
                    if !downloads.entries.isEmpty {
                        Section("已下载") {
                            ForEach(downloads.entries) { entry in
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
                            }
                        }
                    }
                }
                .listStyle(.inset)
            }
        }
    }
}
