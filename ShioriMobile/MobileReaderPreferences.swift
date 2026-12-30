import SwiftUI
import UIKit
import UniformTypeIdentifiers

enum MobileReaderCacheLimit: Int, CaseIterable, Identifiable {
    case mib64 = 64
    case mib128 = 128
    case mib256 = 256
    case mib512 = 512

    var id: Int { rawValue }
    var bytes: Int { rawValue * 1024 * 1024 }
    var title: String { "\(rawValue) MiB" }
}

struct MobileNovelPreferences: DynamicProperty {
    enum Layout: String, CaseIterable {
        case scroll
        case paged

        var title: String { self == .scroll ? "滚动" : "分页" }
    }

    enum Direction: String, CaseIterable {
        case leftToRight
        case rightToLeft

        var title: String { self == .leftToRight ? "从左到右" : "从右到左" }
    }

    enum Theme: String, CaseIterable {
        case system, paper, sepia, dark

        var title: String {
            switch self {
            case .system: "跟随系统"
            case .paper: "白纸"
            case .sepia: "暖纸"
            case .dark: "深色"
            }
        }

        var paperColor: UIColor {
            switch self {
            case .system: .systemBackground
            case .paper: UIColor(red: 0.965, green: 0.955, blue: 0.95, alpha: 1)
            case .sepia: UIColor(red: 0.96, green: 0.915, blue: 0.835, alpha: 1)
            case .dark: UIColor(red: 0.11, green: 0.113, blue: 0.126, alpha: 1)
            }
        }

        var inkColor: UIColor {
            switch self {
            case .system: .label
            case .paper: UIColor(white: 0.16, alpha: 1)
            case .sepia: UIColor(red: 0.246, green: 0.184, blue: 0.132, alpha: 1)
            case .dark: UIColor(white: 0.88, alpha: 1)
            }
        }

        var preferredColorScheme: ColorScheme? {
            switch self {
            case .system: nil
            case .paper, .sepia: .light
            case .dark: .dark
            }
        }
    }

    struct Typography: Equatable {
        let customFontID: String
        let fontName: String
        let fontSize: CGFloat
        let lineHeight: CGFloat
        let paragraphSpacing: Int
        let horizontalPadding: CGFloat
        let firstLineIndent: Bool

        var font: UIFont {
            CommunityNovelFontStore.shared.resolveFont(
                customFontID: customFontID,
                fontName: fontName,
                size: fontSize
            )
        }
    }

    // Use the exact same UserDefaults keys as ShioriMac for consistent preferences.
    @AppStorage("reader.community.novelLayout") var layout = Layout.scroll
    @AppStorage("reader.community.novelColumns") var columns = CommunityNovelBookLayout.Columns.automatic
    @AppStorage("reader.community.novelTheme") var theme = Theme.system
    @AppStorage("reader.mobile.novelTurnEnabled") var turnAnimationEnabled = false
    @AppStorage("reader.mobile.novelTurnStyle") var turnAnimationStyle = CommunityMangaTurn.Style.slide
    @AppStorage("reader.community.novelDirection") var direction = Direction.leftToRight
    @AppStorage("reader.mobile.novelCustomFontID") var customFontID = ""
    @AppStorage("reader.community.novelFontName") var fontName = ""
    @AppStorage("reader.community.novelFontSize") var fontSize = 18
    @AppStorage("reader.community.novelLineHeight") var lineHeight = 1.5
    @AppStorage("reader.community.novelParagraphSpacing") var paragraphSpacing = 6
    @AppStorage("reader.community.novelHorizontalPadding") var horizontalPadding = 26
    @AppStorage("reader.community.novelFirstLineIndent") var firstLineIndent = true

    var typography: Typography {
        Typography(
            customFontID: customFontID,
            fontName: fontName,
            fontSize: CGFloat(min(max(fontSize, 12), 40)),
            lineHeight: CGFloat(min(max(lineHeight, 1), 2.5)),
            paragraphSpacing: min(max(paragraphSpacing, 0), 24),
            horizontalPadding: CGFloat(min(max(horizontalPadding, 8), 64)),
            firstLineIndent: firstLineIndent
        )
    }
}

