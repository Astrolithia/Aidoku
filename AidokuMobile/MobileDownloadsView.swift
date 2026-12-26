import AidokuMacRunner
import SwiftUI

struct MobileDownloadsView: View {
    private enum SmartFilter: Hashable {
        case all
        case queue
        case unread
        case cleanable
    }

    var isPushedFromSettings: Bool = false

    @Environment(\.colorScheme) private var colorScheme
    @EnvironmentObject private var downloads: CommunityDownloads
    @EnvironmentObject private var history: CommunityReadingHistory

    @State private var filter: SmartFilter = .all
    @State private var showsSearchField = false
    @State private var query = ""
    @FocusState private var isSearchFocused: Bool
    private var searchTerm: String { query.trimmingCharacters(in: .whitespacesAndNewlines) }

    @State private var sizes: [UUID: CommunityDownloadStorage.Size] = [:]
    @State private var showsCleanupSheet = false
    @State private var expandedWork: CommunityDownloadWork?
    @State private var cleanupReportMessage: String?
    @State private var readingLaunch: OfflineReaderLaunch?
    @State private var errorMessage: String?
    @State private var progressRevision = 0

    private var hasQueueActivity: Bool {
        downloads.showsResume || downloads.active != nil || !downloads.pending.isEmpty || !downloads.failures.isEmpty
    }

    private var queueItemCount: Int {
        (downloads.active == nil ? 0 : 1) + downloads.pending.count
    }

    var body: some View {
        let _ = progressRevision
        let works = filteredWorks()
        let readDates = CommunityChapterProgress.lastReadDates(for: Set(works.map(\.id)))
        let totalSize = CommunityDownloadStorage.estimate(for: downloads.entries.map(\.folderID), in: sizes)
        let cleanableCopies = downloads.cleanableReadDownloads()
        let cleanableCount = cleanableCopies.count
        let cleanableSize = CommunityDownloadStorage.estimate(for: cleanableCopies.map(\.folderID), in: sizes)
        let unreadCount = downloads.entries.filter { !$0.isRead }.count

        Group {
            if ShioriTheme.isPad {
                padDownloads(works, readDates: readDates, totalSize: totalSize,
                             cleanableCount: cleanableCount, cleanableSize: cleanableSize)
            } else {
                ZStack {
                    ShioriTheme.canvas.ignoresSafeArea()

                    VStack(spacing: 0) {
                        if !isPushedFromSettings {
                            headerBar(cleanableCount: cleanableCount)
                        }

                        if showsSearchField {
                            ShioriInlineSearchField(
                                text: $query,
                                placeholder: "搜索已下载的作品",
                                isFocused: $isSearchFocused
                            )
                            .padding(.horizontal, 16)
                            .padding(.top, 4)
                            .padding(.bottom, 6)
                            .transition(.move(edge: .top).combined(with: .opacity))
                        }

                        smartPillStrip(
                            unreadCount: unreadCount,
                            cleanableCount: cleanableCount
                        )
                        .padding(.vertical, 8)

                        ScrollView {
                            VStack(alignment: .leading, spacing: 14) {
                                errorBanners

                                bentoDashboardRow(
                                    totalSize: totalSize,
                                    cleanableCount: cleanableCount,
                                    cleanableSize: cleanableSize
                                )

                                if filter == .queue || !downloads.pending.isEmpty || !downloads.failures.isEmpty || downloads.showsResume {
                                    queueDetailTray
                                }

                                if filter != .queue {
                                    if works.isEmpty {
                                        emptyStateCard
                                    } else {
                                        LazyVStack(spacing: 12) {
                                            ForEach(works) { work in
                                                workTrayCard(work, readDates: readDates[work.id] ?? [:])
                                            }
                                        }
                                    }
                                }
                            }
                            .padding(.horizontal, 16)
                            .padding(.top, 4)
                            .padding(.bottom, 24)
                        }
                        .overlay {
                            if isSearchFocused {
                                Color.black.opacity(0.001)
                                    .contentShape(Rectangle())
                                    .onTapGesture {
                                        isSearchFocused = false
                                        MobileKeyboard.dismiss()
                                    }
                            }
                        }
                    }
                }
                .navigationTitle(isPushedFromSettings ? "离线与清理" : "")
                .navigationBarTitleDisplayMode(.inline)
                .toolbar(isPushedFromSettings ? .visible : .hidden, for: .navigationBar)
                .toolbar {
                    if isPushedFromSettings && cleanableCount > 0 {
                        ToolbarItem(placement: .topBarTrailing) {
                            Button("清理已读") {
                                showsCleanupSheet = true
                            }
                        }
                    }
                }
            }
        }
        .onChange(of: hasQueueActivity) { _, active in
            if !active, filter == .queue {
                filter = .all
            }
        }
        .task(id: downloads.entries.map(\.folderID)) {
            await measureStorage()
        }
        .sheet(isPresented: $showsCleanupSheet) {
            MobileDownloadCleanupSheet(sizes: $sizes) { report in
                cleanupReportMessage = report.message
            }
        }
        .sheet(item: $expandedWork) { work in
            MobileOfflineWorkChaptersSheet(
                workID: work.id,
                sizes: sizes,
                onOpenCopy: { copy, allCopies in
                    openOffline(copy, allCopies: allCopies)
                },
                onDeleteCopy: { copy in
                    deleteCopy(copy)
                }
            )
        }
        .fullScreenCover(item: $readingLaunch, onDismiss: {
            progressRevision &+= 1
        }) { launch in
            MobileImmersiveReader(
                origin: .downloaded(launch.copy),
                manga: launch.copy.manga.manga,
                initialChapter: launch.copy.chapter,
                chapters: launch.allCopies.map(\.chapter),
                originForChapter: { chapter in
                    if let match = launch.allCopies.first(where: { $0.chapter.key == chapter.key }) {
                        return .downloaded(match)
                    }
                    return nil
                }
            )
        }
        .alert("清理完成", isPresented: Binding(
            get: { cleanupReportMessage != nil },
            set: { if !$0 { cleanupReportMessage = nil } }
        )) {
            Button("好", role: .cancel) { cleanupReportMessage = nil }
        } message: {
            Text(cleanupReportMessage ?? "")
        }
        .alert("操作失败", isPresented: Binding(
            get: { errorMessage != nil },
            set: { if !$0 { errorMessage = nil } }
        )) {
            Button("好", role: .cancel) { errorMessage = nil }
        } message: {
            Text(errorMessage ?? "")
        }
    }

