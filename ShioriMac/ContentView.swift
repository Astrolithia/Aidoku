import SwiftUI

extension Notification.Name {
    static let shioriOpenDownloads = Notification.Name("com.astrolithia.ShioriMac.openDownloads")
    static let shioriSelectDestination = Notification.Name("com.astrolithia.ShioriMac.selectDestination")
    static let shioriSelectShelfScope = Notification.Name("com.astrolithia.ShioriMac.selectShelfScope")
    static let shioriManageCategories = Notification.Name("com.astrolithia.ShioriMac.manageCategories")
}

struct ShioriMacMenuCommands: Commands {
    @ObservedObject var library: CommunityLibrary
    @ObservedObject var updates: CommunityLibraryUpdates

    var body: some Commands {
        CommandMenu("前往") {
            Button("书库") { select(.library) }
                .keyboardShortcut("1", modifiers: .command)
            Button("历史") { select(.history) }
                .keyboardShortcut("2", modifiers: .command)
            Button("生词与笔记") { select(.vocabulary) }
                .keyboardShortcut("3", modifiers: .command)
            Button("下载") { select(.downloads) }
                .keyboardShortcut("4", modifiers: .command)
            Divider()
            Button("浏览图源") { select(.browse) }
                .keyboardShortcut("5", modifiers: .command)
            Button("OPDS") { select(.opds) }
            Button("Komga") { select(.komga) }
            Button("Kavita") { select(.kavita) }
            Button("Suwayomi") { select(.suwayomi) }
        }

        CommandMenu("书库") {
            Button("图源书库") {
                select(.library)
                NotificationCenter.default.post(name: .shioriSelectShelfScope, object: CommunityLibraryView.ShelfScope.community)
            }
            Button("本地书库") {
                select(.library)
                NotificationCenter.default.post(name: .shioriSelectShelfScope, object: CommunityLibraryView.ShelfScope.local)
            }
            Divider()
            Button("检查新章") {
                Task { await updates.refresh(library) }
            }
            .keyboardShortcut("r", modifiers: .command)
            .disabled(!updates.canRefresh || library.entries.isEmpty)

            Button("管理分类…") {
                select(.library)
                NotificationCenter.default.post(name: .shioriSelectShelfScope, object: CommunityLibraryView.ShelfScope.community)
                NotificationCenter.default.post(name: .shioriManageCategories, object: nil)
            }
        }
    }

    private func select(_ destination: ContentView.Destination) {
        NotificationCenter.default.post(name: .shioriSelectDestination, object: destination.rawValue)
    }
}

struct ContentView: View {
    enum Destination: String {
        case library
        case browse
        case history
        case vocabulary
        case downloads
        case opds
        case komga
        case kavita
        case suwayomi

        var title: String {
            switch self {
            case .library: "书库"
            case .browse: "浏览"
            case .history: "历史"
            case .vocabulary: "生词与笔记"
            case .downloads: "下载"
            case .opds: "OPDS"
            case .komga: "Komga"
            case .kavita: "Kavita"
            case .suwayomi: "Suwayomi"
            }
        }

        var icon: String {
            switch self {
            case .library: "books.vertical"
            case .browse: "globe"
            case .history: "clock"
            case .vocabulary: "text.book.closed"
            case .downloads: "arrow.down.circle"
            case .opds: "externaldrive.connected.to.line.below"
            case .komga: "server.rack"
            case .kavita: "books.vertical.fill"
            case .suwayomi: "book.pages"
            }
        }
    }

    @EnvironmentObject private var library: CommunityLibrary
    @ObservedObject private var vocabularyStore = CommunityVocabularyStore.shared
    @ObservedObject private var sync = WebDAVSync.shared
    @Environment(\.openSettings) private var openSettings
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
            if id != nil { selection = .browse }
        }
        .onReceive(NotificationCenter.default.publisher(for: .shioriOpenDownloads)) { _ in
            if reader.session != nil { reader.close() }
            selection = .downloads
        }
        .onReceive(NotificationCenter.default.publisher(for: .shioriSelectDestination)) { note in
            guard let raw = note.object as? String, let destination = Destination(rawValue: raw) else { return }
            if reader.session != nil { reader.close() }
            selection = destination
        }
        .onReceive(NotificationCenter.default.publisher(for: .shioriSelectShelfScope)) { note in
            if let scope = note.object as? CommunityLibraryView.ShelfScope {
                shelfScope = scope
            }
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
                    sidebarRow(.library, badge: library.entries.count)
                    sidebarRow(.history)
                    sidebarRow(.vocabulary, badge: vocabularyStore.book.entries.count)
                    sidebarRow(.downloads)
                }
                Section("来源") {
                    sidebarRow(.browse)
                    sidebarRow(.opds)
                    sidebarRow(.komga)
                    sidebarRow(.kavita)
                    sidebarRow(.suwayomi)
                }
            }
            .listStyle(.sidebar)
            .scrollEdgeEffectStyle(.soft, for: .top)
            .navigationSplitViewColumnWidth(min: 180, ideal: 214, max: 260)
            .toolbar {
                if sync.preview != nil {
                    ToolbarItem(placement: .automatic) {
                        Button {
                            openSettings()
                        } label: {
                            Label("有待处理的同步预览", systemImage: "arrow.triangle.2.circlepath.icloud.fill")
                        }
                        .help("打开设置查看待处理的 WebDAV 同步预览")
                    }
                }
            }
        } detail: {
            switch selection ?? .library {
            case .library:
                CommunityLibraryView(scope: $shelfScope)
            case .browse:
                CommunitySourcesView()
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
            }
        }
    }

    private func sidebarRow(_ destination: Destination, badge: Int = 0) -> some View {
        Label(destination.title, systemImage: destination.icon)
            .badge(badge)
            .tag(destination)
    }
}
