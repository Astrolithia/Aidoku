import AidokuMacRunner
import SwiftUI

struct MobileMangaDetailView: View {
    let sourceID: String
    let sourceName: String
    let initialManga: AidokuMacRunner.Manga
    var preloadedSource: LoadedCommunitySource?

    @EnvironmentObject private var library: CommunityLibrary
    @EnvironmentObject private var history: CommunityReadingHistory
    @EnvironmentObject private var libraryUpdates: CommunityLibraryUpdates
    @Environment(CommunityGlobalSearchNavigation.self) private var globalSearch

    @State private var loadedSource: LoadedCommunitySource?
    @State private var manga: AidokuMacRunner.Manga
    @State private var chapters: [AidokuMacRunner.Chapter] = []
    @State private var isLoading = true
    @State private var errorMessage: String?
    @State private var isMissingOriginal = false
    @State private var showsFullDescription = false
    @State private var sortAscending = false
    @State private var onlyUnread = false
    @State private var showsCategorySheet = false
    @State private var progressRevision = 0
    @State private var selectedChapterPreview: AidokuMacRunner.Chapter?

    private var workID: CommunityLibraryEntry.ID {
        .init(sourceID: sourceID, mangaKey: manga.key)
    }

    private var isSaved: Bool {
        library.contains(workID)
    }

    private var displayTitle: String {
        CommunityMangaTitle.cleaned(manga.title, sourceID: sourceID)
    }

    init(
        sourceID: String,
        sourceName: String,
        manga: AidokuMacRunner.Manga,
        preloadedSource: LoadedCommunitySource? = nil
    ) {
        self.sourceID = sourceID
        self.sourceName = sourceName
        self.initialManga = manga
        self.preloadedSource = preloadedSource
        _manga = State(initialValue: manga)
        _loadedSource = State(initialValue: preloadedSource)
    }

    var body: some View {
        let _ = progressRevision
        let displayedChapters = visibleChapters()

        List {
            Section {
                headerView
                    .listRowInsets(EdgeInsets(top: 12, leading: 16, bottom: 12, trailing: 16))
            }

            if isMissingOriginal {
                Section {
                    Label("图源已找不到原作品，可能是原站下架或更换了链接。", systemImage: "exclamationmark.triangle.fill")
                        .font(.footnote)
                        .foregroundStyle(.orange)
                }
            }

            if let errorMessage {
                Section {
                    VStack(alignment: .leading, spacing: 8) {
                        Text(errorMessage)
                            .font(.footnote)
                            .foregroundStyle(.red)
                        Button("重新加载") {
                            Task { await loadDetails() }
                        }
                        .font(.footnote.weight(.semibold))
                    }
                }
            }

            Section {
                if isLoading && chapters.isEmpty {
                    HStack(spacing: 10) {
                        ProgressView()
                        Text("正在加载章节目录…")
                            .foregroundStyle(.secondary)
                    }
                } else if displayedChapters.isEmpty {
                    Text(onlyUnread ? "没有未读章节。" : "暂无可用章节。")
                        .foregroundStyle(.secondary)
                } else {
                    ForEach(displayedChapters, id: \.key) { chapter in
                        chapterRow(chapter)
                    }
                }
            } header: {
                HStack {
                    Text("章节（\(chapters.count)）")
                    Spacer()
                    Button(onlyUnread ? "显示全部" : "仅未读") {
                        onlyUnread.toggle()
                    }
                    .font(.caption)
                    Button(sortAscending ? "正序" : "倒序") {
                        sortAscending.toggle()
                    }
                    .font(.caption)
                }
            }
        }
        .listStyle(.insetGrouped)
        .navigationTitle(displayTitle)
        .navigationBarTitleDisplayMode(.inline)
        .refreshable { await loadDetails() }
        .task {
            if isSaved {
                libraryUpdates.clearBadge(for: workID)
            }
            await loadDetails()
        }
        .sheet(isPresented: $showsCategorySheet) {
            if let entry = library.entries.first(where: { $0.id == workID }) {
                MobileCategoryAssignmentSheet(entry: entry)
            }
        }
        .sheet(item: Binding(
            get: { selectedChapterPreview.map(MobileChapterPreviewItem.init) },
            set: { if $0 == nil { selectedChapterPreview = nil } }
        )) { item in
            NavigationStack {
                VStack(spacing: 16) {
                    Image(systemName: "book.pages")
                        .font(.system(size: 44))
                        .foregroundStyle(.tint)
                    Text(item.chapter.communityDisplayTitle)
                        .font(.headline)
                        .multilineTextAlignment(.center)
                    Text("原生移动端阅读器（漫画分页 / 条漫 / 小说）将在下一步 M3 接入此入口。")
                        .font(.footnote)
                        .foregroundStyle(.secondary)
                        .multilineTextAlignment(.center)
                        .padding(.horizontal)
                    Button("标记为已读并记录历史") {
                        markChapterRead(item.chapter)
                        selectedChapterPreview = nil
                    }
                    .buttonStyle(.borderedProminent)
                }
                .padding()
                .navigationTitle(displayTitle)
                .navigationBarTitleDisplayMode(.inline)
                .toolbar {
                    ToolbarItem(placement: .cancellationAction) {
                        Button("关闭") { selectedChapterPreview = nil }
                    }
                }
            }
            .presentationDetents([.medium])
        }
    }

