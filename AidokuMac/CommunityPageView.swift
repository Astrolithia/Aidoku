import AppKit
import SwiftUI
import AidokuRunner

struct CommunityPageView: View {
    private enum ReadingMode: String {
        case leftToRight
        case rightToLeft
        case webtoon
    }

    private enum PagedLayout: String {
        case single
        case double
        case automatic
    }

    private struct SpreadRequest: Equatable {
        let pages: ClosedRange<Int>
        let retry: Int
    }

    private struct DisplayedSpread {
        let indices: ClosedRange<Int>
        let content: [Int: Result<CommunityReaderPage, Error>]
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
    @AppStorage("reader.community.pagedLayout") private var pagedLayout = PagedLayout.single
    @AppStorage("reader.community.firstPageAlone") private var firstPageAlone = false
    @State private var pages: [AidokuRunner.Page] = []
    @State private var pageIndex: Int?
    @State private var displayedSpread: DisplayedSpread?
    @State private var spreadRetry = 0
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
        GeometryReader { geometry in
            let pairPages = usesDoublePages(in: geometry.size)
            let visibleSpread = pageIndex.map { spread(containing: $0, pairPages: pairPages) }

            VStack(alignment: .leading, spacing: 8) {
                HStack {
                    Button(backTitle, action: onBack)
                    Spacer()

                    if readingMode == .webtoon, let pageIndex {
                        Text("\(pageIndex + 1) / \(pages.count)").monospacedDigit()
                    } else if let visibleSpread {
                        pageButton(for: visibleSpread, pairPages: pairPages, by: leadingPageOffset, shortcut: .leftArrow)
                        Text(pageLabel(for: visibleSpread)).monospacedDigit()
                        pageButton(for: visibleSpread, pairPages: pairPages, by: -leadingPageOffset, shortcut: .rightArrow)
                    }
                }

                if readingMode == .webtoon, let pageIndex {
                    CommunityWebtoonView(
                        pageCount: pages.count,
                        startingPage: pageIndex,
                        loadPage: loadPage(at:),
                        onDisplay: recordWebtoonPage
                    )
                } else if let visibleSpread {
                    pagedContent(visibleSpread)
                } else {
                    Text(status)
                        .foregroundStyle(.secondary)
                        .frame(maxWidth: .infinity, maxHeight: .infinity)
                }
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

                    if readingMode != .webtoon {
                        Divider()
                        Picker("分页布局", selection: $pagedLayout) {
                            Text("单页").tag(PagedLayout.single)
                            Text("双页").tag(PagedLayout.double)
                            Text("自动").tag(PagedLayout.automatic)
                        }
                        Toggle("首页单独展示", isOn: $firstPageAlone)
                    }
                } label: {
                    Label("阅读方式", systemImage: "book")
                }
                .help("切换阅读方式或分页布局")
            }
        }
        .task(id: chapter.key) {
            await loadPages()
        }
        .onChange(of: readingMode) { _, mode in
            if mode == .webtoon { displayedSpread = nil }
        }
    }

    private func usesDoublePages(in size: CGSize) -> Bool {
        switch pagedLayout {
        case .single: false
        case .double: true
        case .automatic: size.width >= 600 && size.width > size.height
        }
    }

    private func spread(containing index: Int, pairPages: Bool) -> ClosedRange<Int> {
        guard pairPages, !firstPageAlone || index != 0 else { return index...index }
        let firstPaired = firstPageAlone ? 1 : 0
        let start = index - (index - firstPaired) % 2
        return start...min(start + 1, pages.count - 1)
    }

    private func pageLabel(for spread: ClosedRange<Int>) -> String {
        let first = spread.lowerBound + 1
        let last = spread.upperBound + 1
        return first == last ? "\(first) / \(pages.count)" : "\(first)–\(last) / \(pages.count)"
    }

    private func pageButton(
        for visibleSpread: ClosedRange<Int>,
        pairPages: Bool,
        by offset: Int,
        shortcut: KeyEquivalent
    ) -> some View {
        let destination = offset > 0 ? visibleSpread.upperBound + 1 : visibleSpread.lowerBound - 1
        return Button(offset > 0 ? "下一页" : "上一页") {
            guard pages.indices.contains(destination) else { return }
            pageIndex = spread(containing: destination, pairPages: pairPages).lowerBound
        }
        .keyboardShortcut(shortcut, modifiers: [])
        .disabled(!pages.indices.contains(destination))
    }

    private func pagedContent(_ indices: ClosedRange<Int>) -> some View {
        Group {
            if let displayedSpread, displayedSpread.indices == indices {
                spreadPages(displayedSpread)
            } else {
                ProgressView("正在加载 \(pageLabel(for: indices))…")
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .task(id: SpreadRequest(pages: indices, retry: spreadRetry)) {
            await showSpread(indices)
        }
    }

    private func spreadPages(_ displayed: DisplayedSpread) -> some View {
        let indices = readingMode == .rightToLeft ? Array(displayed.indices.reversed()) : Array(displayed.indices)
        let gap: CGFloat = indices.count == 1 ? 0 : 1
        return GeometryReader { geometry in
            let width = max(1, (geometry.size.width - gap) / CGFloat(indices.count))
            HStack(spacing: gap) {
                ForEach(indices, id: \.self) { index in
                    let side: Alignment = indices.count == 1 ? .center : (index == indices.first ? .trailing : .leading)
                    spreadPage(displayed.content[index])
                        .frame(width: width, height: geometry.size.height, alignment: side)
                }
            }
        }
    }

    @ViewBuilder
    private func spreadPage(_ page: Result<CommunityReaderPage, Error>?) -> some View {
        switch page {
        case .success(.image(let image)):
            Image(nsImage: image).resizable().scaledToFit()
        case .success(.text(let text)):
            Text(text).foregroundStyle(.secondary)
        case .failure(let error):
            VStack(spacing: 8) {
                Text(error.localizedDescription).foregroundStyle(.secondary)
                Button("重试") { spreadRetry += 1 }
            }
            .multilineTextAlignment(.center)
            .padding()
            .frame(maxWidth: .infinity, maxHeight: .infinity)
        case nil:
            ProgressView()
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

            displayedSpread = nil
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

    private func showSpread(_ indices: ClosedRange<Int>) async {
        guard !Task.isCancelled, readingMode != .webtoon else { return }
        let previous = displayedSpread?.content ?? [:]
        var content: [Int: Result<CommunityReaderPage, Error>] = [:]
        var succeeded: [Int] = []

        for index in indices {
            guard !Task.isCancelled else { return }
            if case .success(let page)? = previous[index] {
                content[index] = .success(page)
                succeeded.append(index)
                continue
            }

            do {
                let page = try await loadPage(at: index)
                content[index] = .success(page)
                succeeded.append(index)
            } catch {
                guard !Task.isCancelled else { return }
                content[index] = .failure(error)
            }
        }

        guard !Task.isCancelled, readingMode != .webtoon,
              let pageIndex, indices.contains(pageIndex) else { return }
        displayedSpread = DisplayedSpread(indices: indices, content: content)
        guard let firstSucceeded = succeeded.first else { return }

        let reachedEnd = succeeded.count == indices.count && indices.upperBound == pages.count - 1
        let savedIndex = reachedEnd ? indices.upperBound : (succeeded.contains(pageIndex) ? pageIndex : firstSucceeded)
        recordPage(savedIndex, marksCompletion: reachedEnd)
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
