import AidokuMacRunner
import CoreGraphics
import Foundation
#if canImport(UIKit)
import UIKit
#endif
#if canImport(AppKit)
import AppKit
#endif

/// Session-scoped: the visible chapter and its preloaded successor share the same requests and cache.
@MainActor
final class CommunityReaderPreloader {
    struct Window: Equatable {
        let visible: ClosedRange<Int>
        let count: Int
    }

    private struct Plan {
        let revision: Int
        let chapterKey: String
        let source: AidokuMacRunner.Source
        let manga: AidokuMacRunner.Manga
        let window: Window
        let next: AidokuMacRunner.Chapter?
    }

    nonisolated private struct PageKey: Hashable, Sendable {
        let chapter: String
        let index: Int
    }

    private var activeChapter: String?
    private var revision = 0
    private var foregroundLoads = 0
    private var pendingPlan: Plan?
    private var worker: Task<Void, Never>?
    private let listsInFlight = SharedLoads<String, [AidokuMacRunner.Page]>()
    private let pagesInFlight = SharedLoads<PageKey, CommunityReaderPage>()
    private var lists: [String: [AidokuMacRunner.Page]] = [:]
#if os(iOS)
    private var cache = CommunityReaderImageCache<PageKey, CommunityReaderPage>(byteLimit: 128 * 1024 * 1024)
#else
    private var cache = CommunityReaderImageCache<PageKey, CommunityReaderPage>(byteLimit: CommunityReaderCacheLimit.mib512.bytes)
#endif

    init(chapterKey: String) { activeChapter = chapterKey }

    func setCacheLimit(_ limit: CommunityReaderCacheLimit) { cache.setByteLimit(limit.bytes) }

    func setByteLimit(_ bytes: Int) { cache.setByteLimit(bytes) }

    func trimForMemoryPressure(keeping visible: ClosedRange<Int>?) {
        let current = activeChapter
        cache.retain { key in
            guard key.chapter == current, let visible else { return false }
            return visible.contains(key.index)
        }
    }

    func enterChapter(_ key: String) {
        guard activeChapter != key else { return }
        retainChapter(key)
    }

    func close() { retainChapter(nil) }

    private func retainChapter(_ key: String?) {
        activeChapter = key
        revision &+= 1
        pendingPlan = nil
        if key == nil { worker?.cancel() }
        // Keep the successor's in-flight work alive when it becomes the visible chapter.
        listsInFlight.cancelUnless { $0 == key }
        pagesInFlight.cancelUnless { $0.chapter == key }
        lists = lists.filter { $0.key == key }
        cache.retain { $0.chapter == key }
    }

    func chapterPages(
        source: AidokuMacRunner.Source, manga: AidokuMacRunner.Manga, chapter: AidokuMacRunner.Chapter
    ) async throws -> [AidokuMacRunner.Page] {
        try Task.checkCancellation()
        guard activeChapter == chapter.key else { throw CancellationError() }
        foregroundLoads += 1
        defer { finishForegroundLoad() }
        return try await loadList(source: source, manga: manga, chapter: chapter, priority: .userInitiated)
    }

    func page(
        _ page: AidokuMacRunner.Page, at index: Int, chapterKey: String, source: AidokuMacRunner.Source
    ) async throws -> CommunityReaderPage {
        try Task.checkCancellation()
        guard activeChapter == chapterKey else { throw CancellationError() }
        foregroundLoads += 1
        defer { finishForegroundLoad() }
        return try await loadPage(page, key: PageKey(chapter: chapterKey, index: index), source: source, priority: .userInitiated)
    }

    func webtoonPreview(
        after currentKey: String, source: AidokuMacRunner.Source, manga: AidokuMacRunner.Manga, next: AidokuMacRunner.Chapter
    ) async throws -> CommunityWebtoonPreview {
        try Task.checkCancellation()
        guard activeChapter == currentKey, next.key != currentKey, !next.locked else { throw CancellationError() }
        foregroundLoads += 1
        defer { finishForegroundLoad() }
        let pages = try await loadList(source: source, manga: manga, chapter: next, priority: .userInitiated)
        guard let first = pages.first else { throw CocoaError(.fileReadCorruptFile) }
        switch first.content {
        case .image, .url:
            let key = PageKey(chapter: next.key, index: 0)
            let page = try await loadPage(first, key: key, source: source, priority: .userInitiated)
            try Task.checkCancellation()
            guard activeChapter == currentKey else { throw CancellationError() }
            guard case .image(let image) = page, image.size.width > 0, image.size.height > 0 else {
                throw CocoaError(.fileReadCorruptFile)
            }
            return .opening(CommunityWebtoonOpening(chapterKey: next.key, location: .online(pages), image: image))
        case .text, .zipFile:
            return .openSeparately
        }
    }

    func updateWindow(
        _ window: Window?, source: AidokuMacRunner.Source, manga: AidokuMacRunner.Manga,
        chapterKey: String, next: AidokuMacRunner.Chapter?
    ) {
        guard activeChapter == chapterKey else { return }
        revision &+= 1
        pendingPlan = window.map {
            Plan(revision: revision, chapterKey: chapterKey, source: source, manga: manga, window: $0, next: next)
        }
        startWorkerIfNeeded()
    }

    private func finishForegroundLoad() {
        foregroundLoads -= 1
        startWorkerIfNeeded()
    }

    private func startWorkerIfNeeded() {
        guard worker == nil, pendingPlan != nil, foregroundLoads == 0 else { return }
        worker = Task(priority: .utility) { [weak self] in await self?.runWorker() }
    }

