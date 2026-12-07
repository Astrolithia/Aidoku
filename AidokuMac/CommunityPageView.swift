import AppKit
import SwiftUI
import AidokuRunner

struct CommunityPageView: View {
    let loaded: LoadedCommunitySource
    let manga: AidokuRunner.Manga
    let chapter: AidokuRunner.Chapter
    let onBack: () -> Void

    @State private var pages: [AidokuRunner.Page] = []
    @State private var pageIndex: Int?
    @State private var image: NSImage?
    @State private var status = "正在加载章节…"

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack {
                Button("返回章节", action: onBack)
                Spacer()

                if let pageIndex {
                    Button("上一页") { turnPage(by: -1) }
                        .keyboardShortcut(.leftArrow, modifiers: [])
                        .disabled(pageIndex == 0)

                    Text("\(pageIndex + 1) / \(pages.count)")
                        .monospacedDigit()

                    Button("下一页") { turnPage(by: 1) }
                        .keyboardShortcut(.rightArrow, modifiers: [])
                        .disabled(pageIndex == pages.count - 1)
                }
            }

            if let image {
                Image(nsImage: image)
                    .resizable()
                    .scaledToFit()
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
            } else {
                Text(status)
                    .foregroundStyle(.secondary)
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
            }
        }
        .task(id: chapter.key) {
            await loadPages()
        }
        .task(id: pageIndex) {
            if let pageIndex {
                await showPage(at: pageIndex)
            }
        }
    }

    private func loadPages() async {
        guard !chapter.locked else {
            status = "此章节已锁定。"
            return
        }

        do {
            let list = try await loaded.source.getPageList(
                manga: manga,
                chapter: chapter
            )
            guard !Task.isCancelled else { return }

            pages = list
            if list.isEmpty {
                status = "图源没有返回页面。"
            } else {
                pageIndex = 0
            }
        } catch {
            guard !Task.isCancelled else { return }
            status = "加载章节失败：\(error.localizedDescription)"
        }
    }

    private func turnPage(by offset: Int) {
        guard let pageIndex else { return }
        let nextIndex = pageIndex + offset
        guard pages.indices.contains(nextIndex) else { return }

        image = nil
        status = "正在加载第 \(nextIndex + 1) 页…"
        self.pageIndex = nextIndex
    }

    private func showPage(at index: Int) async {
        guard pages.indices.contains(index), pageIndex == index else { return }

        image = nil
        status = "正在加载第 \(index + 1) 页…"

        do {
            switch pages[index].content {
            case .url(let url, let context):
                let downloaded = try await downloadImage(url: url, context: context)
                guard !Task.isCancelled, pageIndex == index else { return }
                image = downloaded
            case .image(let pageImage):
                image = pageImage.image
            case .text(let text):
                status = text
            case .zipFile:
                status = "这一版还不支持图源返回的压缩包页面。"
            }
        } catch {
            guard !Task.isCancelled, pageIndex == index else { return }
            status = "加载这一页失败：\(error.localizedDescription)"
        }
    }

    private func loadFirstPage() async {
        guard !chapter.locked else {
            status = "此章节已锁定。"
            return
        }

        do {
            let pages = try await loaded.source.getPageList(
                manga: manga,
                chapter: chapter
            )
            guard let page = pages.first else {
                status = "图源没有返回页面。"
                return
            }

            switch page.content {
            case .url(let url, let context):
                image = try await downloadImage(url: url, context: context)
            case .image(let pageImage):
                image = pageImage.image
            case .text(let text):
                status = text
            case .zipFile:
                status = "这一版还不支持图源返回的压缩包页面。"
            }
        } catch {
            status = "加载第一页失败：\(error.localizedDescription)"
        }
    }

    private func downloadImage(
        url: URL,
        context: PageContext?
    ) async throws -> NSImage {
        let source = loaded.source
        let request: URLRequest
        if source.features.providesImageRequests {
            request = try await source.getImageRequest(
                url: url.absoluteString,
                context: context
            )
        } else {
            request = URLRequest(url: url)
        }

        let (data, response) = try await URLSession.shared.data(for: request)
        guard let http = response as? HTTPURLResponse,
              (200..<300).contains(http.statusCode) else {
            throw URLError(.badServerResponse)
        }

        let original = AidokuRunner.PlatformImage(data: data)
        if source.features.processesPages {
            let ref: Int32
            if let original {
                ref = try await source.store(value: original)
            } else {
                ref = try await source.store(value: data)
            }

            var headers: [String: String] = [:]
            for (key, value) in http.allHeaderFields {
                if let key = key as? String, let value = value as? String {
                    headers[key] = value
                }
            }

            let imageResponse = AidokuRunner.Response(
                code: http.statusCode,
                headers: headers,
                request: .init(
                    url: request.url,
                    headers: request.allHTTPHeaderFields ?? [:]
                ),
                image: ref
            )

            do {
                let processed = try await source.processPageImage(
                    response: imageResponse,
                    context: context
                )
                try? await source.remove(value: ref)
                if let processed { return processed.image }
            } catch {
                try? await source.remove(value: ref)
                throw error
            }
        }

        guard let original else {
            throw CocoaError(.fileReadCorruptFile)
        }
        return original.image
    }
}
