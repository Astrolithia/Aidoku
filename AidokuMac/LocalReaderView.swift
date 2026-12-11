import AppKit
import SwiftUI
import UniformTypeIdentifiers
import ZIPFoundation

struct LocalReaderView: View {
    enum Page {
        case file(URL)
        case archiveEntry(String)
    }

    struct Session {
        var sourceURL: URL?
        var title = ""
        var shelfID: LocalComicShelf.Entry.ID?
        var pages: [Page] = []
        var pageIndex = 0
        var image: NSImage?
        var errorMessage: String?
    }

    @Binding var session: Session
    var shelfEntry: LocalComicShelf.Entry? = nil
    var onBack: (() -> Void)? = nil

    @EnvironmentObject private var shelf: LocalComicShelf
    @State private var shelfError: String?
    @State private var isPickingFile = false
    @State private var zoom = CommunityImageZoom()
    @Environment(\.colorScheme) private var systemColorScheme
    private var preferences = CommunityMangaPreferences()
    @AppStorage("reader.lastComicBookmark") private var lastComicBookmark = Data()

    private let cbzType = UTType(filenameExtension: "cbz") ?? .zip

    var body: some View {
        Group {
            if let errorMessage = session.errorMessage {
                ContentUnavailableView(
                    "无法打开漫画",
                    systemImage: "exclamationmark.triangle",
                    description: Text(errorMessage)
                )
            } else if let image = session.image {
                CommunityZoomableImage(image: image, zoom: $zoom)
                    .contextMenu { CommunitySavePageImageButton(image: image, pageNumber: session.pageIndex + 1) }
                    .padding()
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
                    .background(preferences.background.color(following: systemColorScheme))
                    .environment(\.colorScheme, preferences.background.scheme(following: systemColorScheme))
            } else if shelfEntry != nil {
                ProgressView("正在打开漫画…")
            } else {
                ContentUnavailableView {
                    Label("本地阅读", systemImage: "book")
                } description: {
                    Text("打开一个 CBZ 或装有漫画图片的文件夹。")
                } actions: {
                    Button("打开漫画…") { isPickingFile = true }
                }
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .navigationTitle(shelfEntry?.title ?? "本地阅读")
        .task(id: shelfEntry?.id) {
            if let shelfEntry { reopen(shelfEntry.bookmark, entry: shelfEntry) }
        }
        .alert("本地书库", isPresented: Binding(get: { shelfError != nil }, set: { if !$0 { shelfError = nil } })) {
            Button("好") { shelfError = nil }
        } message: {
            Text(shelfError ?? "")
        }
        .onChange(of: session.pageIndex) { _, _ in zoom = CommunityImageZoom() }
        .onChange(of: session.sourceURL) { _, _ in zoom = CommunityImageZoom() }
        .toolbar {
            if let onBack {
                ToolbarItem(placement: .navigation) {
                    Button("返回书库", systemImage: "chevron.left", action: onBack)
                        .keyboardShortcut(.cancelAction)
                }
            }
            if !session.pages.isEmpty {
                ToolbarItem(placement: .primaryAction) {
                    Text("\(session.pageIndex + 1) / \(session.pages.count)")
                        .monospacedDigit()
                        .accessibilityLabel("第 \(session.pageIndex + 1) 页，共 \(session.pages.count) 页")
                }
                .sharedBackgroundVisibility(.hidden)

                ToolbarItemGroup(placement: .primaryAction) {
                    Button {
                        showPage(at: session.pageIndex - 1)
                    } label: {
                        Label("上一页", systemImage: "chevron.left").labelStyle(.iconOnly)
                    }
                    .keyboardShortcut(.leftArrow, modifiers: [])
                    .disabled(session.pageIndex == 0)
                    .help("上一页")

                    Button {
                        showPage(at: session.pageIndex + 1)
                    } label: {
                        Label("下一页", systemImage: "chevron.right").labelStyle(.iconOnly)
                    }
                    .keyboardShortcut(.rightArrow, modifiers: [])
                    .disabled(session.pageIndex + 1 >= session.pages.count)
                    .help("下一页")
                }

                ToolbarSpacer(.fixed, placement: .primaryAction)
            }

            if shelfEntry == nil {
                ToolbarItemGroup(placement: .primaryAction) {
                    if session.image != nil {
                        let isSaved = session.shelfID.map(shelf.contains) ?? false
                        Button(isSaved ? "已在书库" : "加入书库", systemImage: isSaved ? "bookmark.fill" : "bookmark", action: addToShelf)
                            .disabled(isSaved)
                            .help(isSaved ? "已加入书库的「本地」分栏" : "在书库中保留文件引用，不复制原文件")
                    }
                    if !lastComicBookmark.isEmpty {
                        Button(action: { reopen(lastComicBookmark) }) {
                            Label("继续上次阅读", systemImage: "clock").labelStyle(.iconOnly)
                        }
                        .help("继续上次的本地阅读")
                    }

                    Button {
                        isPickingFile = true
                    } label: {
                        Label("打开漫画…", systemImage: "folder").labelStyle(.iconOnly)
                    }
                    .keyboardShortcut("o", modifiers: .command)
                    .help("打开 CBZ 或图片文件夹")
                }
            }
        }
        .fileImporter(isPresented: $isPickingFile, allowedContentTypes: [.folder, .zip, cbzType]) { result in
            do { try openComic(at: result.get()) }
            catch { session = Session(errorMessage: error.localizedDescription) }
        }
    }

    private func openComic(at url: URL, entry: LocalComicShelf.Entry? = nil, refreshBookmark: Bool = false) throws {
        let hasAccess = url.startAccessingSecurityScopedResource()
        defer { if hasAccess { url.stopAccessingSecurityScopedResource() } }

        let isDirectory = try url.resourceValues(forKeys: [.isDirectoryKey]).isDirectory == true
        let saved = entry ?? shelf.entry(for: url)
        let pages: [Page]
        if isDirectory {
            let files = try FileManager.default.contentsOfDirectory(at: url, includingPropertiesForKeys: nil, options: [.skipsHiddenFiles])
            pages = files.filter { Self.isReadableImagePath($0.lastPathComponent) }
                .sorted { $0.lastPathComponent.localizedStandardCompare($1.lastPathComponent) == .orderedAscending }
                .map { .file($0) }
        } else {
            let archive = try Archive(url: url, accessMode: .read)
            pages = archive.filter { entry in
                entry.type == .file && Self.isReadableImagePath(entry.path)
            }
            .map(\.path)
            .sorted { $0.localizedStandardCompare($1) == .orderedAscending }
            .map { .archiveEntry($0) }
        }

        let title = isDirectory ? url.lastPathComponent : url.deletingPathExtension().lastPathComponent
        session = Session(sourceURL: url, title: saved?.title ?? title, shelfID: saved?.id, pages: pages)
        guard !pages.isEmpty else {
            session.errorMessage = "没有找到 PNG 或 JPEG 图片。"
            return
        }
        showPage(at: LocalComicReadingPosition.resume(url: url, shelfID: saved?.id, pageCount: pages.count))
        guard session.image != nil else { return }
        if saved?.managedArchive != true, let bookmark = try? LocalComicShelf.bookmark(for: url) {
            lastComicBookmark = bookmark
            if let saved, refreshBookmark || (try? LocalComicShelf.resolve(saved.bookmark).isStale) == true {
                // A failed renewal leaves the original reference intact.
                try? shelf.refreshBookmark(bookmark, for: saved.id)
            }
        }
    }

    private func showPage(at index: Int) {
        guard let sourceURL = session.sourceURL,
              session.pages.indices.contains(index) else { return }

        session.pageIndex = index
        session.image = nil
        let hasAccess = sourceURL.startAccessingSecurityScopedResource()
        defer { if hasAccess { sourceURL.stopAccessingSecurityScopedResource() } }

        do {
            let data: Data
            switch session.pages[index] {
            case .file(let url):
                data = try Data(contentsOf: url)
            case .archiveEntry(let path):
                let archive = try Archive(url: sourceURL, accessMode: .read)
                guard let entry = archive[path] else {
                    session.errorMessage = "压缩包里找不到第 \(index + 1) 页。"
                    return
                }

                var bytes = Data()
                _ = try archive.extract(entry) { chunk in
                    if shelfEntry?.managedArchive == true, chunk.count > LocalComicShelf.maxManagedPageBytes - bytes.count {
                        throw OPDSClient.Failure.unreadableArchive
                    }
                    bytes.append(chunk)
                }
                data = bytes
            }

            guard let decodedImage = NSImage(data: data) else {
                session.errorMessage = "无法显示第 \(index + 1) 页。"
                return
            }

            session.image = decodedImage
            session.errorMessage = nil
            let id = session.shelfID.flatMap { shelf.contains($0) ? $0 : nil }
            LocalComicReadingPosition.record(index, url: sourceURL, shelfID: id)
        } catch {
            session.errorMessage = error.localizedDescription
        }
    }

    static func isReadableImagePath(_ path: String) -> Bool {
        ["png", "jpg", "jpeg"].contains((path as NSString).pathExtension.lowercased())
            && !path.split(separator: "/").contains { $0 == "__MACOSX" || $0.hasPrefix(".") }
    }

    private func addToShelf() {
        guard let url = session.sourceURL, session.image != nil else { return }
        do {
            let entry = try shelf.add(url: url, title: session.title)
            session.shelfID = entry.id
            LocalComicReadingPosition.record(session.pageIndex, url: url, shelfID: entry.id)
        } catch {
            shelfError = "未能加入书库：\(error.localizedDescription)"
        }
    }

    private func reopen(_ bookmark: Data, entry: LocalComicShelf.Entry? = nil) {
        do {
            let resolved = try entry.map(shelf.resolve) ?? LocalComicShelf.resolve(bookmark)
            try openComic(at: resolved.url, entry: entry, refreshBookmark: resolved.isStale)
        } catch {
            let message: String
            if entry?.managedArchive == true {
                message = "找不到已下载的 CBZ。请从 OPDS 目录重新下载。"
            } else if entry != nil {
                message = "无法读取原文件。请确认文件仍在原位置，或重新连接存放漫画的磁盘。书库条目与进度仍会保留。"
            } else {
                message = "打不开上次的漫画，请用「打开漫画…」重新选择。"
            }
            session = Session(errorMessage: message)
        }
    }
}
