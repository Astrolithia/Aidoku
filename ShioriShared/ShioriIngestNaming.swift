import Foundation

/// Filename metadata inference and user-customizable naming templates for Mac ingest.
/// Pure Foundation and strictly nonisolated so unit checks and background inspectors share one source of truth.
nonisolated enum ShioriIngestNaming {
    struct ParsedFilename: Equatable, Sendable {
        let seriesTitle: String
        let volumeNumber: Int?
        let rawVolumeLabel: String
        let cleanedStem: String
        let hasStructuredHint: Bool

        var volumeString: String {
            volumeNumber.map(String.init) ?? ""
        }
    }

    enum Preset: String, CaseIterable, Identifiable, Codable, Sendable {
        case preserveVolume
        case paddedNumeric
        case chineseVolume
        case englishVol

        var id: String { rawValue }

        var label: String {
            switch self {
            case .preserveVolume: "保留原卷标"
            case .paddedNumeric: "卷01"
            case .chineseVolume: "卷一"
            case .englishVol: "Vol.01"
            }
        }

        var format: Format {
            switch self {
            case .preserveVolume:
                Format(titleTemplate: "{series} - {vol_raw}", pathTemplate: "{series}/{series} - {vol_raw}.{ext}")
            case .paddedNumeric:
                Format(titleTemplate: "{series} - 卷{vol02}", pathTemplate: "{series}/{series} - 卷{vol02}.{ext}")
            case .chineseVolume:
                Format(titleTemplate: "{series} - 卷{vol_cn}", pathTemplate: "{series}/{series} - 卷{vol_cn}.{ext}")
            case .englishVol:
                Format(titleTemplate: "{series} Vol.{vol02}", pathTemplate: "{series}/{series} Vol.{vol02}.{ext}")
            }
        }
    }

    struct Format: Codable, Equatable, Sendable {
        var titleTemplate: String
        var pathTemplate: String

        static let `default` = Preset.preserveVolume.format
        static let defaultsKey = "Shiori.Ingest.namingFormat.v1"

        var matchingPreset: Preset? {
            Preset.allCases.first { $0.format == self }
        }

        static func load(defaults: UserDefaults = .standard) -> Self {
            guard let data = defaults.data(forKey: defaultsKey),
                  let decoded = try? JSONDecoder().decode(Self.self, from: data) else {
                return .default
            }
            let title = decoded.titleTemplate.trimmingCharacters(in: .whitespacesAndNewlines)
            let path = decoded.pathTemplate.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !title.isEmpty, !path.isEmpty else { return .default }
            return Self(titleTemplate: title, pathTemplate: path)
        }

        func save(defaults: UserDefaults = .standard) {
            guard let data = try? JSONEncoder().encode(self) else { return }
            defaults.set(data, forKey: Self.defaultsKey)
        }
    }

    // MARK: - Known Release / Source / Quality Bracket Tags

    private static let knownNoiseTags: Set<String> = [
        "kmoe", "vol.moe", "volmoe", "mox.moe", "moxmoe", "kox", "kox.moe", "koxmoe",
        "komiic", "dm5", "manhuagui", "copymanga", "拷贝漫画", "漫画柜", "哔哩哔哩漫画", "b漫",
        "汉化", "汉化版", "汉化组", "繁中", "简中", "繁體", "简体", "中文", "中文版", "中字",
        "日文", "日文版", "日版", "原版", "生肉", "熟肉", "扫图", "扫描", "扫描版", "扫本",
        "高清", "高清版", "超清", "电子版", "官中", "官方", "台版", "港版", "陆版", "单行本",
        "东立", "東立", "角川", "台湾角川", "台灣角川", "长鸿", "長鴻", "青文", "尖端",
        "玉皇朝", "文化传信", "文化傳信", "天下", "完结", "完結", "全", "合集", "无修", "無修",
        "digital", "raw", "epub", "cbz", "cbr", "zip", "mobi", "pdf", "hd", "hq",
        "jp", "jpn", "cn", "zh", "tc", "sc", "cht", "chs", "zh-tw", "zh-cn", "zh-hk",
        "v2", "v3", "fix", "fixed", "repack", "upscaled", "dl", "web"
    ]

    private static let noiseTagSubstrings: [String] = [
        "汉化", "漢化", "扫图", "掃圖", "扫描", "掃描", "电子版", "電子版", "单行本", "單行本",
        "kmoe", "vol.moe", "mox.moe", "kox.moe", "搬运", "搬運", "自购", "自購", "分流", "压制", "壓制"
    ]

    private static let trailingSeparators = CharacterSet.whitespacesAndNewlines
        .union(CharacterSet(charactersIn: "-‐‑‒–—―─－_·・:：|｜,，"))

    // MARK: - Regexes

    private static let leadingBracketRegex = try! NSRegularExpression(
        pattern: #"^\s*[\[\【\(（《〈]([^\]\】\)）》〉]+)[\]\】\)）》〉]\s*"#
    )
    private static let trailingBracketRegex = try! NSRegularExpression(
        pattern: #"\s*[\[\【\(（]([^\]\】\)）]+)[\]\】\)）]\s*$"#
    )

    private static let chineseNumeralPattern = #"[〇零一二两兩三四五六七八九十百]+"#
    private static let numericPattern = #"[0-9]+"#

    /// Matches an entire standalone volume label such as "卷一", "卷01", "第12卷", "Vol.03", "v2".
    private static let standaloneVolumeRegex = try! NSRegularExpression(
        pattern: #"^(?:[卷冊册話话集部]\s*([0-9]+|[〇零一二两兩三四五六七八九十百]+)|第\s*([0-9]+|[〇零一二两兩三四五六七八九十百]+)\s*[卷冊册話话集部]|([0-9]+|[〇零一二两兩三四五六七八九十百]+)\s*[卷冊册]|Vol(?:ume)?\.?\s*([0-9]+)|v\.?\s*([0-9]+)|#\s*([0-9]+))$"#,
        options: [.caseInsensitive]
    )

    /// Matches a trailing CJK volume marker like "卷01", "卷一", "第一卷", "第12册" (even without a space before it).
    private static let trailingCJKVolumeRegex = try! NSRegularExpression(
        pattern: #"(?:^|[\s\-‐‑‒–—―─－_·・:：\]\】\)）])?((?:[卷冊册]\s*(?:[0-9]+|[〇零一二两兩三四五六七八九十百]+)|第\s*(?:[0-9]+|[〇零一二两兩三四五六七八九十百]+)\s*[卷冊册話话集部]))\s*$"#,
        options: [.caseInsensitive]
    )

    /// Matches a separator-preceded volume marker like " 01卷", " Vol.03", " v02", " #3".
    private static let trailingSeparatedVolumeRegex = try! NSRegularExpression(
        pattern: #"(?:^|[\s\-‐‑‒–—―─－_·・:：\]\】\)）])((?:(?:[0-9]+|[〇零一二两兩三四五六七八九十百]+)\s*[卷冊册]|Vol(?:ume)?\.?\s*[0-9]+|v\.?\s*[0-9]+|#\s*[0-9]+))\s*$"#,
        options: [.caseInsensitive]
    )

    /// Matches a trailing bare number separated by whitespace/dash/underscore (e.g. "幼女战记 - 01" or "幼女战记 02"), excluding 4-digit years.
    private static let trailingBareNumberRegex = try! NSRegularExpression(
        pattern: #"[\s\-‐‑‒–—―─－_·・:：]+([0-9]{1,3})\s*$"#
    )

    // MARK: - Public Parsing API

    static func parseFilename(_ rawName: String) -> ParsedFilename {
        let ns = rawName as NSString
        let ext = ns.pathExtension.lowercased()
        let stem: String
        if ["cbz", "zip", "epub", "cbr", "pdf", "mobi"].contains(ext) {
            stem = ns.deletingPathExtension
        } else {
            stem = rawName
        }

        var working = stem.trimmingCharacters(in: .whitespacesAndNewlines)
        var hasStructuredHint = false
        var volumeNumber: Int?
        var rawVolumeLabel = ""

        // 1. Strip trailing brackets: extract volume if a bracket contains a volume label (e.g. "[卷一]", "(01)"),
        //    or strip known noise tags (e.g. "[高清]", "(扫描版)"). Stop if a trailing bracket looks like a subtitle.
        while let match = trailingBracketRegex.firstMatch(in: working, range: NSRange(working.startIndex..., in: working)),
              let fullRange = Range(match.range, in: working),
              let innerRange = Range(match.range(at: 1), in: working) {
            let inner = String(working[innerRange]).trimmingCharacters(in: .whitespacesAndNewlines)
            if volumeNumber == nil, let vol = parseStandaloneVolume(inner, allowBareNumber: true) {
                volumeNumber = vol.number
                rawVolumeLabel = vol.rawLabel
                hasStructuredHint = true
                working.removeSubrange(fullRange)
                working = working.trimmingCharacters(in: trailingSeparators)
                continue
            }
            if isNoiseTag(inner) {
                hasStructuredHint = true
                working.removeSubrange(fullRange)
                working = working.trimmingCharacters(in: trailingSeparators)
                continue
            }
            break
        }

        // 2. If no bracketed volume was found yet, extract an explicit trailing volume label (e.g. "卷01", "第十二卷", "Vol.02").
        if volumeNumber == nil,
           let extracted = extractTrailingVolume(from: working) {
            volumeNumber = extracted.number
            rawVolumeLabel = extracted.rawLabel
            hasStructuredHint = true
            working = extracted.remainder.trimmingCharacters(in: trailingSeparators)

            // Re-check trailing noise brackets exposed after stripping volume (e.g. "[Kmoe][作品][高清]卷01").
            while let match = trailingBracketRegex.firstMatch(in: working, range: NSRange(working.startIndex..., in: working)),
                  let fullRange = Range(match.range, in: working),
                  let innerRange = Range(match.range(at: 1), in: working) {
                let inner = String(working[innerRange]).trimmingCharacters(in: .whitespacesAndNewlines)
                if isNoiseTag(inner) {
                    hasStructuredHint = true
                    working.removeSubrange(fullRange)
                    working = working.trimmingCharacters(in: trailingSeparators)
                    continue
                }
                break
            }
        }

        // 3. Collect and classify leading bracket tokens (e.g. "【Kmoe】幼女战记", "[Kmoe][黑猫和魔女的课堂]").
        var leadingBrackets: [String] = []
        while let match = leadingBracketRegex.firstMatch(in: working, range: NSRange(working.startIndex..., in: working)),
              let fullRange = Range(match.range, in: working),
              let innerRange = Range(match.range(at: 1), in: working) {
            let inner = String(working[innerRange]).trimmingCharacters(in: .whitespacesAndNewlines)
            leadingBrackets.append(inner)
            working.removeSubrange(fullRange)
            hasStructuredHint = true
        }

        let remainingText = working.trimmingCharacters(in: trailingSeparators)
        let meaningfulBrackets = leadingBrackets.filter { !isNoiseTag($0) && parseStandaloneVolume($0, allowBareNumber: false) == nil }

        // If a leading bracket held a volume (rare, e.g. "[卷01] 幼女战记"), pick it up if volume is still missing.
        if volumeNumber == nil {
            for token in leadingBrackets {
                if let vol = parseStandaloneVolume(token, allowBareNumber: false) {
                    volumeNumber = vol.number
                    rawVolumeLabel = vol.rawLabel
                    break
                }
            }
        }

        let seriesTitle: String
        if !remainingText.isEmpty {
            seriesTitle = remainingText
        } else if let lastBracket = meaningfulBrackets.last {
            // Handles "[Kmoe][黑猫和魔女的课堂]卷01" -> remainingText is "", meaningfulBrackets is ["黑猫和魔女的课堂"].
            seriesTitle = lastBracket
        } else {
            seriesTitle = ""
        }

        let cleanedStem: String
        if !seriesTitle.isEmpty {
            cleanedStem = seriesTitle
        } else {
            cleanedStem = stem.trimmingCharacters(in: .whitespacesAndNewlines)
        }

        return ParsedFilename(
            seriesTitle: seriesTitle,
            volumeNumber: volumeNumber,
            rawVolumeLabel: rawVolumeLabel,
            cleanedStem: cleanedStem,
            hasStructuredHint: hasStructuredHint
        )
    }

    // MARK: - Rendering API

    static func renderTitle(
        format: Format,
        seriesTitle: String,
        volume: String,
        rawVolumeLabel: String = "",
        originalFilename: String,
        mediaFormat: ShioriIngest.MediaFormat = .cbz
    ) -> String {
        let cleanSeries = seriesTitle.trimmingCharacters(in: .whitespacesAndNewlines)
        let parsedVol = parseVolumeInput(volume)
        let fallbackTitle = fallbackStem(from: originalFilename)
        guard let volNumber = parsedVol else {
            if !fallbackTitle.isEmpty { return fallbackTitle }
            return cleanSeries.isEmpty ? "未命名" : cleanSeries
        }
        let resolved = substitute(
            template: format.titleTemplate,
            series: cleanSeries.isEmpty ? "未命名系列" : cleanSeries,
            volumeNumber: volNumber,
            rawVolumeLabel: resolvedRawVolumeLabel(rawVolumeLabel, for: volNumber, rawInput: volume),
            title: nil,
            originalFilename: originalFilename,
            mediaFormat: mediaFormat
        ).trimmingCharacters(in: .whitespacesAndNewlines)
        return resolved.isEmpty ? "\(cleanSeries) - \(formattedDefaultVolumeLabel(volNumber))" : resolved
    }

    static func renderRelativePath(
        format: Format,
        seriesTitle: String,
        volume: String,
        rawVolumeLabel: String = "",
        title: String? = nil,
        originalFilename: String,
        mediaFormat: ShioriIngest.MediaFormat = .cbz
    ) -> String {
        let cleanSeries = sanitizeSegment(seriesTitle, fallback: "未命名系列")
        let ext = mediaFormat.fileExtension
        guard let volNumber = parseVolumeInput(volume) else {
            // Preserve original filename stem under "<Series>/" when volume is absent.
            let nsName = originalFilename as NSString
            let currentExt = nsName.pathExtension.lowercased()
            let base: String
            if currentExt == ext {
                base = originalFilename
            } else if !currentExt.isEmpty {
                base = nsName.deletingPathExtension + ".\(ext)"
            } else {
                base = originalFilename + ".\(ext)"
            }
            let safeFile = sanitizeSegment(base, fallback: "volume.\(ext)")
            return "\(cleanSeries)/\(safeFile)"
        }

        let effectiveTitle = title?.trimmingCharacters(in: .whitespacesAndNewlines)
        let resolvedTitle = (effectiveTitle?.isEmpty == false)
            ? effectiveTitle!
            : renderTitle(
                format: format,
                seriesTitle: cleanSeries,
                volume: String(volNumber),
                rawVolumeLabel: rawVolumeLabel,
                originalFilename: originalFilename,
                mediaFormat: mediaFormat
            )

        let rawRendered = substitute(
            template: format.pathTemplate,
            series: cleanSeries,
            volumeNumber: volNumber,
            rawVolumeLabel: resolvedRawVolumeLabel(rawVolumeLabel, for: volNumber, rawInput: volume),
            title: resolvedTitle,
            originalFilename: originalFilename,
            mediaFormat: mediaFormat
        )
        return normalizeRelativePath(rawRendered, fallbackSeries: cleanSeries, volumeNumber: volNumber, ext: ext)
    }

    // MARK: - Chinese & Arabic Numeral Helpers

    static func parseVolumeInput(_ raw: String) -> Int? {
        let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
            .folding(options: .widthInsensitive, locale: Locale(identifier: "en_US_POSIX"))
        guard !trimmed.isEmpty else { return nil }
        if let n = Int(trimmed), n > 0 { return n }
        if let cn = parseChineseNumeral(trimmed), cn > 0 { return cn }
        if let standalone = parseStandaloneVolume(trimmed, allowBareNumber: false) { return standalone.number }
        return nil
    }

    static func parseChineseNumeral(_ text: String) -> Int? {
        let digits: [Character: Int] = [
            "〇": 0, "零": 0, "一": 1, "二": 2, "两": 2, "兩": 2,
            "三": 3, "四": 4, "五": 5, "六": 6, "七": 7, "八": 8, "九": 9
        ]
        let chars = Array(text.trimmingCharacters(in: .whitespacesAndNewlines))
        guard !chars.isEmpty else { return nil }

        // Handle positional digit strings like "零一" or "一二" (no 十/百).
        if !chars.contains("十") && !chars.contains("百") {
            var value = 0
            for ch in chars {
                guard let d = digits[ch] else { return nil }
                value = value * 10 + d
            }
            return value > 0 ? value : nil
        }

        var total = 0
        var current = 0
        for ch in chars {
            if let d = digits[ch] {
                current = d
            } else if ch == "十" {
                total += (current == 0 ? 1 : current) * 10
                current = 0
            } else if ch == "百" {
                guard current > 0 else { return nil }
                total += current * 100
                current = 0
            } else {
                return nil
            }
        }
        total += current
        return total > 0 ? total : nil
    }

    static func toChineseNumeral(_ number: Int) -> String {
        guard number > 0, number < 1000 else { return String(number) }
        let digits = ["零", "一", "二", "三", "四", "五", "六", "七", "八", "九"]
        let hundreds = number / 100
        let tens = (number % 100) / 10
        let ones = number % 10

        var out = ""
        if hundreds > 0 {
            out += digits[hundreds] + "百"
            if tens == 0 && ones > 0 {
                out += "零"
            }
        }
        if tens > 0 {
            if tens == 1 && hundreds == 0 {
                out += "十"
            } else {
                out += digits[tens] + "十"
            }
        }
        if ones > 0 {
            out += digits[ones]
        }
        return out
    }

    // MARK: - Internal Helpers

    private static func isNoiseTag(_ token: String) -> Bool {
        let lower = token.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        guard !lower.isEmpty else { return true }
        if knownNoiseTags.contains(lower) { return true }
        if noiseTagSubstrings.contains(where: { lower.contains($0) }) { return true }
        // Pure 4-digit year like [2024] or resolution like [1080p] or file-size tag.
        if lower.range(of: #"^(?:19|20)\d{2}$"#, options: .regularExpression) != nil { return true }
        if lower.range(of: #"^\d{3,4}[pPxX]$"#, options: .regularExpression) != nil { return true }
        return false
    }

    private static func parseStandaloneVolume(_ text: String, allowBareNumber: Bool) -> (number: Int, rawLabel: String)? {
        let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return nil }
        let folded = trimmed.folding(options: .widthInsensitive, locale: Locale(identifier: "en_US_POSIX"))

        if let match = standaloneVolumeRegex.firstMatch(in: folded, range: NSRange(folded.startIndex..., in: folded)) {
            for idx in 1..<match.numberOfRanges {
                if let range = Range(match.range(at: idx), in: folded) {
                    let captured = String(folded[range])
                    if let n = Int(captured), n > 0 {
                        return (n, trimmed)
                    }
                    if let n = parseChineseNumeral(captured), n > 0 {
                        return (n, trimmed)
                    }
                }
            }
        }

        if allowBareNumber,
           folded.range(of: #"^[0-9]{1,3}$"#, options: .regularExpression) != nil,
           let n = Int(folded), n > 0 {
            let padded = n < 10 ? String(format: "%02d", n) : String(n)
            return (n, "卷\(padded)")
        }
        return nil
    }

    private static func extractTrailingVolume(from text: String) -> (number: Int, rawLabel: String, remainder: String)? {
        let range = NSRange(text.startIndex..., in: text)
        for regex in [trailingCJKVolumeRegex, trailingSeparatedVolumeRegex] {
            if let match = regex.firstMatch(in: text, range: range),
               let labelRange = Range(match.range(at: 1), in: text) {
                let rawLabel = String(text[labelRange]).trimmingCharacters(in: .whitespacesAndNewlines)
                if let parsed = parseStandaloneVolume(rawLabel, allowBareNumber: false) {
                    let remainder = String(text[..<labelRange.lowerBound])
                    return (parsed.number, parsed.rawLabel, remainder)
                }
            }
        }

        if let match = trailingBareNumberRegex.firstMatch(in: text, range: range),
           let numRange = Range(match.range(at: 1), in: text),
           let fullRange = Range(match.range, in: text),
           let n = Int(text[numRange]), n > 0 {
            let remainder = String(text[..<fullRange.lowerBound]).trimmingCharacters(in: trailingSeparators)
            if !remainder.isEmpty {
                let padded = n < 10 ? String(format: "%02d", n) : String(n)
                return (n, "卷\(padded)", remainder)
            }
        }
        return nil
    }

    private static func formattedDefaultVolumeLabel(_ number: Int) -> String {
        let padded = number < 10 ? String(format: "%02d", number) : String(number)
        return "卷\(padded)"
    }

    private static func resolvedRawVolumeLabel(_ rawLabel: String, for volumeNumber: Int, rawInput: String) -> String {
        let trimmedRaw = rawLabel.trimmingCharacters(in: .whitespacesAndNewlines)
        if !trimmedRaw.isEmpty,
           let parsed = parseStandaloneVolume(trimmedRaw, allowBareNumber: false),
           parsed.number == volumeNumber {
            return trimmedRaw
        }
        let trimmedInput = rawInput.trimmingCharacters(in: .whitespacesAndNewlines)
        if let parsedInput = parseStandaloneVolume(trimmedInput, allowBareNumber: false),
           parsedInput.number == volumeNumber {
            return trimmedInput
        }
        if parseChineseNumeral(trimmedInput) == volumeNumber {
            return "卷\(toChineseNumeral(volumeNumber))"
        }
        if !trimmedRaw.isEmpty && trimmedRaw.range(of: chineseNumeralPattern, options: .regularExpression) != nil {
            return "卷\(toChineseNumeral(volumeNumber))"
        }
        return formattedDefaultVolumeLabel(volumeNumber)
    }

    private static func substitute(
        template: String,
        series: String,
        volumeNumber: Int,
        rawVolumeLabel: String,
        title: String?,
        originalFilename: String,
        mediaFormat: ShioriIngest.MediaFormat
    ) -> String {
        let padded = volumeNumber < 10 ? String(format: "%02d", volumeNumber) : String(volumeNumber)
        let stem = fallbackStem(from: originalFilename)
        var result = template
        result = result.replacingOccurrences(of: "{series}", with: series)
        result = result.replacingOccurrences(of: "{vol02}", with: padded)
        result = result.replacingOccurrences(of: "{vol_cn}", with: toChineseNumeral(volumeNumber))
        result = result.replacingOccurrences(of: "{vol_raw}", with: rawVolumeLabel)
        result = result.replacingOccurrences(of: "{vol}", with: String(volumeNumber))
        result = result.replacingOccurrences(of: "{volume}", with: String(volumeNumber))
        if let title {
            result = result.replacingOccurrences(of: "{title}", with: title)
        }
        result = result.replacingOccurrences(of: "{filename}", with: stem)
        result = result.replacingOccurrences(of: "{ext}", with: mediaFormat.fileExtension)
        return result
    }

    private static func normalizeRelativePath(
        _ rawPath: String,
        fallbackSeries: String,
        volumeNumber: Int,
        ext: String
    ) -> String {
        let normalizedSlashes = rawPath.replacingOccurrences(of: "\\", with: "/")
        let rawSegments = normalizedSlashes.split(separator: "/", omittingEmptySubsequences: true)
        var segments = rawSegments.compactMap { seg -> String? in
            let cleaned = sanitizeSegment(String(seg), fallback: "")
            return cleaned.isEmpty ? nil : cleaned
        }
        if segments.isEmpty {
            let fallbackName = "\(fallbackSeries) - \(formattedDefaultVolumeLabel(volumeNumber)).\(ext)"
            return "\(fallbackSeries)/\(sanitizeSegment(fallbackName, fallback: "volume.\(ext)"))"
        }

        var last = segments.removeLast()
        // Prevent double extensions like ".cbz.cbz" when a title template already includes ".{ext}".
        let doubleSuffix = ".\(ext).\(ext)"
        while last.lowercased().hasSuffix(doubleSuffix) {
            last = String(last.dropLast(ext.count + 1))
        }
        if !last.lowercased().hasSuffix(".\(ext)") {
            last += ".\(ext)"
        }
        segments.append(sanitizeSegment(last, fallback: "volume.\(ext)"))
        return segments.joined(separator: "/")
    }

    private static func fallbackStem(from filename: String) -> String {
        let ns = filename as NSString
        let ext = ns.pathExtension.lowercased()
        let stem = ["cbz", "zip", "epub", "cbr", "pdf", "mobi"].contains(ext) ? ns.deletingPathExtension : filename
        return stem.trimmingCharacters(in: .whitespacesAndNewlines)
    }

    private static func sanitizeSegment(_ raw: String, fallback: String) -> String {
        let cleaned = raw
            .replacingOccurrences(of: "/", with: " ")
            .replacingOccurrences(of: "\\", with: " ")
            .replacingOccurrences(of: "\0", with: "")
            .trimmingCharacters(in: .whitespacesAndNewlines)
        if cleaned.isEmpty || cleaned == "." || cleaned == ".." {
            return fallback
        }
        return cleaned
    }
}