private struct MobileTurnSettings: View {
    @Binding var enabled: Bool
    @Binding var style: CommunityMangaTurn.Style
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    var body: some View {
        Toggle("翻页过渡动画", isOn: $enabled)
        if enabled {
            Picker("动画样式", selection: $style) {
                ForEach(CommunityMangaTurn.Style.allCases, id: \.self) { style in
                    Text(style.title).tag(style)
                }
            }
            Text(reduceMotion ? "系统已开启「减少动态效果」，翻页动画已暂停。" : "仅在分页模式下点击或滑动翻页时播放。")
                .font(.footnote)
                .foregroundStyle(.secondary)
        }
    }
}

struct MobileReaderSettingsView: View {
    enum Scope {
        case global
        case manga(sourceID: String, mangaKey: String, isNovel: Bool)
    }

    let scope: Scope
    @Environment(\.dismiss) private var dismiss
    @AppStorage("reader.mobile.imageCacheLimitMiB") private var mobileCacheLimit = MobileReaderCacheLimit.mib128
    @AppStorage("reader.mobile.keepScreenAwake") private var keepScreenAwake = true
    @AppStorage(MobileEdgeDrag.preferenceKey) private var edgeCurl = true
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @ObservedObject private var fontStore = CommunityNovelFontStore.shared
    @State private var showsFontImporter = false
    @State private var isImportingFont = false
    @State private var fontErrorMessage: String?
    @State private var fontNoticeMessage: String?

    private var manga = CommunityMangaPreferences()
    private var webtoon = CommunityWebtoonPreferences()
    private var novel = MobileNovelPreferences()

    var body: some View {
        Group {
            if case .manga = scope {
                NavigationStack {
                    settingsForm
                        .toolbar {
                            ToolbarItem(placement: .confirmationAction) {
                                Button("完成") { dismiss() }
                            }
                        }
                }
            } else {
                settingsForm
            }
        }
    }

