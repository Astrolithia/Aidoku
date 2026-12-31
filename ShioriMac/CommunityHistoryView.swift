import AidokuMacRunner
import SwiftUI

@MainActor
private final class CommunityHistoryGroupCache {
    struct DayGroup: Identifiable {
        let id: Date
        let title: String
        let entries: [CommunityHistoryEntry]
    }

    private struct Key: Equatable {
        let revision: Int
        let todayStart: Date
        let filter: String
    }

    private var lastKey: Key?
    private var lastGroups: [DayGroup] = []

    func groups(for works: [CommunityHistoryEntry], revision: Int, filter: String) -> [DayGroup] {
        let calendar = Calendar.current
        let todayStart = calendar.startOfDay(for: Date())
        let key = Key(revision: revision, todayStart: todayStart, filter: filter)
        if lastKey == key { return lastGroups }

        let visible: [CommunityHistoryEntry]
        if filter.isEmpty {
            visible = works
        } else {
            visible = works.filter {
                $0.manga.title.localizedCaseInsensitiveContains(filter)
                    || $0.chapterTitle.localizedCaseInsensitiveContains(filter)
                    || $0.manga.sourceName.localizedCaseInsensitiveContains(filter)
            }
        }

        var order: [Date] = []
        var buckets: [Date: [CommunityHistoryEntry]] = [:]
        for entry in visible {
            let day = calendar.startOfDay(for: entry.lastReadAt)
            if buckets[day] == nil { order.append(day) }
            buckets[day, default: []].append(entry)
        }
        let grouped = order.map { day in
            let title: String
            if calendar.isDateInToday(day) {
                title = "今天"
            } else if calendar.isDateInYesterday(day) {
                title = "昨天"
            } else {
                title = day.formatted(date: .abbreviated, time: .omitted)
            }
            return DayGroup(id: day, title: title, entries: buckets[day] ?? [])
        }
        lastKey = key
        lastGroups = grouped
        return grouped
    }
}

struct CommunityHistoryView: View {
    var searchState: CommunityMacShelfState?

    @Environment(\.colorScheme) private var colorScheme
    @EnvironmentObject private var history: CommunityReadingHistory
    @EnvironmentObject private var downloads: CommunityDownloads
    @Environment(CommunityReaderPresentation.self) private var reader
    @State private var openingID: CommunityHistoryEntry.ID?
    @State private var openError: String?
    @State private var groupCache = CommunityHistoryGroupCache()

    var body: some View {
        historyList
    }

    private var historyList: some View {
        let latestWorks = history.latestWorks
        let term = (searchState?.historySearchText ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
        let groups = groupCache.groups(for: latestWorks, revision: history.revision, filter: term)
        return Group {
            if latestWorks.isEmpty {
                VStack(alignment: .leading, spacing: 8) {
                    HStack {
                        Spacer()
                        CommunityStatisticsButton()
                            .font(ShioriMacGlass.controlFont(weight: .medium))
                            .frame(minHeight: ShioriMacGlass.controlHeight)
                            .buttonStyle(.glass)
                    }
                    if let error = openError ?? history.storageError {
                        Text(error).foregroundStyle(.red)
                    }
                    if history.storageError == nil {
                        ContentUnavailableView(
                            "没有阅读历史",
                            systemImage: "clock",
                            description: Text("开始阅读一话在线漫画，它就会出现在这里。")
                        )
                        .frame(maxWidth: .infinity, maxHeight: .infinity)
                    }
                }
                .padding()
            } else if groups.isEmpty {
                ContentUnavailableView.search(text: term)
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
                    .padding()
            } else {
                ScrollView {
                    LazyVStack(alignment: .leading, spacing: 18) {
                        HStack(alignment: .center, spacing: 10) {
                            Text("最近阅读")
                                .font(.title2.weight(.bold))
                            ShioriMacGlassTag(text: "共 \(latestWorks.count.formatted()) 部", size: .regular)
                            Spacer()
                            CommunityStatisticsButton()
                                .font(ShioriMacGlass.controlFont(weight: .medium))
                                .frame(minHeight: ShioriMacGlass.controlHeight)
                                .buttonStyle(.glass)
                        }

                        if let error = openError ?? history.storageError {
                            Text(error).foregroundStyle(.red)
                        }
                        ForEach(groups) { group in
                            VStack(alignment: .leading, spacing: 8) {
                                Text(group.title)
                                    .font(ShioriMacGlass.controlFont(weight: .semibold))
                                    .foregroundStyle(.secondary)
                                    .padding(.horizontal, 4)

                                let lastID = group.entries.last?.manga.id
                                LazyVStack(alignment: .leading, spacing: 0) {
                                    ForEach(group.entries, id: \.manga.id) { entry in
                                        historyRow(entry)
                                            .padding(.horizontal, 12)
                                            .padding(.vertical, 8)
                                            .overlay(alignment: .bottom) {
                                                Divider()
                                                    .padding(.leading, 64)
                                                    .opacity(entry.manga.id == lastID ? 0 : 0.6)
                                            }
                                    }
                                }
                                .background(
                                    RoundedRectangle(cornerRadius: 12, style: .continuous)
                                        .fill(ShioriMacPalette.cardSurface(for: colorScheme))
                                )
                                .overlay {
                                    RoundedRectangle(cornerRadius: 12, style: .continuous)
                                        .strokeBorder(ShioriMacPalette.cardBorder(for: colorScheme), lineWidth: 0.5)
                                }
                            }
                        }
                    }
                    .padding(.horizontal, 24)
                    .padding(.vertical, 16)
                }
                .scrollEdgeEffectStyle(.soft, for: .top)
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .background(ShioriMacPalette.canvas(for: colorScheme))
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
