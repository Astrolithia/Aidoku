import Combine
import AidokuMacRunner
import SwiftUI

struct CommunityDownloadCleanupView: View {
    struct Scope: Identifiable {
        let id = UUID()
        let folderIDs: Set<UUID>
    }

    let scope: Scope
    @Binding var sizes: [UUID: CommunityDownloadStorage.Size]
    let onFinish: (CommunityDownloads.CleanupReport) -> Void
    @EnvironmentObject private var downloads: CommunityDownloads
    @Environment(\.dismiss) private var dismiss
    @State private var selected: Set<UUID> = []
    @State private var progressRevision = 0
    @State private var committing = false

    var body: some View {
        let _ = progressRevision
        let candidates = downloads.cleanableReadDownloads(in: scope.folderIDs)
        let ids = Set(candidates.map(\.folderID))
        let chosen = candidates.map(\.folderID).filter(selected.contains)
        VStack(alignment: .leading, spacing: 12) {
            HStack {
                Text("清理已读下载").font(.headline)
                Spacer()
                Button("全选") { selected = ids }
                    .disabled(ids.isSubset(of: selected))
                Button("取消全选") { selected.removeAll() }
                    .disabled(chosen.isEmpty)
            }
            Text("只删除勾选的已读章节离线文件，未读章节、书架、历史和阅读进度都会保留。")
                .font(.caption).foregroundStyle(.secondary)
            if candidates.isEmpty {
                ContentUnavailableView("没有可清理的已读下载", systemImage: "trash",
                                       description: Text("正在阅读的副本也不会被清理。"))
            } else {
                List {
                    ForEach(CommunityDownloadWork.grouped(candidates)) { work in
                        Section("\(work.entry.title) · \(work.entry.sourceName)") {
                            ForEach(work.copies, id: \.folderID) { copy in
                                Toggle(isOn: selection(copy.folderID)) {
                                    HStack {
                                        Text(copy.chapter.communityDisplayTitle)
                                        Spacer()
                                        Text(sizes[copy.folderID]?.label ?? "大小待统计")
                                            .monospacedDigit().foregroundStyle(.secondary)
                                    }
                                }
                                .toggleStyle(.checkbox)
                            }
                        }
                    }
                }
                .listStyle(.inset)
            }
            HStack {
                if committing {
                    ProgressView("正在清理…").controlSize(.small)
                } else if !chosen.isEmpty {
                    Text("已选 \(chosen.count.formatted()) 话，预计释放 \(CommunityDownloadStorage.estimate(for: chosen, in: sizes).label)")
                        .foregroundStyle(.secondary)
                }
                Spacer()
                Button("取消") { dismiss() }.keyboardShortcut(.cancelAction)
                Button("删除所选副本", role: .destructive) { submit(chosen) }
                    .disabled(chosen.isEmpty || downloads.isCleaningReadDownloads)
            }
        }
        .padding()
        .frame(minWidth: 480, minHeight: 355)
        .disabled(committing)
        .interactiveDismissDisabled(committing)
        .onChange(of: ids) { _, ids in selected.formIntersection(ids) }
        .onReceive(NotificationCenter.default.publisher(for: UserDefaults.didChangeNotification, object: UserDefaults.standard)
            .debounce(for: .milliseconds(180), scheduler: RunLoop.main)) { _ in progressRevision &+= 1 }
    }

    private func selection(_ id: UUID) -> Binding<Bool> {
        Binding { selected.contains(id) } set: {
            if $0 { selected.insert(id) } else { selected.remove(id) }
        }
    }

    private func submit(_ ids: [UUID]) {
        guard !committing, !ids.isEmpty else { return }
        committing = true
        Task {
            if let report = await downloads.deleteReadDownloads(ids) {
                onFinish(report)
                dismiss()
            }
            committing = false
        }
    }
}
