import ImageIO
import SwiftUI
#if os(macOS)
import AppKit
#else
import UIKit
#endif

private struct OCRPage: Identifiable {
    let id = UUID()
    let image: ReaderPlatformImage
    let number: Int

    var orientation: CGImagePropertyOrientation {
        #if os(iOS)
        switch image.imageOrientation {
        case .up: .up
        case .down: .down
        case .left: .left
        case .right: .right
        case .upMirrored: .upMirrored
        case .downMirrored: .downMirrored
        case .leftMirrored: .leftMirrored
        case .rightMirrored: .rightMirrored
        @unknown default: .up
        }
        #else
        .up
        #endif
    }
}

private extension EnvironmentValues {
    @Entry var requestedOCRPage: Binding<OCRPage?> = .constant(nil)
}

struct CommunityPageOCRButton: View {
    let image: ReaderPlatformImage
    let pageNumber: Int
    @Environment(\.requestedOCRPage) private var request

    var body: some View {
        Button("识别文字", systemImage: "text.viewfinder") {
            request.wrappedValue = OCRPage(image: image, number: pageNumber)
        }
    }
}

struct CommunityPageOCRSourceContext: Sendable {
    let workKey: String
    let workTitle: String
    let chapterTitle: String
    let isPrivate: Bool

    init(sourceID: String, mangaKey: String, workTitle: String, chapterTitle: String, isPrivate: Bool) {
        self.workKey = CommunityVocabularyBook.opaqueWorkKey(sourceID: sourceID, mangaKey: mangaKey)
        self.workTitle = workTitle
        self.chapterTitle = chapterTitle
        self.isPrivate = isPrivate
    }

    func vocabularySource(pageNumber: Int) -> CommunityVocabularyBook.Source {
        CommunityVocabularyBook.Source(
            workKey: workKey,
            workTitle: workTitle,
            chapterTitle: chapterTitle,
            pageNumber: pageNumber
        )
    }
}

/// Own the sheet above the lazy rows and their short-lived context menus.
struct CommunityPageOCRPresenter: ViewModifier {
    let chapter: String
    let pageIndex: Int?
    var sourceContext: CommunityPageOCRSourceContext? = nil
    var pause: () -> Void = {}
    @State private var page: OCRPage?

    func body(content: Content) -> some View {
        content
            .environment(\.requestedOCRPage, $page)
            .onChange(of: page?.id) { if page != nil { pause() } }
            .onChange(of: chapter) { page = nil }
            .onChange(of: pageIndex) { page = nil }
            .sheet(item: $page) { selected in
                OCRSheet(page: selected, sourceContext: sourceContext).id(selected.id)
            }
    }
}

private struct OCRSheet: View {
    let page: OCRPage
    let sourceContext: CommunityPageOCRSourceContext?
    @Environment(\.dismiss) private var dismiss
    @State private var language = CommunityPageOCR.Language.automatic
    @State private var attempt = 0

    var body: some View {
        NavigationStack {
            VStack(spacing: 12) {
                HStack {
                    Text("第 \(page.number) 页").foregroundStyle(.secondary)
                    Spacer()
                    Picker("识别语言", selection: $language) {
                        ForEach(CommunityPageOCR.Language.allCases, id: \.self) { Text($0.rawValue).tag($0) }
                    }
                    .pickerStyle(.menu)
                    .fixedSize()
                }
                Divider()
                OCRRecognition(page: page, language: language, sourceContext: sourceContext, retry: { attempt += 1 })
                    .id("\(language.rawValue):\(attempt)")
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
                Divider()
                Label("在本机识别，不自动保存识别历史；仅在你点击「记生词」时写入本机生词本。竖排文字的顺序可能有误。", systemImage: "lock")
                    .font(.footnote).foregroundStyle(.secondary)
                    .frame(maxWidth: .infinity, alignment: .leading)
            }
            .padding()
            .navigationTitle("识别文字")
            #if os(iOS)
            .navigationBarTitleDisplayMode(.inline)
            #endif
            .toolbar {
                ToolbarItem(placement: .confirmationAction) {
                    Button("完成") { dismiss() }.keyboardShortcut(.cancelAction)
                }
            }
        }
        #if os(macOS)
        .frame(minWidth: 440, idealWidth: 520, minHeight: 380, idealHeight: 540)
        #else
        .presentationDetents([.medium, .large])
        .presentationDragIndicator(.visible)
        #endif
    }
}

private struct OCRRecognition: View {
    enum Result {
        case running
        case text(String)
        case unavailable(String, String)
    }

