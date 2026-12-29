import AidokuMacRunner
import Foundation

/// One queue per library, shared by the shelf, history and all open windows.
/// A row can withdraw its request without cancelling another row's lookup.
@MainActor
final class CommunityCoverRepairs {
    typealias ID = CommunityLibraryEntry.ID
    private var waiting: [UUID: ID] = [:]
    private var pendingShelf: [ID] = []
    private(set) var worker: Task<Void, Never>?
    private var failedAt: [ID: Date] = [:]

    func withdraw(_ row: UUID) {
        waiting[row] = nil
    }

    func request(_ id: ID, row: UUID, library: CommunityLibrary, overrides: CommunityCoverOverrides) {
        waiting[row] = id
        startWorker(library: library, overrides: overrides)
    }

    /// Sync often finishes in Settings, with no live shelf rows. Prepare at most
    /// one screenful independently of their lifetime; visible rows always win.
    func prepareShelf(
        library: CommunityLibrary,
        overrides: CommunityCoverOverrides,
        installedSource: String?,
        clearFailures: Bool = false
    ) {
        if clearFailures {
            failedAt.removeAll()
        } else if let installedSource {
            failedAt = failedAt.filter { $0.key.sourceID != installedSource }
        }
        var available: [String: Bool] = [:]
        func isSourceAvailable(_ sourceID: String) -> Bool {
            if let cached = available[sourceID] { return cached }
            let ok = CommunitySourceLoader.isAvailable(sourceID)
            available[sourceID] = ok
            return ok
        }

        if let installedSource {
            guard isSourceAvailable(installedSource) else { return }
            var queuedForSource = pendingShelf.reduce(into: 0) { count, id in
                if id.sourceID == installedSource { count += 1 }
            }
            for entry in library.entries {
                guard queuedForSource < 24 else { break }
                guard entry.sourceID == installedSource,
                      CommunityImageURL.coverAddress(entry.cover) == nil,
                      overrides.customURL(for: entry.id) == nil,
                      !pendingShelf.contains(entry.id) else { continue }
                pendingShelf.append(entry.id)
                queuedForSource += 1
            }
        } else {
            // Distribute the background prefetch budget round-robin across sources so a single
            // large source cannot starve all other synced sources.
            var sourceOrder: [String] = []
            var buckets: [String: [ID]] = [:]
            for entry in library.entries {
                guard CommunityImageURL.coverAddress(entry.cover) == nil,
                      overrides.customURL(for: entry.id) == nil,
                      !pendingShelf.contains(entry.id),
                      isSourceAvailable(entry.sourceID) else { continue }
                if buckets[entry.sourceID] == nil { sourceOrder.append(entry.sourceID) }
                buckets[entry.sourceID, default: []].append(entry.id)
            }
            var cursors: [String: Int] = [:]
            var added = true
            while pendingShelf.count < 24 && added {
                added = false
                for sourceID in sourceOrder {
                    guard pendingShelf.count < 24 else { break }
                    let cursor = cursors[sourceID, default: 0]
                    guard let list = buckets[sourceID], cursor < list.count else { continue }
                    pendingShelf.append(list[cursor])
                    cursors[sourceID] = cursor + 1
                    added = true
                }
            }
        }
        if !pendingShelf.isEmpty { startWorker(library: library, overrides: overrides) }
    }

    private func startWorker(library: CommunityLibrary, overrides: CommunityCoverOverrides) {
        guard worker == nil else { return }
        worker = Task {
            defer { worker = nil }
            // Reuse the interpreter for adjacent works, but don't retain a session
            // between batches (the source can be uninstalled or reconfigured).
            var loaded: LoadedCommunitySource?
            failedAt = failedAt.filter { (0..<30).contains(Date.now.timeIntervalSince($0.value)) }
            while let id = waiting.first?.value ?? pendingShelf.first {
                waiting = waiting.filter { $0.value != id }
                pendingShelf.removeAll { $0 == id }
                if let failure = failedAt[id], (0..<30).contains(Date.now.timeIntervalSince(failure)) { continue }
                guard let entry = missing(id, in: library, overrides: overrides),
                      CommunitySourceLoader.isAvailable(id.sourceID) else { continue }
                if loaded?.source.key != id.sourceID {
                    loaded = try? await CommunitySourceLoader.openInstalled(id.sourceID)
                }
                guard let loaded, loaded.source.key == id.sourceID,
                      let details = try? await loaded.source.getMangaUpdate(
                        manga: entry.manga, needsDetails: true, needsChapters: false
                      ) else {
                    failedAt[id] = .now
                    continue
                }
                let resolvedKey = (details.key.isEmpty && loaded.source.key != CommunityWorkRecovery.zeroSourceID)
                    ? entry.mangaKey
                    : details.key
                let resolved = details.key == resolvedKey
                    ? details
                    : AidokuMacRunner.Manga(
                        sourceKey: details.sourceKey,
                        key: resolvedKey,
                        title: details.title,
                        cover: details.cover,
                        url: details.url,
                        viewer: details.viewer
                    )
                guard let address = loaded.recoveredCover(for: resolved) else {
                    failedAt[id] = .now
                    continue
                }
                // Never adopt a different edition, overwrite a manual edit, or
                // resurrect an item removed while its source was responding.
                guard missing(id, in: library, overrides: overrides) != nil,
                      CommunitySourceLoader.isAvailable(id.sourceID) else { continue }
                let candidate = CommunityWorkRecovery.CoverCandidate(
                    work: .init(sourceID: resolved.sourceKey, mangaKey: resolved.key), address: address
                )
                if (try? library.repairMissingCovers([id: candidate])) != 1 { failedAt[id] = .now }
            }
        }
    }

    private func missing(_ id: ID, in library: CommunityLibrary, overrides: CommunityCoverOverrides) -> CommunityLibraryEntry? {
        guard library.loadError == nil, let entry = library.entries.first(where: { $0.id == id }),
              CommunityImageURL.coverAddress(entry.cover) == nil, overrides.customURL(for: id) == nil else { return nil }
        return entry
    }
}
