import Foundation

/// Evidence for an old catalogue entry, not a title matcher or a progress migration.
nonisolated enum CommunityWorkRecovery {
    typealias ID = CommunityLibraryCategories.WorkID

    static let zeroSourceID = "zh.zerobyw"
    static let baoziSourceID = "zh.baozimanhua"
    private static let zeroDetail = URL(string: "https://www.zerobyw33.com/pc/details/")!
    static let zeroUserAgent = "Mozilla/5.0 (Macintosh; Intel Mac OS X 10_15_7) "
        + "AppleWebKit/605.1.15 (KHTML, like Gecko) Version/26.0.1 Safari/605.1.15"

    struct BaoziCoverObservation: Sendable, Equatable {
        let mangaKey: String
        let host: String
        let address: String
    }

    static func baoziCoverObservation(from data: Data, requestURL: URL?, finalURL: URL?) -> BaoziCoverObservation? {
        guard let requested = baoziComicIdentity(from: requestURL),
              let final = baoziComicIdentity(from: finalURL),
              baoziKeysMatch(requested: requested.mangaKey, final: final.mangaKey),
              !data.isEmpty else { return nil }
        let head = htmlHead(from: data)
        guard let cover = extractBaoziMetaCover(from: head) else { return nil }
        return BaoziCoverObservation(mangaKey: requested.mangaKey, host: final.host, address: cover.absoluteString)
    }

    private static func baoziKeysMatch(requested: String, final: String) -> Bool {
        if requested == final { return true }
        func hasSlugSuffix(_ longer: String, prefix: String) -> Bool {
            guard longer.hasPrefix(prefix), longer.count > prefix.count + 1 else { return false }
            let rest = longer.dropFirst(prefix.count)
            guard rest.first == "_" else { return false }
            let suffix = rest.dropFirst()
            return !suffix.isEmpty && suffix.utf8.allSatisfy {
                (48...57).contains($0) || (65...90).contains($0) || (97...122).contains($0)
            }
        }
        return hasSlugSuffix(final, prefix: requested) || hasSlugSuffix(requested, prefix: final)
    }

    static func baoziRecoveredCover(
        for id: ID,
        returnedURL: URL?,
        observation: BaoziCoverObservation?,
        allowedHosts: Set<String>
    ) -> String? {
        guard id.sourceID == baoziSourceID,
              let observation,
              observation.mangaKey == id.mangaKey,
              allowedHosts.contains(observation.host) else { return nil }
        if let returnedURL {
            guard let returned = baoziComicIdentity(from: returnedURL),
                  returned.mangaKey == id.mangaKey,
                  allowedHosts.contains(returned.host) else { return nil }
        }
        guard let cover = validatedBaoziCoverURL(observation.address) else { return nil }
        return cover.absoluteString
    }

    private static func baoziComicIdentity(from url: URL?) -> (host: String, mangaKey: String)? {
        guard let url,
              url.scheme?.lowercased() == "https",
              url.user == nil, url.password == nil,
              url.port == nil || url.port == 443,
              let host = url.host?.lowercased(), !host.isEmpty else { return nil }
        let parts = url.path.split(separator: "/", omittingEmptySubsequences: true)
        guard parts.count == 2, parts[0] == "comic", !parts[1].isEmpty else { return nil }
        return (host, String(parts[1]))
    }

    private static func htmlHead(from data: Data) -> Substring {
        let html = String(decoding: data.prefix(131_072), as: UTF8.self)
        if let end = html.range(of: "</head>", options: .caseInsensitive) {
            return html[..<end.lowerBound]
        }
        return html[...]
    }

    private static func extractBaoziMetaCover(from head: Substring) -> URL? {
        var primary: URL?
        var fallback: URL?
        var cursor = head.startIndex
        while let open = head[cursor...].range(of: "<meta", options: .caseInsensitive) {
            let afterName = open.upperBound
            guard afterName < head.endIndex else { break }
            let boundary = head[afterName]
            guard boundary == " " || boundary == "\t" || boundary == "\r" || boundary == "\n" else {
                cursor = afterName
                continue
            }
            guard let close = findTagEnd(in: head, from: afterName) else { break }
            let attributes = parseHTMLAttributes(head[afterName..<close])
            let key = (attributes["property"] ?? attributes["name"])?.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
            if (key == "og:image" || key == "twitter:image"), let raw = attributes["content"],
               let url = validatedBaoziCoverURL(decodeBasicHTMLEntities(raw)) {
                if key == "og:image" {
                    primary = primary ?? url
                } else {
                    fallback = fallback ?? url
                }
            }
            cursor = head.index(after: close)
            if primary != nil { break }
        }
        return primary ?? fallback
    }

    private static func findTagEnd(in text: Substring, from start: Substring.Index) -> Substring.Index? {
        var index = start
        var quote: Character?
        while index < text.endIndex {
            let ch = text[index]
            if let q = quote {
                if ch == q { quote = nil }
            } else if ch == "\"" || ch == "'" {
                quote = ch
            } else if ch == ">" {
                return index
            }
            index = text.index(after: index)
        }
        return nil
    }

    private static func parseHTMLAttributes(_ tagBody: Substring) -> [String: String] {
        var result: [String: String] = [:]
        var index = tagBody.startIndex
        func skipSpaces() {
            while index < tagBody.endIndex, tagBody[index].isWhitespace || tagBody[index] == "/" {
                index = tagBody.index(after: index)
            }
        }
        while index < tagBody.endIndex {
            skipSpaces()
            guard index < tagBody.endIndex else { break }
            let nameStart = index
            while index < tagBody.endIndex, !tagBody[index].isWhitespace, tagBody[index] != "=", tagBody[index] != "/" {
                index = tagBody.index(after: index)
            }
            let name = tagBody[nameStart..<index].lowercased()
            guard !name.isEmpty else {
                index = tagBody.index(after: index)
                continue
            }
            while index < tagBody.endIndex, tagBody[index].isWhitespace {
                index = tagBody.index(after: index)
            }
            guard index < tagBody.endIndex, tagBody[index] == "=" else {
                result[name] = ""
                continue
            }
            index = tagBody.index(after: index)
            while index < tagBody.endIndex, tagBody[index].isWhitespace {
                index = tagBody.index(after: index)
            }
            guard index < tagBody.endIndex else { break }
            let value: String
            if tagBody[index] == "\"" || tagBody[index] == "'" {
                let quote = tagBody[index]
                index = tagBody.index(after: index)
                let valueStart = index
                while index < tagBody.endIndex, tagBody[index] != quote {
                    index = tagBody.index(after: index)
                }
                value = String(tagBody[valueStart..<index])
                if index < tagBody.endIndex { index = tagBody.index(after: index) }
            } else {
                let valueStart = index
                while index < tagBody.endIndex, !tagBody[index].isWhitespace, tagBody[index] != "/" {
                    index = tagBody.index(after: index)
                }
                value = String(tagBody[valueStart..<index])
            }
            result[name] = value
        }
        return result
    }

    private static func decodeBasicHTMLEntities(_ raw: String) -> String {
        raw.trimmingCharacters(in: .whitespacesAndNewlines)
            .replacingOccurrences(of: "&amp;", with: "&", options: .caseInsensitive)
            .replacingOccurrences(of: "&#38;", with: "&")
            .replacingOccurrences(of: "&#x26;", with: "&", options: .caseInsensitive)
    }

    private static func validatedBaoziCoverURL(_ raw: String) -> URL? {
        guard let url = CommunityImageURL.coverAddress(raw),
              url.lastPathComponent.lowercased() != "default_cover.png" else { return nil }
        return url
    }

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
