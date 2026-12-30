import CryptoKit
import Foundation

nonisolated enum ShioriIngest {
    static let defaultBackend = "openlist-115"
    static let maxCoverBytes = 4 * 1024 * 1024
    static let maxComicInfoBytes = 1024 * 1024
    static let maxBatchCount = 200

    enum MediaFormat: String, Codable, CaseIterable, Equatable, Sendable {
        case cbz
        case epub

        var fileExtension: String { rawValue }
        var label: String {
            switch self {
            case .cbz: "漫画 CBZ"
            case .epub: "小说 EPUB"
            }
        }
    }

    enum SerialCooldown: Int, CaseIterable, Identifiable, Codable, Sendable {
        case none = 0
        case short = 2
        case medium = 5
        case long = 10

        static let defaultsKey = "Shiori.Ingest.serialCooldownSeconds.v1"
        static let rateLimitBackoffSeconds = 15

        var id: Int { rawValue }

        var label: String {
            switch self {
            case .none: "无间隔"
            case .short: "2 秒"
            case .medium: "5 秒"
            case .long: "10 秒"
            }
        }

        static func load(defaults: UserDefaults = .standard) -> Self {
            guard defaults.object(forKey: defaultsKey) != nil,
                  let saved = Self(rawValue: defaults.integer(forKey: defaultsKey)) else {
                return .short
            }
            return saved
        }

        func save(defaults: UserDefaults = .standard) {
            defaults.set(rawValue, forKey: Self.defaultsKey)
        }
    }

    enum Failure: LocalizedError, Equatable {
        case invalidRequest(String)
        case permission
        case conflict
        case verificationFailed
        case storageUnavailable
        case rateLimited
        case invalidResponse

        var errorDescription: String? {
            switch self {
            case .invalidRequest(let reason):
                return reason
            case .permission:
                return "当前设备令牌没有入库写入权限，请使用具有 write 权限的设备令牌。"
            case .conflict:
                return "入库任务发生冲突（目标路径、书目或幂等键已存在不同内容），请核对后再新建任务。"
            case .verificationFailed:
                return "远端对象核验失败：文件大小或 SHA-256 摘要与本地文件不一致，未发布。"
            case .storageUnavailable:
                return "服务端存储适配器当前不可用或不支持对象核验，请稍后重试。"
            case .rateLimited:
                return "上传触发 OpenList / 115 限流或并发保护（429）。已暂停后续队列，请适当增大串行间隔后重试剩余卷。"
            case .invalidResponse:
                return "服务端返回的入库任务响应无效，请检查服务端版本。"
            }
        }
    }

    struct ComicInfoMetadata: Equatable, Sendable {
        var title: String = ""
        var series: String = ""
        var volume: String = ""
        var writer: String = ""
    }

    struct Request: Encodable, Equatable, Sendable {
        let series_id: String?
        let series_legacy_id: String
        let series_feed: String
        let series_title: String
        let series_position: Int
        let series_category: String?
        let book_legacy_id: String?
        let title: String
        let writer: String
        let volume: String
        let position: Int
        let source_mtime: Double
        let backend: String
        let relative_path: String
        let format: String?
        let pages: Int
        let characters: Int?
        let expected_size: Int64
        let expected_digest: String
        let cover_jpeg: Data

        init(
            series_id: String?,
            series_legacy_id: String,
            series_feed: String,
            series_title: String,
            series_position: Int,
            series_category: String? = nil,
            book_legacy_id: String?,
            title: String,
            writer: String,
            volume: String,
            position: Int,
            source_mtime: Double,
            backend: String,
            relative_path: String,
            format: String? = nil,
            pages: Int,
            characters: Int? = nil,
            expected_size: Int64,
            expected_digest: String,
            cover_jpeg: Data
        ) {
            self.series_id = series_id
            self.series_legacy_id = series_legacy_id
            self.series_feed = series_feed
            self.series_title = series_title
            self.series_position = series_position
            let cleanCategory = series_category?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
            self.series_category = cleanCategory.isEmpty ? nil : cleanCategory
            self.book_legacy_id = book_legacy_id
            self.title = title
            self.writer = writer
            self.volume = volume
            self.position = position
            self.source_mtime = source_mtime
            self.backend = backend
            self.relative_path = relative_path
            let cleanFormat = format?.trimmingCharacters(in: .whitespacesAndNewlines).lowercased() ?? ""
            self.format = (cleanFormat.isEmpty || cleanFormat == MediaFormat.cbz.rawValue) ? nil : cleanFormat
            self.pages = pages
            self.characters = (characters ?? 0) > 0 ? characters : nil
            self.expected_size = expected_size
            self.expected_digest = expected_digest
            self.cover_jpeg = cover_jpeg
        }

        var resolvedFormat: MediaFormat {
            if let format, let parsed = MediaFormat(rawValue: format.lowercased()) {
                return parsed
            }
            return .cbz
        }

        func validate() throws {
            guard !series_title.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else {
                throw Failure.invalidRequest("请填写系列名称。")
            }
            if let series_category, series_category.utf8.count > 64 {
                throw Failure.invalidRequest("系列分类名称不能超过 64 字节。")
            }
            guard series_position >= 1 else {
                throw Failure.invalidRequest("系列排序必须大于等于 1。")
            }
            guard !title.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else {
                throw Failure.invalidRequest("请填写单卷标题。")
            }
            guard position >= 1 else {
                throw Failure.invalidRequest("卷内排序必须大于等于 1。")
            }
            if let format, MediaFormat(rawValue: format) == nil {
                throw Failure.invalidRequest("不支持的媒体格式：\(format)。")
            }
            if resolvedFormat == .cbz {
                guard pages >= 1 else {
                    throw Failure.invalidRequest("CBZ 至少需要包含 1 页可读图片。")
                }
            } else {
                guard (characters ?? 0) >= 1 || pages >= 1 else {
                    throw Failure.invalidRequest("小说 EPUB 至少需要包含可读正文内容。")
                }
            }
            guard source_mtime >= 0 else {
                throw Failure.invalidRequest("文件修改时间无效。")
            }
            guard !backend.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else {
                throw Failure.invalidRequest("请填写存储后端名称（如 openlist-115）。")
            }
            guard ShioriIngest.isValidRelativePath(relative_path) else {
                throw Failure.invalidRequest("目标相对路径不合法：禁止以 / 开头、包含反斜杠或 .. 越界段。")
            }
            guard expected_size > 0 else {
                throw Failure.invalidRequest("本地文件大小无效。")
            }
            guard ShioriIngest.isValidSHA256Hex(expected_digest) else {
                throw Failure.invalidRequest("SHA-256 摘要格式无效。")
            }
            guard !cover_jpeg.isEmpty, cover_jpeg.count <= ShioriIngest.maxCoverBytes else {
                throw Failure.invalidRequest("封面 JPEG 为空或超过 4 MiB。")
            }
            if series_id == nil || series_id?.isEmpty == true {
                guard !series_legacy_id.isEmpty, !series_feed.isEmpty else {
                    throw Failure.invalidRequest("新建系列缺少稳定的系列标识。")
                }
            }
        }
    }

    struct Job: Decodable, Equatable, Sendable {
        enum Status: String, Codable, Equatable, Sendable {
            case pending, published, failed, conflict
        }

        let id: String
        let idempotency_key: String
        let status: Status
        let error_code: String?
        let book_id: String?
        let series_id: String?
        let created_at: Int64
        let updated_at: Int64
    }

    struct ErrorEnvelope: Decodable, Sendable {
        let error: String
    }

    struct TargetQuery: Encodable, Hashable, Sendable {
        let series_title: String
        let backend: String
        let format: MediaFormat

        init(_ draft: BatchDraft) {
            series_title = draft.seriesTitle.trimmingCharacters(in: .whitespacesAndNewlines)
            backend = draft.backend.trimmingCharacters(in: .whitespacesAndNewlines)
            format = draft.format
        }
    }

    struct ImportTarget: Decodable, Equatable, Sendable {
        let series_id: String
        let directory: String
    }

    enum TargetLookup: Equatable, Sendable {
        case found([ImportTarget])
        case legacy
        case incompatible
        case failed

        static func decode(_ data: Data, library: ShioriServerLibrary) throws -> Self {
            let targets = try JSONDecoder().decode([ImportTarget].self, from: data)
            guard targets.count <= 64, targets.allSatisfy({ target in
                library.validID(target.series_id) && (target.directory.isEmpty ||
                    (ShioriIngest.isValidRelativePath(target.directory) &&
                     !target.directory.split(separator: "/").contains { $0.hasPrefix(".") }))
            }) else { throw Failure.invalidResponse }
            return .found(targets)
        }

        func selected(_ choice: ImportTarget?) -> ImportTarget? {
            guard case .found(let targets) = self else { return nil }
            if targets.count == 1 { return targets.first }
            guard let choice, targets.contains(choice) else { return nil }
            return choice
        }

        func ready(_ choice: ImportTarget?) -> Bool {
            switch self {
            case .failed, .incompatible, .legacy: false
            case .found(let targets): targets.isEmpty || selected(choice) != nil
            }
        }
    }

    /// Pure-Foundation editable draft for single and batch M3/M5 ingest queues.
    struct BatchDraft: Identifiable, Equatable, Sendable {
        let id: UUID
        let originalFilename: String
        let format: MediaFormat
        let sha256: String
        var seriesTitle: String
        var seriesCategory: String
        var seriesPosition: Int
        var title: String
        var writer: String
        var volume: String
        var rawVolumeLabel: String
        var bookPosition: Int
        var backend: String
        var relativePath: String

        func applyingDirectory(
            _ target: ImportTarget?,
            manual: Bool,
            namingFormat: ShioriIngestNaming.Format = .default
        ) -> Self {
            guard !manual else { return self }
            var result = self
            let suggested = ShioriIngest.suggestedRelativePath(
                seriesTitle: seriesTitle,
                volume: volume,
                rawVolumeLabel: rawVolumeLabel,
                title: title,
                originalFilename: originalFilename,
                format: format,
                namingFormat: namingFormat
            )
            if let target, let name = suggested.split(separator: "/").last {
                result.relativePath = target.directory.isEmpty ? String(name) : target.directory + "/" + name
            } else {
                result.relativePath = suggested
            }
            return result
        }

        init(
            id: UUID = UUID(),
            originalFilename: String,
            format: MediaFormat = .cbz,
            sha256: String,
            seriesTitle: String,
            seriesCategory: String = "",
            seriesPosition: Int = 1,
            title: String,
            writer: String = "",
            volume: String = "",
            rawVolumeLabel: String = "",
            bookPosition: Int = 1,
            backend: String = ShioriIngest.defaultBackend,
            relativePath: String? = nil,
            namingFormat: ShioriIngestNaming.Format = .default
        ) {
            self.id = id
            self.originalFilename = originalFilename
            self.format = format
            self.sha256 = sha256
            self.seriesTitle = seriesTitle
            self.seriesCategory = seriesCategory
            self.seriesPosition = max(1, seriesPosition)
            self.title = title
            self.writer = writer
            self.volume = volume
            self.rawVolumeLabel = rawVolumeLabel
            self.bookPosition = max(1, bookPosition)
            self.backend = backend
            self.relativePath = relativePath ?? ShioriIngest.suggestedRelativePath(
                seriesTitle: seriesTitle,
                volume: volume,
                rawVolumeLabel: rawVolumeLabel,
                title: title,
                originalFilename: originalFilename,
                format: format,
                namingFormat: namingFormat
            )
        }
    }

    struct BatchConflict: Equatable, Sendable {
        enum Kind: Equatable, Sendable {
            case duplicateRelativePath(String)
            case duplicateSeriesVolume(series: String, volume: String)
            case samePathDifferentContent(String)
        }
        let kind: Kind
        let itemIDs: [UUID]

        var message: String {
            switch kind {
            case .duplicateRelativePath(let path):
                return "存在完全相同的目标相对路径「\(path)」，请区分文件名或卷号。"
            case .duplicateSeriesVolume(let series, let volume):
                return "系列「\(series)」中存在重复卷号「\(volume)」，请确认是否为不同版本。"
            case .samePathDifferentContent(let path):
                return "目标路径「\(path)」对应了不同 SHA-256 的文件，禁止静默覆盖。"
            }
        }
    }

    enum BatchPlan {
        /// Applies unified series metadata across either the entire batch or only items matching `matchingSeries`,
        /// while never auto-filling missing volume numbers.
        static func applyOverrides(
            to items: [BatchDraft],
            seriesTitle: String? = nil,
            writer: String? = nil,
            category: String? = nil,
            backend: String? = nil,
            regeneratePaths: Bool = true,
            namingFormat: ShioriIngestNaming.Format = .default,
            regenerateTitles: Bool = false,
            matchingSeries: String? = nil
        ) -> [BatchDraft] {
            let cleanSeries = seriesTitle?.trimmingCharacters(in: .whitespacesAndNewlines)
            let cleanWriter = writer?.trimmingCharacters(in: .whitespacesAndNewlines)
            let cleanCategory = category?.trimmingCharacters(in: .whitespacesAndNewlines)
            let cleanBackend = backend?.trimmingCharacters(in: .whitespacesAndNewlines)
            let scopeFilter = matchingSeries?.trimmingCharacters(in: .whitespacesAndNewlines)

            return items.enumerated().map { index, item in
                if let scopeFilter, !scopeFilter.isEmpty,
                   item.seriesTitle.trimmingCharacters(in: .whitespacesAndNewlines) != scopeFilter {
                    return item
                }
                var next = item
                if let cleanSeries, !cleanSeries.isEmpty {
                    next.seriesTitle = cleanSeries
                    // Plan constraint: 缺卷号不自动补写! Keep next.volume untouched.
                }
                if let cleanWriter, !cleanWriter.isEmpty {
                    next.writer = cleanWriter
                }
                if let cleanCategory {
                    next.seriesCategory = cleanCategory
                }
                if let cleanBackend, !cleanBackend.isEmpty {
                    next.backend = cleanBackend
                }
                if let parsedVol = ShioriIngestNaming.parseVolumeInput(next.volume) {
                    next.bookPosition = parsedVol
                } else if next.bookPosition < 1 {
                    next.bookPosition = index + 1
                }
                if regenerateTitles, !next.volume.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                    next.title = ShioriIngestNaming.renderTitle(
                        format: namingFormat,
                        seriesTitle: next.seriesTitle,
                        volume: next.volume,
                        rawVolumeLabel: next.rawVolumeLabel,
                        originalFilename: next.originalFilename,
                        mediaFormat: next.format
                    )
                }
                if regeneratePaths {
                    next.relativePath = ShioriIngest.suggestedRelativePath(
                        seriesTitle: next.seriesTitle,
                        volume: next.volume,
                        rawVolumeLabel: next.rawVolumeLabel,
                        title: next.title,
                        originalFilename: next.originalFilename,
                        format: next.format,
                        namingFormat: namingFormat
                    )
                }
                return next
            }
        }

        /// Detects duplicate target paths, same-path-different-SHA conflicts, and duplicate volume numbers within a batch.
        static func detectConflicts(in items: [BatchDraft]) -> [BatchConflict] {
            var conflicts: [BatchConflict] = []
            var byPath: [String: [BatchDraft]] = [:]
            var bySeriesVolume: [String: [BatchDraft]] = [:]

            for item in items {
                let path = item.relativePath.trimmingCharacters(in: .whitespacesAndNewlines)
                if !path.isEmpty {
                    byPath[path, default: []].append(item)
                }
                let series = item.seriesTitle.trimmingCharacters(in: .whitespacesAndNewlines)
                let vol = item.volume.trimmingCharacters(in: .whitespacesAndNewlines)
                if !series.isEmpty, !vol.isEmpty {
                    bySeriesVolume["\(series)\u{0}\(vol)", default: []].append(item)
                }
            }

            for path in byPath.keys.sorted() {
                guard let group = byPath[path], group.count > 1 else { continue }
                let distinctHashes = Set(group.map(\.sha256))
                let ids = group.map(\.id)
                if distinctHashes.count > 1 {
                    conflicts.append(BatchConflict(kind: .samePathDifferentContent(path), itemIDs: ids))
                } else {
                    conflicts.append(BatchConflict(kind: .duplicateRelativePath(path), itemIDs: ids))
                }
            }

            for key in bySeriesVolume.keys.sorted() {
                guard let group = bySeriesVolume[key], group.count > 1 else { continue }
                let parts = key.split(separator: "\u{0}", maxSplits: 1, omittingEmptySubsequences: false)
                let series = String(parts[0])
                let volume = parts.count > 1 ? String(parts[1]) : ""
                conflicts.append(BatchConflict(kind: .duplicateSeriesVolume(series: series, volume: volume), itemIDs: group.map(\.id)))
            }
            return conflicts
        }
    }

    static func importsURL(in library: ShioriServerLibrary) -> URL {
        library.base.appendingPathComponent("api/v1/imports")
    }

    static func importURL(id: String, in library: ShioriServerLibrary) throws -> URL {
        guard library.validID(id) else { throw Failure.invalidResponse }
        return library.base.appendingPathComponent("api/v1/imports/\(id)")
    }

    static func uploadURL(id: String, in library: ShioriServerLibrary) throws -> URL {
        try importURL(id: id, in: library).appendingPathComponent("upload")
    }

    static func uploadNeeded(status: Int, data: Data) throws -> Bool {
        struct Probe: Decodable { let needed: Bool }
        guard data.count <= 64 * 1024 else { throw Failure.invalidResponse }
        switch status {
        case 200:
            guard let result = try? JSONDecoder().decode(Probe.self, from: data) else { throw Failure.invalidResponse }
            return result.needed
        case 401, 403: throw Failure.permission
        case 404, 405, 501:
            throw Failure.invalidRequest("请确认任务存在，升级 Shiori Server 并启用 -openlist-uploads，或手动上传后核验。")
        case 400: throw Failure.invalidRequest("请检查登记的存储后端、文件扩展名、大小和摘要。")
        case 409: throw Failure.invalidRequest("目标文件或任务冲突，未覆盖远端文件。请核对已登记的路径。")
        case 413: throw Failure.invalidRequest("文件超过服务端或反向代理的上传限制。")
        case 422: throw Failure.invalidRequest("上传文件与登记时的大小或摘要不符，请重新选择原文件。")
        case 429: throw Failure.invalidRequest("服务端正在上传其他卷，请稍后重试。")
        case 502:
            if (try? JSONDecoder().decode(ErrorEnvelope.self, from: data))?.error == "storage_write_denied" {
                throw Failure.invalidRequest("OpenList 拒绝访问，请检查挂载的读写和目录刷新权限。")
            }
            fallthrough
        default: throw Failure.invalidRequest("上传状态未确认，请稍后重试。重试前会先检查远端文件。")
        }
    }

    static func completeImportURL(id: String, in library: ShioriServerLibrary) throws -> URL {
        guard library.validID(id) else { throw Failure.invalidResponse }
        return library.base.appendingPathComponent("api/v1/imports/\(id)/complete")
    }

    static func decodeJob(_ data: Data) throws -> Job {
        guard let job = try? JSONDecoder().decode(Job.self, from: data),
              !job.id.isEmpty, !job.idempotency_key.isEmpty else {
            throw Failure.invalidResponse
        }
        return job
    }

    static func failureForConflict(_ data: Data) -> Failure {
        if let envelope = try? JSONDecoder().decode(ErrorEnvelope.self, from: data),
           envelope.error == "verification_failed" {
            return .verificationFailed
        }
        return .conflict
    }

    static func isValidRelativePath(_ path: String) -> Bool {
        let trimmed = path.trimmingCharacters(in: .whitespacesAndNewlines)
        guard trimmed == path, !path.isEmpty, path.utf8.count <= 512 else { return false }
        guard !path.hasPrefix("/"), !path.hasSuffix("/"), !path.contains("\\") else { return false }
        if path.unicodeScalars.contains(where: { $0.value < 0x20 || $0.value == 0x7f }) { return false }
        let segments = path.split(separator: "/", omittingEmptySubsequences: false)
        guard !segments.isEmpty else { return false }
        for segment in segments {
            if segment.isEmpty || segment == "." || segment == ".." { return false }
        }
        return true
    }

    static func isValidSHA256Hex(_ value: String) -> Bool {
        guard value.utf8.count == 64 else { return false }
        return value.utf8.allSatisfy { ($0 >= 48 && $0 <= 57) || ($0 >= 97 && $0 <= 102) }
    }

    /// Deterministic legacy identifiers for a newly created series, matching historical 12-hex style.
    /// Novel series use a distinct namespace prefix so comic and novel identities never collide.
    static func seriesIdentity(for seriesTitle: String, format: MediaFormat = .cbz) -> (legacyID: String, feed: String) {
        let normalized = seriesTitle.trimmingCharacters(in: .whitespacesAndNewlines)
        let seed = format == .cbz ? normalized : "epub:\(normalized)"
        let digest = SHA256.hash(data: Data(seed.utf8))
        let short = digest.prefix(6).map { String(format: "%02x", $0) }.joined()
        let prefix = format == .cbz ? "urn:comic:series:" : "urn:novel:series:"
        let feedPrefix = format == .cbz ? "series/" : "series/novel-"
        return ("\(prefix)\(short)", "\(feedPrefix)\(short).xml")
    }

    /// Stable per-content+path idempotency key so retrying the same registration replays the same job.
    static func idempotencyKey(sha256: String, relativePath: String, format: MediaFormat = .cbz) -> String {
        let pathDigest = SHA256.hash(data: Data(relativePath.utf8))
        let shortPath = pathDigest.prefix(8).map { String(format: "%02x", $0) }.joined()
        let shortContent = String(sha256.prefix(24))
        return "mac-\(format.rawValue)-\(shortContent)-\(shortPath)"
    }

    /// Suggests a normalized relative path according to the active naming format when a volume number is known,
    /// otherwise preserves the original filename stem under "<Series>/".
    static func suggestedRelativePath(
        seriesTitle: String,
        volume: String,
        rawVolumeLabel: String = "",
        title: String? = nil,
        originalFilename: String,
        format: MediaFormat = .cbz,
        namingFormat: ShioriIngestNaming.Format = .default
    ) -> String {
        ShioriIngestNaming.renderRelativePath(
            format: namingFormat,
            seriesTitle: seriesTitle,
            volume: volume,
            rawVolumeLabel: rawVolumeLabel,
            title: title,
            originalFilename: originalFilename,
            mediaFormat: format
        )
    }

    /// Generates standard UTF-8 ComicInfo.xml for lossless image-EPUB -> CBZ packaging.
    static func writeComicInfoXML(_ metadata: ComicInfoMetadata, pageCount: Int) -> Data {
        func escape(_ text: String) -> String {
            text
                .replacingOccurrences(of: "&", with: "&amp;")
                .replacingOccurrences(of: "<", with: "&lt;")
                .replacingOccurrences(of: ">", with: "&gt;")
                .replacingOccurrences(of: "\"", with: "&quot;")
                .replacingOccurrences(of: "'", with: "&apos;")
        }
        var lines = [
            #"<?xml version="1.0" encoding="UTF-8"?>"#,
            "<ComicInfo>"
        ]
        let cleanTitle = metadata.title.trimmingCharacters(in: .whitespacesAndNewlines)
        let cleanSeries = metadata.series.trimmingCharacters(in: .whitespacesAndNewlines)
        let cleanVolume = metadata.volume.trimmingCharacters(in: .whitespacesAndNewlines)
        let cleanWriter = metadata.writer.trimmingCharacters(in: .whitespacesAndNewlines)
        if !cleanTitle.isEmpty { lines.append("  <Title>\(escape(cleanTitle))</Title>") }
        if !cleanSeries.isEmpty { lines.append("  <Series>\(escape(cleanSeries))</Series>") }
        if !cleanVolume.isEmpty { lines.append("  <Number>\(escape(cleanVolume))</Number>") }
        if !cleanWriter.isEmpty { lines.append("  <Writer>\(escape(cleanWriter))</Writer>") }
        if pageCount > 0 { lines.append("  <PageCount>\(pageCount)</PageCount>") }
        lines.append("</ComicInfo>")
        return Data(lines.joined(separator: "\n").utf8)
    }

    /// Parses optional ComicInfo.xml safely without resolving external entities.
    static func parseComicInfoXML(_ data: Data) -> ComicInfoMetadata? {
        guard !data.isEmpty, data.count <= maxComicInfoBytes else { return nil }
        let parser = XMLParser(data: data)
        parser.shouldResolveExternalEntities = false
        parser.shouldProcessNamespaces = false
        let delegate = ComicInfoParserDelegate()
        parser.delegate = delegate
        guard parser.parse() else { return nil }
        return delegate.metadata
    }
}

