import AppKit
import SwiftUI

struct CommunityReaderOCRPageCandidate: Identifiable, Equatable {
    let pageNumber: Int
    let image: NSImage

    var id: Int { pageNumber }

    static func == (lhs: Self, rhs: Self) -> Bool {
        lhs.pageNumber == rhs.pageNumber && ObjectIdentifier(lhs.image) == ObjectIdentifier(rhs.image)
    }
}

/// Right-hand floating macOS 26 Liquid Glass inspector for live page Vision OCR,
/// offline & system dictionary lookup, and in-context vocabulary saving.
struct CommunityReaderOCRInspector: View {
    let pages: [CommunityReaderOCRPageCandidate]
    let sourceContext: CommunityPageOCRSourceContext
    let onOpenVocabulary: () -> Void
    let onClose: () -> Void

    private enum RecognitionState {
        case empty
        case running
        case text(String)
        case unavailable(String, String)
    }

    private struct VocabularySheetItem: Identifiable {
        let id = UUID()
        let draft: CommunityVocabularyBook.Draft
    }

    @Environment(\.colorScheme) private var colorScheme
    @Environment(\.colorSchemeContrast) private var colorSchemeContrast
    @Environment(\.accessibilityReduceTransparency) private var reduceTransparency
    @ObservedObject private var vocabularyStore = CommunityVocabularyStore.shared

    @State private var selectedPageNumber: Int?
    @State private var language: CommunityPageOCR.Language = .japanese
    @State private var retryCount = 0
    @State private var recognition: RecognitionState = .empty
    @State private var selectedText = ""
    @State private var queryText = ""
    @State private var matches: [CommunityOfflineDictionary.Match] = []
    @State private var isLookingUp = false
    @State private var copied = false
    @State private var savedBanner: String?
    @State private var vocabularyDraft: VocabularySheetItem?

    private var activePage: CommunityReaderOCRPageCandidate? {
        if let selectedPageNumber, let match = pages.first(where: { $0.pageNumber == selectedPageNumber }) {
            return match
        }
        return pages.first
    }

    private var activeTerm: String {
        let trimmedSelection = selectedText.trimmingCharacters(in: .whitespacesAndNewlines)
        if !trimmedSelection.isEmpty { return trimmedSelection }
        return queryText.trimmingCharacters(in: .whitespacesAndNewlines)
    }

    private var recognizedText: String {
        if case .text(let value) = recognition { return value }
        return ""
    }

    private var chapterVocabularyEntries: [CommunityVocabularyBook.Entry] {
        let sameWork = vocabularyStore.book.entries.filter { entry in
            entry.source?.workKey == sourceContext.workKey
        }
        let sameChapter = sameWork.filter { entry in
            entry.source?.chapterTitle == sourceContext.chapterTitle
        }
        let prioritized = sameChapter.isEmpty ? sameWork : sameChapter
        return Array(prioritized.prefix(6))
    }

    private var hasSameChapterEntries: Bool {
        vocabularyStore.book.entries.contains {
            $0.source?.workKey == sourceContext.workKey && $0.source?.chapterTitle == sourceContext.chapterTitle
        }
    }

    private var taskKey: String {
        let pageKey = activePage.map { "\($0.pageNumber):\(ObjectIdentifier($0.image).hashValue)" } ?? "none"
        return "\(pageKey):\(language.rawValue):\(retryCount)"
    }