    private func padDownloads(
        _ works: [CommunityDownloadWork], readDates: [CommunityLibraryEntry.ID: [String: Date]],
        totalSize: CommunityDownloadStorage.Size, cleanableCount: Int, cleanableSize: CommunityDownloadStorage.Size
    ) -> some View {
        List {
            errorBanners
            if hasQueueActivity { padQueue }
            if filter != .queue {
                Section {
                    if works.isEmpty {
                        ContentUnavailableView(downloads.entries.isEmpty ? "暂无离线章节" : "未找到匹配的下载",
                                               systemImage: "arrow.down.circle")
                    } else {
                        ForEach(works) { work in
                            padWorkRow(work, readDates: readDates[work.id] ?? [:])
                        }
                    }
                } header: {
                    HStack {
                        Text(filter == .unread ? "未读" : filter == .cleanable ? "可清理" : "已下载")
                        Spacer()
                        Text("共 \(downloads.entries.count) 话 · \(compactSizeLabel(totalSize))")
                    }
                } footer: {
                    if cleanableCount > 0 { Text("已读可清理 \(cleanableCount) 话 · \(compactSizeLabel(cleanableSize))") }
                }
            }
        }
        .listStyle(.insetGrouped)
        .navigationTitle(isPushedFromSettings ? "离线与清理" : "下载")
        .navigationBarTitleDisplayMode(isPushedFromSettings ? .inline : .large)
        .toolbar(.visible, for: .navigationBar)
        .searchable(text: $query, prompt: "搜索已下载的作品")
        .toolbar {
            ToolbarItemGroup(placement: .topBarTrailing) {
                Button("清理已读") { showsCleanupSheet = true }.disabled(cleanableCount == 0)
                Menu {
                    Picker("筛选", selection: $filter) {
                        Text("全部下载").tag(SmartFilter.all)
                        if hasQueueActivity { Text("传输队列").tag(SmartFilter.queue) }
                        Text("未读").tag(SmartFilter.unread)
                        Text("可清理").tag(SmartFilter.cleanable)
                    }
                } label: { Label("筛选", systemImage: "line.3.horizontal.decrease") }
            }
        }
    }

    private var padQueue: some View {
        Section("传输队列") {
            if let active = downloads.active {
                HStack(spacing: 14) {
                    CommunityMangaCover(cover: active.item.cover, cornerRadius: 4, placeholderFont: .headline,
                                        workID: active.item.id.manga).frame(width: 50)
                    VStack(alignment: .leading, spacing: 6) {
                        Text(active.item.mangaTitle).font(.headline)
                        Text(active.item.chapterTitle).foregroundStyle(.secondary)
                        if let total = active.totalPages, total > 0 {
                            ProgressView(value: Double(min(active.savedPages, total)), total: Double(total))
                            Text("\(active.savedPages) / \(total) 页").font(.caption).foregroundStyle(.secondary)
                        } else { ProgressView() }
                    }
                    Spacer()
                    Button("取消下载", systemImage: "xmark.circle") { downloads.cancel(active.item.id) }
                        .labelStyle(.iconOnly).disabled(active.isCancelling)
                }
            } else if downloads.showsResume {
                Button(downloads.pauseReason ?? "继续未完成的下载", systemImage: "play.circle") { downloads.resume() }
            }
            ForEach(downloads.pending) { item in
                HStack {
                    Text("\(item.mangaTitle) · \(item.chapterTitle)")
                    Spacer()
                    Button("取消下载", systemImage: "xmark.circle") { downloads.cancel(item.id) }.labelStyle(.iconOnly)
                }
            }
            ForEach(downloads.failures) { failure in
                HStack {
                    VStack(alignment: .leading) {
                        Text("\(failure.item.mangaTitle) · \(failure.item.chapterTitle)")
                        Text(failure.reason).font(.subheadline).foregroundStyle(.secondary)
                    }
                    Spacer()
                    Button("重试") { downloads.retry(failure.id) }
                }
            }
        }.buttonStyle(.borderless)
    }