    private var settingsForm: some View {
        Form {
                if case .manga(let sourceID, let mangaKey, let isNovel) = scope {
                    if !isNovel {
                        MobileMangaOverrideSection(sourceID: sourceID, mangaKey: mangaKey)
                    }
                }

                Section("通用") {
                    Toggle("阅读时保持屏幕常亮", isOn: $keepScreenAwake)
                    if ShioriTheme.isPad {
                        Toggle("边缘拖动翻页", isOn: $edgeCurl)
                        Text(reduceMotion ? "系统已开启「减少动态效果」，边缘卷页动画已暂停。" : "从屏幕左、右边缘向内拖动，让书页跟随手指卷起。拉回可取消。仅用于分页小说和漫画，独立于普通翻页动画。")
                            .font(.footnote)
                            .foregroundStyle(.secondary)
                    }
                }

                if showsMangaSettings {
                    if case .global = scope { CommunityImageDefaultsSection() }
                    Section("漫画阅读") {
                        Picker("默认阅读方式", selection: manga.$mode) {
                            ForEach(CommunityMangaPreferences.ReadingMode.allCases, id: \.self) { mode in
                                Text(mode.title).tag(mode)
                            }
                        }
                        Picker("分页布局", selection: manga.$layout) {
                            ForEach(CommunityMangaPreferences.PagedLayout.allCases, id: \.self) { layout in
                                Text(layout.title).tag(layout)
                            }
                        }
                        Picker("阅读背景", selection: manga.$background) {
                            ForEach(CommunityMangaPreferences.ReadingBackground.allCases, id: \.self) { bg in
                                Text(bg.title).tag(bg)
                            }
                        }
                        Toggle("双页模式首页单独展示", isOn: manga.$firstPageAlone)
                        Stepper(
                            "左右间距：\(CommunityMangaPreferences.horizontalSpacingLabel(manga.horizontalSpacing))",
                            value: manga.$horizontalSpacing,
                            in: CommunityMangaPreferences.horizontalSpacingRange,
                            step: CommunityMangaPreferences.horizontalSpacingStep
                        )
                        MobileTurnSettings(enabled: manga.$turnAnimationEnabled, style: manga.$turnAnimationStyle)
                        Stepper("预加载页数：\(manga.pagesToPreload) 页", value: manga.$pagesToPreload, in: 1...8)
                        Picker("移动端图片缓存上限", selection: $mobileCacheLimit) {
                            ForEach(MobileReaderCacheLimit.allCases) { limit in
                                Text(limit.title).tag(limit)
                            }
                        }
                    }

                    Section("条漫（Webtoon）") {
                        Toggle("两侧留白（Pillarbox）", isOn: webtoon.$pillarbox)
                        if webtoon.pillarbox {
                            Stepper("留白比例：\(webtoon.pillarboxAmount)%", value: webtoon.$pillarboxAmount, in: 5...60, step: 5)
                            Picker("生效方向", selection: webtoon.$pillarboxOrientation) {
                                ForEach(CommunityWebtoonLayout.Orientation.allCases, id: \.self) { orientation in
                                    Text(orientation.title).tag(orientation)
                                }
                            }
                        }
                        Toggle("自动滚动浮钮", isOn: webtoon.$autoScroll)
                        if webtoon.autoScroll {
                            Stepper("滚动速度：\(webtoon.autoScrollSpeed)", value: webtoon.$autoScrollSpeed, in: CommunityWebtoonAutoScroll.speedRange)
                            Picker("按钮位置", selection: webtoon.$autoScrollButtonSide) {
                                ForEach(CommunityWebtoonAutoScroll.ButtonSide.allCases, id: \.self) { side in
                                    Text(side.title).tag(side)
                                }
                            }
                        }
                    }
                }

                if showsNovelSettings {
                    Section("小说阅读") {
                        Picker("阅读模式", selection: novel.$layout) {
                            ForEach(MobileNovelPreferences.Layout.allCases, id: \.self) { layout in
                                Text(layout.title).tag(layout)
                            }
                        }
                        if novel.layout == .paged {
                            Picker("分页栏数", selection: novel.$columns) {
                                Text(CommunityNovelBookLayout.Columns.automatic.title)
                                    .tag(CommunityNovelBookLayout.Columns.automatic)
                                Text(CommunityNovelBookLayout.Columns.single.title)
                                    .tag(CommunityNovelBookLayout.Columns.single)
                                Text(CommunityNovelBookLayout.Columns.double.title)
                                    .tag(CommunityNovelBookLayout.Columns.double)
                            }
                            Text("自动模式在 iPad 宽屏横屏下使用双栏，竖屏与窄窗口使用单栏；空间不足时自动回退单栏。")
                                .font(.footnote)
                                .foregroundStyle(.secondary)
                            Picker("翻页方向", selection: novel.$direction) {
                                ForEach(MobileNovelPreferences.Direction.allCases, id: \.self) { direction in
                                    Text(direction.title).tag(direction)
                                }
                            }
                            MobileTurnSettings(enabled: novel.$turnAnimationEnabled, style: novel.$turnAnimationStyle)
                        }
                        Picker("主题配色", selection: novel.$theme) {
                            ForEach(MobileNovelPreferences.Theme.allCases, id: \.self) { theme in
                                Text(theme.title).tag(theme)
                            }
                        }
                        Stepper("字号：\(novel.fontSize) pt", value: novel.$fontSize, in: 12...36)
                        Stepper(
                            String(format: "行高：%.1f 倍", novel.lineHeight),
                            value: novel.$lineHeight,
                            in: 1...2.4,
                            step: 0.1
                        )
                        Stepper("段距：\(novel.paragraphSpacing) pt", value: novel.$paragraphSpacing, in: 0...24, step: 1)
                        if ShioriTheme.isPad {
                            let delta = novel.horizontalPadding - 26
                            Stepper(delta == 0 ? "左右边距：图书默认" : String(format: "左右边距：默认 %+d pt", delta),
                                    value: novel.$horizontalPadding, in: 8...48, step: 2)
                        } else {
                            Stepper("左右边距：\(novel.horizontalPadding) pt", value: novel.$horizontalPadding, in: 8...48, step: 2)
                        }
                        Toggle("首行缩进（两字）", isOn: novel.$firstLineIndent)
                    }

                    Section {
                        LabeledContent("当前字体") {
                            VStack(alignment: .trailing, spacing: 2) {
                                Text(fontStore.displayName(customFontID: novel.customFontID, fontName: novel.fontName))
                                    .foregroundStyle(.primary)
                                if let activeRecord = activeCustomFont {
                                    Text(activeRecord.originalFileName)
                                        .font(.caption2)
                                        .foregroundStyle(.secondary)
                                }
                            }
                        }

                        Button {
                            showsFontImporter = true
                        } label: {
                            HStack {
                                Label(isImportingFont ? "正在载入字体…" : "载入字体（.otf / .ttf）", systemImage: "doc.badge.plus")
                                if isImportingFont {
                                    Spacer()
                                    ProgressView()
                                        .controlSize(.small)
                                }
                            }
                        }
                        .disabled(isImportingFont)

                        Button {
                            Task { await importFontsFromDropInFolder() }
                        } label: {
                            Label("从 Shiori/Fonts 文件夹导入", systemImage: "folder.badge.plus")
                        }
                        .disabled(isImportingFont)

                        if let fontNoticeMessage {
                            Text(fontNoticeMessage)
                                .font(.footnote)
                                .foregroundStyle(.secondary)
                        }

                        if !novel.customFontID.isEmpty || !novel.fontName.isEmpty {
                            Button("恢复系统默认字体", role: .destructive) {
                                novel.customFontID = ""
                                novel.fontName = ""
                            }
                        }

                        ForEach(fontStore.fonts) { record in
                            let selected = isActiveFont(record)
                            Button {
                                novel.customFontID = record.id
                                novel.fontName = record.postScriptName
                            } label: {
                                HStack {
                                    VStack(alignment: .leading, spacing: 2) {
                                        Text(record.displayName)
                                            .font(Font(fontStore.resolveFont(
                                                customFontID: record.id,
                                                fontName: record.postScriptName,
                                                size: 16
                                            )))
                                            .foregroundStyle(.primary)
                                        Text(record.originalFileName)
                                            .font(.caption2)
                                            .foregroundStyle(.secondary)
                                    }
                                    Spacer()
                                    if selected {
                                        Image(systemName: "checkmark")
                                            .foregroundStyle(.tint)
                                    }
                                }
                            }
                            .swipeActions(edge: .trailing, allowsFullSwipe: true) {
                                Button("删除", role: .destructive) {
                                    deleteCustomFont(record)
                                }
                            }
                        }
                    } header: {
                        Text("小说字体")
                    } footer: {
                        Text("支持 .otf、.ttf 字体及 .ttc、.otc 字体集。也可将字体放入「文件 → 我的 iPhone → Shiori → Fonts」后点击文件夹导入，或在「文件」中共享到 Shiori。")
                    }
                }
            }
            .navigationTitle("阅读设置")
            .navigationBarTitleDisplayMode(.inline)
            .onAppear {
                if showsNovelSettings {
                    CommunityNovelFontStore.ensureDropInFontsDirectory()
                }
            }
            .mobileDocumentCopyImporter(
                isPresented: $showsFontImporter,
                allowedContentTypes: UTType.communityNovelFontTypes,
                allowsMultipleSelection: false
            ) { urls in
                guard let url = urls.first else { return }
                Task { await importCustomFont(from: url) }
            }
            .alert("字体载入失败", isPresented: Binding(
                get: { fontErrorMessage != nil },
                set: { if !$0 { fontErrorMessage = nil } }
            )) {
                Button("好", role: .cancel) { fontErrorMessage = nil }
            } message: {
                Text(fontErrorMessage ?? "")
            }
    }

