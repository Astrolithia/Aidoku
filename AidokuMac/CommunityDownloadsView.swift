import AidokuMacRunner
import Combine
import SwiftUI

struct CommunityDownloadsView: View {
    @EnvironmentObject private var downloads: CommunityDownloads
    @Environment(CommunityReaderPresentation.self) private var reader
    @State private var deletionCandidate: CommunityChapterDownload?
    @State private var deletionError: String?
    @State private var cleanupScope: CommunityDownloadCleanupView.Scope?
    @State private var cleanupReport: CommunityDownloads.CleanupReport?
    @State private var sizes: [UUID: CommunityDownloadStorage.Size] = [:]
    @State private var progressRevision = 0

    var body: some View {
        let _ = progressRevision
        let ids = downloads.entries.map(\.folderID)
        downloadsList
            .padding()
            .navigationTitle("下载")
            .toolbar {
                ToolbarItem(placement: .primaryAction) {
                    Button("清理已读…", systemImage: "trash") { startCleanup() }
                        .disabled(downloads.entries.isEmpty || downloads.isCleaningReadDownloads)
                        .help("选择已读章节，预览并清理其离线副本")
                }
            }
            .task(id: ids) { await measureCopies() }
            .onReceive(NotificationCenter.default.publisher(for: UserDefaults.didChangeNotification, object: UserDefaults.standard)
                .debounce(for: .milliseconds(180), scheduler: RunLoop.main)) { _ in progressRevision &+= 1 }
            .sheet(item: $cleanupScope) { scope in
                CommunityDownloadCleanupView(scope: scope, sizes: $sizes) { cleanupReport = $0 }
            }
            .alert(
                "删除下载？",
                isPresented: Binding(
                    get: { deletionCandidate != nil },
                    set: { if !$0 { deletionCandidate = nil } }
                ),
                presenting: deletionCandidate
            ) { entry in
                Button("删除下载", role: .destructive) { delete(entry) }
                Button("取消", role: .cancel) { }
            } message: { entry in
                Text("将删除「\(entry.manga.title) · \(entry.chapter.communityDisplayTitle)」的离线文件。收藏、历史和阅读进度会保留。")
            }
    }

    private var downloadsList: some View {
        VStack(alignment: .leading, spacing: 8) {
            if let error = deletionError ?? downloads.storageError {
                Text(error).foregroundStyle(.red)
            }
            if let cleanupReport {
                Text(cleanupReport.message).foregroundStyle(.secondary)
                if let failure = cleanupReport.firstFailure { Text(failure).foregroundStyle(.red) }
            }
            if let error = downloads.queueError {
                Text(error).foregroundStyle(.red)
            }
            if downloads.showsResume {
                HStack {
                    if !downloads.pending.isEmpty {
                        Text("下载队列已暂停。").foregroundStyle(.secondary)
                    }
                    Spacer()
                    Button(downloads.pending.isEmpty ? "重试保存队列" : "继续下载", action: downloads.resume)
                        .buttonStyle(.borderedProminent)
                        .disabled(!downloads.canSchedule)
                }
            }

            if downloads.active == nil && downloads.pending.isEmpty
                && downloads.failures.isEmpty && downloads.entries.isEmpty {
                ContentUnavailableView(
                    "还没有下载",
                    systemImage: "arrow.down.circle",
                    description: Text("在漫画详情的章节列表中下载一话，即可在这里离线阅读。")
                )
            } else {
                List {
                    if let active = downloads.active {
                        Section("正在下载") {
                            activeRow(active)
                        }
                    }
                    if !downloads.pending.isEmpty {
                        Section("等待下载") {
                            ForEach(downloads.pending) { item in
                                HStack(spacing: 10) {
                                    CommunityMangaThumbnail(cover: item.cover)
                                    Text(itemTitle(item)).lineLimit(2)
                                    Spacer()
                                    Button("移出队列") { downloads.cancel(item.id) }
                                        .buttonStyle(.bordered)
                                        .disabled(!downloads.canSchedule)
                                }
                            }
                        }
                    }
                    if !downloads.failures.isEmpty {
                        Section("下载失败") {
                            ForEach(downloads.failures) { failure in
                                HStack(spacing: 10) {
                                    CommunityMangaThumbnail(cover: failure.item.cover)
                                    VStack(alignment: .leading, spacing: 4) {
                                        Text(itemTitle(failure.item)).lineLimit(2)
                                        Text(failure.reason)
                                            .font(.caption)
                                            .foregroundStyle(.secondary)
                                    }
                                    Spacer()
                                    Button("重试", systemImage: "arrow.clockwise") {
                                        downloads.retry(failure.id)
                                    }
                                    .buttonStyle(.bordered)
                                    .disabled(!downloads.canSchedule)
                                }
                            }
                        }
                    }
                    if !downloads.entries.isEmpty {
                        Section("已下载") {
                            ForEach(CommunityDownloadWork.grouped(downloads.entries)) { work in
                                downloadedWork(work)
                            }
                        }
                    }
                }
                .listStyle(.inset)
            }
        }
    }

