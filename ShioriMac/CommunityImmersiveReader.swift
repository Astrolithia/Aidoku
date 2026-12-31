import AidokuMacRunner
import AppKit
import SwiftUI

struct CommunityMangaChapterTurn {
    let image: NSImage
    let style: CommunityMangaTurn.Style
    let rightToLeft: Bool
    let grip: CommunityMangaCurlGeometry.Grip
}

enum CommunityReaderChapterHandoff {
    case webtoon(CommunityWebtoonHandoff)
    case manga(CommunityMangaChapterTurn)
}

@MainActor
@Observable
final class CommunityReaderPresentation {
    struct Session: Identifiable {
        let id = UUID()
        let policy = CommunityReadingPolicy()
        let origin: CommunityPageView.Origin
        let manga: AidokuMacRunner.Manga
        let chapter: AidokuMacRunner.Chapter
        let chapters: [AidokuMacRunner.Chapter]
        let openedFromDetails: Bool
        let originForChapter: (AidokuMacRunner.Chapter) -> CommunityPageView.Origin
        let preloader: CommunityReaderPreloader
        let onClose: () -> Void
    }

    private(set) var session: Session?

    func open(
        _ origin: CommunityPageView.Origin,
        manga: AidokuMacRunner.Manga,
        chapter: AidokuMacRunner.Chapter,
        chapters: [AidokuMacRunner.Chapter],
        openedFromDetails: Bool = false,
        originForChapter: ((AidokuMacRunner.Chapter) -> CommunityPageView.Origin)? = nil,
        onClose: @escaping () -> Void = {}
    ) {
        guard session == nil else { return }
        session = Session(
            origin: origin, manga: manga, chapter: chapter, chapters: chapters,
            openedFromDetails: openedFromDetails, originForChapter: originForChapter ?? { _ in origin },
            preloader: CommunityReaderPreloader(chapterKey: chapter.key), onClose: onClose
        )
    }

    func openLocal(_ document: LocalComicDocument, shelfID: LocalComicShelf.Entry.ID?) {
        let manga = AidokuMacRunner.Manga(sourceKey: LocalComicDocument.sourceID, key: document.readingKey, title: document.title)
        let chapter = AidokuMacRunner.Chapter(key: "local-pages", title: document.title)
        let playback = LocalComicPlayback(document: document, shelfID: shelfID)
        open(.local(playback), manga: manga, chapter: chapter, chapters: [chapter], openedFromDetails: true)
    }

    func close() {
        let closing = session
        session = nil
        closing?.preloader.close()
        closing?.onClose()
    }
}

struct CommunityImmersiveReader: View {
    let session: CommunityReaderPresentation.Session
    let onClose: () -> Void
    let onShowSynopsis: () -> Void

    private struct ChapterRoute {
        let origin: CommunityPageView.Origin
        let chapter: AidokuMacRunner.Chapter
        let entry: CommunityReaderChapterEntry
        var handoff: CommunityReaderChapterHandoff?
    }

    @Environment(\.colorScheme) private var colorScheme
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @EnvironmentObject private var downloads: CommunityDownloads
    @EnvironmentObject private var localShelf: LocalComicShelf
    @State private var route: ChapterRoute

    private var managedCopyRemoved: Bool {
        guard case .local(let playback) = route.origin, playback.document.managed,
              let id = playback.shelfID else { return false }
        return !localShelf.contains(id)
    }

    @State private var showsTools = true
    @State private var showsOCRInspector = false

    init(
        session: CommunityReaderPresentation.Session,
        onClose: @escaping () -> Void,
        onShowSynopsis: @escaping () -> Void
    ) {
        self.session = session
        self.onClose = onClose
        self.onShowSynopsis = onShowSynopsis
        _route = State(initialValue: ChapterRoute(origin: session.origin, chapter: session.chapter, entry: .resume))
    }

