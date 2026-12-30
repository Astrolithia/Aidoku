import SwiftUI
import UniformTypeIdentifiers

extension Notification.Name {
    static let shioriOpenDownloads = Notification.Name("com.astrolithia.ShioriMac.openDownloads")
    static let shioriSelectDestination = Notification.Name("com.astrolithia.ShioriMac.selectDestination")
    static let shioriSelectShelfScope = Notification.Name("com.astrolithia.ShioriMac.selectShelfScope")
    static let shioriManageCategories = Notification.Name("com.astrolithia.ShioriMac.manageCategories")
}

@MainActor
@Observable
final class ShioriMacMenuRouter {
    private(set) var pendingLocalImport: UUID?
    private(set) var pendingInstallExtension: UUID?
    private(set) var pendingMihonExtensions: UUID?
    private(set) var pendingImportPackage: UUID?
    private(set) var pendingCustomIndexes: UUID?
    private(set) var pendingRefreshDownloads: UUID?
    private(set) var pendingCleanReadDownloads: UUID?

    func requestLocalImport() { pendingLocalImport = UUID() }
    func consumeLocalImport() -> Bool {
        guard pendingLocalImport != nil else { return false }
        pendingLocalImport = nil
        return true
    }

    func requestInstallExtension() { pendingInstallExtension = UUID() }
    func consumeInstallExtension() -> Bool {
        guard pendingInstallExtension != nil else { return false }
        pendingInstallExtension = nil
        return true
    }

    func requestMihonExtensions() { pendingMihonExtensions = UUID() }
    func consumeMihonExtensions() -> Bool {
        guard pendingMihonExtensions != nil else { return false }
        pendingMihonExtensions = nil
        return true
    }

    func requestImportPackage() { pendingImportPackage = UUID() }
    func consumeImportPackage() -> Bool {
        guard pendingImportPackage != nil else { return false }
        pendingImportPackage = nil
        return true
    }

    func requestCustomIndexes() { pendingCustomIndexes = UUID() }
    func consumeCustomIndexes() -> Bool {
        guard pendingCustomIndexes != nil else { return false }
        pendingCustomIndexes = nil
        return true
    }

    func requestRefreshDownloads() { pendingRefreshDownloads = UUID() }
    func consumeRefreshDownloads() -> Bool {
        guard pendingRefreshDownloads != nil else { return false }
        pendingRefreshDownloads = nil
        return true
    }

    func requestCleanReadDownloads() { pendingCleanReadDownloads = UUID() }
    func consumeCleanReadDownloads() -> Bool {
        guard pendingCleanReadDownloads != nil else { return false }
        pendingCleanReadDownloads = nil
        return true
    }
}

struct ShioriWindowMenuActions {
    let importLocalComic: () -> Void
    let importSourcePackage: () -> Void
    let showReadingStatistics: () -> Void
    let showSourceInstaller: () -> Void
    let showMihonExtensions: () -> Void
    let showCustomIndexes: () -> Void
    let refreshDownloadsStorage: () -> Void
    let cleanReadDownloads: () -> Void
}

struct ShioriOPDSMenuActions {
    let isWorking: Bool
    let refresh: () -> Void
    let showLibraryUpdates: (() -> Void)?
    let showIngest: (() -> Void)?
    let disconnect: () -> Void
}

private struct ShioriWindowMenuActionsKey: FocusedValueKey {
    typealias Value = ShioriWindowMenuActions
}

private struct ShioriOPDSMenuActionsKey: FocusedValueKey {
    typealias Value = ShioriOPDSMenuActions
}

extension FocusedValues {
    var shioriWindowMenuActions: ShioriWindowMenuActions? {
        get { self[ShioriWindowMenuActionsKey.self] }
        set { self[ShioriWindowMenuActionsKey.self] = newValue }
    }

    var shioriOPDSMenuActions: ShioriOPDSMenuActions? {
        get { self[ShioriOPDSMenuActionsKey.self] }
        set { self[ShioriOPDSMenuActionsKey.self] = newValue }
    }
}

struct ShioriMacMenuCommands: Commands {
    @ObservedObject var library: CommunityLibrary
    @ObservedObject var updates: CommunityLibraryUpdates
    @ObservedObject var downloads: CommunityDownloads
    @FocusedValue(\.shioriWindowMenuActions) private var windowActions
    @FocusedValue(\.shioriOPDSMenuActions) private var opdsActions

