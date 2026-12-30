import Foundation

/// Filename metadata inference and user-customizable naming templates for Mac ingest.
/// Pure Foundation and strictly nonisolated so unit checks and background inspectors share one source of truth.
nonisolated enum ShioriIngestNaming {
    enum UnitKind: String, Codable, Equatable, Sendable {
        case volume
        case chapter
        case none
    }

    struct VolumeMarker: Equatable, Sendable {
        let unitKind: UnitKind
        let startNumber: Int
        let endNumber: Int?
        let rawLabel: String
        let unitGlyph: String

        var isRange: Bool { endNumber != nil }

        /// Pure numeric string for single volumes (enabling missing-volume gap detection);
        /// unit-prefixed raw label for chapters and ranges so server gap detection never emits false missing volumes.
        var volumeFieldValue: String {
            if unitKind == .volume && endNumber == nil {
                return String(startNumber)
            }
            return rawLabel
        }
    }

    struct ParsedFilename: Equatable, Sendable {
        let seriesTitle: String
        let unitKind: UnitKind
        let volumeNumber: Int?
        let endNumber: Int?
        let rawVolumeLabel: String
        let cleanedStem: String
        let hasStructuredHint: Bool

        var volumeString: String {
            guard let volumeNumber else { return "" }
            if unitKind == .volume && endNumber == nil {
                return String(volumeNumber)
            }
            if !rawVolumeLabel.isEmpty {
                return rawVolumeLabel
            }
            return String(volumeNumber)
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
    private static let numToken = #"(?:[0-9]+|[〇零一二两兩三四五六七八九十百]+)"#
    private static let rangeSep = #"[-‐‑‒–—―─－~～_至到]+"#
    private static let sepClass = #"[\s\-‐‑‒–—―─－_·・:：\]\】\)）]"#

    // 1) Standalone range patterns (for brackets, manual input, or matched tail validation).
    private static let standalonePrefixRangeRegex = try! NSRegularExpression(
        pattern: #"^([卷冊册話话回集章部])\s*(\#(numToken))\s*\#(rangeSep)\s*(\#(numToken))$"#,
        options: [.caseInsensitive]
    )
    private static let standaloneDiRangeRegex = try! NSRegularExpression(
        pattern: #"^第\s*(\#(numToken))\s*\#(rangeSep)\s*(\#(numToken))\s*([卷冊册話话回集章部])$"#,
        options: [.caseInsensitive]
    )
    private static let standaloneSuffixRangeRegex = try! NSRegularExpression(
        pattern: #"^(\#(numToken))\s*\#(rangeSep)\s*(\#(numToken))\s*([卷冊册話话回集章部])$"#,
        options: [.caseInsensitive]
    )
    private static let standaloneEnglishRangeRegex = try! NSRegularExpression(
        pattern: #"^(Vol(?:ume)?|Ch(?:ap(?:ter)?)?|Ep(?:isode)?)\.?\s*([0-9]+)\s*[-‐‑‒–—―─－~～_]+\s*([0-9]+)$"#,
        options: [.caseInsensitive]
    )

    // 2) Standalone single-number patterns.
    private static let standalonePrefixSingleRegex = try! NSRegularExpression(
        pattern: #"^([卷冊册話话回集部])\s*(\#(numToken))$"#,
        options: [.caseInsensitive]
    )
    private static let standaloneDiSingleRegex = try! NSRegularExpression(
        pattern: #"^第\s*(\#(numToken))\s*([卷冊册話话回集章部])$"#,
        options: [.caseInsensitive]
    )
    private static let standaloneSuffixSingleRegex = try! NSRegularExpression(
        pattern: #"^(\#(numToken))\s*([卷冊册話话回集])$"#,
        options: [.caseInsensitive]
    )
    private static let standaloneEnglishSingleRegex = try! NSRegularExpression(
        pattern: #"^(Vol(?:ume)?|Ch(?:ap(?:ter)?)?|Ep(?:isode)?|v|#)\.?\s*([0-9]+)$"#,
        options: [.caseInsensitive]
    )

    // 3) Trailing range regexes (checked BEFORE single markers so "話044-050" is never split into "話044" + "050").
    private static let trailingCJKRangeRegex = try! NSRegularExpression(
        pattern: #"(?:^|\#(sepClass))?((?:[卷冊册話话回集章部]\s*\#(numToken)\s*\#(rangeSep)\s*\#(numToken)|第\s*\#(numToken)\s*\#(rangeSep)\s*\#(numToken)\s*[卷冊册話话回集章部]))\s*$"#,
        options: [.caseInsensitive]
    )
    private static let trailingSeparatedRangeRegex = try! NSRegularExpression(
        pattern: #"(?:^|\#(sepClass))((?:\#(numToken)\s*\#(rangeSep)\s*\#(numToken)\s*[卷冊册話话回集章部]|(?:Vol(?:ume)?|Ch(?:ap(?:ter)?)?|Ep(?:isode)?)\.?\s*[0-9]+\s*[-‐‑‒–—―─－~～_]+\s*[0-9]+))\s*$"#,
        options: [.caseInsensitive]
    )

    // 4) Trailing single explicit marker regexes (now includes 話/话/回/集/Ch./Ep.).
    private static let trailingCJKSingleRegex = try! NSRegularExpression(
        pattern: #"(?:^|\#(sepClass))?((?:[卷冊册話话回集部]\s*\#(numToken)|第\s*\#(numToken)\s*[卷冊册話话回集章部]))\s*$"#,
        options: [.caseInsensitive]
    )
    private static let trailingSeparatedSingleRegex = try! NSRegularExpression(
        pattern: #"(?:^|\#(sepClass))((?:\#(numToken)\s*[卷冊册話话回集]|(?:Vol(?:ume)?|Ch(?:ap(?:ter)?)?|Ep(?:isode)?|v|#)\.?\s*[0-9]+))\s*$"#,
        options: [.caseInsensitive]
    )

    // 5) Guarded trailing bare number (e.g. "幼女战记 - 01"), never stealing the end of a unit-prefixed range.
    private static let trailingBareNumberRegex = try! NSRegularExpression(
        pattern: #"[\s\-‐‑‒–—―─－_·・:：]+([0-9]{1,3})\s*$"#
    )
    private static let unfinishedUnitTailRegex = try! NSRegularExpression(
        pattern: #"(?:[卷冊册話话回集章部第]|Vol|Ch|Ep)\.?\s*[0-9]*$"#,
        options: [.caseInsensitive]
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
        var marker: VolumeMarker?

        // 1. Strip trailing brackets: extract volume/chapter/range if a bracket holds a marker (e.g. "[卷一]", "[話044-050]"),
        //    or strip known noise tags (e.g. "[高清]", "(扫描版)"). Stop on unknown subtitles.
        while let match = trailingBracketRegex.firstMatch(in: working, range: NSRange(working.startIndex..., in: working)),
              let fullRange = Range(match.range, in: working),
              let innerRange = Range(match.range(at: 1), in: working) {
            let inner = String(working[innerRange]).trimmingCharacters(in: .whitespacesAndNewlines)
            if marker == nil, let parsed = parseStandaloneMarker(inner, allowBareNumber: true) {
                marker = parsed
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

        // 2. If no bracketed marker was found yet, extract trailing range or single marker (e.g. "話044-050", "卷01", "第十二卷").
        if marker == nil,
           let extracted = extractTrailingMarker(from: working) {
            marker = extracted.marker
            hasStructuredHint = true
            working = extracted.remainder.trimmingCharacters(in: trailingSeparators)

            // Re-check trailing noise brackets exposed after stripping marker (e.g. "[Kmoe][作品][高清]話044-050").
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
        let meaningfulBrackets = leadingBrackets.filter { !isNoiseTag($0) && parseStandaloneMarker($0, allowBareNumber: false) == nil }

        // Pick up a leading bracket marker if still missing (e.g. "[卷01] 幼女战记" or "[話044-050] 作品名").
        if marker == nil {
            for token in leadingBrackets {
                if let parsed = parseStandaloneMarker(token, allowBareNumber: false) {
                    marker = parsed
                    break
                }
            }
        }

        let seriesTitle: String
        if !remainingText.isEmpty {
            seriesTitle = remainingText
        } else if let lastBracket = meaningfulBrackets.last {
            // Handles "[Kmoe][黑猫和魔女的课堂]話044-050" -> remainingText is "", meaningfulBrackets is ["黑猫和魔女的课堂"].
            seriesTitle = lastBracket
        } else {
            seriesTitle = ""
        }

        let cleanedStem = !seriesTitle.isEmpty ? seriesTitle : stem.trimmingCharacters(in: .whitespacesAndNewlines)

        return ParsedFilename(
            seriesTitle: seriesTitle,
            unitKind: marker?.unitKind ?? .none,
            volumeNumber: marker?.startNumber,
            endNumber: marker?.endNumber,
            rawVolumeLabel: marker?.rawLabel ?? "",
            cleanedStem: cleanedStem,
            hasStructuredHint: hasStructuredHint
        )
    }

    static func parseVolumeMarker(_ raw: String, fallbackRawLabel: String = "") -> VolumeMarker? {
        let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return nil }
        if let parsed = parseStandaloneMarker(trimmed, allowBareNumber: false) {
            return parsed
        }
        let folded = trimmed.folding(options: .widthInsensitive, locale: Locale(identifier: "en_US_POSIX"))
        if let n = Int(folded), n > 0 {
            let fallback = parseStandaloneMarker(fallbackRawLabel.trimmingCharacters(in: .whitespacesAndNewlines), allowBareNumber: false)
            if let fallback, fallback.startNumber == n, fallback.endNumber == nil {
                return fallback
            }
            return VolumeMarker(unitKind: .volume, startNumber: n, endNumber: nil, rawLabel: "", unitGlyph: "卷")
        }
        if let cn = parseChineseNumeral(folded), cn > 0 {
            return VolumeMarker(unitKind: .volume, startNumber: cn, endNumber: nil, rawLabel: "卷\(trimmed)", unitGlyph: "卷")
        }
        return nil
    }

    static func displayVolumeBadge(volume: String, rawVolumeLabel: String) -> String {
        let trimmedVol = volume.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmedVol.isEmpty else { return "" }
        if let parsed = parseStandaloneMarker(trimmedVol, allowBareNumber: false) {
            return parsed.rawLabel
        }
        let trimmedRaw = rawVolumeLabel.trimmingCharacters(in: .whitespacesAndNewlines)
        if !trimmedRaw.isEmpty,
           let volNum = parseVolumeInput(trimmedVol),
           let parsedRaw = parseStandaloneMarker(trimmedRaw, allowBareNumber: false),
           parsedRaw.startNumber == volNum && parsedRaw.endNumber == nil {
            return trimmedRaw
        }
        return "卷\(trimmedVol)"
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
        let fallbackTitle = fallbackStem(from: originalFilename)
        guard let marker = parseVolumeMarker(volume, fallbackRawLabel: rawVolumeLabel) else {
            if !fallbackTitle.isEmpty { return fallbackTitle }
            return cleanSeries.isEmpty ? "未命名" : cleanSeries
        }
        let effectiveTemplate = adaptedTemplate(format.titleTemplate, preset: format.matchingPreset, marker: marker)
        let resolved = substitute(
            template: effectiveTemplate,
            series: cleanSeries.isEmpty ? "未命名系列" : cleanSeries,
            marker: marker,
            rawVolumeLabel: resolvedRawVolumeLabel(rawVolumeLabel, for: marker, rawInput: volume),
            title: nil,
            originalFilename: originalFilename,
            mediaFormat: mediaFormat
        ).trimmingCharacters(in: .whitespacesAndNewlines)
        return resolved.isEmpty ? "\(cleanSeries) - \(formattedDefaultLabel(marker))" : resolved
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
        guard let marker = parseVolumeMarker(volume, fallbackRawLabel: rawVolumeLabel) else {
            // Preserve original filename stem under "<Series>/" when volume/chapter is absent.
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
                volume: volume,
                rawVolumeLabel: rawVolumeLabel,
                originalFilename: originalFilename,
                mediaFormat: mediaFormat
            )

        let effectiveTemplate = adaptedTemplate(format.pathTemplate, preset: format.matchingPreset, marker: marker)
        let rawRendered = substitute(
            template: effectiveTemplate,
            series: cleanSeries,
            marker: marker,
            rawVolumeLabel: resolvedRawVolumeLabel(rawVolumeLabel, for: marker, rawInput: volume),
            title: resolvedTitle,
            originalFilename: originalFilename,
            mediaFormat: mediaFormat
        )
        return normalizeRelativePath(rawRendered, fallbackSeries: cleanSeries, marker: marker, ext: ext)
    }

    // MARK: - Chinese & Arabic Numeral Helpers

    static func parseVolumeInput(_ raw: String) -> Int? {
        parseVolumeMarker(raw)?.startNumber
    }

    static func parseChineseNumeral(_ text: String) -> Int? {
        let digits: [Character: Int] = [
            "〇": 0, "零": 0, "一": 1, "二": 2, "两": 2, "兩": 2,
            "三": 3, "四": 4, "五": 5, "六": 6, "七": 7, "八": 8, "九": 9
        ]
        let chars = Array(text.trimmingCharacters(in: .whitespacesAndNewlines))
        guard !chars.isEmpty else { return nil }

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
        if lower.range(of: #"^(?:19|20)\d{2}$"#, options: .regularExpression) != nil { return true }
        if lower.range(of: #"^\d{3,4}[pPxX]$"#, options: .regularExpression) != nil { return true }
        return false
    }

    private static func unitInfo(for token: String) -> (UnitKind, String) {
        let trimmed = token.trimmingCharacters(in: .whitespacesAndNewlines)
        let lower = trimmed.lowercased()
        if ["話", "话", "回", "集", "章"].contains(trimmed) {
            return (.chapter, trimmed)
        }
        if lower.hasPrefix("ch") || lower.hasPrefix("ep") {
            return (.chapter, "话")
        }
        if ["卷", "冊", "册", "部"].contains(trimmed) {
            return (.volume, trimmed)
        }
        return (.volume, "卷")
    }

    private static func parseNumberToken(_ token: String) -> Int? {
        let folded = token.trimmingCharacters(in: .whitespacesAndNewlines)
            .folding(options: .widthInsensitive, locale: Locale(identifier: "en_US_POSIX"))
        if let n = Int(folded), n > 0 { return n }
        return parseChineseNumeral(folded)
    }

    private static func parseStandaloneMarker(_ text: String, allowBareNumber: Bool) -> VolumeMarker? {
        let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return nil }
        let folded = trimmed.folding(options: .widthInsensitive, locale: Locale(identifier: "en_US_POSIX"))
        let fullRange = NSRange(folded.startIndex..., in: folded)

        // Range patterns first.
        if let m = standalonePrefixRangeRegex.firstMatch(in: folded, range: fullRange),
           let uR = Range(m.range(at: 1), in: folded),
           let sR = Range(m.range(at: 2), in: folded),
           let eR = Range(m.range(at: 3), in: folded),
           let start = parseNumberToken(String(folded[sR])),
           let end = parseNumberToken(String(folded[eR])),
           end >= start {
            let (kind, glyph) = unitInfo(for: String(folded[uR]))
            return VolumeMarker(unitKind: kind, startNumber: start, endNumber: end, rawLabel: trimmed, unitGlyph: glyph)
        }
        if let m = standaloneDiRangeRegex.firstMatch(in: folded, range: fullRange),
           let sR = Range(m.range(at: 1), in: folded),
           let eR = Range(m.range(at: 2), in: folded),
           let uR = Range(m.range(at: 3), in: folded),
           let start = parseNumberToken(String(folded[sR])),
           let end = parseNumberToken(String(folded[eR])),
           end >= start {
            let (kind, glyph) = unitInfo(for: String(folded[uR]))
            return VolumeMarker(unitKind: kind, startNumber: start, endNumber: end, rawLabel: trimmed, unitGlyph: glyph)
        }
        if let m = standaloneSuffixRangeRegex.firstMatch(in: folded, range: fullRange),
           let sR = Range(m.range(at: 1), in: folded),
           let eR = Range(m.range(at: 2), in: folded),
           let uR = Range(m.range(at: 3), in: folded),
           let start = parseNumberToken(String(folded[sR])),
           let end = parseNumberToken(String(folded[eR])),
           end >= start {
            let (kind, glyph) = unitInfo(for: String(folded[uR]))
            return VolumeMarker(unitKind: kind, startNumber: start, endNumber: end, rawLabel: trimmed, unitGlyph: glyph)
        }
        if let m = standaloneEnglishRangeRegex.firstMatch(in: folded, range: fullRange),
           let uR = Range(m.range(at: 1), in: folded),
           let sR = Range(m.range(at: 2), in: folded),
           let eR = Range(m.range(at: 3), in: folded),
           let start = Int(folded[sR]), start > 0,
           let end = Int(folded[eR]), end >= start {
            let (kind, glyph) = unitInfo(for: String(folded[uR]))
            return VolumeMarker(unitKind: kind, startNumber: start, endNumber: end, rawLabel: trimmed, unitGlyph: glyph)
        }

        // Single-number patterns.
        if let m = standalonePrefixSingleRegex.firstMatch(in: folded, range: fullRange),
           let uR = Range(m.range(at: 1), in: folded),
           let nR = Range(m.range(at: 2), in: folded),
           let start = parseNumberToken(String(folded[nR])) {
            let (kind, glyph) = unitInfo(for: String(folded[uR]))
            return VolumeMarker(unitKind: kind, startNumber: start, endNumber: nil, rawLabel: trimmed, unitGlyph: glyph)
        }
        if let m = standaloneDiSingleRegex.firstMatch(in: folded, range: fullRange),
           let nR = Range(m.range(at: 1), in: folded),
           let uR = Range(m.range(at: 2), in: folded),
           let start = parseNumberToken(String(folded[nR])) {
            let (kind, glyph) = unitInfo(for: String(folded[uR]))
            return VolumeMarker(unitKind: kind, startNumber: start, endNumber: nil, rawLabel: trimmed, unitGlyph: glyph)
        }
        if let m = standaloneSuffixSingleRegex.firstMatch(in: folded, range: fullRange),
           let nR = Range(m.range(at: 1), in: folded),
           let uR = Range(m.range(at: 2), in: folded),
           let start = parseNumberToken(String(folded[nR])) {
            let (kind, glyph) = unitInfo(for: String(folded[uR]))
            return VolumeMarker(unitKind: kind, startNumber: start, endNumber: nil, rawLabel: trimmed, unitGlyph: glyph)
        }
        if let m = standaloneEnglishSingleRegex.firstMatch(in: folded, range: fullRange),
           let uR = Range(m.range(at: 1), in: folded),
           let nR = Range(m.range(at: 2), in: folded),
           let start = Int(folded[nR]), start > 0 {
            let (kind, glyph) = unitInfo(for: String(folded[uR]))
            return VolumeMarker(unitKind: kind, startNumber: start, endNumber: nil, rawLabel: trimmed, unitGlyph: glyph)
        }

        if allowBareNumber,
           folded.range(of: #"^[0-9]{1,3}$"#, options: .regularExpression) != nil,
           let n = Int(folded), n > 0 {
            let padded = n < 10 ? String(format: "%02d", n) : String(n)
            return VolumeMarker(unitKind: .volume, startNumber: n, endNumber: nil, rawLabel: "卷\(padded)", unitGlyph: "卷")
        }
        return nil
    }

    private static func extractTrailingMarker(from text: String) -> (marker: VolumeMarker, remainder: String)? {
        let range = NSRange(text.startIndex..., in: text)

        // 1. Ranges first, then single explicit markers.
        for regex in [trailingCJKRangeRegex, trailingSeparatedRangeRegex, trailingCJKSingleRegex, trailingSeparatedSingleRegex] {
            if let match = regex.firstMatch(in: text, range: range),
               let labelRange = Range(match.range(at: 1), in: text) {
                let rawLabel = String(text[labelRange]).trimmingCharacters(in: .whitespacesAndNewlines)
                if let parsed = parseStandaloneMarker(rawLabel, allowBareNumber: false) {
                    let remainder = String(text[..<labelRange.lowerBound])
                    return (parsed, remainder)
                }
            }
        }

        // 2. Guarded bare trailing number fallback (never breaks an existing unit marker).
        if let match = trailingBareNumberRegex.firstMatch(in: text, range: range),
           let numRange = Range(match.range(at: 1), in: text),
           let fullRange = Range(match.range, in: text),
           let n = Int(text[numRange]), n > 0 {
            let remainder = String(text[..<fullRange.lowerBound]).trimmingCharacters(in: trailingSeparators)
            if !remainder.isEmpty {
                let remRange = NSRange(remainder.startIndex..., in: remainder)
                if unfinishedUnitTailRegex.firstMatch(in: remainder, range: remRange) == nil {
                    let padded = n < 10 ? String(format: "%02d", n) : String(n)
                    let marker = VolumeMarker(unitKind: .volume, startNumber: n, endNumber: nil, rawLabel: "卷\(padded)", unitGlyph: "卷")
                    return (marker, remainder)
                }
            }
        }
        return nil
    }

    private static func adaptedTemplate(_ template: String, preset: Preset?, marker: VolumeMarker) -> String {
        guard marker.unitKind == .chapter, let preset else { return template }
        switch preset {
        case .preserveVolume:
            return template
        case .paddedNumeric, .chineseVolume:
            return template.replacingOccurrences(of: "卷{vol", with: "\(marker.unitGlyph){vol")
        case .englishVol:
            return template.replacingOccurrences(of: "Vol.", with: "Ch.")
        }
    }

    private static func formatPaddedNumber(_ n: Int) -> String {
        n < 10 ? String(format: "%02d", n) : String(n)
    }

    private static func formattedDefaultLabel(_ marker: VolumeMarker) -> String {
        if !marker.rawLabel.isEmpty { return marker.rawLabel }
        if let end = marker.endNumber {
            return "\(marker.unitGlyph)\(formatPaddedNumber(marker.startNumber))-\(formatPaddedNumber(end))"
        }
        return "\(marker.unitGlyph)\(formatPaddedNumber(marker.startNumber))"
    }

    private static func resolvedRawVolumeLabel(_ rawLabel: String, for marker: VolumeMarker, rawInput: String) -> String {
        // If the user explicitly typed a unit/range marker into the volume field, honor it verbatim.
        let trimmedInput = rawInput.trimmingCharacters(in: .whitespacesAndNewlines)
        if let parsedInput = parseStandaloneMarker(trimmedInput, allowBareNumber: false),
           parsedInput.startNumber == marker.startNumber && parsedInput.endNumber == marker.endNumber {
            return trimmedInput
        }
        let trimmedRaw = rawLabel.trimmingCharacters(in: .whitespacesAndNewlines)
        if !trimmedRaw.isEmpty,
           let parsedRaw = parseStandaloneMarker(trimmedRaw, allowBareNumber: false),
           parsedRaw.startNumber == marker.startNumber && parsedRaw.endNumber == marker.endNumber {
            return trimmedRaw
        }
        if !marker.rawLabel.isEmpty {
            return marker.rawLabel
        }
        if marker.endNumber == nil && parseChineseNumeral(trimmedInput) == marker.startNumber {
            return "\(marker.unitGlyph)\(toChineseNumeral(marker.startNumber))"
        }
        if marker.endNumber == nil && !trimmedRaw.isEmpty && trimmedRaw.range(of: chineseNumeralPattern, options: .regularExpression) != nil {
            return "\(marker.unitGlyph)\(toChineseNumeral(marker.startNumber))"
        }
        return formattedDefaultLabel(marker)
    }

    private static func substitute(
        template: String,
        series: String,
        marker: VolumeMarker,
        rawVolumeLabel: String,
        title: String?,
        originalFilename: String,
        mediaFormat: ShioriIngest.MediaFormat
    ) -> String {
        let volPlain: String
        let volPadded: String
        let volChinese: String
        if let end = marker.endNumber {
            volPlain = "\(marker.startNumber)-\(end)"
            volPadded = "\(formatPaddedNumber(marker.startNumber))-\(formatPaddedNumber(end))"
            volChinese = "\(toChineseNumeral(marker.startNumber))-\(toChineseNumeral(end))"
        } else {
            volPlain = String(marker.startNumber)
            volPadded = formatPaddedNumber(marker.startNumber)
            volChinese = toChineseNumeral(marker.startNumber)
        }
        let stem = fallbackStem(from: originalFilename)
        var result = template
        result = result.replacingOccurrences(of: "{series}", with: series)
        result = result.replacingOccurrences(of: "{unit}", with: marker.unitGlyph)
        result = result.replacingOccurrences(of: "{vol02}", with: volPadded)
        result = result.replacingOccurrences(of: "{vol_cn}", with: volChinese)
        result = result.replacingOccurrences(of: "{vol_raw}", with: rawVolumeLabel)
        result = result.replacingOccurrences(of: "{vol}", with: volPlain)
        result = result.replacingOccurrences(of: "{volume}", with: volPlain)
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
        marker: VolumeMarker,
        ext: String
    ) -> String {
        let normalizedSlashes = rawPath.replacingOccurrences(of: "\\", with: "/")
        let rawSegments = normalizedSlashes.split(separator: "/", omittingEmptySubsequences: true)
        var segments = rawSegments.compactMap { seg -> String? in
            let cleaned = sanitizeSegment(String(seg), fallback: "")
            return cleaned.isEmpty ? nil : cleaned
        }
        if segments.isEmpty {
            let fallbackName = "\(fallbackSeries) - \(formattedDefaultLabel(marker)).\(ext)"
            return "\(fallbackSeries)/\(sanitizeSegment(fallbackName, fallback: "volume.\(ext)"))"
        }

        var last = segments.removeLast()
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
