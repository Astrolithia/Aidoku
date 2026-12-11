import Foundation

/// Match an explicit volume suffix against this directory's own exact title, not against other works.
nonisolated enum LocalComicVolumeTitle {
    private static let separators = CharacterSet.whitespacesAndNewlines.union(CharacterSet(charactersIn: "-‐‑‒–—―─－:：·"))
    private static let suffix = try? NSRegularExpression(
        pattern: #"^(?:[卷冊册]\s*([0-9]+)|(?:第\s*)?([0-9]+)\s*[卷冊册]|Vol(?:ume)?\.?\s*([0-9]+))$"#,
        options: [.caseInsensitive]
    )

    static func number(in title: String, work: String) -> Int? {
        let work = work.trimmingCharacters(in: .whitespacesAndNewlines)
        let title = title.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !work.isEmpty, title.hasPrefix(work) else { return nil }
        let tail = String(title.dropFirst(work.count)).trimmingCharacters(in: separators)
            .folding(options: .widthInsensitive, locale: Locale(identifier: "en_US_POSIX"))
        guard let suffix, let result = suffix.firstMatch(in: tail, range: NSRange(tail.startIndex..., in: tail)) else { return nil }
        for index in 1..<result.numberOfRanges {
            if let range = Range(result.range(at: index), in: tail), let number = Int(tail[range]) { return number }
        }
        return nil
    }

    static func display(_ title: String, in work: String) -> String {
        if let volume = number(in: title, work: work) { return "卷 \(volume.formatted())" }
        return title
    }
}
