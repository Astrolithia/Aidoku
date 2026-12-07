import AppKit
import SwiftUI
import UniformTypeIdentifiers
import ZIPFoundation
import AidokuRunner

struct ContentView: View {
    private enum Page {
        case file(URL)
        case archiveEntry(String)
    }

    private enum Panel: String, Identifiable {
        case library
        case communitySources

        var id: Self { self }
    }

    @State private var isPickingFile = false
    @State private var sourceURL: URL?
    @State private var pages: [Page] = []
    @State private var pageIndex = 0
    @State private var image: NSImage?
    @State private var errorMessage: String?
    @State private var panel: Panel?
    @AppStorage("reader.lastComicBookmark") private var lastComicBookmark = Data()

    private let cbzType = UTType(filenameExtension: "cbz") ?? .zip

    var body: some View {
        VStack(spacing: 12) {
            HStack {
                Button("打开漫画…") { isPickingFile = true }
                if !lastComicBookmark.isEmpty {
                    Button("继续上次阅读") {
                        reopenLastComic()
                    }
                }
                Button("书库") { panel = .library }
                Button("社区图源") { panel = .communitySources }
                Spacer()

                Button("上一页") { showPage(at: pageIndex - 1) }
                    .keyboardShortcut(.leftArrow, modifiers: [])
                    .disabled(pageIndex == 0)

                Text(pages.isEmpty ? "—" : "\(pageIndex + 1) / \(pages.count)")
                    .monospacedDigit()

                Button("下一页") { showPage(at: pageIndex + 1) }
                    .keyboardShortcut(.rightArrow, modifiers: [])
                    .disabled(pageIndex + 1 >= pages.count)
            }

            Group {
                if let errorMessage {
                    Text(errorMessage).foregroundStyle(.red)
                } else if let image {
                    Image(nsImage: image).resizable().scaledToFit()
                } else {
                    Text("选择一个 CBZ 或漫画图片文件夹")
                        .foregroundStyle(.secondary)
                }
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)
        }
        .padding()
        .frame(minWidth: 480, minHeight: 360)
        .fileImporter(
            isPresented: $isPickingFile,
            allowedContentTypes: [.folder, .zip, cbzType],
            onCompletion: openComic
        )
        .sheet(item: $panel) { panel in
            switch panel {
            case .library:
                CommunityLibraryView()
            case .communitySources:
                CommunitySourcesView()
            }
        }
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
                pages = files
                    .filter { isImage($0.lastPathComponent) }
                    .sorted {
                        $0.lastPathComponent.localizedStandardCompare($1.lastPathComponent)
                            == .orderedAscending
                    }
                    .map { .file($0) }
            } else {
                let archive = try Archive(url: url, accessMode: .read)
                pages = archive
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

            sourceURL = url
            pageIndex = 0
            image = nil

            if pages.isEmpty {
                errorMessage = "没有找到 PNG 或 JPEG 图片。"
            } else {
                let savedIndex = UserDefaults.standard.integer(forKey: progressKey(for: url))
                let resumeIndex = min(max(savedIndex, 0), pages.count - 1)
                showPage(at: resumeIndex)
                if image != nil,
                   let bookmark = try? url.bookmarkData(
                       options: [.withSecurityScope, .securityScopeAllowOnlyReadAccess],
                       includingResourceValuesForKeys: nil,
                       relativeTo: nil
                   ) {
                    lastComicBookmark = bookmark
                }
            }
        } catch {
            errorMessage = error.localizedDescription
        }
    }

    private func showPage(at index: Int) {
        guard let sourceURL, pages.indices.contains(index) else { return }

        pageIndex = index
        image = nil
        let hasAccess = sourceURL.startAccessingSecurityScopedResource()
        defer { if hasAccess { sourceURL.stopAccessingSecurityScopedResource() } }

        do {
            let data: Data
            switch pages[index] {
            case .file(let url):
                data = try Data(contentsOf: url)
            case .archiveEntry(let path):
                let archive = try Archive(url: sourceURL, accessMode: .read)
                guard let entry = archive[path] else {
                    errorMessage = "压缩包里找不到第 \(index + 1) 页。"
                    return
                }

                var bytes = Data()
                _ = try archive.extract(entry) { chunk in bytes.append(chunk) }
                data = bytes
            }

            guard let decodedImage = NSImage(data: data) else {
                errorMessage = "无法显示第 \(index + 1) 页。"
                return
            }

            image = decodedImage
            errorMessage = nil
            UserDefaults.standard.set(index, forKey: progressKey(for: sourceURL))
        } catch {
            errorMessage = error.localizedDescription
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
            errorMessage = "打不开上次的漫画，请用「打开漫画…」重新选择。"
        }
    }
}