private nonisolated final class ComicInfoParserDelegate: NSObject, XMLParserDelegate {
    var metadata = ShioriIngest.ComicInfoMetadata()
    private var currentElement = ""
    private var buffer = ""
    private var depth = 0

    func parser(_ parser: XMLParser, didStartElement elementName: String, namespaceURI: String?,
                qualifiedName qName: String?, attributes attributeDict: [String: String] = [:]) {
        depth += 1
        if depth == 2 {
            currentElement = elementName
            buffer = ""
        }
    }

    func parser(_ parser: XMLParser, foundCharacters string: String) {
        if depth == 2, !currentElement.isEmpty {
            buffer += string
        }
    }

    func parser(_ parser: XMLParser, didEndElement elementName: String, namespaceURI: String?, qualifiedName qName: String?) {
        if depth == 2, elementName == currentElement {
            let value = buffer.trimmingCharacters(in: .whitespacesAndNewlines)
            switch currentElement {
            case "Title": metadata.title = value
            case "Series": metadata.series = value
            case "Number": metadata.volume = value
            case "Writer": metadata.writer = value
            default: break
            }
            currentElement = ""
            buffer = ""
        }
        depth = max(0, depth - 1)
    }
}

/// Durable client-side record of an ingest job so Mac can recover after disconnects or restarts.
/// Scoped by hashed server identity; never persists tokens or server URLs.
nonisolated struct ShioriIngestRecord: Codable, Equatable, Identifiable, Sendable {
    let id: String
    let idempotencyKey: String
    let title: String
    let seriesTitle: String
    let relativePath: String
    let backend: String
    let expectedSize: Int64
    let sha256Prefix: String
    var status: ShioriIngest.Job.Status
    var errorCode: String?
    var bookID: String?
    var updatedAt: Int64
    var format: ShioriIngest.MediaFormat? = nil
    var category: String? = nil
}

