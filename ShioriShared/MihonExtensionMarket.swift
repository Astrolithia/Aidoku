import Foundation

/// One search snapshot for the market list and its scope counters on both platforms.
struct MihonExtensionMarket {
    typealias Item = MihonExtensionClient.ExtensionItem

    enum LanguageBucket: String, CaseIterable, Identifiable {
        case chinese
        case all
        case japanese
        case english
        case multi

        var id: String { rawValue }

        var title: String {
            switch self {
            case .chinese: "中文"
            case .all: "全部语言"
            case .japanese: "日文"
            case .english: "英文"
            case .multi: "多语言"
            }
        }

        func matches(_ langCode: String) -> Bool {
            let lower = langCode.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
            switch self {
            case .all:
                return true
            case .chinese:
                return lower == "zh" || lower.hasPrefix("zh-") || lower.hasPrefix("zh_") || lower == "all"
            case .japanese:
                return lower == "ja" || lower.hasPrefix("ja-") || lower.hasPrefix("ja_")
            case .english:
                return lower == "en" || lower.hasPrefix("en-") || lower.hasPrefix("en_")
            case .multi:
                return lower == "all" || lower == "multi" || lower == "other"
            }
        }
    }

    enum InstallScope: String, CaseIterable, Identifiable {
        case all
        case installed
        case updates

        var id: String { rawValue }

        var title: String {
            switch self {
            case .all: "全部"
            case .installed: "已安装"
            case .updates: "可更新"
            }
        }
    }

    let isSearching: Bool
    private let catalogCount: Int
    private let visible: [Item]
    private let installed: [Item]
    private let updates: [Item]

    init(extensions: [Item], query: String, language: LanguageBucket, includeNSFW: Bool) {
        let term = query.trimmingCharacters(in: .whitespacesAndNewlines)
        isSearching = !term.isEmpty
        catalogCount = extensions.count
        let searchFullPackage = term.contains(".")
        let matches = extensions.filter { item in
            guard includeNSFW || !item.isNsfw || item.installed else { return false }
            if term.isEmpty || item.name.localizedStandardContains(term) { return true }
            // The common “eu.kanade.tachiyomi.extension.” prefix otherwise matches “ten”.
            let package = searchFullPackage ? item.pkgName : String(item.pkgName.split(separator: ".").last ?? "")
            return package.localizedStandardContains(term)
        }
        visible = matches.filter { language.matches($0.lang) }
        installed = matches.filter(\.installed)
        updates = installed.filter(\.hasUpdate)
    }

    private func items(in scope: InstallScope) -> [Item] {
        switch scope {
        case .all: visible
        case .installed: installed
        case .updates: updates
        }
    }

    func count(in scope: InstallScope) -> Int {
        if !isSearching && scope == .all { return catalogCount }
        return items(in: scope).count
    }

    func sortedItems(in scope: InstallScope) -> [Item] {
        items(in: scope).sorted { lhs, rhs in
            if lhs.hasUpdate != rhs.hasUpdate { return lhs.hasUpdate && !rhs.hasUpdate }
            if lhs.installed != rhs.installed { return lhs.installed && !rhs.installed }
            return lhs.name.localizedStandardCompare(rhs.name) == .orderedAscending
        }
    }
}
