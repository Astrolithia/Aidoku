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
    @Environment(MobileTabCoordinator.self) private var tabCoordinator
    @Environment(MobileReaderPresentation.self) private var readerPresentation
    @EnvironmentObject private var downloads: CommunityDownloads
    @EnvironmentObject private var history: CommunityReadingHistory

    @State private var filter: SmartFilter = .all
    @State private var query = ""
    private var searchTerm: String { query.trimmingCharacters(in: .whitespacesAndNewlines) }

    @State private var sizes: [UUID: CommunityDownloadStorage.Size] = [:]
    @State private var showsCleanupSheet = false
    @State private var expandedWork: CommunityDownloadWork?
    @State private var cleanupReportMessage: String?
    @State private var pendingOfflineLaunch: OfflineReaderLaunch?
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

        downloadsList(
            works,
            readDates: readDates,
            totalSize: totalSize,
            cleanableCount: cleanableCount,
            cleanableSize: cleanableSize,
            unreadCount: unreadCount
        )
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
        .sheet(item: $expandedWork, onDismiss: {
            if let launch = pendingOfflineLaunch {
                pendingOfflineLaunch = nil
                presentOfflineLaunch(launch)
            }
        }) { work in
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

    private func downloadsList(
        _ works: [CommunityDownloadWork],
        readDates: [CommunityLibraryEntry.ID: [String: Date]],
        totalSize: CommunityDownloadStorage.Size,
        cleanableCount: Int,
        cleanableSize: CommunityDownloadStorage.Size,
        unreadCount: Int
    ) -> some View {
        VStack(spacing: 0) {
            ScrollView(.horizontal, showsIndicators: false) {
                GlassEffectContainer(spacing: 8) {
                    HStack(spacing: 8) {
                        ShioriSmartPill(title: "全部 \(downloads.entries.count)", isSelected: filter == .all) {
                            withAnimation(.snappy(duration: 0.2)) { filter = .all }
                        }
                        if hasQueueActivity {
                            ShioriSmartPill(title: "传输队列 \(queueItemCount)", isSelected: filter == .queue, style: .alertDot) {
                                withAnimation(.snappy(duration: 0.2)) { filter = .queue }
                            }
                        }
                        if unreadCount > 0 || filter == .unread {
                            ShioriSmartPill(title: "未读 \(unreadCount)", isSelected: filter == .unread) {
                                withAnimation(.snappy(duration: 0.2)) { filter = .unread }
                            }
                        }
                        if cleanableCount > 0 || filter == .cleanable {
                            ShioriSmartPill(title: "可清理 \(cleanableCount)", isSelected: filter == .cleanable) {
                                withAnimation(.snappy(duration: 0.2)) { filter = .cleanable }
                            }
                        }
                    }
                    .padding(.horizontal, 16)
                }
            }
            .padding(.vertical, 4)

            ScrollViewReader { scrollProxy in
                List {
                    Color.clear
                        .frame(height: 0)
                        .listRowInsets(EdgeInsets())
                        .listRowSeparator(.hidden)
                        .listRowBackground(Color.clear)
                        .id("shiori-downloads-top")
                    errorBanners
                    if hasQueueActivity { queueSection }
                    if filter != .queue {
                        Section {
                            if works.isEmpty {
                                ContentUnavailableView(
                                    downloads.entries.isEmpty ? "暂无离线章节" : "未找到匹配的下载",
                                    systemImage: "arrow.down.circle",
                                    description: Text(downloads.entries.isEmpty ? "在漫画详情页下载章节后，即可在这里离线阅读。" : "试试其他关键词或切换上方筛选。")
                                )
                            } else {
                                ForEach(works) { work in
                                    workRow(work, readDates: readDates[work.id] ?? [:])
                                }
                            }
                        } header: {
                            HStack {
                                Text(filter == .unread ? "未读章节" : filter == .cleanable ? "可清理已读" : "已下载")
                                Spacer()
                                Text("共 \(downloads.entries.count) 话 · \(compactSizeLabel(totalSize))")
                                    .monospacedDigit()
                            }
                        } footer: {
                            if cleanableCount > 0 {
                                Text("已读可清理 \(cleanableCount) 话 · 约 \(compactSizeLabel(cleanableSize))")
                            }
                        }
                    }
                }
                .listStyle(.insetGrouped)
                .scrollContentBackground(.hidden)
                .onChange(of: tabCoordinator.scrollToTopRevision[.downloads]) { _, _ in
                    guard !isPushedFromSettings else { return }
                    withAnimation(.easeOut(duration: 0.25)) {
                        scrollProxy.scrollTo("shiori-downloads-top", anchor: .top)
                    }
                }
            }
        }
        .background(ShioriTheme.canvas)
        .scrollDismissesKeyboard(.interactively)
        .mobileTapBlankToDismissKeyboard()
        .navigationTitle(isPushedFromSettings ? "离线与清理" : "下载")
        .navigationBarTitleDisplayMode(isPushedFromSettings ? .inline : .large)
        .searchable(text: $query, prompt: "搜索已下载的作品")
        .toolbar {
            ToolbarItemGroup(placement: .topBarTrailing) {
                Button("清理已读", systemImage: "trash") { showsCleanupSheet = true }
                    .disabled(cleanableCount == 0)
            }
        }
    }

    private var queueSection: some View {
        Section("传输队列") {
            if let active = downloads.active {
                HStack(spacing: 14) {
                    CommunityMangaCover(cover: active.item.cover, cornerRadius: 6, placeholderFont: .headline,
                                        workID: active.item.id.manga)
                        .frame(width: 48)
                    VStack(alignment: .leading, spacing: 6) {
                        Text(active.item.mangaTitle).font(.headline).lineLimit(2)
                        Text(active.item.chapterTitle).font(.subheadline).foregroundStyle(.secondary).lineLimit(1)
                        if let total = active.totalPages, total > 0 {
                            ProgressView(value: Double(min(active.savedPages, total)), total: Double(total))
                            Text("\(active.savedPages) / \(total) 页")
                                .font(.caption.monospacedDigit())
                                .foregroundStyle(.secondary)
                        } else {
                            ProgressView()
                        }
                    }
                    Spacer()
                    Button("取消下载", systemImage: "xmark.circle") { downloads.cancel(active.item.id) }
                        .labelStyle(.iconOnly)
                        .frame(minWidth: 44, minHeight: 44)
                        .disabled(active.isCancelling)
                }
            } else if downloads.showsResume {
                Button(downloads.pauseReason ?? "继续未完成的下载", systemImage: "play.circle") { downloads.resume() }
            }
            ForEach(downloads.pending) { item in
                HStack {
                    Text("\(item.mangaTitle) · \(item.chapterTitle)")
                        .lineLimit(2)
                    Spacer()
                    Button("取消下载", systemImage: "xmark.circle") { downloads.cancel(item.id) }
                        .labelStyle(.iconOnly)
                        .frame(minWidth: 44, minHeight: 44)
                }
            }
            ForEach(downloads.failures) { failure in
                HStack {
                    VStack(alignment: .leading, spacing: 2) {
                        Text("\(failure.item.mangaTitle) · \(failure.item.chapterTitle)")
                            .lineLimit(2)
                        Text(failure.reason)
                            .font(.footnote)
                            .foregroundStyle(.secondary)
                    }
                    Spacer()
                    Button("重试") { downloads.retry(failure.id) }
                        .buttonStyle(.glass)
                        .frame(minHeight: 44)
                }
            }
        }
    }

    private func workRow(_ work: CommunityDownloadWork, readDates: [String: Date]) -> some View {
        let fullWork = CommunityDownloadWork(id: work.id, copies: downloads.completed(for: work.id))
        let continuation = CommunityDownloadContinuation.make(
            work: fullWork, dates: readDates, history: history.entries, historyReadable: history.storageError == nil
        )
        let size = CommunityDownloadStorage.estimate(for: work.copies.map(\.folderID), in: sizes)
        return HStack(spacing: 12) {
            Button { expandedWork = fullWork } label: {
                HStack(spacing: 12) {
                    CommunityLibraryCover(entry: work.entry, cornerRadius: 6, placeholderFont: .headline)
                        .frame(width: 48)
                        .overlay { ShioriMobileBookSpineCrease() }
                        .clipShape(RoundedRectangle(cornerRadius: 6, style: .continuous))
                    VStack(alignment: .leading, spacing: 4) {
                        Text(work.entry.title)
                            .font(.headline)
                            .foregroundStyle(.primary)
                            .lineLimit(2)
                        Text("\(work.entry.sourceName) · \(work.copies.count) 话 · \(compactSizeLabel(size))")
                            .font(.footnote.monospacedDigit())
                            .foregroundStyle(.secondary)
                            .lineLimit(1)
                    }
                    Spacer(minLength: 0)
                }
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)

            if let target = resumeTarget(for: continuation, in: work) {
                ShioriQuickPlayButton(
                    size: 34,
                    accessibilityLabel: "离线\(target.caption)\(work.entry.title)"
                ) {
                    openOffline(target.copy, allCopies: fullWork.copies)
                }
            }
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
            let launch = OfflineReaderLaunch(copy: verified, allCopies: allCopies)
            if expandedWork != nil {
                pendingOfflineLaunch = launch
            } else {
                presentOfflineLaunch(launch)
            }
        } catch {
            errorMessage = error.localizedDescription
        }
    }

    private func presentOfflineLaunch(_ launch: OfflineReaderLaunch) {
        readerPresentation.open(
            origin: .downloaded(launch.copy),
            manga: launch.copy.manga.manga,
            initialChapter: launch.copy.chapter,
            chapters: launch.allCopies.map(\.chapter),
            originForChapter: { chapter in
                if let match = launch.allCopies.first(where: { $0.chapter.key == chapter.key }) {
                    return .downloaded(match)
                }
                return nil
            },
            onDismiss: {
                progressRevision &+= 1
            }
        )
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
                        .buttonStyle(.glassProminent)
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
