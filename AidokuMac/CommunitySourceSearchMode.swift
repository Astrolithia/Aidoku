import Foundation

nonisolated struct CommunitySourceSearchMode {
    enum Intent: Equatable {
        case promptForTitle
        case browseByFilter
        case title(String, includesFilters: Bool)
    }

    let hasFilters: Bool
    let hidesFiltersWithTitle: Bool

    static func title(in draft: String) -> String? {
        let trimmed = draft.trimmingCharacters(in: .whitespacesAndNewlines)
        return trimmed.isEmpty ? nil : trimmed
    }

    func showsFilters(in draft: String) -> Bool {
        hasFilters && (!hidesFiltersWithTitle || Self.title(in: draft) == nil)
    }

    func intent(for draft: String) -> Intent {
        if let title = Self.title(in: draft) {
            return .title(title, includesFilters: hasFilters && !hidesFiltersWithTitle)
        }
        return hasFilters ? .browseByFilter : .promptForTitle
    }
}
