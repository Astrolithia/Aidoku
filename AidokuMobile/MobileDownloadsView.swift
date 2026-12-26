import AidokuMacRunner
import SwiftUI

struct MobileDownloadsView: View {
    private enum Filter: String, CaseIterable {
        case all = "全部"
        case unread = "未读"
        case read = "已读"
    }

    @EnvironmentObject private var downloads: CommunityDownloads
    @EnvironmentObject private var history: CommunityReadingHistory

    @State private var filter: Filter = .all
    @State private var query = ""
    private var searchTerm: String { query.trimmingCharacters(in: .whitespacesAndNewlines) }
    @State private var sizes: [UUID: CommunityDownloadStorage.Size] = [:]
    @State private var showsCleanupSheet = false
    @State private var cleanupReportMessage: String?
    @State private var readingLaunch: OfflineReaderLaunch?
    @State private var errorMessage: String?
    @State private var progressRevision = 0

    var body: some View {
        let _ = progressRevision
        let works = filteredWorks()
        let readDates = CommunityChapterProgress.lastReadDates(for: Set(works.map(\.id)))
        let totalSize = CommunityDownloadStorage.estimate(for: downloads.entries.map(\.folderID), in: sizes)
        let cleanableCount = downloads.cleanableReadDownloads().count

        List {
            if let storageError = downloads.storageError {
                Section {
                    Text(storageError)
                        .font(.footnote)
                        .foregroundStyle(.red)
                }
            }

            if let queueError = downloads.queueError {
                Section {
                    Text(queueError)
                        .font(.footnote)
                        .foregroundStyle(.red)
                }
            }

            if downloads.showsResume || downloads.active != nil || !downloads.pending.isEmpty || !downloads.failures.isEmpty {
                queueSection
            }

            Section {
                HStack {
                    VStack(alignment: .leading, spacing: 4) {
                        Text("已离线 \(downloads.entries.count) 话")
                            .font(.headline)
                        Text("共占用 \(totalSize.label)")
                            .font(.footnote)
                            .foregroundStyle(.secondary)
                    }
                    Spacer()
                    if cleanableCount > 0 {
                        Button("清理已读（\(cleanableCount)）") {
                            showsCleanupSheet = true
                        }
                        .buttonStyle(.bordered)
                        .controlSize(.small)
                    }
                }
                .padding(.vertical, 2)

                Picker("离线筛选", selection: $filter) {
                    ForEach(Filter.allCases, id: \.self) { item in
                        Text(item.rawValue).tag(item)
                    }
                }
                .pickerStyle(.segmented)
                if !searchTerm.isEmpty || filter != .all {
                    Text("筛选仅影响已下载列表。已读清理会列出所有作品的候选章节。")
                        .font(.caption).foregroundStyle(.secondary)
                }
            }

            if works.isEmpty {
                Section {
                    ContentUnavailableView(
                        downloads.entries.isEmpty ? "暂无离线章节" : (searchTerm.isEmpty ? "当前筛选下无离线章节" : "未找到匹配的下载"),
                        systemImage: "arrow.down.circle",
                        description: Text(downloads.entries.isEmpty ? "在作品详情页可下载单个或全部未读章节。" : "清除搜索或切换筛选条件查看其他已下载章节。")
                    )
                }
            } else {
                ForEach(works) { work in
                    workSection(work, readDates: readDates[work.id] ?? [:])
                }
            }
        }
        .listStyle(.insetGrouped)
        .navigationTitle("下载")
        .searchable(text: $query, prompt: "搜索已下载的作品")
        .toolbar {
            ToolbarItem(placement: .topBarTrailing) {
                if cleanableCount > 0 {
                    Button {
                        showsCleanupSheet = true
                    } label: {
                        Image(systemName: "trash")
                    }
                    .accessibilityLabel("清理已读下载")
                }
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

    private var queueSection: some View {
        Section("下载队列") {
            if downloads.showsResume {
                Text(downloads.pauseReason ?? "上次下载尚未完成。继续后将从未完成的章节重新下载。")
                    .font(.footnote).foregroundStyle(.secondary)
                Button(downloads.pending.isEmpty ? "重试保存队列" : "继续下载", systemImage: "play.fill") {
                    downloads.resume()
                }
            }

            if let active = downloads.active {
                VStack(alignment: .leading, spacing: 6) {
                    HStack {
                        VStack(alignment: .leading, spacing: 2) {
                            Text(active.item.mangaTitle)
                                .font(.subheadline.weight(.semibold))
                                .lineLimit(1)
                            Text(active.item.chapterTitle)
                                .font(.caption)
                                .foregroundStyle(.secondary)
                                .lineLimit(1)
                        }
                        Spacer()
                        Button("取消", role: .destructive) {
                            downloads.cancel(active.item.id)
                        }
                        .font(.caption)
                        .disabled(active.isCancelling)
                    }
                    if let total = active.totalPages, total > 0 {
                        ProgressView(value: Double(active.savedPages), total: Double(total))
                        Text("已保存 \(active.savedPages) / \(total) 页")
                            .font(.caption2)
                            .foregroundStyle(.secondary)
                            .monospacedDigit()
                    } else {
                        ProgressView()
                    }
                }
                .padding(.vertical, 2)
            }

            ForEach(downloads.pending) { item in
                HStack {
                    VStack(alignment: .leading, spacing: 2) {
                        Text(item.mangaTitle)
                            .font(.subheadline)
                            .lineLimit(1)
                        Text(item.chapterTitle)
                            .font(.caption)
                            .foregroundStyle(.secondary)
                            .lineLimit(1)
                    }
                    Spacer()
                    Text("等待中")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }
                .swipeActions(edge: .trailing) {
                    Button("取消", role: .destructive) {
                        downloads.cancel(item.id)
                    }
                }
            }

            ForEach(downloads.failures) { failure in
                HStack {
                    VStack(alignment: .leading, spacing: 2) {
                        Text("\(failure.item.mangaTitle) · \(failure.item.chapterTitle)")
                            .font(.subheadline)
                            .lineLimit(1)
                        Text(failure.reason)
                            .font(.caption)
                            .foregroundStyle(.red)
                            .lineLimit(2)
                    }
                    Spacer()
                    Button("重试") {
                        downloads.retry(failure.id)
                    }
                    .buttonStyle(.bordered)
                    .controlSize(.small)
                }
            }
        }
    }

    private func workSection(_ work: CommunityDownloadWork, readDates: [String: Date]) -> some View {
        let fullWork = CommunityDownloadWork(id: work.id, copies: downloads.completed(for: work.id))
        let continuation = CommunityDownloadContinuation.make(
            work: fullWork,
            dates: readDates,
            history: history.entries,
            historyReadable: history.storageError == nil
        )
        let workSize = CommunityDownloadStorage.estimate(for: work.copies.map(\.folderID), in: sizes)

        return Section {
            HStack(spacing: 12) {
                CommunityMangaCover(
                    cover: work.entry.cover,
                    cornerRadius: 6,
                    placeholderFont: .callout,
                    workID: work.id
                )
                .frame(width: 44, height: 66)

                VStack(alignment: .leading, spacing: 4) {
                    Text(work.entry.title)
                        .font(.headline)
                        .lineLimit(2)
                    Text("\(work.entry.sourceName) · \(work.copies.count) 话 · \(workSize.label)")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }
                Spacer()
            }

            continuationRow(continuation, in: fullWork)

            ForEach(work.copies, id: \.folderID) { copy in
                Button {
                    openOffline(copy, allCopies: fullWork.copies)
                } label: {
                    HStack {
                        VStack(alignment: .leading, spacing: 2) {
                            Text(copy.chapter.communityDisplayTitle)
                                .font(.subheadline)
                                .foregroundStyle(copy.isRead ? .secondary : .primary)
                                .lineLimit(2)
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
                        Image(systemName: "play.circle")
                            .foregroundStyle(.tint)
                    }
                }
                .buttonStyle(.plain)
                .swipeActions(edge: .trailing) {
                    Button("删除", role: .destructive) {
                        deleteCopy(copy)
                    }
                }
            }
        }
    }

    @ViewBuilder
    private func continuationRow(_ state: CommunityDownloadContinuation, in work: CommunityDownloadWork) -> some View {
        switch state {
        case .ready(let copy):
            Button {
                openOffline(copy, allCopies: work.copies)
            } label: {
                Label("继续上次阅读：\(copy.chapter.communityDisplayTitle)", systemImage: "play.fill")
                    .font(.subheadline.weight(.semibold))
            }
        case .missing(let title):
            Label("上次读到「\(title)」，但该话未下载离线副本", systemImage: "info.circle")
                .font(.caption)
                .foregroundStyle(.secondary)
        case .positionCleared(let title):
            Label("「\(title)」的续读位置已清除，请手动选话", systemImage: "info.circle")
                .font(.caption)
                .foregroundStyle(.secondary)
        case .ambiguous:
            Label("检测到多条同时阅读记录，请手动选择要续读的章节", systemImage: "info.circle")
                .font(.caption)
                .foregroundStyle(.secondary)
        case .historyUnavailable, .none:
            EmptyView()
        }
    }

    private func filteredWorks() -> [CommunityDownloadWork] {
        let filteredEntries: [CommunityChapterDownload] = switch filter {
        case .all: downloads.entries
        case .unread: downloads.entries.filter { !$0.isRead }
        case .read: downloads.entries.filter(\.isRead)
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