    private func padWorkRow(_ work: CommunityDownloadWork, readDates: [String: Date]) -> some View {
        let fullWork = CommunityDownloadWork(id: work.id, copies: downloads.completed(for: work.id))
        let continuation = CommunityDownloadContinuation.make(
            work: fullWork, dates: readDates, history: history.entries, historyReadable: history.storageError == nil
        )
        let size = CommunityDownloadStorage.estimate(for: work.copies.map(\.folderID), in: sizes)
        return HStack(spacing: 14) {
            Button { expandedWork = fullWork } label: {
                HStack(spacing: 14) {
                    CommunityLibraryCover(entry: work.entry, cornerRadius: 4, placeholderFont: .headline).frame(width: 48)
                    VStack(alignment: .leading, spacing: 5) {
                        Text(work.entry.title).font(.headline).lineLimit(2)
                        Text("\(work.entry.sourceName) · \(work.copies.count) 话 · \(compactSizeLabel(size))")
                            .font(.subheadline).foregroundStyle(.secondary)
                    }
                    Spacer(minLength: 0)
                }.contentShape(Rectangle())
            }.buttonStyle(.plain)
            if let target = resumeTarget(for: continuation, in: work) {
                Button(target.caption, systemImage: "play.circle.fill") { openOffline(target.copy, allCopies: fullWork.copies) }
                    .labelStyle(.iconOnly).font(.title2).buttonStyle(.borderless)
            }
            Button("章节管理", systemImage: "ellipsis") { expandedWork = fullWork }
                .labelStyle(.iconOnly).buttonStyle(.borderless)
        }
    }

    private func headerBar(cleanableCount: Int) -> some View {
        ShioriPageHeader(title: "下载") {
            ShioriCircleIconButton(
                systemImage: "magnifyingglass",
                isActive: showsSearchField || !query.isEmpty,
                accessibilityLabel: "搜索已下载作品"
            ) {
                withAnimation(.snappy(duration: 0.22)) {
                    if showsSearchField {
                        isSearchFocused = false
                        MobileKeyboard.dismiss()
                        query = ""
                        showsSearchField = false
                    } else {
                        showsSearchField = true
                        isSearchFocused = true
                    }
                }
            }

            ShioriCircleIconButton(
                systemImage: "sparkles",
                isActive: false,
                accessibilityLabel: "清理已读下载"
            ) {
                showsCleanupSheet = true
            }
            .disabled(cleanableCount == 0)
            .opacity(cleanableCount == 0 ? 0.45 : 1)

            if downloads.showsResume {
                ShioriCircleIconButton(
                    systemImage: "play.fill",
                    isActive: true,
                    accessibilityLabel: "继续下载队列"
                ) {
                    downloads.resume()
                }
            } else if let active = downloads.active {
                ShioriCircleIconButton(
                    systemImage: "pause.fill",
                    isActive: false,
                    accessibilityLabel: "取消当前下载"
                ) {
                    downloads.cancel(active.item.id)
                }
                .disabled(active.isCancelling)
            }
        }
    }

    private func smartPillStrip(unreadCount: Int, cleanableCount: Int) -> some View {
        ScrollView(.horizontal, showsIndicators: false) {
            HStack(spacing: 8) {
                ShioriSmartPill(
                    title: "全部离线 \(downloads.entries.count)",
                    isSelected: filter == .all
                ) {
                    withAnimation(.snappy(duration: 0.2)) { filter = .all }
                }

                if hasQueueActivity || filter == .queue {
                    ShioriSmartPill(
                        title: queueItemCount > 0 ? "下载中 \(queueItemCount)" : "下载队列 \(downloads.failures.count)",
                        isSelected: filter == .queue,
                        style: .alertDot
                    ) {
                        withAnimation(.snappy(duration: 0.2)) { filter = .queue }
                    }
                }

                ShioriSmartPill(
                    title: "未读 \(unreadCount)",
                    isSelected: filter == .unread
                ) {
                    withAnimation(.snappy(duration: 0.2)) { filter = .unread }
                }

                ShioriSmartPill(
                    title: "已读可清 \(cleanableCount)",
                    isSelected: filter == .cleanable
                ) {
                    withAnimation(.snappy(duration: 0.2)) { filter = .cleanable }
                }
            }
            .padding(.horizontal, 16)
        }
    }

