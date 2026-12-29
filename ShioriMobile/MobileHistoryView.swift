import AidokuMacRunner
import SwiftUI

struct MobileHistoryView: View {
    var embedded: Bool = false
    var filterText: String = ""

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

    private var visibleEntries: [CommunityHistoryEntry] {
        let term = filterText.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !term.isEmpty else { return history.latestWorks }
        return history.latestWorks.filter {
            $0.manga.title.localizedCaseInsensitiveContains(term)
                || $0.chapterTitle.localizedCaseInsensitiveContains(term)
                || $0.manga.sourceName.localizedCaseInsensitiveContains(term)
        }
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
            } else if visibleEntries.isEmpty {
                ContentUnavailableView.search(text: filterText)
            } else {
                ScrollView {
                    LazyVStack(spacing: 12) {
                        if let error = history.storageError {
                            Text(error)
                                .font(.footnote)
                                .foregroundStyle(.red)
                                .frame(maxWidth: .infinity, alignment: .leading)
                                .padding(12)
                                .shioriCardTray(cornerRadius: 14)
                        }

                        ForEach(visibleEntries) { entry in
                            historyCard(entry)
                        }
                    }
                    .padding(.horizontal, 16)
                    .padding(.top, 4)
                    .padding(.bottom, 24)
                }
            }
        }
        .safeAreaInset(edge: .top, spacing: 0) {
            HStack {
                Spacer()
                CommunityStatisticsButton().buttonStyle(.bordered).buttonBorderShape(.capsule)
            }
            .padding(.horizontal, 16).padding(.vertical, 6)
            .background(ShioriTheme.canvas)
        }
        .background(ShioriTheme.canvas)
        .navigationTitle(embedded ? "" : "阅读历史")
        .navigationBarTitleDisplayMode(.inline)
        .toolbar(embedded ? .hidden : .visible, for: .navigationBar)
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
                origin: item.origin,
                manga: item.entry.manga.manga,
                initialChapter: item.chapter,
                chapters: item.chapters,
                originForChapter: { chapter in
                    if let copy = downloads.completed(for: item.entry.manga.id, chapterKey: chapter.key) {
                        return .downloaded(copy)
                    }
                    if case .online = item.origin { return item.origin }
                    return nil
                }
            )
        }
    }

    private func historyCard(_ entry: CommunityHistoryEntry) -> some View {
        HStack(spacing: 12) {
            NavigationLink {
                MobileMangaDetailView(
                    sourceID: entry.manga.sourceID,
                    sourceName: entry.manga.sourceName,
                    manga: entry.manga.manga
                )
            } label: {
                HStack(spacing: 12) {
                    CommunityLibraryCover(
                        entry: entry.manga,
                        isHistory: true,
                        cornerRadius: 10,
                        placeholderFont: .callout
                    )
                    .frame(width: 54, height: 81)

                    VStack(alignment: .leading, spacing: 6) {
                        Text(entry.manga.title)
                            .font(.subheadline.weight(.semibold))
                            .foregroundStyle(.primary)
                            .lineLimit(2)

                        Text(entry.chapterTitle)
                            .font(.caption)
                            .foregroundStyle(.secondary)
                            .lineLimit(1)

                        HStack(spacing: 6) {
                            ShioriTagPill(
                                text: entry.manga.sourceName,
                                tone: .forSource(id: entry.manga.sourceID, name: entry.manga.sourceName)
                            )
                            Text(entry.lastReadAt, style: .relative)
                                .font(.caption2)
                                .foregroundStyle(.tertiary)
                                .lineLimit(1)
                        }
                    }
                    .frame(maxWidth: .infinity, alignment: .leading)
                }
            }
            .buttonStyle(.plain)

            ShioriQuickPlayButton(
                size: 36,
                isLoading: requested?.id == entry.id,
                accessibilityLabel: "继续阅读\(entry.manga.title)，\(entry.chapterTitle)"
            ) {
                guard requested == nil else { return }
                requested = entry
            }
            .disabled(requested != nil)
        }
        .padding(12)
        .shioriCardTray(cornerRadius: 18)
        .contextMenu {
            Button("继续阅读", systemImage: "play.fill") {
                guard requested == nil else { return }
                requested = entry
            }
            Button("移除历史记录", systemImage: "trash", role: .destructive) {
                history.removeWork(entry.manga.id)
            }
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
            guard !MobileCancellation.isCancelled(error) else { return }
            openError = downloads.completed(for: entry.manga.id, chapterKey: entry.chapterKey) == nil
                ? "该话没有离线副本，在线打开失败：\(error.localizedDescription)" : error.localizedDescription
        }
    }
}
