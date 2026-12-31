import AidokuMacRunner
import SwiftUI

struct CommunityHistoryView: View {
    var searchState: CommunityMacShelfState?

    @EnvironmentObject private var history: CommunityReadingHistory
    @EnvironmentObject private var downloads: CommunityDownloads
    @Environment(CommunityReaderPresentation.self) private var reader
    @State private var openingID: CommunityHistoryEntry.ID?
    @State private var openError: String?

    var body: some View {
        historyList
            .padding()
    }

    private struct HistoryDayGroup: Identifiable {
        let id: Date
        let title: String
        let entries: [CommunityHistoryEntry]
    }

    private func filteredWorks(_ works: [CommunityHistoryEntry]) -> [CommunityHistoryEntry] {
        let term = (searchState?.historySearchText ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
        guard !term.isEmpty else { return works }
        return works.filter {
            $0.manga.title.localizedCaseInsensitiveContains(term)
                || $0.chapterTitle.localizedCaseInsensitiveContains(term)
                || $0.manga.sourceName.localizedCaseInsensitiveContains(term)
        }
    }

    private func groupedByDay(_ entries: [CommunityHistoryEntry]) -> [HistoryDayGroup] {
        let calendar = Calendar.current
        var order: [Date] = []
        var buckets: [Date: [CommunityHistoryEntry]] = [:]
        for entry in entries {
            let day = calendar.startOfDay(for: entry.lastReadAt)
            if buckets[day] == nil { order.append(day) }
            buckets[day, default: []].append(entry)
        }
        return order.map { day in
            let title: String
            if calendar.isDateInToday(day) {
                title = "今天"
            } else if calendar.isDateInYesterday(day) {
                title = "昨天"
            } else {
                title = day.formatted(date: .abbreviated, time: .omitted)
            }
            return HistoryDayGroup(id: day, title: title, entries: buckets[day] ?? [])
        }
    }

    private var historyList: some View {
        let latestWorks = history.latestWorks
        let visibleWorks = filteredWorks(latestWorks)
        let groups = groupedByDay(visibleWorks)
        let term = (searchState?.historySearchText ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
        return VStack(alignment: .leading, spacing: 8) {
            if let error = openError ?? history.storageError {
                Text(error).foregroundStyle(.red)
            }

            if latestWorks.isEmpty {
                if history.storageError == nil {
                    ContentUnavailableView(
                        "没有阅读历史",
                        systemImage: "clock",
                        description: Text("开始阅读一话在线漫画，它就会出现在这里。")
                    )
                }
            } else if visibleWorks.isEmpty {
                ContentUnavailableView.search(text: term)
            } else {
                List {
                    ForEach(groups) { group in
                        Section {
                            ForEach(group.entries, id: \.manga.id) { entry in
                                historyRow(entry)
                            }
                        } header: {
                            Text(group.title)
                                .font(ShioriMacGlass.controlFont(weight: .semibold))
                                .foregroundStyle(.secondary)
                        }
                    }
                }
                .listStyle(.inset)
            }
        }
    }

    private func historyRow(_ entry: CommunityHistoryEntry) -> some View {
        HStack(spacing: 12) {
            Button {
                Task { await open(entry) }
            } label: {
                HStack(spacing: 12) {
                    CommunityLibraryCover(entry: entry.manga, isHistory: true, cornerRadius: 5, placeholderFont: .callout)
                        .frame(width: 40, height: 60)
                        .accessibilityHidden(true)
                    VStack(alignment: .leading, spacing: 4) {
                        Text(entry.manga.title)
                            .font(.system(size: 14, weight: .semibold))
                            .foregroundStyle(.primary)
                            .lineLimit(2)
                        HStack(spacing: 6) {
                            Text("\(entry.chapterTitle) · \(entry.manga.sourceName)")
                                .lineLimit(1)
                            Text("·")
                                .foregroundStyle(.tertiary)
                            Text(entry.lastReadAt.formatted(date: .omitted, time: .shortened))
                                .monospacedDigit()
                                .fixedSize()
                        }
                        .font(.system(size: 12.5))
                        .foregroundStyle(Color.primary.opacity(0.68))
                    }
                }
                .frame(maxWidth: .infinity, alignment: .leading)
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .disabled(openingID != nil)

            if openingID == entry.id {
                ProgressView().controlSize(.small)
            } else {
                Button {
                    Task { await open(entry) }
                } label: {
                    Label("继续阅读", systemImage: "play.fill")
                        .shioriMacGlassPill(.regular, horizontalPadding: 12)
                        .fixedSize(horizontal: true, vertical: false)
                }
                .buttonStyle(.plain)
                .disabled(openingID != nil)
            }
        }
        .padding(.vertical, 2)
        .contentShape(Rectangle())
        .contextMenu {
            Button(role: .destructive) {
                openError = nil
                history.removeWork(entry.manga.id)
            } label: {
                Label("从历史移除此作品", systemImage: "trash")
            }
            .disabled(openingID == entry.id)
        }
    }

    private func open(_ entry: CommunityHistoryEntry) async {
        guard openingID == nil else { return }
        openError = nil
        guard CommunityDownloadContinuation.canResume(entry, in: history) else {
            openError = "续读位置已清除或存在多条记录，请在作品详情中手动选话。"
            return
        }
        if let download = downloads.completed(for: entry.manga.id, chapterKey: entry.chapterKey) {
            do { _ = try downloads.readableCopy(folderID: download.folderID) }
            catch { openError = error.localizedDescription; return }
            reader.open(
                .downloaded(download), manga: entry.manga.manga, chapter: download.chapter,
                chapters: [download.chapter]
            )
            return
        }
        openingID = entry.id
        defer { openingID = nil }

        let sourceID = entry.manga.sourceID
        guard CommunitySourceLoader.isInstalled(sourceID) else {
            openError = "图源「\(entry.manga.sourceName)」未安装，请先到「浏览」安装。"
            return
        }

        do {
            let loaded = try await CommunitySourceLoader.openInstalled(sourceID)
            let manga = entry.manga.manga
            let update = try await loaded.source.getMangaUpdate(
                manga: manga,
                needsDetails: false,
                needsChapters: true
            )
            guard let chapters = update.chapters,
                  let chapter = chapters.first(where: { $0.key == entry.chapterKey }) else {
                openError = "图源不再提供这话。"
                return
            }
            guard !chapter.locked else {
                openError = "这话目前已锁定，暂时无法继续阅读。"
                return
            }

            guard !Task.isCancelled, CommunityDownloadContinuation.canResume(entry, in: history) else { return }
            reader.open(.online(loaded), manga: manga, chapter: chapter, chapters: chapters)
        } catch {
            openError = "打开历史章节失败：\(error.localizedDescription)"
        }
    }
}
