import SwiftUI
import UIKit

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
        let fontName: String
        let fontSize: CGFloat
        let lineHeight: CGFloat
        let paragraphSpacing: Int
        let horizontalPadding: CGFloat

        var font: UIFont {
            if !fontName.isEmpty, let custom = UIFont(name: fontName, size: fontSize) {
                return custom
            }
            return .systemFont(ofSize: fontSize)
        }
    }

    // Use the exact same UserDefaults keys as AidokuMac for consistent preferences.
    @AppStorage("reader.community.novelLayout") var layout = Layout.scroll
    @AppStorage("reader.community.novelTheme") var theme = Theme.system
    @AppStorage("reader.community.novelDirection") var direction = Direction.leftToRight
    @AppStorage("reader.community.novelFontName") var fontName = ""
    @AppStorage("reader.community.novelFontSize") var fontSize = 18
    @AppStorage("reader.community.novelLineHeight") var lineHeight = 1.4
    @AppStorage("reader.community.novelParagraphSpacing") var paragraphSpacing = 8
    @AppStorage("reader.community.novelHorizontalPadding") var horizontalPadding = 20

    var typography: Typography {
        Typography(
            fontName: fontName,
            fontSize: CGFloat(min(max(fontSize, 12), 40)),
            lineHeight: CGFloat(min(max(lineHeight, 1), 2.5)),
            paragraphSpacing: min(max(paragraphSpacing, 0), 24),
            horizontalPadding: CGFloat(min(max(horizontalPadding, 8), 64))
        )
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
    @State private var showsFontPicker = false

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
                }

                if showsMangaSettings {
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
                        Toggle("翻页过渡动画", isOn: manga.$turnAnimationEnabled)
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
                            Picker("翻页方向", selection: novel.$direction) {
                                ForEach(MobileNovelPreferences.Direction.allCases, id: \.self) { direction in
                                    Text(direction.title).tag(direction)
                                }
                            }
                        }
                        Picker("主题配色", selection: novel.$theme) {
                            ForEach(MobileNovelPreferences.Theme.allCases, id: \.self) { theme in
                                Text(theme.title).tag(theme)
                            }
                        }
                        Button {
                            showsFontPicker = true
                        } label: {
                            LabeledContent("字体", value: novel.fontName.isEmpty ? "系统字体" : novel.fontName)
                        }
                        .foregroundStyle(.primary)

                        Stepper("字号：\(novel.fontSize) pt", value: novel.$fontSize, in: 12...36)
                        Stepper(
                            String(format: "行高：%.1f 倍", novel.lineHeight),
                            value: novel.$lineHeight,
                            in: 1...2.4,
                            step: 0.1
                        )
                        Stepper("段距：\(novel.paragraphSpacing) pt", value: novel.$paragraphSpacing, in: 0...24, step: 2)
                        Stepper("左右边距：\(novel.horizontalPadding) pt", value: novel.$horizontalPadding, in: 8...48, step: 4)
                    }
                }
            }
            .navigationTitle("阅读设置")
            .navigationBarTitleDisplayMode(.inline)
            .sheet(isPresented: $showsFontPicker) {
                MobileNovelFontPicker(selection: novel.$fontName)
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
            if !overrides.isEmpty {
                Button("恢复跟随全局设置", role: .destructive) {
                    overrides.reset()
                }
            }
        } header: {
            Text("当前作品独立设置")
        }
    }
}

private struct MobileNovelFontPicker: View {
    @Binding var selection: String
    @Environment(\.dismiss) private var dismiss
    @State private var query = ""

    private var allFamilies: [String] {
        UIFont.familyNames.sorted { $0.localizedStandardCompare($1) == .orderedAscending }
    }

    var body: some View {
        let keyword = query.trimmingCharacters(in: .whitespacesAndNewlines)
        let filtered = keyword.isEmpty ? allFamilies : allFamilies.filter { $0.localizedCaseInsensitiveContains(keyword) }

        NavigationStack {
            List {
                if keyword.isEmpty {
                    fontRow(title: "系统字体", id: "")
                }
                ForEach(filtered, id: \.self) { family in
                    fontRow(title: family, id: family)
                }
            }
            .navigationTitle("选择小说字体")
            .navigationBarTitleDisplayMode(.inline)
            .searchable(text: $query, prompt: "搜索字体")
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("关闭") { dismiss() }
                }
            }
        }
    }

    private func fontRow(title: String, id: String) -> some View {
        Button {
            selection = id
            dismiss()
        } label: {
            HStack {
                Text(title)
                    .font(id.isEmpty ? .body : .custom(id, size: 16))
                    .foregroundStyle(.primary)
                Spacer()
                if selection == id {
                    Image(systemName: "checkmark")
                        .foregroundStyle(.tint)
                }
            }
        }
    }
}
