import AidokuMacRunner
import AppKit
import Combine
import SwiftUI

struct CommunityDownloadsView: View {
    private enum Filter: String, CaseIterable {
        case all, unread
        var title: String { self == .all ? "全部已下载" : "仅未读章节" }
    }

    private struct StorageRequest: Equatable {
        let folders: [UUID]
        let revision: Int
    }

    private struct ReadingRequest: Equatable {
        let works: Set<CommunityLibraryEntry.ID>
        let revision: Int
    }

    @EnvironmentObject private var downloads: CommunityDownloads
    @EnvironmentObject private var history: CommunityReadingHistory
    @Environment(CommunityReaderPresentation.self) private var reader
    @Environment(ShioriMacMenuRouter.self) private var menuRouter
    @State private var searchText = ""
    @State private var filter = Filter.all
    @State private var expandedWorks: Set<CommunityLibraryEntry.ID> = []
    @State private var deletionCandidate: CommunityChapterDownload?
    @State private var deletionError: String?
    @State private var cleanupScope: CommunityDownloadCleanupView.Scope?
    @State private var cleanupReport: CommunityDownloads.CleanupReport?
    @State private var sizes: [UUID: CommunityDownloadStorage.Size] = [:]
    @State private var storageRevision = 0
    @State private var isMeasuring = false
    @State private var measurementID: UUID?
    @State private var progressRevision = 0
    @State private var readingDates: [CommunityLibraryEntry.ID: [String: Date]] = [:]

    var body: some View {
        let folders = downloads.entries.map(\.folderID)
        let works = Set(downloads.entries.map { $0.manga.id })
        downloadsList
            .padding()
            .navigationTitle("下载")
            .searchable(text: $searchText, placement: .toolbar, prompt: "搜索下载作品")
            .toolbar {
                ToolbarItem(placement: .primaryAction) {
                    Picker("已下载筛选", selection: $filter) {
                        ForEach(Filter.allCases, id: \.self) { Text($0.title).tag($0) }
                    }
                    .pickerStyle(.menu)
                    .help("只筛选已下载章节，不改变正在下载、排队或失败的任务")
                }
                ToolbarItem(placement: .primaryAction) {
                    Button("刷新占用", systemImage: "arrow.clockwise") { storageRevision &+= 1 }
                        .labelStyle(.iconOnly)
                        .disabled(isMeasuring)
                }
                ToolbarItem(placement: .primaryAction) {
                    Button("清理已读…", systemImage: "trash") { startCleanup() }
                        .disabled(downloads.entries.isEmpty || downloads.isCleaningReadDownloads)
                        .help("选择已读章节，预览并清理其离线副本；不受未读筛选影响")
                }
            }
            .task(id: StorageRequest(folders: folders, revision: storageRevision)) { await measureCopies() }
            .task(id: ReadingRequest(works: works, revision: progressRevision)) {
                guard !Task.isCancelled else { return }
                readingDates = CommunityChapterProgress.lastReadDates(for: works)
            }
            .onReceive(NotificationCenter.default.publisher(for: UserDefaults.didChangeNotification, object: UserDefaults.standard)
                .debounce(for: .milliseconds(180), scheduler: RunLoop.main)) { _ in progressRevision &+= 1 }
            .onReceive(NotificationCenter.default.publisher(for: NSApplication.didBecomeActiveNotification)) { _ in
                storageRevision &+= 1
                progressRevision &+= 1
            }
            .onChange(of: menuRouter.pendingRefreshDownloads, initial: true) { _, _ in
                if menuRouter.consumeRefreshDownloads(), !isMeasuring {
                    storageRevision &+= 1
                }
            }
            .onChange(of: menuRouter.pendingCleanReadDownloads, initial: true) { _, _ in
                if menuRouter.consumeCleanReadDownloads(),
                   !downloads.entries.isEmpty,
                   !downloads.isCleaningReadDownloads {
                    startCleanup()
                }
            }
            .sheet(item: $cleanupScope) { scope in
                CommunityDownloadCleanupView(scope: scope, sizes: $sizes) {
                    cleanupReport = $0
                    storageRevision &+= 1
                }
            }
            .alert(
                "删除下载？",
                isPresented: Binding(get: { deletionCandidate != nil }, set: { if !$0 { deletionCandidate = nil } }),
                presenting: deletionCandidate
            ) { entry in
                Button("删除下载", role: .destructive) { delete(entry) }
                Button("取消", role: .cancel) { }
            } message: { entry in
                Text("将删除「\(entry.manga.title) · \(entry.chapter.communityDisplayTitle)」的离线文件。收藏、历史和阅读进度会保留。")
            }
    }

