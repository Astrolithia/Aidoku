import AidokuMacRunner
import Combine
import Foundation

@MainActor
final class CommunityLibraryUpdates: ObservableObject {
    static let cataloguesDidChange = Notification.Name("shiori.community.cataloguesDidChange")
    private typealias Snapshot = CommunityLibraryChapterSnapshot
    typealias ChapterCheck = CommunityLibraryChapterCheck<CommunityLibraryEntry.ID>

    let automation = CommunityChapterAutomation()

    private struct LatestBatch {
        var id = UUID()
        var check = ChapterCheck()
        // Keep just the newly found chapters in reading order, not a second copy of every catalogue.
        var newChapters: [CommunityLibraryEntry.ID: [AidokuMacRunner.Chapter]] = [:]
    }

    private struct CatalogueObservation {
        let entry: CommunityLibraryEntry
        let keys: Set<String>
        let observedAt: ContinuousClock.Instant
        let possibleNewChapters: [AidokuMacRunner.Chapter]
    }

    private enum RefreshPurpose: Equatable {
        case newChapters, startup, scheduled, retryNewChapters, missingCatalogues

        var checksNewChapters: Bool { self != .missingCatalogues }
        var automatic: Bool { self == .startup || self == .scheduled }

        var activityTitle: String {
            switch self {
            case .newChapters: "正在检查新章…"
            case .startup, .scheduled: "正在自动检查书架新章…"
            case .retryNewChapters: "正在重试检查失败的作品…"
            case .missingCatalogues: "正在补齐章节目录…"
            }
        }

        var saveFailureTitle: String {
            switch self {
            case .newChapters, .startup, .scheduled, .retryNewChapters: "保存新章记录失败"
            case .missingCatalogues: "保存章节目录失败"
            }
        }
    }

    private enum RefreshError: LocalizedError {
        case sourceNotInstalled
        case noChapterList

        var errorDescription: String? {
            switch self {
            case .sourceNotInstalled: "图源未安装。"
            case .noChapterList: "图源没有返回章节列表。"
            }
        }
    }

    @Published private var snapshots: [CommunityLibraryEntry.ID: Snapshot] = [:] {
        didSet { rebuildNewChapterCache() }
    }
    @Published private(set) var catalogueRevision = 0
    private(set) var worksWithNewChapters: Set<CommunityLibraryEntry.ID> = []
    private let unreadCache = CommunityUnreadCache<CommunityLibraryEntry.ID>()
    // Session-only evidence; recheck after relaunch instead of treating removal as permanent.
    @Published private(set) var unavailableWorks: Set<CommunityLibraryEntry.ID> = []
    @Published private(set) var activityTitle: String?
    @Published private(set) var backfillProgress: (completed: Int, total: Int)?
    var isRefreshing: Bool { activityTitle != nil }
    var isBackfillingCatalogues: Bool { backfillProgress != nil }
    var canRefresh: Bool { !loadFailed && !isRefreshing }
    @Published private(set) var summary: String?
    // The batch is session-only, independent of catalogue repair and cumulative badges.
    @Published private var latestBatch = LatestBatch()
    var latestChapterCheck: CommunityLibraryUpdateReport<CommunityLibraryEntry.ID>? {
        latestBatch.check.report.hasObservations ? latestBatch.check.report : nil
    }
    var latestChapterCheckID: UUID { latestBatch.id }
    var chapterCheckFailures: [ChapterCheck.Failure] { latestBatch.check.failures }
    @Published private(set) var catalogueFailures: [ChapterCheck.Failure] = []
    @Published private(set) var coverSaveError: String?
    @Published private(set) var storageError: String?
    private var loadFailed = false
    private var didConsiderStartupCheck = false
    private var startupTask: Task<Void, Never>?
    private var backfillTask: Task<Void, Never>?
    private var backfillNeedsRescan = false
    private var backfillFailedAt: [CommunityLibraryEntry.ID: ContinuousClock.Instant] = [:]
    private var catalogueTimes: [CommunityLibraryEntry.ID: ContinuousClock.Instant] = [:]

