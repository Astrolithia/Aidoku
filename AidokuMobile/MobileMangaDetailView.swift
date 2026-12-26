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
    @EnvironmentObject private var downloads: CommunityDownloads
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
    @State private var onlyOffline = false
    @State private var showsCategorySheet = false
    @State private var showsCoverEditor = false
    @State private var progressRevision = 0
    @State private var readingChapter: AidokuMacRunner.Chapter?
    @State private var downloadNotice: String?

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
                heroAndActionsView
                    .listRowInsets(EdgeInsets(top: 6, leading: 0, bottom: 4, trailing: 0))
                    .listRowBackground(Color.clear)
                    .listRowSeparator(.hidden)
            }

            if hasSynopsisOrTags {
                Section {
                    synopsisAndTagsView
                        .listRowInsets(EdgeInsets(top: 14, leading: 14, bottom: 14, trailing: 14))
                }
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
                    Text(onlyOffline ? "没有已下载的离线章节。" : (onlyUnread ? "没有未读章节。" : "暂无可用章节。"))
                        .foregroundStyle(.secondary)
                } else {
                    ForEach(displayedChapters, id: \.key) { chapter in
                        chapterRow(chapter)
                    }
                }
            } header: {
                chapterSectionHeader
                    .textCase(nil)
                    .padding(.bottom, 4)
            }
        }
        .listStyle(.insetGrouped)
        .navigationTitle(displayTitle)
        .navigationBarTitleDisplayMode(.inline)
        .toolbar(.visible, for: .navigationBar)
        .toolbar {
            ToolbarItemGroup(placement: .topBarTrailing) {
                Button {
                    showsCoverEditor = true
                } label: {
                    Image(systemName: "photo")
                }
                .accessibilityLabel("预览或替换封面")

                if loadedSource != nil && !chapters.isEmpty {
                    Menu {
                        Button("下载所有未读章节", systemImage: "arrow.down.circle") {
                            downloadUnreadChapters()
                        }
                        Button("下载全部章节", systemImage: "arrow.down.to.line") {
                            downloadAllChapters()
                        }
                    } label: {
                        Image(systemName: "arrow.down.circle")
                    }
                    .accessibilityLabel("批量下载")
                }
            }
        }
        .refreshable { await loadDetails() }
        .alert("下载提示", isPresented: Binding(
            get: { downloadNotice != nil },
            set: { if !$0 { downloadNotice = nil } }
        )) {
            Button("好", role: .cancel) { downloadNotice = nil }
        } message: {
            Text(downloadNotice ?? "")
        }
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
        .sheet(isPresented: $showsCoverEditor) {
            MobileCoverEditorSheet(
                title: displayTitle,
                workID: workID,
                remoteCoverURL: manga.cover,
                fallbackCoverURL: CommunityWenkuCover.canonical(sourceID: sourceID, mangaKey: manga.key)?.absoluteString
            )
        }
        .fullScreenCover(item: Binding(
            get: { readingChapter.map(MobileChapterPreviewItem.init) },
            set: { if $0 == nil { readingChapter = nil; progressRevision &+= 1 } }
        )) { item in
            if let origin = readerOrigin(for: item.chapter) {
                MobileImmersiveReader(
                    origin: origin,
                    manga: manga,
                    initialChapter: item.chapter,
                    chapters: chapters,
                    originForChapter: { chapter in readerOrigin(for: chapter) }
                )
            }
        }
    }

    private var compactedDescription: String? {
        guard let raw = manga.description?.trimmingCharacters(in: .whitespacesAndNewlines), !raw.isEmpty else {
            return nil
        }
        let lines = raw
            .replacingOccurrences(of: "\r\n", with: "\n")
            .replacingOccurrences(of: "\r", with: "\n")
            .components(separatedBy: "\n")
            .map { $0.trimmingCharacters(in: .whitespaces) }
            .filter { !$0.isEmpty }
        let joined = lines.joined(separator: "\n")
        return joined.isEmpty ? nil : joined
    }

    private var hasSynopsisOrTags: Bool {
        compactedDescription != nil || !CommunityMangaTags.displayNames(manga.tags).isEmpty
    }

    private var heroAndActionsView: some View {
        VStack(alignment: .leading, spacing: 14) {
            HStack(alignment: .top, spacing: 15) {
                Button {
                    showsCoverEditor = true
                } label: {
                    CommunityMangaCover(
                        cover: manga.cover,
                        cornerRadius: 12,
                        placeholderFont: .title2,
                        workID: workID,
                        fallbackCover: CommunityWenkuCover.canonical(sourceID: sourceID, mangaKey: manga.key)?.absoluteString
                    )
                    .frame(width: 108, height: 162)
                    .overlay(
                        RoundedRectangle(cornerRadius: 12, style: .continuous)
                            .strokeBorder(.primary.opacity(0.1), lineWidth: 0.5)
                    )
                    .shadow(color: .black.opacity(0.24), radius: 10, x: 0, y: 5)
                }
                .buttonStyle(.plain)

                VStack(alignment: .leading, spacing: 8) {
                    Text(displayTitle)
                        .font(.title3.weight(.bold))
                        .foregroundStyle(.primary)
                        .lineLimit(3)

                    HStack(spacing: 6) {
                        Text(sourceName)
                        if let statusText = publicationStatus {
                            Text("·")
                            Text(statusText)
                        }
                    }
                    .font(.subheadline)
                    .foregroundStyle(.secondary)

                    let creators = CommunityMangaTags.displayNames((manga.authors ?? []) + (manga.artists ?? []))
                    if !creators.isEmpty {
                        ScrollView(.horizontal, showsIndicators: false) {
                            GlassEffectContainer(spacing: 8) {
                                HStack(spacing: 8) {
                                    ForEach(creators, id: \.self) { creator in
                                        Button {
                                            globalSearch.open(creator)
                                        } label: {
                                            HStack(spacing: 4) {
                                                Image(systemName: "pencil")
                                                    .font(.caption2)
                                                Text(creator)
                                                    .font(.caption.weight(.medium))
                                                    .lineLimit(1)
                                            }
                                            .foregroundStyle(.tint)
                                            .padding(.horizontal, 11)
                                            .frame(height: 28)
                                            .contentShape(Capsule())
                                        }
                                        .buttonStyle(.plain)
                                        .glassEffect(.regular.interactive(), in: .capsule)
                                    }
                                }
                                .padding(.vertical, 2)
                            }
                        }
                    }
                }
                .frame(maxWidth: .infinity, alignment: .leading)
                .padding(.top, 2)
            }
            .fixedSize(horizontal: false, vertical: true)

            GlassEffectContainer(spacing: 10) {
                VStack(spacing: 10) {
                    if let primaryChapter = nextReadableChapter() {
                        Button {
                            readingChapter = primaryChapter
                        } label: {
                            HStack(spacing: 6) {
                                Image(systemName: "play.fill")
                                    .font(.subheadline)
                                Text(primaryReadButtonTitle(for: primaryChapter))
                                    .font(.subheadline.weight(.semibold))
                                    .lineLimit(1)
                            }
                            .foregroundStyle(.white)
                            .padding(.horizontal, 16)
                            .frame(maxWidth: .infinity)
                            .frame(height: 46)
                            .contentShape(Capsule())
                        }
                        .buttonStyle(.plain)
                        .glassEffect(.regular.tint(.accentColor).interactive(), in: .capsule)
                    }

                    HStack(spacing: 10) {
                        Button {
                            toggleLibrary()
                        } label: {
                            HStack(spacing: 6) {
                                Image(systemName: isSaved ? "bookmark.fill" : "bookmark")
                                    .foregroundStyle(.tint)
                                Text(isSaved ? "已在书库" : "加入书库")
                                    .lineLimit(1)
                            }
                            .font(.subheadline.weight(.semibold))
                            .foregroundStyle(.primary)
                            .padding(.horizontal, 14)
                            .frame(maxWidth: .infinity)
                            .frame(height: 44)
                            .contentShape(Capsule())
                        }
                        .buttonStyle(.plain)
                        .glassEffect(.regular.interactive(), in: .capsule)

                        if isSaved {
                            Button {
                                showsCategorySheet = true
                            } label: {
                                HStack(spacing: 6) {
                                    Image(systemName: "folder")
                                        .foregroundStyle(.tint)
                                    Text("分类管理")
                                        .lineLimit(1)
                                }
                                .font(.subheadline.weight(.semibold))
                                .foregroundStyle(.primary)
                                .padding(.horizontal, 14)
                                .frame(maxWidth: .infinity)
                                .frame(height: 44)
                                .contentShape(Capsule())
                            }
                            .buttonStyle(.plain)
                            .glassEffect(.regular.interactive(), in: .capsule)
                            .accessibilityLabel("设置分类")
                        }
                    }
                }
            }
        }
    }

    private var synopsisAndTagsView: some View {
        let description = compactedDescription
        let tags = CommunityMangaTags.displayNames(manga.tags)

        return VStack(alignment: .leading, spacing: 10) {
            if let description {
                Text(description)
                    .font(.footnote)
                    .foregroundStyle(.secondary)
                    .lineSpacing(4)
                    .lineLimit(showsFullDescription ? nil : 3)
                    .fixedSize(horizontal: false, vertical: true)
                    .frame(maxWidth: .infinity, alignment: .leading)

                if description.count > 60 || description.contains("\n") {
                    Button {
                        withAnimation(.snappy(duration: 0.26)) {
                            showsFullDescription.toggle()
                        }
                    } label: {
                        HStack(spacing: 4) {
                            Text(showsFullDescription ? "收起简介" : "展开简介")
                            Image(systemName: showsFullDescription ? "chevron.up" : "chevron.down")
                                .font(.caption2.weight(.semibold))
                        }
                        .font(.caption.weight(.semibold))
                        .foregroundStyle(.tint)
                        .padding(.vertical, 2)
                        .contentShape(Rectangle())
                    }
                    .buttonStyle(.plain)
                }
            }

            if !tags.isEmpty {
                ScrollView(.horizontal, showsIndicators: false) {
                    GlassEffectContainer(spacing: 8) {
                        HStack(spacing: 8) {
                            ForEach(tags, id: \.self) { tag in
                                Button {
                                    globalSearch.open(tag)
                                } label: {
                                    Text(tag)
                                        .font(.caption.weight(.medium))
                                        .foregroundStyle(.primary)
                                        .lineLimit(1)
                                        .padding(.horizontal, 11)
                                        .frame(height: 28)
                                        .contentShape(Capsule())
                                }
                                .buttonStyle(.plain)
                                .glassEffect(.regular.interactive(), in: .capsule)
                            }
                        }
                        .padding(.vertical, 2)
                    }
                }
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }

    private var chapterSectionHeader: some View {
        HStack(spacing: 8) {
            Text("章节（\(chapters.count)）")
                .font(.subheadline.weight(.semibold))
                .foregroundStyle(.secondary)

            Spacer(minLength: 6)

            GlassEffectContainer(spacing: 6) {
                HStack(spacing: 6) {
                    chapterFilterPill(title: "仅离线", isActive: onlyOffline) {
                        onlyOffline.toggle()
                    }
                    chapterFilterPill(title: "仅未读", isActive: onlyUnread) {
                        onlyUnread.toggle()
                    }
                    chapterFilterPill(title: sortAscending ? "正序" : "倒序", isActive: sortAscending) {
                        sortAscending.toggle()
                    }
                }
            }
        }
    }

    private func chapterFilterPill(title: String, isActive: Bool, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            Text(title)
                .font(.caption.weight(.semibold))
                .foregroundStyle(isActive ? Color.white : Color.secondary)
                .lineLimit(1)
                .padding(.horizontal, 10)
                .frame(height: 30)
                .contentShape(Capsule())
        }
        .buttonStyle(.plain)
        .glassEffect(
            isActive ? .regular.tint(.accentColor).interactive() : .regular.interactive(),
            in: .capsule
        )
    }

    private func primaryReadButtonTitle(for chapter: AidokuMacRunner.Chapter) -> String {
        let progress = CommunityChapterProgress(sourceID: sourceID, mangaKey: manga.key, chapterKey: chapter.key)
        let prefix = progress.hasSavedProgress() ? "继续阅读" : "阅读"
        return "\(prefix)：\(chapter.communityDisplayTitle)"
    }

    private func chapterRow(_ chapter: AidokuMacRunner.Chapter) -> some View {
        let progress = CommunityChapterProgress(sourceID: sourceID, mangaKey: manga.key, chapterKey: chapter.key)
        let isRead = progress.isCompleted
        let hasProgress = progress.hasSavedProgress()
        let downloadedCopy = downloads.completed(for: workID, chapterKey: chapter.key)
        let historyID = CommunityHistoryEntry.ID(manga: workID, chapterKey: chapter.key)
        let isScheduled = downloads.scheduledIDs.contains(historyID)

        return Button {
            guard !chapter.locked else { return }
            readingChapter = chapter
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
                if downloadedCopy != nil {
                    Image(systemName: "arrow.down.circle.fill")
                        .foregroundStyle(.tint)
                } else if isScheduled {
                    ProgressView()
                        .controlSize(.small)
                }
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
                if let downloadedCopy {
                    Button("删除离线", role: .destructive) {
                        try? downloads.deleteDownload(folderID: downloadedCopy.folderID)
                    }
                } else if !isScheduled, let loadedSource {
                    Button("下载") {
                        downloads.enqueue(from: loadedSource.source, manga: manga, chapters: [chapter])
                    }
                    .tint(.indigo)
                }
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
        var base = sortAscending ? Array(chapters.reversed()) : chapters
        if onlyOffline {
            let offlineKeys = Set(downloads.completed(for: workID).map(\.chapter.key))
            base = base.filter { offlineKeys.contains($0.key) }
        }
        if onlyUnread {
            base = base.filter { chapter in
                !CommunityChapterProgress(sourceID: sourceID, mangaKey: manga.key, chapterKey: chapter.key).isCompleted
            }
        }
        return base
    }

    private func readerOrigin(for chapter: AidokuMacRunner.Chapter) -> MobileReaderOrigin? {
        if let copy = downloads.completed(for: workID, chapterKey: chapter.key) {
            return .downloaded(copy)
        }
        if let loadedSource {
            return .online(loadedSource)
        }
        return nil
    }

    private func downloadUnreadChapters() {
        guard let loadedSource else { return }
        let unread = chapters.reversed().filter { chapter in
            !chapter.locked && !CommunityChapterProgress(sourceID: sourceID, mangaKey: manga.key, chapterKey: chapter.key).isCompleted
        }
        enqueueDownloads(unread, from: loadedSource.source)
    }

    private func downloadAllChapters() {
        guard let loadedSource else { return }
        let all = Array(chapters.reversed().filter { !$0.locked })
        enqueueDownloads(all, from: loadedSource.source)
    }

    private func enqueueDownloads(_ list: [AidokuMacRunner.Chapter], from source: AidokuMacRunner.Source) {
        let entry = CommunityLibraryEntry(source: source, manga: manga)
        if let added = downloads.enqueue([.init(entry: entry, chapters: list)]) {
            downloadNotice = added > 0 ? "已将 \(added) 话加入离线下载队列。" : "所选章节均已离线或在队列中。"
        } else {
            downloadNotice = "无法写入下载队列，请检查存储空间后重试。"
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
        } catch let failure as CommunitySavedWorkLookup.Failure {
            guard !MobileCancellation.isCancelled(failure) else { return }
            if failure == .missingOriginal {
                isMissingOriginal = true
                if isSaved { libraryUpdates.setOriginalUnavailable(true, for: workID) }
            }
            errorMessage = failure.localizedDescription
        } catch {
            guard !MobileCancellation.isCancelled(error) else { return }
            errorMessage = error.localizedDescription
        }
    }
}

private struct MobileChapterPreviewItem: Identifiable {
    let chapter: AidokuMacRunner.Chapter
    var id: String { chapter.key }
}
