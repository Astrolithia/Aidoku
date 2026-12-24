import AidokuMacRunner
import SwiftUI
import UIKit

enum MobileReaderPageSource {
    case online(source: AidokuMacRunner.Source, pages: [AidokuMacRunner.Page])
    case downloaded(copy: CommunityChapterDownload, folder: URL)
    case local(document: LocalComicDocument, shelfID: UUID?, groupID: UUID?)

    var count: Int {
        switch self {
        case .online(_, let pages): pages.count
        case .downloaded(let copy, _): copy.pageKinds.count
        case .local(let document, _, _): document.pageCount
        }
    }

    var sourceID: String {
        switch self {
        case .online(let source, _): source.key
        case .downloaded(let copy, _): copy.manga.sourceID
        case .local: LocalComicDocument.sourceID
        }
    }

    var onlineSource: AidokuMacRunner.Source? {
        if case .online(let source, _) = self { return source }
        return nil
    }

    func loadPage(at index: Int, chapterKey: String, preloader: CommunityReaderPreloader) async throws -> CommunityReaderPage {
        switch self {
        case .online(let source, let pages):
            guard pages.indices.contains(index) else { throw CocoaError(.fileReadNoSuchFile) }
            return try await preloader.page(pages[index], at: index, chapterKey: chapterKey, source: source)
        case .downloaded(let copy, let folder):
            guard copy.pageKinds.indices.contains(index) else { throw CocoaError(.fileReadNoSuchFile) }
            let kind = copy.pageKinds[index]
            let file = kind.file(in: folder, at: index)
            return try await Task.detached(priority: .userInitiated) {
                try kind.read(from: file)
            }.value
        case .local(let document, _, _):
            let data = try await document.pageData(at: index)
            guard let image = ReaderPlatformImage(imageData: data) else {
                throw CocoaError(.fileReadCorruptFile)
            }
            return .image(image)
        }
    }

    func recordDisplayedPage(_ pageIndex: Int, mangaKey: String, chapterKey: String) {
        switch self {
        case .local(let document, let shelfID, let groupID):
            LocalComicReadingPosition.record(pageIndex, url: document.url, shelfID: shelfID, groupID: groupID)
        case .online, .downloaded:
            let progress = CommunityChapterProgress(sourceID: sourceID, mangaKey: mangaKey, chapterKey: chapterKey)
            progress.recordDisplayedPage(pageIndex, pageCount: count, marksCompletion: true, isImageChapter: true)
        }
    }
}

struct MobileMangaPagedReader: View {
    let pageSource: MobileReaderPageSource
    let manga: AidokuMacRunner.Manga
    let chapter: AidokuMacRunner.Chapter
    let nextChapter: AidokuMacRunner.Chapter?
    let preloader: CommunityReaderPreloader
    let rightToLeft: Bool
    let pagedLayout: CommunityMangaPreferences.PagedLayout
    let firstPageAlone: Bool
    let preloadCount: Int
    let animateTurns: Bool
    @Binding var currentIndex: Int
    @Binding var rotations: [Int: CommunityPageRotation]
    let onCurrentImageChange: (UIImage?) -> Void
    let onToggleTools: () -> Void
    let onNextChapter: () -> Void
    let onPreviousChapter: () -> Void

    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var loadedImages: [Int: UIImage] = [:]
    @State private var orientedImages: [Int: UIImage] = [:]
    @State private var loadErrors: [Int: String] = [:]
    @State private var singlePages: Set<Int> = []
    @State private var isZoomed = false
    @State private var retryNonce = 0
    @State private var swipeOffset: CGFloat = 0

    private var pageCount: Int { pageSource.count }

