import AidokuMacRunner
import SwiftUI

struct CommunityHistoryView: View {
    @EnvironmentObject private var history: CommunityReadingHistory
    @EnvironmentObject private var downloads: CommunityDownloads
    @Environment(CommunityReaderPresentation.self) private var reader
    @State private var openingID: CommunityHistoryEntry.ID?
    @State private var openError: String?

    var body: some View {
        historyList
            .padding()
            .navigationTitle("历史")
            .toolbar { ToolbarItem { CommunityStatisticsButton() } }
    }

    private var historyList: some View {
        let latestWorks = history.latestWorks
        return VStack(alignment: .leading, spacing: 8) {
            if let error = openError ?? history.storageError {
                Text(error).foregroundStyle(.red)
            }

            if latestWorks.isEmpty {
                if history.storageError == nil {
                    ContentUnavailableView(
                        "没有阅读历史",
                        systemImage: "clock",
                        description: Text("开始阅读一话在线漫画，它就会出现在这里。")
                    )
                }
            } else {
                List(latestWorks, id: \.manga.id) { entry in
                    historyRow(entry)
                }
                .listStyle(.inset)
            }
        }
    }

    private func historyRow(_ entry: CommunityHistoryEntry) -> some View {
        HStack {
            Button {
                Task { await open(entry) }
            } label: {
                HStack(spacing: 10) {
                    CommunityLibraryCover(entry: entry.manga, isHistory: true, cornerRadius: 5, placeholderFont: .callout)
                        .frame(width: 40, height: 60)
                        .accessibilityHidden(true)
                    VStack(alignment: .leading, spacing: 3) {
                        Text(entry.manga.title).lineLimit(2)
                        Text("\(entry.chapterTitle) · \(entry.manga.sourceName)")
                            .font(.caption)
                            .foregroundStyle(.secondary)
                            .lineLimit(1)
                    }
                }
                .frame(maxWidth: .infinity, alignment: .leading)
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .disabled(openingID != nil)

            if openingID == entry.id {
                ProgressView().controlSize(.small)
            } else {
                Text(entry.lastReadAt.formatted(date: .abbreviated, time: .shortened))
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }
        }
        .contentShape(Rectangle())
        .contextMenu {
            Button(role: .destructive) {
                openError = nil
                history.removeWork(entry.manga.id)
            } label: {
                Label("从历史移除此作品", systemImage: "trash")
            }
            .disabled(openingID == entry.id)
        }
    }

    private func open(_ entry: CommunityHistoryEntry) async {
        guard openingID == nil else { return }
        openError = nil
        guard CommunityDownloadContinuation.canResume(entry, in: history) else {
            openError = "续读位置已清除或存在多条记录，请在作品详情中手动选话。"
            return
        }
        if let download = downloads.completed(for: entry.manga.id, chapterKey: entry.chapterKey) {
            do { _ = try downloads.readableCopy(folderID: download.folderID) }
            catch { openError = error.localizedDescription; return }
            reader.open(
                .downloaded(download), manga: entry.manga.manga, chapter: download.chapter,
                chapters: [download.chapter]
            )
            return
        }
        openingID = entry.id
        defer { openingID = nil }

        let sourceID = entry.manga.sourceID
        guard CommunitySourceLoader.isInstalled(sourceID) else {
            openError = "图源「\(entry.manga.sourceName)」未安装，请先到「浏览」安装。"
            return
        }

        do {
            let loaded = try await CommunitySourceLoader.openInstalled(sourceID)
            let manga = entry.manga.manga
            let update = try await loaded.source.getMangaUpdate(
                manga: manga,
                needsDetails: false,
                needsChapters: true
            )
            guard let chapters = update.chapters,
                  let chapter = chapters.first(where: { $0.key == entry.chapterKey }) else {
                openError = "图源不再提供这话。"
                return
            }
            guard !chapter.locked else {
                openError = "这话目前已锁定，暂时无法继续阅读。"
                return
            }

            guard !Task.isCancelled, CommunityDownloadContinuation.canResume(entry, in: history) else { return }
            reader.open(.online(loaded), manga: manga, chapter: chapter, chapters: chapters)
        } catch {
            openError = "打开历史章节失败：\(error.localizedDescription)"
        }
    }
}