    var body: some View {
        let current = route
        CommunityPageView(
            policy: session.policy,
            origin: current.origin,
            originForChapter: session.originForChapter,
            manga: session.manga,
            chapter: current.chapter,
            chapters: session.chapters,
            preloader: session.preloader,
            showsTools: showsTools,
            showsOCRInspector: showsOCRInspector,
            chapterEntry: current.entry,
            chapterHandoff: current.handoff,
            onToggleTools: toggleTools,
            onSetToolsVisible: setToolsVisible,
            onToggleOCRInspector: toggleOCRInspector,
            onSelectChapter: { next, entry, handoff in
                guard route.chapter.key == current.chapter.key else { return }
                session.preloader.enterChapter(next.key)
                route = ChapterRoute(origin: session.originForChapter(next), chapter: next, entry: entry, handoff: handoff)
            },
            onBack: onClose,
            onShowSynopsis: onShowSynopsis
        )
        .id(current.chapter.key)
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .background(ShioriMacPalette.canvas(for: colorScheme))
        .navigationTitle(CommunityMangaTitle.cleaned(session.manga.title, sourceID: session.origin.sourceID))
        .focusedSceneValue(\.communityReaderActions, CommunityReaderActions(
            toggleTools: toggleTools,
            toggleOCRInspector: toggleOCRInspector,
            toggleBookmark: { NotificationCenter.default.post(name: .shioriReaderToggleBookmark, object: session.id) },
            close: onClose
        ))
        .onExitCommand {
            if showsOCRInspector {
                toggleOCRInspector()
            } else {
                onClose()
            }
        }
        .modifier(DAVReaderTrigger(policy: session.policy))
        .onChange(of: managedCopyRemoved, initial: true) { _, removed in
            if removed { onClose() }
        }
        .onChange(of: currentCopyID, initial: true) { _, id in downloads.trackReader(session.id, folderID: id) }
        .onDisappear { downloads.trackReader(session.id, folderID: nil) }
    }

    private var currentCopyID: UUID? {
        if case .downloaded(let copy) = route.origin { return copy.folderID }
        return nil
    }

    private func toggleTools() {
        setToolsVisible(!showsTools)
    }

    private func setToolsVisible(_ visible: Bool) {
        guard showsTools != visible else { return }
        if reduceMotion {
            showsTools = visible
        } else {
            withAnimation(.easeInOut(duration: 0.22)) {
                showsTools = visible
            }
        }
    }

    private func toggleOCRInspector() {
        let next = !showsOCRInspector
        if reduceMotion {
            showsOCRInspector = next
            if next { showsTools = true }
        } else {
            withAnimation(.snappy(duration: 0.26, extraBounce: 0.02)) {
                showsOCRInspector = next
                if next { showsTools = true }
            }
        }
    }
}

extension Notification.Name {
    static let shioriReaderToggleBookmark = Notification.Name("com.astrolithia.ShioriMac.readerToggleBookmark")
}

private struct CommunityReaderActions: FocusedValueKey {
    typealias Value = Self
    let toggleTools: () -> Void
    let toggleOCRInspector: () -> Void
    let toggleBookmark: () -> Void
    let close: () -> Void
}

private extension FocusedValues {
    var communityReaderActions: CommunityReaderActions? {
        get { self[CommunityReaderActions.self] }
        set { self[CommunityReaderActions.self] = newValue }
    }
}

struct CommunityReaderCommands: Commands {
    @FocusedValue(\.communityReaderActions) private var actions

    var body: some Commands {
        CommandMenu("阅读") {
            Button("显示／隐藏阅读工具") { actions?.toggleTools() }
                .keyboardShortcut("t", modifiers: [.command, .option])
                .disabled(actions == nil)
            Button("页面识别与查词") { actions?.toggleOCRInspector() }
                .keyboardShortcut("f", modifiers: [.command])
                .disabled(actions == nil)
            Button("添加／移除当前页书签") { actions?.toggleBookmark() }
                .keyboardShortcut("d", modifiers: [.command])
                .disabled(actions == nil)
            Button("退出阅读") { actions?.close() }
                .keyboardShortcut(actions == nil ? nil : KeyboardShortcut("q", modifiers: []))
                .disabled(actions == nil)
        }
    }
}
