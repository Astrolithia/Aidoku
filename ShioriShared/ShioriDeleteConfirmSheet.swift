import SwiftUI

struct ShioriDeleteTarget: Identifiable, Equatable {
    enum Kind: Equatable {
        case book(bookID: String)
        case series(seriesID: String)
    }

    let id = UUID()
    let kind: Kind
    let title: String

    var isSeries: Bool {
        if case .series = kind { return true }
        return false
    }
}

struct ShioriDeleteConfirmSheet: View {
    let target: ShioriDeleteTarget
    let onConfirm: (_ deleteFile: Bool) -> Void

    @Environment(\.dismiss) private var dismiss
    @State private var deleteRemoteFile = false

    var body: some View {
        VStack(alignment: .leading, spacing: 16) {
            Label(
                target.isSeries ? "从云端书库删除整个系列" : "从云端书库删除此卷",
                systemImage: "trash"
            )
            .font(.title3.bold())
            .foregroundStyle(.red)

            Text(target.title)
                .font(.headline)
                .lineLimit(3)

            Text(target.isSeries
                 ? "将从 Shiori Server 移除该系列下的全部卷册，同时清除对应的云端阅读进度与书签。已下载到本机书架的离线副本不受影响。"
                 : "将从 Shiori Server 移除此卷，同时清除该卷的云端阅读进度与书签；若它是该系列最后一卷，空系列也会一并移除。已下载到本机书架的离线副本不受影响。")
                .foregroundStyle(.secondary)
                .fixedSize(horizontal: false, vertical: true)

            Toggle(isOn: $deleteRemoteFile) {
                VStack(alignment: .leading, spacing: 3) {
                    Text("同时删除 115 网盘 / OpenList 中的对应文件")
                    Text("默认关闭，仅删除 Shiori Server 书目记录。勾选后会请求服务端精确删除对应单文件（绝不删除文件夹），删除后不可恢复。")
                        .font(.footnote)
                        .foregroundStyle(.secondary)
                        .fixedSize(horizontal: false, vertical: true)
                }
            }
            .checkboxOrSwitchStyle()

            GlassEffectContainer(spacing: 8) {
                HStack(spacing: 8) {
                    Spacer()
                    Button("取消") { dismiss() }
                        .buttonStyle(.glass)
#if os(macOS)
                        .font(.callout)
                        .frame(height: 32)
#endif
                        .keyboardShortcut(.cancelAction)

                    Button(deleteRemoteFile ? "删除书目与 115 文件" : "仅删除书目", role: .destructive) {
                        let flag = deleteRemoteFile
                        dismiss()
                        onConfirm(flag)
                    }
                    .buttonStyle(.glassProminent)
                    .tint(.red)
#if os(macOS)
                    .font(.callout)
                    .frame(height: 32)
#endif
                }
            }
        }
#if os(macOS)
        .font(.callout)
        .padding(24)
        .frame(width: 480)
#else
        .padding(20)
        .presentationDetents([.medium])
#endif
    }
}

private extension View {
    @ViewBuilder
    func checkboxOrSwitchStyle() -> some View {
#if os(macOS)
        self.toggleStyle(.checkbox)
#else
        self.toggleStyle(.switch)
#endif
    }
}
