import SwiftUI

struct CommunityLibraryView: View {
    private struct Selection {
        let entry: CommunityLibraryEntry
        let loaded: LoadedCommunitySource
    }

    @EnvironmentObject private var library: CommunityLibrary
    @EnvironmentObject private var updates: CommunityLibraryUpdates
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
        .toolbar {
            if selection == nil {
                ToolbarItem(placement: .primaryAction) {
                    Button {
                        Task { await updates.refresh(library.entries) }
                    } label: {
                        Label("检查新章", systemImage: "arrow.clockwise")
                    }
                    .buttonStyle(.automatic)
                    .disabled(updates.isRefreshing || library.entries.isEmpty)
                    .help("检查书库中的漫画有没有新章节")
                }
            }
        }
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
                updateStatus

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

    @ViewBuilder
    private var updateStatus: some View {
        if updates.isRefreshing {
            ProgressView("正在检查新章…").controlSize(.small)
        } else {
            if let summary = updates.summary {
                Text(summary).foregroundStyle(.secondary)
            }
            if let error = updates.storageError {
                Text(error).foregroundStyle(.red)
            }
            if !updates.failures.isEmpty {
                DisclosureGroup("\(updates.failures.count) 本漫画检查失败") {
                    ScrollView {
                        VStack(alignment: .leading, spacing: 4) {
                            ForEach(updates.failures.indices, id: \.self) { index in
                                Text(updates.failures[index])
                            }
                        }
                        .frame(maxWidth: .infinity, alignment: .leading)
                    }
                    .frame(maxHeight: 100)
                    .font(.caption)
                    .foregroundStyle(.secondary)
                }
            }
        }
    }

    private func coverTile(_ entry: CommunityLibraryEntry) -> some View {
        let newCount = updates.newChapterCount(for: entry.id)
        return Button {
            Task { await open(entry) }
        } label: {
            VStack(alignment: .leading, spacing: 5) {
                CommunityMangaCover(cover: entry.cover)
                    .overlay {
                        if openingID == entry.id {
                            ProgressView()
                                .controlSize(.small)
                                .padding(10)
                                .background(.regularMaterial, in: Circle())
                        }
                    }
                    .accessibilityHidden(true)
                    .overlay(alignment: .topTrailing) {
                        if newCount > 0 {
                            Text("\(newCount) 话新章")
                                .font(.caption2.weight(.semibold))
                                .padding(.horizontal, 7)
                                .padding(.vertical, 4)
                                .background(.regularMaterial, in: Capsule())
                                .padding(5)
                        }
                    }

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
            if newCount > 0 {
                Button("清除新章提示", systemImage: "checkmark.circle") {
                    updates.clearBadge(for: entry.id)
                }
            }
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
