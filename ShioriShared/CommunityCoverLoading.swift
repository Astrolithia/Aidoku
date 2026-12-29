import Foundation

/// Keep decoded covers separate from both HTTP response caching and the reader's full-page cache.
@MainActor
final class CommunityCoverLoading<Value: Sendable> {
    nonisolated struct Loaded: Sendable {
        let value: Value
        let byteCount: Int
        var cacheControl: String? = nil

        var allowsReuse: Bool {
            let directives = cacheControl?.split(separator: ",") ?? []
            return !directives.contains { $0.trimmingCharacters(in: .whitespaces).lowercased() == "no-store" }
        }
    }

    private final class Entry {
        let value: Value
        let expires: Date

        init(value: Value, expires: Date) {
            self.value = value
            self.expires = expires
        }
    }

    private let cache = NSCache<NSURL, Entry>()
    private let byteLimit: Int
    private let now: () -> Date
    private let fetch: (URL) async -> Loaded?
    private var inFlight: [URL: Task<Value?, Never>] = [:]

    init(byteLimit: Int, now: @escaping () -> Date = Date.init, fetch: @escaping (URL) async -> Loaded?) {
        self.byteLimit = byteLimit
        self.now = now
        self.fetch = fetch
        cache.totalCostLimit = byteLimit
    }

    func cached(_ url: URL) -> Value? {
        guard let entry = cache.object(forKey: url as NSURL) else { return nil }
        guard entry.expires > now() else {
            cache.removeObject(forKey: url as NSURL)
            return nil
        }
        return entry.value
    }

    func load(_ url: URL) async -> Value? {
        guard !Task.isCancelled else { return nil }
        if let value = cached(url) { return value }
        if let current = inFlight[url] { return await current.value }

        // A row scrolling offscreen must not cancel the other callers or discard a nearly loaded cover.
        let task = Task {
            defer { inFlight[url] = nil }
            guard let result = await fetch(url) else { return nil as Value? }
            if result.allowsReuse, result.byteCount > 0, result.byteCount <= byteLimit {
                cache.setObject(
                    Entry(value: result.value, expires: now().addingTimeInterval(15 * 60)),
                    forKey: url as NSURL, cost: result.byteCount
                )
            }
            return result.value
        }
        inFlight[url] = task
        return await task.value
    }
}
