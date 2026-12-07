import SwiftUI

struct CommunityLibraryView: View {
    private struct Selection {
        let entry: CommunityLibraryEntry
        let loaded: LoadedCommunitySource
    }

    @EnvironmentObject private var library: CommunityLibrary
    @State private var selection: Selection?
    @State private var openingID: CommunityLibraryEntry.ID?
    @State private var errorMessage: String?

    private let coverColumns = [
        GridItem(.adaptive(minimum: 128, maximum: 184), spacing: 20, alignment: .top)
    ]

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            if let selection {
                CommunityChaptersView(
                    loaded: selection.loaded,
                    manga: selection.entry.manga,
                    backTitle: "返回书库"
                ) {
                    self.selection = nil
                }
            } else {
                libraryList
            }
        }
        .padding()
        .navigationTitle(selection?.entry.title ?? "书库")
    }

    private var libraryList: some View {
        VStack(alignment: .leading, spacing: 8) {
            if let errorMessage {
                Text(errorMessage).foregroundStyle(.red)
            }

            if let loadError = library.loadError {
                Text("读取书库失败：\(loadError.localizedDescription)")
                    .foregroundStyle(.red)
            } else if library.entries.isEmpty {
                ContentUnavailableView(
                    "书库还是空的",
                    systemImage: "books.vertical",
                    description: Text("在「浏览」中打开一本漫画，再点「加入书库」。")
                )
            } else {
                ScrollView {
                    LazyVGrid(columns: coverColumns, alignment: .leading, spacing: 24) {
                        ForEach(library.entries) { entry in
                            coverTile(entry)
                        }
                    }
                    .padding(.vertical, 6)
                }
            }
        }
    }

    private func coverTile(_ entry: CommunityLibraryEntry) -> some View {
        Button {
            Task { await open(entry) }
        } label: {
            VStack(alignment: .leading, spacing: 5) {
                CommunityLibraryCover(
                    cover: entry.cover,
                    isOpening: openingID == entry.id
                )
                .accessibilityHidden(true)

                Text(entry.title)
                    .font(.callout.weight(.medium))
                    .lineLimit(2, reservesSpace: true)
                Text(entry.sourceName)
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    .lineLimit(1)
            }
            .multilineTextAlignment(.leading)
            .frame(maxWidth: .infinity, alignment: .leading)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .disabled(openingID != nil)
        .help(entry.title)
        .contextMenu {
            Button(role: .destructive) {
                remove(entry)
            } label: {
                Label("移出书库", systemImage: "bookmark.slash")
            }
            .disabled(openingID != nil)
        }
    }

    private func open(_ entry: CommunityLibraryEntry) async {
        guard openingID == nil else { return }
        errorMessage = nil

        guard CommunitySourceLoader.isInstalled(entry.sourceID) else {
            errorMessage = "图源「\(entry.sourceName)」未安装，请先到社区图源安装。"
            return
        }

        openingID = entry.id
        defer { openingID = nil }
        do {
            let loaded = try await CommunitySourceLoader.openInstalled(entry.sourceID)
            selection = Selection(entry: entry, loaded: loaded)
        } catch {
            errorMessage = "打开漫画失败：\(error.localizedDescription)"
        }
    }

    private func remove(_ entry: CommunityLibraryEntry) {
        errorMessage = nil
        do {
            try library.remove(entry.id)
        } catch {
            errorMessage = "移出书库失败：\(error.localizedDescription)"
        }
    }
}

private struct CommunityLibraryCover: View {
    let cover: String?
    let isOpening: Bool

    private let shape = RoundedRectangle(cornerRadius: 8)

    var body: some View {
        shape
            .fill(.quaternary)
            .aspectRatio(2.0 / 3.0, contentMode: .fit)
            .overlay {
                if let coverURL {
                    AsyncImage(url: coverURL) { phase in
                        switch phase {
                        case .empty:
                            ProgressView().controlSize(.small)
                        case .success(let image):
                            GeometryReader { proxy in
                                image.resizable().scaledToFill()
                                    .frame(width: proxy.size.width, height: proxy.size.height)
                            }
                        case .failure:
                            placeholder
                        @unknown default:
                            placeholder
                        }
                    }
                } else {
                    placeholder
                }
            }
            .clipShape(shape)
            .overlay {
                if isOpening {
                    ProgressView()
                        .controlSize(.small)
                        .padding(10)
                        .background(.regularMaterial, in: Circle())
                }
            }
    }

    private var coverURL: URL? {
        guard let cover, let url = URL(string: cover),
              let scheme = url.scheme?.lowercased(), ["https", "http"].contains(scheme),
              url.host != nil else { return nil }
        return url
    }

    private var placeholder: some View {
        Image(systemName: "book.closed")
            .font(.largeTitle)
            .foregroundStyle(.secondary)
    }
}