    var body: some Commands {
        CommandGroup(after: .newItem) {
            Button("添加本地漫画…") {
                windowActions?.importLocalComic()
            }
            .keyboardShortcut("o", modifiers: .command)
            .disabled(windowActions == nil)

            Button("导入 .aix 图源包…") {
                windowActions?.importSourcePackage()
            }
            .disabled(windowActions == nil)
        }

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
            .keyboardShortcut(opdsActions == nil ? KeyboardShortcut("r", modifiers: .command) : nil)
            .disabled(!updates.canRefresh || library.entries.isEmpty)

            Button("管理分类…") {
                select(.library)
                NotificationCenter.default.post(name: .shioriSelectShelfScope, object: CommunityLibraryView.ShelfScope.community)
                NotificationCenter.default.post(name: .shioriManageCategories, object: nil)
            }

            Divider()

            Button("阅读统计…") {
                windowActions?.showReadingStatistics()
            }
            .disabled(windowActions == nil)
        }

        CommandMenu("图源") {
            Button("安装扩展…") {
                windowActions?.showSourceInstaller()
            }
            .disabled(windowActions == nil)

            Button("Mihon 图源扩展…") {
                windowActions?.showMihonExtensions()
            }
            .disabled(windowActions == nil)

            Button("自定义图源索引…") {
                windowActions?.showCustomIndexes()
            }
            .disabled(windowActions == nil)

            Divider()

            Button("刷新 OPDS 目录") {
                opdsActions?.refresh()
            }
            .keyboardShortcut(opdsActions == nil ? nil : KeyboardShortcut("r", modifiers: .command))
            .disabled(opdsActions == nil || opdsActions?.isWorking == true)

            Button("OPDS 书库更新…") {
                opdsActions?.showLibraryUpdates?()
            }
            .disabled(opdsActions?.showLibraryUpdates == nil || opdsActions?.isWorking == true)

            Button("入库 CBZ / EPUB…") {
                opdsActions?.showIngest?()
            }
            .keyboardShortcut("i", modifiers: [.command, .shift])
            .disabled(opdsActions?.showIngest == nil || opdsActions?.isWorking == true)

            Button("安装 Finder 入库快速操作…") {
                _ = try? ShioriFinderQuickAction.installInteractively()
            }

            Button("断开 OPDS 连接") {
                opdsActions?.disconnect()
            }
            .disabled(opdsActions == nil)
        }

        CommandMenu("下载") {
            Button("刷新下载占用") {
                windowActions?.refreshDownloadsStorage()
            }
            .disabled(windowActions == nil)

            Button("清理已读…") {
                windowActions?.cleanReadDownloads()
            }
            .disabled(windowActions == nil || downloads.entries.isEmpty || downloads.isCleaningReadDownloads)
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
    @EnvironmentObject private var localShelf: LocalComicShelf
    @ObservedObject private var vocabularyStore = CommunityVocabularyStore.shared
    @ObservedObject private var sync = WebDAVSync.shared
    @Environment(\.openSettings) private var openSettings
    @State private var selection: Destination? = .library
    @State private var shelfScope = CommunityLibraryView.ShelfScope.community
    @State private var reader = CommunityReaderPresentation()
    @State private var opdsWorkspace = OPDSWorkspace()
    @State private var globalSearchNavigation = CommunityGlobalSearchNavigation()
    @State private var menuRouter = ShioriMacMenuRouter()
    private struct IncomingURLRequest: Identifiable {
        let id = UUID()
        let url: URL
    }

    @State private var synopsis: CommunityReaderSynopsis?
    @State private var showsReadingStatistics = false
    @State private var incomingBackup: IncomingURLRequest?
    @State private var incomingPackage: IncomingURLRequest?
    @State private var isDropTargeted = false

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
        .environment(menuRouter)
        .focusedSceneValue(\.shioriWindowMenuActions, windowMenuActions)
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
        .sheet(isPresented: $showsReadingStatistics) {
            CommunityReadingStatisticsView()
                .frame(minWidth: 500, idealWidth: 580, minHeight: 560, idealHeight: 740)
        }
        .sheet(item: $incomingBackup) { item in
            CommunityMacBackupRestoreView(initialURL: item.url)
        }
        .sheet(item: $incomingPackage) { item in
            SourcePackagePreview(url: item.url)
        }
        .onDrop(of: [.fileURL], isTargeted: $isDropTargeted) { providers in
            handleFileDrop(providers)
        }
        .overlay {
            if isDropTargeted && !isReading {
                RoundedRectangle(cornerRadius: 16, style: .continuous)
                    .strokeBorder(Color.accentColor, style: StrokeStyle(lineWidth: 2.5, dash: [8, 6]))
                    .padding(10)
                    .allowsHitTesting(false)
            }
        }
        .onOpenURL { url in
            handleIncomingURL(url)
        }
    }

