import SwiftUI
import UniformTypeIdentifiers

struct LocalReaderView: View {
    @EnvironmentObject private var shelf: LocalComicShelf
    @Environment(CommunityReaderPresentation.self) private var reader
    @AppStorage("reader.lastComicBookmark") private var lastComicBookmark = Data()
    @State private var isPickingFile = false
    @State private var opening: Task<Void, Never>?
    @State private var document: LocalComicDocument?
    @State private var errorMessage: String?

    private let cbzType = UTType(filenameExtension: "cbz") ?? .zip

    var body: some View {
        Group {
            if opening != nil {
                ProgressView("正在打开漫画…")
            } else if let document {
                ContentUnavailableView {
                    Label(document.title, systemImage: "book.closed")
                } description: {
                    Text("共 \(document.pageCount.formatted()) 页")
                } actions: {
                    Button("继续阅读") { open(document.url) }
                        .buttonStyle(.glassProminent)
                    if shelf.entry(for: document.url) == nil {
                        Button("加入书库") {
                            do { try shelf.addWhileReading(LocalComicPlayback(document: document, shelfID: nil)) }
                            catch { errorMessage = "未能加入书库：\(error.localizedDescription)" }
                        }
                        .buttonStyle(.glass)
                    }
                }
            } else {
                ContentUnavailableView {
                    Label("本地阅读", systemImage: "book")
                } description: {
                    Text("打开 CBZ、ZIP 或装有漫画图片的文件夹。")
                } actions: {
                    Button("打开漫画…") { isPickingFile = true }
                }
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .navigationTitle("本地阅读")
        .toolbar {
            ToolbarItemGroup(placement: .primaryAction) {
                if !lastComicBookmark.isEmpty {
                    Button("继续上次阅读", systemImage: "clock", action: reopenLastComic)
                        .labelStyle(.iconOnly)
                        .disabled(opening != nil)
                }
                Button("打开漫画…", systemImage: "folder") { isPickingFile = true }
                    .labelStyle(.iconOnly)
                    .keyboardShortcut("o", modifiers: .command)
                    .disabled(opening != nil)
            }
        }
        .fileImporter(isPresented: $isPickingFile, allowedContentTypes: [.folder, .zip, cbzType]) { result in
            do { open(try result.get()) }
            catch { errorMessage = error.localizedDescription }
        }
        .alert("本地阅读", isPresented: Binding(get: { errorMessage != nil }, set: { if !$0 { errorMessage = nil } })) {
            Button("好") { errorMessage = nil }
        } message: {
            Text(errorMessage ?? "")
        }
        .onDisappear { opening?.cancel() }
    }

    private func reopenLastComic() {
        do { open(try LocalComicShelf.resolve(lastComicBookmark).url) }
        catch { errorMessage = "打不开上次的漫画，请用「打开漫画…」重新选择。" }
    }

    private func open(_ url: URL) {
        guard opening == nil, reader.session == nil else { return }
        errorMessage = nil
        opening = Task { @MainActor in
            defer { opening = nil }
            do {
                let saved = shelf.entry(for: url)
                let book: LocalComicDocument
                if let saved { book = try await shelf.loadDocument(for: saved) }
                else { book = try await LocalComicDocument.open(url: url) }
                try Task.checkCancellation()
                document = book
                if let bookmark = try? LocalComicShelf.bookmark(for: book.url) { lastComicBookmark = bookmark }
                reader.openLocal(book, shelfID: saved?.id)
            } catch {
                if !Task.isCancelled { errorMessage = "无法打开漫画：\(error.localizedDescription)" }
            }
        }
    }
}