    private var keyword: String { searchText.trimmingCharacters(in: .whitespacesAndNewlines) }

    private func matches(_ title: String) -> Bool { keyword.isEmpty || title.localizedCaseInsensitiveContains(keyword) }

    private var matchingWorks: [CommunityDownloadWork] {
        CommunityDownloadWork.grouped(downloads.entries).filter { work in
            matches(work.entry.title) && (filter == .all || work.copies.contains { !$0.isRead })
        }
    }

    private var downloadsList: some View {
        let _ = progressRevision
        let works = matchingWorks
        let pending = downloads.pending.filter { matches($0.mangaTitle) }
        let failures = downloads.failures.filter { matches($0.item.mangaTitle) }
        return VStack(alignment: .leading, spacing: 8) {
            if let error = deletionError ?? downloads.storageError { Text(error).foregroundStyle(.red) }
            if let cleanupReport {
                Text(cleanupReport.message).foregroundStyle(.secondary)
                if let failure = cleanupReport.firstFailure { Text(failure).foregroundStyle(.red) }
            }
            if let error = downloads.queueError { Text(error).foregroundStyle(.red) }
            if downloads.showsResume {
                HStack {
                    if !downloads.pending.isEmpty { Text(downloads.pauseReason ?? "上次下载尚未完成，将从未完成的章节重新下载。").foregroundStyle(.secondary) }
                    Spacer()
                    Button(downloads.pending.isEmpty ? "重试保存队列" : "继续下载", action: downloads.resume)
                        .buttonStyle(.glassProminent)
                        .disabled(!downloads.canSchedule)
                }
            }
            storageSummary
            if downloads.active == nil && downloads.pending.isEmpty && downloads.failures.isEmpty && downloads.entries.isEmpty {
                ContentUnavailableView("还没有下载", systemImage: "arrow.down.circle",
                                       description: Text("在漫画详情的章节列表中下载一话，即可在这里离线阅读。"))
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
            } else {
                List {
                    // Keep the live download visible, even if the user is searching another work.
                    if let active = downloads.active {
                        Section("正在下载") { activeRow(active) }
                    }
                    if !pending.isEmpty {
                        Section("等待下载") {
                            ForEach(pending) { item in
                                HStack(spacing: 10) {
                                    CommunityMangaThumbnail(cover: item.cover)
                                    Text(itemTitle(item)).lineLimit(2)
                                    Spacer()
                                    Button("移出队列") { downloads.cancel(item.id) }
                                        .buttonStyle(.glass)
                                        .disabled(!downloads.canSchedule)
                                }
                            }
                        }
                    }
                    if !failures.isEmpty {
                        Section("下载失败") {
                            ForEach(failures) { failure in
                                HStack(spacing: 10) {
                                    CommunityMangaThumbnail(cover: failure.item.cover)
                                    VStack(alignment: .leading, spacing: 4) {
                                        Text(itemTitle(failure.item)).lineLimit(2)
                                        Text(failure.reason).font(.caption).foregroundStyle(.secondary)
                                    }
                                    Spacer()
                                    Button("重试", systemImage: "arrow.clockwise") { downloads.retry(failure.id) }
                                        .buttonStyle(.glass)
                                        .disabled(!downloads.canSchedule)
                                }
                            }
                        }
                    }
                    if !downloads.entries.isEmpty || !keyword.isEmpty || filter != .all {
                        Section(filter == .unread ? "已下载 · 未读章节" : "已下载") {
                            if works.isEmpty {
                                ContentUnavailableView {
                                    Label("没有符合条件的离线章节", systemImage: "magnifyingglass")
                                } description: {
                                    Text("试试其他作品标题，或清除搜索与未读筛选。")
                                } actions: {
                                    Button("清除搜索与筛选") { searchText = ""; filter = .all }
                                }
                            } else {
                                ForEach(works) { work in downloadedWork(work) }
                            }
                        }
                    }
                }
                .listStyle(.inset)
            }
        }
    }

    private var storageSummary: some View {
        let total = CommunityDownloadStorage.estimate(for: downloads.entries.map(\.folderID), in: sizes)
        let unread = downloads.entries.filter { !$0.isRead }.count
        let queuedCount = (downloads.active == nil ? 0 : 1) + downloads.pending.count
        return HStack(spacing: 8) {
            Text("队列 \(queuedCount.formatted()) · 已下载 \(Set(downloads.entries.map { $0.manga.id }).count.formatted()) 本（\(downloads.entries.count.formatted()) 话，未读 \(unread.formatted()) 话）")
            Spacer()
            if isMeasuring { ProgressView("统计占用…").controlSize(.small) }
            Text("离线占用 \(downloads.entries.isEmpty ? "0 KB" : total.label)").monospacedDigit()
        }
        .font(.system(size: 12.5))
        .foregroundStyle(Color.primary.opacity(0.68))
        .help("整个图源下载库的估算占用，不随搜索和筛选变化；不含 OPDS、本地书籍或排队中的部分文件。")
    }