    private var activeCustomFont: CommunityNovelFontRecord? {
        fontStore.record(customFontID: novel.customFontID, fontName: novel.fontName)
    }

    private func isActiveFont(_ record: CommunityNovelFontRecord) -> Bool {
        if !novel.customFontID.isEmpty {
            return novel.customFontID == record.id
        }
        return !novel.fontName.isEmpty && novel.fontName == record.postScriptName
    }

    private func importCustomFont(from url: URL) async {
        isImportingFont = true
        fontNoticeMessage = nil
        defer { isImportingFont = false }
        do {
            let record = try await fontStore.importFont(from: url)
            novel.customFontID = record.id
            novel.fontName = record.postScriptName
            fontNoticeMessage = "已载入并启用：\(record.displayName)（\(record.originalFileName)）"
        } catch {
            fontErrorMessage = error.localizedDescription
        }
    }

    private func importFontsFromDropInFolder() async {
        isImportingFont = true
        fontNoticeMessage = nil
        defer { isImportingFont = false }
        let directories = CommunityNovelFontStore.dropInSearchDirectories
        let files = CommunityNovelFontStore.discoverFontFiles(in: directories)
        guard !files.isEmpty else {
            fontNoticeMessage = "在「文件 → 我的 iPhone → Shiori → Fonts」中未发现 .otf / .ttf / .ttc / .otc 字体文件。"
            return
        }
        var importedRecords: [CommunityNovelFontRecord] = []
        var firstError: String?
        for url in files {
            do {
                let record = try await fontStore.importFont(from: url)
                importedRecords.append(record)
            } catch {
                if firstError == nil {
                    firstError = "\(url.lastPathComponent)：\(error.localizedDescription)"
                }
            }
        }
        if let active = importedRecords.first {
            novel.customFontID = active.id
            novel.fontName = active.postScriptName
            if importedRecords.count == 1 {
                fontNoticeMessage = "已从文件夹导入并启用：\(active.displayName)（\(active.originalFileName)）"
            } else {
                fontNoticeMessage = "已从文件夹导入 \(importedRecords.count) 个字体，当前启用：\(active.displayName)"
            }
            if let firstError {
                fontErrorMessage = "部分字体未能载入：\(firstError)"
            }
        } else if let firstError {
            fontErrorMessage = firstError
        }
    }

