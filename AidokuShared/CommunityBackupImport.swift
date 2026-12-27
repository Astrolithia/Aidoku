import Foundation

/// Selective imports from an upstream backup, shared by both platforms.
enum CommunityBackupImport {
    enum Kind: Hashable {
        case library, categories, readMarks, resumePages, history

        var name: String {
            switch self {
            case .categories: "分类及归属"
            case .history: "阅读历史"
            case .library: "作品"
            case .readMarks: "已读标记"
            case .resumePages: "续读页码"
            }
        }

        var unit: String { (self == .library ? "部" : "条") + name }
    }

    case categories([CommunityLibraryCategories.UpstreamCategory])
    case history(CommunityBackupHistoryMerge)
    case library(CommunityBackupLibraryMerge)
    case readMarks(CommunityBackupReadMarks)
    case resumePages(CommunityBackupResumePages)

    var kind: Kind {
        switch self {
        case .categories: .categories
        case .history: .history
        case .library: .library
        case .readMarks: .readMarks
        case .resumePages: .resumePages
        }
    }

    var count: Int {
        switch self {
        case .categories(let rows): rows.reduce(0) { $0 + 1 + $1.members.count }
        case .history(let plan): plan.additions.count
        case .library(let plan): plan.additions.count
        case .readMarks(let plan): plan.chapters.count
        case .resumePages(let plan): plan.entries.count
        }
    }

    var title: String {
        switch self {
        case .categories: "导入分类及归属…"
        case .history: "导入阅读历史…"
        case .library: "导入书库…"
        case .readMarks: "导入已读标记…"
        case .resumePages: "导入续读页码…"
        }
    }

    var confirmation: String {
        let estimate = "预计最多新增 \(count.formatted()) \(kind.unit)。"
        switch self {
        case .categories: return estimate + "同名分类沿用本机记录。请先导入作品，仅为书库中尚未归类的作品补回分类。"
        case .history: return estimate + "不覆盖已有历史。历史会保护对应章节，如需补回页码或已读标记，请先导入进度。"
        case .library: return estimate + "不会覆盖本机作品，也不会写入章节进度、历史、分类或设置。"
        case .readMarks: return estimate + "只补充已读标记，保留本机已有进度和历史，不导入续读页码。"
        case .resumePages: return estimate + "只补充本机缺失的续读记录，实际打开时只有漫画总页数一致才会跳页。不会迁移小说文字位置。"
        }
    }

    func apply(library: CommunityLibrary, history: CommunityReadingHistory, covers: CommunityCoverOverrides) async throws -> Int {
        try await CommunityLocalBackups.shared.protect(library: library, history: history, covers: covers) {
            switch self {
            case .library(let plan):
                return try library.importBackup(plan, covers: covers)
            case .categories(let rows):
                let state = try library.macBackupState()
                let installed = try Set(CommunitySourceLoader.installedSources().map(\.id))
                let actions = state.categories.upstreamActions(rows, installedSourceIDs: installed)
                let result = try library.applyMacBackup(books: [], categories: actions) { _ in
                    // Category-only changes cannot reattach progress or cover files.
                }
                guard result.failures.isEmpty else { throw CocoaError(.fileWriteUnknown) }
                return result.categories + result.memberships
            case .readMarks(let plan):
                let installed = try Set(CommunitySourceLoader.installedSources().map(\.id))
                let works = try Set(library.macBackupState().entries.map(\.id))
                return try plan.apply(installedSources: installed, localHistory: history.backupChapterIDs, works: works, in: .standard)
            case .resumePages(let plan):
                let installed = try Set(CommunitySourceLoader.installedSources().map(\.id))
                let works = try Set(library.macBackupState().entries.map(\.id))
                return try plan.apply(installedSources: installed, localHistory: history.backupChapterIDs, works: works, in: .standard)
            case .history(let plan):
                return try history.importHistory(plan)
            }
        }
    }
}