    @ViewBuilder
    private var errorBanners: some View {
        if let storageError = downloads.storageError {
            Text(storageError)
                .font(.footnote)
                .foregroundStyle(.red)
                .frame(maxWidth: .infinity, alignment: .leading)
                .padding(12)
                .shioriCardTray(cornerRadius: 14)
        }
        if let queueError = downloads.queueError {
            Text(queueError)
                .font(.footnote)
                .foregroundStyle(.red)
                .frame(maxWidth: .infinity, alignment: .leading)
                .padding(12)
                .shioriCardTray(cornerRadius: 14)
        }
    }

    private func bentoDashboardRow(
        totalSize: CommunityDownloadStorage.Size,
        cleanableCount: Int,
        cleanableSize: CommunityDownloadStorage.Size
    ) -> some View {
        let totalBytes = max(Double(totalSize.bytes), 1)
        let cleanableBytes = min(max(Double(cleanableSize.bytes), 0), totalBytes)
        let unreadRatio = downloads.entries.isEmpty ? 0.0 : max(0.08, min(1.0, (totalBytes - cleanableBytes) / totalBytes))

        return HStack(spacing: 12) {
            // Left Bento Card: Storage & Read Cleanup
            VStack(alignment: .leading, spacing: 10) {
                Text("本地占用")
                    .font(.caption.weight(.medium))
                    .foregroundStyle(.secondary)

                Text(compactSizeLabel(totalSize))
                    .font(.system(size: 22, weight: .bold, design: .rounded))
                    .monospacedDigit()
                    .foregroundStyle(.primary)
                    .lineLimit(1)
                    .minimumScaleFactor(0.75)

                GeometryReader { proxy in
                    ZStack(alignment: .leading) {
                        Capsule()
                            .fill(Color.secondary.opacity(0.16))
                        if !downloads.entries.isEmpty {
                            Capsule()
                                .fill(Color.accentColor)
                                .frame(width: max(8, proxy.size.width * unreadRatio))
                        }
                    }
                }
                .frame(height: 6)

                Spacer(minLength: 2)

                if cleanableCount > 0 {
                    Button {
                        showsCleanupSheet = true
                    } label: {
                        ShioriTagPill(
                            text: "清理已读 \(compactSizeLabel(cleanableSize)) ›",
                            tone: .amber
                        )
                    }
                    .buttonStyle(.plain)
                } else {
                    ShioriTagPill(
                        text: downloads.entries.isEmpty ? "尚无离线缓存" : "无可清理已读",
                        tone: .slate
                    )
                }
            }
            .padding(14)
            .frame(maxWidth: .infinity, minHeight: 138, alignment: .topLeading)
            .shioriCardTray(cornerRadius: 18)

            // Right Bento Card: Active Transfer / Queue Health
            rightTransferBentoCard
                .frame(maxWidth: .infinity, minHeight: 138, alignment: .topLeading)
                .shioriCardTray(cornerRadius: 18)
        }
    }

    @ViewBuilder
    private var rightTransferBentoCard: some View {
        if let active = downloads.active {
            let total = active.totalPages ?? 0
            let progress = total > 0 ? min(max(Double(active.savedPages) / Double(total), 0), 1) : nil

            VStack(alignment: .leading, spacing: 8) {
                HStack(alignment: .top) {
                    CommunityMangaCover(
                        cover: active.item.cover,
                        cornerRadius: 7,
                        placeholderFont: .caption,
                        workID: active.item.id.manga
                    )
                    .frame(width: 36, height: 52)

                    Spacer(minLength: 6)

                    circularProgressRing(progress: progress)
                }

                VStack(alignment: .leading, spacing: 2) {
                    Text(active.item.mangaTitle)
                        .font(.subheadline.weight(.bold))
                        .lineLimit(1)
                    Text(total > 0 ? "\(active.item.chapterTitle) (\(active.savedPages)/\(total)页)" : active.item.chapterTitle)
                        .font(.caption2)
                        .foregroundStyle(.secondary)
                        .monospacedDigit()
                        .lineLimit(1)
                }

                Spacer(minLength: 0)

                ShioriTagPill(
                    text: "队列剩 \(queueItemCount) 话",
                    tone: .crimson
                )
            }
            .padding(14)
        } else if downloads.showsResume {
            VStack(alignment: .leading, spacing: 8) {
                HStack {
                    ZStack {
                        Circle()
                            .fill(ShioriTheme.softCrimsonFill(for: colorScheme))
                            .frame(width: 36, height: 36)
                        Image(systemName: "pause.circle.fill")
                            .font(.system(size: 18))
                            .foregroundStyle(Color.accentColor)
                    }
                    Spacer()
                }

                Text("下载已暂停")
                    .font(.subheadline.weight(.bold))
                Text(downloads.pauseReason ?? "点击下方按钮继续未完成的下载。")
                    .font(.caption2)
                    .foregroundStyle(.secondary)
                    .lineLimit(2)

                Spacer(minLength: 0)

                Button {
                    downloads.resume()
                } label: {
                    ShioriTagPill(text: "▶ 继续下载队列", tone: .crimson)
                }
                .buttonStyle(.plain)
            }
            .padding(14)
        } else if !downloads.failures.isEmpty {
            VStack(alignment: .leading, spacing: 8) {
                ZStack {
                    Circle()
                        .fill(Color.orange.opacity(0.15))
                        .frame(width: 36, height: 36)
                    Image(systemName: "exclamationmark.arrow.trianglehead.counterclockwise.rotate.90")
                        .font(.system(size: 16, weight: .semibold))
                        .foregroundStyle(.orange)
                }

                Text("\(downloads.failures.count) 话下载失败")
                    .font(.subheadline.weight(.bold))
                Text("可重试失败章节")
                    .font(.caption2)
                    .foregroundStyle(.secondary)

                Spacer(minLength: 0)

                Button {
                    for failure in downloads.failures {
                        downloads.retry(failure.id)
                    }
                } label: {
                    ShioriTagPill(text: "全部重试 ›", tone: .crimson)
                }
                .buttonStyle(.plain)
            }
            .padding(14)
        } else {
            let workCount = CommunityDownloadWork.grouped(downloads.entries).count
            VStack(alignment: .leading, spacing: 8) {
                ZStack {
                    Circle()
                        .fill(ShioriPastelTone.teal.fill(for: colorScheme))
                        .frame(width: 36, height: 36)
                    Image(systemName: "checkmark.icloud")
                        .font(.system(size: 16, weight: .semibold))
                        .foregroundStyle(ShioriPastelTone.teal.foreground(for: colorScheme))
                }

                Text("队列空闲")
                    .font(.subheadline.weight(.bold))
                Text(workCount == 0 ? "在作品详情页可批量缓存" : "已缓存 \(workCount) 部作品")
                    .font(.caption2)
                    .foregroundStyle(.secondary)
                    .lineLimit(1)

                Spacer(minLength: 0)

                ShioriTagPill(
                    text: downloads.entries.isEmpty ? "离线随时畅读" : "离线副本就绪",
                    tone: .teal,
                    showDot: !downloads.entries.isEmpty
                )
            }
            .padding(14)
        }
    }

