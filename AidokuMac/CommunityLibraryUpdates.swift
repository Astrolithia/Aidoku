import AidokuRunner
import Combine
import Foundation

@MainActor
final class CommunityLibraryUpdates: ObservableObject {
    private struct Snapshot: Codable, Equatable {
        let sourceID: String
        let mangaKey: String
        var known: Set<String>
        var new: Set<String>

        var id: CommunityLibraryEntry.ID {
            .init(sourceID: sourceID, mangaKey: mangaKey)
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
    @Published private(set) var isRefreshing = false
    @Published private(set) var summary: String?
    @Published private(set) var failures: [String] = []
    @Published private(set) var storageError: String?
    private var loadFailed = false

    init() {
        do {
            let file = try Self.fileURL()
            let data = try Data(contentsOf: file)
            let items = try JSONDecoder().decode([Snapshot].self, from: data)
            snapshots = Dictionary(items.map { ($0.id, $0) }, uniquingKeysWith: { _, last in last })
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

    func clearBadge(for id: CommunityLibraryEntry.ID) {
        guard !loadFailed, var snapshot = snapshots[id], !snapshot.new.isEmpty else { return }
        snapshot.new.removeAll()
        var updated = snapshots
        updated[id] = snapshot
        do {
            try save(updated)
        } catch {
            storageError = "清除新章提示失败：\(error.localizedDescription)"
        }
    }

    func refresh(_ entries: [CommunityLibraryEntry]) async {
        guard !isRefreshing, !loadFailed, !entries.isEmpty else { return }
        isRefreshing = true
        summary = nil
        failures = []
        storageError = nil
        defer { isRefreshing = false }

        var sourceCache: [String: Result<LoadedCommunitySource, Error>] = [:]
        var observations: [(CommunityLibraryEntry, Set<String>)] = []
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

                let result = try await loaded.source.getMangaUpdate(
                    manga: entry.manga,
                    needsDetails: false,
                    needsChapters: true
                )
                guard let chapters = result.chapters else { throw RefreshError.noChapterList }
                let readable = Set(chapters.lazy.filter { !$0.locked }.map(\.key))
                observations.append((entry, readable))
            } catch {
                errors.append("\(entry.title)（\(entry.sourceName)）：\(error.localizedDescription)")
            }
        }

        guard !Task.isCancelled else { return }
        failures = errors
        guard !observations.isEmpty else {
            summary = "没有成功检查的漫画。"
            return
        }

        var updated = snapshots
        var baselines = 0
        var titlesWithUpdates = 0
        var detected = 0
        for (entry, readable) in observations {
            if var snapshot = updated[entry.id] {
                let added = readable.subtracting(snapshot.known)
                snapshot.known.formUnion(readable)
                snapshot.new.formIntersection(readable)
                snapshot.new.formUnion(added)
                updated[entry.id] = snapshot

                if !added.isEmpty {
                    titlesWithUpdates += 1
                    detected += added.count
                }
            } else {
                updated[entry.id] = Snapshot(
                    sourceID: entry.sourceID,
                    mangaKey: entry.mangaKey,
                    known: readable,
                    new: []
                )
                baselines += 1
            }
        }

        do {
            if updated != snapshots { try save(updated) }
            var notes: [String] = []
            if detected > 0 {
                notes.append("\(titlesWithUpdates) 本漫画有 \(detected) 话新章。")
            } else if observations.count > baselines {
                notes.append("没有发现新章节。")
            }
            if baselines > 0 {
                notes.append("已记录 \(baselines) 本漫画的现有章节，供下次比较。")
            }
            summary = notes.joined(separator: " ")
        } catch {
            storageError = "保存新章记录失败：\(error.localizedDescription)"
        }
    }

    private func save(_ updated: [CommunityLibraryEntry.ID: Snapshot]) throws {
        let file = try Self.fileURL()
        try FileManager.default.createDirectory(
            at: file.deletingLastPathComponent(),
            withIntermediateDirectories: true
        )
        let data = try JSONEncoder().encode(Array(updated.values))
        try data.write(to: file, options: .atomic)
        snapshots = updated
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