    var body: some View {
        GeometryReader { proxy in
            let pairPages = shouldPairPages(for: proxy.size)
            let spread = CommunityMangaLayoutRules.spread(
                containing: min(max(currentIndex, 0), max(pageCount - 1, 0)),
                pageCount: pageCount,
                pairPages: pairPages,
                singlePages: singlePages,
                firstPageAlone: firstPageAlone
            )
            let ordered = rightToLeft ? Array(spread.reversed()) : Array(spread)

            ZStack {
                if ordered.count == 1, let pageIndex = ordered.first {
                    singlePageSlot(pageIndex)
                } else {
                    HStack(spacing: 4) {
                        ForEach(ordered, id: \.self) { pageIndex in
                            singlePageSlot(pageIndex)
                        }
                    }
                }
            }
            .offset(x: swipeOffset)
            .frame(maxWidth: .infinity, maxHeight: .infinity)
            .contentShape(Rectangle())
            .highPriorityGesture(
                DragGesture(minimumDistance: 28)
                    .onChanged { value in
                        guard !isZoomed, abs(value.translation.width) > abs(value.translation.height) * 1.2 else { return }
                        if animateTurns && !reduceMotion {
                            swipeOffset = value.translation.width * 0.35
                        }
                    }
                    .onEnded { value in
                        defer {
                            withAnimation(.easeOut(duration: 0.16)) { swipeOffset = 0 }
                        }
                        guard !isZoomed,
                              abs(value.translation.width) > 48,
                              abs(value.translation.width) > abs(value.translation.height) * 1.2 else { return }
                        let swipedLeft = value.translation.width < 0
                        let goForward = rightToLeft ? !swipedLeft : swipedLeft
                        if goForward {
                            advance(from: spread)
                        } else {
                            retreat(from: spread)
                        }
                    }
            )
            .task(id: LoadKey(spread: spread, retry: retryNonce, rotations: spreadRotations(spread))) {
                await loadSpread(spread)
            }
            .onChange(of: spread) { _, nextSpread in
                updatePreload(for: nextSpread)
                recordProgress(for: nextSpread)
            }
            .onAppear {
                updatePreload(for: spread)
                recordProgress(for: spread)
            }
        }
    }

    @ViewBuilder
    private func singlePageSlot(_ index: Int) -> some View {
        if let image = orientedImages[index] ?? loadedImages[index] {
            let turn = rotations[index] ?? .original
            MobileZoomablePageView(
                pageID: "\(chapter.key)-\(index)-\(turn.rawValue)",
                image: image,
                onTap: { normalizedX in handleTap(normalizedX) },
                onZoomChange: { zoomed in isZoomed = zoomed }
            )
            .onAppear { onCurrentImageChange(image) }
            .onChange(of: image) { _, latest in onCurrentImageChange(latest) }
        } else if let error = loadErrors[index] {
            VStack(spacing: 12) {
                Image(systemName: "exclamationmark.triangle")
                    .font(.largeTitle)
                    .foregroundStyle(.secondary)
                Text("第 \(index + 1) 页加载失败")
                    .font(.headline)
                Text(error)
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    .multilineTextAlignment(.center)
                    .padding(.horizontal, 24)
                Button("重试") {
                    loadErrors[index] = nil
                    retryNonce &+= 1
                }
                .buttonStyle(.borderedProminent)
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)
            .onTapGesture(perform: onToggleTools)
        } else {
            VStack(spacing: 10) {
                ProgressView()
                Text("正在加载第 \(index + 1) / \(pageCount) 页…")
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)
            .onTapGesture(perform: onToggleTools)
        }
    }

    private func shouldPairPages(for size: CGSize) -> Bool {
        switch pagedLayout {
        case .single: false
        case .double: true
        case .automatic: size.width > size.height && size.width >= 700
        }
    }

    private func handleTap(_ normalizedX: CGFloat) {
        if normalizedX < 0.28 {
            if rightToLeft { advanceFromCurrent() } else { retreatFromCurrent() }
        } else if normalizedX > 0.72 {
            if rightToLeft { retreatFromCurrent() } else { advanceFromCurrent() }
        } else {
            onToggleTools()
        }
    }