    private func deleteCustomFont(_ record: CommunityNovelFontRecord) {
        let wasActive = isActiveFont(record)
        do {
            try fontStore.removeFont(id: record.id)
            if wasActive {
                novel.customFontID = ""
                novel.fontName = ""
            }
        } catch {
            fontErrorMessage = "删除字体失败：\(error.localizedDescription)"
        }
    }

    private var showsMangaSettings: Bool {
        switch scope {
        case .global: true
        case .manga(_, _, let isNovel): !isNovel
        }
    }

    private var showsNovelSettings: Bool {
        switch scope {
        case .global: true
        case .manga(_, _, let isNovel): isNovel
        }
    }
}

private struct MobileMangaOverrideSection: View {
    private var defaults = CommunityMangaPreferences()
    private var overrides: CommunityMangaOverrides

    init(sourceID: String, mangaKey: String) {
        overrides = CommunityMangaOverrides(sourceID: sourceID, mangaKey: mangaKey)
    }

    var body: some View {
        Section {
            Picker("本作品阅读方式", selection: overrides.$mode) {
                Text("跟随全局").tag(Optional<CommunityMangaPreferences.ReadingMode>.none)
                ForEach(CommunityMangaPreferences.ReadingMode.allCases, id: \.self) { mode in
                    Text(mode.title).tag(Optional(mode))
                }
            }
            Picker("本作品分页布局", selection: overrides.$layout) {
                Text("跟随全局").tag(Optional<CommunityMangaPreferences.PagedLayout>.none)
                ForEach(CommunityMangaPreferences.PagedLayout.allCases, id: \.self) { layout in
                    Text(layout.title).tag(Optional(layout))
                }
            }
            Picker("本作品左右间距", selection: overrides.$horizontalSpacing) {
                Text("跟随全局（\(CommunityMangaPreferences.horizontalSpacingLabel(defaults.horizontalSpacing))）")
                    .tag(Optional<Int>.none)
                ForEach(CommunityMangaPreferences.horizontalSpacingOptions(including: overrides.horizontalSpacing), id: \.self) { value in
                    Text(CommunityMangaPreferences.horizontalSpacingLabel(value)).tag(Optional(value))
                }
            }
            if !overrides.isEmpty {
                Button("恢复跟随全局设置", role: .destructive) {
                    overrides.reset()
                }
            }
        } header: {
            Text("当前作品独立设置")
        }
        Section {
            overrides.imageSettings(defaults: defaults)
        } header: {
            Text("本作品图像增强")
        } footer: {
            Text("只改变阅读画面。条漫保留原始边距，保存与分享不应用增强。")
        }
    }
}
