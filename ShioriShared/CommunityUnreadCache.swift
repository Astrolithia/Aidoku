import Combine
import Foundation
import Synchronization

/// A single result per library. Backup imports can write completion keys directly,
/// so observing only markRead/markUnread would leave the shelf stale.
@MainActor
final class CommunityUnreadCache<ID: Hashable> {
    private nonisolated let generation = Mutex(0)
    private var changes: AnyCancellable?
    private var last: (ids: [ID], catalogue: Int, generation: Int, counts: [ID: Int])?

    init(defaults: UserDefaults = .standard) {
        changes = NotificationCenter.default.publisher(for: UserDefaults.didChangeNotification, object: defaults)
            .sink { [weak self] _ in self?.invalidate() }
    }

    private nonisolated func invalidate() {
        generation.withLock { $0 &+= 1 }
    }

    func counts(for ids: [ID], catalogue: Int, compute: () -> [ID: Int]) -> [ID: Int] {
        let revision = generation.withLock { $0 }
        if let last, last.catalogue == catalogue, last.generation == revision, last.ids == ids { return last.counts }
        let counts = compute()
        // A concurrent notification during computation invalidates this entry on the next lookup.
        last = (ids, catalogue, revision, counts)
        return counts
    }
}
