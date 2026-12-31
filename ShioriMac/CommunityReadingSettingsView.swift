import AppKit
import CoreText
import SwiftUI

struct CommunityNovelPreferences: DynamicProperty {
    enum Layout: String, CaseIterable {
        case scroll
        case paged

        var title: String { self == .scroll ? "滚动" : "分页" }
    }

    enum Direction: String, CaseIterable {
        case leftToRight
        case rightToLeft

        var title: String { self == .leftToRight ? "从左到右" : "从右到左" }
        var leftOffset: Int { self == .leftToRight ? -1 : 1 }
    }

    enum Animation: String, CaseIterable {
        case pageCurl
        case none

        var title: String { self == .pageCurl ? "仿真翻页" : "无动画" }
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

        var paperColor: NSColor {
            switch self {
            case .system: .textBackgroundColor
            case .paper: NSColor(srgbRed: 0.965, green: 0.955, blue: 0.95, alpha: 1)
            case .sepia: NSColor(srgbRed: 0.96, green: 0.915, blue: 0.835, alpha: 1)
            case .dark: NSColor(srgbRed: 0.11, green: 0.113, blue: 0.126, alpha: 1)
            }
        }

        var inkColor: NSColor {
            switch self {
            case .system: .labelColor
            case .paper: NSColor(white: 0.16, alpha: 1)
            case .sepia: NSColor(srgbRed: 0.246, green: 0.184, blue: 0.132, alpha: 1)
            case .dark: NSColor(white: 0.88, alpha: 1)
            }
        }

        func curlPalette(systemScheme: ColorScheme) -> CommunityPageCurlSurface.Palette {
            switch self {
            case .system: systemScheme == .dark ? .darkPaper : .paper
            case .paper: .paper
            case .sepia: .init(back: Color(red: 0.91, green: 0.84, blue: 0.70), highlightOpacity: 0.27)
            case .dark: .darkPaper
            }
        }
    }

    struct Typography: Hashable {
        let fontName: String
        let fontSize: CGFloat
        let lineHeight: CGFloat
        let paragraphSpacing: Int
        let horizontalPadding: CGFloat
        let firstLineIndent: Bool

        var font: NSFont {
            NSFont(name: fontName, size: fontSize) ?? .systemFont(ofSize: fontSize)
        }
    }

    @AppStorage("reader.community.novelLayout") var layout = Layout.scroll
    @AppStorage("reader.community.novelColumns") var columns = CommunityNovelBookLayout.Columns.automatic
    @AppStorage("reader.community.novelTheme") var theme = Theme.system
    @AppStorage("reader.community.novelDirection") var direction = Direction.leftToRight
    @AppStorage("reader.community.novelAnimation") var animation = Animation.pageCurl
    @AppStorage("reader.community.novelFontName") var fontName = ""
    @AppStorage("reader.community.novelFontSize") var fontSize = 17
    @AppStorage("reader.community.novelLineHeight") var lineHeight = 1.3
    @AppStorage("reader.community.novelParagraphSpacing") var paragraphSpacing = 5
    @AppStorage("reader.community.novelHorizontalPadding") var horizontalPadding = 24
    @AppStorage("reader.community.novelFirstLineIndent") var firstLineIndent = true

    var typography: Typography {
        Typography(
            fontName: fontName,
            fontSize: CGFloat(min(max(fontSize, 10), 44)),
            lineHeight: CGFloat(min(max(lineHeight, 1), 2.5)),
            paragraphSpacing: min(max(paragraphSpacing, 0), 16),
            horizontalPadding: CGFloat(min(max(horizontalPadding, 0), 88)),
            firstLineIndent: firstLineIndent
        )
    }
}

struct CommunityReadingSettingsView: View {
    private enum Pane: String, CaseIterable {
        case general
        case manga
        case novel
        case sync

        var title: String {
            switch self {
            case .general: "书库与通用"
            case .manga: "漫画"
            case .novel: "小说"
            case .sync: "同步与存储"
            }
        }

        var icon: String {
            switch self {
            case .general: "books.vertical"
            case .manga: "photo.stack"
            case .novel: "text.book.closed"
            case .sync: "arrow.triangle.2.circlepath.icloud"
            }
        }
    }