    var body: some View {
        let shape = RoundedRectangle(cornerRadius: 18, style: .continuous)
        let isDark = colorScheme == .dark

        let panel = VStack(alignment: .leading, spacing: 14) {
            inspectorHeader

            if pages.count > 1 {
                spreadPageSelector
            }

            ScrollView {
                VStack(alignment: .leading, spacing: 14) {
                    ocrSection
                    wordLookupCard
                    recentVocabularySection
                }
                .padding(.bottom, 4)
            }
            .scrollIndicators(.hidden)
        }
        .padding(.horizontal, 16)
        .padding(.vertical, 16)
        .frame(width: 316)
        .frame(maxHeight: .infinity, alignment: .topLeading)

        Group {
            if reduceTransparency {
                panel
                    .background(ShioriMacPalette.cardSurface(for: colorScheme), in: shape)
                    .overlay {
                        shape.strokeBorder(
                            ShioriMacPalette.cardBorder(for: colorScheme, contrast: colorSchemeContrast),
                            lineWidth: colorSchemeContrast == .increased ? 1.25 : 0.75
                        )
                    }
                    .shadow(color: .black.opacity(isDark ? 0.65 : 0.16), radius: 28, y: 12)
            } else {
                panel
                    .background(.regularMaterial, in: shape)
                    .overlay {
                        shape.strokeBorder(
                            ShioriMacPalette.cardBorder(for: colorScheme, contrast: colorSchemeContrast),
                            lineWidth: colorSchemeContrast == .increased ? 1 : 0.5
                        )
                    }
                    .shadow(color: .black.opacity(isDark ? 0.58 : 0.14), radius: 28, y: 12)
            }
        }
        .onChange(of: pages, initial: true) { _, newPages in
            if let current = selectedPageNumber, newPages.contains(where: { $0.pageNumber == current }) {
                return
            }
            selectedPageNumber = newPages.first?.pageNumber
        }
        .task(id: taskKey) {
            await runOCR()
        }
        .task(id: activeTerm) {
            await lookupTerm(activeTerm)
        }
        .sheet(item: $vocabularyDraft) { item in
            CommunityVocabularyEditorSheet(
                initialDraft: item.draft,
                isPrivateOrigin: sourceContext.isPrivate
            ) { saved in
                savedBanner = saved.kind == .vocabulary ? "已存入生词本" : "已保存阅读笔记"
            }
        }
    }

    private var inspectorHeader: some View {
        GlassEffectContainer(spacing: 8) {
            HStack(spacing: 8) {
                Text("页面识别与查词")
                    .font(.system(size: 15, weight: .semibold))
                    .foregroundStyle(.primary)
                    .lineLimit(1)

                Spacer(minLength: 4)

                Menu {
                    Picker("识别语言", selection: $language) {
                        ForEach(CommunityPageOCR.Language.allCases, id: \.self) { option in
                            Text(option.rawValue).tag(option)
                        }
                    }
                } label: {
                    Text(shortLanguageTitle)
                        .shioriMacGlassPill(.regular, horizontalPadding: 11)
                }
                .menuStyle(.borderlessButton)
                .menuIndicator(.hidden)
                .help("切换本机 Vision OCR 识别语言")

                Button(action: onClose) {
                    Label("收起页面查词", systemImage: "xmark")
                        .labelStyle(.iconOnly)
                        .shioriMacGlassCircle(size: ShioriMacGlass.controlHeight)
                }
                .buttonStyle(.plain)
                .help("收起页面查词（⌘F）")
            }
        }
    }

    private var shortLanguageTitle: String {
        switch language {
        case .automatic: "自动 OCR"
        case .japanese: "日语 OCR"
        case .simplified: "简中 OCR"
        case .traditional: "繁中 OCR"
        case .english: "英文 OCR"
        }
    }

    private var spreadPageSelector: some View {
        GlassEffectContainer(spacing: 4) {
            HStack(spacing: 4) {
                ForEach(pages) { page in
                    let isSelected = activePage?.pageNumber == page.pageNumber
                    Button {
                        selectedPageNumber = page.pageNumber
                        selectedText = ""
                        savedBanner = nil
                    } label: {
                        Text("第 \(page.pageNumber) 页")
                            .frame(maxWidth: .infinity)
                            .shioriMacGlassPill(isSelected ? .tinted : .regular, horizontalPadding: 10)
                    }
                    .buttonStyle(.plain)
                }
            }
        }
    }