    init() {
        do {
            let file = try Self.fileURL()
            let data = try Data(contentsOf: file)
            let items = try JSONDecoder().decode([Snapshot].self, from: data)
            snapshots = Dictionary(items.map { item in
                (CommunityLibraryEntry.ID(sourceID: item.sourceID, mangaKey: item.mangaKey), item)
            }, uniquingKeysWith: { _, last in last })
            rebuildNewChapterCache()
        } catch let error as CocoaError where error.code == .fileReadNoSuchFile {
            // The first successful check establishes the baseline.
        } catch {
            loadFailed = true
            storageError = "读取新章记录失败：\(error.localizedDescription)"
        }
    }

    private func rebuildNewChapterCache() {
        worksWithNewChapters = Set(snapshots.compactMap { id, snapshot in
            snapshot.new.isEmpty ? nil : id
        })
    }

    func newChapterCount(for id: CommunityLibraryEntry.ID) -> Int {
        snapshots[id]?.new.count ?? 0
    }

    func hasCatalogue(for id: CommunityLibraryEntry.ID) -> Bool { snapshots[id]?.hasCatalogue == true }

    func unreadCounts(for ids: [CommunityLibraryEntry.ID]) -> [CommunityLibraryEntry.ID: Int] {
        unreadCache.counts(for: ids, catalogue: catalogueRevision) {
            let completed = CommunityChapterProgress.completedChapters()
            var counts: [CommunityLibraryEntry.ID: Int] = [:]
            counts.reserveCapacity(ids.count)
            for id in ids {
                guard !unavailableWorks.contains(id), let catalogue = snapshots[id], let work = CommunityBackupReconciliation.WorkID(
                    sourceID: id.sourceID, mangaKey: id.mangaKey
                ) else { continue }
                counts[id] = catalogue.unreadCount(completed: completed[work] ?? [])
            }
            return counts
        }
    }

    func setOriginalUnavailable(_ unavailable: Bool, for id: CommunityLibraryEntry.ID) {
        guard unavailable != unavailableWorks.contains(id) else { return }
        if unavailable { unavailableWorks.insert(id) } else { unavailableWorks.remove(id) }
        // The hidden catalogue is still persisted, with all of its progress intact.
        catalogueRevision &+= 1
    }

    func readableChapterKeys(for id: CommunityLibraryEntry.ID) -> Set<String> {
        snapshots[id]?.readable ?? []
    }

    func syncedCatalogues(for ids: Set<CommunityLibraryEntry.ID>) -> [DAVShelf.Catalogue] {
        guard !loadFailed, !ids.isEmpty else { return [] }
        let ordered = ids.sorted(by: DAVShelf.ordered)
        var result: [DAVShelf.Catalogue] = []
        result.reserveCapacity(ordered.count)
        var totalChapters = 0
        for id in ordered {
            guard !unavailableWorks.contains(id),
                  let snapshot = snapshots[id],
                  let readable = snapshot.readable else { continue }
            let cleanKeys = readable.filter { !$0.isEmpty && $0.utf8.count <= 4096 }.sorted()
            guard totalChapters + cleanKeys.count <= DAVShelf.maxCatalogueChapters else { break }
            totalChapters += cleanKeys.count
            result.append(.init(work: id, chapters: cleanKeys, updatedAt: snapshot.catalogueUpdatedAt))
        }
        return result
    }

    func installSyncedCatalogues(_ catalogues: [DAVShelf.Catalogue], allowedWorks: Set<CommunityLibraryEntry.ID>) {
        guard !loadFailed else { return }
        var updated = snapshots
        var changed = false
        for item in catalogues where allowedWorks.contains(item.work) {
            let keys = Set(item.chapters.filter { !$0.isEmpty && $0.utf8.count <= 4096 })
            var snapshot = updated[item.work] ?? Snapshot(sourceID: item.work.sourceID, mangaKey: item.work.mangaKey)
            if snapshot.readable != keys || snapshot.catalogueUpdatedAt != item.updatedAt {
                snapshot.applySyncedCatalogue(keys: keys, updatedAt: item.updatedAt)
                updated[item.work] = snapshot
                changed = true
            }
            if unavailableWorks.remove(item.work) != nil {
                catalogueRevision &+= 1
            }
            backfillFailedAt[item.work] = nil
        }
        guard changed else { return }
        do {
            try save(updated)
        } catch {
            storageError = "保存同步章节目录失败：\(error.localizedDescription)"
        }
    }