    private func circularProgressRing(progress: Double?) -> some View {
        ZStack {
            Circle()
                .stroke(Color.accentColor.opacity(0.16), lineWidth: 3.5)
            if let progress {
                Circle()
                    .trim(from: 0, to: progress)
                    .stroke(Color.accentColor, style: StrokeStyle(lineWidth: 3.5, lineCap: .round))
                    .rotationEffect(.degrees(-90))
                Text("\(Int((progress * 100).rounded()))%")
                    .font(.system(size: 10, weight: .bold, design: .rounded))
                    .monospacedDigit()
                    .foregroundStyle(Color.accentColor)
            } else {
                ProgressView()
                    .controlSize(.mini)
            }
        }
        .frame(width: 40, height: 40)
    }

    @ViewBuilder
    private var queueDetailTray: some View {
        if hasQueueActivity {
            VStack(alignment: .leading, spacing: 10) {
                HStack {
                    Text("传输队列明细")
                        .font(.subheadline.weight(.bold))
                    Spacer()
                    if let active = downloads.active {
                        Button("取消当前", role: .destructive) {
                            downloads.cancel(active.item.id)
                        }
                        .font(.caption.weight(.semibold))
                        .disabled(active.isCancelling)
                    }
                }

                ForEach(downloads.pending) { item in
                    Divider()
                    HStack(spacing: 10) {
                        VStack(alignment: .leading, spacing: 2) {
                            Text(item.mangaTitle)
                                .font(.footnote.weight(.semibold))
                                .lineLimit(1)
                            Text(item.chapterTitle)
                                .font(.caption2)
                                .foregroundStyle(.secondary)
                                .lineLimit(1)
                        }
                        Spacer()
                        Text("等待中")
                            .font(.caption2)
                            .foregroundStyle(.secondary)
                        Button {
                            downloads.cancel(item.id)
                        } label: {
                            Image(systemName: "xmark.circle.fill")
                                .foregroundStyle(.secondary)
                        }
                        .buttonStyle(.plain)
                        .accessibilityLabel("取消\(item.mangaTitle) \(item.chapterTitle)")
                    }
                }

                ForEach(downloads.failures) { failure in
                    Divider()
                    HStack(spacing: 10) {
                        VStack(alignment: .leading, spacing: 2) {
                            Text("\(failure.item.mangaTitle) · \(failure.item.chapterTitle)")
                                .font(.footnote.weight(.semibold))
                                .lineLimit(1)
                            Text(failure.reason)
                                .font(.caption2)
                                .foregroundStyle(.red)
                                .lineLimit(2)
                        }
                        Spacer()
                        Button("重试") {
                            downloads.retry(failure.id)
                        }
                        .font(.caption.weight(.bold))
                        .foregroundStyle(Color.accentColor)
                        .padding(.horizontal, 10)
                        .padding(.vertical, 5)
                        .background(Capsule().fill(ShioriTheme.softCrimsonFill(for: colorScheme)))
                        .buttonStyle(.plain)
                    }
                }
            }
            .padding(14)
            .shioriCardTray(cornerRadius: 18)
        }
    }