    private var headerView: some View {
        VStack(alignment: .leading, spacing: 12) {
            HStack(alignment: .top, spacing: 14) {
                CommunityMangaCover(
                    cover: manga.cover,
                    cornerRadius: 10,
                    placeholderFont: .title2,
                    workID: workID,
                    fallbackCover: CommunityWenkuCover.canonical(sourceID: sourceID, mangaKey: manga.key)?.absoluteString
                )
                .frame(width: 104, height: 156)

                VStack(alignment: .leading, spacing: 6) {
                    Text(displayTitle)
                        .font(.headline)
                        .lineLimit(3)

                    let creators = CommunityMangaTags.displayNames((manga.authors ?? []) + (manga.artists ?? []))
                    if !creators.isEmpty {
                        ScrollView(.horizontal, showsIndicators: false) {
                            HStack(spacing: 6) {
                                ForEach(creators, id: \.self) { creator in
                                    Button(creator) {
                                        globalSearch.open(creator)
                                    }
                                    .font(.caption)
                                    .buttonStyle(.bordered)
                                    .controlSize(.mini)
                                }
                            }
                        }
                    }

                    HStack(spacing: 6) {
                        Text(sourceName)
                        if let statusText = publicationStatus {
                            Text("·")
                            Text(statusText)
                        }
                    }
                    .font(.caption)
                    .foregroundStyle(.secondary)

                    Spacer(minLength: 4)

                    HStack(spacing: 8) {
                        Button {
                            toggleLibrary()
                        } label: {
                            Label(isSaved ? "已在书库" : "加入书库", systemImage: isSaved ? "bookmark.fill" : "bookmark")
                                .font(.subheadline.weight(.medium))
                        }
                        .buttonStyle(.borderedProminent)
                        .tint(isSaved ? .secondary : .accentColor)
                        .controlSize(.small)

                        if isSaved {
                            Button {
                                showsCategorySheet = true
                            } label: {
                                Image(systemName: "folder")
                            }
                            .buttonStyle(.bordered)
                            .controlSize(.small)
                            .accessibilityLabel("设置分类")
                        }
                    }
                }
            }

            if let primaryChapter = nextReadableChapter() {
                Button {
                    selectedChapterPreview = primaryChapter
                } label: {
                    HStack {
                        Image(systemName: "play.fill")
                        Text("阅读：\(primaryChapter.communityDisplayTitle)")
                            .lineLimit(1)
                    }
                    .frame(maxWidth: .infinity)
                }
                .buttonStyle(.borderedProminent)
            }

            if let desc = manga.description?.trimmingCharacters(in: .whitespacesAndNewlines), !desc.isEmpty {
                VStack(alignment: .leading, spacing: 4) {
                    Text(desc)
                        .font(.footnote)
                        .foregroundStyle(.secondary)
                        .lineLimit(showsFullDescription ? nil : 3)
                    Button(showsFullDescription ? "收起简介" : "展开简介") {
                        withAnimation { showsFullDescription.toggle() }
                    }
                    .font(.caption.weight(.medium))
                }
            }

            let tags = CommunityMangaTags.displayNames(manga.tags)
            if !tags.isEmpty {
                ScrollView(.horizontal, showsIndicators: false) {
                    HStack(spacing: 6) {
                        ForEach(tags, id: \.self) { tag in
                            Button(tag) {
                                globalSearch.open(tag)
                            }
                            .font(.caption2)
                            .padding(.horizontal, 8)
                            .padding(.vertical, 4)
                            .background(Capsule().fill(Color.secondary.opacity(0.12)))
                            .foregroundStyle(.primary)
                        }
                    }
                }
            }
        }
    }