    func recordMissingCatalogues(
        _ cataloguesByWork: [CommunityLibraryEntry.ID: Set<String>],
        allowedWorks: Set<CommunityLibraryEntry.ID>
    ) {
        guard !loadFailed, !cataloguesByWork.isEmpty else { return }
        var updated = snapshots
        var changed = false
        let now = Self.normalizedTimestamp()
        for (work, rawKeys) in cataloguesByWork where allowedWorks.contains(work) {
            guard updated[work]?.hasCatalogue != true else { continue }
            let keys = Set(rawKeys.filter { !$0.isEmpty && $0.utf8.count <= 4096 })
            guard !keys.isEmpty else { continue }
            var snapshot = updated[work] ?? Snapshot(sourceID: work.sourceID, mangaKey: work.mangaKey)
            snapshot.replaceCatalogue(with: keys, observedAt: now)
            updated[work] = snapshot
            catalogueTimes[work] = .now
            backfillFailedAt[work] = nil
            changed = true
        }
        guard changed else { return }
        do {
            try save(updated)
            notifyCataloguesChanged()
        } catch {
            storageError = "保存章节目录失败：\(error.localizedDescription)"
        }
    }

    func pauseBackgroundBackfill() {
        backfillTask?.cancel()
        backfillTask = nil
        backfillProgress = nil
        backfillNeedsRescan = false
    }