    private enum SettingsSheet: String, Identifiable {
        case fonts, webDAV
        var id: String { rawValue }
    }

    var showDownloads: () -> Void
    @EnvironmentObject private var downloads: CommunityDownloads
    @AppStorage("settings.mac.selectedPane") private var selectedPane = Pane.general
    @AppStorage("appearance.mac.mode") private var appearance = ShioriMacAppearance.system
    @AppStorage("library.community.sortOrder") private var order = CommunityLibraryQuery.Order.libraryOrder
    @State private var activeSheet: SettingsSheet?
    @EnvironmentObject private var libraryUpdates: CommunityLibraryUpdates
    private var preferences = CommunityNovelPreferences()
    private var manga = CommunityMangaPreferences()
    private var webtoon = CommunityWebtoonPreferences()

    var body: some View {
        TabView(selection: $selectedPane) {
            generalPane
                .tabItem { Label(Pane.general.title, systemImage: Pane.general.icon) }
                .tag(Pane.general)

            mangaPane
                .tabItem { Label(Pane.manga.title, systemImage: Pane.manga.icon) }
                .tag(Pane.manga)

            novelPane
                .tabItem { Label(Pane.novel.title, systemImage: Pane.novel.icon) }
                .tag(Pane.novel)

            syncPane
                .tabItem { Label(Pane.sync.title, systemImage: Pane.sync.icon) }
                .tag(Pane.sync)
        }
        .frame(width: 600, height: 520)
        .sheet(item: $activeSheet) { sheet in
            switch sheet {
            case .fonts: NovelFontPicker(selection: preferences.$fontName)
            case .webDAV: WebDAVSettingsView()
            }
        }
    }

    private var generalPane: some View {
        Form {
            Section("外观") {
                Picker("应用外观", selection: $appearance) {
                    ForEach(ShioriMacAppearance.allCases, id: \.self) { mode in
                        Text(mode.title).tag(mode)
                    }
                }
            }

            Section {
                Picker("书库排序", selection: $order) {
                    ForEach(CommunityLibraryQuery.Order.allCases, id: \.self) { Text($0.title).tag($0) }
                }
                CommunityChapterSettings(automation: libraryUpdates.automation)
            } header: {
                Text("书库")
            }

            Section("阅读追踪") {
                BangumiSettingsButton()
                AniListSettingsButton()
                OAuthTrackerSettingsButton(descriptor: .myAnimeList, tracker: MyAnimeListClient.shared)
                OAuthTrackerSettingsButton(descriptor: .shikimori, tracker: ShikimoriClient.shared)
            }
            CommunityPrivacySettings()
            CommunityAboutSection()
        }
        .formStyle(.grouped)
    }