    private var emptyStateCard: some View {
        VStack(spacing: 10) {
            Image(systemName: "arrow.down.circle")
                .font(.system(size: 32))
                .foregroundStyle(.secondary)
            Text(downloads.entries.isEmpty ? "暂无离线章节" : (searchTerm.isEmpty ? "当前筛选下无离线章节" : "未找到匹配的下载"))
                .font(.subheadline.weight(.semibold))
            Text(downloads.entries.isEmpty ? "在作品详情页可下载单话或批量缓存全部未读章节。" : "切换顶部筛选胶囊或清除搜索关键词查看其他章节。")
                .font(.caption)
                .foregroundStyle(.secondary)
                .multilineTextAlignment(.center)
        }
        .frame(maxWidth: .infinity)
        .padding(.vertical, 32)
        .padding(.horizontal, 20)
        .shioriCardTray(cornerRadius: 18)
    }

    private func workTrayCard(_ work: CommunityDownloadWork, readDates: [String: Date]) -> some View {
        let fullWork = CommunityDownloadWork(id: work.id, copies: downloads.completed(for: work.id))
        let continuation = CommunityDownloadContinuation.make(
            work: fullWork,
            dates: readDates,
            history: history.entries,
            historyReadable: history.storageError == nil
        )
        let workSize = CommunityDownloadStorage.estimate(for: work.copies.map(\.folderID), in: sizes)
        let primaryTarget = resumeTarget(for: continuation, in: work)

        return VStack(alignment: .leading, spacing: 12) {
            HStack(alignment: .center, spacing: 12) {
                CommunityMangaCover(
                    cover: work.entry.cover,
                    cornerRadius: 10,
                    placeholderFont: .callout,
                    workID: work.id
                )
                .frame(width: 60, height: 90)

                VStack(alignment: .leading, spacing: 6) {
                    Text(work.entry.title)
                        .font(.headline)
                        .foregroundStyle(.primary)
                        .lineLimit(2)

                    HStack(spacing: 6) {
                        ShioriTagPill(
                            text: work.entry.sourceName,
                            tone: .forSource(id: work.entry.sourceID, name: work.entry.sourceName)
                        )
                        Text("\(work.copies.count) 话 · \(compactSizeLabel(workSize))")
                            .font(.caption)
                            .foregroundStyle(.secondary)
                            .monospacedDigit()
                            .lineLimit(1)
                    }

                    if let note = continuationNotice(continuation) {
                        Text(note)
                            .font(.caption2)
                            .foregroundStyle(.secondary)
                            .lineLimit(1)
                    }
                }
                .frame(maxWidth: .infinity, alignment: .leading)

                if let target = primaryTarget {
                    VStack(spacing: 4) {
                        ShioriQuickPlayButton(
                            size: 36,
                            accessibilityLabel: "离线续读\(work.entry.title)"
                        ) {
                            openOffline(target.copy, allCopies: fullWork.copies)
                        }
                        Text(target.caption)
                            .font(.system(size: 10, weight: .semibold))
                            .foregroundStyle(Color.accentColor)
                            .lineLimit(1)
                    }
                }
            }

            // Compact Horizontal Chapter Pill Strip (Concept C signature)
            ScrollView(.horizontal, showsIndicators: false) {
                HStack(spacing: 8) {
                    ForEach(work.copies.prefix(6), id: \.folderID) { copy in
                        chapterPill(copy, allCopies: fullWork.copies)
                    }

                    Button {
                        expandedWork = fullWork
                    } label: {
                        HStack(spacing: 3) {
                            Text("全部 \(fullWork.copies.count) 话")
                            Image(systemName: "chevron.right")
                                .font(.system(size: 9, weight: .bold))
                        }
                        .font(.caption.weight(.semibold))
                        .foregroundStyle(.secondary)
                        .padding(.horizontal, 11)
                        .frame(height: 30)
                        .background(
                            Capsule()
                                .fill(Color.primary.opacity(colorScheme == .dark ? 0.10 : 0.05))
                        )
                    }
                    .buttonStyle(.plain)
                }
            }
        }
        .padding(14)
        .shioriCardTray(cornerRadius: 18)
    }

    private func chapterPill(
        _ copy: CommunityChapterDownload,
        allCopies: [CommunityChapterDownload]
    ) -> some View {
        let isUnread = !copy.isRead
        return Button {
            openOffline(copy, allCopies: allCopies)
        } label: {
            HStack(spacing: 5) {
                if isUnread {
                    Circle()
                        .fill(Color.accentColor)
                        .frame(width: 6, height: 6)
                }
                Text(shortChapterTitle(copy.chapter.communityDisplayTitle))
                    .font(.caption.weight(isUnread ? .semibold : .regular))
                    .foregroundStyle(isUnread ? .primary : .secondary)
                    .lineLimit(1)
            }
            .padding(.horizontal, 11)
            .frame(height: 30)
            .background(
                Capsule()
                    .fill(
                        isUnread
                            ? (colorScheme == .dark ? Color.white.opacity(0.12) : Color.white)
                            : Color.primary.opacity(colorScheme == .dark ? 0.07 : 0.045)
                    )
            )
            .overlay(
                Capsule()
                    .strokeBorder(
                        isUnread ? ShioriTheme.cardBorder(for: colorScheme).opacity(1.6) : Color.clear,
                        lineWidth: 0.6
                    )
            )
        }
        .buttonStyle(.plain)
        .contextMenu {
            Button("离线阅读", systemImage: "play.fill") {
                openOffline(copy, allCopies: allCopies)
            }
            if let size = sizes[copy.folderID] {
                Text("占用 \(size.label)")
            }
            Button("删除离线副本", systemImage: "trash", role: .destructive) {
                deleteCopy(copy)
            }
        }
    }