    func scheduleMissingCataloguesBackfill(
        in library: CommunityLibrary,
        sourceID: String? = nil,
        clearFailures: Bool = false
    ) {
        guard !loadFailed, library.loadError == nil, !library.entries.isEmpty else { return }
        if clearFailures {
            if let sourceID {
                backfillFailedAt = backfillFailedAt.filter { $0.key.sourceID != sourceID }
            } else {
                backfillFailedAt.removeAll()
            }
        }
        guard !isRefreshing, !WebDAVSync.shared.busy, WebDAVSync.shared.preview == nil else { return }
        if backfillTask != nil {
            backfillNeedsRescan = true
            return
        }
        guard !eligibleBackfillEntries(in: library).isEmpty else { return }

        backfillNeedsRescan = false
        backfillTask = Task(priority: .utility) { [weak self, weak library] in
            guard let self, let library else { return }
            defer {
                self.backfillTask = nil
                self.backfillProgress = nil
                self.backfillNeedsRescan = false
            }
            try? await Task.sleep(for: .milliseconds(500))
            guard !Task.isCancelled, !self.loadFailed, !self.isRefreshing,
                  !WebDAVSync.shared.busy, WebDAVSync.shared.preview == nil,
                  library.loadError == nil else { return }

            var sourceCache: [String: Result<LoadedCommunitySource, Error>] = [:]
            var lastRequest: [String: ContinuousClock.Instant] = [:]
            var savedAny = false
            var completed = 0

            while !Task.isCancelled {
                guard !self.loadFailed, !self.isRefreshing,
                      !WebDAVSync.shared.busy, WebDAVSync.shared.preview == nil,
                      library.loadError == nil else { return }
                let batch = self.eligibleBackfillEntries(in: library)
                guard !batch.isEmpty else { break }
                self.backfillNeedsRescan = false
                let total = completed + batch.count
                self.backfillProgress = (completed, total)

                for entry in batch {
                    guard !Task.isCancelled, !self.loadFailed, !self.isRefreshing,
                          !WebDAVSync.shared.busy, WebDAVSync.shared.preview == nil else { return }
                    guard library.contains(entry.id),
                          !self.hasCatalogue(for: entry.id),
                          CommunitySourceLoader.isAvailable(entry.sourceID) else {
                        completed += 1
                        self.backfillProgress = (completed, max(completed, total))
                        continue
                    }
                    if let previous = lastRequest[entry.sourceID] {
                        try? await Task.sleep(until: previous.advanced(by: .milliseconds(750)), clock: .continuous)
                    }
                    guard !Task.isCancelled, !self.isRefreshing,
                          !WebDAVSync.shared.busy, WebDAVSync.shared.preview == nil else { return }
                    do {
                        let loaded: LoadedCommunitySource
                        if let existing = sourceCache[entry.sourceID] {
                            loaded = try existing.get()
                        } else {
                            do {
                                guard CommunitySourceLoader.isInstalled(entry.sourceID) else {
                                    throw RefreshError.sourceNotInstalled
                                }
                                loaded = try await CommunitySourceLoader.openInstalled(entry.sourceID)
                                sourceCache[entry.sourceID] = .success(loaded)
                            } catch {
                                sourceCache[entry.sourceID] = .failure(error)
                                throw error
                            }
                        }
                        guard !Task.isCancelled else { return }
                        lastRequest[entry.sourceID] = .now
                        let result = try await CommunitySavedWorkLookup.load(
                            entry.manga, from: loaded, includeDetails: false
                        )
                        guard !Task.isCancelled, !self.isRefreshing,
                              !WebDAVSync.shared.busy, WebDAVSync.shared.preview == nil else { return }
                        self.setOriginalUnavailable(false, for: entry.id)
                        guard let chapters = result.chapters else { throw RefreshError.noChapterList }
                        let keys = Self.readableKeys(chapters)
                        let observedAt = ContinuousClock.now
                        if library.contains(entry.id) {
                            let didSave = self.commitSingleCatalogue(keys, for: entry.id, observedAt: observedAt)
                            if didSave { savedAny = true }
                            self.backfillFailedAt[entry.id] = nil
                        }
                    } catch {
                        guard !Task.isCancelled else { return }
                        if (error as? CommunitySavedWorkLookup.Failure) == .missingOriginal {
                            self.setOriginalUnavailable(true, for: entry.id)
                        }
                        self.backfillFailedAt[entry.id] = .now
                    }
                    completed += 1
                    let remaining = self.eligibleBackfillEntries(in: library).count
                    self.backfillProgress = (completed, completed + remaining)
                    if self.backfillNeedsRescan { break }
                }
                if !self.backfillNeedsRescan {
                    // One final check in case new entries or sources became available during the pass.
                    if self.eligibleBackfillEntries(in: library).isEmpty { break }
                }
            }

            if savedAny, !Task.isCancelled, !WebDAVSync.shared.busy, WebDAVSync.shared.preview == nil {
                self.notifyCataloguesChanged()
            }
        }
    }

    private func eligibleBackfillEntries(in library: CommunityLibrary) -> [CommunityLibraryEntry] {
        let now = ContinuousClock.now
        backfillFailedAt = backfillFailedAt.filter { now < $0.value.advanced(by: .seconds(300)) }
        var sourceOrder: [String] = []
        var buckets: [String: [CommunityLibraryEntry]] = [:]
        var available: [String: Bool] = [:]
        for entry in library.entries {
            guard !hasCatalogue(for: entry.id),
                  backfillFailedAt[entry.id] == nil else { continue }
            let isAvailable: Bool
            if let cached = available[entry.sourceID] {
                isAvailable = cached
            } else {
                isAvailable = CommunitySourceLoader.isAvailable(entry.sourceID)
                available[entry.sourceID] = isAvailable
            }
            guard isAvailable else { continue }
            if buckets[entry.sourceID] == nil { sourceOrder.append(entry.sourceID) }
            buckets[entry.sourceID, default: []].append(entry)
        }
        // Round-robin across sources so one slow or rate-limited source does not starve others.
        var ordered: [CommunityLibraryEntry] = []
        var cursors: [String: Int] = [:]
        var added = true
        while added {
            added = false
            for sourceID in sourceOrder {
                let cursor = cursors[sourceID, default: 0]
                guard let list = buckets[sourceID], cursor < list.count else { continue }
                ordered.append(list[cursor])
                cursors[sourceID] = cursor + 1
                added = true
            }
        }
        return ordered
    }

