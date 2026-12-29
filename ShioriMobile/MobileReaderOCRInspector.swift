import ImageIO
import SwiftUI
import UIKit

struct MobileReaderOCRPageCandidate: Identifiable, Equatable {
    let pageNumber: Int
    let image: UIImage

    var id: Int { pageNumber }

    var cgOrientation: CGImagePropertyOrientation {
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
    }

    static func == (lhs: Self, rhs: Self) -> Bool {
        lhs.pageNumber == rhs.pageNumber && ObjectIdentifier(lhs.image) == ObjectIdentifier(rhs.image)
    }
}

/// Floating iPadOS 26 Liquid Glass OCR & Vocabulary Inspector aligned to Plan A (`ipad-reader-cinema`).
struct MobileReaderOCRInspector: View {
    let pages: [MobileReaderOCRPageCandidate]
    let sourceContext: CommunityPageOCRSourceContext
    var isEmbeddedInSheet: Bool = false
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

    private struct SystemDictionaryItem: Identifiable {
        let id = UUID()
        let term: String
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
    @State private var systemDictionaryItem: SystemDictionaryItem?

    private var activePage: MobileReaderOCRPageCandidate? {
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
        let sameWork = vocabularyStore.book.entries.filter { $0.source?.workKey == sourceContext.workKey }
        let sameChapter = sameWork.filter { $0.source?.chapterTitle == sourceContext.chapterTitle }
        return Array((sameChapter.isEmpty ? sameWork : sameChapter).prefix(5))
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
        let isDark = colorScheme == .dark
        let shape = RoundedRectangle(cornerRadius: 22, style: .continuous)

        let panel = VStack(alignment: .leading, spacing: 13) {
            inspectorHeader

            if pages.count > 1 {
                spreadPageSelector
            }

            ScrollView {
                VStack(alignment: .leading, spacing: 13) {
                    ocrTextSection
                    wordLookupCard
                    recentVocabularySection
                }
                .padding(.bottom, 4)
            }
            .scrollIndicators(.hidden)
        }
        .padding(16)
        .frame(width: isEmbeddedInSheet ? nil : 304)
        .frame(maxWidth: isEmbeddedInSheet ? .infinity : nil, maxHeight: .infinity, alignment: .topLeading)

        Group {
            if isEmbeddedInSheet {
                panel
                    .background(ShioriTheme.canvas)
            } else if reduceTransparency {
                panel
                    .background(ShioriTheme.card, in: shape)
                    .overlay {
                        shape.strokeBorder(
                            Color.primary.opacity(colorSchemeContrast == .increased ? 0.34 : 0.14),
                            lineWidth: colorSchemeContrast == .increased ? 1.25 : 0.75
                        )
                    }
                    .shadow(color: .black.opacity(isDark ? 0.65 : 0.16), radius: 28, y: 12)
            } else {
                panel
                    .glassEffect(.regular, in: shape)
                    .overlay {
                        shape.strokeBorder(
                            Color.primary.opacity(colorSchemeContrast == .increased ? 0.32 : 0.14),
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
                MobileHaptics.success()
                savedBanner = saved.kind == .vocabulary ? "已存入生词本" : "已保存阅读笔记"
            }
        }
        .sheet(item: $systemDictionaryItem) { item in
            MobileSystemDictionarySheet(term: item.term)
        }
    }

    private var inspectorHeader: some View {
        GlassEffectContainer(spacing: 8) {
            HStack(spacing: 8) {
                Text("页面识别与查词")
                    .font(.system(size: 15.5, weight: .semibold))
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
                        .font(.system(size: 12.5, weight: .medium))
                        .foregroundStyle(.primary)
                        .padding(.horizontal, 11)
                        .frame(height: 30)
                        .glassEffect(.regular.interactive(), in: Capsule())
                }

                Button(action: onClose) {
                    Image(systemName: "xmark")
                        .font(.system(size: 12.5, weight: .semibold))
                        .foregroundStyle(.primary)
                        .frame(width: 30, height: 30)
                        .glassEffect(.regular.interactive(), in: Circle())
                }
                .buttonStyle(.plain)
                .accessibilityLabel("收起页面查词")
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
        let isDark = colorScheme == .dark
        return HStack(spacing: 3) {
            ForEach(pages) { page in
                let isSelected = activePage?.pageNumber == page.pageNumber
                Button {
                    selectedPageNumber = page.pageNumber
                    selectedText = ""
                    savedBanner = nil
                } label: {
                    Text("第 \(page.pageNumber) 页")
                        .font(.system(size: 13, weight: isSelected ? .semibold : .medium))
                        .foregroundStyle(isSelected ? .primary : .secondary)
                        .frame(maxWidth: .infinity, minHeight: 28)
                        .background {
                            if isSelected {
                                Capsule()
                                    .fill(isDark ? Color.white.opacity(0.18) : Color.black.opacity(0.10))
                            }
                        }
                        .contentShape(Capsule())
                }
                .buttonStyle(.plain)
            }
        }
        .padding(3)
        .frame(height: 34)
        .glassEffect(.regular, in: Capsule())
    }

    private var ocrTextSection: some View {
        let isDark = colorScheme == .dark
        let cardShape = RoundedRectangle(cornerRadius: 14, style: .continuous)

        return VStack(alignment: .leading, spacing: 9) {
            HStack(spacing: 8) {
                Text(activePage.map { "第 \($0.pageNumber) 页识别文本" } ?? "页面识别文本")
                    .font(.system(size: 12, weight: .semibold))
                    .foregroundStyle(.secondary)
                Spacer(minLength: 4)
                if !recognizedText.isEmpty {
                    Button {
                        UIPasteboard.general.string = activeTerm.isEmpty ? recognizedText : activeTerm
                        MobileHaptics.light()
                        copied = true
                    } label: {
                        Text(copied ? "已复制" : "复制")
                            .font(.system(size: 12, weight: .medium))
                            .foregroundStyle(.secondary)
                    }
                    .buttonStyle(.plain)
                }
                Button {
                    retryCount &+= 1
                } label: {
                    Image(systemName: "arrow.clockwise")
                        .font(.system(size: 12, weight: .semibold))
                        .foregroundStyle(.secondary)
                }
                .buttonStyle(.plain)
                .accessibilityLabel("重新识别")
            }

            Group {
                switch recognition {
                case .empty:
                    Text("等待当前页面加载完成…")
                        .font(.footnote)
                        .foregroundStyle(.secondary)
                        .frame(maxWidth: .infinity, minHeight: 74)
                case .running:
                    HStack(spacing: 8) {
                        ProgressView()
                        Text("正在本机识别文字…")
                            .font(.footnote)
                            .foregroundStyle(.secondary)
                    }
                    .frame(maxWidth: .infinity, minHeight: 74)
                case .text(let value):
                    MobileOCRSelectableTextView(text: value, selection: $selectedText)
                        .frame(height: 102)
                case .unavailable(let title, let reason):
                    VStack(spacing: 5) {
                        Text(title).font(.footnote.weight(.semibold))
                        Text(reason).font(.caption).foregroundStyle(.secondary).multilineTextAlignment(.center)
                    }
                    .frame(maxWidth: .infinity, minHeight: 74)
                }
            }
            .padding(10)
            .background(isDark ? Color.black.opacity(0.32) : Color.black.opacity(0.045), in: cardShape)
            .overlay {
                cardShape.strokeBorder(Color.primary.opacity(isDark ? 0.10 : 0.08), lineWidth: 0.5)
            }

            HStack(spacing: 7) {
                Image(systemName: "magnifyingglass")
                    .font(.system(size: 13, weight: .medium))
                    .foregroundStyle(.secondary)
                TextField("划选上方文字或输入查词…", text: $queryText)
                    .font(.system(size: 13.5))
                    .textInputAutocapitalization(.never)
                    .autocorrectionDisabled()
                if !queryText.isEmpty {
                    Button {
                        queryText = ""
                        selectedText = ""
                    } label: {
                        Image(systemName: "xmark.circle.fill")
                            .font(.system(size: 14))
                            .foregroundStyle(.secondary)
                    }
                    .buttonStyle(.plain)
                }
            }
            .padding(.horizontal, 12)
            .frame(height: 36)
            .glassEffect(.regular.interactive(), in: Capsule())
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
        let cardShape = RoundedRectangle(cornerRadius: 16, style: .continuous)
        let primaryMatch = matches.first
        let displayTerm = activeTerm.isEmpty ? "选择词句开始查词" : activeTerm
        let contextExcerpt = activeTerm.isEmpty
            ? nil
            : CommunityVocabularyBook.extractContextLine(for: activeTerm, in: recognizedText)
                .trimmingCharacters(in: .whitespacesAndNewlines)
        let prominentFill: Color = isDark ? Color.white.opacity(0.94) : Color(red: 0.08, green: 0.08, blue: 0.10)
        let prominentFg: Color = isDark ? .black : .white

        return VStack(alignment: .leading, spacing: 10) {
            if let savedBanner {
                Label(savedBanner, systemImage: "checkmark.circle.fill")
                    .font(.caption.weight(.semibold))
                    .foregroundStyle(.primary)
            }

            VStack(alignment: .leading, spacing: 3) {
                Text(displayTerm)
                    .font(.system(size: activeTerm.isEmpty ? 16 : 24, weight: .bold, design: .serif))
                    .foregroundStyle(activeTerm.isEmpty ? .secondary : .primary)
                    .lineLimit(2)

                if let reading = primaryMatch?.reading, !reading.isEmpty {
                    Text(reading)
                        .font(.system(size: 13))
                        .foregroundStyle(.secondary)
                }
            }

            if let primaryMatch {
                HStack(spacing: 6) {
                    Text(primaryMatch.dictionary)
                        .font(.system(size: 12, weight: .medium))
                        .foregroundStyle(.secondary)
                        .padding(.horizontal, 10)
                        .frame(height: 26)
                        .glassEffect(.regular, in: Capsule())
                    if language != .automatic {
                        Text(language.rawValue)
                            .font(.system(size: 12, weight: .medium))
                            .foregroundStyle(.secondary)
                            .padding(.horizontal, 10)
                            .frame(height: 26)
                            .glassEffect(.regular, in: Capsule())
                    }
                }
            }

            if isLookingUp {
                HStack(spacing: 8) {
                    ProgressView()
                    Text("正在查询离线词典…").font(.footnote).foregroundStyle(.secondary)
                }
            } else if let primaryMatch {
                Text(primaryMatch.meaning)
                    .font(.system(size: 13.5))
                    .foregroundStyle(.primary.opacity(0.88))
                    .lineSpacing(3)
                    .lineLimit(5)
            } else if !activeTerm.isEmpty {
                HStack(spacing: 8) {
                    Text("离线词典未命中，可用系统词典查词或直接记录。")
                        .font(.system(size: 12.5))
                        .foregroundStyle(.secondary)
                        .fixedSize(horizontal: false, vertical: true)
                    Spacer(minLength: 4)
                    Button("系统词典") {
                        systemDictionaryItem = SystemDictionaryItem(term: activeTerm)
                    }
                    .font(.system(size: 12, weight: .semibold))
                    .padding(.horizontal, 10)
                    .frame(height: 28)
                    .glassEffect(.regular.interactive(), in: Capsule())
                    .buttonStyle(.plain)
                }
            } else {
                Text("在上方识别文本中划选词句，即可在此展示读音、释义与漫画上下文。")
                    .font(.system(size: 12.5))
                    .foregroundStyle(.secondary)
                    .lineSpacing(3)
            }

            if let contextExcerpt, !contextExcerpt.isEmpty {
                Text("「\(contextExcerpt)」")
                    .font(.system(size: 13, design: .serif))
                    .foregroundStyle(.secondary)
                    .lineLimit(3)
                    .padding(.horizontal, 11)
                    .padding(.vertical, 9)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .background(
                        isDark ? Color.black.opacity(0.36) : Color.black.opacity(0.05),
                        in: RoundedRectangle(cornerRadius: 11, style: .continuous)
                    )
            }

            GlassEffectContainer(spacing: 8) {
                HStack(spacing: 8) {
                    Button {
                        vocabularyDraft = makeDraft(kind: .vocabulary, match: primaryMatch)
                    } label: {
                        Text("存入生词本")
                            .font(.system(size: 13.5, weight: .semibold))
                            .foregroundStyle(prominentFg)
                            .frame(maxWidth: .infinity, minHeight: 36)
                            .glassEffect(.regular.tint(prominentFill).interactive(), in: Capsule())
                    }
                    .buttonStyle(.plain)
                    .disabled(activeTerm.isEmpty && recognizedText.isEmpty)
                    .opacity((activeTerm.isEmpty && recognizedText.isEmpty) ? 0.42 : 1)

                    Button {
                        vocabularyDraft = makeDraft(kind: .note, match: primaryMatch)
                    } label: {
                        Text("记笔记")
                            .font(.system(size: 13.5, weight: .medium))
                            .foregroundStyle(.primary)
                            .frame(maxWidth: .infinity, minHeight: 36)
                            .glassEffect(.regular.interactive(), in: Capsule())
                    }
                    .buttonStyle(.plain)
                    .disabled(activeTerm.isEmpty && recognizedText.isEmpty)
                    .opacity((activeTerm.isEmpty && recognizedText.isEmpty) ? 0.42 : 1)
                }
            }
        }
        .padding(14)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(isDark ? Color.white.opacity(0.06) : Color.black.opacity(0.035), in: cardShape)
        .overlay {
            cardShape.strokeBorder(Color.primary.opacity(isDark ? 0.12 : 0.08), lineWidth: 0.5)
        }
    }

    private var recentVocabularySection: some View {
        let isDark = colorScheme == .dark
        let rowShape = RoundedRectangle(cornerRadius: 12, style: .continuous)
        let entries = chapterVocabularyEntries

        return VStack(alignment: .leading, spacing: 8) {
            HStack {
                Text(hasSameChapterEntries ? "本话已存生词" : "本作已存生词")
                    .font(.system(size: 12, weight: .semibold))
                    .foregroundStyle(.secondary)
                Spacer()
                Button("生词本 ›", action: onOpenVocabulary)
                    .font(.system(size: 12.5, weight: .medium))
                    .foregroundStyle(.secondary)
                    .buttonStyle(.plain)
            }

            if entries.isEmpty {
                Text("当前作品还没有保存的生词或笔记。")
                    .font(.system(size: 12.5))
                    .foregroundStyle(.tertiary)
                    .padding(.vertical, 4)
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
                            HStack(alignment: .firstTextBaseline, spacing: 8) {
                                Text(entry.term.isEmpty ? "阅读笔记" : entry.term)
                                    .font(.system(size: 14, weight: .semibold, design: .serif))
                                    .foregroundStyle(.primary)
                                    .lineLimit(1)
                                Spacer(minLength: 6)
                                Text(entrySummary(entry))
                                    .font(.system(size: 13))
                                    .foregroundStyle(.secondary)
                                    .lineLimit(1)
                            }
                            .padding(.horizontal, 12)
                            .padding(.vertical, 9)
                            .background(isDark ? Color.white.opacity(0.045) : Color.black.opacity(0.03), in: rowShape)
                            .overlay {
                                rowShape.strokeBorder(Color.primary.opacity(isDark ? 0.08 : 0.06), lineWidth: 0.5)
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
            let text = try await CommunityPageOCR.recognize(cg, orientation: activePage.cgOrientation, language: language)
            guard !Task.isCancelled else { return }
            if text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                recognition = .unavailable("未识别到文字", "可切换右上角识别语言或点击刷新重试。")
            } else {
                recognition = .text(text)
            }
        } catch {
            guard !Task.isCancelled else { return }
            switch error {
            case CommunityPageOCR.Failure.unsupported:
                recognition = .unavailable("此设备不支持该语言", "请切换识别语言或选择自动。")
            case CommunityPageOCR.Failure.invalidImage:
                recognition = .unavailable("无法处理这张图片", "原图尺寸过大或无法解码。")
            default:
                recognition = .unavailable("文字识别失败", "请切换识别语言或稍后重试。")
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

private struct MobileSystemDictionarySheet: UIViewControllerRepresentable {
    let term: String

    func makeUIViewController(context: Context) -> UIReferenceLibraryViewController {
        UIReferenceLibraryViewController(term: term)
    }

    func updateUIViewController(_ uiViewController: UIReferenceLibraryViewController, context: Context) {}
}

private struct MobileOCRSelectableTextView: UIViewRepresentable {
    let text: String
    @Binding var selection: String

    final class Coordinator: NSObject, UITextViewDelegate {
        let selection: Binding<String>
        init(_ selection: Binding<String>) { self.selection = selection }
        func textViewDidChangeSelection(_ textView: UITextView) {
            let picked = (textView.text as NSString)
                .substring(with: textView.selectedRange)
                .trimmingCharacters(in: .whitespacesAndNewlines)
            if selection.wrappedValue != picked {
                selection.wrappedValue = picked
            }
        }
    }

    func makeCoordinator() -> Coordinator { Coordinator($selection) }

    func makeUIView(context: Context) -> UITextView {
        let view = UITextView()
        view.isEditable = false
        view.isSelectable = true
        view.backgroundColor = .clear
        view.font = .preferredFont(forTextStyle: .callout)
        view.textColor = .label
        view.textContainerInset = UIEdgeInsets(top: 2, left: 0, bottom: 2, right: 0)
        view.text = text
        view.delegate = context.coordinator
        return view
    }

    func updateUIView(_ view: UITextView, context: Context) {
        if view.text != text {
            view.text = text
        }
    }
}
