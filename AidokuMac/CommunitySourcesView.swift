import SwiftUI
import AidokuRunner

private struct CommunityCatalog: Decodable {
    let name: String
    let sources: [Entry]

    struct Entry: Decodable, Identifiable {
        let id: String
        let name: String
        let downloadURL: String
    }
}

struct CommunitySourcesView: View {
    @Environment(\.dismiss) private var dismiss
    @State private var catalog: CommunityCatalog?
    @State private var errorMessage: String?
    @State private var loadingID: String?
    @State private var probeMessage: String?
    @State private var loadedSource: LoadedCommunitySource?

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            HStack {
                Text(catalog?.name ?? "社区图源")
                    .font(.headline)
                Spacer()
                Button("关闭") { dismiss() }
            }

            if let loadedSource {
                Button("返回图源列表") { self.loadedSource = nil }
                CommunitySearchView(loaded: loadedSource)
            } else if let catalog {
                if let probeMessage {
                    Text(probeMessage).foregroundStyle(.red)
                }
                List(catalog.sources) { source in
                    let installed = CommunitySourceLoader.isInstalled(source.id)
                    let title = loadingID == source.id
                        ? "加载中…"
                        : (installed ? "打开" : "安装")
                    HStack {
                        Text(source.name)
                        Spacer()
                        Button(title) {
                            loadingID = source.id
                            probeMessage = nil
                            Task {
                                defer { loadingID = nil }
                                do {
                                    loadedSource = try await CommunitySourceLoader.load(
                                        downloadPath: source.downloadURL,
                                        sourceID: source.id
                                    )
                                } catch {
                                    probeMessage = "加载失败：\(error.localizedDescription)"
                                }
                            }
                        }
                        .disabled(loadingID != nil)
                    }
                }
            } else if let errorMessage {
                Text(errorMessage)
                    .foregroundStyle(.red)
            } else {
                ProgressView("正在加载图源列表…")
            }
        }
        .padding()
        .frame(minWidth: 440, minHeight: 380)
        .task { await loadCatalog() }
    }

    private func loadCatalog() async {
        let address = "https://aidoku-community.github.io"
            + "/sources/index.min.json"
        guard let url = URL(string: address) else { return }

        do {
            let (data, response) = try await URLSession.shared.data(from: url)
            guard let http = response as? HTTPURLResponse,
                  (200..<300).contains(http.statusCode) else {
                throw URLError(.badServerResponse)
            }

            catalog = try JSONDecoder().decode(
                CommunityCatalog.self,
                from: data
            )
        } catch {
            errorMessage = "加载图源列表失败：\(error.localizedDescription)"
        }
    }
}

private struct CommunitySearchView: View {
    let loaded: LoadedCommunitySource

    @State private var query = ""
    @State private var results: [AidokuRunner.Manga] = []
    @State private var status = "输入漫画标题开始搜索。"
    @State private var isSearching = false
    @State private var selectedManga: AidokuRunner.Manga?

    var body: some View {
        if let selectedManga {
            CommunityChaptersView(loaded: loaded, manga: selectedManga) {
                self.selectedManga = nil
            }
        } else {
            searchResults
        }
    }

    private var searchResults: some View {
        VStack(alignment: .leading, spacing: 8) {
            Text(loaded.source.name).font(.headline)

            HStack {
                TextField("漫画标题", text: $query)
                Button("搜索") {
                    Task { await search() }
                }
                .disabled(isSearching || query.isEmpty)
            }

            if !status.isEmpty {
                Text(status).foregroundStyle(.secondary)
            }

            List(results, id: \.key) { manga in
                Button(manga.title) {
                    selectedManga = manga
                }
            }
        }
    }

    private func search() async {
        let title = query.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !title.isEmpty, !isSearching else { return }

        isSearching = true
        status = "正在搜索…"
        results = []
        defer { isSearching = false }

        do {
            let page = try await loaded.source.getSearchMangaList(
                query: title,
                page: 1,
                filters: []
            )
            results = page.entries
            status = results.isEmpty ? "没找到匹配的漫画。" : ""
        } catch {
            status = "搜索失败：\(error.localizedDescription)"
        }
    }
}
