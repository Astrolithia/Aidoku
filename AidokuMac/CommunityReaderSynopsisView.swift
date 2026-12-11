import AidokuMacRunner
import SwiftUI

struct CommunityReaderSynopsis: Identifiable {
    let id = UUID()
    let manga: AidokuMacRunner.Manga
    let origin: CommunityPageView.Origin

    var sourceName: String {
        switch origin {
        case .online(let loaded): loaded.source.name
        case .downloaded(let download): download.manga.sourceName
        case .local: "本地漫画"
        }
    }
}

/// History and downloads don't have an underlying work details page to return to.
struct CommunityReaderSynopsisView: View {
    let synopsis: CommunityReaderSynopsis

    @Environment(\.dismiss) private var dismiss
    @State private var updatedManga: AidokuMacRunner.Manga?
    @State private var isLoading = false

    private var manga: AidokuMacRunner.Manga { updatedManga ?? synopsis.manga }
    private var hasSynopsis: Bool { manga.description?.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty == false }

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack {
                Text("作品简介").font(.headline)
                Spacer()
                Button("完成") { dismiss() }
                    .keyboardShortcut(.cancelAction)
            }
            ScrollView {
                CommunityMangaDetailsHeader(manga: manga, sourceID: synopsis.origin.sourceID, sourceName: synopsis.sourceName)
                if isLoading {
                    ProgressView("正在载入简介…")
                } else if !hasSynopsis {
                    Text("没有可显示的简介。").foregroundStyle(.secondary)
                }
            }
        }
        .padding(16)
        .frame(width: 500, height: 390)
        .task {
            guard !hasSynopsis, case .online(let loaded) = synopsis.origin else { return }
            isLoading = true
            defer { isLoading = false }
            if let details = try? await loaded.source.getMangaUpdate(manga: manga, needsDetails: true, needsChapters: false),
               !Task.isCancelled {
                updatedManga = synopsis.manga.copy(from: details)
            }
        }
    }
}