    private var mangaPane: some View {
        Form {
            Section("外观") {
                Picker("应用外观", selection: $appearance) {
                    ForEach(ShioriMacAppearance.allCases, id: \.self) { mode in
                        Text(mode.title).tag(mode)
                    }
                }
            }

            Section {
                Picker("阅读方式", selection: manga.$mode) {
                    ForEach(CommunityMangaPreferences.ReadingMode.allCases, id: \.self) { mode in
                        Text(mode.title).tag(mode)
                    }
                }
                .help("自动模式参考章节开头的图片比例：条漫纵向滚动，普通漫画从右往左。")
                Picker("分页布局", selection: manga.$layout) {
                    ForEach(CommunityMangaPreferences.PagedLayout.allCases, id: \.self) { layout in
                        Text(layout.title).tag(layout)
                    }
                }
                Picker("漫画背景", selection: manga.$background) {
                    ForEach(CommunityMangaPreferences.ReadingBackground.allCases, id: \.self) { background in
                        Text(background.title).tag(background)
                    }
                }
                .help("只改变漫画画面周围的底色，不改变原图。")
                Toggle("首页单独展示", isOn: manga.$firstPageAlone)
                ReadingNumberRow(
                    title: "左右间距",
                    value: manga.$horizontalSpacing,
                    adjustment: .init(
                        bounds: CommunityMangaPreferences.horizontalSpacingRange,
                        step: CommunityMangaPreferences.horizontalSpacingStep
                    )
                ) {
                    CommunityMangaPreferences.horizontalSpacingLabel($0)
                }
                .help("为分页漫画的左右边缘及双页中缝增加留白，让画面与书脊保持距离。")
                Toggle("翻页动画", isOn: manga.$turnAnimationEnabled)
                    .help("只用于手动翻到相邻漫画页；系统启用「减少动态效果」时不播放。")
                Picker("动画样式", selection: manga.$turnAnimationStyle) {
                    ForEach(CommunityMangaTurn.Style.allCases, id: \.self) { style in
                        Text(style.title).tag(style)
                    }
                }
                .disabled(!manga.turnAnimationEnabled)
                ReadingNumberRow(title: "预加载页数", value: manga.$pagesToPreload, adjustment: .init(bounds: 1...10)) {
                    "\($0.formatted()) 页"
                }
                .help("在线阅读时预读附近页面，接近章末时预读下一话。")
                Picker("图片缓存上限", selection: manga.$cacheLimit) {
                    ForEach(CommunityReaderCacheLimit.allCases, id: \.self) { limit in
                        Text(limit.title).tag(limit)
                    }
                }
                .help("仅限在线漫画的会话内存，不会预先占用。达到上限时，最早缓存的图片先清理。")
            } header: {
                Text("漫画阅读")
            } footer: {
                Text("这些是全局默认值。阅读器里单独设过的作品会保留自己的设置。")
            }

            CommunityImageDefaultsSection()

            Section {
                Toggle("两侧留白（Pillarbox）", isOn: webtoon.$pillarbox)
                if webtoon.pillarbox {
                    ReadingNumberRow(title: "填充比例", value: webtoon.$pillarboxAmount,
                                     adjustment: .init(bounds: CommunityWebtoonLayout.pillarboxRange, step: 5)) {
                        "\($0.formatted())%"
                    }
                    Picker("填充方向", selection: webtoon.$pillarboxOrientation) {
                        ForEach(CommunityWebtoonLayout.Orientation.allCases, id: \.self) { orientation in
                            Text(orientation.title).tag(orientation)
                        }
                    }
                    .help("按阅读窗口的宽高判断横向或纵向。")
                }
                Toggle("自动滚动", isOn: webtoon.$autoScroll)
                if webtoon.autoScroll {
                    ReadingNumberRow(title: "自动滚动速度", value: webtoon.$autoScrollSpeed,
                                     adjustment: .init(bounds: CommunityWebtoonAutoScroll.speedRange)) {
                        $0.formatted()
                    }
                    Picker("播放按钮位置", selection: webtoon.$autoScrollButtonSide) {
                        ForEach(CommunityWebtoonAutoScroll.ButtonSide.allCases, id: \.self) { side in
                            Text(side.title).tag(side)
                        }
                    }
                }
            } header: {
                Text("Webtoon · 纵向滚动")
            } footer: {
                Text("手动读到章末后，再向下拖动或滚动一次进入下一话。自动滚动需要点按播放，读到章末后会在下一话继续。")
            }
        }
        .formStyle(.grouped)
    }