    @discardableResult
    private func commitSingleCatalogue(
        _ keys: Set<String>,
        for id: CommunityLibraryEntry.ID,
        observedAt: ContinuousClock.Instant
    ) -> Bool {
        guard !loadFailed else { return false }
        var snapshot = snapshots[id] ?? Snapshot(sourceID: id.sourceID, mangaKey: id.mangaKey)
        let preservesExisting = keys.isEmpty && (snapshot.readable?.isEmpty == false)
        guard !preservesExisting, catalogueTimes[id].map({ $0 <= observedAt }) ?? true else { return false }
        let previousReadable = snapshot.readable
        snapshot.replaceCatalogue(with: keys, observedAt: Self.normalizedTimestamp())
        catalogueTimes[id] = observedAt
        guard snapshots[id] != snapshot else { return false }
        var updated = snapshots
        updated[id] = snapshot
        do {
            try save(updated)
            return previousReadable != keys
        } catch {
            storageError = "保存章节目录失败：\(error.localizedDescription)"
            return false
        }
    }

    private func notifyCataloguesChanged() {
        NotificationCenter.default.post(name: Self.cataloguesDidChange, object: nil)
    }

    private static func normalizedTimestamp(_ date: Date = .now) -> Date {
        Date(timeIntervalSince1970: date.timeIntervalSince1970.rounded())
    }

    /// A later detail load may have refreshed readability after the check captured its new chapters.
    func latestReadableNewChapters(for id: CommunityLibraryEntry.ID) -> [AidokuMacRunner.Chapter] {
        guard !unavailableWorks.contains(id), let chapters = latestBatch.newChapters[id] else { return [] }
        let readable = readableChapterKeys(for: id)
        return chapters.filter { readable.contains($0.key) && !$0.locked }
    }

    /// Opening a saved title already fetches a catalogue. Remember it without setting the new-chapter baseline.
    func recordCatalogue(_ chapters: [AidokuMacRunner.Chapter], for id: CommunityLibraryEntry.ID) {
        guard !loadFailed else { return }
        let keys = Self.readableKeys(chapters)
        // Transient upstream throttling (e.g. CopyManga returning an empty chapter list) must not wipe a known non-empty catalogue.
        if keys.isEmpty, let existing = snapshots[id]?.readable, !existing.isEmpty {
            catalogueTimes[id] = .now
            return
        }
        var snapshot = snapshots[id] ?? Snapshot(sourceID: id.sourceID, mangaKey: id.mangaKey)
        let readableChanged = snapshot.readable != keys
        snapshot.replaceCatalogue(with: keys, observedAt: Self.normalizedTimestamp())
        do {
            if snapshots[id] != snapshot {
                var updated = snapshots
                updated[id] = snapshot
                try save(updated)
                if readableChanged { notifyCataloguesChanged() }
            }
            catalogueTimes[id] = .now
            backfillFailedAt[id] = nil
        } catch {
            storageError = "保存章节目录失败：\(error.localizedDescription)"
        }
    }

    func clearBadge(for id: CommunityLibraryEntry.ID) {
        guard !loadFailed, var snapshot = snapshots[id], !snapshot.new.isEmpty else { return }
        snapshot.clearBadge()
        var updated = snapshots
        updated[id] = snapshot
        do {
            try save(updated)
        } catch {
            storageError = "清除新章提示失败：\(error.localizedDescription)"
        }
    }

    func scheduleStartupCheck(in library: CommunityLibrary) {
        // The model outlives individual windows and screens; opening a new one is not a new launch.
        guard !didConsiderStartupCheck else { return }
        didConsiderStartupCheck = true
        guard CommunityLibraryStartupCheck.isEnabled, library.loadError == nil, !library.entries.isEmpty else { return }
        startupTask = Task(priority: .utility) { [weak self] in
            guard let self else { return }
            defer { self.startupTask = nil }
            do {
                try await Task.sleep(for: .seconds(2))
                guard self.canRefresh, !library.entries.isEmpty, CommunityLibraryStartupCheck.isEnabled,
                      try await CommunityLibraryStartupCheck.claimToday() else { return }
                try Task.checkCancellation()
                guard CommunityLibraryStartupCheck.isEnabled else { return }
                await self.refresh(library.entries, library: library, purpose: .startup)
            } catch is CancellationError {
                // Turning the preference off or starting a manual check cancels a pending start.
            } catch {
                guard !Task.isCancelled, self.canRefresh else { return }
                self.storageError = "无法记录启动检查时间。本次未自动检查，仍可手动检查。"
            }
        }
    }

