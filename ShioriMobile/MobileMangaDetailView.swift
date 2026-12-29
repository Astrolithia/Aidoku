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
    @Environment(MobileReaderPresentation.self) private var readerPresentation

    @State private var loadedSource: LoadedCommunitySource?
    @State private var manga: AidokuMacRunner.Manga
    @State private var chapters: [AidokuMacRunner.Chapter] = []
    @State private var isLoading = true
    @State private var errorMessage: String?
    @State private var isMissingOriginal = false
    @State private var showsFullDescription = false
    private typealias Chapter = AidokuMacRunner.Chapter
    private enum Filter: String, CaseIterable { case all = "全部", unread = "未读", offline = "已下载" }

    @Environment(\.colorScheme) private var colorScheme
    @Environment(\.colorSchemeContrast) private var colorSchemeContrast
    @Environment(\.horizontalSizeClass) private var horizontalSizeClass
    @Environment(\.verticalSizeClass) private var verticalSizeClass
    @Environment(\.dynamicTypeSize) private var dynamicTypeSize
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    private enum CatalogueAnchor { case top }
    @State private var pendingLocation: String?
    @State private var primaryChapter: Chapter?
    @State private var collapsed = false
    @AppStorage("shiori.mobile.detail.chapterSortAscending") private var sortAscending = true
    @State private var filter: Filter = .all
    @AppStorage("shiori.mobile.detail.chapterListLayout") private var listLayout = ShioriTheme.isPad
    @State private var isSelecting = false
    @State private var selection = Set<String>()
    @State private var showsCategorySheet = false
    @State private var showsCoverEditor = false
    @State private var migrationScope: CommunityMigrationScope?
    @State private var progressRevision = 0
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
        let primary = primaryChapter
        Group {
            if horizontalSizeClass == .regular {
                padDetail
            } else {
                ScrollViewReader { proxy in
                    ScrollView {
                        VStack(spacing: 0) {
                            hero(primary)
                            VStack(spacing: 14) {
                                if hasSynopsisOrTags {
                                    synopsisAndTagsView
                                        .padding(16)
                                        .shioriCardTray(cornerRadius: 18)
                                }
                                detailNotices
                                catalogue(primary: primary, proxy: proxy)
                            }
                            .padding(.horizontal, 16)
                            .padding(.top, 4)
                            .padding(.bottom, 92)
                        }
                    }
                    .ignoresSafeArea(.container, edges: .top)
                    .background(ShioriTheme.canvas)
                    .overlay(alignment: .bottom) {
                        if collapsed, !isSelecting, let primary {
                            readingDock(primary)
                                .padding(.horizontal, 16)
                                .padding(.bottom, 8)
                                .transition(.move(edge: .bottom).combined(with: .opacity))
                        }
                    }
                }
                .navigationTitle(collapsed ? displayTitle : "")
                .navigationBarTitleDisplayMode(.inline)
                .toolbar(.visible, for: .navigationBar)
                .toolbar(.hidden, for: .tabBar)
                .toolbarBackground(collapsed ? .automatic : .hidden, for: .navigationBar)
                .toolbar { detailToolbar }
            }
        }
        .refreshable { await loadDetails() }
        .onChange(of: progressRevision) { primaryChapter = preferredChapter }
        .alert("下载提示", isPresented: Binding(
            get: { downloadNotice != nil },
            set: { if !$0 { downloadNotice = nil } }
        )) {
            Button("好", role: .cancel) { downloadNotice = nil }
        } message: {
            Text(downloadNotice ?? "")
        }
        .task {
            if isSaved && CommunityReadingPolicy().recordsActivity {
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
        .sheet(item: $migrationScope) { scope in
            CommunityMigrationView(scope: scope)
        }
    }

    // Use the destination's actual width: the sidebar, Stage Manager and Split View all change it.
    private var padDetail: some View {
        let primary = primaryChapter
        return GeometryReader { space in
            let width = space.size.width
            let wide = width >= 860 && !dynamicTypeSize.isAccessibilitySize
            let rows = visibleChapters()
            let available = wide ? max(360, width - 332 - 80) : width - 56
            let columnCount = usesList ? 1 : max(2, Int((available - 32) / 94))

            ScrollViewReader { proxy in
                ScrollView {
                    VStack(alignment: .leading, spacing: 0) {
                        padCinemaHero(primary: primary, width: width)

                        Group {
                            if wide {
                                HStack(alignment: .top, spacing: 24) {
                                    padChapterStreamCard(rows: rows, primary: primary, proxy: proxy, columnCount: columnCount)
                                        .frame(maxWidth: .infinity)
                                    padEditorialDossierColumn
                                        .frame(width: 332)
                                }
                            } else {
                                VStack(spacing: 16) {
                                    padEditorialDossierColumn
                                    padChapterStreamCard(rows: rows, primary: primary, proxy: proxy, columnCount: columnCount)
                                }
                            }
                        }
                        .padding(.horizontal, 28)
                        .padding(.top, 10)
                        .padding(.bottom, 40)
                    }
                }
                .ignoresSafeArea(.container, edges: .top)
                .background(ShioriTheme.canvas)
                .onChange(of: filter) {
                    selection.removeAll()
                    if let key = pendingLocation {
                        pendingLocation = nil
                        locate(key, with: proxy, in: rows, columnCount: columnCount)
                    }
                }
            }
        }
        .navigationTitle(collapsed ? displayTitle : "")
        .navigationBarTitleDisplayMode(.inline)
        .toolbar(.visible, for: .navigationBar)
        .toolbar(.hidden, for: .tabBar)
        .toolbarBackground(collapsed ? .automatic : .hidden, for: .navigationBar)
        .toolbar { detailToolbar }
    }

    private func padCinemaHero(primary: Chapter?, width: CGFloat) -> some View {
        let isDark = colorScheme == .dark
        let primaryFill: Color = isDark ? Color.white : Color(red: 0.08, green: 0.08, blue: 0.10)
        let primaryFg: Color = isDark ? .black : .white
        let coverShape = RoundedRectangle(cornerRadius: 12, style: .continuous)
        let creators = CommunityMangaTags.displayNames((manga.authors ?? []) + (manga.artists ?? []))
        let tags = CommunityMangaTags.displayNames(manga.tags)
        let compactHero = width < 620 || dynamicTypeSize.isAccessibilitySize

        return VStack(alignment: .leading, spacing: 18) {
            let headerLayout = compactHero
                ? AnyLayout(VStackLayout(alignment: .leading, spacing: 18))
                : AnyLayout(HStackLayout(alignment: .bottom, spacing: 26))

            headerLayout {
                Button { showsCoverEditor = true } label: {
                    artwork(radius: 0)
                        .frame(width: compactHero ? 124 : 152, height: compactHero ? 186 : 228)
                        .overlay { ShioriMobileBookSpineCrease() }
                        .clipShape(coverShape)
                        .overlay(coverShape.strokeBorder(.white.opacity(isDark ? 0.24 : 0.55), lineWidth: 0.6))
                        .shadow(color: .black.opacity(isDark ? 0.62 : 0.22), radius: 22, y: 12)
                }
                .buttonStyle(.plain)
                .accessibilityLabel("预览或替换封面")

                VStack(alignment: .leading, spacing: 10) {
                    HStack(spacing: 8) {
                        ShioriTagPill(
                            text: sourceName,
                            tone: .forSource(id: sourceID, name: sourceName)
                        )

                        if let publicationStatus {
                            ShioriTagPill(text: publicationStatus, tone: .slate)
                        }

                        if !chapters.isEmpty {
                            ShioriTagPill(text: "\(chapters.count) 话", tone: .slate)
                        }
                    }

                    Text(displayTitle)
                        .font(compactHero ? .title.bold() : .largeTitle.bold())
                        .lineLimit(2)
                        .minimumScaleFactor(0.8)
                        .accessibilityAddTraits(.isHeader)

                    if !creators.isEmpty {
                        HStack(spacing: 6) {
                            ForEach(Array(creators.prefix(4).enumerated()), id: \.offset) { idx, creator in
                                if idx > 0 { Text("·").foregroundStyle(.tertiary) }
                                Button(creator) { globalSearch.open(creator) }
                                    .buttonStyle(.plain)
                                    .foregroundStyle(.secondary)
                            }
                        }
                        .font(.subheadline.weight(.medium))
                    }

                    if !tags.isEmpty {
                        ScrollView(.horizontal, showsIndicators: false) {
                            HStack(spacing: 6) {
                                ForEach(tags.prefix(6), id: \.self) { tag in
                                    Button(tag) { globalSearch.open(tag) }
                                        .font(.caption.weight(.medium))
                                        .foregroundStyle(.secondary)
                                        .padding(.horizontal, 10)
                                        .padding(.vertical, 4)
                                        .background(Color.primary.opacity(isDark ? 0.08 : 0.055), in: Capsule())
                                        .buttonStyle(.plain)
                                }
                            }
                        }
                    }

                    GlassEffectContainer(spacing: 10) {
                        HStack(spacing: 10) {
                            Button { openReader(for: primary) } label: {
                                HStack(spacing: 8) {
                                    Image(systemName: "play.fill").font(.subheadline)
                                    if let primary {
                                        Text("\(readAction(primary)) · \(shortTitle(primary))")
                                            .font(.subheadline.weight(.semibold))
                                    } else {
                                        Text(isLoading ? "加载中…" : "暂无可读章节")
                                            .font(.subheadline.weight(.semibold))
                                    }
                                }
                                .lineLimit(1)
                                .foregroundStyle(primaryFg)
                                .padding(.horizontal, 22)
                                .frame(minHeight: 44)
                                .background(Capsule().fill(primaryFill))
                                .shadow(color: .black.opacity(isDark ? 0.48 : 0.16), radius: 14, y: 6)
                                .contentShape(Capsule())
                            }
                            .buttonStyle(.plain)
                            .disabled(primary == nil)
                            .opacity(primary == nil ? 0.45 : 1)

                            Button { toggleLibrary() } label: {
                                Label(isSaved ? "已在书库" : "加入书库", systemImage: isSaved ? "bookmark.fill" : "bookmark")
                                    .font(.subheadline.weight(.medium))
                                    .foregroundStyle(.primary)
                                    .padding(.horizontal, 16)
                                    .frame(minHeight: 44)
                                    .shioriMobileGlassCapsule(interactive: true)
                            }
                            .buttonStyle(.plain)

                            Menu { downloadOptions } label: {
                                Label("下载", systemImage: "arrow.down.to.line")
                                    .font(.subheadline.weight(.medium))
                                    .foregroundStyle(.primary)
                                    .padding(.horizontal, 16)
                                    .frame(minHeight: 44)
                                    .shioriMobileGlassCapsule(interactive: true)
                            }
                            .disabled(loadedSource == nil || chapters.isEmpty)
                        }
                    }
                    .padding(.top, 4)
                    .onScrollVisibilityChange(threshold: 0.35) { visible in
                        withAnimation(reduceMotion ? nil : .snappy(duration: 0.24)) { collapsed = !visible }
                    }
                }
                .frame(maxWidth: .infinity, alignment: .leading)
            }
        }
        .padding(.horizontal, 28)
        .padding(.top, 82)
        .padding(.bottom, 26)
        .background { backdrop }
    }

    private var padEditorialDossierColumn: some View {
        let tags = CommunityMangaTags.displayNames(manga.tags)
        let creators = CommunityMangaTags.displayNames((manga.authors ?? []) + (manga.artists ?? []))
        let offlineCount = downloads.completed(for: workID).count
        let readCount = chapters.reduce(into: 0) { acc, ch in
            if progress(ch).isCompleted { acc += 1 }
        }

        return VStack(alignment: .leading, spacing: 16) {
            if isMissingOriginal || errorMessage != nil {
                VStack(alignment: .leading, spacing: 10) {
                    detailNotices
                }
                .padding(18)
                .frame(maxWidth: .infinity, alignment: .leading)
                .shioriCardTray(cornerRadius: 20)
            }

            if hasSynopsisOrTags {
                VStack(alignment: .leading, spacing: 12) {
                    Text(compactedDescription == nil ? "标签" : "简介")
                        .font(.headline)
                        .foregroundStyle(.primary)

                    if let description = compactedDescription {
                        Text(description)
                            .font(.subheadline)
                            .foregroundStyle(.secondary)
                            .lineSpacing(4.5)
                            .lineLimit(showsFullDescription ? nil : 6)
                            .fixedSize(horizontal: false, vertical: true)
                            .textSelection(.enabled)

                        if description.count > 90 || description.contains("\n") || dynamicTypeSize.isAccessibilitySize {
                            Button(showsFullDescription ? "收起简介" : "展开全部") {
                                withAnimation(reduceMotion ? nil : .snappy) { showsFullDescription.toggle() }
                            }
                            .font(.footnote.weight(.semibold))
                        }
                    }

                    if !tags.isEmpty {
                        ScrollView(.horizontal, showsIndicators: false) {
                            HStack(spacing: 6) {
                                ForEach(tags, id: \.self) { tag in
                                    Button(tag) { globalSearch.open(tag) }
                                        .font(.caption.weight(.medium))
                                        .foregroundStyle(.primary)
                                        .padding(.horizontal, 10)
                                        .padding(.vertical, 5)
                                        .background(ShioriTheme.canvas, in: .capsule)
                                        .buttonStyle(.plain)
                                }
                            }
                        }
                    }
                }
                .padding(18)
                .frame(maxWidth: .infinity, alignment: .leading)
                .shioriCardTray(cornerRadius: 20)
            }

            VStack(alignment: .leading, spacing: 12) {
                Text("作品档案")
                    .font(.headline)
                    .foregroundStyle(.primary)

                VStack(spacing: 10) {
                    padDossierRow(label: "图源", value: sourceName)
                    if let publicationStatus {
                        padDossierRow(label: "状态", value: publicationStatus)
                    }
                    if !creators.isEmpty {
                        padDossierRow(label: "作者", value: creators.joined(separator: " / "))
                    }
                    if !chapters.isEmpty {
                        padDossierRow(label: "阅读进度", value: "已读 \(readCount) / \(chapters.count) 话")
                    }
                    padDossierRow(label: "本地离线", value: offlineCount > 0 ? "已下载 \(offlineCount) 话" : "未下载")
                }
            }
            .padding(18)
            .frame(maxWidth: .infinity, alignment: .leading)
            .shioriCardTray(cornerRadius: 20)
        }
    }

    private func padDossierRow(label: String, value: String) -> some View {
        HStack(alignment: .firstTextBaseline, spacing: 12) {
            Text(label)
                .font(.footnote)
                .foregroundStyle(.secondary)
            Spacer(minLength: 8)
            Text(value)
                .font(.footnote.weight(.medium).monospacedDigit())
                .foregroundStyle(.primary)
                .multilineTextAlignment(.trailing)
                .lineLimit(2)
        }
    }

    private func padChapterStreamCard(
        rows: [Chapter],
        primary: Chapter?,
        proxy: ScrollViewProxy,
        columnCount: Int
    ) -> some View {
        let isDark = colorScheme == .dark
        return VStack(alignment: .leading, spacing: 14) {
            if isSelecting {
                chapterTools(rows)
            } else {
                HStack(spacing: 10) {
                    HStack(alignment: .firstTextBaseline, spacing: 8) {
                        Text("章节")
                            .font(.title3.weight(.bold))
                            .foregroundStyle(.primary)
                        Text("\(chapters.count) 话")
                            .font(.footnote.monospacedDigit())
                            .foregroundStyle(.secondary)
                    }

                    Spacer(minLength: 8)

                    padFilterSegmentedBar

                    HStack(spacing: 6) {
                        locationButton(rows, primary: primary, proxy: proxy, columnCount: columnCount)

                        Button {
                            sortAscending.toggle()
                        } label: {
                            Image(systemName: sortAscending ? "arrow.up" : "arrow.down")
                                .font(.subheadline.weight(.medium))
                                .frame(width: 38, height: 38)
                                .background(ShioriTheme.canvas, in: Circle())
                                .overlay {
                                    Circle().strokeBorder(
                                        ShioriTheme.cardBorder(for: colorScheme, contrast: colorSchemeContrast),
                                        lineWidth: colorSchemeContrast == .increased ? 1 : 0.6
                                    )
                                }
                                .frame(width: 44, height: 44)
                                .contentShape(Rectangle())
                        }
                        .buttonStyle(.plain)
                        .accessibilityLabel(sortAscending ? "切换至倒序" : "切换至正序")

                        if !dynamicTypeSize.isAccessibilitySize {
                            Button {
                                listLayout.toggle()
                            } label: {
                                Image(systemName: usesList ? "square.grid.2x2" : "list.bullet")
                                    .font(.subheadline.weight(.medium))
                                    .frame(width: 38, height: 38)
                                    .background(ShioriTheme.canvas, in: Circle())
                                    .overlay {
                                        Circle().strokeBorder(
                                            ShioriTheme.cardBorder(for: colorScheme, contrast: colorSchemeContrast),
                                            lineWidth: colorSchemeContrast == .increased ? 1 : 0.6
                                        )
                                    }
                                    .frame(width: 44, height: 44)
                                    .contentShape(Rectangle())
                            }
                            .buttonStyle(.plain)
                            .accessibilityLabel(usesList ? "宫格视图" : "列表视图")
                        }

                        Button {
                            isSelecting = true
                        } label: {
                            Image(systemName: "checkmark.circle")
                                .font(.subheadline.weight(.medium))
                                .frame(width: 38, height: 38)
                                .background(ShioriTheme.canvas, in: Circle())
                                .overlay {
                                    Circle().strokeBorder(
                                        ShioriTheme.cardBorder(for: colorScheme, contrast: colorSchemeContrast),
                                        lineWidth: colorSchemeContrast == .increased ? 1 : 0.6
                                    )
                                }
                                .frame(width: 44, height: 44)
                                .contentShape(Rectangle())
                        }
                        .buttonStyle(.plain)
                        .disabled(rows.isEmpty)
                        .accessibilityLabel("批量选择")
                    }
                }
            }

            Divider()
                .opacity(isDark ? 0.35 : 0.45)

            if rows.isEmpty {
                Group {
                    if isLoading {
                        ProgressView("正在加载章节目录…")
                    } else {
                        Text(emptyMessage).foregroundStyle(.secondary)
                    }
                }
                .frame(maxWidth: .infinity, minHeight: 120)
            } else if usesList {
                LazyVStack(spacing: 4) {
                    ForEach(rows, id: \.key) { chapter in
                        padChapter(chapter)
                            .id(chapter.key)
                    }
                }
            } else {
                let gridColumns = Array(repeating: GridItem(.flexible(), spacing: 10), count: columnCount)
                LazyVGrid(columns: gridColumns, spacing: 10) {
                    ForEach(rows, id: \.key) { chapter in
                        padChapter(chapter)
                            .id(chapter.key)
                    }
                }
            }
        }
        .padding(20)
        .shioriCardTray(cornerRadius: 20)
    }

    private var padFilterSegmentedBar: some View {
        let isDark = colorScheme == .dark
        let selectedFill = isDark ? Color.white.opacity(0.92) : Color(red: 0.08, green: 0.08, blue: 0.10)
        let selectedFg: Color = isDark ? .black : .white
        return HStack(spacing: 2) {
            ForEach(Filter.allCases, id: \.self) { item in
                let isSelected = filter == item
                Button {
                    withAnimation(reduceMotion ? nil : .snappy(duration: 0.2)) { filter = item }
                } label: {
                    Text(item.rawValue)
                        .font(.caption.weight(isSelected ? .semibold : .medium))
                        .foregroundStyle(isSelected ? selectedFg : .secondary)
                        .padding(.horizontal, 12)
                        .frame(minHeight: 32)
                        .background {
                            if isSelected {
                                Capsule().fill(selectedFill)
                            }
                        }
                        .frame(minHeight: 44)
                        .contentShape(Capsule())
                }
                .buttonStyle(.plain)
                .accessibilityAddTraits(isSelected ? .isSelected : [])
            }
        }
        .padding(.horizontal, 4)
        .background(ShioriTheme.canvas, in: Capsule())
        .overlay {
            Capsule().strokeBorder(
                ShioriTheme.cardBorder(for: colorScheme, contrast: colorSchemeContrast),
                lineWidth: colorSchemeContrast == .increased ? 1 : 0.6
            )
        }
    }

    private func padChapter(_ chapter: Chapter) -> some View {
        let isDark = colorScheme == .dark
        let state = progress(chapter)
        let current = chapter.key == primaryChapter?.key
        let selected = selection.contains(chapter.key)
        let downloaded = downloads.completed(for: workID, chapterKey: chapter.key) != nil
        let scheduled = downloads.scheduledIDs.contains(.init(manga: workID, chapterKey: chapter.key))
        let highlighted = isSelecting ? selected : current
        let color: Color = highlighted ? .primary : state.isCompleted || chapter.locked ? .secondary : .primary
        let rowShape = RoundedRectangle(cornerRadius: 12, style: .continuous)

        return Group {
            if usesList {
                HStack(spacing: 12) {
                    Button { activate(chapter) } label: {
                        HStack(spacing: 14) {
                            RoundedRectangle(cornerRadius: 2, style: .continuous)
                                .fill(highlighted ? Color.primary : Color.clear)
                                .frame(width: 3, height: 24)

                            if let number = chapter.chapterNumber, number.isFinite {
                                Text(gridLabel(chapter))
                                    .font(.subheadline.weight(highlighted ? .bold : .medium).monospacedDigit())
                                    .foregroundStyle(highlighted ? Color.primary : .secondary)
                                    .frame(minWidth: 38, alignment: .leading)
                            }

                            VStack(alignment: .leading, spacing: 3) {
                                let title = chapter.title?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
                                Text(title.isEmpty ? chapter.communityDisplayTitle : title)
                                    .font(.subheadline.weight(highlighted ? .semibold : .medium))
                                    .foregroundStyle(color)
                                    .lineLimit(1)

                                if let page = state.displayedImagePage(), !state.isCompleted {
                                    Text("继续阅读 · 第 \(page.number) / \(page.total) 页（\(page.number * 100 / page.total)%）")
                                        .font(.caption.monospacedDigit())
                                        .foregroundStyle(.secondary)
                                } else {
                                    let metadata = [
                                        state.isCompleted ? "已读" : nil,
                                        chapter.dateUploaded?.formatted(date: .abbreviated, time: .omitted),
                                        chapter.scanlators?.joined(separator: ", ")
                                    ].compactMap { $0 }.joined(separator: " · ")
                                    if !metadata.isEmpty {
                                        Text(metadata)
                                            .font(.caption)
                                            .foregroundStyle(.secondary)
                                            .lineLimit(1)
                                    }
                                }
                            }

                            Spacer(minLength: 8)

                            if chapter.locked {
                                Image(systemName: "lock.fill").foregroundStyle(.secondary)
                            } else if isSelecting {
                                Image(systemName: selected ? "checkmark.circle.fill" : "circle").foregroundStyle(.primary)
                            } else if downloaded {
                                Image(systemName: "checkmark.circle.fill")
                                    .foregroundStyle(.secondary)
                                    .accessibilityLabel("已下载")
                            } else if scheduled {
                                ProgressView().controlSize(.small)
                            }
                        }
                        .padding(.horizontal, 12)
                        .padding(.vertical, 10)
                        .frame(minHeight: 52)
                        .contentShape(Rectangle())
                    }
                    .buttonStyle(.plain)
                    .disabled(chapter.locked)

                    if !chapter.locked && !isSelecting {
                        if !downloaded && !scheduled, let loadedSource {
                            Button("下载", systemImage: "arrow.down.circle") {
                                enqueueDownloads([chapter], from: loadedSource.source)
                            }
                            .buttonStyle(.glass)
                            .labelStyle(.iconOnly)
                            .foregroundStyle(.secondary)
                        }
                        Menu { chapterActions(chapter) } label: {
                            Label("章节操作", systemImage: "ellipsis")
                                .labelStyle(.iconOnly)
                                .frame(width: 32, height: 32)
                        }
                        .tint(.secondary)
                    }
                }
                .padding(.trailing, 8)
                .background(
                    highlighted
                        ? Color.primary.opacity(isDark ? 0.10 : 0.06)
                        : Color.clear,
                    in: rowShape
                )
                .overlay {
                    if highlighted {
                        rowShape.strokeBorder(Color.primary.opacity(isDark ? 0.18 : 0.12), lineWidth: 0.6)
                    }
                }
            } else {
                Button { activate(chapter) } label: {
                    HStack(spacing: 4) {
                        if chapter.locked { Image(systemName: "lock.fill") }
                        else if isSelecting { Image(systemName: selected ? "checkmark.circle.fill" : "circle") }
                        else if downloaded { Image(systemName: "checkmark.circle") }
                        else if scheduled { Image(systemName: "clock") }
                        Text(gridLabel(chapter))
                            .monospacedDigit()
                            .lineLimit(1)
                            .minimumScaleFactor(0.75)
                    }
                    .font(.subheadline.weight(highlighted ? .semibold : .medium))
                    .foregroundStyle(color)
                    .frame(maxWidth: .infinity, minHeight: 42)
                    .background(
                        highlighted
                            ? Color.primary.opacity(isDark ? 0.14 : 0.08)
                            : Color.primary.opacity(isDark ? 0.045 : 0.03),
                        in: rowShape
                    )
                    .overlay {
                        rowShape.strokeBorder(
                            highlighted ? Color.primary.opacity(0.45) : Color.primary.opacity(isDark ? 0.08 : 0.06),
                            lineWidth: highlighted ? 1 : 0.5
                        )
                    }
                }
                .buttonStyle(.plain)
                .disabled(chapter.locked)
                .accessibilityLabel(chapter.communityDisplayTitle)
            }
        }
        .contextMenu { if !chapter.locked && !isSelecting { chapterActions(chapter) } }
    }

    private var chapterPicker: some View {
        Picker("章节筛选", selection: $filter) {
            ForEach(Filter.allCases, id: \.self) { item in
                Text(item.rawValue).tag(item)
            }
        }.pickerStyle(.segmented)
    }

    private func locationButton(
        _ displayed: [Chapter], primary: Chapter?, proxy: ScrollViewProxy, columnCount: Int = 1
    ) -> some View {
        Button {
            guard let primary else { return }
            if displayed.contains(where: { $0.key == primary.key }) {
                locate(primary.key, with: proxy, in: displayed, columnCount: columnCount)
            } else {
                pendingLocation = primary.key
                filter = .all
            }
        } label: {
            Label("定位", systemImage: "scope")
                .font(.subheadline.weight(.semibold))
                .fixedSize()
                .foregroundStyle(.primary)
                .padding(.horizontal, 14)
                .frame(minHeight: 38)
                .background(ShioriTheme.canvas, in: Capsule())
                .overlay {
                    Capsule().strokeBorder(
                        ShioriTheme.cardBorder(for: colorScheme, contrast: colorSchemeContrast),
                        lineWidth: colorSchemeContrast == .increased ? 1 : 0.6
                    )
                }
                .frame(minHeight: 44)
                .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .disabled(primary == nil)
        .opacity(primary == nil ? 0.45 : 1)
        .accessibilityLabel("定位到续读章节")
    }

    private func activate(_ chapter: Chapter) {
        if isSelecting {
            if !selection.insert(chapter.key).inserted { selection.remove(chapter.key) }
        } else {
            openReader(for: chapter)
        }
    }

    private func openReader(for chapter: Chapter?) {
        guard let chapter, let origin = readerOrigin(for: chapter) else { return }
        let currentManga = manga
        let currentChapters = chapters
        let currentWorkID = workID
        let currentSource = loadedSource
        readerPresentation.open(
            origin: origin,
            manga: currentManga,
            initialChapter: chapter,
            chapters: currentChapters,
            originForChapter: { target in
                if let copy = downloads.completed(for: currentWorkID, chapterKey: target.key) {
                    return .downloaded(copy)
                }
                if let currentSource {
                    return .online(currentSource)
                }
                return nil
            },
            onDismiss: {
                progressRevision &+= 1
            }
        )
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

    @ToolbarContentBuilder
    private var detailToolbar: some ToolbarContent {
        ToolbarItemGroup(placement: .topBarTrailing) {
            if horizontalSizeClass == .regular {
                bookmarkButton
                Menu { downloadOptions } label: { Label("批量下载", systemImage: "arrow.down.to.line") }
                    .disabled(loadedSource == nil || chapters.isEmpty)
            }
            if let url = manga.url, let scheme = url.scheme?.lowercased(), ["https", "http"].contains(scheme) {
                ShareLink(item: url, subject: Text(displayTitle))
            } else {
                ShareLink(item: displayTitle)
            }
            Menu {
                Button("预览或替换封面", systemImage: "photo") { showsCoverEditor = true }
                if isSaved {
                    Button("分类管理", systemImage: "folder") { showsCategorySheet = true }
                    if let savedEntry = library.entries.first(where: { $0.id == workID }) {
                        Button("迁移到其他图源…", systemImage: "arrow.triangle.2.circlepath") {
                            migrationScope = .init(books: [savedEntry])
                        }
                    }
                }
                if collapsed {
                    bookmarkButton
                    downloadOptions
                }
                Button("重新加载", systemImage: "arrow.clockwise") {
                    Task { await loadDetails() }
                }.disabled(isLoading)
            } label: {
                Label("更多", systemImage: "ellipsis")
            }
        }
    }

    private var bookmarkButton: some View {
        Button(isSaved ? "从书库移除" : "加入书库", systemImage: isSaved ? "bookmark.fill" : "bookmark") {
            toggleLibrary()
        }
    }

    @ViewBuilder private var downloadOptions: some View {
        if loadedSource != nil && !chapters.isEmpty {
            Button("下载所有未读章节", systemImage: "arrow.down.circle") { downloadUnreadChapters() }
            Button("下载全部章节", systemImage: "arrow.down.to.line") { downloadAllChapters() }
        }
    }

    private func artwork(radius: CGFloat) -> some View {
        CommunityMangaCover(
            cover: manga.cover, cornerRadius: radius, placeholderFont: .title2, workID: workID,
            fallbackCover: CommunityWenkuCover.canonical(sourceID: sourceID, mangaKey: manga.key)?.absoluteString
        )
    }

    private var backdrop: some View {
        let isDark = colorScheme == .dark
        let canvas = ShioriTheme.canvas
        return GeometryReader { size in
            let width = max(size.size.width * 1.18, size.size.height * 2 / 3)
            artwork(radius: 0)
                .frame(width: width, height: width * 1.5)
                .frame(width: size.size.width, height: size.size.height)
                .clipped()
                .blur(radius: 26, opaque: true)
                .saturation(isDark ? 1.32 : 1.08)
                .brightness(isDark ? -0.20 : 0.08)
                .background(isDark ? Color.black : canvas)
                .overlay {
                    LinearGradient(stops: [
                        .init(color: isDark ? Color.black.opacity(0.58) : canvas.opacity(0.32), location: 0),
                        .init(color: Color.black.opacity(isDark ? 0.30 : 0.14), location: 0.38),
                        .init(color: canvas.opacity(0.84), location: 0.78),
                        .init(color: canvas, location: 1)
                    ], startPoint: .top, endPoint: .bottom)
                }
        }
        .accessibilityHidden(true)
        .allowsHitTesting(false)
    }

    private func hero(_ primary: Chapter?) -> some View {
        let isDark = colorScheme == .dark
        let primaryFill: Color = isDark ? Color.white : Color(red: 0.08, green: 0.08, blue: 0.10)
        let primaryFg: Color = isDark ? .black : .white
        let coverShape = RoundedRectangle(cornerRadius: 10, style: .continuous)

        return VStack(alignment: .leading, spacing: 18) {
            HStack(alignment: .bottom, spacing: 16) {
                Button { showsCoverEditor = true } label: {
                    artwork(radius: 0)
                        .frame(width: 92, height: 138)
                        .overlay { ShioriMobileBookSpineCrease() }
                        .clipShape(coverShape)
                        .overlay(coverShape.strokeBorder(.white.opacity(isDark ? 0.24 : 0.55), lineWidth: 0.5))
                        .shadow(color: .black.opacity(isDark ? 0.58 : 0.22), radius: 14, y: 7)
                }
                .buttonStyle(.plain)
                .accessibilityLabel("预览或替换封面")

                VStack(alignment: .leading, spacing: 6) {
                    HStack(spacing: 6) {
                        ShioriTagPill(
                            text: sourceName,
                            tone: .forSource(id: sourceID, name: sourceName)
                        )
                        if let publicationStatus {
                            Text(publicationStatus)
                                .foregroundStyle(.secondary)
                        }
                    }
                    .font(.caption.weight(.semibold))

                    Text(displayTitle)
                        .font(.title2.bold())
                        .lineLimit(3)
                        .minimumScaleFactor(0.8)
                        .accessibilityAddTraits(.isHeader)

                    let creators = CommunityMangaTags.displayNames((manga.authors ?? []) + (manga.artists ?? []))
                    if !creators.isEmpty {
                        ScrollView(.horizontal, showsIndicators: false) {
                            HStack(spacing: 6) {
                                ForEach(creators, id: \.self) { creator in
                                    if creator != creators.first { Text("·").foregroundStyle(.tertiary) }
                                    Button(creator) { globalSearch.open(creator) }
                                        .buttonStyle(.plain)
                                        .foregroundStyle(.secondary)
                                }
                            }
                            .font(.subheadline)
                        }
                    }
                }
                .frame(maxWidth: .infinity, alignment: .leading)
            }
            .foregroundStyle(.primary)

            GlassEffectContainer(spacing: 10) {
                HStack(spacing: 10) {
                    Button {
                        MobileHaptics.light()
                        openReader(for: primary)
                    } label: {
                        HStack(spacing: 7) {
                            Image(systemName: "play.fill").font(.subheadline)
                            if let primary {
                                Text(readAction(primary)).font(.subheadline.weight(.semibold)).layoutPriority(1)
                                Text(shortTitle(primary)).font(.subheadline.weight(.medium)).opacity(0.82)
                            } else {
                                Text(isLoading ? "加载中…" : "暂无可读章节").font(.subheadline.weight(.semibold))
                            }
                        }
                        .lineLimit(1).minimumScaleFactor(0.8)
                        .foregroundStyle(primaryFg)
                        .frame(maxWidth: .infinity, minHeight: 48)
                        .background(Capsule().fill(primaryFill))
                        .shadow(color: .black.opacity(isDark ? 0.45 : 0.14), radius: 14, y: 6)
                        .contentShape(Capsule())
                    }
                    .buttonStyle(.plain)
                    .disabled(primary == nil)
                    .opacity(primary == nil ? 0.45 : 1)

                    HStack(spacing: 0) {
                        Button { toggleLibrary() } label: {
                            Image(systemName: isSaved ? "bookmark.fill" : "bookmark")
                                .frame(width: 48, height: 48).contentShape(Rectangle())
                        }.accessibilityLabel(isSaved ? "从书库移除" : "加入书库")
                        Menu { downloadOptions } label: {
                            Label("批量下载", systemImage: "arrow.down.to.line")
                                .frame(width: 48, height: 48)
                        }
                        .disabled(loadedSource == nil || chapters.isEmpty)
                    }
                    .labelStyle(.iconOnly)
                    .font(.body.weight(.semibold))
                    .foregroundStyle(.primary)
                    .shioriMobileGlassCapsule(interactive: true)
                }
            }
            .onScrollVisibilityChange(threshold: 0.5) { visible in
                withAnimation(reduceMotion ? nil : .snappy(duration: 0.24)) { collapsed = !visible }
            }
        }
        .padding(.horizontal, 18)
        .padding(.top, verticalSizeClass == .compact ? 42 : 114)
        .padding(.bottom, 22)
        .background { backdrop }
    }

    private var synopsisAndTagsView: some View {
        let description = compactedDescription
        let tags = CommunityMangaTags.displayNames(manga.tags)
        return VStack(alignment: .leading, spacing: 9) {
            HStack(spacing: 10) {
                Text(description == nil ? "标签" : "简介").font(.headline).fixedSize()
                Spacer(minLength: 0)
                if !tags.isEmpty {
                    ScrollView(.horizontal, showsIndicators: false) {
                        HStack(spacing: 6) {
                            ForEach(tags, id: \.self) { tag in
                                Button(tag) { globalSearch.open(tag) }
                                    .font(.caption.weight(.medium)).buttonStyle(.plain)
                                    .padding(.horizontal, 10).padding(.vertical, 5)
                                    .background(ShioriTheme.canvas, in: .capsule)
                            }
                        }
                    }.defaultScrollAnchor(.trailing, for: .alignment)
                }
            }
            if let description {
                Text(description).font(.subheadline).lineSpacing(3)
                    .lineLimit(showsFullDescription ? nil : 3)
                    .fixedSize(horizontal: false, vertical: true)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .textSelection(.enabled)
                if description.count > 36 || description.contains("\n") || dynamicTypeSize.isAccessibilitySize {
                    Button(showsFullDescription ? "收起" : "展开") {
                        withAnimation(reduceMotion ? nil : .snappy) { showsFullDescription.toggle() }
                    }.font(.footnote.weight(.medium))
                }
            }
        }
    }

    @ViewBuilder private var detailNotices: some View {
        if isMissingOriginal {
            Label("图源已找不到原作品，可能是原站下架或更换了链接。", systemImage: "exclamationmark.triangle.fill")
                .font(.footnote).foregroundStyle(.orange)
        }
        if let errorMessage {
            VStack(alignment: .leading, spacing: 8) {
                Text(errorMessage).foregroundStyle(.red)
                Button("重新加载") { Task { await loadDetails() } }.disabled(isLoading)
            }.font(.footnote).padding().shioriCardTray()
        }
    }

    private var preferredChapter: Chapter? {
        if let latest = history.entries.first(where: { $0.manga.id == workID }),
           CommunityDownloadContinuation.canResume(latest, in: history),
           let current = chapters.first(where: { $0.key == latest.chapterKey && !$0.locked }),
           !progress(current).isCompleted {
            return current
        }
        // Source catalogues are newest first, regardless of the display sort.
        return chapters.reversed().first { !$0.locked && !progress($0).isCompleted }
            ?? chapters.first { !$0.locked }
    }

    private func progress(_ chapter: Chapter) -> CommunityChapterProgress {
        CommunityChapterProgress(sourceID: sourceID, mangaKey: manga.key, chapterKey: chapter.key)
    }

    private func readAction(_ chapter: Chapter) -> String {
        progress(chapter).hasSavedProgress() ? "继续阅读" : "阅读"
    }

    private func shortTitle(_ chapter: Chapter) -> String {
        guard let number = chapter.chapterNumber, number.isFinite else { return chapter.communityDisplayTitle }
        return "第 \(number.formatted(.number.grouping(.never))) 话"
    }

    private func readingDock(_ chapter: Chapter) -> some View {
        let isDark = colorScheme == .dark
        let playFill: Color = isDark ? .white : Color(red: 0.08, green: 0.08, blue: 0.10)
        let playFg: Color = isDark ? .black : .white
        let page = progress(chapter).displayedImagePage()
        return Button { openReader(for: chapter) } label: {
            HStack(spacing: 12) {
                artwork(radius: 6).frame(width: 34, height: 51).accessibilityHidden(true)
                VStack(alignment: .leading, spacing: 3) {
                    Text("\(readAction(chapter)) · \(shortTitle(chapter))").font(.headline)
                    if let page {
                        Text("第 \(page.number) / \(page.total) 页　\(100 * page.number / page.total)%")
                            .font(.footnote).foregroundStyle(.secondary)
                    } else {
                        Text(displayTitle).font(.footnote).foregroundStyle(.secondary)
                    }
                }.lineLimit(1)
                Spacer(minLength: 0)
                Image(systemName: "play.fill")
                    .foregroundStyle(playFg).frame(width: 44, height: 44)
                    .background(playFill, in: .circle)
                    .padding(4)
                    .overlay {
                        if let page {
                            Circle().trim(from: 0, to: CGFloat(page.number) / CGFloat(page.total))
                                .stroke(Color.primary, style: StrokeStyle(lineWidth: 2, lineCap: .round))
                                .rotationEffect(.degrees(-90))
                        }
                    }
            }
            .padding(.leading, 18).padding(.trailing, 10).padding(.vertical, 8)
            .contentShape(Capsule())
        }
        .buttonStyle(.plain)
        .shioriMobileGlassCapsule(interactive: true)
        .frame(maxWidth: 530)
    }

    private var usesList: Bool { listLayout || dynamicTypeSize.isAccessibilitySize }

    private func catalogue(primary: Chapter?, proxy: ScrollViewProxy) -> some View {
        let displayed = visibleChapters()
        let columns = Array(repeating: GridItem(.flexible(), spacing: 8), count: usesList ? 1 : 4)
        return LazyVGrid(columns: columns, spacing: 9, pinnedViews: [.sectionHeaders]) {
            Section {
                ForEach(displayed, id: \.key) { chapter in
                    chapterButton(chapter, current: chapter.key == primary?.key)
                        .id(chapter.key)
                }
            } header: {
                VStack(spacing: 12) {
                    chapterTools(displayed)
                    HStack(spacing: 10) {
                        chapterPicker
                        locationButton(displayed, primary: primary, proxy: proxy)
                    }
                    if displayed.isEmpty {
                        if isLoading && chapters.isEmpty {
                            ProgressView("正在加载章节目录…").padding()
                        } else {
                            Text(emptyMessage).foregroundStyle(.secondary).padding()
                        }
                    }
                }
                .padding(.vertical, 12)
                .background(ShioriTheme.card)
            }
        }
        .padding(.horizontal, 16).padding(.bottom, 16)
        .shioriCardTray(cornerRadius: 20)
        .id(CatalogueAnchor.top)
        .onChange(of: filter) {
            selection.removeAll()
            if let key = pendingLocation {
                pendingLocation = nil
                locate(key, with: proxy)
            } else if collapsed {
                proxy.scrollTo(CatalogueAnchor.top, anchor: .top)
            }
        }
        .onChange(of: sortAscending) {
            if collapsed { proxy.scrollTo(CatalogueAnchor.top, anchor: .top) }
        }
    }

    private func locate(
        _ key: String, with proxy: ScrollViewProxy, in rows: [Chapter] = [], columnCount: Int = 1
    ) {
        let anchor: String
        if columnCount > 1, let index = rows.firstIndex(where: { $0.key == key }) {
            anchor = rows[index - index % columnCount].key
        } else {
            anchor = key
        }
        withAnimation(reduceMotion ? nil : .snappy) { proxy.scrollTo(anchor, anchor: .center) }
    }

    private var emptyMessage: String {
        switch filter {
        case .all: "暂无可用章节。"
        case .unread: "没有未读章节。"
        case .offline: "没有已下载的离线章节。"
        }
    }

    private func chapterTools(_ displayed: [Chapter]) -> some View {
        HStack(spacing: 6) {
            if isSelecting {
                Button("取消") { finishSelection() }.buttonStyle(.glass)
                Button("全选") { selection = Set(displayed.filter { !$0.locked }.map(\.key)) }
                    .buttonStyle(.glass)
                Spacer(minLength: 0)
                Menu {
                    Button("下载所选", systemImage: "arrow.down.to.line") {
                        guard let loadedSource else { return }
                        enqueueDownloads(selectedChapters, from: loadedSource.source)
                        finishSelection()
                    }.disabled(loadedSource == nil)
                    Button("标为已读", systemImage: "checkmark.circle") { markSelection(read: true) }
                    Button("标为未读", systemImage: "circle") { markSelection(read: false) }
                } label: {
                    Label("已选 \(selection.count)", systemImage: "ellipsis.circle")
                }.buttonStyle(.glass).disabled(selection.isEmpty)
            } else {
                Text("章节").font(.title3.bold()).accessibilityAddTraits(.isHeader)
                Text("\(chapters.count)").font(.subheadline).foregroundStyle(.secondary)
                Spacer(minLength: 0)
                HStack(spacing: 0) {
                    Button { sortAscending.toggle() } label: {
                        Image(systemName: sortAscending ? "arrow.up" : "arrow.down")
                            .frame(width: 44, height: 44).contentShape(Rectangle())
                    }.accessibilityLabel(sortAscending ? "切换至倒序" : "切换至正序")
                    if !dynamicTypeSize.isAccessibilitySize {
                        Button { listLayout.toggle() } label: {
                            Image(systemName: usesList ? "square.grid.2x2" : "list.bullet")
                                .frame(width: 44, height: 44).contentShape(Rectangle())
                        }.accessibilityLabel(usesList ? "宫格视图" : "列表视图")
                    }
                    Button { isSelecting = true } label: {
                        Image(systemName: "checkmark.square")
                            .frame(width: 44, height: 44).contentShape(Rectangle())
                    }.accessibilityLabel("批量选择").disabled(displayed.isEmpty)
                }
                .font(.body.weight(.medium)).buttonStyle(.plain)
                .background(ShioriTheme.canvas, in: .capsule)
                .overlay {
                    Capsule().strokeBorder(
                        ShioriTheme.cardBorder(for: colorScheme, contrast: colorSchemeContrast),
                        lineWidth: colorSchemeContrast == .increased ? 1 : 0.6
                    )
                }
            }
        }
        .lineLimit(1).minimumScaleFactor(0.75)
    }

    private var selectedChapters: [Chapter] {
        chapters.reversed().filter { !$0.locked && selection.contains($0.key) }
    }

    private func finishSelection() {
        selection.removeAll()
        isSelecting = false
    }

    private func markSelection(read: Bool) {
        for chapter in selectedChapters {
            if read { progress(chapter).markRead() } else { progress(chapter).markUnread() }
        }
        progressRevision &+= 1
        finishSelection()
    }

    private func chapterButton(_ chapter: Chapter, current: Bool) -> some View {
        let state = progress(chapter)
        let read = state.isCompleted
        let saved = downloads.completed(for: workID, chapterKey: chapter.key)
        let queued = downloads.scheduledIDs.contains(.init(manga: workID, chapterKey: chapter.key))
        let highlighted = isSelecting ? selection.contains(chapter.key) : current
        let shape = RoundedRectangle(cornerRadius: 12)
        return HStack(spacing: 0) {
            Button {
                activate(chapter)
            } label: {
                HStack {
                    if usesList {
                        VStack(alignment: .leading, spacing: 4) {
                            Text(chapter.communityDisplayTitle).font(.subheadline.weight(.medium))
                            HStack {
                                if read { Text("已读") } else if state.hasSavedProgress() { Text("阅读中") }
                                if let date = chapter.dateUploaded { Text(date.formatted(date: .abbreviated, time: .omitted)) }
                                if let names = chapter.scanlators { Text(names.joined(separator: ", ")) }
                            }.font(.caption).foregroundStyle(.secondary).lineLimit(1)
                        }.frame(maxWidth: .infinity, alignment: .leading)
                    } else {
                        Text(gridLabel(chapter)).font(.subheadline.weight(.semibold))
                            .lineLimit(2).minimumScaleFactor(0.75).multilineTextAlignment(.center)
                            .padding(.horizontal, 6).frame(maxWidth: .infinity)
                    }
                }
                .foregroundStyle(highlighted ? Color.primary : read ? .secondary : .primary)
                .padding(.leading, usesList ? 12 : 0)
                .padding(.trailing, usesList ? 26 : 0)
                .frame(minHeight: usesList ? 60 : 46)
                .overlay(alignment: usesList ? .trailing : .bottomTrailing) {
                    Group {
                        if chapter.locked {
                            Image(systemName: "lock.fill").foregroundStyle(.secondary)
                        } else if isSelecting {
                            Image(systemName: highlighted ? "checkmark.circle.fill" : "circle").foregroundStyle(.primary)
                        } else if saved != nil {
                            Image(systemName: "checkmark.circle").foregroundStyle(.secondary)
                        } else if queued {
                            Image(systemName: "clock").foregroundStyle(.secondary)
                        }
                    }.font(.caption2).padding(4)
                }
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain).disabled(chapter.locked)
            .accessibilityLabel(chapter.communityDisplayTitle)
            .accessibilityValue([chapter.locked ? "锁定" : read ? "已读" : "未读", saved == nil ? "" : "已下载",
                                 highlighted ? (isSelecting ? "已选择" : "续读章节") : ""].joined(separator: " "))
            if usesList && !isSelecting && !chapter.locked {
                Menu { chapterActions(chapter) } label: {
                    Image(systemName: "ellipsis").frame(width: 44, height: 44)
                }.accessibilityLabel("章节操作")
            }
        }
        .background(highlighted ? Color.primary.opacity(colorScheme == .dark ? 0.14 : 0.08) : Color.primary.opacity(colorScheme == .dark ? 0.05 : 0.035), in: shape)
        .overlay { if highlighted { shape.strokeBorder(Color.primary.opacity(0.45), lineWidth: 1) } }
        .overlay(alignment: .bottom) {
            if highlighted && !usesList && !isSelecting {
                Capsule().fill(Color.primary).frame(width: 20, height: 2.5).padding(.bottom, 5)
            }
        }
        .contextMenu {
            if !chapter.locked && !isSelecting { chapterActions(chapter) }
        }
    }

    private func gridLabel(_ chapter: Chapter) -> String {
        if let number = chapter.chapterNumber, number.isFinite {
            return number.formatted(.number.grouping(.never))
        }
        return chapter.communityDisplayTitle
    }

    @ViewBuilder private func chapterActions(_ chapter: Chapter) -> some View {
        let state = progress(chapter)
        Section(chapter.communityDisplayTitle) {
            if state.isCompleted {
                Button("标为未读", systemImage: "circle") { state.markUnread(); progressRevision &+= 1 }
            } else {
                Button("标为已读", systemImage: "checkmark.circle") { markChapterRead(chapter) }
            }
            Button("之前全部已读", systemImage: "checkmark.circle.fill") { markPreviousRead(from: chapter) }
            if let saved = downloads.completed(for: workID, chapterKey: chapter.key) {
                Button("删除离线", systemImage: "trash", role: .destructive) {
                    do { try downloads.deleteDownload(folderID: saved.folderID) }
                    catch { downloadNotice = error.localizedDescription }
                }
            } else if let loadedSource, !downloads.scheduledIDs.contains(.init(manga: workID, chapterKey: chapter.key)) {
                Button("下载", systemImage: "arrow.down.circle") { enqueueDownloads([chapter], from: loadedSource.source) }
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
        if filter == .offline {
            let offlineKeys = Set(downloads.completed(for: workID).map(\.chapter.key))
            base = base.filter { offlineKeys.contains($0.key) }
        }
        if filter == .unread {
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

    private func toggleLibrary() {
        do {
            if isSaved {
                try library.remove(workID)
                MobileHaptics.light()
            } else if let loadedSource {
                try library.add(.init(source: loadedSource.source, manga: manga))
                if !chapters.isEmpty {
                    libraryUpdates.recordCatalogue(chapters, for: workID)
                }
                MobileHaptics.success()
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
        defer { primaryChapter = preferredChapter }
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
                finishSelection()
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
