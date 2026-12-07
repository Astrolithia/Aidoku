import SwiftUI
import AidokuRunner

struct CommunityChaptersView: View {
    let loaded: LoadedCommunitySource
    let manga: AidokuRunner.Manga
    var backTitle = "返回搜索结果"
    let onBack: () -> Void

    private struct Continuation {
        let chapter: AidokuRunner.Chapter
        let title: String
    }

    @EnvironmentObject private var library: CommunityLibrary
    @State private var libraryError: String?
    @State private var chapters: [AidokuRunner.Chapter] = []
    @State private var status = "正在加载章节…"
    @State private var selectedChapter: AidokuRunner.Chapter?
    @State private var continuation: Continuation?

    var body: some View {
        if let selectedChapter {
            CommunityPageView(
                loaded: loaded,
                manga: manga,
                chapter: selectedChapter
            ) {
                self.selectedChapter = nil
                refreshContinuation()
            }
        } else {
            chapterList
        }
    }

    private var chapterList: some View {
        let isSaved = library.contains(libraryEntry.id)
        return VStack(alignment: .leading, spacing: 8) {
            HStack {
                Button(backTitle, action: onBack)
                Spacer()
                Button(isSaved ? "移出书库" : "加入书库") {
                    toggleFavorite()
                }
            }
            Text(manga.title).font(.headline)

            if isSaved && !chapters.isEmpty {
                continuationControl
            }

            if let libraryError {
                Text(libraryError).foregroundStyle(.red)
            }

            if !status.isEmpty {
                Text(status).foregroundStyle(.secondary)
            }

            List(chapters) { chapter in
                CommunityChapterRow(
                    title: chapterLabel(chapter),
                    isLocked: chapter.locked,
                    progress: progress(for: chapter),
                    onProgressChange: refreshContinuation
                ) {
                    selectedChapter = chapter
                }
            }
        }
        .task(id: manga.key) {
            await loadChapters()
        }
    }

    @ViewBuilder
    private var continuationControl: some View {
        if let continuation {
            HStack {
                Button(continuation.title, systemImage: "book") {
                    selectedChapter = continuation.chapter
                }
                .buttonStyle(.borderedProminent)
                Text(chapterLabel(continuation.chapter))
                    .foregroundStyle(.secondary)
                    .lineLimit(1)
            }
        } else {
            let hasUnlocked = chapters.contains { !$0.locked }
            Text(hasUnlocked ? "可阅读的章节都已读完。" : "没有可阅读的章节。")
                .foregroundStyle(.secondary)
        }
    }

    private func progress(for chapter: AidokuRunner.Chapter) -> CommunityChapterProgress {
        CommunityChapterProgress(
            sourceID: loaded.source.key,
            mangaKey: manga.key,
            chapterKey: chapter.key
        )
    }

    private func refreshContinuation() {
        var firstUnread: AidokuRunner.Chapter?
        var mostRecentUnfinished: (chapter: AidokuRunner.Chapter, date: Date)?
        var hasCompleted = false

        // Aidoku's source order is newest first; walk it backwards for reading order.
        for chapter in chapters.reversed() where !chapter.locked {
            let progress = progress(for: chapter)
            if progress.isCompleted {
                hasCompleted = true
                continue
            }

            if firstUnread == nil { firstUnread = chapter }
            if let date = progress.lastReadAt,
               mostRecentUnfinished.map({ date > $0.date }) ?? true {
                mostRecentUnfinished = (chapter, date)
            }
        }

        if let mostRecentUnfinished {
            continuation = Continuation(chapter: mostRecentUnfinished.chapter, title: "继续阅读")
        } else if let firstUnread {
            let title = hasCompleted ? "继续阅读" : "开始阅读"
            continuation = Continuation(chapter: firstUnread, title: title)
        } else {
            continuation = nil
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
            guard !Task.isCancelled else { return }
            chapters = updated.chapters ?? []
            refreshContinuation()
            status = chapters.isEmpty ? "图源没有返回可显示的章节。" : ""
        } catch {
            guard !Task.isCancelled else { return }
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

private struct CommunityChapterRow: View {
    let title: String
    let isLocked: Bool
    let progress: CommunityChapterProgress
    let onProgressChange: () -> Void
    let onOpen: () -> Void

    @AppStorage private var savedPageIndex: Int?
    @AppStorage private var isCompleted: Bool

    init(
        title: String,
        isLocked: Bool,
        progress: CommunityChapterProgress,
        onProgressChange: @escaping () -> Void,
        onOpen: @escaping () -> Void
    ) {
        self.title = title
        self.isLocked = isLocked
        self.progress = progress
        self.onProgressChange = onProgressChange
        self.onOpen = onOpen
        _savedPageIndex = AppStorage(progress.pageKey)
        _isCompleted = AppStorage(wrappedValue: false, progress.completedKey)
    }

    var body: some View {
        HStack {
            Button(title, action: onOpen)
                .disabled(isLocked)
            Spacer()
            if isLocked {
                Label("锁定", systemImage: "lock")
                    .foregroundStyle(.secondary)
            }
            readingStatus
        }
        .contentShape(Rectangle())
        .contextMenu {
            Button("标为已读", systemImage: "checkmark.circle") {
                progress.markRead()
                onProgressChange()
            }
            .disabled(isLocked || isCompleted)

            Button("标为未读（清除续读页码）", systemImage: "circle") {
                progress.markUnread()
                onProgressChange()
            }
            .disabled(!isCompleted && savedPageIndex == nil)
        }
    }

    private var readingStatus: some View {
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