    func cancelStartupCheck() { startupTask?.cancel() }

    func refresh(_ library: CommunityLibrary) async {
        guard canRefresh, !library.entries.isEmpty else { return }
        cancelStartupCheck()
        let entries = library.entries
        if await refresh(entries, library: library, purpose: .newChapters) != nil {
            automation.didCheckManually(entries.map(\.id), failures: chapterCheckFailures.map(\.id), retry: false, library: library, updates: self)
        }
    }

    func retryFailedChapterChecks(in library: CommunityLibrary) async {
        let targets = latestBatch.check.retryTargets(in: library.entries, id: \.id)
        if await refresh(targets, library: library, purpose: .retryNewChapters) != nil {
            automation.didCheckManually(targets.map(\.id), failures: chapterCheckFailures.map(\.id), retry: true, library: library, updates: self)
        }
    }

    func fillMissingCatalogues(in library: CommunityLibrary) async {
        // This is explicit and deliberately leaves new-chapter badge baselines alone.
        backfillFailedAt.removeAll()
        await refresh(library.entries.filter { !hasCatalogue(for: $0.id) || unavailableWorks.contains($0.id) },
                      library: library, purpose: .missingCatalogues)
    }

    func scheduledCheck(_ entries: [CommunityLibraryEntry], library: CommunityLibrary, batch: UUID,
                        deadline: ContinuousClock.Instant?) async -> Int? {
        await refresh(entries, library: library, purpose: .scheduled, batch: batch, deadline: deadline)
    }