@MainActor
struct ShioriIngestStore {
    let key: String
    let defaults: UserDefaults

    init?(library: ShioriServerLibrary, defaults: UserDefaults = .standard) {
        guard let scope = OPDSLocalIdentity.directoryKey(url: library.root, account: "", authentication: .bearer) else { return nil }
        key = "ShioriServer.ingestJobs.v1." + scope
        self.defaults = defaults
    }

    var records: [ShioriIngestRecord] {
        guard let data = defaults.data(forKey: key),
              let decoded = try? JSONDecoder().decode([ShioriIngestRecord].self, from: data) else {
            return []
        }
        return decoded
    }

    func upsert(_ record: ShioriIngestRecord) {
        var current = records
        if let index = current.firstIndex(where: { $0.id == record.id }) {
            current[index] = record
        } else {
            current.insert(record, at: 0)
        }
        save(Array(current.prefix(120)))
    }

    func update(job: ShioriIngest.Job) {
        var current = records
        guard let index = current.firstIndex(where: { $0.id == job.id }) else { return }
        current[index].status = job.status
        current[index].errorCode = job.error_code
        if let bookID = job.book_id, !bookID.isEmpty {
            current[index].bookID = bookID
        }
        current[index].updatedAt = job.updated_at
        save(current)
    }

    func remove(id: String) {
        let filtered = records.filter { $0.id != id }
        save(filtered)
    }

    private func save(_ items: [ShioriIngestRecord]) {
        guard let encoded = try? JSONEncoder().encode(items) else { return }
        defaults.set(encoded, forKey: key)
    }
}
