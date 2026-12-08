import SwiftUI

struct ContentView: View {
    private enum Destination: String {
        case library
        case browse
        case history
        case downloads
        case localReader
        case settings

        var title: String {
            switch self {
            case .library: "书库"
            case .browse: "浏览"
            case .history: "历史"
            case .downloads: "下载"
            case .localReader: "本地阅读"
            case .settings: "设置"
            }
        }

        var icon: String {
            switch self {
            case .library: "books.vertical"
            case .browse: "globe"
            case .history: "clock"
            case .downloads: "arrow.down.circle"
            case .localReader: "folder"
            case .settings: "gearshape"
            }
        }
    }

    @State private var selection: Destination? = .library
    @State private var localSession = LocalReaderView.Session()
    @State private var columnVisibility = NavigationSplitViewVisibility.automatic
    @State private var readerPresentation = CommunityReaderPresentationState()

    private var visibleColumns: Binding<NavigationSplitViewVisibility> {
        // Restore the previous, writable sidebar state when the reader closes.
        readerPresentation.isReading ? .constant(.detailOnly) : $columnVisibility
    }

    var body: some View {
        NavigationSplitView(columnVisibility: visibleColumns) {
            List(selection: $selection) {
                Section("资料库") {
                    sidebarRow(.library)
                    sidebarRow(.history)
                    sidebarRow(.downloads)
                }
                Section("来源") {
                    sidebarRow(.browse)
                    sidebarRow(.localReader)
                }
                Section("应用") {
                    sidebarRow(.settings)
                }
            }
            .listStyle(.sidebar)
            .scrollEdgeEffectStyle(.soft, for: .top)
            .navigationTitle("Aidoku")
            .navigationSplitViewColumnWidth(min: 150, ideal: 180, max: 250)
        } detail: {
            switch selection ?? .library {
            case .library:
                CommunityLibraryView()
            case .browse:
                CommunitySourcesView()
            case .history:
                CommunityHistoryView()
            case .downloads:
                CommunityDownloadsView()
            case .localReader:
                LocalReaderView(session: $localSession)
            case .settings:
                CommunityReadingSettingsView()
            }
        }
        .environment(readerPresentation)
        .frame(minWidth: 660, minHeight: 440)
    }

    private func sidebarRow(_ destination: Destination) -> some View {
        Label(destination.title, systemImage: destination.icon)
            .tag(destination)
    }
}
