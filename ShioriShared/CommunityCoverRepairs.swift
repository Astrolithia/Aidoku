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
    func prepareShelf(library: CommunityLibrary, overrides: CommunityCoverOverrides, installedSource: String?) {
        if let installedSource {
            failedAt = failedAt.filter { $0.key.sourceID != installedSource }
        }
        var available: [String: Bool] = [:]
        for entry in library.entries {
            guard pendingShelf.count < 24 else { break }
            guard installedSource == nil || entry.sourceID == installedSource,
                  CommunityImageURL.coverAddress(entry.cover) == nil,
                  overrides.customURL(for: entry.id) == nil,
                  !pendingShelf.contains(entry.id) else { continue }
            let installed = available[entry.sourceID] ?? CommunitySourceLoader.isAvailable(entry.sourceID)
            available[entry.sourceID] = installed
            if installed { pendingShelf.append(entry.id) }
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
                      ), let address = loaded.recoveredCover(for: details) else {
                    failedAt[id] = .now
                    continue
                }
                // Never adopt a different edition, overwrite a manual edit, or
                // resurrect an item removed while its source was responding.
                guard missing(id, in: library, overrides: overrides) != nil,
                      CommunitySourceLoader.isAvailable(id.sourceID) else { continue }
                let candidate = CommunityWorkRecovery.CoverCandidate(
                    work: .init(sourceID: details.sourceKey, mangaKey: details.key), address: address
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
