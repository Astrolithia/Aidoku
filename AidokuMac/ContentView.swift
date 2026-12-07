import SwiftUI

struct ContentView: View {
    private enum Destination: String, CaseIterable, Identifiable {
        case library
        case browse
        case history
        case downloads
        case localReader

        var id: Self { self }

        var title: String {
            switch self {
            case .library: "书库"
            case .browse: "浏览"
            case .history: "历史"
            case .downloads: "下载"
            case .localReader: "本地阅读"
            }
        }

        var icon: String {
            switch self {
            case .library: "books.vertical"
            case .browse: "globe"
            case .history: "clock"
            case .downloads: "arrow.down.circle"
            case .localReader: "folder"
            }
        }
    }

    @State private var selection: Destination? = .library
    @State private var localSession = LocalReaderView.Session()

    var body: some View {
        NavigationSplitView {
            List(Destination.allCases, selection: $selection) { destination in
                Label(destination.title, systemImage: destination.icon)
                    .tag(destination)
            }
            .listStyle(.sidebar)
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
            }
        }
        .frame(minWidth: 660, minHeight: 440)
    }
}
