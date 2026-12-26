import SwiftUI

struct CommunitySyncStatusRows: View {
    @ObservedObject private var sync = WebDAVSync.shared

    var body: some View {
        if let account = sync.account {
            if sync.preview != nil {
                Label("有同步变更待确认，请打开 WebDAV 同步查看。", systemImage: "exclamationmark.circle")
                    .foregroundStyle(.orange)
            }
            LabeledContent("上次成功同步", value: account.lastSync?.formatted(date: .abbreviated, time: .shortened) ?? "尚未同步")
        } else {
            Text("未连接 WebDAV").foregroundStyle(.secondary)
        }
    }
}

struct CommunityAboutSection: View {
    var body: some View {
        Section("关于 Shiori") {
            LabeledContent("版本（构建号）", value: CommunityAppIdentity.version)
            Link("项目主页与更新", destination: URL(string: "https://github.com/Astrolithia/Aidoku")!)
            DisclosureGroup("开源致谢与许可") {
                Text("Shiori（栞）基于 Aidoku 开发。感谢 Aidoku 及社区贡献者。应用代码采用 GPLv3 许可，原项目翻译另按 Apache 2.0 许可。")
                    .font(.callout).foregroundStyle(.secondary)
                Link("Aidoku 原项目", destination: URL(string: "https://github.com/Aidoku/Aidoku")!)
                Link("GNU GPL v3", destination: URL(string: "https://github.com/Astrolithia/Aidoku/blob/main/LICENSE")!)
                Link("Apache License 2.0", destination: URL(string: "https://www.apache.org/licenses/LICENSE-2.0")!)
            }
        }
    }
}