    @discardableResult
    private func refresh(_ entries: [CommunityLibraryEntry], library: CommunityLibrary, purpose: RefreshPurpose,
                         batch: UUID = UUID(), deadline: ContinuousClock.Instant? = nil) async -> Int? {
        guard !Task.isCancelled, canRefresh, !entries.isEmpty else { return nil }
        pauseBackgroundBackfill()
        activityTitle = purpose.activityTitle
        if purpose == .missingCatalogues { catalogueFailures = [] }
        summary = nil
        coverSaveError = nil
        storageError = nil
        defer { activityTitle = nil }

        var sourceCache: [String: Result<LoadedCommunitySource, Error>] = [:]
        var observations: [CatalogueObservation] = []
        var covers: [CommunityLibraryEntry.ID: CommunityWorkRecovery.CoverCandidate] = [:]
        var failures: [ChapterCheck.Failure] = []

        // Request chapters sequentially and reuse each source for this refresh.
        var visited = Set<CommunityLibraryEntry.ID>()
        var lastRequest: [String: ContinuousClock.Instant] = [:]
        for entry in entries {
            if !visited.isEmpty, let deadline, .now >= deadline { break }
            guard visited.insert(entry.id).inserted else { continue }
            // Keep the scheduler cursor aligned with the original batch, even for disabled entries.
            if purpose.automatic, let previous = lastRequest[entry.sourceID], CommunitySourcePolicy.isEnabled(entry.sourceID) {
                try? await Task.sleep(until: previous.advanced(by: .milliseconds(750)), clock: .continuous)
            }
            guard !Task.isCancelled else { return nil }
            guard CommunitySourcePolicy.isEnabled(entry.sourceID) else { continue }
            do {
                let loaded: LoadedCommunitySource
                if let existing = sourceCache[entry.sourceID] {
                    loaded = try existing.get()
                } else {
                    do {
                        guard CommunitySourceLoader.isInstalled(entry.sourceID) else {
                            throw RefreshError.sourceNotInstalled
                        }
                        loaded = try await CommunitySourceLoader.openInstalled(entry.sourceID)
                        sourceCache[entry.sourceID] = .success(loaded)
                    } catch {
                        sourceCache[entry.sourceID] = .failure(error)
                        throw error
                    }
                }

                guard !Task.isCancelled else { return nil }
                lastRequest[entry.sourceID] = .now
                let result = try await CommunitySavedWorkLookup.load(
                    entry.manga, from: loaded,
                    includeDetails: !purpose.automatic && CommunityImageURL.coverAddress(entry.cover) == nil
                )
                guard !Task.isCancelled else { return nil }
                setOriginalUnavailable(false, for: entry.id)
                if !purpose.automatic, let cover = result.coverCandidate { covers[entry.id] = cover }
                guard let chapters = result.chapters else { throw RefreshError.noChapterList }
                let keys = Self.readableKeys(chapters)
                let observedAt = ContinuousClock.now
                var possible: [AidokuMacRunner.Chapter] = []
                if purpose.checksNewChapters, let known = snapshots[entry.id]?.known {
                    var additions = keys.subtracting(known)
                    if !additions.isEmpty {
                        possible = chapters.reversed().filter { !$0.locked && additions.remove($0.key) != nil }
                    }
                }
                if !purpose.checksNewChapters, library.contains(entry.id) {
                    _ = commitSingleCatalogue(keys, for: entry.id, observedAt: observedAt)
                    backfillFailedAt[entry.id] = nil
                }
                observations.append(.init(entry: entry, keys: keys, observedAt: observedAt, possibleNewChapters: possible))
            } catch {
                guard !Task.isCancelled else { return nil }
                if (error as? CommunitySavedWorkLookup.Failure) == .missingOriginal {
                    setOriginalUnavailable(true, for: entry.id)
                }
                failures.append(failure(for: entry, message: error.localizedDescription))
            }
        }

        guard !Task.isCancelled else { return nil }
        let savedIDs = Set(library.entries.map(\.id))
        if purpose == .scheduled && latestBatch.id == batch {
            failures += chapterCheckFailures.filter { savedIDs.contains($0.id) && !visited.contains($0.id) }
        } else if purpose == .scheduled || purpose == .startup || purpose == .newChapters {
            latestBatch = LatestBatch(id: batch)
        }
        observations.removeAll { !savedIDs.contains($0.entry.id) }
        failures.removeAll { !savedIDs.contains($0.id) }
        var coverNote: String?
        do {
            let repaired = try library.repairMissingCovers(covers)
            if repaired > 0 { coverNote = "已补齐 \(repaired) 本作品的封面。" }
        } catch {
            coverSaveError = "未能保存补齐的封面，原收藏没有改动。"
        }
        guard !observations.isEmpty else {
            finishAttempt([], failures: failures, purpose: purpose, coverNote: coverNote)
            return visited.count
        }

        var updated = snapshots
        var checked: [ChapterCheck.Observation] = []
        var newChapters: [CommunityLibraryEntry.ID: [AidokuMacRunner.Chapter]] = [:]
        var times = catalogueTimes
        let timestamp = Self.normalizedTimestamp()
        for observation in observations {
            let id = observation.entry.id
            var snapshot = updated[id] ?? Snapshot(sourceID: id.sourceID, mangaKey: id.mangaKey)
            let preservesExistingCatalogue = observation.keys.isEmpty && (snapshot.readable?.isEmpty == false)
            if purpose.checksNewChapters {
                if preservesExistingCatalogue {
                    checked.append(.init(work: id, change: .checked(newKeys: [])))
                } else {
                    let change = snapshot.updateBadgeBaseline(with: observation.keys)
                    checked.append(.init(work: id, change: change))
                    if case .checked(let keys) = change, !keys.isEmpty {
                        newChapters[id] = observation.possibleNewChapters.filter { keys.contains($0.key) }
                    }
                }
            }
            // A detail opened during a long refresh might already have supplied a newer catalogue.
            if !preservesExistingCatalogue, times[id].map({ $0 <= observation.observedAt }) ?? true {
                snapshot.replaceCatalogue(with: observation.keys, observedAt: timestamp)
                times[id] = observation.observedAt
            }
            updated[id] = snapshot
        }

        do {
            let cataloguesChanged = updated.contains { id, snapshot in snapshots[id]?.readable != snapshot.readable }
            if updated != snapshots { try save(updated) }
            catalogueTimes = times
            if cataloguesChanged || (!purpose.checksNewChapters && !observations.isEmpty) {
                notifyCataloguesChanged()
            }
            if purpose.checksNewChapters {
                finishAttempt(checked, newChapters: newChapters, failures: failures, purpose: purpose, coverNote: coverNote)
                if purpose.automatic && !newChapters.isEmpty {
                    // Only this committed delta, never the merged receipt or the cumulative badges.
                    await automation.notify(works: newChapters.count, chapters: newChapters.values.reduce(0) { $0 + $1.count })
                }
            } else {
                catalogueFailures = failures
                summary = ["已获取 \(observations.count) 本作品的章节目录。", coverNote].compactMap { $0 }.joined(separator: " ")
            }
        } catch {
            storageError = "\(purpose.saveFailureTitle)：\(error.localizedDescription)"
            // Treat a good response that could not be committed as pending as well.
            failures += observations.map { failure(for: $0.entry, message: "无法保存检查结果，可重试。") }
            finishAttempt([], failures: failures, purpose: purpose, coverNote: coverNote)
        }
        return visited.count
    }