    private var ocrSection: some View {
        let isDark = colorScheme == .dark
        let cardShape = RoundedRectangle(cornerRadius: 14, style: .continuous)

        return VStack(alignment: .leading, spacing: 10) {
            HStack(spacing: 8) {
                if let activePage {
                    Text("第 \(activePage.pageNumber) 页识别文本")
                        .font(.system(size: 12, weight: .semibold))
                        .foregroundStyle(.secondary)
                } else {
                    Text("页面识别文本")
                        .font(.system(size: 12, weight: .semibold))
                        .foregroundStyle(.secondary)
                }

                Spacer(minLength: 4)

                if !recognizedText.isEmpty {
                    Button {
                        let value = activeTerm.isEmpty ? recognizedText : activeTerm
                        NSPasteboard.general.clearContents()
                        copied = NSPasteboard.general.setString(value, forType: .string)
                    } label: {
                        Text(copied ? "已复制" : "复制")
                            .font(.system(size: 12, weight: .medium))
                            .foregroundStyle(.secondary)
                            .padding(.horizontal, 6)
                            .frame(minWidth: 28, minHeight: 28)
                            .contentShape(Rectangle())
                    }
                    .buttonStyle(.plain)
                }

                Button {
                    retryCount &+= 1
                } label: {
                    Label("重新识别本页文字", systemImage: "arrow.clockwise")
                        .labelStyle(.iconOnly)
                        .font(.system(size: 11.5, weight: .semibold))
                        .foregroundStyle(.secondary)
                        .frame(width: 28, height: 28)
                        .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .help("重新识别本页文字")
                .accessibilityLabel("重新识别本页文字")
            }

            Group {
                switch recognition {
                case .empty:
                    Text("等待当前页面加载完成…")
                        .font(ShioriMacGlass.controlFont(weight: .regular))
                        .foregroundStyle(.secondary)
                        .frame(maxWidth: .infinity, minHeight: 84, alignment: .center)
                case .running:
                    HStack(spacing: 8) {
                        ProgressView().controlSize(.small)
                        Text("正在本机识别文字…")
                            .font(ShioriMacGlass.controlFont(weight: .regular))
                            .foregroundStyle(.secondary)
                    }
                    .frame(maxWidth: .infinity, minHeight: 84, alignment: .center)
                case .text(let value):
                    InspectorSelectableText(text: value, selection: $selectedText)
                        .frame(height: 112)
                case .unavailable(let title, let reason):
                    VStack(spacing: 6) {
                        Text(title)
                            .font(ShioriMacGlass.controlFont(weight: .semibold))
                            .foregroundStyle(.primary)
                        Text(reason)
                            .font(.system(size: 12))
                            .foregroundStyle(.secondary)
                            .multilineTextAlignment(.center)
                    }
                    .frame(maxWidth: .infinity, minHeight: 84)
                }
            }
            .padding(10)
            .background(
                isDark ? Color.black.opacity(0.30) : Color.black.opacity(0.04),
                in: cardShape
            )
            .overlay {
                cardShape.strokeBorder(
                    ShioriMacPalette.cardBorder(for: colorScheme, contrast: colorSchemeContrast),
                    lineWidth: 0.5
                )
            }

            ShioriMacGlassSearchBar(
                prompt: "划选上方文字或输入查词…",
                text: $queryText
            )
            .onChange(of: selectedText) { _, newValue in
                copied = false
                savedBanner = nil
                let trimmed = newValue.trimmingCharacters(in: .whitespacesAndNewlines)
                if !trimmed.isEmpty {
                    queryText = trimmed
                }
            }
        }
    }

    private var wordLookupCard: some View {
        let isDark = colorScheme == .dark
        let cardShape = RoundedRectangle(cornerRadius: 14, style: .continuous)
        let primaryMatch = matches.first
        let displayTerm = activeTerm.isEmpty ? "选择词句开始查词" : activeTerm
        let contextExcerpt = activeTerm.isEmpty
            ? nil
            : CommunityVocabularyBook.extractContextLine(for: activeTerm, in: recognizedText)
                .trimmingCharacters(in: .whitespacesAndNewlines)

        return VStack(alignment: .leading, spacing: 11) {
            if let savedBanner {
                Label(savedBanner, systemImage: "checkmark.circle.fill")
                    .font(.system(size: 12, weight: .semibold))
                    .foregroundStyle(.primary)
            }

            VStack(alignment: .leading, spacing: 3) {
                Text(displayTerm)
                    .font(.system(size: activeTerm.isEmpty ? 16 : 24, weight: .bold, design: .serif))
                    .foregroundStyle(activeTerm.isEmpty ? .secondary : .primary)
                    .lineLimit(2)
                    .textSelection(.enabled)

                if let reading = primaryMatch?.reading, !reading.isEmpty {
                    Text(reading)
                        .font(ShioriMacGlass.controlFont(weight: .regular))
                        .foregroundStyle(.secondary)
                        .textSelection(.enabled)
                }
            }

            if let primaryMatch {
                GlassEffectContainer(spacing: 6) {
                    HStack(spacing: 6) {
                        ShioriMacGlassTag(text: primaryMatch.dictionary, size: .regular)
                        if language != .automatic {
                            ShioriMacGlassTag(text: language.rawValue, size: .regular)
                        }
                    }
                }
            }

            if isLookingUp {
                HStack(spacing: 8) {
                    ProgressView().controlSize(.small)
                    Text("正在查询离线词典…")
                        .font(ShioriMacGlass.controlFont(weight: .regular))
                        .foregroundStyle(.secondary)
                }
            } else if let primaryMatch {
                Text(primaryMatch.meaning)
                    .font(.system(size: 13.5))
                    .foregroundStyle(.primary.opacity(0.88))
                    .lineSpacing(3.5)
                    .lineLimit(5)
                    .textSelection(.enabled)
            } else if !activeTerm.isEmpty {
                HStack(spacing: 8) {
                    Text("离线词典未命中，可用系统词典查词或直接记录。")
                        .font(.system(size: 12.5))
                        .foregroundStyle(.secondary)
                        .fixedSize(horizontal: false, vertical: true)
                    Spacer(minLength: 4)
                    InspectorSystemDictionaryButton(term: activeTerm)
                        .fixedSize()
                }
            } else {
                Text("在上方识别文本中拖选日文/中文词句，即可在此实时展示读音、释义与上下文。")
                    .font(.system(size: 12.5))
                    .foregroundStyle(.secondary)
                    .lineSpacing(3)
            }

            if let contextExcerpt, !contextExcerpt.isEmpty {
                Text("「\(contextExcerpt)」")
                    .font(.system(size: 13, design: .serif))
                    .foregroundStyle(.secondary)
                    .lineLimit(3)
                    .padding(.horizontal, 12)
                    .padding(.vertical, 9)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .background(
                        isDark ? Color.black.opacity(0.34) : Color.black.opacity(0.05),
                        in: RoundedRectangle(cornerRadius: 10, style: .continuous)
                    )
                    .overlay {
                        RoundedRectangle(cornerRadius: 10, style: .continuous)
                            .strokeBorder(ShioriMacPalette.cardBorder(for: colorScheme, contrast: colorSchemeContrast), lineWidth: 0.5)
                    }
            }

            GlassEffectContainer(spacing: 8) {
                HStack(spacing: 8) {
                    Button {
                        vocabularyDraft = makeDraft(kind: .vocabulary, match: primaryMatch)
                    } label: {
                        Text("存入生词本")
                            .frame(maxWidth: .infinity)
                            .shioriMacGlassPill(.prominent, horizontalPadding: 10)
                    }
                    .buttonStyle(.plain)
                    .disabled(activeTerm.isEmpty && recognizedText.isEmpty)
                    .opacity((activeTerm.isEmpty && recognizedText.isEmpty) ? 0.45 : 1)

                    Button {
                        vocabularyDraft = makeDraft(kind: .note, match: primaryMatch)
                    } label: {
                        Text("记笔记")
                            .frame(maxWidth: .infinity)
                            .shioriMacGlassPill(.regular, horizontalPadding: 10)
                    }
                    .buttonStyle(.plain)
                    .disabled(activeTerm.isEmpty && recognizedText.isEmpty)
                    .opacity((activeTerm.isEmpty && recognizedText.isEmpty) ? 0.45 : 1)
                }
            }
        }
        .padding(14)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(
            isDark ? Color.white.opacity(0.06) : Color.black.opacity(0.035),
            in: cardShape
        )
        .overlay {
            cardShape.strokeBorder(
                ShioriMacPalette.cardBorder(for: colorScheme, contrast: colorSchemeContrast),
                lineWidth: 0.5
            )
        }
    }

    private var recentVocabularySection: some View {
        let isDark = colorScheme == .dark
        let rowShape = RoundedRectangle(cornerRadius: 11, style: .continuous)
        let entries = chapterVocabularyEntries

        return VStack(alignment: .leading, spacing: 8) {
            HStack {
                Text(hasSameChapterEntries ? "本话已存生词" : "本作已存生词")
                    .font(.system(size: 12, weight: .semibold))
                    .foregroundStyle(.secondary)
                Spacer()
                Button {
                    onOpenVocabulary()
                } label: {
                    Text("生词本 ›")
                        .font(.system(size: 12, weight: .medium))
                        .foregroundStyle(.secondary)
                        .frame(minWidth: 28, minHeight: 28, alignment: .trailing)
                        .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
            }

            if entries.isEmpty {
                Text("当前作品还没有保存的生词或笔记。")
                    .font(.system(size: 12.5))
                    .foregroundStyle(.tertiary)
                    .padding(.vertical, 6)
            } else {
                VStack(spacing: 7) {
                    ForEach(entries) { entry in
                        Button {
                            if !entry.term.isEmpty {
                                queryText = entry.term
                                selectedText = ""
                            } else {
                                onOpenVocabulary()
                            }
                        } label: {
                            HStack(alignment: .firstTextBaseline, spacing: 10) {
                                Text(entry.term.isEmpty ? "阅读笔记" : entry.term)
                                    .font(.system(size: 14, weight: .semibold, design: .serif))
                                    .foregroundStyle(.primary)
                                    .lineLimit(1)
                                Spacer(minLength: 6)
                                Text(entrySummary(entry))
                                    .font(ShioriMacGlass.controlFont(weight: .regular))
                                    .foregroundStyle(.secondary)
                                    .lineLimit(1)
                            }
                            .padding(.horizontal, 12)
                            .padding(.vertical, 9)
                            .background(
                                isDark ? Color.white.opacity(0.04) : Color.black.opacity(0.03),
                                in: rowShape
                            )
                            .overlay {
                                rowShape.strokeBorder(
                                    ShioriMacPalette.cardBorder(for: colorScheme, contrast: colorSchemeContrast),
                                    lineWidth: 0.5
                                )
                            }
                        }
                        .buttonStyle(.plain)
                    }
                }
            }
        }
    }

    private func entrySummary(_ entry: CommunityVocabularyBook.Entry) -> String {
        let meaning = entry.meaning.trimmingCharacters(in: .whitespacesAndNewlines)
        if !meaning.isEmpty { return meaning }
        let reading = entry.reading.trimmingCharacters(in: .whitespacesAndNewlines)
        if !reading.isEmpty { return reading }
        return entry.context.trimmingCharacters(in: .whitespacesAndNewlines)
    }

    private func runOCR() async {
        guard let activePage else {
            recognition = .empty
            return
        }
        recognition = .running
        selectedText = ""
        savedBanner = nil
        do {
            guard let cg = activePage.image.cgImageRepresentation else {
                throw CommunityPageOCR.Failure.invalidImage
            }
            let text = try await CommunityPageOCR.recognize(cg, orientation: .up, language: language)
            guard !Task.isCancelled else { return }
            if text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                recognition = .unavailable("未识别到文字", "可点击右上角切换识别语言，或检查页面清晰度。")
            } else {
                recognition = .text(text)
            }
        } catch {
            guard !Task.isCancelled else { return }
            switch error {
            case CommunityPageOCR.Failure.unsupported:
                recognition = .unavailable("此设备不支持该语言", "请切换识别语言或改用自动识别。")
            case CommunityPageOCR.Failure.invalidImage:
                recognition = .unavailable("无法处理这张图片", "原图尺寸过大或无法解码。")
            default:
                recognition = .unavailable("文字识别失败", "请切换识别语言或点击刷新重试。")
            }
        }
    }

    private func lookupTerm(_ term: String) async {
        let trimmed = term.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else {
            matches = []
            isLookingUp = false
            return
        }
        isLookingUp = true
        defer { isLookingUp = false }
        let found = (try? await CommunityOfflineDictionary.shared.lookup(trimmed)) ?? []
        guard !Task.isCancelled else { return }
        matches = found
    }

    private func makeDraft(kind: CommunityVocabularyBook.Kind, match: CommunityOfflineDictionary.Match?) -> VocabularySheetItem {
        let pageNumber = activePage?.pageNumber ?? 1
        let citation = sourceContext.vocabularySource(pageNumber: pageNumber)
        let languageLabel = language == .automatic ? "" : language.rawValue
        let term = kind == .vocabulary ? activeTerm : ""
        let context = activeTerm.isEmpty
            ? recognizedText
            : CommunityVocabularyBook.extractContextLine(for: activeTerm, in: recognizedText)
        var draft = CommunityVocabularyBook.Draft(
            kind: kind,
            term: term,
            context: context,
            language: languageLabel,
            source: citation,
            includeSource: !sourceContext.isPrivate
        )
        if kind == .vocabulary {
            match?.fill(&draft)
        }
        return VocabularySheetItem(draft: draft)
    }
}

private struct InspectorSystemDictionaryButton: NSViewRepresentable {
    let term: String

