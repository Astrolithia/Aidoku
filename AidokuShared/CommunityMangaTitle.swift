nonisolated enum CommunityMangaTitle {
    private static let zero = "zh.zerobyw"
    private static let standaloneNotes: Set<Substring> = [
        "完结", "完結", "已完结", "已完結", "连载", "連載", "连载中", "連載中",
        "全是中文", "全是生肉", "全中文", "生肉", "汉化", "漢化"
    ]
    private static let releaseWords = [
        "生肉", "中文", "汉化", "漢化", "机翻", "機翻", "文本替换", "文本替換",
        "日文", "英文", "韩文", "韓文", "完结", "完結", "连载", "連載"
    ]

    static func cleaned(_ title: String, sourceID: String) -> String {
        guard sourceID == zero else { return title }
        var tail = trimEnd(title[...])
        var cut: String.Index?
        var canExtendMetadata = true

        // Parse just the final run of site brackets. A release count introduces the metadata block,
        // which can also contain another title or a completion flag after it.
        while tail.last == "】" {
            let end = tail.index(before: tail.endIndex)
            guard let start = tail[..<end].lastIndex(where: { $0 == "【" || $0 == "】" }), tail[start] == "【" else { break }
            let label = trimEnd(tail[tail.index(after: start)..<end].drop(while: \.isWhitespace))
            if isReleaseCount(label) {
                cut = start
                canExtendMetadata = true
            } else if canExtendMetadata, standaloneNotes.contains(label) {
                cut = start
            } else {
                canExtendMetadata = false
            }
            tail = trimEnd(tail[..<start])
        }

        guard let cut else { return title }
        let name = trimEnd(title[..<cut])
        return name.isEmpty ? title : String(name)
    }

    private static func isReleaseCount(_ text: Substring) -> Bool {
        var remainder = text
        if remainder.first == "第" { remainder = remainder.dropFirst().drop(while: \.isWhitespace) }
        guard removeNumber(from: &remainder) else { return false }
        if let separator = remainder.first, "-–—~～－至".contains(separator) {
            remainder = remainder.dropFirst().drop(while: \.isWhitespace)
            guard removeNumber(from: &remainder) else { return false }
        }
        guard let unit = remainder.first, "话話卷章节節页頁集回".contains(unit) else { return false }
        let note = remainder.dropFirst().drop { $0.isWhitespace || "、，,；;".contains($0) }
        guard let first = note.first else { return true }
        // Do not treat a subtitle like 「【第1话的生肉大冒险】」 as a release note.
        guard isDigit(first) || "第全部含已完连連未".contains(first) else { return false }
        return releaseWords.contains { note.contains($0) }
    }

    private static func removeNumber(from remainder: inout Substring) -> Bool {
        guard let first = remainder.first, isDigit(first) else { return false }
        remainder = remainder.drop(while: isDigit)
        if remainder.first == "." || remainder.first == "．" {
            remainder = remainder.dropFirst()
            guard let first = remainder.first, isDigit(first) else { return false }
            remainder = remainder.drop(while: isDigit)
        }
        remainder = remainder.drop(while: \.isWhitespace)
        return true
    }

    private static func isDigit(_ value: Character) -> Bool {
        ("0"..."9").contains(value) || ("０"..."９").contains(value)
    }

    private static func trimEnd(_ text: Substring) -> Substring {
        guard let last = text.lastIndex(where: { !$0.isWhitespace }) else { return text[..<text.startIndex] }
        return text[...last]
    }
}
