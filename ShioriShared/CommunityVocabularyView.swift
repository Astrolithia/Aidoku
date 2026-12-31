import SwiftUI
import UniformTypeIdentifiers
#if os(macOS)
import AppKit
#else
import UIKit
#endif

private extension UTType {
    nonisolated static var shioriMarkdown: UTType {
        UTType(filenameExtension: "md") ?? .plainText
    }
}

private extension CommunityVocabularyBook.ExportFormat {
    nonisolated var contentType: UTType {
        switch self {
        case .tsv: .tabSeparatedText
        case .csv: .commaSeparatedText
        case .markdown: .shioriMarkdown
        }
    }
}

private nonisolated struct CommunityVocabularyExportDocument: FileDocument {
    static var readableContentTypes: [UTType] {
        [.tabSeparatedText, .commaSeparatedText, .shioriMarkdown, .plainText]
    }

    let text: String

    init(text: String) {
        self.text = text
    }

    init(configuration: ReadConfiguration) throws {
        guard let data = configuration.file.regularFileContents,
              let string = String(data: data, encoding: .utf8) else {
            throw CocoaError(.fileReadCorruptFile)
        }
        self.text = string
    }

    func fileWrapper(configuration: WriteConfiguration) throws -> FileWrapper {
        FileWrapper(regularFileWithContents: Data(text.utf8))
    }
}

struct CommunityVocabularyView: View {
    var scopedSource: CommunityVocabularyBook.Source? = nil
    var isPrivateOrigin: Bool = false
    var presentedAsSheet: Bool = false

    @Environment(\.dismiss) private var dismiss
    @Environment(\.colorScheme) private var colorScheme
    @Environment(\.colorSchemeContrast) private var colorSchemeContrast
    @Environment(\.accessibilityReduceTransparency) private var reduceTransparency
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    #if !os(macOS)
    @Environment(\.horizontalSizeClass) private var horizontalSizeClass
    #endif
    @ObservedObject private var store = CommunityVocabularyStore.shared

    @State private var filter: CommunityVocabularyBook.Filter = .all
    @State private var selectedWorkID: String?
    @State private var searchText = ""
    @State private var selectedEntryID: UUID?
    @State private var editorDraft: EditorSession?
    @State private var exportRequest: ExportRequest?
    @State private var exportNotice: String?
    @State private var exportFailed = false
    @State private var confirmingClearAll = false
    @State private var showingDictionary = false
    #if os(iOS)
    @State private var lookupTerm: LookupSession?
    private struct LookupSession: Identifiable {
        let id = UUID()
        let value: String
    }
    #endif

    private struct EditorSession: Identifiable {
        let id = UUID()
        let draft: CommunityVocabularyBook.Draft
        let isPrivateOrigin: Bool
    }

    private struct ExportRequest {
        let format: CommunityVocabularyBook.ExportFormat
        let document: CommunityVocabularyExportDocument
        let filename: String
    }

    private var scopedWorkID: String? {
        guard let source = scopedSource, !source.workTitle.isEmpty else { return nil }
        return source.workKey ?? "title:\(source.workTitle)"
    }

    private var visibleEntries: [CommunityVocabularyBook.Entry] {
        store.book.filtered(filter: filter, workID: selectedWorkID, query: searchText)
    }

    private var workOptions: [CommunityVocabularyBook.WorkOption] {
        store.book.workOptions()
    }

    var body: some View {
        content
            .navigationTitle("生词与笔记")
            #if os(iOS)
            .navigationBarTitleDisplayMode(presentedAsSheet ? .inline : .large)
            #endif
            .searchable(text: $searchText, prompt: "搜索词条、读音、释义或出处")
            .toolbar { toolbarContent }
            .onAppear {
                if selectedWorkID == nil, let scopedWorkID, !isPrivateOrigin {
                    selectedWorkID = scopedWorkID
                }
            }
            .sheet(isPresented: $showingDictionary) { CommunityOfflineDictionaryView() }
            .sheet(item: $editorDraft) { session in
                CommunityVocabularyEditorSheet(
                    initialDraft: session.draft,
                    isPrivateOrigin: session.isPrivateOrigin
                )
            }
            #if os(iOS)
            .sheet(item: $lookupTerm) { item in
                VocabularyDictionaryController(term: item.value)
            }
            #endif
            .fileExporter(
                isPresented: Binding(
                    get: { exportRequest != nil },
                    set: { if !$0 { exportRequest = nil } }
                ),
                document: exportRequest?.document,
                contentType: exportRequest?.format.contentType ?? .plainText,
                defaultFilename: exportRequest?.filename ?? "shiori-vocabulary"
            ) { result in
                switch result {
                case .success(let url):
                    exportFailed = false
                    exportNotice = "已导出：\(url.lastPathComponent)"
                case .failure(let error):
                    if (error as NSError).code != NSUserCancelledError {
                        exportFailed = true
                        exportNotice = "导出失败：\(error.localizedDescription)"
                    }
                }
            }
            .confirmationDialog(
                "清空全部生词与阅读笔记？",
                isPresented: $confirmingClearAll,
                titleVisibility: .visible
            ) {
                Button("清空全部", role: .destructive) {
                    store.removeAll()
                    selectedWorkID = nil
                }
                Button("取消", role: .cancel) {}
            } message: {
                Text("此操作无法撤销。建议先通过右上角导出备份。")
            }
    }

    @ViewBuilder
    private var content: some View {
        #if os(macOS)
        macContent
        #else
        iosContent
        #endif
    }

    #if os(macOS)
    private var selectedMacEntry: CommunityVocabularyBook.Entry? {
        if let selectedEntryID, let match = visibleEntries.first(where: { $0.id == selectedEntryID }) {
            return match
        }
        return visibleEntries.first
    }

