import AppKit
import SwiftUI
import AidokuRunner

struct CommunityPageView: View {
    private enum ReadingMode: String {
        case leftToRight
        case rightToLeft
        case webtoon
    }

    private enum PageLoadError: LocalizedError {
        case unsupportedArchive

        var errorDescription: String? { "这一版还不支持图源返回的压缩包页面。" }
    }

    let loaded: LoadedCommunitySource
    let manga: AidokuRunner.Manga
    let chapter: AidokuRunner.Chapter
    var backTitle = "返回章节"
    let onBack: () -> Void

    @EnvironmentObject private var history: CommunityReadingHistory
    // Keep prior left-to-right and right-to-left choices when adding the scroll mode.
    @AppStorage("reader.community.direction") private var readingMode = ReadingMode.leftToRight
    @State private var pages: [AidokuRunner.Page] = []
    @State private var pageIndex: Int?
    @State private var image: NSImage?
    @State private var status = "正在加载章节…"

    private var leadingPageOffset: Int {
        readingMode == .rightToLeft ? 1 : -1
    }

    private var progress: CommunityChapterProgress {
        CommunityChapterProgress(
            sourceID: loaded.source.key,
            mangaKey: manga.key,
            chapterKey: chapter.key
        )
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack {
                Button(backTitle, action: onBack)
                Spacer()

                if let pageIndex {
                    if readingMode != .webtoon {
                        pageButton(from: pageIndex, by: leadingPageOffset, shortcut: .leftArrow)
                    }
                    Text("\(pageIndex + 1) / \(pages.count)")
                        .monospacedDigit()
                    if readingMode != .webtoon {
                        pageButton(from: pageIndex, by: -leadingPageOffset, shortcut: .rightArrow)
                    }
                }
            }

            if readingMode == .webtoon, let pageIndex {
                CommunityWebtoonView(
                    pageCount: pages.count,
                    startingPage: pageIndex,
                    loadPage: loadPage(at:),
                    onDisplay: recordWebtoonPage
                )
            } else {
                pagedContent
            }
        }
        .toolbar {
            ToolbarItem(placement: .primaryAction) {
                Menu {
                    Picker("阅读方式", selection: $readingMode) {
                        Text("分页 · 从左到右").tag(ReadingMode.leftToRight)
                        Text("分页 · 从右到左").tag(ReadingMode.rightToLeft)
                        Text("Webtoon · 纵向滚动").tag(ReadingMode.webtoon)
                    }
                } label: {
                    Label("阅读方式", systemImage: "book")
                }
                .help("切换分页或 Webtoon 纵向滚动")
            }
        }
        .task(id: chapter.key) {
            await loadPages()
        }
        .onChange(of: readingMode) { _, mode in
            if mode == .webtoon { image = nil }
        }
    }

    private var pagedContent: some View {
        Group {
            if let image {
                Image(nsImage: image).resizable().scaledToFit()
            } else {
                Text(status).foregroundStyle(.secondary)
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .task(id: pageIndex) {
            if readingMode != .webtoon, let pageIndex {
                await showPage(at: pageIndex)
            }
        }
    }

    private func pageButton(from index: Int, by offset: Int, shortcut: KeyEquivalent) -> some View {
        Button(offset > 0 ? "下一页" : "上一页") { turnPage(by: offset) }
            .keyboardShortcut(shortcut, modifiers: [])
            .disabled(!pages.indices.contains(index + offset))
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
            guard !list.isEmpty else {
                status = "图源没有返回页面。"
                return
            }

            let savedIndex = progress.savedPageIndex
            pageIndex = min(max(savedIndex, 0), list.count - 1)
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
        guard !Task.isCancelled,
              pages.indices.contains(index), pageIndex == index else { return }

        image = nil
        status = "正在加载第 \(index + 1) 页…"

        do {
            let page = try await loadPage(at: index)
            guard !Task.isCancelled, pageIndex == index, readingMode != .webtoon else { return }
            switch page {
            case .image(let pageImage): image = pageImage
            case .text(let text): status = text
            }
            recordPage(index)
        } catch {
            guard !Task.isCancelled, pageIndex == index, readingMode != .webtoon else { return }
            status = "加载这一页失败：\(error.localizedDescription)"
        }
    }

    private func loadPage(at index: Int) async throws -> CommunityReaderPage {
        guard pages.indices.contains(index) else { throw CocoaError(.fileReadCorruptFile) }
        switch pages[index].content {
        case .url(let url, let context):
            return .image(try await downloadImage(url: url, context: context))
        case .image(let pageImage):
            return .image(pageImage.image)
        case .text(let text):
            return .text(text)
        case .zipFile:
            throw PageLoadError.unsupportedArchive
        }
    }

    private func recordWebtoonPage(_ index: Int, _ reachedEnd: Bool) {
        guard readingMode == .webtoon, pages.indices.contains(index) else { return }
        pageIndex = index
        recordPage(index, marksCompletion: reachedEnd)
    }

    private func recordPage(_ index: Int, marksCompletion: Bool = true) {
        progress.recordDisplayedPage(index, pageCount: pages.count, marksCompletion: marksCompletion)
        history.record(source: loaded.source, manga: manga, chapter: chapter)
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