    private func advanceFromCurrent() {
        let spread = CommunityMangaLayoutRules.spread(
            containing: currentIndex,
            pageCount: pageCount,
            pairPages: false,
            singlePages: singlePages,
            firstPageAlone: firstPageAlone
        )
        advance(from: spread)
    }

    private func retreatFromCurrent() {
        let spread = CommunityMangaLayoutRules.spread(
            containing: currentIndex,
            pageCount: pageCount,
            pairPages: false,
            singlePages: singlePages,
            firstPageAlone: firstPageAlone
        )
        retreat(from: spread)
    }

    private func advance(from spread: ClosedRange<Int>) {
        if spread.upperBound + 1 < pageCount {
            setIndex(spread.upperBound + 1)
        } else {
            onNextChapter()
        }
    }

    private func retreat(from spread: ClosedRange<Int>) {
        if spread.lowerBound > 0 {
            setIndex(spread.lowerBound - 1)
        } else {
            onPreviousChapter()
        }
    }

    private func setIndex(_ next: Int) {
        if animateTurns && !reduceMotion {
            withAnimation(.easeInOut(duration: 0.18)) {
                currentIndex = next
            }
        } else {
            currentIndex = next
        }
    }

    private func spreadRotations(_ spread: ClosedRange<Int>) -> [Int: CommunityPageRotation] {
        var subset: [Int: CommunityPageRotation] = [:]
        for index in spread {
            if let rotation = rotations[index], rotation != .original {
                subset[index] = rotation
            }
        }
        return subset
    }

    private func loadSpread(_ spread: ClosedRange<Int>) async {
        for index in spread {
            guard (0..<pageCount).contains(index) else { continue }
            if loadedImages[index] == nil {
                do {
                    let loaded = try await pageSource.loadPage(at: index, chapterKey: chapter.key, preloader: preloader)
                    try Task.checkCancellation()
                    if case .image(let image) = loaded {
                        loadedImages[index] = image
                        loadErrors[index] = nil
                        if CommunityMangaLayoutRules.isWidePage(image.pixelSize) {
                            singlePages.insert(index)
                        }
                    } else {
                        loadErrors[index] = "该页面不是图片格式。"
                    }
                } catch is CancellationError {
                    return
                } catch {
                    loadErrors[index] = error.localizedDescription
                }
            }

            guard let base = loadedImages[index] else { continue }
            let rotation = rotations[index] ?? .original
            if rotation == .original {
                orientedImages.removeValue(forKey: index)
            } else if let cg = base.cgImageRepresentation, let rotatedCG = await rotation.pixels(from: cg) {
                guard !Task.isCancelled else { return }
                orientedImages[index] = UIImage(cgImage: rotatedCG)
            }
        }

        if let first = spread.first {
            onCurrentImageChange(orientedImages[first] ?? loadedImages[first])
        }

        let keep = max(0, spread.lowerBound - 2)...min(max(pageCount - 1, 0), spread.upperBound + 2)
        loadedImages = loadedImages.filter { keep.contains($0.key) }
        orientedImages = orientedImages.filter { keep.contains($0.key) }
    }

    private func updatePreload(for spread: ClosedRange<Int>) {
        guard pageCount > 0, let source = pageSource.onlineSource else { return }
        preloader.updateWindow(
            .init(visible: spread, count: max(1, preloadCount)),
            source: source,
            manga: manga,
            chapterKey: chapter.key,
            next: nextChapter
        )
    }

    private func recordProgress(for spread: ClosedRange<Int>) {
        guard pageCount > 0 else { return }
        pageSource.recordDisplayedPage(spread.upperBound, mangaKey: manga.key, chapterKey: chapter.key)
    }

    private struct LoadKey: Equatable {
        let spread: ClosedRange<Int>
        let retry: Int
        let rotations: [Int: CommunityPageRotation]
    }
}