    private func handleFileDrop(_ providers: [NSItemProvider]) -> Bool {
        let matching = providers.filter { $0.hasItemConformingToTypeIdentifier(UTType.fileURL.identifier) }
        guard !matching.isEmpty else { return false }
        for provider in matching {
            provider.loadItem(forTypeIdentifier: UTType.fileURL.identifier, options: nil) { item, _ in
                let resolved: URL? = if let data = item as? Data {
                    URL(dataRepresentation: data, relativeTo: nil)
                } else if let url = item as? URL {
                    url
                } else {
                    nil
                }
                guard let url = resolved else { return }
                Task { @MainActor in
                    handleIncomingURL(url)
                }
            }
        }
        return true
    }

    private func handleIncomingURL(_ url: URL) {
        guard let parsed = ShioriIncomingURL.parse(url) else { return }
        if reader.session != nil { reader.close() }
        switch parsed {
        case .backup(let fileURL):
            incomingBackup = IncomingURLRequest(url: fileURL)
        case .sourcePackage(let fileURL):
            selection = .browse
            incomingPackage = IncomingURLRequest(url: fileURL)
        case .localMedia(let fileURL):
            if opdsWorkspace.writableIngestSession != nil {
                selection = .opds
                opdsWorkspace.enqueueIngestURLs([fileURL])
                return
            }
            selection = .library
            shelfScope = .local
            Task { @MainActor in
                let access = fileURL.startAccessingSecurityScopedResource()
                defer { if access { fileURL.stopAccessingSecurityScopedResource() } }
                guard let files = try? await ShioriCBZInspection.discoverCandidateFiles(in: [fileURL]) else { return }
                for file in files where localShelf.entry(for: file) == nil {
                    if let doc = try? await LocalComicDocument.open(url: file) {
                        _ = try? localShelf.add(url: file, title: doc.title)
                    }
                }
            }
        case .deepLink(let link):
            switch link {
            case .library(let local):
                selection = .library
                shelfScope = local ? .local : .community
            case .history:
                selection = .history
            case .vocabulary:
                selection = .vocabulary
            case .downloads:
                selection = .downloads
            case .browse(let search):
                selection = .browse
                if let search {
                    globalSearchNavigation.open(search)
                }
            case .statistics:
                showsReadingStatistics = true
            case .settings:
                openSettings()
            case .opds:
                selection = .opds
            case .komga:
                selection = .komga
            case .kavita:
                selection = .kavita
            case .suwayomi:
                selection = .suwayomi
            }
        }
    }

    private var windowMenuActions: ShioriWindowMenuActions {
        ShioriWindowMenuActions(
            importLocalComic: {
                if reader.session != nil { reader.close() }
                selection = .library
                shelfScope = .local
                menuRouter.requestLocalImport()
            },
            importSourcePackage: {
                if reader.session != nil { reader.close() }
                selection = .browse
                menuRouter.requestImportPackage()
            },
            showReadingStatistics: {
                showsReadingStatistics = true
            },
            showSourceInstaller: {
                if reader.session != nil { reader.close() }
                selection = .browse
                menuRouter.requestInstallExtension()
            },
            showMihonExtensions: {
                if reader.session != nil { reader.close() }
                selection = .browse
                menuRouter.requestMihonExtensions()
            },
            showCustomIndexes: {
                if reader.session != nil { reader.close() }
                selection = .browse
                menuRouter.requestCustomIndexes()
            },
            refreshDownloadsStorage: {
                if reader.session != nil { reader.close() }
                selection = .downloads
                menuRouter.requestRefreshDownloads()
            },
            cleanReadDownloads: {
                if reader.session != nil { reader.close() }
                selection = .downloads
                menuRouter.requestCleanReadDownloads()
            }
        )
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