    let page: OCRPage
    let language: CommunityPageOCR.Language
    let sourceContext: CommunityPageOCRSourceContext?
    let retry: () -> Void
    @State private var result = Result.running

    var body: some View {
        Group {
            switch result {
            case .running:
                ProgressView("正在识别本页文字…")
            case .text(let text):
                OCRResultText(
                    text: text,
                    pageNumber: page.number,
                    language: language,
                    sourceContext: sourceContext
                )
            case .unavailable(let title, let reason):
                ContentUnavailableView {
                    Label(title, systemImage: "text.viewfinder")
                } description: {
                    Text(reason)
                } actions: {
                    Button("重新识别", action: retry)
                }
            }
        }
        .task {
            guard case .running = result else { return }
            do {
                guard let cg = page.image.cgImageRepresentation else { throw CommunityPageOCR.Failure.invalidImage }
                let text = try await CommunityPageOCR.recognize(cg, orientation: page.orientation, language: language)
                guard !Task.isCancelled else { return }
                result = text.isEmpty ? .unavailable("未识别到文字", "可以切换识别语言，或检查页面方向。") : .text(text)
            } catch {
                guard !Task.isCancelled else { return }
                switch error {
                case CommunityPageOCR.Failure.unsupported:
                    result = .unavailable("此设备不支持该语言", "请切换识别语言或选择自动。")
                case CommunityPageOCR.Failure.invalidImage:
                    result = .unavailable("无法处理这张图片", "原图尺寸过大、过长或无法解码。")
                default:
                    result = .unavailable("文字识别失败", "请切换识别语言或稍后重试。")
                }
            }
        }
    }
}

private struct OCRResultText: View {
    let text: String
    let pageNumber: Int
    let language: CommunityPageOCR.Language
    let sourceContext: CommunityPageOCRSourceContext?

    @State private var selection = ""
    @State private var copied = false
    @State private var savedBanner: String?
    @State private var vocabularyDraft: VocabularySheetItem?
    @State private var offlineTerm: LookupTerm?
    @State private var pendingDraft: VocabularySheetItem?
    #if os(iOS)
    @State private var lookup: LookupTerm?
    #endif
    private struct LookupTerm: Identifiable {
        let id = UUID()
        let value: String
    }

    private struct VocabularySheetItem: Identifiable {
        let id = UUID()
        let draft: CommunityVocabularyBook.Draft
        let isPrivateOrigin: Bool
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack {
                Text("选中一段文字可复制、查词或加入生词本")
                    .font(.callout)
                    .foregroundStyle(.secondary)
                Spacer()
                if let savedBanner {
                    Label(savedBanner, systemImage: "checkmark.circle.fill")
                        .font(.caption)
                        .foregroundStyle(.green)
                }
            }
            OCRSelectableText(text: text, selection: $selection)
                .frame(maxWidth: .infinity, maxHeight: .infinity)
            HStack(spacing: 8) {
                Button {
                    let value = selection.isEmpty ? text : selection
                    #if os(macOS)
                    NSPasteboard.general.clearContents()
                    copied = NSPasteboard.general.setString(value, forType: .string)
                    #else
                    UIPasteboard.general.string = value
                    copied = true
                    #endif
                } label: {
                    Label(copied ? "已复制" : (selection.isEmpty ? "复制全部" : "复制选区"),
                          systemImage: copied ? "checkmark" : "doc.on.doc")
                }
                .onChange(of: selection) {
                    copied = false
                    savedBanner = nil
                }

                Button {
                    vocabularyDraft = makeDraft(for: selection)
                } label: {
                    Label(selection.isEmpty ? "存笔记" : "记生词", systemImage: "text.badge.plus")
                }

                Spacer()
                #if os(macOS)
                Button("离线查词") { offlineTerm = LookupTerm(value: selection) }
                    .disabled(selection.isEmpty)
                OCRDictionaryButton(term: selection).fixedSize()
                #else
                Menu("查词", systemImage: "book.closed") {
                    Button("离线查词", systemImage: "books.vertical") { offlineTerm = LookupTerm(value: selection) }
                    Button("系统词典", systemImage: "book.closed") { lookup = LookupTerm(value: selection) }
                }
                .disabled(selection.isEmpty)
                .sheet(item: $lookup) { OCRDictionary(term: $0.value) }
                #endif
            }
            .buttonStyle(.bordered)
        }
        .sheet(item: $offlineTerm, onDismiss: {
            vocabularyDraft = pendingDraft
            pendingDraft = nil
        }) { selection in
            CommunityOfflineDictionaryView(term: selection.value, actionTitle: "填入生词草稿") { match in
                pendingDraft = makeDraft(for: selection.value, match: match)
            }
        }
        .sheet(item: $vocabularyDraft) { item in
            CommunityVocabularyEditorSheet(
                initialDraft: item.draft,
                isPrivateOrigin: item.isPrivateOrigin
            ) { saved in
                savedBanner = saved.kind == .vocabulary ? "已加入生词本" : "已保存笔记"
            }
        }
    }

    private func makeDraft(for selection: String, match: CommunityOfflineDictionary.Match? = nil) -> VocabularySheetItem {
        let citation = sourceContext?.vocabularySource(pageNumber: pageNumber)
        let isPrivate = sourceContext?.isPrivate ?? false
        let languageLabel = language == .automatic ? "" : language.rawValue
        var draft: CommunityVocabularyBook.Draft
        if selection.isEmpty {
            draft = CommunityVocabularyBook.Draft(
                kind: .note,
                term: "",
                context: text,
                language: languageLabel,
                source: citation,
                includeSource: citation != nil && !isPrivate
            )
        } else {
            draft = CommunityVocabularyBook.Draft(
                kind: .vocabulary,
                term: selection,
                context: CommunityVocabularyBook.extractContextLine(for: selection, in: text),
                language: languageLabel,
                source: citation,
                includeSource: citation != nil && !isPrivate
            )
        }
        match?.fill(&draft)
        return VocabularySheetItem(draft: draft, isPrivateOrigin: isPrivate)
    }
}

