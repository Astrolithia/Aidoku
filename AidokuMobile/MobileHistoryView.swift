import SwiftUI

struct MobileHistoryView: View {
    @EnvironmentObject private var history: CommunityReadingHistory

    var body: some View {
        Group {
            if let error = history.storageError, history.latestWorks.isEmpty {
                ContentUnavailableView(
                    "无法读取历史记录",
                    systemImage: "exclamationmark.triangle",
                    description: Text(error)
                )
            } else if history.latestWorks.isEmpty {
                ContentUnavailableView(
                    "暂无阅读历史",
                    systemImage: "clock",
                    description: Text("阅读漫画或小说后，最近的进度会显示在这里。")
                )
            } else {
                List {
                    if let error = history.storageError {
                        Section {
                            Text(error)
                                .font(.footnote)
                                .foregroundStyle(.red)
                        }
                    }
                    ForEach(history.latestWorks) { entry in
                        NavigationLink {
                            MobileMangaDetailView(
                                sourceID: entry.manga.sourceID,
                                sourceName: entry.manga.sourceName,
                                manga: entry.manga.manga
                            )
                        } label: {
                            HStack(spacing: 12) {
                                CommunityMangaCover(
                                    cover: entry.manga.cover,
                                    cornerRadius: 6,
                                    placeholderFont: .callout,
                                    workID: entry.manga.id
                                )
                                .frame(width: 48, height: 72)

                                VStack(alignment: .leading, spacing: 4) {
                                    Text(entry.manga.title)
                                        .font(.headline)
                                        .lineLimit(2)
                                    Text(entry.chapterTitle)
                                        .font(.subheadline)
                                        .foregroundStyle(.secondary)
                                        .lineLimit(1)
                                    HStack(spacing: 6) {
                                        Text(entry.manga.sourceName)
                                        Text("·")
                                        Text(entry.lastReadAt, style: .relative)
                                    }
                                    .font(.caption)
                                    .foregroundStyle(.tertiary)
                                }
                            }
                            .padding(.vertical, 2)
                        }
                        .swipeActions(edge: .trailing, allowsFullSwipe: true) {
                            Button("删除", role: .destructive) {
                                history.removeWork(entry.manga.id)
                            }
                        }
                    }
                }
                .listStyle(.plain)
            }
        }
        .navigationTitle("阅读历史")
        .navigationBarTitleDisplayMode(.inline)
    }
}