    private func chapterRow(_ chapter: AidokuMacRunner.Chapter) -> some View {
        let progress = CommunityChapterProgress(sourceID: sourceID, mangaKey: manga.key, chapterKey: chapter.key)
        let isRead = progress.isCompleted
        let hasProgress = progress.hasSavedProgress()

        return Button {
            guard !chapter.locked else { return }
            selectedChapterPreview = chapter
        } label: {
            HStack(spacing: 10) {
                VStack(alignment: .leading, spacing: 3) {
                    Text(chapter.communityDisplayTitle)
                        .font(.subheadline)
                        .foregroundStyle(isRead || chapter.locked ? .secondary : .primary)
                        .lineLimit(2)

                    HStack(spacing: 6) {
                        if chapter.locked {
                            Label("锁定", systemImage: "lock.fill")
                        } else if isRead {
                            Text("已读")
                        } else if hasProgress {
                            Text("阅读中")
                                .foregroundStyle(.tint)
                        }
                        if let date = chapter.dateUploaded {
                            Text(date.formatted(date: .abbreviated, time: .omitted))
                        }
                        if let scanlators = chapter.scanlators, !scanlators.isEmpty {
                            Text(scanlators.joined(separator: ", "))
                                .lineLimit(1)
                        }
                    }
                    .font(.caption)
                    .foregroundStyle(.secondary)
                }
                Spacer()
                if isRead {
                    Image(systemName: "checkmark.circle.fill")
                        .foregroundStyle(.secondary)
                }
            }
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .swipeActions(edge: .leading, allowsFullSwipe: true) {
            if !chapter.locked {
                if isRead {
                    Button("标为未读") {
                        progress.markUnread()
                        progressRevision &+= 1
                    }
                    .tint(.orange)
                } else {
                    Button("标为已读") {
                        markChapterRead(chapter)
                    }
                    .tint(.green)
                }
            }
        }
        .swipeActions(edge: .trailing, allowsFullSwipe: false) {
            if !chapter.locked {
                Button("之前全部已读") {
                    markPreviousRead(from: chapter)
                }
                .tint(.blue)
            }
        }
    }

    private var publicationStatus: String? {
        switch manga.status {
        case .ongoing: "连载中"
        case .completed: "已完结"
        case .cancelled: "已取消"
        case .hiatus: "休刊中"
        case .unknown: nil
        @unknown default: nil
        }
    }

    private func visibleChapters() -> [AidokuMacRunner.Chapter] {
        let base = sortAscending ? Array(chapters.reversed()) : chapters
        guard onlyUnread else { return base }
        return base.filter { chapter in
            !CommunityChapterProgress(sourceID: sourceID, mangaKey: manga.key, chapterKey: chapter.key).isCompleted
        }
    }

    private func nextReadableChapter() -> AidokuMacRunner.Chapter? {
        let readable = chapters.reversed().filter { !$0.locked }
        if let firstUnread = readable.first(where: { chapter in
            !CommunityChapterProgress(sourceID: sourceID, mangaKey: manga.key, chapterKey: chapter.key).isCompleted
        }) {
            return firstUnread
        }
        return readable.last
    }

    private func toggleLibrary() {
        do {
            if isSaved {
                try library.remove(workID)
            } else if let loadedSource {
                try library.add(.init(source: loadedSource.source, manga: manga))
                if !chapters.isEmpty {
                    libraryUpdates.recordCatalogue(chapters, for: workID)
                }
            } else {
                errorMessage = "请先安装该图源后再加入书库。"
            }
        } catch {
            errorMessage = error.localizedDescription
        }
    }

    private func markChapterRead(_ chapter: AidokuMacRunner.Chapter) {
        let progress = CommunityChapterProgress(sourceID: sourceID, mangaKey: manga.key, chapterKey: chapter.key)
        progress.markRead()
        if let loadedSource {
            history.record(manga: .init(source: loadedSource.source, manga: manga), chapter: chapter)
        }
        progressRevision &+= 1
    }

    private func markPreviousRead(from chapter: AidokuMacRunner.Chapter) {
        let keys = CommunityChapterReadBatch.unreadKeysBefore(
            chapter.key,
            in: chapters,
            key: \.key,
            isLocked: \.locked,
            isRead: { CommunityChapterProgress(sourceID: sourceID, mangaKey: manga.key, chapterKey: $0).isCompleted }
        )
        for key in keys {
            CommunityChapterProgress(sourceID: sourceID, mangaKey: manga.key, chapterKey: key).markRead()
        }
        progressRevision &+= 1
    }

    private func loadDetails() async {
        isLoading = true
        errorMessage = nil
        isMissingOriginal = false
        defer { isLoading = false }
        do {
            let loaded: LoadedCommunitySource
            if let existing = loadedSource {
                loaded = existing
            } else {
                guard CommunitySourceLoader.isInstalled(sourceID) else {
                    errorMessage = "图源「\(sourceName)」尚未安装，请先到「浏览 → 社区目录」安装。"
                    return
                }
                loaded = try await CommunitySourceLoader.openInstalled(sourceID)
                loadedSource = loaded
            }
            let result = try await CommunitySavedWorkLookup.load(manga, from: loaded, includeDetails: true)
            if let details = result.details {
                manga = details
            }
            if let fetchedChapters = result.chapters {
                chapters = fetchedChapters
                if isSaved {
                    libraryUpdates.setOriginalUnavailable(false, for: workID)
                    libraryUpdates.recordCatalogue(fetchedChapters, for: workID)
                }
            }
            if isSaved, let candidate = result.coverCandidate {
                _ = try? library.repairMissingCovers([workID: candidate])
            }
        } catch is CancellationError {
            return
        } catch let failure as CommunitySavedWorkLookup.Failure {
            if failure == .missingOriginal {
                isMissingOriginal = true
                if isSaved { libraryUpdates.setOriginalUnavailable(true, for: workID) }
            }
            errorMessage = failure.localizedDescription
        } catch {
            errorMessage = error.localizedDescription
        }
    }
}

private struct MobileChapterPreviewItem: Identifiable {
    let chapter: AidokuMacRunner.Chapter
    var id: String { chapter.key }
}
