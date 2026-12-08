import AidokuRunner
import AppKit
import SwiftUI

@MainActor
@Observable
final class CommunityReaderSessions {
    struct Session {
        let origin: CommunityPageView.Origin
        let manga: AidokuRunner.Manga
        let chapter: AidokuRunner.Chapter
        let chapters: [AidokuRunner.Chapter]
        let onClose: () -> Void
    }

    private(set) var sessions: [UUID: Session] = [:]

    func open(
        _ origin: CommunityPageView.Origin,
        manga: AidokuRunner.Manga,
        chapter: AidokuRunner.Chapter,
        chapters: [AidokuRunner.Chapter],
        using openWindow: OpenWindowAction,
        onClose: @escaping () -> Void = {}
    ) {
        let id = UUID()
        let opener = NSApp.keyWindow
        sessions[id] = Session(origin: origin, manga: manga, chapter: chapter, chapters: chapters) { [weak opener] in
            onClose()
            // Let AppKit finish closing the reader before returning focus to its opener.
            DispatchQueue.main.async { [weak opener] in
                if let opener, opener.isVisible { opener.makeKeyAndOrderFront(nil) }
            }
        }
        openWindow(id: CommunityReaderWindow.sceneID, value: id)
    }

    func close(_ id: UUID) {
        sessions.removeValue(forKey: id)?.onClose()
    }
}

struct CommunityReaderWindow: View {
    static let sceneID = "community-reader"

    let id: UUID
    let session: CommunityReaderSessions.Session

    @Environment(\.dismissWindow) private var dismissWindow
    @State private var chapter: AidokuRunner.Chapter
    @State private var showsTools = false

    init(id: UUID, session: CommunityReaderSessions.Session) {
        self.id = id
        self.session = session
        _chapter = State(initialValue: session.chapter)
    }

    var body: some View {
        CommunityPageView(
            origin: session.origin,
            manga: session.manga,
            chapter: chapter,
            chapters: session.chapters,
            showsTools: showsTools,
            onToggleTools: toggleTools,
            onSelectChapter: { chapter = $0 },
            onBack: close
        )
        .id(chapter.key)
        .frame(minWidth: 480, minHeight: 340)
        .navigationTitle(session.manga.title)
        .focusedSceneValue(\.communityToggleReaderTools, toggleTools)
        .onExitCommand(perform: close)
    }

    private func toggleTools() { showsTools.toggle() }

    private func close() { dismissWindow(id: Self.sceneID, value: id) }
}

private struct CommunityToggleReaderTools: FocusedValueKey {
    typealias Value = () -> Void
}

private extension FocusedValues {
    var communityToggleReaderTools: (() -> Void)? {
        get { self[CommunityToggleReaderTools.self] }
        set { self[CommunityToggleReaderTools.self] = newValue }
    }
}

struct CommunityReaderCommands: Commands {
    @FocusedValue(\.communityToggleReaderTools) private var toggleTools

    var body: some Commands {
        // Reader scenes can only be opened by supplying an active session.
        CommandGroup(replacing: .newItem) { }
        CommandMenu("阅读") {
            Button("显示／隐藏阅读工具") { toggleTools?() }
                .keyboardShortcut("t", modifiers: [.command, .option])
                .disabled(toggleTools == nil)
        }
    }
}
