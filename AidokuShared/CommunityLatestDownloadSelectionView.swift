import AidokuMacRunner
import Combine
import SwiftUI

/// Confirms a specific chapter-check batch and the works visible when the sheet was opened.
struct CommunityLatestDownloadSelectionView: View {
    struct Scope: Identifiable {
        let id = UUID()
        let checkID: UUID
        let workIDs: [CommunityLibraryEntry.ID]
    }

    let scope: Scope
    let onQueued: (Int) -> Void

    @Environment(\.dismiss) private var dismiss
    @EnvironmentObject private var library: CommunityLibrary
    @EnvironmentObject private var updates: CommunityLibraryUpdates
    @EnvironmentObject private var downloads: CommunityDownloads
    @State private var selected: Set<CommunityLibraryEntry.ID> = []
    @State private var progressRevision = 0
    @State private var feedback: String?

    private var isCurrentBatch: Bool { updates.latestChapterCheckID == scope.checkID }

    var body: some View {
        let _ = progressRevision // Reading in another window can change the counts while this sheet is open.
        let rows = candidates()
        let eligible = Set(rows.map(\.id))
        let chosen = rows.filter { selected.contains($0.id) }
        let chapterCount = chosen.reduce(0) { $0 + $1.chapters.count }
        VStack(alignment: .leading, spacing: 12) {
#if os(iOS)
            Text("批量下载本次新章").font(.headline)
#endif
            HStack {
#if os(macOS)
                Text("批量下载本次新章").font(.headline)
                Spacer()
#endif
                Button("全选") { selected = eligible }
                    .keyboardShortcut("a", modifiers: .command)
                    .disabled(eligible.isSubset(of: selected))
                Button("取消全选") { selected.removeAll() }
                    .disabled(chosen.isEmpty)
            }
            Text("仅下载本次检查发现的未读新章，跳过已下载或已排队的章节。")
                .font(.caption)
                .foregroundStyle(.secondary)
            if !isCurrentBatch {
                ContentUnavailableView("本次检查已变更", systemImage: "arrow.clockwise",
                                       description: Text("请关闭后，从书库的本次更新重新打开。"))
            } else if !downloads.canSchedule {
                ContentUnavailableView("下载队列暂不可用", systemImage: "exclamationmark.circle",
                                       description: Text("请在「下载」中查看队列错误。"))
            } else if rows.isEmpty {
                ContentUnavailableView("没有可加入的未读新章", systemImage: "arrow.down.circle",
                                       description: Text("这些作品的新章可能已读、已下载、已排队，或原图源不可用。"))
            } else {
                List(rows) { row in
                    Toggle(isOn: selection(for: row.id)) {
                        HStack {
                            VStack(alignment: .leading, spacing: 2) {
                                Text(row.entry.title).lineLimit(2)
                                Text(row.entry.sourceName).font(.caption).foregroundStyle(.secondary)
                            }
                            Spacer()
                            Text("\(row.chapters.count.formatted()) 话")
                                .monospacedDigit()
                                .foregroundStyle(.secondary)
                        }
                    }
#if os(macOS)
                    .toggleStyle(.checkbox)
#endif
                }
                .listStyle(.inset)
            }
            if let feedback { Text(feedback).foregroundStyle(.secondary) }
            HStack {
                Text("已选 \(chosen.count.formatted()) 本 · \(chapterCount.formatted()) 话")
                    .foregroundStyle(.secondary)
                Spacer()
                Button("取消") { dismiss() }.keyboardShortcut(.cancelAction)
                Button("加入下载") { submit(chosen) }
                    .keyboardShortcut(.defaultAction)
                    .disabled(chosen.isEmpty || !downloads.canSchedule)
            }
        }
        .padding()
#if os(macOS)
        .frame(minWidth: 450, minHeight: 340)
#endif
        .onChange(of: eligible) { _, keys in selected.formIntersection(keys) }
        .onReceive(NotificationCenter.default.publisher(for: UserDefaults.didChangeNotification, object: UserDefaults.standard)
            .debounce(for: .milliseconds(180), scheduler: RunLoop.main)) { _ in progressRevision &+= 1 }
    }

    private func selection(for id: CommunityLibraryEntry.ID) -> Binding<Bool> {
        Binding { selected.contains(id) } set: { enabled in
            feedback = nil
            if enabled { selected.insert(id) } else { selected.remove(id) }
        }
    }

    private func candidates(approved: [CommunityLibraryEntry.ID: Set<String>]? = nil) -> [CommunityDownloads.Chapters] {
        guard isCurrentBatch, library.loadError == nil, downloads.canSchedule else { return [] }
        let entries = Dictionary(library.entries.map { ($0.id, $0) }, uniquingKeysWith: { first, _ in first })
        let blocked = downloads.scheduledIDs.union(downloads.entries.map(\.id))
        var installed: [String: Bool] = [:]
        var seen = Set<CommunityLibraryEntry.ID>()
        return scope.workIDs.compactMap { id in
            if let approved, approved[id] == nil { return nil }
            guard seen.insert(id).inserted, let entry = entries[id] else { return nil }
            let chapters = updates.latestReadableNewChapters(for: id)
            guard !chapters.isEmpty else { return nil }
            if installed[id.sourceID] == nil { installed[id.sourceID] = CommunitySourceLoader.isInstalled(id.sourceID) }
            guard installed[id.sourceID] == true else { return nil }
            let keys = approved?[id]
            let eligible = chapters.filter { chapter in
                (keys?.contains(chapter.key) ?? true)
                    && !blocked.contains(.init(manga: id, chapterKey: chapter.key))
                    && !CommunityChapterProgress(sourceID: id.sourceID, mangaKey: id.mangaKey, chapterKey: chapter.key).isCompleted
            }
            return eligible.isEmpty ? nil : .init(entry: entry, chapters: eligible)
        }
    }

    private func submit(_ chosen: [CommunityDownloads.Chapters]) {
        guard isCurrentBatch else { return }
        // Revalidate without suspension and never add chapters beyond those shown in the confirmation.
        let approved = Dictionary(uniqueKeysWithValues: chosen.map { ($0.id, Set($0.chapters.map(\.key))) })
        let live = candidates(approved: approved)
        guard !live.isEmpty else {
            feedback = "所选章节已没有可加入的项目。"
            return
        }
        guard let added = downloads.enqueue(live) else {
            feedback = downloads.queueError ?? "无法保存下载队列，请稍后重试。"
            return
        }
        guard added > 0 else {
            feedback = "所选章节已在下载队列或本地。"
            return
        }
        onQueued(added)
        dismiss()
    }
}
