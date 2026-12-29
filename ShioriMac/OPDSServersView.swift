import SwiftUI

struct OPDSServersView: View {
    let workspace: OPDSWorkspace
    let onShowLocalShelf: () -> Void
    @EnvironmentObject private var servers: OPDSServerStore

    var body: some View {
        let current = workspace.current
        OPDSView(session: current, workspace: workspace, onShowLocalShelf: onShowLocalShelf)
            .id(current.id)
            .onAppear { workspace.restorePreviousConnection(using: servers) }
            .toolbar {
                ToolbarItem(placement: .primaryAction) {
                    Menu {
                        Section("当前窗口的连接") {
                            ForEach(workspace.openSessions) { session in
                                Button { workspace.show(session) } label: {
                                    Label(session.displayName, systemImage: session === current ? "checkmark" : "externaldrive.connected.to.line.below")
                                }
                            }
                        }
                        let saved = servers.servers.filter { server in
                            !workspace.openSessions.contains(where: { $0.isUsing(server) })
                        }
                        if !saved.isEmpty {
                            Section("已保存的服务器") {
                                ForEach(saved) { server in
                                    Button(server.name) { workspace.selectServer(server) }
                                }
                            }
                        }
                        Button("新连接", systemImage: "plus", action: workspace.newConnection)
                    } label: {
                        Label(current.displayName, systemImage: "server.rack")
                            .lineLimit(1)
                    }
                    .help("切换 OPDS 服务器；其他连接和下载会继续")
                }
            }
    }
}
