import Foundation

/// Read-only detection of missing positive integer volumes within a series or local shelf group.
/// Strictly adheres to the invariant: missing volume numbers are reported, never auto-filled or rewritten.
nonisolated enum ShioriMissingVolumes {
    static let maxGapRange = 200

    struct Analysis: Equatable, Hashable, Sendable {
        let missing: [Int]
        let hasUnnumbered: Bool

        var isEmpty: Bool { missing.isEmpty }

        var summaryText: String? {
            guard !missing.isEmpty else { return nil }
            let preview = missing.prefix(6).map { "卷\($0)" }.joined(separator: "、")
            let suffix = missing.count > 6 ? " 等共 \(missing.count) 卷" : ""
            let extra = hasUnnumbered ? "（另有未标卷号条目）" : ""
            return "缺卷提示：缺少 \(preview)\(suffix)\(extra)"
        }

        var compactBadgeText: String? {
            guard !missing.isEmpty else { return nil }
            if missing.count <= 2 {
                return "缺 " + missing.map { "卷\($0)" }.joined(separator: "/")
            }
            return "缺 \(missing.count) 卷"
        }
    }

    static func analyze(volumeNumbers: [Int?]) -> Analysis {
        var seen: Set<Int> = []
        var hasUnnumbered = false
        var minVol = Int.max
        var maxVol = 0

        for item in volumeNumbers {
            guard let n = item, n > 0 else {
                hasUnnumbered = true
                continue
            }
            seen.insert(n)
            if n < minVol { minVol = n }
            if n > maxVol { maxVol = n }
        }

        guard !seen.isEmpty else {
            return Analysis(missing: [], hasUnnumbered: hasUnnumbered)
        }

        let start = minVol <= 3 ? 1 : minVol
        guard maxVol >= start, maxVol - start <= maxGapRange else {
            return Analysis(missing: [], hasUnnumbered: hasUnnumbered)
        }

        var missing: [Int] = []
        for v in start...maxVol where !seen.contains(v) {
            missing.append(v)
        }
        return Analysis(missing: missing, hasUnnumbered: hasUnnumbered)
    }

    static func analyze(titles: [String], seriesTitle: String) -> Analysis {
        let numbers = titles.map { LocalComicVolumeTitle.number(in: $0, work: seriesTitle) }
        return analyze(volumeNumbers: numbers)
    }

    static func analyze(volumeStrings: [String]) -> Analysis {
        let numbers: [Int?] = volumeStrings.map { raw in
            let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !trimmed.isEmpty, trimmed.utf8.count <= 6,
                  trimmed.utf8.allSatisfy({ (48...57).contains($0) }),
                  let n = Int(trimmed), n > 0 else {
                return nil
            }
            return n
        }
        return analyze(volumeNumbers: numbers)
    }
}
