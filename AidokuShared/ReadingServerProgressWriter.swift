import Combine
import Foundation

/// Only successfully displayed pages enter the queue. Keep one request in flight
/// and coalesce rapid turns so a slow response cannot overwrite a newer page.
@MainActor
final class ReadingServerProgressWriter: ObservableObject {
    @Published private(set) var syncing = false
    @Published private(set) var failed = false
    private var pending: Int?
    private var finished = false

    func show(_ page: Int, book: ReadingServerClient.Book, client: ReadingServerClient, policy: CommunityReadingPolicy) {
        guard policy.recordsActivity, !book.completed, !finished else { return }
        pending = page
        guard !syncing else { return }
        syncing = true
        failed = false
        Task {
            defer { syncing = false }
            while let next = pending {
                pending = nil
                do {
                    try await client.record(book, page: next, policy: policy)
                    if next == book.media.pagesCount {
                        finished = true
                        pending = nil
                    }
                } catch {
                    if pending == nil { failed = true }
                }
            }
        }
    }
}
