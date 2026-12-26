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
    let turnStyle: CommunityMangaTurn.Style?
    let paper: Color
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
    @State private var zoomedPages: Set<Int> = []
    @GestureState private var dragging = false
    private var isZoomed: Bool { !zoomedPages.isEmpty }
    @State private var retryNonce = 0
    @State private var swipeOffset: CGFloat = 0
    @State private var turn: CommunityMangaTurn?

    private var animationStyle: CommunityMangaTurn.Style? { reduceMotion ? nil : turnStyle }

    private var pageCount: Int { pageSource.count }

    var body: some View {
        GeometryReader { proxy in
            let pairPages = shouldPairPages(for: proxy.size)
            let spread = spread(containing: currentIndex, pairPages: pairPages)
            let ordered = rightToLeft ? Array(spread.reversed()) : Array(spread)
            let failed = spread.contains { loadErrors[$0] != nil }
            let ready = spread.allSatisfy { loadedImages[$0] != nil }
            let displayed = ready && turn == nil ? spread : nil

            HStack(spacing: 4) {
                ForEach(ordered, id: \.self) { index in
                    singlePageSlot(index) { x in
                        let slot: CGFloat = index == ordered.first ? 0 : 1
                        handleTap((slot + x) / CGFloat(ordered.count), from: spread, pairPages: pairPages)
                    }
                }
            }
            .modifier(MobilePageTransition(
                turn: $turn, ready: ready, paper: paper, dragOffset: swipeOffset
            ) { old in
                HStack(spacing: 4) {
                    ForEach(rightToLeft ? Array(old.reversed()) : Array(old), id: \.self) { index in
                        if let image = orientedImages[index] ?? loadedImages[index] {
                            Image(uiImage: image).resizable().scaledToFit()
                                .frame(maxWidth: .infinity, maxHeight: .infinity)
                        }
                    }
                }
            })
            .frame(maxWidth: .infinity, maxHeight: .infinity)
            .contentShape(Rectangle())
            .highPriorityGesture(
                DragGesture(minimumDistance: 28)
                    .updating($dragging) { _, state, _ in state = true }
                    .onChanged { value in
                        guard !isZoomed, abs(value.translation.width) > abs(value.translation.height) * 1.2 else { return }
                        if animationStyle == .slide, turn == nil {
                            let limit = proxy.size.width * 0.32
                            swipeOffset = max(-limit, min(limit, value.translation.width * 0.55))
                        }
                    }
                    .onEnded { value in
                        defer {
                            if turn == nil {
                                withAnimation(.easeOut(duration: 0.16)) { swipeOffset = 0 }
                            }
                        }
                        guard !isZoomed,
                              abs(value.translation.width) > 48,
                              abs(value.translation.width) > abs(value.translation.height) * 1.2 else { return }
                        navigate(forward: (value.translation.width < 0) != rightToLeft, from: spread, pairPages: pairPages)
                    },
                including: isZoomed ? .subviews : .all
            )
            .onChange(of: dragging) {
                if !dragging && turn == nil && swipeOffset != 0 {
                    withAnimation(.easeOut(duration: 0.16)) { swipeOffset = 0 }
                }
            }
            .onChange(of: displayed, initial: true) { _, visible in
                if let visible { recordProgress(for: visible) }
            }
            .task(id: LoadKey(spread: spread, retry: retryNonce, rotations: spreadRotations(spread))) {
                await loadSpread(spread)
            }
            .onChange(of: turn) { if turn == nil { swipeOffset = 0 } }
            .onChange(of: failed) { if failed { turn = nil } }
            .onChange(of: animationStyle) { turn = nil }
            .onChange(of: proxy.size) { turn = nil; swipeOffset = 0 }
            .onChange(of: rightToLeft) { turn = nil; swipeOffset = 0 }
            .onChange(of: spread) { _, nextSpread in
                zoomedPages = zoomedPages.filter { nextSpread.contains($0) }
                if turn?.to.contains(currentIndex) != true || failed { turn = nil }
                updatePreload(for: nextSpread)
            }
            .onAppear {
                updatePreload(for: spread)
            }
        }
    }

    @ViewBuilder
    private func singlePageSlot(_ index: Int, onTap: @escaping (CGFloat) -> Void) -> some View {
        if let image = orientedImages[index] ?? loadedImages[index] {
            let turn = rotations[index] ?? .original
            MobileZoomablePageView(
                pageID: "\(chapter.key)-\(index)-\(turn.rawValue)",
                image: image,
                onTap: onTap,
                onZoomChange: { zoomed in
                    if zoomed { zoomedPages.insert(index); swipeOffset = 0 }
                    else { zoomedPages.remove(index) }
                }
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

    private func spread(containing index: Int, pairPages: Bool) -> ClosedRange<Int> {
        CommunityMangaLayoutRules.spread(
            containing: min(max(index, 0), max(pageCount - 1, 0)), pageCount: pageCount,
            pairPages: pairPages, singlePages: singlePages, firstPageAlone: firstPageAlone
        )
    }

    private func handleTap(_ x: CGFloat, from spread: ClosedRange<Int>, pairPages: Bool) {
        guard !isZoomed, x < 0.28 || x > 0.72 else { return onToggleTools() }
        navigate(forward: (x > 0.72) != rightToLeft, from: spread, pairPages: pairPages)
    }

    private func navigate(forward: Bool, from visible: ClosedRange<Int>, pairPages: Bool) {
        guard turn == nil, !isZoomed else { return }
        // A second tap while waiting for the next image must not skip a page or chapter.
        let next = forward ? visible.upperBound + 1 : visible.lowerBound - 1
        if !visible.allSatisfy({ loadedImages[$0] != nil }) {
            guard visible.contains(where: { loadErrors[$0] != nil }), (0..<pageCount).contains(next) else { return }
        }
        guard next >= 0 else { return onPreviousChapter() }
        guard next < pageCount else { return onNextChapter() }
        if let style = animationStyle, !isZoomed, visible.allSatisfy({ loadedImages[$0] != nil }) {
            turn = CommunityMangaTurn(
                from: visible, to: spread(containing: next, pairPages: pairPages),
                rightToLeft: rightToLeft, style: style
            )
        } else {
            turn = nil
        }
        currentIndex = next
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
                    guard !Task.isCancelled else { return }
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
        loadErrors = loadErrors.filter { keep.contains($0.key) }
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