    private func resumeTarget(
        for state: CommunityDownloadContinuation,
        in work: CommunityDownloadWork
    ) -> (copy: CommunityChapterDownload, caption: String)? {
        if case .ready(let copy) = state {
            return (copy, "续读")
        }
        if let firstUnread = work.copies.last(where: { !$0.isRead }) ?? work.copies.first {
            return (firstUnread, "打开")
        }
        return nil
    }

    private func continuationNotice(_ state: CommunityDownloadContinuation) -> String? {
        switch state {
        case .ready:
            nil
        case .missing(let title):
            "上次读到「\(title)」，该话未离线"
        case .positionCleared:
            "续读位置已清除，请点选下方章节"
        case .ambiguous:
            "存在多条同时阅读记录，请手动选话"
        case .historyUnavailable, .none:
            nil
        }
    }

    private func shortChapterTitle(_ full: String) -> String {
        let trimmed = full.trimmingCharacters(in: .whitespacesAndNewlines)
        if trimmed.count <= 12 { return trimmed }
        if let firstToken = trimmed.split(separator: " ").first, firstToken.count >= 2, firstToken.count <= 12 {
            return String(firstToken)
        }
        return String(trimmed.prefix(11)) + "…"
    }

    private func compactSizeLabel(_ size: CommunityDownloadStorage.Size) -> String {
        if size.isPartial && size.bytes == 0 { return "统计中" }
        if size.bytes <= 0 { return "0 MB" }
        return ByteCountFormatter.string(fromByteCount: size.bytes, countStyle: .file)
    }

    private func filteredWorks() -> [CommunityDownloadWork] {
        let cleanableIDs = Set(downloads.cleanableReadDownloads().map(\.folderID))
        let filteredEntries: [CommunityChapterDownload] = switch filter {
        case .all, .queue: downloads.entries
        case .unread: downloads.entries.filter { !$0.isRead }
        case .cleanable: downloads.entries.filter { cleanableIDs.contains($0.folderID) }
        }
        return CommunityDownloadWork.grouped(filteredEntries.filter {
            searchTerm.isEmpty || $0.manga.title.localizedStandardContains(searchTerm)
        })
    }

    private func openOffline(_ copy: CommunityChapterDownload, allCopies: [CommunityChapterDownload]) {
        do {
            let verified = try downloads.readableCopy(folderID: copy.folderID)
            readingLaunch = OfflineReaderLaunch(copy: verified, allCopies: allCopies)
        } catch {
            errorMessage = error.localizedDescription
        }
    }

    private func deleteCopy(_ copy: CommunityChapterDownload) {
        do {
            try downloads.deleteDownload(folderID: copy.folderID)
        } catch {
            errorMessage = error.localizedDescription
        }
    }

    private func measureStorage() async {
        let items: [CommunityDownloadStorage.Copy] = downloads.entries.compactMap { entry in
            guard let folder = try? CommunityDownloads.folder(for: entry.folderID) else { return nil }
            return .init(id: entry.folderID, folder: folder, pageExtensions: entry.pageKinds.map(\.rawValue))
        }
        let measured = await CommunityDownloadStorage.measure(items)
        guard !Task.isCancelled else { return }
        sizes = measured
    }

    private struct OfflineReaderLaunch: Identifiable {
        let id = UUID()
        let copy: CommunityChapterDownload
        let allCopies: [CommunityChapterDownload]
    }
}

private struct MobileOfflineWorkChaptersSheet: View {
    let workID: CommunityLibraryEntry.ID
    let sizes: [UUID: CommunityDownloadStorage.Size]
    let onOpenCopy: (CommunityChapterDownload, [CommunityChapterDownload]) -> Void
    let onDeleteCopy: (CommunityChapterDownload) -> Void

    @EnvironmentObject private var downloads: CommunityDownloads
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        let copies = downloads.completed(for: workID)
        let title = copies.first?.manga.title ?? "离线章节"

