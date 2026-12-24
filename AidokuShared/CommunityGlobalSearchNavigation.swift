import Foundation
import Observation

nonisolated struct CommunityGlobalSearchRequest: Equatable, Sendable {
    let id = UUID()
    let query: String

    init?(_ text: String) {
        guard let query = CommunitySearchBatch.keyword(text) else { return nil }
        self.query = query
    }
}

/// Each window delivers a detail's keyword to its sidebar search once.
@MainActor
@Observable
final class CommunityGlobalSearchNavigation {
    private(set) var pending: CommunityGlobalSearchRequest?

    func open(_ text: String) {
        guard let request = CommunityGlobalSearchRequest(text) else { return }
        pending = request
    }

    func take(_ request: CommunityGlobalSearchRequest) -> Bool {
        guard pending == request else { return false }
        pending = nil
        return true
    }
}
