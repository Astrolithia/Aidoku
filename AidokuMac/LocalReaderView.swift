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
        var pages: [Page] = []
        var pageIndex = 0
        var image: NSImage?
        var errorMessage: String?
    }

    @Binding var session: Session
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
                    "无法打开页面",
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
        .navigationTitle("本地阅读")
        .onChange(of: session.pageIndex) { _, _ in zoom = CommunityImageZoom() }
        .onChange(of: session.sourceURL) { _, _ in zoom = CommunityImageZoom() }
        .toolbar {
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

            ToolbarItemGroup(placement: .primaryAction) {
                if !lastComicBookmark.isEmpty {
                    Button(action: reopenLastComic) {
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
        .fileImporter(
            isPresented: $isPickingFile,
            allowedContentTypes: [.folder, .zip, cbzType],
            onCompletion: openComic
        )
    }

    private func openComic(_ result: Result<URL, Error>) {
        do {
            let url = try result.get()
            let hasAccess = url.startAccessingSecurityScopedResource()
            defer { if hasAccess { url.stopAccessingSecurityScopedResource() } }

            if try url.resourceValues(forKeys: [.isDirectoryKey]).isDirectory == true {
                let files = try FileManager.default.contentsOfDirectory(
                    at: url,
                    includingPropertiesForKeys: nil,
                    options: [.skipsHiddenFiles]
                )
                session.pages = files
                    .filter { isImage($0.lastPathComponent) }
                    .sorted {
                        $0.lastPathComponent.localizedStandardCompare($1.lastPathComponent)
                            == .orderedAscending
                    }
                    .map { .file($0) }
            } else {
                let archive = try Archive(url: url, accessMode: .read)
                session.pages = archive
                    .filter { entry in
                        entry.type == .file && isImage(entry.path)
                            && !entry.path.split(separator: "/").contains {
                                $0 == "__MACOSX" || $0.hasPrefix(".")
                            }
                    }
                    .map(\.path)
                    .sorted { $0.localizedStandardCompare($1) == .orderedAscending }
                    .map { .archiveEntry($0) }
            }

            session.sourceURL = url
            session.pageIndex = 0
            session.image = nil

            if session.pages.isEmpty {
                session.errorMessage = "没有找到 PNG 或 JPEG 图片。"
            } else {
                let savedIndex = UserDefaults.standard.integer(forKey: progressKey(for: url))
                let resumeIndex = min(max(savedIndex, 0), session.pages.count - 1)
                showPage(at: resumeIndex)
                if session.image != nil,
                   let bookmark = try? url.bookmarkData(
                       options: [.withSecurityScope, .securityScopeAllowOnlyReadAccess],
                       includingResourceValuesForKeys: nil,
                       relativeTo: nil
                   ) {
                    lastComicBookmark = bookmark
                }
            }
        } catch {
            session.errorMessage = error.localizedDescription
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
                _ = try archive.extract(entry) { chunk in bytes.append(chunk) }
                data = bytes
            }

            guard let decodedImage = NSImage(data: data) else {
                session.errorMessage = "无法显示第 \(index + 1) 页。"
                return
            }

            session.image = decodedImage
            session.errorMessage = nil
            UserDefaults.standard.set(index, forKey: progressKey(for: sourceURL))
        } catch {
            session.errorMessage = error.localizedDescription
        }
    }

    private func isImage(_ path: String) -> Bool {
        ["png", "jpg", "jpeg"].contains((path as NSString).pathExtension.lowercased())
    }

    private func progressKey(for url: URL) -> String {
        "reader.page.\(url.standardizedFileURL.path)"
    }

    private func reopenLastComic() {
        do {
            var isStale = false
            let url = try URL(
                resolvingBookmarkData: lastComicBookmark,
                options: [.withSecurityScope, .withoutUI],
                relativeTo: nil,
                bookmarkDataIsStale: &isStale
            )
            openComic(.success(url))
        } catch {
            session.errorMessage = "打不开上次的漫画，请用「打开漫画…」重新选择。"
        }
    }
}