#if os(macOS)
private struct OCRDictionaryButton: NSViewRepresentable {
    let term: String

    final class LookupButton: NSButton {
        var term = ""
        @objc func lookup() {
            guard !term.isEmpty else { return }
            showDefinition(for: NSAttributedString(string: term), at: NSPoint(x: bounds.midX, y: bounds.midY))
        }
    }

    func makeNSView(context: Context) -> LookupButton {
        let button = LookupButton(title: "查词", target: nil, action: #selector(LookupButton.lookup))
        button.target = button
        return button
    }

    func updateNSView(_ button: LookupButton, context: Context) {
        button.term = term
        button.isEnabled = !term.isEmpty
    }
}

private struct OCRSelectableText: NSViewRepresentable {
    let text: String
    @Binding var selection: String

    final class Coordinator: NSObject, NSTextViewDelegate {
        let selection: Binding<String>
        init(_ selection: Binding<String>) { self.selection = selection }
        func textViewDidChangeSelection(_ notification: Notification) {
            guard let view = notification.object as? NSTextView else { return }
            selection.wrappedValue = (view.string as NSString).substring(with: view.selectedRange()).trimmingCharacters(in: .whitespacesAndNewlines)
        }
    }

    func makeCoordinator() -> Coordinator { Coordinator($selection) }
    func makeNSView(context: Context) -> NSScrollView {
        let scroll = NSTextView.scrollableTextView()
        if let view = scroll.documentView as? NSTextView {
            view.isEditable = false
            view.isSelectable = true
            view.isRichText = false
            view.string = text
            view.font = .systemFont(ofSize: 18)
            view.textContainerInset = NSSize(width: 8, height: 10)
            view.delegate = context.coordinator
        }
        return scroll
    }
    func updateNSView(_ scroll: NSScrollView, context: Context) {}
}
#else
private struct OCRDictionary: UIViewControllerRepresentable {
    let term: String
    func makeUIViewController(context: Context) -> UIReferenceLibraryViewController {
        UIReferenceLibraryViewController(term: term)
    }
    func updateUIViewController(_ controller: UIReferenceLibraryViewController, context: Context) {}
}

private struct OCRSelectableText: UIViewRepresentable {
    let text: String
    @Binding var selection: String

    final class Coordinator: NSObject, UITextViewDelegate {
        let selection: Binding<String>
        init(_ selection: Binding<String>) { self.selection = selection }
        func textViewDidChangeSelection(_ textView: UITextView) {
            let selected = textView.selectedTextRange.flatMap { textView.text(in: $0) } ?? ""
            selection.wrappedValue = selected.trimmingCharacters(in: .whitespacesAndNewlines)
        }
    }

    func makeCoordinator() -> Coordinator { Coordinator($selection) }
    func makeUIView(context: Context) -> UITextView {
        let view = UITextView()
        view.isEditable = false
        view.isSelectable = true
        view.backgroundColor = .clear
        view.font = .preferredFont(forTextStyle: .title3)
        view.adjustsFontForContentSizeCategory = true
        view.text = text
        view.delegate = context.coordinator
        return view
    }
    func updateUIView(_ view: UITextView, context: Context) {}
}
#endif
