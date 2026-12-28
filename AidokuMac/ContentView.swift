import SwiftUI

extension Notification.Name {
    static let shioriOpenSettings = Notification.Name("com.astrolithia.AidokuMac.openSettings")
}

struct ContentView: View {
    private enum Destination: String {
        case library
        case browse
        case search
        case history
        case vocabulary
        case downloads
        case opds
        case komga
        case kavita
        case suwayomi
        case settings

        var title: String {
            switch self {
            case .library: "书库"
            case .browse: "浏览"
            case .search: "搜索"
            case .history: "历史"
            case .vocabulary: "生词与笔记"
            case .downloads: "下载"
            case .opds: "OPDS"
            case .komga: "Komga"
            case .kavita: "Kavita"
            case .suwayomi: "Suwayomi"
            case .settings: "设置"
            }
        }

        var icon: String {
            switch self {
            case .library: "books.vertical"
            case .browse: "globe"
            case .search: "magnifyingglass"
            case .history: "clock"
            case .vocabulary: "text.book.closed"
            case .downloads: "arrow.down.circle"
            case .opds: "externaldrive.connected.to.line.below"
            case .komga: "server.rack"
            case .kavita: "books.vertical.fill"
            case .suwayomi: "book.pages"
            case .settings: "gearshape"
            }
        }
    }

    @ObservedObject private var sync = WebDAVSync.shared
    @State private var selection: Destination? = .library
    @State private var shelfScope = CommunityLibraryView.ShelfScope.community
    @State private var reader = CommunityReaderPresentation()
    @State private var opdsWorkspace = OPDSWorkspace()
    @State private var globalSearchNavigation = CommunityGlobalSearchNavigation()
    @State private var synopsis: CommunityReaderSynopsis?

    var body: some View {
        let isReading = reader.session != nil
        ZStack {
            // Keep the original route and list positions, but never put the reader inside the split view.
            mainNavigation
                .opacity(isReading ? 0 : 1)
                .allowsHitTesting(!isReading)
                .accessibilityHidden(isReading)
                .disabled(isReading)

            if let session = reader.session {
                CommunityImmersiveReader(session: session, onClose: reader.close) {
                    reader.close()
                    if !session.openedFromDetails {
                        synopsis = CommunityReaderSynopsis(manga: session.manga, origin: session.origin)
                    }
                }
                .id(session.id)
            }
        }
        // Hide the navigation's toolbar items, not the title bar with the native window buttons.
        .toolbarVisibility(isReading ? .hidden : .automatic, for: .automatic)
        .environment(reader)
        .environment(globalSearchNavigation)
        .onChange(of: globalSearchNavigation.pending?.id) { _, id in
            if id != nil { selection = .search }
        }
        .onReceive(NotificationCenter.default.publisher(for: .shioriOpenSettings)) { _ in
            if reader.session != nil { reader.close() }
            selection = .settings
        }
        .frame(minWidth: 660, minHeight: 440)
        .onDisappear {
            reader.close()
            opdsWorkspace.close()
        }
        .sheet(item: $synopsis) { CommunityReaderSynopsisView(synopsis: $0) }
    }

    private var mainNavigation: some View {
        NavigationSplitView {
            List(selection: $selection) {
                Section("资料库") {
                    sidebarRow(.library)
                    sidebarRow(.history)
                    sidebarRow(.vocabulary)
                    sidebarRow(.downloads)
                }
                Section("来源") {
                    sidebarRow(.browse)
                    sidebarRow(.search)
                    sidebarRow(.opds)
                    sidebarRow(.komga)
                    sidebarRow(.kavita)
                    sidebarRow(.suwayomi)
                }
                Section("应用") {
                    sidebarRow(.settings, badge: sync.preview == nil ? 0 : 1)
                }
            }
            .listStyle(.sidebar)
            .scrollEdgeEffectStyle(.soft, for: .top)
            .navigationTitle(CommunityAppIdentity.displayName)
            .navigationSplitViewColumnWidth(min: 150, ideal: 180, max: 250)
        } detail: {
            switch selection ?? .library {
            case .library:
                CommunityLibraryView(scope: $shelfScope)
            case .browse:
                CommunitySourcesView()
            case .search:
                CommunityGlobalSearchView()
            case .history:
                CommunityHistoryView()
            case .vocabulary:
                CommunityVocabularyView()
            case .downloads:
                CommunityDownloadsView()
            case .komga:
                NavigationStack { ReadingServerView(service: .komga) }
            case .kavita:
                NavigationStack { ReadingServerView(service: .kavita) }
            case .suwayomi:
                NavigationStack { ReadingServerView(service: .suwayomi) }
            case .opds:
                OPDSServersView(workspace: opdsWorkspace) {
                    shelfScope = .local
                    selection = .library
                }
            case .settings:
                CommunityReadingSettingsView { selection = .downloads }
            }
        }
    }

    private func sidebarRow(_ destination: Destination, badge: Int = 0) -> some View {
        Label(destination.title, systemImage: destination.icon)
            .badge(badge)
            .tag(destination)
    }
}
