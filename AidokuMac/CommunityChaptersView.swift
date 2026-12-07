import SwiftUI
import AidokuRunner

struct CommunityChaptersView: View {
    let loaded: LoadedCommunitySource
    let manga: AidokuRunner.Manga
    var backTitle = "返回搜索结果"
    let onBack: () -> Void

    @EnvironmentObject private var library: CommunityLibrary
    @State private var libraryError: String?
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
            HStack {
                Button(backTitle, action: onBack)
                Spacer()
                let isSaved = library.contains(libraryEntry.id)
                Button(isSaved ? "移出书库" : "加入书库") {
                    toggleFavorite()
                }
            }
            Text(manga.title).font(.headline)

            if let libraryError {
                Text(libraryError).foregroundStyle(.red)
            }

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
                    ChapterReadingStatus(
                        progress: CommunityChapterProgress(
                            sourceID: loaded.source.key,
                            mangaKey: manga.key,
                            chapterKey: chapter.key
                        )
                    )
                }
            }
        }
        .task(id: manga.key) {
            await loadChapters()
        }
    }

    private var libraryEntry: CommunityLibraryEntry {
        CommunityLibraryEntry(source: loaded.source, manga: manga)
    }

    private func toggleFavorite() {
        let entry = libraryEntry
        libraryError = nil
        do {
            if library.contains(entry.id) {
                try library.remove(entry.id)
            } else {
                try library.add(entry)
            }
        } catch {
            libraryError = "更新书库失败：\(error.localizedDescription)"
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

private struct ChapterReadingStatus: View {
    @AppStorage private var savedPageIndex: Int?
    @AppStorage private var isCompleted: Bool

    init(progress: CommunityChapterProgress) {
        _savedPageIndex = AppStorage(progress.pageKey)
        _isCompleted = AppStorage(wrappedValue: false, progress.completedKey)
    }

    var body: some View {
        Group {
            if isCompleted {
                Label("已读", systemImage: "checkmark.circle.fill")
            } else if savedPageIndex != nil {
                Label("阅读中", systemImage: "book")
            } else {
                Label("未读", systemImage: "circle")
            }
        }
        .font(.caption)
        .foregroundStyle(.secondary)
    }
}
