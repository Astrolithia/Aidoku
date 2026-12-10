import AidokuMacRunner
import Combine
import Foundation

@MainActor
final class CommunityLibraryUpdates: ObservableObject {
    private typealias Snapshot = CommunityLibraryChapterSnapshot

    private enum RefreshPurpose: Equatable {
        case newChapters, missingCatalogues

        var activityTitle: String {
            switch self {
            case .newChapters: "正在检查新章…"
            case .missingCatalogues: "正在补齐章节目录…"
            }
        }

        var saveFailureTitle: String {
            switch self {
            case .newChapters: "保存新章记录失败"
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

    @Published private var snapshots: [CommunityLibraryEntry.ID: Snapshot] = [:]
    @Published private(set) var catalogueRevision = 0
    // Session-only evidence; recheck after relaunch instead of treating removal as permanent.
    @Published private(set) var unavailableWorks: Set<CommunityLibraryEntry.ID> = []
    @Published private(set) var activityTitle: String?
    var isRefreshing: Bool { activityTitle != nil }
    var canRefresh: Bool { !loadFailed && !isRefreshing }
    @Published private(set) var summary: String?
    // Not restored from the cumulative badge store. An empty successful check is different from a failed check.
    @Published private(set) var latestChapterCheck: CommunityLibraryUpdateReport<CommunityLibraryEntry.ID>?
    @Published private(set) var failures: [String] = []
    @Published private(set) var storageError: String?
    private var loadFailed = false
    private var catalogueTimes: [CommunityLibraryEntry.ID: ContinuousClock.Instant] = [:]

    init() {
        do {
            let file = try Self.fileURL()
            let data = try Data(contentsOf: file)
            let items = try JSONDecoder().decode([Snapshot].self, from: data)
            snapshots = Dictionary(items.map { item in
                (CommunityLibraryEntry.ID(sourceID: item.sourceID, mangaKey: item.mangaKey), item)
            }, uniquingKeysWith: { _, last in last })
        } catch let error as CocoaError where error.code == .fileReadNoSuchFile {
            // The first successful check establishes the baseline.
        } catch {
            loadFailed = true
            storageError = "读取新章记录失败：\(error.localizedDescription)"
        }
    }

    func newChapterCount(for id: CommunityLibraryEntry.ID) -> Int {
        snapshots[id]?.new.count ?? 0
    }

    func hasCatalogue(for id: CommunityLibraryEntry.ID) -> Bool { snapshots[id]?.hasCatalogue == true }

    func unreadCounts(for ids: [CommunityLibraryEntry.ID]) -> [CommunityLibraryEntry.ID: Int] {
        let completed = CommunityChapterProgress.completedChapters()
        var counts: [CommunityLibraryEntry.ID: Int] = [:]
        for id in ids {
            guard !unavailableWorks.contains(id), let catalogue = snapshots[id], let work = CommunityBackupReconciliation.WorkID(
                sourceID: id.sourceID, mangaKey: id.mangaKey
            ) else { continue }
            counts[id] = catalogue.unreadCount(completed: completed[work] ?? [])
        }
        return counts
    }

    func setOriginalUnavailable(_ unavailable: Bool, for id: CommunityLibraryEntry.ID) {
        guard unavailable != unavailableWorks.contains(id) else { return }
        if unavailable { unavailableWorks.insert(id) } else { unavailableWorks.remove(id) }
        // The hidden catalogue is still persisted, with all of its progress intact.
        catalogueRevision &+= 1
    }

    /// Opening a saved title already fetches a catalogue. Remember it without setting the new-chapter baseline.
    func recordCatalogue(_ chapters: [AidokuMacRunner.Chapter], for id: CommunityLibraryEntry.ID) {
        guard !loadFailed else { return }
        var snapshot = snapshots[id] ?? Snapshot(sourceID: id.sourceID, mangaKey: id.mangaKey)
        snapshot.replaceCatalogue(with: Self.readableKeys(chapters))
        do {
            if snapshots[id] != snapshot {
                var updated = snapshots
                updated[id] = snapshot
                try save(updated)
            }
            catalogueTimes[id] = .now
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

    func refresh(_ library: CommunityLibrary) async {
        await refresh(library.entries, library: library, purpose: .newChapters)
    }

    func fillMissingCatalogues(in library: CommunityLibrary) async {
        // This is explicit and deliberately leaves new-chapter badge baselines alone.
        await refresh(library.entries.filter { !hasCatalogue(for: $0.id) || unavailableWorks.contains($0.id) },
                      library: library, purpose: .missingCatalogues)
    }

    private func refresh(_ entries: [CommunityLibraryEntry], library: CommunityLibrary, purpose: RefreshPurpose) async {
        guard canRefresh, !entries.isEmpty else { return }
        activityTitle = purpose.activityTitle
        if purpose == .newChapters { latestChapterCheck = nil }
        summary = nil
        failures = []
        storageError = nil
        defer { activityTitle = nil }

        var sourceCache: [String: Result<LoadedCommunitySource, Error>] = [:]
        var observations: [(entry: CommunityLibraryEntry, keys: Set<String>, observedAt: ContinuousClock.Instant)] = []
        var covers: [CommunityLibraryEntry.ID: CommunityWorkRecovery.CoverCandidate] = [:]
        var errors: [String] = []

        // Request chapters sequentially and reuse each source for this refresh.
        for entry in entries {
            guard !Task.isCancelled else { return }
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

                let result = try await CommunitySavedWorkLookup.load(
                    entry.manga, from: loaded, includeDetails: CommunityImageURL.coverAddress(entry.cover) == nil
                )
                guard !Task.isCancelled else { return }
                setOriginalUnavailable(false, for: entry.id)
                if let cover = result.coverCandidate { covers[entry.id] = cover }
                guard let chapters = result.chapters else { throw RefreshError.noChapterList }
                observations.append((entry, Self.readableKeys(chapters), .now))
            } catch {
                guard !Task.isCancelled else { return }
                if (error as? CommunitySavedWorkLookup.Failure) == .missingOriginal {
                    setOriginalUnavailable(true, for: entry.id)
                }
                errors.append("\(entry.title)（\(entry.sourceName)）：\(error.localizedDescription)")
            }
        }

        guard !Task.isCancelled else { return }
        var coverNote: String?
        do {
            let repaired = try library.repairMissingCovers(covers)
            if repaired > 0 { coverNote = "已补齐 \(repaired) 本作品的封面。" }
        } catch {
            errors.append("未能保存补齐的封面，原收藏没有改动。")
        }
        failures = errors
        guard !observations.isEmpty else {
            let message = purpose == .newChapters ? "没有成功检查的章节目录。" : "暂未获取到章节目录。"
            summary = [message, coverNote].compactMap { $0 }.joined(separator: " ")
            return
        }

        var updated = snapshots
        var report = CommunityLibraryUpdateReport<CommunityLibraryEntry.ID>()
        var times = catalogueTimes
        for (entry, keys, observedAt) in observations {
            let id = entry.id
            var snapshot = updated[id] ?? Snapshot(sourceID: entry.sourceID, mangaKey: entry.mangaKey)
            if purpose == .newChapters {
                report.record(snapshot.updateBadgeBaseline(with: keys), for: id)
            }
            // A detail opened during a long refresh might already have supplied a newer catalogue.
            if times[id].map({ $0 <= observedAt }) ?? true {
                snapshot.replaceCatalogue(with: keys)
                times[id] = observedAt
            }
            updated[id] = snapshot
        }

        do {
            if updated != snapshots { try save(updated) }
            catalogueTimes = times
            if purpose == .missingCatalogues {
                summary = ["已获取 \(observations.count) 本作品的章节目录。", coverNote].compactMap { $0 }.joined(separator: " ")
                return
            }
            latestChapterCheck = report
            var notes: [String] = []
            if report.chapterCount > 0 {
                notes.append("本次发现 \(report.newChaptersByWork.count) 本作品有 \(report.chapterCount) 话新章。")
            } else if report.comparedExisting {
                notes.append("本次没有发现新章节。")
            }
            if report.baselineCount > 0 {
                notes.append("已记录 \(report.baselineCount) 本作品的现有章节，供下次比较。")
            }
            if let coverNote { notes.append(coverNote) }
            summary = notes.joined(separator: " ")
        } catch {
            storageError = "\(purpose.saveFailureTitle)：\(error.localizedDescription)"
        }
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
        try FileManager.default.url(
            for: .applicationSupportDirectory,
            in: .userDomainMask,
            appropriateFor: nil,
            create: true
        )
        .appendingPathComponent("AidokuMac", isDirectory: true)
        .appendingPathComponent("CommunityLibraryUpdates.json", isDirectory: false)
    }
}
