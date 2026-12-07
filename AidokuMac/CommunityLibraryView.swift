import SwiftUI

struct CommunityLibraryView: View {
    private struct Selection {
        let entry: CommunityLibraryEntry
        let loaded: LoadedCommunitySource
    }

    @Environment(\.dismiss) private var dismiss
    @EnvironmentObject private var library: CommunityLibrary
    @State private var selection: Selection?
    @State private var openingID: CommunityLibraryEntry.ID?
    @State private var errorMessage: String?

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            HStack {
                Text("书库").font(.headline)
                Spacer()
                Button("关闭") { dismiss() }
            }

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
        .frame(minWidth: 440, minHeight: 380)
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
                Text("书库还是空的。在图源中打开一本漫画，点「加入书库」。")
                    .foregroundStyle(.secondary)
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
            } else {
                List(library.entries) { entry in
                    HStack {
                        Button {
                            Task { await open(entry) }
                        } label: {
                            VStack(alignment: .leading) {
                                Text(entry.title)
                                Text(entry.sourceName)
                                    .font(.caption)
                                    .foregroundStyle(.secondary)
                            }
                            .frame(maxWidth: .infinity, alignment: .leading)
                            .contentShape(Rectangle())
                        }
                        .buttonStyle(.plain)
                        .disabled(openingID != nil)

                        if openingID == entry.id {
                            ProgressView().controlSize(.small)
                        }

                        Button("移出") { remove(entry) }
                            .disabled(openingID != nil)
                    }
                }
            }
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