    private func runWorker() async {
        defer { worker = nil }
        // Keep only the newest window, and run at most one speculative request at a time.
        while !Task.isCancelled, foregroundLoads == 0, let plan = pendingPlan {
            pendingPlan = nil
            await preload(plan)
        }
    }

    private func canContinue(_ plan: Plan) -> Bool {
        guard !Task.isCancelled, plan.revision == revision else { return false }
        if foregroundLoads > 0 {
            pendingPlan = plan
            return false
        }
        return true
    }

    private func preload(_ plan: Plan) async {
        guard let pages = lists[plan.chapterKey], !pages.isEmpty,
              pages.indices.contains(plan.window.visible.lowerBound),
              pages.indices.contains(plan.window.visible.upperBound) else { return }
        let count = plan.window.count
        let firstAhead = plan.window.visible.upperBound + 1
        let endAhead = firstAhead + count
        for index in firstAhead..<min(endAhead, pages.count) {
            guard canContinue(plan) else { return }
            await warmPage(pages[index], at: index, chapterKey: plan.chapterKey, source: plan.source)
        }

        // Match the upstream look-ahead: only the portion spilling past the last page crosses chapters.
        let spill = endAhead - pages.count
        if spill > 0, let next = plan.next {
            guard canContinue(plan) else { return }
            if let nextPages = try? await loadList(source: plan.source, manga: plan.manga, chapter: next, priority: .utility) {
                for index in 0..<min(spill, nextPages.count) {
                    guard canContinue(plan) else { return }
                    await warmPage(nextPages[index], at: index, chapterKey: next.key, source: plan.source)
                }
            }
        }

        let firstVisible = plan.window.visible.lowerBound
        for index in (max(0, firstVisible - count)..<firstVisible).reversed() {
            guard canContinue(plan) else { return }
            await warmPage(pages[index], at: index, chapterKey: plan.chapterKey, source: plan.source)
        }
    }

    private func loadList(
        source: AidokuMacRunner.Source, manga: AidokuMacRunner.Manga, chapter: AidokuMacRunner.Chapter, priority: TaskPriority
    ) async throws -> [AidokuMacRunner.Page] {
        if let cached = lists[chapter.key] { return cached }
        return try await listsInFlight.value(for: chapter.key, priority: priority) {
            try await source.getPageList(manga: manga, chapter: chapter)
        } store: { [weak self] pages in
            if !pages.isEmpty { self?.lists[chapter.key] = pages }
        }
    }

    private func warmPage(_ page: AidokuMacRunner.Page, at index: Int, chapterKey: String, source: AidokuMacRunner.Source) async {
        guard case .url = page.content else { return }
        _ = try? await loadPage(page, key: PageKey(chapter: chapterKey, index: index), source: source, priority: .utility)
    }

    private func loadPage(
        _ page: AidokuMacRunner.Page, key: PageKey, source: AidokuMacRunner.Source, priority: TaskPriority
    ) async throws -> CommunityReaderPage {
        if let cached = cache[key] { return cached }
        return try await pagesInFlight.value(for: key, priority: priority) {
            try await CommunityPageLoader.load(page, source: source)
        } store: { [weak self] value in
            self?.store(value, at: key)
        }
    }

    private func store(_ page: CommunityReaderPage, at key: PageKey) {
        guard case .image(let image) = page else { return }
        // Estimate decoded RGBA cost, using pixel dimensions rather than point size when available.
        let size = image.pixelSize
        let pixels = size.width * size.height
        guard pixels.isFinite, pixels > 0, pixels <= CGFloat(cache.byteLimit / 4) else { return }
        cache.insert(page, for: key, bytes: Int(pixels.rounded(.up)) * 4)
    }
}

/// Coalesce visible and speculative work; cancel the producer when its last consumer goes away.
@MainActor
private final class SharedLoads<Key: Hashable & Sendable, Value: Sendable> {
    private struct Flight {
        let id = UUID()
        let task: Task<Value, Error>
        var consumers: Set<UUID>
    }

    private var flights: [Key: Flight] = [:]

    func value(
        for key: Key, priority: TaskPriority,
        load: @escaping @MainActor () async throws -> Value,
        store: @escaping @MainActor (Value) -> Void
    ) async throws -> Value {
        try Task.checkCancellation()
        let client = UUID()
        if flights[key] != nil {
            flights[key]?.consumers.insert(client)
        } else {
            let task = Task(priority: priority) {
                try Task.checkCancellation()
                let value = try await load()
                try Task.checkCancellation()
                store(value)
                return value
            }
            flights[key] = Flight(task: task, consumers: [client])
        }
        guard let flight = flights[key] else { throw CancellationError() }
        let flightID = flight.id
        return try await withTaskCancellationHandler {
            defer { release(client, key: key, flightID: flightID) }
            let result = try await flight.task.value
            try Task.checkCancellation()
            return result
        } onCancel: {
            Task { @MainActor in self.release(client, key: key, flightID: flightID) }
        }
    }

    private func release(_ client: UUID, key: Key, flightID: UUID) {
        guard var flight = flights[key], flight.id == flightID, flight.consumers.remove(client) != nil else { return }
        if flight.consumers.isEmpty {
            flights.removeValue(forKey: key)
            flight.task.cancel()
        } else {
            flights[key] = flight
        }
    }

    func cancelUnless(_ keep: (Key) -> Bool) {
        for key in flights.keys.filter({ !keep($0) }) {
            flights.removeValue(forKey: key)?.task.cancel()
        }
    }
}