    private var novelPane: some View {
        Form {
            Section {
                Picker("阅读方式", selection: preferences.$layout) {
                    ForEach(CommunityNovelPreferences.Layout.allCases, id: \.self) { layout in
                        Text(layout.title).tag(layout)
                    }
                }
                Picker("分页栏数", selection: preferences.$columns) {
                    ForEach(CommunityNovelBookLayout.Columns.allCases, id: \.self) { columns in
                        Text(columns.title).tag(columns)
                    }
                }
                .disabled(preferences.layout != .paged)
                .help("双栏保留中缝与外侧边距；空间不足时使用单栏。")
                Picker("阅读背景", selection: preferences.$theme) {
                    ForEach(CommunityNovelPreferences.Theme.allCases, id: \.self) { theme in
                        Text(theme.title).tag(theme)
                    }
                }
                Picker("翻页方向", selection: preferences.$direction) {
                    ForEach(CommunityNovelPreferences.Direction.allCases, id: \.self) { direction in
                        Text(direction.title).tag(direction)
                    }
                }
                .disabled(preferences.layout != .paged)
                Picker("翻页动画", selection: preferences.$animation) {
                    ForEach(CommunityNovelPreferences.Animation.allCases, id: \.self) { animation in
                        Text(animation.title).tag(animation)
                    }
                }
                .disabled(preferences.layout != .paged)
                .help("只在分页模式下使用；系统启用「减少动态效果」时不播放。")

                LabeledContent("字体") {
                    Button(displayFont) { activeSheet = .fonts }
                }
                ReadingNumberRow(title: "字号", value: preferences.$fontSize, adjustment: .init(bounds: 10...44)) {
                    "\($0.formatted()) pt"
                }
                ReadingNumberRow(title: "行高", value: lineHeightTenths, adjustment: .init(bounds: 10...25)) {
                    "\((Double($0) / 10).formatted(.number.precision(.fractionLength(1)))) 倍"
                }
                ReadingNumberRow(title: "段间距", value: preferences.$paragraphSpacing, adjustment: .init(bounds: 0...16)) {
                    "\($0.formatted()) pt"
                }
                .help("调整正文用于分隔段落的空行，不改变段内行高。")
                ReadingNumberRow(title: "左右留白", value: preferences.$horizontalPadding, adjustment: .init(bounds: 0...88, step: 4)) {
                    "\($0.formatted()) pt"
                }
                Toggle("首行缩进（两字）", isOn: preferences.$firstLineIndent)
            } header: {
                Text("小说阅读")
            } footer: {
                Text("这些是所有轻小说的全局默认排版与阅读设置，修改后会即时生效。")
            }
        }
        .formStyle(.grouped)
    }

    private var syncPane: some View {
        Form {
            Section("下载与存储") {
                Button("管理离线章节与清理（\(downloads.entries.count) 话）", systemImage: "arrow.down.circle", action: showDownloads)
                Text("离线章节只在本机保存，不随书库同步或备份。")
                    .font(.caption).foregroundStyle(.secondary)
            }

            Section("跨设备同步") {
                CommunitySyncStatusRows()
                Button("WebDAV 同步…", systemImage: "arrow.triangle.2.circlepath.icloud") { activeSheet = .webDAV }
            }

            Section {
                CommunityMacBackupControls()
            } header: {
                Text("备份与恢复")
            } footer: {
                Text("统一导出 .aib：书架、分类和漫画进度使用 Aidoku 标准字段；小说位置、收藏作品的阅读历史和自定义封面保存在可选扩展。恢复先预览，只补缺失项。不含本地书架、下载、未收藏作品的历史或登录资料。")
            }
        }
        .formStyle(.grouped)
    }

    private var lineHeightTenths: Binding<Int> {
        Binding {
            CommunityReadingAdjustment.lineHeightTenths(preferences.lineHeight)
        } set: { tenths in
            preferences.lineHeight = Double(tenths) / 10
        }
    }

    private var displayFont: String {
        CommunityNovelFontDisplay.localizedName(for: preferences.fontName)
    }
}

private struct ReadingNumberRow: View {
    let title: String
    @Binding var value: Int
    let adjustment: CommunityReadingAdjustment
    let display: (Int) -> String

    var body: some View {
        let current = adjustment.clamped(value)
        let formatted = display(current)
        LabeledContent(title) {
            HStack(spacing: 9) {
                Text(formatted)
                    .monospacedDigit()
                    .foregroundStyle(.secondary)
                    .lineLimit(1)
                ControlGroup {
                    Button("减少\(title)", systemImage: "minus") { adjust(increasing: false) }
                        .disabled(current <= adjustment.bounds.lowerBound)
                    Button("增加\(title)", systemImage: "plus") { adjust(increasing: true) }
                        .disabled(current >= adjustment.bounds.upperBound)
                }
                .labelStyle(.iconOnly)
                .buttonRepeatBehavior(.enabled)
                .fixedSize()
            }
        }
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(Text(title))
        .accessibilityValue(Text(formatted))
        .accessibilityAdjustableAction { direction in
            switch direction {
            case .increment: adjust(increasing: true)
            case .decrement: adjust(increasing: false)
            @unknown default: break
            }
        }
    }

    private func adjust(increasing: Bool) {
        let next = adjustment.adjusted(value, increasing: increasing)
        if next != value { value = next }
    }
}

private struct NovelFontPicker: View {
    private struct FontChoice: Identifiable {
        let id: String
        let name: String
    }

