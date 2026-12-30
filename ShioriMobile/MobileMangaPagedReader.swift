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

    func recordDisplayedPage(_ pageIndex: Int, mangaKey: String, chapter: AidokuMacRunner.Chapter, policy: CommunityReadingPolicy, localShelf: LocalComicShelf) {
        switch self {
        case .local(let document, let shelfID, let groupID):
            guard !document.managed || shelfID.map(localShelf.contains) == true else { return }
            LocalComicReadingPosition.record(pageIndex, url: document.url, shelfID: shelfID, groupID: groupID,
                                             edition: document.shioriEdition)
        case .online, .downloaded:
            let progress = CommunityChapterProgress(sourceID: sourceID, mangaKey: mangaKey, chapterKey: chapter.key)
            progress.recordDisplayedPage(pageIndex, pageCount: count, marksCompletion: true, isImageChapter: true)
            if pageIndex >= 0, pageIndex == count - 1 {
                ReadingTrackerDispatch.finished(sourceID: sourceID, mangaKey: mangaKey, chapter: chapter, policy: policy)
            }
        }
    }
}

struct MobileMangaPagedReader: View {
    let policy: CommunityReadingPolicy
    @EnvironmentObject private var localShelf: LocalComicShelf
    let pageSource: MobileReaderPageSource
    let manga: AidokuMacRunner.Manga
    let chapter: AidokuMacRunner.Chapter
    let nextChapter: AidokuMacRunner.Chapter?
    let preloader: CommunityReaderPreloader
    let rightToLeft: Bool
    let pagedLayout: CommunityMangaPreferences.PagedLayout
    let firstPageAlone: Bool
    var horizontalSpacing: CGFloat = 0
    let preloadCount: Int
    let turnStyle: CommunityMangaTurn.Style?
    let paper: Color
    @Binding var currentIndex: Int
    @Binding var rotations: [Int: CommunityPageRotation]
    @Binding var singlePageOverrides: Set<Int>
    let onSaveImage: (UIImage, Int) -> Void
    let onCurrentImageChange: (UIImage?) -> Void
    var onSpreadPagesChange: (([MobileReaderOCRPageCandidate]) -> Void)? = nil
    var onVisibleSpreadChange: ((ClosedRange<Int>) -> Void)? = nil
    var onZoomStateChange: ((Bool) -> Void)? = nil
    let onToggleTools: () -> Void
    let onNextChapter: () -> Void
    let onPreviousChapter: () -> Void

    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.mangaEnhancement) private var enhancement
    @State private var enhancedPages: [Int: Presentation] = [:]
    @State private var loadedImages: [Int: UIImage] = [:]
    @State private var orientedImages: [Int: UIImage] = [:]
    @State private var loadErrors: [Int: String] = [:]
    @State private var widePages: Set<Int> = []
    // Decoding the preceding spread can reveal a wide page. Do not let that
    // regroup the live spread (or write progress) before the turn lands.
    @State private var previewSingles: Set<Int> = []
    @State private var zoomedPages: Set<Int> = []
    @State private var curl: MobilePaperTurn?
    @State private var prepared: LoadKey?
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
            let preview = curl.map { self.spread(containing: $0.to, pairPages: pairPages, preview: true) }
            let previewKey = preview.map { LoadKey(spread: $0, retry: retryNonce, rotations: spreadRotations($0), enhancement: enhancement) }
            let canCurl = animationStyle == .pageFlip && ready && turn == nil
            let columnWidth = ordered.count == 2 ? proxy.size.width / 2 : proxy.size.width
            let inset = CommunityMangaSpreadLayout.clampedHorizontalMargin(horizontalSpacing, forColumnWidth: columnWidth)

            HStack(spacing: 0) {
                ForEach(ordered, id: \.self) { index in
                    singlePageSlot(index, pairPages: pairPages, horizontalMargin: inset) { point in
                        let slot: CGFloat = index == ordered.first ? 0 : 1
                        guard curl == nil else { return }
                        let x = (slot + point.x) / CGFloat(ordered.count)
                        guard !isZoomed, x < 0.28 || x > 0.72 else { return onToggleTools() }
                        let forward = (x > 0.72) != rightToLeft
                        if canCurl, let next = target(forward, from: spread) {
                            curl = MobilePaperTurn(from: currentIndex, to: next, grip: point.y)
                        } else {
                            navigate(forward: forward, from: spread, pairPages: pairPages)
                        }
                    }
                }
            }
            .overlay {
                if ordered.count == 2 && !isZoomed && ready {
                    LinearGradient(
                        stops: [
                            .init(color: .clear, location: 0.0),
                            .init(color: .black.opacity(0.16), location: 0.40),
                            .init(color: .black.opacity(0.32), location: 0.50),
                            .init(color: .black.opacity(0.16), location: 0.60),
                            .init(color: .clear, location: 1.0)
                        ],
                        startPoint: .leading,
                        endPoint: .trailing
                    )
                    .frame(width: CommunityMangaSpreadLayout.spineShadowWidth(forHorizontalMargin: inset))
                    .allowsHitTesting(false)
                }
            }
            .modifier(MobilePageTransition(
                turn: $turn, ready: ready, paper: paper, dragOffset: swipeOffset
            ) { old in
                artwork(old, in: proxy.size.width)
            })
            .frame(maxWidth: .infinity, maxHeight: .infinity)
            .contentShape(Rectangle())
            .modifier(MobilePaperInteraction(
                turn: $curl, enabled: canCurl, canPreview: ready && turn == nil, zoomed: isZoomed, index: currentIndex,
                rtl: rightToLeft, size: proxy.size, insets: proxy.safeAreaInsets, paper: paper,
                ready: previewKey != nil && prepared == previewKey,
                failed: prepared == previewKey && preview?.contains { loadErrors[$0] != nil } == true,
                target: { target($0, from: spread) },
                navigate: { navigate(forward: $0, from: spread, pairPages: pairPages, afterCurl: $1) },
                slideChanged: { distance in
                    if animationStyle == .slide, turn == nil {
                        let limit = proxy.size.width * 0.32
                        swipeOffset = max(-limit, min(limit, distance * 0.55))
                    }
                }, slideEnded: {
                    if turn == nil && swipeOffset != 0 {
                        withAnimation(.easeOut(duration: 0.16)) { swipeOffset = 0 }
                    }
                }
            ) { page in
                artwork(
                    page == currentIndex ? spread : self.spread(containing: page, pairPages: pairPages, preview: true),
                    in: proxy.size.width
                )
            })
            .task(id: previewKey) {
                guard let previewKey else {
                    prepared = nil
                    previewSingles.removeAll()
                    return
                }
                await loadSpread(previewKey.spread, preview: true)
                guard !Task.isCancelled else { return }
                prepared = previewKey
            }
            .onChange(of: displayed, initial: true) { _, visible in
                if let visible { recordProgress(for: visible) }
            }
            .task(id: LoadKey(spread: spread, retry: retryNonce, rotations: spreadRotations(spread), enhancement: enhancement)) {
                await loadSpread(spread)
            }
            .onChange(of: turn) { if turn == nil { swipeOffset = 0 } }
            .onChange(of: failed) { if failed { turn = nil } }
            .onChange(of: animationStyle) { turn = nil }
            .onChange(of: proxy.size) { turn = nil; swipeOffset = 0 }
            .onChange(of: rightToLeft) { turn = nil; swipeOffset = 0 }
            .onChange(of: horizontalSpacing) { curl = nil; turn = nil; swipeOffset = 0 }
            .onChange(of: spread) { _, nextSpread in
                curl = nil
                zoomedPages = zoomedPages.filter { nextSpread.contains($0) }
                if turn?.to.contains(currentIndex) != true || failed { turn = nil }
                onVisibleSpreadChange?(nextSpread)
                publishSpreadOCRPages(for: nextSpread)
                updatePreload(for: nextSpread)
            }
            .onChange(of: isZoomed, initial: true) { _, zoomed in
                onZoomStateChange?(zoomed)
            }
            .onAppear {
                onVisibleSpreadChange?(spread)
                publishSpreadOCRPages(for: spread)
                updatePreload(for: spread)
            }
        }
        .modifier(CommunityPageOCRPresenter(
            chapter: chapter.key,
            pageIndex: currentIndex,
            sourceContext: CommunityPageOCRSourceContext(
                sourceID: pageSource.sourceID,
                mangaKey: manga.key,
                workTitle: CommunityMangaTitle.cleaned(manga.title, sourceID: pageSource.sourceID),
                chapterTitle: chapter.communityDisplayTitle,
                isPrivate: policy.isPrivate
            )
        ))
    }

    @ViewBuilder
    private func singlePageSlot(_ index: Int, pairPages: Bool, horizontalMargin: CGFloat, onTap: @escaping (CGPoint) -> Void) -> some View {
        if let image = orientedImages[index] ?? loadedImages[index] {
            let turn = rotations[index] ?? .original
            MobileZoomablePageView(
                pageID: "\(chapter.key)-\(index)-\(turn.rawValue)",
                image: displayedImage(image, at: index),
                horizontalMargin: horizontalMargin,
                onTap: onTap,
                onZoomChange: { zoomed in
                    if zoomed { zoomedPages.insert(index); swipeOffset = 0 }
                    else { zoomedPages.remove(index) }
                }
            )
            .contextMenu {
                if pairPages { singlePageMenu(for: index) }
                CommunityPageOCRButton(image: image, pageNumber: index + 1)
                Button("保存图片", systemImage: "square.and.arrow.down") {
                    onSaveImage(image, index)
                }
            }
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
                .buttonStyle(.glassProminent)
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

    @ViewBuilder
    private func singlePageMenu(for index: Int) -> some View {
        if singlePageOverrides.contains(index) {
            Button("取消单独展示", systemImage: "book.pages") {
                setSinglePage(index, enabled: false)
            }
        } else if widePages.contains(index) || (index == 0 && firstPageAlone) {
            Button(widePages.contains(index) ? "宽图自动单独展示" : "首页已单独展示", systemImage: "rectangle.portrait") {}
                .disabled(true)
        } else {
            Button("单独展示此页", systemImage: "rectangle.portrait") {
                setSinglePage(index, enabled: true)
            }
        }
    }

    private func setSinglePage(_ index: Int, enabled: Bool) {
        // Reflow around the pressed image, not the leading page of the old spread.
        curl = nil
        turn = nil
        swipeOffset = 0
        currentIndex = index
        if enabled { singlePageOverrides.insert(index) }
        else { singlePageOverrides.remove(index) }
        guard policy.recordsActivity else { return }
        CommunityChapterProgress(sourceID: pageSource.sourceID, mangaKey: manga.key, chapterKey: chapter.key)
            .saveSinglePageOverrides(singlePageOverrides)
    }

    private func shouldPairPages(for size: CGSize) -> Bool {
        switch pagedLayout {
        case .single: false
        case .double: true
        case .automatic: size.width > size.height && size.width >= 700
        }
    }

    private func spread(containing index: Int, pairPages: Bool, preview: Bool = false) -> ClosedRange<Int> {
        let singles = widePages.union(singlePageOverrides)
        return CommunityMangaLayoutRules.spread(
            containing: min(max(index, 0), max(pageCount - 1, 0)), pageCount: pageCount,
            pairPages: pairPages, singlePages: preview ? singles.union(previewSingles) : singles,
            firstPageAlone: firstPageAlone
        )
    }

    private func target(_ forward: Bool, from visible: ClosedRange<Int>) -> Int? {
        let next = forward ? visible.upperBound + 1 : visible.lowerBound - 1
        return (0..<pageCount).contains(next) ? next : nil
    }

    private func artwork(_ old: ClosedRange<Int>, in viewportWidth: CGFloat) -> some View {
        let ordered = rightToLeft ? Array(old.reversed()) : Array(old)
        let inset = CommunityMangaSpreadLayout.clampedHorizontalMargin(
            horizontalSpacing,
            forColumnWidth: ordered.count == 2 ? viewportWidth / 2 : viewportWidth
        )
        return HStack(spacing: 0) {
            ForEach(ordered, id: \.self) { index in
                if let image = orientedImages[index] ?? loadedImages[index] {
                    Image(uiImage: displayedImage(image, at: index)).resizable().scaledToFit()
                        .padding(.horizontal, inset)
                        .frame(maxWidth: .infinity, maxHeight: .infinity)
                }
            }
        }
    }

    private func navigate(forward: Bool, from visible: ClosedRange<Int>, pairPages: Bool, afterCurl: Bool = false) {
        guard turn == nil, !isZoomed else { return }
        // A second tap while waiting for the next image must not skip a page or chapter.
        let next = forward ? visible.upperBound + 1 : visible.lowerBound - 1
        if !visible.allSatisfy({ loadedImages[$0] != nil }) {
            guard visible.contains(where: { loadErrors[$0] != nil }), (0..<pageCount).contains(next) else { return }
        }
        guard next >= 0 else { return onPreviousChapter() }
        guard next < pageCount else { return onNextChapter() }
        if !afterCurl, let style = animationStyle, style == .slide, visible.allSatisfy({ loadedImages[$0] != nil }) {
            turn = CommunityMangaTurn(
                from: visible, to: spread(containing: next, pairPages: pairPages),
                rightToLeft: rightToLeft, style: style
            )
        } else {
            turn = nil
        }
        if afterCurl { widePages.formUnion(previewSingles) }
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

    private func loadSpread(_ spread: ClosedRange<Int>, preview: Bool = false) async {
        guard !Task.isCancelled else { return }
        for index in spread {
            guard (0..<pageCount).contains(index) else { continue }
            var decoded = loadedImages[index]
            if decoded == nil {
                do {
                    let loaded = try await pageSource.loadPage(at: index, chapterKey: chapter.key, preloader: preloader)
                    try Task.checkCancellation()
                    if case .image(let image) = loaded {
                        decoded = image
                        loadErrors[index] = nil
                    } else {
                        loadErrors[index] = "该页面不是图片格式。"
                    }
                } catch {
                    guard !Task.isCancelled else { return }
                    loadErrors[index] = error.localizedDescription
                }
            }

            guard let base = decoded else { continue }
            if CommunityMangaLayoutRules.isWidePage(base.pixelSize) {
                if preview { previewSingles.insert(index) } else { widePages.insert(index) }
            }
            let rotation = rotations[index] ?? .original
            if let ready = enhancedPages[index], ready.matches(base, rotation, enhancement) { continue }
            var oriented: UIImage?
            if rotation != .original, let cg = base.cgImageRepresentation, let rotatedCG = await rotation.pixels(from: cg) {
                oriented = UIImage(cgImage: rotatedCG)
            }
            var presentation: Presentation?
            if enhancement != .init() {
                let output = await enhancement.apply(to: oriented ?? base)
                presentation = Presentation(base: base, rotation: rotation, recipe: enhancement, image: output)
            }
            guard !Task.isCancelled else { return }
            // Publish the decoded page and its presentation together, including curl previews.
            loadedImages[index] = base
            orientedImages[index] = oriented
            enhancedPages[index] = presentation
        }

        guard !preview, !Task.isCancelled else { return }
        if let first = spread.first {
            onCurrentImageChange(orientedImages[first] ?? loadedImages[first])
        }
        onVisibleSpreadChange?(spread)
        publishSpreadOCRPages(for: spread)

        let keep = max(0, spread.lowerBound - 2)...min(max(pageCount - 1, 0), spread.upperBound + 2)
        loadErrors = loadErrors.filter { keep.contains($0.key) }
        loadedImages = loadedImages.filter { keep.contains($0.key) }
        orientedImages = orientedImages.filter { keep.contains($0.key) }
        enhancedPages = enhancedPages.filter { keep.contains($0.key) && $0.value.recipe == enhancement }
    }

    private func publishSpreadOCRPages(for spread: ClosedRange<Int>) {
        let candidates: [MobileReaderOCRPageCandidate] = spread.compactMap { index in
            guard let image = orientedImages[index] ?? loadedImages[index] else { return nil }
            return MobileReaderOCRPageCandidate(pageNumber: index + 1, image: image)
        }
        if !candidates.isEmpty {
            onSpreadPagesChange?(candidates)
        }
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
        policy.record { pageSource.recordDisplayedPage(spread.upperBound, mangaKey: manga.key, chapter: chapter, policy: policy, localShelf: localShelf) }
    }

    private struct Presentation {
        let base: UIImage
        let rotation: CommunityPageRotation
        let recipe: CommunityImageEnhancement
        let image: UIImage

        func matches(_ original: UIImage, _ turn: CommunityPageRotation, _ settings: CommunityImageEnhancement) -> Bool {
            base === original && rotation == turn && recipe == settings
        }
    }

    private func displayedImage(_ source: UIImage, at index: Int) -> UIImage {
        guard let page = enhancedPages[index], let base = loadedImages[index],
              page.matches(base, rotations[index] ?? .original, enhancement) else { return source }
        return page.image
    }

    private struct LoadKey: Equatable {
        let spread: ClosedRange<Int>
        let retry: Int
        let rotations: [Int: CommunityPageRotation]
        let enhancement: CommunityImageEnhancement
    }
}