    private func measureCopies() async {
        let entries = downloads.entries
        let keys = Set(entries.map(\.folderID))
        sizes = sizes.filter { keys.contains($0.key) }
        let requests = entries.compactMap { copy -> CommunityDownloadStorage.Copy? in
            guard sizes[copy.folderID] == nil, let folder = try? CommunityDownloads.folder(for: copy.folderID) else { return nil }
            return .init(id: copy.folderID, folder: folder, pageExtensions: copy.pageKinds.map(\.rawValue))
        }
        guard !requests.isEmpty else { return }
        let result = await CommunityDownloadStorage.measure(requests)
        guard !Task.isCancelled else { return }
        sizes.merge(result) { _, new in new }
    }

    private func startCleanup(work: CommunityLibraryEntry.ID? = nil) {
        deletionError = nil
        cleanupReport = nil
        let candidates = downloads.cleanableReadDownloads().filter { work == nil || $0.manga.id == work }
        cleanupScope = .init(folderIDs: Set(candidates.map(\.folderID)))
    }

    private func downloadedWork(_ work: CommunityDownloadWork) -> some View {
        let read = work.copies.filter(\.isRead).count
        let estimate = CommunityDownloadStorage.estimate(for: work.copies.map(\.folderID), in: sizes)
        return DisclosureGroup {
            ForEach(work.copies, id: \.folderID) { copy in downloadedRow(copy) }
        } label: {
            HStack(spacing: 10) {
                CommunityMangaThumbnail(cover: work.entry.cover)
                VStack(alignment: .leading, spacing: 4) {
                    Text(work.entry.title).lineLimit(2)
                    Text("\(work.entry.sourceName) · \(work.copies.count.formatted()) 话 · 已读 \(read.formatted()) 话")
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
    }

    private func downloadedRow(_ entry: CommunityChapterDownload) -> some View {
        Button {
            reader.open(
                .downloaded(entry), manga: entry.manga.manga, chapter: entry.chapter,
                chapters: [entry.chapter]
            )
        } label: {
            HStack(spacing: 10) {
                VStack(alignment: .leading, spacing: 4) {
                    Text(entry.chapter.communityDisplayTitle).lineLimit(2)
                    Text("\(entry.pageKinds.count.formatted()) 页 · \(entry.isRead ? "已读" : "未读")")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .contextMenu {
            Button(role: .destructive) {
                deletionCandidate = entry
            } label: {
                Label("删除下载…", systemImage: "trash")
            }
            .disabled(downloads.isCleaningReadDownloads)
        }
    }

    private func delete(_ entry: CommunityChapterDownload) {
        deletionError = nil
        do {
            try downloads.deleteDownload(folderID: entry.folderID)
        } catch {
            deletionError = "删除下载失败：\(error.localizedDescription)"
        }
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
                } else {
                    ProgressView("正在获取章节…").controlSize(.small)
                }
            }
            .frame(maxWidth: .infinity, alignment: .leading)

            Button("取消下载") { downloads.cancel(active.item.id) }
                .buttonStyle(.bordered)
                .disabled(active.isCancelling)
        }
    }

    private func itemTitle(_ item: CommunityDownloads.QueueItem) -> String {
        "\(item.mangaTitle) · \(item.chapterTitle)"
    }
}
