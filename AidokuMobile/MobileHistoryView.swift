import AidokuMacRunner
import SwiftUI

struct MobileHistoryView: View {
    @EnvironmentObject private var history: CommunityReadingHistory

    @EnvironmentObject private var downloads: CommunityDownloads
    @State private var requested: CommunityHistoryEntry?
    @State private var launch: Launch?
    @State private var openError: String?

    private struct Launch: Identifiable {
        let id = UUID()
        let entry: CommunityHistoryEntry
        let origin: MobileReaderOrigin
        let chapter: AidokuMacRunner.Chapter
        let chapters: [AidokuMacRunner.Chapter]
    }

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
                        HStack(spacing: 12) {
                            NavigationLink {
                                MobileMangaDetailView(
                                    sourceID: entry.manga.sourceID,
                                    sourceName: entry.manga.sourceName,
                                    manga: entry.manga.manga
                                )
                            } label: {
                                HStack(spacing: 12) {
                                    CommunityLibraryCover(entry: entry.manga, isHistory: true, cornerRadius: 6, placeholderFont: .callout)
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
                            Button {
                                requested = entry
                            } label: {
                                if requested?.id == entry.id { ProgressView() }
                                else { Image(systemName: "play.circle.fill").font(.title2).frame(width: 44, height: 44) }
                            }
                            .buttonStyle(.borderless)
                            .accessibilityLabel("继续阅读\(entry.manga.title)，\(entry.chapterTitle)")
                            .disabled(requested != nil)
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
        .task(id: requested?.id) {
            guard let entry = requested else { return }
            await resume(entry)
            if requested?.id == entry.id { requested = nil }
        }
        .onDisappear { requested = nil }
        .alert("无法续读", isPresented: Binding(get: { openError != nil }, set: { if !$0 { openError = nil } })) {
            Button("好", role: .cancel) {}
        } message: { Text(openError ?? "") }
        .fullScreenCover(item: $launch) { item in
            MobileImmersiveReader(
                origin: item.origin, manga: item.entry.manga.manga, initialChapter: item.chapter, chapters: item.chapters,
                originForChapter: { chapter in
                    if let copy = downloads.completed(for: item.entry.manga.id, chapterKey: chapter.key) { return .downloaded(copy) }
                    if case .online = item.origin { return item.origin }
                    return nil
                }
            )
        }
    }

    private func resume(_ entry: CommunityHistoryEntry) async {
        guard CommunityDownloadContinuation.canResume(entry, in: history) else {
            openError = "续读位置已清除或存在多条记录，请点作品标题手动选话。"
            return
        }
        do {
            if let copy = downloads.completed(for: entry.manga.id, chapterKey: entry.chapterKey) {
                let verified = try downloads.readableCopy(folderID: copy.folderID)
                // Never infer the next chapter from a potentially sparse set of downloads.
                launch = Launch(entry: entry, origin: .downloaded(verified), chapter: verified.chapter, chapters: [verified.chapter])
                return
            }
            guard CommunitySourceLoader.isInstalled(entry.manga.sourceID) else {
                openError = "该话没有离线副本，请先在浏览中安装「\(entry.manga.sourceName)」。"
                return
            }
            let loaded = try await CommunitySourceLoader.openInstalled(entry.manga.sourceID)
            try Task.checkCancellation()
            let update = try await loaded.source.getMangaUpdate(manga: entry.manga.manga, needsDetails: false, needsChapters: true)
            try Task.checkCancellation()
            guard let chapters = update.chapters,
                  let chapter = chapters.first(where: { $0.key == entry.chapterKey }), !chapter.locked,
                  CommunityDownloadContinuation.canResume(entry, in: history) else {
                openError = "原章节不可用或续读位置已变化，请点作品标题手动选话。"
                return
            }
            launch = Launch(entry: entry, origin: .online(loaded), chapter: chapter, chapters: chapters)
        } catch {
            guard !Task.isCancelled else { return }
            openError = downloads.completed(for: entry.manga.id, chapterKey: entry.chapterKey) == nil
                ? "该话没有离线副本，在线打开失败：\(error.localizedDescription)" : error.localizedDescription
        }
    }
}