    private func finishAttempt(
        _ checked: [ChapterCheck.Observation], newChapters: [CommunityLibraryEntry.ID: [AidokuMacRunner.Chapter]] = [:],
        failures: [ChapterCheck.Failure], purpose: RefreshPurpose, coverNote: String?
    ) {
        guard purpose.checksNewChapters else {
            catalogueFailures = failures
            summary = ["暂未获取到章节目录。", coverNote].compactMap { $0 }.joined(separator: " ")
            return
        }

        var merged = latestBatch
        for (id, chapters) in newChapters where !merged.check.report.didCheck(id) {
            merged.newChapters[id] = chapters
        }
        merged.check.finishAttempt(checked, failures: failures)
        latestBatch = merged
        let report = merged.check.report
        var notes: [String] = []
        if report.chapterCount > 0 {
            notes.append("本次发现 \(report.newChaptersByWork.count) 本作品有 \(report.chapterCount) 话新章。")
        } else if report.comparedExisting {
            notes.append("已成功检查的作品没有发现新章节。")
        }
        if report.baselineCount > 0 {
            notes.append("已记录 \(report.baselineCount) 本作品的现有章节，供下次比较。")
        }
        if checked.isEmpty {
            notes.append(purpose == .retryNewChapters ? "这次重试没有成功检查的作品。" : "没有成功检查的章节目录。")
        }
        if let coverNote { notes.append(coverNote) }
        summary = (purpose.automatic ? "自动检查：" : "") + notes.joined(separator: " ")
    }

    private func failure(for entry: CommunityLibraryEntry, message: String) -> ChapterCheck.Failure {
        .init(id: entry.id, message: "\(entry.title)（\(entry.sourceName)）：\(message)")
    }

    private static func readableKeys(_ chapters: [AidokuMacRunner.Chapter]) -> Set<String> {
        Snapshot.readableKeys(from: chapters.map { (key: $0.key, locked: $0.locked) })
    }

    private func save(_ updated: [CommunityLibraryEntry.ID: Snapshot]) throws {
        let file = try Self.fileURL()
        try FileManager.default.createDirectory(
            at: file.deletingLastPathComponent(),
            withIntermediateDirectories: true
        )
        let data = try JSONEncoder().encode(Array(updated.values))
        try data.write(to: file, options: .atomic)
        let changedCatalogue = updated.contains { id, snapshot in snapshots[id]?.readable != snapshot.readable }
        snapshots = updated
        if changedCatalogue { catalogueRevision &+= 1 }
        storageError = nil
    }

    private static func fileURL() throws -> URL {
        try CommunityMacStorage.root()
        .appendingPathComponent("CommunityLibraryUpdates.json", isDirectory: false)
    }
}
