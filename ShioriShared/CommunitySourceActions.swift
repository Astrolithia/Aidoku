import SwiftUI

/// Used by the Mac and iPhone context menus and the iPad source menu.
struct CommunitySourceActions: View {
    let source: InstalledCommunitySource
    let policy: CommunitySourcePolicy
    let requestDisable: () -> Void

    var body: some View {
        let pinned = policy.pinned.contains(source.id)
        let activeRating = policy.effectiveRating(for: source.id, defaultRating: source.defaultAdultRating)
        let hasOverride = policy.overrideRating(for: source.id) != nil

        Button(pinned ? "取消置顶" : "置顶图源", systemImage: pinned ? "pin.slash" : "pin") {
            CommunitySourcePolicy.apply(.pin(!pinned), to: source.id)
        }

        Menu("成人内容标记（\(activeRating.shortTitle)）", systemImage: activeRating.systemImage) {
            ForEach(CommunitySourceAdultRating.allCases) { rating in
                Button {
                    CommunitySourcePolicy.apply(.contentRating(rating), to: source.id)
                } label: {
                    if activeRating == rating {
                        Label(rating.title, systemImage: "checkmark")
                    } else {
                        Text(rating.title)
                    }
                }
            }
            if hasOverride {
                Divider()
                Button("恢复图源默认（\(source.defaultAdultRating.title)）") {
                    CommunitySourcePolicy.apply(.contentRating(nil), to: source.id)
                }
            }
        }

        if policy.disabled.contains(source.id) {
            Button("启用图源", systemImage: "play.circle") {
                CommunitySourcePolicy.apply(.disable(false), to: source.id)
            }
        } else {
            Button("停用图源…", systemImage: "pause.circle", action: requestDisable)
        }
    }
}

extension CommunityLibrary {
    func sourceImpact(_ id: String) -> String {
        guard loadError == nil else { return "暂时无法核对受影响的收藏。" }
        let affected = entries.filter { $0.sourceID == id }
        guard !affected.isEmpty else { return "此图源没有关联的收藏。" }
        let titles = affected.prefix(3).map { String($0.title.prefix(24)) }.joined(separator: "、")
        return "涉及 \(affected.count) 部收藏：\(titles)\(affected.count > 3 ? "等" : "")。"
    }
}

struct CommunityDisableSourceConfirmation: ViewModifier {
    @EnvironmentObject private var library: CommunityLibrary
    @Binding var candidate: InstalledCommunitySource?

    func body(content: Content) -> some View {
        content.alert("停用图源？", isPresented: Binding(get: { candidate != nil }, set: { if !$0 { candidate = nil } }),
                      presenting: candidate) { source in
            Button("取消", role: .cancel) {}
            Button("停用") {
                guard CommunitySourceLoader.isInstalled(source.id) else { return }
                CommunitySourcePolicy.apply(.disable(true), to: source.id)
            }
        } message: { source in
            Text("\(library.sourceImpact(source.id))\n本机将跳过「\(source.name)」的搜索和新章检查，无法新开在线阅读。排队中的下载可能失败，启用后可重试。已打开的页面和请求可能继续。插件、登录、进度和已有下载均保留。")
        }
    }
}