        NavigationStack {
            Group {
                if copies.isEmpty {
                    ContentUnavailableView("已无离线章节", systemImage: "arrow.down.circle")
                } else {
                    List {
                        ForEach(copies, id: \.folderID) { copy in
                            Button {
                                dismiss()
                                onOpenCopy(copy, copies)
                            } label: {
                                HStack {
                                    VStack(alignment: .leading, spacing: 3) {
                                        Text(copy.chapter.communityDisplayTitle)
                                            .font(.subheadline)
                                            .foregroundStyle(copy.isRead ? .secondary : .primary)
                                        HStack(spacing: 6) {
                                            Text(copy.isRead ? "已读" : "未读")
                                            if let size = sizes[copy.folderID] {
                                                Text("·")
                                                Text(size.label)
                                            }
                                        }
                                        .font(.caption)
                                        .foregroundStyle(.secondary)
                                    }
                                    Spacer()
                                    Image(systemName: "play.circle.fill")
                                        .font(.title3)
                                        .foregroundStyle(.tint)
                                }
                            }
                            .buttonStyle(.plain)
                            .swipeActions(edge: .trailing) {
                                Button("删除", role: .destructive) {
                                    onDeleteCopy(copy)
                                }
                            }
                        }
                    }
                    .listStyle(.insetGrouped)
                }
            }
            .navigationTitle(title)
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .confirmationAction) {
                    Button("完成") { dismiss() }
                }
            }
        }
    }
}

private struct MobileDownloadCleanupSheet: View {
    @Binding var sizes: [UUID: CommunityDownloadStorage.Size]
    let onFinish: (CommunityDownloads.CleanupReport) -> Void

    @EnvironmentObject private var downloads: CommunityDownloads
    @Environment(\.dismiss) private var dismiss
    @State private var selected: Set<UUID> = []
    @State private var isCleaning = false

    var body: some View {
        let candidates = downloads.cleanableReadDownloads()
        let allIDs = Set(candidates.map(\.folderID))
        let chosen = candidates.map(\.folderID).filter(selected.contains)
        let estimate = CommunityDownloadStorage.estimate(for: chosen, in: sizes)

        NavigationStack {
            Group {
                if candidates.isEmpty {
                    ContentUnavailableView(
                        "没有可清理的已读下载",
                        systemImage: "trash",
                        description: Text("正在阅读的副本和未读章节都会自动保留。")
                    )
                } else {
                    List {
                        Section {
                            Text("只删除勾选的已读章节离线文件，未读章节、书库、历史和阅读进度均会保留。")
                                .font(.footnote)
                                .foregroundStyle(.secondary)
                        }

                        ForEach(CommunityDownloadWork.grouped(candidates)) { work in
                            Section("\(work.entry.title) · \(work.entry.sourceName)") {
                                ForEach(work.copies, id: \.folderID) { copy in
                                    cleanupRow(copy)
                                }
                            }
                        }
                    }
                    .listStyle(.insetGrouped)
                }
            }
            .navigationTitle("清理已读下载")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("取消") { dismiss() }
                        .disabled(isCleaning)
                }
                ToolbarItem(placement: .topBarTrailing) {
                    if !candidates.isEmpty {
                        Button(allIDs.isSubset(of: selected) ? "取消全选" : "全选") {
                            if allIDs.isSubset(of: selected) {
                                selected.removeAll()
                            } else {
                                selected = allIDs
                            }
                        }
                        .disabled(isCleaning)
                    }
                }
            }
            .safeAreaInset(edge: .bottom) {
                if !candidates.isEmpty {
                    HStack {
                        if isCleaning {
                            ProgressView("正在清理…")
                        } else if !chosen.isEmpty {
                            Text("已选 \(chosen.count) 话 · 预计释放 \(estimate.label)")
                                .font(.footnote)
                                .foregroundStyle(.secondary)
                        } else {
                            Text("勾选要删除的已读副本")
                                .font(.footnote)
                                .foregroundStyle(.secondary)
                        }
                        Spacer()
                        Button("删除所选", role: .destructive) {
                            submit(chosen)
                        }
                        .buttonStyle(.borderedProminent)
                        .tint(.red)
                        .disabled(chosen.isEmpty || isCleaning)
                    }
                    .padding()
                    .background(.bar)
                }
            }
            .interactiveDismissDisabled(isCleaning)
            .onAppear {
                selected = allIDs
            }
        }
    }

    private func cleanupRow(_ copy: CommunityChapterDownload) -> some View {
        let isSelected = selected.contains(copy.folderID)
        let sizeText = sizes[copy.folderID]?.label ?? "统计中"
        return Button {
            toggle(copy.folderID)
        } label: {
            HStack {
                Image(systemName: isSelected ? "checkmark.circle.fill" : "circle")
                    .foregroundStyle(isSelected ? Color.accentColor : Color.secondary)
                Text(copy.chapter.communityDisplayTitle)
                    .foregroundStyle(.primary)
                Spacer()
                Text(sizeText)
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    .monospacedDigit()
            }
        }
        .buttonStyle(.plain)
    }

    private func toggle(_ id: UUID) {
        if selected.contains(id) {
            selected.remove(id)
        } else {
            selected.insert(id)
        }
    }

    private func submit(_ ids: [UUID]) {
        guard !isCleaning, !ids.isEmpty else { return }
        isCleaning = true
        Task {
            if let report = await downloads.deleteReadDownloads(ids) {
                onFinish(report)
                dismiss()
            }
            isCleaning = false
        }
    }
}
