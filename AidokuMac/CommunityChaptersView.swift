import SwiftUI
import AidokuRunner

struct CommunityChaptersView: View {
    let loaded: LoadedCommunitySource
    let manga: AidokuRunner.Manga
    let onBack: () -> Void

    @State private var chapters: [AidokuRunner.Chapter] = []
    @State private var status = "正在加载章节…"
    @State private var selectedChapter: AidokuRunner.Chapter?

    var body: some View {
        if let selectedChapter {
            CommunityPageView(
                loaded: loaded,
                manga: manga,
                chapter: selectedChapter
            ) {
                self.selectedChapter = nil
            }
        } else {
            chapterList
        }
    }

    private var chapterList: some View {
        VStack(alignment: .leading, spacing: 8) {
            Button("返回搜索结果", action: onBack)
            Text(manga.title).font(.headline)

            if !status.isEmpty {
                Text(status).foregroundStyle(.secondary)
            }

            List(chapters) { chapter in
                HStack {
                    Button(chapterLabel(chapter)) {
                        selectedChapter = chapter
                    }
                    .disabled(chapter.locked)
                    Spacer()
                    if chapter.locked {
                        Label("锁定", systemImage: "lock")
                            .foregroundStyle(.secondary)
                    }
                }
            }
        }
        .task(id: manga.key) {
            await loadChapters()
        }
    }

    private func loadChapters() async {
        do {
            let updated = try await loaded.source.getMangaUpdate(
                manga: manga,
                needsDetails: false,
                needsChapters: true
            )
            chapters = updated.chapters ?? []
            status = chapters.isEmpty ? "图源没有返回可显示的章节。" : ""
        } catch {
            status = "加载章节失败：\(error.localizedDescription)"
        }
    }

    private func chapterLabel(_ chapter: AidokuRunner.Chapter) -> String {
        let title = chapter.title ?? ""
        if let number = chapter.chapterNumber {
            let prefix = "第 \(number.formatted()) 话"
            return title.isEmpty ? prefix : "\(prefix) · \(title)"
        }
        return title.isEmpty ? "未命名章节" : title
    }
}
