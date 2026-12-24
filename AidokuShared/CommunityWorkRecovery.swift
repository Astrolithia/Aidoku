import Foundation

/// Evidence for an old catalogue entry, not a title matcher or a progress migration.
nonisolated enum CommunityWorkRecovery {
    typealias ID = CommunityLibraryCategories.WorkID

    static let zeroSourceID = "zh.zerobyw"
    private static let zeroDetail = URL(string: "https://www.zerobyw33.com/pc/details/")!
    static let zeroUserAgent = "Mozilla/5.0 (Macintosh; Intel Mac OS X 10_15_7) "
        + "AppleWebKit/605.1.15 (KHTML, like Gecko) Version/26.0.1 Safari/605.1.15"

    static func diagnosticURL(for id: ID) -> URL? {
        guard id.sourceID == zeroSourceID, (1...20).contains(id.mangaKey.utf8.count),
              id.mangaKey.utf8.allSatisfy({ (48...57).contains($0) }) else { return nil }
        return zeroDetail.appending(queryItems: [URLQueryItem(name: "kuid", value: id.mangaKey)])
    }

    static func confirmsMissing(_ id: ID, finalURL: URL?, status: Int, data: Data) -> Bool {
        guard let expected = diagnosticURL(for: id), finalURL == expected, status == 200, data.count <= 64,
              let message = String(data: data, encoding: .utf8) else { return false }
        // The real missing-ID page is just this sentence, not a challenge, sign-in page, or HTTP error.
        return message.trimmingCharacters(in: .whitespacesAndNewlines) == "Manga not found."
    }

    struct CoverCandidate: Sendable {
        let work: ID
        let address: String
    }

    static func missingCover(current: String?, expected: ID, candidate: CoverCandidate?) -> String? {
        guard let candidate, expected == candidate.work, CommunityImageURL.coverAddress(current) == nil,
              let repaired = CommunityImageURL.coverAddress(candidate.address) else { return nil }
        return repaired.absoluteString
    }

    static func suggestedSearch(_ title: String, from sourceID: String) -> String {
        let name = CommunityMangaTitle.cleaned(title, sourceID: sourceID).trimmingCharacters(in: .whitespacesAndNewlines)
        guard sourceID == zeroSourceID else { return name }
        // Some old Zero titles concatenate a Latin name and a translated title (e.g. citrus柑橘味香气).
        // Prefer the editable Latin keyword in that case, not a guessed replacement ID.
        let head = name.prefix { character in character.unicodeScalars.allSatisfy(\.isASCII) }
        let keyword = head.trimmingCharacters(in: .whitespacesAndNewlines)
        if let next = name[head.endIndex...].unicodeScalars.first, (0x3400...0x9FFF).contains(next.value),
           keyword.utf8.lazy.filter({ (65...90).contains($0) || (97...122).contains($0) }).count >= 3 {
            return keyword
        }
        return name
    }
}
