import SwiftUI

struct CommunityChapterSettings: View {
    @EnvironmentObject private var library: CommunityLibrary
    @EnvironmentObject private var updates: CommunityLibraryUpdates
    @Environment(\.scenePhase) private var scenePhase
    @ObservedObject var automation: CommunityChapterAutomation

    var body: some View {
        LabeledContent("自动检查新章") {
            Picker("自动检查新章", selection: Binding(get: { automation.mode }, set: {
                automation.setMode($0, library: library, updates: updates)
            })) {
                Text("关闭").tag(0)
                Text("仅启动时").tag(-1)
                ForEach([6, 12, 24], id: \.self) { Text("每 \($0) 小时").tag($0) }
            }
            .labelsHidden()
            .pickerStyle(.menu)
        }

        Toggle("新章通知", isOn: Binding(get: { automation.notifications }, set: { value in
            Task { await automation.setNotifications(value) }
        }))
        .disabled(automation.mode == 0 || automation.requesting)

        VStack(alignment: .leading, spacing: 4) {
            if automation.mode > 0 {
                if !updates.isRefreshing, let next = automation.nextCheck, next > .now {
                    Text("下次检查不早于 \(next.formatted(date: .abbreviated, time: .shortened))。")
                }
                #if os(iOS)
                Text("后台刷新由系统安排，强制退出后需重新打开。回到前台会补查。")
                #else
                Text("仅在 Shiori 运行时定期检查，退出后暂停，下次打开时补查。")
                #endif
                Text("每轮结束至少 30 分钟后，仅重试失败作品一次。")
            } else if automation.mode == -1 {
                Text("从下次启动起，每天最多自动检查一次。")
            }
            Text("首次检查只记录现有章节。仅自动检查发现新章时通知，不会下载或标为已读。")
            if let note = automation.schedulingNote { Text(note).foregroundStyle(.orange) }
            if let note = automation.notificationNote { Text(note).foregroundStyle(.orange) }
        }
        .font(.caption)
        .foregroundStyle(.secondary)
        .task(id: scenePhase) {
            if scenePhase == .active { await automation.checkPermission() }
        }
    }
}
