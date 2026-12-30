import Foundation
import SwiftUI

struct CommunityMangaPreferences: DynamicProperty {
    enum ReadingMode: String, CaseIterable {
        case automatic
        case leftToRight
        case rightToLeft
        case webtoon

        var title: String {
            switch self {
            case .automatic: "自动 · 按图片比例"
            case .leftToRight: "分页 · 从左到右"
            case .rightToLeft: "分页 · 从右到左"
            case .webtoon: "Webtoon · 纵向滚动"
            }
        }
    }

    enum PagedLayout: String, CaseIterable {
        case single
        case double
        case automatic

        var title: String {
            switch self {
            case .single: "单页"
            case .double: "双页"
            case .automatic: "自动"
            }
        }
    }

    enum ReadingBackground: String, CaseIterable {
        case system, black, white

        var title: String {
            switch self {
            case .system: "跟随系统"
            case .black: "黑色"
            case .white: "白色"
            }
        }

        func scheme(following system: ColorScheme) -> ColorScheme {
            switch self {
            case .system: system
            case .black: .dark
            case .white: .light
            }
        }

        func color(following system: ColorScheme) -> Color {
            scheme(following: system) == .dark ? .black : .white
        }
    }

    static let horizontalSpacingRange = 0...64
    static let horizontalSpacingStep = 8
    static let horizontalSpacingPresets = Array(stride(from: 0, through: 64, by: 8))

    static func clampedHorizontalSpacing(_ value: Int) -> Int {
        min(max(value, horizontalSpacingRange.lowerBound), horizontalSpacingRange.upperBound)
    }

    static func horizontalSpacingLabel(_ value: Int) -> String {
        let clamped = clampedHorizontalSpacing(value)
        return clamped == 0 ? "无" : "\(clamped) pt"
    }

    static func horizontalSpacingOptions(including value: Int?) -> [Int] {
        guard let value else { return horizontalSpacingPresets }
        let clamped = clampedHorizontalSpacing(value)
        if horizontalSpacingPresets.contains(clamped) { return horizontalSpacingPresets }
        return (horizontalSpacingPresets + [clamped]).sorted()
    }

    // Keep explicit saved modes. Readers without a saved choice get automatic detection.
    @AppStorage("reader.community.enhancement") var enhancement = CommunityImageEnhancement()
    @AppStorage("reader.community.direction") var mode = ReadingMode.automatic
    @AppStorage("reader.community.mangaBackground") var background = ReadingBackground.system
    @AppStorage("reader.community.pagedLayout") var layout = PagedLayout.single
    @AppStorage("reader.community.firstPageAlone") var firstPageAlone = false
    @AppStorage("reader.community.horizontalSpacing") var horizontalSpacing = 0
    @AppStorage("reader.community.pagesToPreload") var pagesToPreload = 2
    @AppStorage("reader.community.imageCacheLimit") var cacheLimit = CommunityReaderCacheLimit.mib512
    @AppStorage("reader.community.turnAnimationEnabled") var turnAnimationEnabled = false
    @AppStorage("reader.community.turnAnimationStyle") var turnAnimationStyle = CommunityMangaTurn.Style.slide
}

struct CommunityMangaOverrides: DynamicProperty {
    @AppStorage var mode: CommunityMangaPreferences.ReadingMode?
    @AppStorage var layout: CommunityMangaPreferences.PagedLayout?
    @AppStorage var firstPageAlone: Bool?
    @AppStorage var horizontalSpacing: Int?
    @AppStorage var enhancement: CommunityImageEnhancement?

    private static func storagePrefix(sourceID: String, mangaKey: String) -> String {
        // Applied to this title across chapters and across online/offline entry points.
        let identity = [sourceID, mangaKey].map { Data($0.utf8).base64EncodedString() }
            .joined(separator: ".")
        return "reader.community.manga.\(identity)"
    }

    static func removeSettings(sourceID: String, mangaKey: String, in defaults: UserDefaults = .standard) {
        let prefix = storagePrefix(sourceID: sourceID, mangaKey: mangaKey)
        for field in ["mode", "layout", "firstPageAlone", "horizontalSpacing", "enhancement"] {
            defaults.removeObject(forKey: "\(prefix).\(field)")
        }
    }

    init(sourceID: String, mangaKey: String) {
        let prefix = Self.storagePrefix(sourceID: sourceID, mangaKey: mangaKey)
        _mode = AppStorage("\(prefix).mode")
        _layout = AppStorage("\(prefix).layout")
        _firstPageAlone = AppStorage("\(prefix).firstPageAlone")
        _horizontalSpacing = AppStorage("\(prefix).horizontalSpacing")
        _enhancement = AppStorage("\(prefix).enhancement")
    }

    var isEmpty: Bool {
        mode == nil && layout == nil && firstPageAlone == nil && horizontalSpacing == nil && enhancement == nil
    }

    func imageSettings(defaults: CommunityMangaPreferences) -> some View {
        CommunityImageControls(
            settings: Binding(get: { enhancement ?? defaults.enhancement }, set: { enhancement = $0 }),
            resetOverride: { enhancement = nil }, isOverride: enhancement != nil
        )
    }

    func reset() {
        mode = nil
        layout = nil
        firstPageAlone = nil
        horizontalSpacing = nil
        enhancement = nil
    }
}

struct CommunityWebtoonPreferences: DynamicProperty {
    @AppStorage("reader.community.webtoon.pillarbox") var pillarbox = false
    @AppStorage("reader.community.webtoon.pillarboxAmount") var pillarboxAmount = CommunityWebtoonLayout.defaultPillarbox
    @AppStorage("reader.community.webtoon.pillarboxOrientation") var pillarboxOrientation = CommunityWebtoonLayout.Orientation.both
    @AppStorage("reader.community.webtoon.autoScroll") var autoScroll = false
    @AppStorage("reader.community.webtoon.autoScrollSpeed") var autoScrollSpeed = CommunityWebtoonAutoScroll.defaultSpeed
    @AppStorage("reader.community.webtoon.autoScrollButtonSide") var autoScrollButtonSide = CommunityWebtoonAutoScroll.ButtonSide.right
}
