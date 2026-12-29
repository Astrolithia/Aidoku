import AidokuMacRunner
import Foundation

/// Fetch only the saved source and manga key. Empty catalogues and missing covers are not proof of removal.
@MainActor
enum CommunitySavedWorkLookup {
    struct Result {
        let details: AidokuMacRunner.Manga?
        let chapters: [AidokuMacRunner.Chapter]?

        var coverCandidate: CommunityWorkRecovery.CoverCandidate? {
            guard let details, let cover = details.cover else { return nil }
            return .init(work: .init(sourceID: details.sourceKey, mangaKey: details.key), address: cover)
        }
    }

    enum Failure: LocalizedError, Equatable {
        case missingOriginal, temporary, differentWork

        var errorDescription: String? {
            switch self {
            case .missingOriginal: "图源已找不到原作品。"
            case .temporary: "暂时无法从图源获取作品，请稍后重试。"
            case .differentWork: "图源返回了不同的作品 ID，未更新原收藏。"
            }
        }
    }

    static func load(_ manga: AidokuMacRunner.Manga, from loaded: LoadedCommunitySource, includeDetails: Bool) async throws -> Result {
        var details: AidokuMacRunner.Manga?
        if includeDetails {
            details = try await update(manga, from: loaded, details: true, chapters: true)
            if let chapters = details?.chapters { return Result(details: details, chapters: chapters) }
        }

        let chapters = try await update(manga, from: loaded, details: false, chapters: true)?.chapters
        let emptyZeroCatalogue = loaded.source.key == CommunityWorkRecovery.zeroSourceID && chapters?.isEmpty == true
        if details == nil, (emptyZeroCatalogue || (includeDetails && chapters == nil)) {
            details = try await update(manga, from: loaded, details: true, chapters: false)
        }
        // Zero's chapters-only fetch can decode a missing-ID page as []. Confirm the work before trusting it.
        if (emptyZeroCatalogue && details == nil) || (chapters == nil && details == nil) { throw Failure.temporary }
        return Result(details: details, chapters: chapters)
    }

    private static func update(
        _ manga: AidokuMacRunner.Manga, from loaded: LoadedCommunitySource, details: Bool, chapters: Bool
    ) async throws -> AidokuMacRunner.Manga? {
        let value: AidokuMacRunner.Manga
        do {
            value = try await loaded.source.getMangaUpdate(manga: manga, needsDetails: details, needsChapters: chapters)
        } catch {
            try Task.checkCancellation()
            if details, await isConfirmedMissing(manga, from: loaded) { throw Failure.missingOriginal }
            try Task.checkCancellation()
            return nil
        }
        try Task.checkCancellation()
        let isPartial = value.key.isEmpty && loaded.source.key != CommunityWorkRecovery.zeroSourceID
        guard value.sourceKey == loaded.source.key, value.key == manga.key || isPartial else { throw Failure.differentWork }
        var resolved = value
        if details, CommunityImageURL.coverAddress(resolved.cover) == nil,
           let recovered = loaded.recoveredCover(for: resolved) {
            resolved.cover = recovered
        }
        return resolved
    }

    private static func isConfirmedMissing(_ manga: AidokuMacRunner.Manga, from loaded: LoadedCommunitySource) async -> Bool {
        let id = CommunityWorkRecovery.ID(sourceID: loaded.source.key, mangaKey: manga.key)
        guard let url = CommunityWorkRecovery.diagnosticURL(for: id) else { return false }
        var request = URLRequest(url: url, cachePolicy: .reloadIgnoringLocalCacheData, timeoutInterval: 8)
        request.setValue(CommunityWorkRecovery.zeroUserAgent, forHTTPHeaderField: "User-Agent")
        guard let (data, response) = try? await loaded.session.data(for: request), let http = response as? HTTPURLResponse,
              !Task.isCancelled else { return false }
        return CommunityWorkRecovery.confirmsMissing(id, finalURL: http.url, status: http.statusCode, data: data)
    }
}