    private func measureCopies() async {
        let token = UUID()
        measurementID = token
        isMeasuring = true
        defer { if measurementID == token { isMeasuring = false } }
        let entries = downloads.entries
        let keys = Set(entries.map(\.folderID))
        sizes = sizes.filter { keys.contains($0.key) }
        let requests = entries.compactMap { copy -> CommunityDownloadStorage.Copy? in
            guard let folder = try? CommunityDownloads.folder(for: copy.folderID) else { return nil }
            return .init(id: copy.folderID, folder: folder, pageExtensions: copy.pageKinds.map(\.rawValue))
        }
        let result = await CommunityDownloadStorage.measure(requests)
        guard !Task.isCancelled else { return }
        let live = Set(downloads.entries.map(\.folderID))
        sizes = result.filter { live.contains($0.key) }
    }

    private func startCleanup(work: CommunityLibraryEntry.ID? = nil) {
        deletionError = nil
        cleanupReport = nil
        // Search limits works for cleanup, but the unread toggle must not hide their cleanable chapters.
        let candidates = downloads.cleanableReadDownloads().filter { copy in
            if let work { return copy.manga.id == work }
            return matches(copy.manga.title)
        }
        cleanupScope = .init(folderIDs: Set(candidates.map(\.folderID)))
    }

    private func downloadedWork(_ work: CommunityDownloadWork) -> some View {
        let read = work.copies.filter(\.isRead).count
        let copies = work.copies.filter { filter == .all || !$0.isRead }
        let estimate = CommunityDownloadStorage.estimate(for: work.copies.map(\.folderID), in: sizes)
        return VStack(alignment: .leading, spacing: 8) {
            DisclosureGroup(isExpanded: expansion(for: work.id)) {
                ForEach(copies, id: \.folderID) { copy in downloadedRow(copy) }
            } label: {
                HStack(spacing: 10) {
                    CommunityMangaThumbnail(cover: work.entry.cover)
                    VStack(alignment: .leading, spacing: 4) {
                        Text(work.entry.title).lineLimit(2)
                        Text("\(work.entry.sourceName) · 共 \(work.copies.count.formatted()) 话 · 未读 \((work.copies.count - read).formatted()) 话")
                            .font(.caption).foregroundStyle(.secondary)
                    }
                    Spacer()
                    Text(estimate.label).font(.caption).monospacedDigit().foregroundStyle(.secondary)
                }
                .contextMenu {
                    Button("清理这部作品的已读下载…", systemImage: "trash") { startCleanup(work: work.id) }
                        .disabled(downloads.isCleaningReadDownloads)
                }
            }
            continuationControl(work)
                .padding(.leading, 16)
        }
        .padding(.vertical, 3)
    }

    private func expansion(for id: CommunityLibraryEntry.ID) -> Binding<Bool> {
        Binding { expandedWorks.contains(id) } set: {
            if $0 { expandedWorks.insert(id) } else { expandedWorks.remove(id) }
        }
    }

    @ViewBuilder
    private func continuationControl(_ work: CommunityDownloadWork) -> some View {
        let continuation = CommunityDownloadContinuation.make(work: work, dates: readingDates[work.id] ?? [:],
                                                              history: history.entries, historyReadable: history.storageError == nil)
        switch continuation {
        case .none:
            Text("尚无阅读位置，展开后选择章节").font(.caption).foregroundStyle(.secondary)
        case .ambiguous:
            Text("旧阅读记录无法确定上次章节，请展开选择。").font(.caption).foregroundStyle(.secondary)
        case .historyUnavailable:
            Text("无法读取历史，暂不能确认续读章节。").font(.caption).foregroundStyle(.secondary)
        case .missing(let title):
            Text("\(title)尚未完整下载，不会自动打开其他话。").font(.caption).foregroundStyle(.secondary)
        case .positionCleared(let title):
            Text("\(title)没有续读位置，请展开选择。").font(.caption).foregroundStyle(.secondary)
        case .ready(let copy):
            if sizes[copy.folderID]?.isPartial == true {
                Text("\(copy.chapter.communityDisplayTitle)的离线文件不完整或暂不可读，请重新下载或刷新占用。")
                    .font(.caption).foregroundStyle(.secondary)
            } else if filter == .unread, copy.isRead {
                Text("上次阅读的章节已读完，请展开选择未读话。").font(.caption).foregroundStyle(.secondary)
            } else {
                HStack(spacing: 8) {
                    Button(copy.isRead ? "打开上次章节" : "继续阅读", systemImage: "book") { resume(work, expected: copy) }
                        .buttonStyle(.glass)
                        .disabled(downloads.isCleaningReadDownloads)
                    Text(positionLabel(copy)).font(.caption).foregroundStyle(.secondary).lineLimit(2)
                }
            }
        }
    }

