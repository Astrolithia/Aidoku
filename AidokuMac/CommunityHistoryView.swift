import AidokuRunner
import SwiftUI

struct CommunityHistoryView: View {
    private struct Selection {
        let origin: CommunityPageView.Origin
        let manga: AidokuRunner.Manga
        let chapters: [AidokuRunner.Chapter]
        var chapter: AidokuRunner.Chapter
    }

    @EnvironmentObject private var history: CommunityReadingHistory
    @EnvironmentObject private var downloads: CommunityDownloads
    @State private var selection: Selection?
    @State private var openingID: CommunityHistoryEntry.ID?
    @State private var openError: String?

    var body: some View {
        CommunityReaderPresentation(isPresented: selection != nil) {
            historyList
        } reader: {
            if let selection {
                CommunityPageView(
                    origin: selection.origin,
                    manga: selection.manga,
                    chapter: selection.chapter,
                    chapters: selection.chapters,
                    backTitle: "返回历史",
                    onSelectChapter: { self.selection?.chapter = $0 }
                ) {
                    self.selection = nil
                }
                .id(selection.chapter.key)
            }
        }
        .padding()
        .navigationTitle(selection?.manga.title ?? "历史")
    }

    private var historyList: some View {
        VStack(alignment: .leading, spacing: 8) {
            if let error = openError ?? history.storageError {
                Text(error).foregroundStyle(.red)
            }

            if history.entries.isEmpty {
                if history.storageError == nil {
                    ContentUnavailableView(
                        "没有阅读历史",
                        systemImage: "clock",
                        description: Text("开始阅读一话在线漫画，它就会出现在这里。")
                    )
                }
            } else {
                List(history.entries) { entry in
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
                VStack(alignment: .leading, spacing: 3) {
                    Text(entry.manga.title)
                    Text("\(entry.chapterTitle) · \(entry.manga.sourceName)")
                        .font(.caption)
                        .foregroundStyle(.secondary)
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
                history.remove(entry.id)
            } label: {
                Label("删除这条历史", systemImage: "trash")
            }
            .disabled(openingID == entry.id)
        }
    }

    private func open(_ entry: CommunityHistoryEntry) async {
        guard openingID == nil else { return }
        openError = nil
        if let download = downloads.entries.first(where: { $0.id == entry.id }) {
            selection = Selection(
                origin: .downloaded(download),
                manga: entry.manga.manga,
                chapters: [download.chapter],
                chapter: download.chapter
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

            selection = Selection(origin: .online(loaded), manga: manga, chapters: chapters, chapter: chapter)
        } catch {
            openError = "打开历史章节失败：\(error.localizedDescription)"
        }
    }
}
