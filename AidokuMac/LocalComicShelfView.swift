import CoreGraphics
import SwiftUI

struct LocalComicShelfView: View {
    let columns: [GridItem]
    let onOpenLocalReader: () -> Void

    @EnvironmentObject private var shelf: LocalComicShelf
    @Environment(CommunityReaderPresentation.self) private var reader
    @AppStorage("reader.lastComicBookmark") private var lastComicBookmark = Data()
    @State private var search = ""
    @State private var errorMessage: String?
    @State private var opening: LocalComicShelf.Entry?

    var body: some View {
        shelfContent
            .frame(maxWidth: .infinity, maxHeight: .infinity)
            .toolbar {
                if !shelf.entries.isEmpty {
                    ToolbarItem(placement: .primaryAction) {
                        Button("前往本地阅读", systemImage: "folder", action: onOpenLocalReader)
                    }
                }
            }
            .task(id: opening?.id) {
                if let opening { await open(opening) }
            }
            .alert("本地书库", isPresented: Binding(get: { errorMessage != nil }, set: { if !$0 { errorMessage = nil } })) {
                Button("好") { errorMessage = nil }
            } message: {
                Text(errorMessage ?? "")
            }
    }

    @ViewBuilder
    private var shelfContent: some View {
        if let error = shelf.loadError {
            ContentUnavailableView("无法读取本地书库", systemImage: "exclamationmark.triangle", description: Text(error.localizedDescription))
        } else if shelf.entries.isEmpty {
            ContentUnavailableView {
                Label("还没有收藏本地漫画", systemImage: "folder")
            } description: {
                Text("在「本地阅读」打开 CBZ、ZIP 或漫画图片文件夹，再点「加入书库」。原文件不会被复制或移动。")
            } actions: {
                Button("前往本地阅读", action: onOpenLocalReader)
            }
        } else {
            let keyword = search.trimmingCharacters(in: .whitespacesAndNewlines)
            let matches = shelf.entries.filter { keyword.isEmpty || $0.title.localizedCaseInsensitiveContains(keyword) }
            Group {
                if matches.isEmpty {
                    ContentUnavailableView("没有符合条件的本地漫画", systemImage: "magnifyingglass")
                } else {
                    ScrollView {
                        LazyVGrid(columns: columns, alignment: .leading, spacing: 24) {
                            ForEach(matches, content: tile)
                        }
                        .padding(.vertical, 6)
                    }
                }
            }
            .searchable(text: $search, placement: .toolbar, prompt: "搜索本地漫画")
        }
    }

    private func tile(_ entry: LocalComicShelf.Entry) -> some View {
        Button { opening = entry } label: {
            VStack(alignment: .leading, spacing: 5) {
                LocalShelfCover(entry: entry)
                    .overlay {
                        if opening?.id == entry.id {
                            ProgressView().controlSize(.small)
                                .padding(8)
                                .background(.regularMaterial, in: Circle())
                        }
                    }
                    .accessibilityHidden(true)
                Text(entry.title)
                    .font(.callout.weight(.medium))
                    .lineLimit(2, reservesSpace: true)
                Text(entry.managedArchive == true ? "OPDS · 已下载" : "本地漫画")
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    .lineLimit(1)
            }
            .multilineTextAlignment(.leading)
            .frame(maxWidth: .infinity, alignment: .leading)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .disabled(opening != nil)
        .help(entry.title)
        .contextMenu {
            Button(entry.managedArchive == true ? "移除下载" : "移出书库", systemImage: "bookmark.slash", role: .destructive) {
                do { try shelf.remove(entry.id) }
                catch { errorMessage = "未能移出书库：\(error.localizedDescription)" }
            }
            .help(entry.managedArchive == true ? "从书库移除并删除 App 内的下载副本" : "只会移除书库条目，不会删除本地文件")
        }
    }

    private func open(_ entry: LocalComicShelf.Entry) async {
        defer { if !Task.isCancelled, opening?.id == entry.id { opening = nil } }
        do {
            let book = try await shelf.loadDocument(for: entry)
            try Task.checkCancellation()
            guard shelf.contains(entry.id) else { return }
            if !book.managed, let bookmark = try? LocalComicShelf.bookmark(for: book.url) { lastComicBookmark = bookmark }
            reader.openLocal(book, shelfID: entry.id)
        } catch {
            guard !Task.isCancelled else { return }
            errorMessage = entry.managedArchive == true ? "无法读取已下载的 CBZ。请从 OPDS 目录重新下载。"
                : "无法读取原文件。请确认文件位置或重新连接存放漫画的磁盘。书库条目与进度仍会保留。"
        }
    }
}

private struct LocalShelfCover: View {
    let entry: LocalComicShelf.Entry
    @EnvironmentObject private var shelf: LocalComicShelf
    @State private var image: CGImage?

    var body: some View {
        CommunityCoverFrame {
            if let image = image ?? shelf.cachedCover(for: entry) {
                GeometryReader { proxy in
                    Image(decorative: image, scale: 1).resizable().scaledToFill()
                        .frame(width: proxy.size.width, height: proxy.size.height)
                }
            } else {
                CommunityCoverPlaceholder(font: .largeTitle)
            }
        }
        .task(id: entry.id) {
            let image = await shelf.cover(for: entry)
            if !Task.isCancelled { self.image = image }
        }
    }
}