    private func positionLabel(_ copy: CommunityChapterDownload) -> String {
        if copy.pageKinds.allSatisfy({ $0 == .txt }) { return "\(copy.chapter.communityDisplayTitle) · 上次文字位置" }
        let progress = CommunityChapterProgress(sourceID: copy.manga.sourceID, mangaKey: copy.manga.mangaKey, chapterKey: copy.chapter.key)
        let page = progress.resumePageIndex(pageCount: copy.pageKinds.count, allowsImportedResume: copy.pageKinds.allSatisfy { $0 == .png })
        return "\(copy.chapter.communityDisplayTitle) · 第 \((page + 1).formatted()) 页"
    }

    private func resume(_ work: CommunityDownloadWork, expected: CommunityChapterDownload) {
        let copies = downloads.entries.filter { $0.manga.id == work.id }
        guard !copies.isEmpty else { deletionError = "这部作品已没有离线副本。"; return }
        let fresh = CommunityDownloadWork(id: work.id, copies: copies)
        let dates = CommunityChapterProgress.lastReadDates(for: [work.id])
        let continuation = CommunityDownloadContinuation.make(work: fresh, dates: dates[work.id] ?? [:],
                                                              history: history.entries, historyReadable: history.storageError == nil)
        guard case .ready(let copy) = continuation, copy.folderID == expected.folderID else {
            deletionError = "上次阅读或离线副本已变更，请确认后再打开。"
            progressRevision &+= 1
            return
        }
        open(copy)
    }

    private func open(_ entry: CommunityChapterDownload) {
        guard reader.session == nil else { return }
        deletionError = nil
        do {
            let copy = try downloads.readableCopy(folderID: entry.folderID)
            reader.open(.downloaded(copy), manga: copy.manga.manga, chapter: copy.chapter, chapters: [copy.chapter])
            if let session = reader.session { downloads.trackReader(session.id, folderID: copy.folderID) }
        } catch {
            deletionError = error.localizedDescription
            storageRevision &+= 1
        }
    }

    private func downloadedRow(_ entry: CommunityChapterDownload) -> some View {
        Button { open(entry) } label: {
            HStack {
                VStack(alignment: .leading, spacing: 4) {
                    Text(entry.chapter.communityDisplayTitle).lineLimit(2)
                    Text("\(entry.pageKinds.count.formatted()) 页 · \(entry.isRead ? "已读" : "未读")")
                        .font(.caption).foregroundStyle(.secondary)
                }
                Spacer()
                Text(sizes[entry.folderID]?.label ?? "大小待统计")
                    .font(.caption).monospacedDigit().foregroundStyle(.secondary)
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .disabled(downloads.isCleaningReadDownloads)
        .contextMenu {
            Button(role: .destructive) { deletionCandidate = entry } label: {
                Label("删除下载…", systemImage: "trash")
            }
            .disabled(downloads.isCleaningReadDownloads)
        }
    }

    private func delete(_ entry: CommunityChapterDownload) {
        deletionError = nil
        do {
            try downloads.deleteDownload(folderID: entry.folderID)
            storageRevision &+= 1
        } catch { deletionError = "删除下载失败：\(error.localizedDescription)" }
    }

    private func activeRow(_ active: CommunityDownloads.ActiveDownload) -> some View {
        HStack(alignment: .center, spacing: 10) {
            CommunityMangaThumbnail(cover: active.item.cover)
            VStack(alignment: .leading, spacing: 6) {
                Text(itemTitle(active.item)).lineLimit(2)
                if active.isCancelling {
                    ProgressView("正在取消…").controlSize(.small)
                } else if let total = active.totalPages {
                    ProgressView(value: Double(active.savedPages), total: Double(total)) {
                        Text("\(active.savedPages) / \(total) 页")
                    }
                } else { ProgressView("正在获取章节…").controlSize(.small) }
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            Button("取消下载") { downloads.cancel(active.item.id) }
                .buttonStyle(.glass)
                .disabled(active.isCancelling)
        }
    }

    private func itemTitle(_ item: CommunityDownloads.QueueItem) -> String { "\(item.mangaTitle) · \(item.chapterTitle)" }
}