    @Binding var selection: String
    @Environment(\.dismiss) private var dismiss
    @State private var query = ""
    @State private var fonts: [FontChoice] = []

    var body: some View {
        let search = query.trimmingCharacters(in: .whitespacesAndNewlines)
        let available = search.isEmpty ? fonts : fonts.filter {
            $0.name.localizedStandardContains(search) || $0.id.localizedStandardContains(search)
        }
        VStack(alignment: .leading, spacing: 10) {
            HStack {
                Text("选择小说字体").font(.headline)
                Spacer()
                Button("关闭") { dismiss() }
                    .buttonStyle(.glass)
                    .keyboardShortcut(.cancelAction)
            }
            HStack(spacing: 8) {
                Image(systemName: "magnifyingglass")
                    .font(ShioriMacGlass.controlFont())
                    .foregroundStyle(.secondary)
                TextField("搜索 Mac 字体", text: $query)
                    .textFieldStyle(.plain)
                    .font(ShioriMacGlass.controlFont())
            }
            .padding(.horizontal, 12)
            .frame(height: ShioriMacGlass.controlHeight)
            .glassEffect(.regular, in: Capsule())
            List {
                if search.isEmpty {
                    fontRow("系统字体", id: "")
                }
                ForEach(available) { font in
                    fontRow(font.name, id: font.id)
                }
            }
            .listStyle(.inset)
            .overlay {
                if !search.isEmpty && available.isEmpty {
                    ContentUnavailableView.search(text: search)
                }
            }
        }
        .padding()
        .frame(width: 440, height: 460)
        .task {
            let names = NSFontManager.shared.availableFonts
            fonts = Set(names).map { name in
                FontChoice(id: name, name: CommunityNovelFontDisplay.localizedName(for: name))
            }.sorted { a, b in
                let order = a.name.localizedStandardCompare(b.name)
                return order == .orderedSame ? a.id < b.id : order == .orderedAscending
            }
        }
    }

    private func fontRow(_ name: String, id: String) -> some View {
        Button {
            selection = id
            dismiss()
        } label: {
            HStack {
                Text(name)
                Spacer()
                if selection == id {
                    Image(systemName: "checkmark").foregroundStyle(.tint)
                }
            }
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
    }
}

private enum CommunityNovelFontDisplay {
    static func localizedName(for fontName: String) -> String {
        guard !fontName.isEmpty, let font = NSFont(name: fontName, size: 13) else {
            return "系统字体"
        }
        if let localized = chineseOpenTypeName(for: font as CTFont) {
            return localized
        }
        return font.displayName ?? fontName
    }

    private static func chineseOpenTypeName(for ctFont: CTFont) -> String? {
        guard let table = CTFontCopyTable(ctFont, CTFontTableTag(kCTFontTableName), []) as Data?,
              table.count >= 6 else { return nil }
        func u16(_ offset: Int) -> Int {
            Int(table[offset]) << 8 | Int(table[offset + 1])
        }
        let count = u16(2)
        let stringOffset = u16(4)
        guard table.count >= 6 + count * 12 else { return nil }

        let preferredLangs = [0x0804, 0x0404, 0x0C04, 0x1004, 0x1404]
        var bestRank = Int.max
        var bestName: String?

        for i in 0..<count {
            let rec = 6 + i * 12
            let platformID = u16(rec)
            let encodingID = u16(rec + 2)
            let languageID = u16(rec + 4)
            let nameID = u16(rec + 6)
            let length = u16(rec + 8)
            let offset = u16(rec + 10)
            guard platformID == 3, (encodingID == 1 || encodingID == 10),
                  (nameID == 4 || nameID == 1),
                  let langRank = preferredLangs.firstIndex(of: languageID) else { continue }
            let start = stringOffset + offset
            let end = start + length
            guard start >= 0, end <= table.count, length > 0 else { continue }
            let slice = table.subdata(in: start..<end)
            guard let decoded = String(data: slice, encoding: .utf16BigEndian)?
                .trimmingCharacters(in: .whitespacesAndNewlines),
                  !decoded.isEmpty else { continue }
            let rank = langRank * 2 + (nameID == 4 ? 0 : 1)
            if rank < bestRank {
                bestRank = rank
                bestName = decoded
            }
        }
        return bestName
    }
}