    private var macContent: some View {
        VStack(spacing: 0) {
            macFilterHeader
            if let error = store.error {
                noticeBanner(error, isError: true)
                    .padding(.horizontal, 28)
                    .padding(.bottom, 10)
            } else if let exportNotice {
                noticeBanner(exportNotice, isError: exportFailed)
                    .padding(.horizontal, 28)
                    .padding(.bottom, 10)
            }

            if store.book.entries.isEmpty {
                macEmptyState(
                    icon: "text.book.closed",
                    title: "还没有生词或阅读笔记",
                    description: "在漫画中识别文字后可直接收藏生词，也可以在阅读时随手记录想法。记录仅保存在本机，可随时导出为 Anki TSV 或 Markdown。"
                ) {
                    GlassEffectContainer(spacing: 10) {
                        HStack(spacing: 10) {
                            Button {
                                openNewDraft(kind: .vocabulary)
                            } label: {
                                Label("新建一条记录", systemImage: "plus")
                                    .shioriMacGlassPill(.prominent)
                            }
                            .buttonStyle(.plain)

                            Button {
                                showingDictionary = true
                            } label: {
                                Text("打开离线词典")
                                    .shioriMacGlassPill(.regular)
                            }
                            .buttonStyle(.plain)
                        }
                    }
                }
            } else if visibleEntries.isEmpty {
                macEmptyState(
                    icon: "magnifyingglass",
                    title: "没有匹配的记录",
                    description: "可以切换筛选条件，或为当前作品新建一条记录。"
                ) {
                    GlassEffectContainer(spacing: 10) {
                        HStack(spacing: 10) {
                            if selectedWorkID != nil || filter != .all || !searchText.isEmpty {
                                Button {
                                    filter = .all
                                    selectedWorkID = nil
                                    searchText = ""
                                } label: {
                                    Text("重置筛选")
                                        .shioriMacGlassPill(.regular)
                                }
                                .buttonStyle(.plain)
                            }
                            Button {
                                openNewDraft(kind: filter == .note ? .note : .vocabulary)
                            } label: {
                                Label("新建记录", systemImage: "plus")
                                    .shioriMacGlassPill(.prominent)
                            }
                            .buttonStyle(.plain)
                        }
                    }
                }
            } else {
                GeometryReader { proxy in
                    if proxy.size.width >= 760 {
                        HStack(spacing: 16) {
                            macEntryListPane
                                .frame(width: min(390, max(320, proxy.size.width * 0.37)))

                            if let active = selectedMacEntry {
                                macEntryDetailPane(active)
                                    .frame(maxWidth: .infinity, maxHeight: .infinity)
                            }
                        }
                        .padding(.horizontal, 28)
                        .padding(.bottom, 22)
                    } else {
                        ScrollView {
                            LazyVStack(alignment: .leading, spacing: 10) {
                                ForEach(visibleEntries) { entry in
                                    macEntryListRow(entry, isSelected: selectedMacEntry?.id == entry.id, opensEditorOnTap: true)
                                }
                            }
                            .padding(.horizontal, 28)
                            .padding(.bottom, 28)
                        }
                    }
                }
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .background(ShioriMacPalette.canvas(for: colorScheme))
        .onChange(of: visibleEntries.map(\.id)) { _, ids in
            if let selectedEntryID, !ids.contains(selectedEntryID) {
                self.selectedEntryID = ids.first
            }
        }
    }

    private var macFilterHeader: some View {
        let isDark = colorScheme == .dark
        let selectedTint = isDark ? Color.white.opacity(0.22) : Color.black.opacity(0.11)
        let segmentedRow = HStack(spacing: 2) {
            ForEach(CommunityVocabularyBook.Filter.allCases, id: \.self) { item in
                let selected = filter == item
                Button {
                    filter = item
                } label: {
                    let pillLabel = Text(item.title)
                        .font(ShioriMacGlass.controlFont(weight: selected ? .semibold : .medium))
                        .foregroundStyle(selected ? Color.primary : Color.secondary)
                        .padding(.horizontal, 14)
                        .frame(height: ShioriMacGlass.controlHeight - 4)
                        .contentShape(Capsule())
                    if reduceTransparency {
                        pillLabel.background {
                            if selected { Capsule().fill(selectedTint) }
                        }
                    } else {
                        pillLabel.glassEffect(
                            selected ? .regular.tint(selectedTint).interactive() : .identity,
                            in: Capsule()
                        )
                    }
                }
                .buttonStyle(.plain)
                .accessibilityAddTraits(selected ? .isSelected : [])
            }
        }
        .padding(2)
        .frame(height: ShioriMacGlass.controlHeight)

        return HStack(spacing: 12) {
            GlassEffectContainer(spacing: 2) {
                if reduceTransparency {
                    segmentedRow
                        .background(ShioriMacPalette.cardSurface(for: colorScheme), in: Capsule())
                        .overlay {
                            Capsule().strokeBorder(
                                ShioriMacPalette.cardBorder(for: colorScheme, contrast: colorSchemeContrast),
                                lineWidth: colorSchemeContrast == .increased ? 1.25 : 0.75
                            )
                        }
                } else {
                    segmentedRow
                        .glassEffect(.regular, in: Capsule())
                        .overlay {
                            if colorSchemeContrast == .increased {
                                Capsule().strokeBorder(ShioriMacPalette.cardBorder(for: colorScheme, contrast: .increased), lineWidth: 1)
                            }
                        }
                }
            }

            Spacer(minLength: 8)

            GlassEffectContainer(spacing: 8) {
                HStack(spacing: 8) {
                    ShioriMacGlassTag(
                        text: store.book.entries.isEmpty
                            ? "0 条记录"
                            : "共 \(visibleEntries.count) 条 · \(store.book.vocabularyCount) 生词 · \(store.book.noteCount) 笔记",
                        size: .regular
                    )

                    Menu {
                        Button {
                            selectedWorkID = nil
                        } label: {
                            if selectedWorkID == nil {
                                Label("全部作品", systemImage: "checkmark")
                            } else {
                                Text("全部作品")
                            }
                        }
                        if let scopedWorkID, let title = scopedSource?.workTitle, !title.isEmpty,
                           !workOptions.contains(where: { $0.id == scopedWorkID }) {
                            Button {
                                selectedWorkID = scopedWorkID
                            } label: {
                                if selectedWorkID == scopedWorkID {
                                    Label("当前作品：\(title)", systemImage: "checkmark")
                                } else {
                                    Text("当前作品：\(title)")
                                }
                            }
                        }
                        if !workOptions.isEmpty {
                            Divider()
                            ForEach(workOptions) { option in
                                Button {
                                    selectedWorkID = option.id
                                } label: {
                                    let label = "\(option.title)（\(option.count)）"
                                    if selectedWorkID == option.id {
                                        Label(label, systemImage: "checkmark")
                                    } else {
                                        Text(label)
                                    }
                                }
                            }
                        }
                    } label: {
                        HStack(spacing: 6) {
                            Image(systemName: "books.vertical")
                                .font(ShioriMacGlass.controlFont(weight: .medium))
                            Text(selectedWorkTitle)
                                .lineLimit(1)
                        }
                    }
                    .menuStyle(.borderlessButton)
                    .menuIndicator(.visible)
                    .shioriMacGlassPill(selectedWorkID == nil ? .regular : .tinted)
                    .disabled(workOptions.isEmpty && scopedWorkID == nil)
                }
            }
        }
        .padding(.horizontal, 28)
        .padding(.top, 16)
        .padding(.bottom, 14)
    }

    private var macEntryListPane: some View {
        let paneShape = RoundedRectangle(cornerRadius: 16, style: .continuous)
        return VStack(spacing: 0) {
            HStack {
                Text("最近收录")
                    .font(.system(size: 13.5, weight: .semibold))
                    .foregroundStyle(.primary)
                Spacer()
                Text("\(visibleEntries.count) 条")
                    .font(ShioriMacGlass.controlFont(weight: .regular))
                    .foregroundStyle(.secondary)
                    .monospacedDigit()
            }
            .padding(.horizontal, 16)
            .padding(.vertical, 12)

            Divider()
                .opacity(colorScheme == .dark ? 0.5 : 0.45)

            ScrollView {
                LazyVStack(alignment: .leading, spacing: 4) {
                    ForEach(visibleEntries) { entry in
                        macEntryListRow(
                            entry,
                            isSelected: selectedMacEntry?.id == entry.id,
                            opensEditorOnTap: false
                        )
                    }
                }
                .padding(8)
            }
            .scrollIndicators(.automatic)
        }
        .frame(maxHeight: .infinity)
        .background(ShioriMacPalette.cardSurface(for: colorScheme), in: paneShape)
        .clipShape(paneShape)
        .overlay {
            paneShape.strokeBorder(
                ShioriMacPalette.cardBorder(for: colorScheme, contrast: colorSchemeContrast),
                lineWidth: colorSchemeContrast == .increased ? 1.0 : 0.5
            )
        }
    }

    private func macEntryListRow(
        _ entry: CommunityVocabularyBook.Entry,
        isSelected: Bool,
        opensEditorOnTap: Bool
    ) -> some View {
        let isDark = colorScheme == .dark
        let rowShape = RoundedRectangle(cornerRadius: 12, style: .continuous)
        let selectedBg = Color.primary.opacity(isDark ? 0.10 : 0.065)
        return Button {
            selectedEntryID = entry.id
            if opensEditorOnTap {
                editorDraft = EditorSession(
                    draft: CommunityVocabularyBook.Draft(entry: entry),
                    isPrivateOrigin: false
                )
            }
        } label: {
            VStack(alignment: .leading, spacing: 5) {
                HStack(alignment: .firstTextBaseline, spacing: 8) {
                    Text(entry.term)
                        .font(.system(size: 15, weight: .semibold))
                        .foregroundStyle(.primary)
                        .lineLimit(1)
                    if !entry.reading.isEmpty {
                        Text(entry.reading)
                            .font(.system(size: 12.5))
                            .foregroundStyle(.secondary)
                            .lineLimit(1)
                    }
                    Spacer(minLength: 6)
                    Text(entry.updatedAt.formatted(date: .abbreviated, time: .omitted))
                        .font(.system(size: 11.5))
                        .foregroundStyle(.tertiary)
                }

                if !entry.meaning.isEmpty {
                    Text(entry.meaning)
                        .font(.system(size: 13))
                        .foregroundStyle(.secondary)
                        .lineLimit(1)
                }

                HStack(spacing: 6) {
                    if let citation = entry.source?.formattedCitation, !citation.isEmpty {
                        Text(citation)
                            .font(.system(size: 12))
                            .foregroundStyle(.tertiary)
                            .lineLimit(1)
                    }
                    Spacer(minLength: 6)
                    Text(entry.kind.title)
                        .font(.system(size: 12, weight: .medium))
                        .foregroundStyle(.secondary)
                }
            }
            .padding(.horizontal, 14)
            .padding(.vertical, 12)
            .frame(maxWidth: .infinity, alignment: .leading)
            .background(isSelected ? selectedBg : Color.clear, in: rowShape)
            .overlay {
                if isSelected {
                    rowShape.strokeBorder(
                        ShioriMacPalette.cardBorder(for: colorScheme, contrast: colorSchemeContrast),
                        lineWidth: 0.5
                    )
                }
            }
            .contentShape(rowShape)
        }
        .buttonStyle(.plain)
        .contextMenu { macEntryContextMenu(entry) }
    }

    private func macEntryDetailPane(_ entry: CommunityVocabularyBook.Entry) -> some View {
        let isDark = colorScheme == .dark
        let paneShape = RoundedRectangle(cornerRadius: 16, style: .continuous)
        let blockShape = RoundedRectangle(cornerRadius: 12, style: .continuous)
        let insetSurface = Color.primary.opacity(isDark ? 0.045 : 0.03)
        return ScrollView {
            VStack(alignment: .leading, spacing: 22) {
                HStack(alignment: .top, spacing: 16) {
                    VStack(alignment: .leading, spacing: 8) {
                        Text(entry.term)
                            .font(.system(size: 32, weight: .bold))
                            .foregroundStyle(.primary)
                            .textSelection(.enabled)

                        if !entry.reading.isEmpty {
                            Text(entry.reading)
                                .font(.system(size: 15, weight: .regular))
                                .foregroundStyle(.secondary)
                                .textSelection(.enabled)
                        }

                        GlassEffectContainer(spacing: 8) {
                            HStack(spacing: 8) {
                                ShioriMacGlassTag(text: entry.kind.title, size: .regular)
                                if !entry.language.isEmpty {
                                    ShioriMacGlassTag(text: entry.language, size: .regular)
                                }
                                if let workTitle = entry.source?.workTitle, !workTitle.isEmpty {
                                    ShioriMacGlassTag(text: workTitle, systemImage: "book.closed", size: .regular)
                                }
                            }
                        }
                        .padding(.top, 4)
                    }
                    .frame(maxWidth: .infinity, alignment: .leading)

                    GlassEffectContainer(spacing: 8) {
                        HStack(spacing: 8) {
                            Button {
                                editorDraft = EditorSession(
                                    draft: CommunityVocabularyBook.Draft(entry: entry),
                                    isPrivateOrigin: false
                                )
                            } label: {
                                Label("编辑", systemImage: "pencil")
                                    .shioriMacGlassPill(.prominent)
                            }
                            .buttonStyle(.plain)

                            Button {
                                copyText(entry.term, notice: "已复制词条")
                            } label: {
                                Text("复制词条")
                                    .shioriMacGlassPill(.regular)
                            }
                            .buttonStyle(.plain)

                            Button(role: .destructive) {
                                store.remove(id: entry.id)
                            } label: {
                                Image(systemName: "trash")
                                    .shioriMacGlassCircle()
                            }
                            .buttonStyle(.plain)
                            .help("删除此记录")
                            .accessibilityLabel("删除此记录")
                        }
                    }
                }

                Divider()
                    .opacity(isDark ? 0.5 : 0.45)

                if !entry.meaning.isEmpty {
                    VStack(alignment: .leading, spacing: 10) {
                        Text("释义与笔记")
                            .font(.system(size: 13, weight: .semibold))
                            .foregroundStyle(.tertiary)

                        Text(entry.meaning)
                            .font(.system(size: 14.5))
                            .lineSpacing(6)
                            .foregroundStyle(.primary.opacity(0.92))
                            .textSelection(.enabled)
                            .frame(maxWidth: .infinity, alignment: .leading)
                            .padding(16)
                            .background(insetSurface, in: blockShape)
                            .overlay {
                                blockShape.strokeBorder(
                                    ShioriMacPalette.cardBorder(for: colorScheme, contrast: colorSchemeContrast),
                                    lineWidth: 0.5
                                )
                            }
                    }
                }

                if !entry.context.isEmpty || (entry.source?.formattedCitation.isEmpty == false) {
                    VStack(alignment: .leading, spacing: 10) {
                        Text("原书出处语境")
                            .font(.system(size: 13, weight: .semibold))
                            .foregroundStyle(.tertiary)

                        VStack(alignment: .leading, spacing: 14) {
                            if !entry.context.isEmpty {
                                HStack(alignment: .top, spacing: 12) {
                                    RoundedRectangle(cornerRadius: 1.5)
                                        .fill(Color.primary.opacity(0.55))
                                        .frame(width: 3)
                                    Text(entry.context)
                                        .font(.system(size: 15.5, weight: .medium))
                                        .lineSpacing(5)
                                        .foregroundStyle(.primary)
                                        .textSelection(.enabled)
                                }
                                .fixedSize(horizontal: false, vertical: true)
                            }

                            HStack(spacing: 10) {
                                if let citation = entry.source?.formattedCitation, !citation.isEmpty {
                                    Label(citation, systemImage: "book.closed")
                                        .font(ShioriMacGlass.controlFont(weight: .regular))
                                        .foregroundStyle(.secondary)
                                        .lineLimit(1)
                                }
                                Spacer(minLength: 8)
                                Button {
                                    let md = CommunityVocabularyBook.export([entry], format: .markdown)
                                    copyText(md, notice: "已复制 Markdown")
                                } label: {
                                    Text("复制为 Markdown")
                                        .shioriMacGlassPill(.regular)
                                }
                                .buttonStyle(.plain)
                            }
                        }
                        .padding(18)
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .background(insetSurface, in: blockShape)
                        .overlay {
                            blockShape.strokeBorder(
                                ShioriMacPalette.cardBorder(for: colorScheme, contrast: colorSchemeContrast),
                                lineWidth: 0.5
                            )
                        }
                    }
                }

                Spacer(minLength: 12)

                HStack {
                    Text("更新于 \(entry.updatedAt.formatted(date: .abbreviated, time: .shortened))")
                    Spacer()
                    Text("生词本仅保存在本机，不参与自动备份或 WebDAV 同步")
                }
                .font(.system(size: 12))
                .foregroundStyle(.tertiary)
            }
            .padding(28)
        }
        .background(ShioriMacPalette.cardSurface(for: colorScheme), in: paneShape)
        .clipShape(paneShape)
        .overlay {
            paneShape.strokeBorder(
                ShioriMacPalette.cardBorder(for: colorScheme, contrast: colorSchemeContrast),
                lineWidth: colorSchemeContrast == .increased ? 1.0 : 0.5
            )
        }
    }

    @ViewBuilder
    private func macEntryContextMenu(_ entry: CommunityVocabularyBook.Entry) -> some View {
        Button("编辑", systemImage: "pencil") {
            editorDraft = EditorSession(
                draft: CommunityVocabularyBook.Draft(entry: entry),
                isPrivateOrigin: false
            )
        }
        Button("复制词条", systemImage: "doc.on.doc") {
            copyText(entry.term, notice: "已复制词条")
        }
        Button("复制为 Markdown", systemImage: "doc.plaintext") {
            let md = CommunityVocabularyBook.export([entry], format: .markdown)
            copyText(md, notice: "已复制 Markdown")
        }
        Divider()
        Button("删除", systemImage: "trash", role: .destructive) {
            store.remove(id: entry.id)
        }
    }

    private func macEmptyState<Actions: View>(
        icon: String,
        title: String,
        description: String,
        @ViewBuilder actions: () -> Actions
    ) -> some View {
        let iconShape = RoundedRectangle(cornerRadius: 20, style: .continuous)
        return VStack(spacing: 14) {
            Image(systemName: icon)
                .font(.system(size: 28, weight: .medium))
                .foregroundStyle(.primary)
                .frame(width: 68, height: 68)
                .background(ShioriMacPalette.cardSurface(for: colorScheme), in: iconShape)
                .overlay {
                    iconShape.strokeBorder(
                        ShioriMacPalette.cardBorder(for: colorScheme, contrast: colorSchemeContrast),
                        lineWidth: colorSchemeContrast == .increased ? 1 : 0.75
                    )
                }

            Text(title)
                .font(.title3.weight(.bold))
                .foregroundStyle(.primary)

            Text(description)
                .font(.system(size: 13.5, weight: .regular))
                .foregroundStyle(Color.primary.opacity(colorScheme == .dark ? 0.76 : 0.72))
                .lineSpacing(3)
                .multilineTextAlignment(.center)
                .frame(maxWidth: 420)

            actions()
                .padding(.top, 4)
        }
        .padding(32)
        .frame(maxWidth: .infinity, maxHeight: .infinity)
    }
    #endif

    #if !os(macOS)
    private var selectedPadEntry: CommunityVocabularyBook.Entry? {
        if let selectedEntryID, let match = visibleEntries.first(where: { $0.id == selectedEntryID }) {
            return match
        }
        return visibleEntries.first
    }

    private var padCanvasColor: Color {
        Color(uiColor: UIColor { traits in
            traits.userInterfaceStyle == .dark
                ? UIColor.black
                : UIColor(red: 0.969, green: 0.973, blue: 0.980, alpha: 1)
        })
    }

    private var padCardColor: Color {
        Color(uiColor: UIColor { traits in
            traits.userInterfaceStyle == .dark
                ? UIColor(red: 0.055, green: 0.055, blue: 0.063, alpha: 1)
                : UIColor.white
        })
    }

    private var padCardBorder: Color {
        if colorSchemeContrast == .increased {
            return colorScheme == .dark ? Color.white.opacity(0.30) : Color.black.opacity(0.24)
        }
        return colorScheme == .dark ? Color.white.opacity(0.14) : Color.black.opacity(0.07)
    }

    private var padCinemaContent: some View {
        VStack(spacing: 0) {
            padCinemaHeader

            if let error = store.error {
                noticeBanner(error, isError: true)
                    .padding(.horizontal, 28)
                    .padding(.bottom, 10)
            } else if let exportNotice {
                noticeBanner(exportNotice, isError: exportFailed)
                    .padding(.horizontal, 28)
                    .padding(.bottom, 10)
            }

            if store.book.entries.isEmpty {
                padEmptyState(
                    icon: "text.book.closed",
                    title: "还没有生词或阅读笔记",
                    description: "在漫画阅读器中划选 OCR 识别词句即可存入生词本，也可随手记录阅读想法，并随时导出为 Anki TSV 或 Markdown。"
                ) {
                    GlassEffectContainer(spacing: 10) {
                        HStack(spacing: 10) {
                            padProminentButton(title: "新建一条记录", systemImage: "plus") {
                                openNewDraft(kind: .vocabulary)
                            }
                            Button {
                                showingDictionary = true
                            } label: {
                                Text("离线词典")
                                    .font(.subheadline.weight(.medium))
                                    .foregroundStyle(.primary)
                                    .padding(.horizontal, 16)
                                    .frame(minHeight: 44)
                                    .shioriMobileGlassCapsule(interactive: true)
                                    .contentShape(Capsule())
                            }
                            .buttonStyle(.plain)
                        }
                    }
                }
            } else if visibleEntries.isEmpty {
                padEmptyState(
                    icon: "magnifyingglass",
                    title: "没有匹配的记录",
                    description: "可以切换筛选条件，或新建一条生词/笔记记录。"
                ) {
                    GlassEffectContainer(spacing: 10) {
                        HStack(spacing: 10) {
                            if selectedWorkID != nil || filter != .all || !searchText.isEmpty {
                                Button {
                                    filter = .all
                                    selectedWorkID = nil
                                    searchText = ""
                                } label: {
                                    Text("重置筛选")
                                        .font(.subheadline.weight(.medium))
                                        .foregroundStyle(.primary)
                                        .padding(.horizontal, 16)
                                        .frame(minHeight: 44)
                                        .shioriMobileGlassCapsule(interactive: true)
                                        .contentShape(Capsule())
                                }
                                .buttonStyle(.plain)
                            }
                            padProminentButton(title: "新建记录", systemImage: "plus") {
                                openNewDraft(kind: filter == .note ? .note : .vocabulary)
                            }
                        }
                    }
                }
            } else {
                GeometryReader { proxy in
                    if proxy.size.width >= 720 {
                        HStack(spacing: 18) {
                            padEntryListPane
                                .frame(width: min(368, max(300, proxy.size.width * 0.34)))

                            if let active = selectedPadEntry {
                                padEntryReviewPane(active)
                                    .frame(maxWidth: .infinity, maxHeight: .infinity)
                            }
                        }
                        .padding(.horizontal, 28)
                        .padding(.bottom, 24)
                    } else {
                        ScrollView {
                            LazyVStack(alignment: .leading, spacing: 8) {
                                ForEach(visibleEntries) { entry in
                                    padEntryListRow(entry, isSelected: selectedPadEntry?.id == entry.id, opensEditorOnTap: true)
                                }
                            }
                            .padding(.horizontal, 24)
                            .padding(.bottom, 28)
                        }
                    }
                }
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .background(padCanvasColor)
        .onChange(of: visibleEntries.map(\.id)) { _, ids in
            if let selectedEntryID, !ids.contains(selectedEntryID) {
                self.selectedEntryID = ids.first
            }
        }
    }

    private var padCinemaHeader: some View {
        let isDark = colorScheme == .dark
        let selectedFill = isDark ? Color.white.opacity(0.92) : Color(red: 0.08, green: 0.08, blue: 0.10)
        let selectedFg: Color = isDark ? .black : .white
        let targetEntries = visibleEntries.isEmpty ? store.book.entries : visibleEntries

        return HStack(spacing: 12) {
            GlassEffectContainer(spacing: 8) {
                HStack(spacing: 8) {
                    Text(store.book.entries.isEmpty
                        ? "0 条记录"
                        : "共 \(visibleEntries.count) 条 · \(store.book.vocabularyCount) 生词 · \(store.book.noteCount) 笔记")
                        .font(.footnote.weight(.medium).monospacedDigit())
                        .foregroundStyle(.secondary)
                        .padding(.horizontal, 13)
                        .frame(minHeight: 38)
                        .shioriMobileGlassCapsule()

                    if !workOptions.isEmpty || scopedWorkID != nil {
                        Menu {
                            Button {
                                selectedWorkID = nil
                            } label: {
                                if selectedWorkID == nil {
                                    Label("全部作品", systemImage: "checkmark")
                                } else {
                                    Text("全部作品")
                                }
                            }
                            if let scopedWorkID, let title = scopedSource?.workTitle, !title.isEmpty,
                               !workOptions.contains(where: { $0.id == scopedWorkID }) {
                                Button {
                                    selectedWorkID = scopedWorkID
                                } label: {
                                    if selectedWorkID == scopedWorkID {
                                        Label("当前作品：\(title)", systemImage: "checkmark")
                                    } else {
                                        Text("当前作品：\(title)")
                                    }
                                }
                            }
                            if !workOptions.isEmpty {
                                Divider()
                                ForEach(workOptions) { option in
                                    Button {
                                        selectedWorkID = option.id
                                    } label: {
                                        let label = "\(option.title)（\(option.count)）"
                                        if selectedWorkID == option.id {
                                            Label(label, systemImage: "checkmark")
                                        } else {
                                            Text(label)
                                        }
                                    }
                                }
                            }
                        } label: {
                            HStack(spacing: 6) {
                                Image(systemName: "books.vertical")
                                    .font(.caption.weight(.medium))
                                Text(selectedWorkTitle)
                                    .font(.footnote.weight(.medium))
                                    .lineLimit(1)
                                Image(systemName: "chevron.down")
                                    .font(.caption2.weight(.semibold))
                                    .foregroundStyle(.secondary)
                            }
                            .foregroundStyle(.primary)
                            .padding(.horizontal, 13)
                            .frame(minHeight: 44)
                            .shioriMobileGlassCapsule(interactive: true)
                            .contentShape(Capsule())
                        }
                    }
                }
            }

            Spacer(minLength: 8)

            GlassEffectContainer(spacing: 8) {
                HStack(spacing: 8) {
                    HStack(spacing: 2) {
                        ForEach(CommunityVocabularyBook.Filter.allCases, id: \.self) { item in
                            let selected = filter == item
                            Button {
                                withAnimation(reduceMotion ? nil : .snappy(duration: 0.2)) { filter = item }
                            } label: {
                                Text(item.title)
                                    .font(.footnote.weight(selected ? .semibold : .medium))
                                    .foregroundStyle(selected ? selectedFg : .secondary)
                                    .padding(.horizontal, 13)
                                    .frame(minHeight: 34)
                                    .background {
                                        if selected {
                                            Capsule().fill(selectedFill)
                                        }
                                    }
                                    .frame(minHeight: 44)
                                    .contentShape(Capsule())
                            }
                            .buttonStyle(.plain)
                            .accessibilityAddTraits(selected ? .isSelected : [])
                        }
                    }
                    .padding(.horizontal, 4)
                    .shioriMobileGlassCapsule()

                    if !targetEntries.isEmpty {
                        Button {
                            prepareExport(entries: targetEntries, format: .tsv)
                        } label: {
                            HStack(spacing: 5) {
                                Image(systemName: "square.and.arrow.up")
                                    .font(.caption.weight(.semibold))
                                Text("导出 Anki TSV")
                                    .font(.footnote.weight(.semibold))
                            }
                            .foregroundStyle(selectedFg)
                            .padding(.horizontal, 14)
                            .frame(minHeight: 44)
                            .shioriMobileGlassCapsule(tint: selectedFill, interactive: true, prominent: true)
                            .contentShape(Capsule())
                        }
                        .buttonStyle(.plain)
                    }
                }
            }
        }
        .padding(.horizontal, 28)
        .padding(.top, 8)
        .padding(.bottom, 14)
    }

    private var padEntryListPane: some View {
        let paneShape = RoundedRectangle(cornerRadius: 20, style: .continuous)
        return VStack(spacing: 0) {
            HStack {
                Text("最近收录")
                    .font(.subheadline.weight(.semibold))
                    .foregroundStyle(.primary)
                Spacer()
                Text("\(visibleEntries.count) 条")
                    .font(.footnote.monospacedDigit())
                    .foregroundStyle(.secondary)
            }
            .padding(.horizontal, 16)
            .padding(.vertical, 13)

            Divider()
                .opacity(colorScheme == .dark ? 0.38 : 0.45)

            ScrollView {
                LazyVStack(alignment: .leading, spacing: 6) {
                    ForEach(visibleEntries) { entry in
                        padEntryListRow(
                            entry,
                            isSelected: selectedPadEntry?.id == entry.id,
                            opensEditorOnTap: false
                        )
                    }
                }
                .padding(10)
            }
        }
        .frame(maxHeight: .infinity)
        .background(padCardColor, in: paneShape)
        .clipShape(paneShape)
        .overlay {
            paneShape.strokeBorder(padCardBorder, lineWidth: colorSchemeContrast == .increased ? 1.0 : 0.6)
        }
    }

    private func padEntryListRow(
        _ entry: CommunityVocabularyBook.Entry,
        isSelected: Bool,
        opensEditorOnTap: Bool
    ) -> some View {
        let isDark = colorScheme == .dark
        let rowShape = RoundedRectangle(cornerRadius: 14, style: .continuous)
        let selectedBg = Color.primary.opacity(isDark ? 0.10 : 0.065)

        return Button {
            selectedEntryID = entry.id
            if opensEditorOnTap {
                editorDraft = EditorSession(
                    draft: CommunityVocabularyBook.Draft(entry: entry),
                    isPrivateOrigin: false
                )
            }
        } label: {
            VStack(alignment: .leading, spacing: 5) {
                HStack(alignment: .firstTextBaseline, spacing: 8) {
                    Text(entry.term)
                        .font(.system(.body, design: .serif, weight: .semibold))
                        .foregroundStyle(.primary)
                        .lineLimit(1)
                    if !entry.reading.isEmpty {
                        Text(entry.reading)
                            .font(.caption)
                            .foregroundStyle(.secondary)
                            .lineLimit(1)
                    }
                    Spacer(minLength: 6)
                    Text(entry.updatedAt.formatted(date: .abbreviated, time: .omitted))
                        .font(.caption2)
                        .foregroundStyle(.tertiary)
                }

                if !entry.meaning.isEmpty {
                    Text(entry.meaning)
                        .font(.footnote)
                        .foregroundStyle(.secondary)
                        .lineLimit(1)
                }

                HStack(spacing: 6) {
                    if let citation = entry.source?.formattedCitation, !citation.isEmpty {
                        Text(citation)
                            .font(.caption2)
                            .foregroundStyle(.tertiary)
                            .lineLimit(1)
                    }
                    Spacer(minLength: 6)
                    Text(entry.kind.title)
                        .font(.caption2.weight(.medium))
                        .foregroundStyle(.secondary)
                        .padding(.horizontal, 7)
                        .padding(.vertical, 2)
                        .background(Color.primary.opacity(isDark ? 0.08 : 0.055), in: Capsule())
                }
            }
            .padding(.horizontal, 14)
            .padding(.vertical, 12)
            .frame(maxWidth: .infinity, alignment: .leading)
            .background(isSelected ? selectedBg : Color.clear, in: rowShape)
            .overlay {
                if isSelected {
                    rowShape.strokeBorder(padCardBorder, lineWidth: 0.6)
                }
            }
            .contentShape(rowShape)
        }
        .buttonStyle(.plain)
        .contextMenu {
            Button("编辑", systemImage: "pencil") {
                editorDraft = EditorSession(
                    draft: CommunityVocabularyBook.Draft(entry: entry),
                    isPrivateOrigin: false
                )
            }
            if entry.kind == .vocabulary {
                Button("系统查词", systemImage: "book.closed") {
                    lookupTerm = LookupSession(value: entry.term)
                }
            }
            Button("复制词条", systemImage: "doc.on.doc") {
                copyText(entry.term, notice: "已复制词条")
            }
            Button("复制为 Markdown", systemImage: "doc.plaintext") {
                let md = CommunityVocabularyBook.export([entry], format: .markdown)
                copyText(md, notice: "已复制 Markdown")
            }
            Divider()
            Button("删除", systemImage: "trash", role: .destructive) {
                store.remove(id: entry.id)
            }
        }
    }

    private func padEntryReviewPane(_ entry: CommunityVocabularyBook.Entry) -> some View {
        let isDark = colorScheme == .dark
        let paneShape = RoundedRectangle(cornerRadius: 22, style: .continuous)
        let blockShape = RoundedRectangle(cornerRadius: 14, style: .continuous)
        let insetSurface = Color.primary.opacity(isDark ? 0.045 : 0.03)
        let currentIdx = visibleEntries.firstIndex(where: { $0.id == entry.id })
        let prevEntry = currentIdx.flatMap { $0 > 0 ? visibleEntries[$0 - 1] : nil }
        let nextEntry = currentIdx.flatMap { $0 + 1 < visibleEntries.count ? visibleEntries[$0 + 1] : nil }

        return VStack(spacing: 0) {
            ScrollView {
                VStack(alignment: .leading, spacing: 22) {
                    HStack(alignment: .top, spacing: 16) {
                        VStack(alignment: .leading, spacing: 8) {
                            Text(entry.term)
                                .font(.system(.largeTitle, design: .serif, weight: .bold))
                                .foregroundStyle(.primary)
                                .textSelection(.enabled)

                            if !entry.reading.isEmpty {
                                Text(entry.reading)
                                    .font(.title3)
                                    .foregroundStyle(.secondary)
                                    .textSelection(.enabled)
                            }

                            HStack(spacing: 8) {
                                padMetaTag(entry.kind.title)
                                if !entry.language.isEmpty {
                                    padMetaTag(entry.language)
                                }
                                if let workTitle = entry.source?.workTitle, !workTitle.isEmpty {
                                    padMetaTag(workTitle, systemImage: "book.closed")
                                }
                            }
                            .padding(.top, 4)
                        }
                        .frame(maxWidth: .infinity, alignment: .leading)

                        HStack(spacing: 8) {
                            padCardActionButton(title: "编辑", systemImage: "pencil", prominent: true) {
                                editorDraft = EditorSession(
                                    draft: CommunityVocabularyBook.Draft(entry: entry),
                                    isPrivateOrigin: false
                                )
                            }

                            if entry.kind == .vocabulary {
                                padCardActionButton(title: "系统查词") {
                                    lookupTerm = LookupSession(value: entry.term)
                                }
                            }

                            padCardCircleButton(systemImage: "doc.on.doc", label: "复制词条") {
                                copyText(entry.term, notice: "已复制词条")
                            }

                            padCardCircleButton(systemImage: "trash", label: "删除此记录", role: .destructive) {
                                store.remove(id: entry.id)
                            }
                        }
                    }

                    Divider()
                        .opacity(isDark ? 0.40 : 0.45)

                    if !entry.meaning.isEmpty {
                        VStack(alignment: .leading, spacing: 10) {
                            Text("释义与笔记")
                                .font(.footnote.weight(.semibold))
                                .foregroundStyle(.tertiary)

                            Text(entry.meaning)
                                .font(.body)
                                .lineSpacing(6)
                                .foregroundStyle(.primary.opacity(0.92))
                                .textSelection(.enabled)
                                .frame(maxWidth: .infinity, alignment: .leading)
                                .padding(18)
                                .background(insetSurface, in: blockShape)
                                .overlay {
                                    blockShape.strokeBorder(padCardBorder, lineWidth: 0.5)
                                }
                        }
                    }

                    if !entry.context.isEmpty || (entry.source?.formattedCitation.isEmpty == false) {
                        VStack(alignment: .leading, spacing: 10) {
                            Text("原书出处语境")
                                .font(.footnote.weight(.semibold))
                                .foregroundStyle(.tertiary)

                            VStack(alignment: .leading, spacing: 14) {
                                if !entry.context.isEmpty {
                                    HStack(alignment: .top, spacing: 12) {
                                        RoundedRectangle(cornerRadius: 1.5)
                                            .fill(Color.primary.opacity(0.55))
                                            .frame(width: 3)
                                        Text(entry.context)
                                            .font(.system(.body, design: .serif, weight: .medium))
                                            .lineSpacing(5)
                                            .foregroundStyle(.primary)
                                            .textSelection(.enabled)
                                    }
                                    .fixedSize(horizontal: false, vertical: true)
                                }

                                HStack(spacing: 10) {
                                    if let citation = entry.source?.formattedCitation, !citation.isEmpty {
                                        Label(citation, systemImage: "book.closed")
                                            .font(.footnote)
                                            .foregroundStyle(.secondary)
                                            .lineLimit(1)
                                    }
                                    Spacer(minLength: 8)
                                    Button {
                                        let md = CommunityVocabularyBook.export([entry], format: .markdown)
                                        copyText(md, notice: "已复制 Markdown")
                                    } label: {
                                        Text("复制 Markdown")
                                            .font(.caption.weight(.medium))
                                            .foregroundStyle(.primary)
                                            .padding(.horizontal, 12)
                                            .frame(minHeight: 32)
                                            .background(padCanvasColor, in: Capsule())
                                            .overlay {
                                                Capsule().strokeBorder(padCardBorder, lineWidth: colorSchemeContrast == .increased ? 1 : 0.6)
                                            }
                                            .frame(minHeight: 44)
                                            .contentShape(Rectangle())
                                    }
                                    .buttonStyle(.plain)
                                }
                            }
                            .padding(18)
                            .frame(maxWidth: .infinity, alignment: .leading)
                            .background(insetSurface, in: blockShape)
                            .overlay {
                                blockShape.strokeBorder(padCardBorder, lineWidth: 0.5)
                            }
                        }
                    }
                }
                .padding(28)
            }

            Divider()
                .opacity(isDark ? 0.35 : 0.45)

            HStack(spacing: 12) {
                Text("更新于 \(entry.updatedAt.formatted(date: .abbreviated, time: .shortened)) · 仅保存于本机")
                    .font(.caption)
                    .foregroundStyle(.tertiary)
                    .lineLimit(1)

                Spacer(minLength: 8)

                HStack(spacing: 8) {
                    Button {
                        if let prevEntry { selectedEntryID = prevEntry.id }
                    } label: {
                        Label("上一条", systemImage: "chevron.left")
                            .font(.footnote.weight(.medium))
                            .foregroundStyle(prevEntry == nil ? .tertiary : .primary)
                            .padding(.horizontal, 13)
                            .frame(minHeight: 36)
                            .background(insetSurface, in: Capsule())
                            .overlay {
                                Capsule().strokeBorder(padCardBorder, lineWidth: colorSchemeContrast == .increased ? 1 : 0.6)
                            }
                            .frame(minHeight: 44)
                            .contentShape(Rectangle())
                    }
                    .buttonStyle(.plain)
                    .disabled(prevEntry == nil)

                    Button {
                        if let nextEntry { selectedEntryID = nextEntry.id }
                    } label: {
                        HStack(spacing: 4) {
                            Text("下一条")
                            Image(systemName: "chevron.right")
                        }
                        .font(.footnote.weight(.medium))
                        .foregroundStyle(nextEntry == nil ? .tertiary : .primary)
                        .padding(.horizontal, 13)
                        .frame(minHeight: 36)
                        .background(insetSurface, in: Capsule())
                        .overlay {
                            Capsule().strokeBorder(padCardBorder, lineWidth: colorSchemeContrast == .increased ? 1 : 0.6)
                        }
                        .frame(minHeight: 44)
                        .contentShape(Rectangle())
                    }
                    .buttonStyle(.plain)
                    .disabled(nextEntry == nil)
                }
            }
            .padding(.horizontal, 24)
            .padding(.vertical, 10)
        }
        .background(padCardColor, in: paneShape)
        .clipShape(paneShape)
        .overlay {
            paneShape.strokeBorder(padCardBorder, lineWidth: colorSchemeContrast == .increased ? 1 : 0.6)
        }
    }

    private func padMetaTag(_ text: String, systemImage: String? = nil) -> some View {
        let isDark = colorScheme == .dark
        return HStack(spacing: 5) {
            if let systemImage {
                Image(systemName: systemImage)
                    .font(.caption2)
            }
            Text(text)
                .font(.caption.weight(.medium))
                .lineLimit(1)
        }
        .foregroundStyle(.secondary)
        .padding(.horizontal, 11)
        .padding(.vertical, 6)
        .background(Color.primary.opacity(isDark ? 0.07 : 0.045), in: Capsule())
        .overlay {
            Capsule().strokeBorder(padCardBorder, lineWidth: colorSchemeContrast == .increased ? 1 : 0.5)
        }
    }

    private func padCardActionButton(
        title: String,
        systemImage: String? = nil,
        prominent: Bool = false,
        action: @escaping () -> Void
    ) -> some View {
        let isDark = colorScheme == .dark
        let fill = prominent
            ? (isDark ? Color.white.opacity(0.94) : Color(red: 0.08, green: 0.08, blue: 0.10))
            : Color.primary.opacity(isDark ? 0.08 : 0.05)
        let fg: Color = prominent ? (isDark ? .black : .white) : .primary
        return Button(action: action) {
            Group {
                if let systemImage {
                    Label(title, systemImage: systemImage)
                } else {
                    Text(title)
                }
            }
            .font(.subheadline.weight(prominent ? .semibold : .medium))
            .foregroundStyle(fg)
            .padding(.horizontal, 16)
            .frame(minHeight: 38)
            .background(fill, in: Capsule())
            .overlay {
                if !prominent {
                    Capsule().strokeBorder(padCardBorder, lineWidth: colorSchemeContrast == .increased ? 1 : 0.6)
                }
            }
            .frame(minHeight: 44)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
    }

    private func padCardCircleButton(
        systemImage: String,
        label: String,
        role: ButtonRole? = nil,
        action: @escaping () -> Void
    ) -> some View {
        let isDark = colorScheme == .dark
        return Button(role: role, action: action) {
            Image(systemName: systemImage)
                .font(.subheadline.weight(.medium))
                .foregroundStyle(.primary)
                .frame(width: 38, height: 38)
                .background(Color.primary.opacity(isDark ? 0.08 : 0.05), in: Circle())
                .overlay {
                    Circle().strokeBorder(padCardBorder, lineWidth: colorSchemeContrast == .increased ? 1 : 0.6)
                }
                .frame(width: 44, height: 44)
                .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityLabel(label)
    }

    private func padProminentButton(title: String, systemImage: String, action: @escaping () -> Void) -> some View {
        let isDark = colorScheme == .dark
        let fill = isDark ? Color.white.opacity(0.94) : Color(red: 0.08, green: 0.08, blue: 0.10)
        let fg: Color = isDark ? .black : .white
        return Button(action: action) {
            Label(title, systemImage: systemImage)
                .font(.subheadline.weight(.semibold))
                .foregroundStyle(fg)
                .padding(.horizontal, 16)
                .frame(minHeight: 44)
                .shioriMobileGlassCapsule(tint: fill, interactive: true, prominent: true)
                .contentShape(Capsule())
        }
        .buttonStyle(.plain)
    }

    private func padEmptyState<Actions: View>(
        icon: String,
        title: String,
        description: String,
        @ViewBuilder actions: () -> Actions
    ) -> some View {
        let iconShape = RoundedRectangle(cornerRadius: 20, style: .continuous)
        return VStack(spacing: 14) {
            Image(systemName: icon)
                .font(.title.weight(.medium))
                .foregroundStyle(.primary)
                .frame(width: 68, height: 68)
                .background(padCardColor, in: iconShape)
                .overlay {
                    iconShape.strokeBorder(padCardBorder, lineWidth: colorSchemeContrast == .increased ? 1 : 0.6)
                }

            Text(title)
                .font(.title3.weight(.bold))
                .foregroundStyle(.primary)

            Text(description)
                .font(.subheadline)
                .foregroundStyle(.secondary)
                .multilineTextAlignment(.center)
                .frame(maxWidth: 420)

            actions()
                .padding(.top, 4)
        }
        .padding(32)
        .frame(maxWidth: .infinity, maxHeight: .infinity)
    }
    #endif

    @ViewBuilder
    private var iosContent: some View {
        #if !os(macOS)
        if horizontalSizeClass == .regular && !presentedAsSheet {
            padCinemaContent
        } else {
            iosCompactListContent
        }
        #else
        iosCompactListContent
        #endif
    }

    @ViewBuilder
    private var iosCompactListContent: some View {
        VStack(spacing: 0) {
            filterHeader
            if let error = store.error {
                noticeBanner(error, isError: true)
            } else if let exportNotice {
                noticeBanner(exportNotice, isError: exportFailed)
            }

            if store.book.entries.isEmpty {
                ContentUnavailableView {
                    Label("还没有生词或阅读笔记", systemImage: "text.book.closed")
                } description: {
                    Text("在漫画中识别文字后可直接收藏生词，也可以在阅读时随手记录想法。记录仅保存在本机，可随时导出。")
                } actions: {
                    Button("新建一条记录", systemImage: "plus") {
                        openNewDraft(kind: .vocabulary)
                    }
                    .buttonStyle(.glassProminent)
                }
                .frame(maxWidth: .infinity, maxHeight: .infinity)
            } else if visibleEntries.isEmpty {
                ContentUnavailableView {
                    Label("没有匹配的记录", systemImage: "magnifyingglass")
                } description: {
                    Text("可以切换筛选条件，或为当前作品新建一条记录。")
                } actions: {
                    if selectedWorkID != nil || filter != .all || !searchText.isEmpty {
                        Button("重置筛选") {
                            filter = .all
                            selectedWorkID = nil
                            searchText = ""
                        }
                        .buttonStyle(.glass)
                    }
                    Button("新建记录", systemImage: "plus") {
                        openNewDraft(kind: filter == .note ? .note : .vocabulary)
                    }
                    .buttonStyle(.glassProminent)
                }
                .frame(maxWidth: .infinity, maxHeight: .infinity)
            } else {
                List {
                    ForEach(visibleEntries) { entry in
                        entryRow(entry)
                    }
                    Section {
                        Text("共 \(visibleEntries.count) 条显示（本机累计 \(store.book.vocabularyCount) 个生词、\(store.book.noteCount) 条笔记）。生词本仅保存在本机，不参与自动备份或 WebDAV 同步。")
                            .font(.caption)
                            .foregroundStyle(.secondary)
                    }
                }
                #if os(macOS)
                .listStyle(.inset)
                #else
                .listStyle(.insetGrouped)
                #endif
            }
        }
    }

    private var filterHeader: some View {
        VStack(spacing: 8) {
            HStack(spacing: 10) {
                Picker("类型筛选", selection: $filter) {
                    ForEach(CommunityVocabularyBook.Filter.allCases, id: \.self) { item in
                        Text(item.title).tag(item)
                    }
                }
                .pickerStyle(.segmented)
                .labelsHidden()
                .frame(maxWidth: 260)

                Spacer(minLength: 8)

                if !workOptions.isEmpty || scopedWorkID != nil {
                    Menu {
                        Button {
                            selectedWorkID = nil
                        } label: {
                            if selectedWorkID == nil {
                                Label("全部作品", systemImage: "checkmark")
                            } else {
                                Text("全部作品")
                            }
                        }
                        if let scopedWorkID, let title = scopedSource?.workTitle, !title.isEmpty,
                           !workOptions.contains(where: { $0.id == scopedWorkID }) {
                            Button {
                                selectedWorkID = scopedWorkID
                            } label: {
                                if selectedWorkID == scopedWorkID {
                                    Label("当前作品：\(title)", systemImage: "checkmark")
                                } else {
                                    Text("当前作品：\(title)")
                                }
                            }
                        }
                        if !workOptions.isEmpty {
                            Divider()
                            ForEach(workOptions) { option in
                                Button {
                                    selectedWorkID = option.id
                                } label: {
                                    let label = "\(option.title)（\(option.count)）"
                                    if selectedWorkID == option.id {
                                        Label(label, systemImage: "checkmark")
                                    } else {
                                        Text(label)
                                    }
                                }
                            }
                        }
                    } label: {
                        Label(selectedWorkTitle, systemImage: "books.vertical")
                            .font(.subheadline)
                            .lineLimit(1)
                    }
                    .menuStyle(.borderlessButton)
                    .fixedSize(horizontal: false, vertical: true)
                }
            }
            .padding(.horizontal, 16)
            .padding(.vertical, 10)
            Divider()
        }
    }

    private var selectedWorkTitle: String {
        guard let selectedWorkID else { return "全部作品" }
        if let option = workOptions.first(where: { $0.id == selectedWorkID }) {
            return option.title
        }
        if selectedWorkID == scopedWorkID, let title = scopedSource?.workTitle, !title.isEmpty {
            return title
        }
        return "已选作品"
    }

    private func noticeBanner(_ text: String, isError: Bool) -> some View {
        HStack(spacing: 8) {
            Image(systemName: isError ? "exclamationmark.triangle.fill" : "checkmark.circle.fill")
                .foregroundStyle(isError ? .red : .green)
            Text(text)
                .font(.caption)
                .foregroundStyle(isError ? .red : .secondary)
                .lineLimit(2)
            Spacer()
            if !isError {
                Button {
                    exportNotice = nil
                } label: {
                    Image(systemName: "xmark")
                        .font(.caption2.bold())
                        .foregroundStyle(.secondary)
                        .frame(minWidth: 28, minHeight: 28)
                        .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .accessibilityLabel("关闭提示")
            }
        }
        .padding(.horizontal, 16)
        .padding(.vertical, 8)
        #if os(macOS)
        .shioriMacGlassPanel(
            cornerRadius: 12,
            tint: isError ? .red.opacity(0.16) : nil,
            fallbackBorder: isError ? .red.opacity(0.45) : nil
        )
        #else
        .background(isError ? Color.red.opacity(0.08) : Color.secondary.opacity(0.08))
        #endif
    }

    private func entryRow(_ entry: CommunityVocabularyBook.Entry) -> some View {
        Button {
            editorDraft = EditorSession(
                draft: CommunityVocabularyBook.Draft(entry: entry),
                isPrivateOrigin: false
            )
        } label: {
            VStack(alignment: .leading, spacing: 6) {
                HStack(alignment: .firstTextBaseline, spacing: 8) {
                    Text(entry.term)
                        .font(.headline)
                        .foregroundStyle(.primary)
                        .lineLimit(2)
                    if !entry.reading.isEmpty {
                        Text(entry.reading)
                            .font(.subheadline)
                            .foregroundStyle(.secondary)
                            .lineLimit(1)
                    }
                    Spacer(minLength: 4)
                    HStack(spacing: 4) {
                        if !entry.language.isEmpty {
                            Text(entry.language)
                                .font(.caption2)
                                .foregroundStyle(.secondary)
                                .padding(.horizontal, 6)
                                .padding(.vertical, 2)
                                .background(Capsule().fill(Color.secondary.opacity(0.12)))
                        }
                        Text(entry.kind.title)
                            .font(.caption2.weight(.medium))
                            .foregroundStyle(entry.kind == .vocabulary ? Color.accentColor : Color.secondary)
                            .padding(.horizontal, 6)
                            .padding(.vertical, 2)
                            .background(
                                Capsule().fill(
                                    entry.kind == .vocabulary
                                        ? Color.accentColor.opacity(0.14)
                                        : Color.secondary.opacity(0.14)
                                )
                            )
                    }
                }

                if !entry.meaning.isEmpty {
                    Text(entry.meaning)
                        .font(.subheadline)
                        .foregroundStyle(.primary.opacity(0.88))
                        .lineLimit(3)
                }

                if !entry.context.isEmpty {
                    HStack(alignment: .top, spacing: 6) {
                        RoundedRectangle(cornerRadius: 1.5)
                            .fill(Color.accentColor.opacity(0.45))
                            .frame(width: 2.5)
                        Text(entry.context)
                            .font(.caption)
                            .foregroundStyle(.secondary)
                            .lineLimit(2)
                    }
                    .fixedSize(horizontal: false, vertical: true)
                }

                HStack(spacing: 6) {
                    if let citation = entry.source?.formattedCitation, !citation.isEmpty {
                        Label(citation, systemImage: "book.closed")
                            .font(.caption2)
                            .foregroundStyle(.secondary)
                            .lineLimit(1)
                    }
                    Spacer(minLength: 4)
                    Text(entry.updatedAt.formatted(date: .abbreviated, time: .shortened))
                        .font(.caption2)
                        .foregroundStyle(.tertiary)
                }
            }
            .padding(.vertical, 4)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .contextMenu {
            Button("编辑", systemImage: "pencil") {
                editorDraft = EditorSession(
                    draft: CommunityVocabularyBook.Draft(entry: entry),
                    isPrivateOrigin: false
                )
            }
            #if os(iOS)
            if entry.kind == .vocabulary {
                Button("系统查词", systemImage: "book.closed") {
                    lookupTerm = LookupSession(value: entry.term)
                }
            }
            #endif
            Button("复制词条", systemImage: "doc.on.doc") {
                copyText(entry.term, notice: "已复制词条")
            }
            Button("复制为 Markdown", systemImage: "doc.plaintext") {
                let md = CommunityVocabularyBook.export([entry], format: .markdown)
                copyText(md, notice: "已复制 Markdown")
            }
            Divider()
            Button("删除", systemImage: "trash", role: .destructive) {
                store.remove(id: entry.id)
            }
        }
        .swipeActions(edge: .trailing, allowsFullSwipe: true) {
            Button("删除", systemImage: "trash", role: .destructive) {
                store.remove(id: entry.id)
            }
        }
    }

    @ToolbarContentBuilder
    private var toolbarContent: some ToolbarContent {
        ToolbarItemGroup(placement: .primaryAction) {
            Button("离线查词", systemImage: "books.vertical") { showingDictionary = true }
                .help("离线查词与词典管理")
            Button("新建", systemImage: "plus") {
                openNewDraft(kind: filter == .note ? .note : .vocabulary)
            }

            Menu {
                let targetEntries = visibleEntries.isEmpty ? store.book.entries : visibleEntries
                let scopeLabel = visibleEntries.count == store.book.entries.count
                    ? "全部 \(targetEntries.count) 条"
                    : "当前筛选 \(targetEntries.count) 条"

                Section("导出文件（\(scopeLabel)）") {
                    ForEach(CommunityVocabularyBook.ExportFormat.allCases) { format in
                        Button(format.title, systemImage: "square.and.arrow.up") {
                            prepareExport(entries: targetEntries, format: format)
                        }
                    }
                }
                Section("复制到剪贴板") {
                    Button("复制为 TSV（Anki）", systemImage: "doc.on.doc") {
                        copyText(
                            CommunityVocabularyBook.export(targetEntries, format: .tsv),
                            notice: "已复制 \(targetEntries.count) 条 TSV 到剪贴板"
                        )
                    }
                    Button("复制为 Markdown", systemImage: "doc.plaintext") {
                        copyText(
                            CommunityVocabularyBook.export(targetEntries, format: .markdown),
                            notice: "已复制 \(targetEntries.count) 条 Markdown 到剪贴板"
                        )
                    }
                }
                if !store.book.entries.isEmpty {
                    Divider()
                    Button("清空全部记录…", systemImage: "trash", role: .destructive) {
                        confirmingClearAll = true
                    }
                }
            } label: {
                Label("导出与更多", systemImage: "square.and.arrow.up")
            }
            .disabled(store.book.entries.isEmpty)
        }

        if presentedAsSheet {
            ToolbarItem(placement: .cancellationAction) {
                Button("完成") { dismiss() }
                    .keyboardShortcut(.cancelAction)
            }
        }
    }

    private func openNewDraft(kind: CommunityVocabularyBook.Kind) {
        let draft = CommunityVocabularyBook.Draft(
            kind: kind,
            source: scopedSource,
            includeSource: scopedSource != nil && !isPrivateOrigin
        )
        editorDraft = EditorSession(draft: draft, isPrivateOrigin: isPrivateOrigin)
    }

    private func prepareExport(
        entries: [CommunityVocabularyBook.Entry],
        format: CommunityVocabularyBook.ExportFormat
    ) {
        guard !entries.isEmpty else { return }
        let content = CommunityVocabularyBook.export(entries, format: format)
        exportRequest = ExportRequest(
            format: format,
            document: CommunityVocabularyExportDocument(text: content),
            filename: CommunityVocabularyBook.suggestedFilename(format: format)
        )
    }

    private func copyText(_ value: String, notice: String) {
        #if os(macOS)
        NSPasteboard.general.clearContents()
        let ok = NSPasteboard.general.setString(value, forType: .string)
        exportFailed = !ok
        exportNotice = ok ? notice : "复制失败"
        #else
        UIPasteboard.general.string = value
        exportFailed = false
        exportNotice = notice
        #endif
    }
}

struct CommunityVocabularyEditorSheet: View {
    let isPrivateOrigin: Bool
    var onSaved: ((CommunityVocabularyBook.Entry) -> Void)? = nil

    @Environment(\.dismiss) private var dismiss
    @Environment(\.colorScheme) private var colorScheme
    @ObservedObject private var store = CommunityVocabularyStore.shared

    @State private var draft: CommunityVocabularyBook.Draft
    @State private var saveError: String?
    @State private var showingDictionary = false
    #if os(iOS)
    @State private var lookupTerm: LookupSession?
    private struct LookupSession: Identifiable {
        let id = UUID()
        let value: String
    }
    #endif

    private static let languageChoices = ["", "日文", "简体中文", "繁體中文", "英文"]

    init(
        initialDraft: CommunityVocabularyBook.Draft,
        isPrivateOrigin: Bool = false,
        onSaved: ((CommunityVocabularyBook.Entry) -> Void)? = nil
    ) {
        self.isPrivateOrigin = isPrivateOrigin
        self.onSaved = onSaved
        _draft = State(initialValue: initialDraft)
    }

    private var duplicateEntry: CommunityVocabularyBook.Entry? {
        guard draft.kind == .vocabulary else { return nil }
        return store.book.existingDuplicate(
            for: draft.term,
            kind: .vocabulary,
            excluding: draft.existingID
        )
    }

    var body: some View {
        NavigationStack {
            Form {
                if let saveError {
                    Section {
                        Text(saveError).foregroundStyle(.red)
                    }
                }

                Section {
                    Picker("类型", selection: $draft.kind) {
                        ForEach(CommunityVocabularyBook.Kind.allCases, id: \.self) { kind in
                            Text(kind.title).tag(kind)
                        }
                    }
                    .pickerStyle(.segmented)

                    TextField(draft.kind == .vocabulary ? "生词或短语" : "笔记标题或摘录", text: $draft.term)

                    if let duplicate = duplicateEntry {
                        HStack {
                            Label("生词本中已有「\(duplicate.term)」", systemImage: "info.circle")
                                .font(.caption)
                                .foregroundStyle(.secondary)
                            Spacer()
                            Button("合并更新原词条") {
                                mergeIntoExisting(duplicate)
                            }
                            .font(.caption)
                        }
                    }

                    if draft.kind == .vocabulary {
                        TextField("读音 / 假名 / 音标（可选）", text: $draft.reading)
                    }

                    Picker("语言", selection: $draft.language) {
                        ForEach(Self.languageChoices, id: \.self) { lang in
                            Text(lang.isEmpty ? "未指定" : lang).tag(lang)
                        }
                    }
                }

                Section(draft.kind == .vocabulary ? "释义与笔记" : "笔记内容") {
                    TextField(
                        draft.kind == .vocabulary ? "记录释义、用法或记忆提示" : "写下阅读想法或批注",
                        text: $draft.meaning,
                        axis: .vertical
                    )
                    .lineLimit(3...8)
                }

                Section("原文上下文（可选）") {
                    TextField("例句或识别上下文", text: $draft.context, axis: .vertical)
                        .lineLimit(2...5)
                }

                if let source = draft.source, !source.isEmpty {
                    Section {
                        Toggle("记录作品出处", isOn: $draft.includeSource)
                        if draft.includeSource {
                            Label(source.formattedCitation, systemImage: "book.closed")
                                .font(.callout)
                                .foregroundStyle(.secondary)
                        }
                    } header: {
                        Text("出处")
                    } footer: {
                        if isPrivateOrigin {
                            Text("当前处于无痕阅读，默认不记录作品出处；如需保存可手动开启。")
                        } else {
                            Text("仅记录作品名、章节和页码，不会写入本机文件路径。")
                        }
                    }
                }

                if draft.kind == .vocabulary && !draft.normalizedTerm.isEmpty {
                    Section {
                        Button("离线查词与填入释义", systemImage: "books.vertical") { showingDictionary = true }
                        #if os(macOS)
                        VocabularyLookupButton(term: draft.normalizedTerm)
                        #else
                        Button("系统词典查词", systemImage: "book.closed") {
                            lookupTerm = LookupSession(value: draft.normalizedTerm)
                        }
                        #endif
                    }
                }
            }
            #if os(macOS)
            .formStyle(.grouped)
            #endif
            .sheet(isPresented: $showingDictionary) {
                CommunityOfflineDictionaryView(term: draft.normalizedTerm) { match in
                    match.fill(&draft)
                }
            }
            .navigationTitle(draft.existingID == nil ? (draft.kind == .vocabulary ? "加入生词本" : "新建笔记") : "编辑记录")
            #if os(iOS)
            .navigationBarTitleDisplayMode(.inline)
            .sheet(item: $lookupTerm) { item in
                VocabularyDictionaryController(term: item.value)
            }
            #endif
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("取消") { dismiss() }
                        .keyboardShortcut(.cancelAction)
                }
                ToolbarItem(placement: .confirmationAction) {
                    Button("保存") { commitSave() }
                        .disabled(!draft.isValid)
                        .keyboardShortcut(.defaultAction)
                }
            }
        }
        #if os(macOS)
        .frame(minWidth: 440, idealWidth: 500, minHeight: 420, idealHeight: 540)
        #else
        .presentationDetents([.medium, .large])
        .presentationDragIndicator(.visible)
        #endif
    }

    private func mergeIntoExisting(_ existing: CommunityVocabularyBook.Entry) {
        draft.existingID = existing.id
        if draft.reading.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
            draft.reading = existing.reading
        }
        if draft.meaning.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
            draft.meaning = existing.meaning
        }
        if draft.context.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
            draft.context = existing.context
        }
        if draft.language.isEmpty {
            draft.language = existing.language
        }
        if draft.source == nil, let existingSource = existing.source {
            draft.source = existingSource
            draft.includeSource = true
        }
    }

    private func commitSave() {
        saveError = nil
        if let saved = store.save(draft) {
            onSaved?(saved)
            dismiss()
        } else {
            saveError = store.error ?? "请输入有效的词条或内容。"
        }
    }
}

#if os(macOS)
private struct VocabularyLookupButton: NSViewRepresentable {
    let term: String

    final class LookupButton: NSButton {
        var term = ""
        @objc func lookup() {
            guard !term.isEmpty else { return }
            showDefinition(for: NSAttributedString(string: term), at: NSPoint(x: bounds.midX, y: bounds.midY))
        }
    }

    func makeNSView(context: Context) -> LookupButton {
        let button = LookupButton(title: "系统词典查词", target: nil, action: #selector(LookupButton.lookup))
        button.target = button
        return button
    }

    func updateNSView(_ button: LookupButton, context: Context) {
        button.term = term
        button.isEnabled = !term.isEmpty
    }
}
#else
private struct VocabularyDictionaryController: UIViewControllerRepresentable {
    let term: String

    func makeUIViewController(context: Context) -> UIReferenceLibraryViewController {
        UIReferenceLibraryViewController(term: term)
    }

    func updateUIViewController(_ controller: UIReferenceLibraryViewController, context: Context) {}
}
#endif