    final class LookupButton: NSButton {
        var term = ""
        @objc func lookup() {
            guard !term.isEmpty else { return }
            showDefinition(for: NSAttributedString(string: term), at: NSPoint(x: bounds.midX, y: bounds.midY))
        }
    }

    func makeNSView(context: Context) -> LookupButton {
        let button = LookupButton(title: "系统词典", target: nil, action: #selector(LookupButton.lookup))
        button.bezelStyle = .accessoryBarAction
        button.controlSize = .small
        button.target = button
        return button
    }

    func updateNSView(_ button: LookupButton, context: Context) {
        button.term = term
        button.isEnabled = !term.isEmpty
    }
}

private struct InspectorSelectableText: NSViewRepresentable {
    let text: String
    @Binding var selection: String
    @Environment(\.colorScheme) private var colorScheme

    final class Coordinator: NSObject, NSTextViewDelegate {
        let selection: Binding<String>
        init(_ selection: Binding<String>) { self.selection = selection }
        func textViewDidChangeSelection(_ notification: Notification) {
            guard let view = notification.object as? NSTextView else { return }
            let picked = (view.string as NSString)
                .substring(with: view.selectedRange())
                .trimmingCharacters(in: .whitespacesAndNewlines)
            if selection.wrappedValue != picked {
                selection.wrappedValue = picked
            }
        }
    }

    func makeCoordinator() -> Coordinator { Coordinator($selection) }

    func makeNSView(context: Context) -> NSScrollView {
        let scroll = NSTextView.scrollableTextView()
        scroll.drawsBackground = false
        scroll.hasVerticalScroller = true
        scroll.autohidesScrollers = true
        if let view = scroll.documentView as? NSTextView {
            view.drawsBackground = false
            view.isEditable = false
            view.isSelectable = true
            view.isRichText = false
            view.string = text
            view.font = .systemFont(ofSize: 15)
            view.textColor = colorScheme == .dark ? .white.withAlphaComponent(0.92) : .labelColor
            view.textContainerInset = NSSize(width: 2, height: 4)
            view.delegate = context.coordinator
        }
        return scroll
    }

    func updateNSView(_ scroll: NSScrollView, context: Context) {
        guard let view = scroll.documentView as? NSTextView else { return }
        if view.string != text {
            view.string = text
        }
        view.textColor = colorScheme == .dark ? .white.withAlphaComponent(0.92) : .labelColor
    }
}
