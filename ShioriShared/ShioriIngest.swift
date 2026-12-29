import CryptoKit
import Foundation

nonisolated enum ShioriIngest {
    static let defaultBackend = "openlist-115"
    static let maxCoverBytes = 4 * 1024 * 1024
    static let maxComicInfoBytes = 1024 * 1024

    enum Failure: LocalizedError, Equatable {
        case invalidRequest(String)
        case permission
        case conflict
        case verificationFailed
        case storageUnavailable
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
                return "远端对象核验失败：文件大小或 SHA-256 摘要与本地 CBZ 不一致，未发布。"
            case .storageUnavailable:
                return "服务端存储适配器当前不可用或不支持对象核验，请稍后重试。"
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
        let book_legacy_id: String?
        let title: String
        let writer: String
        let volume: String
        let position: Int
        let source_mtime: Double
        let backend: String
        let relative_path: String
        let pages: Int
        let expected_size: Int64
        let expected_digest: String
        let cover_jpeg: Data

        func validate() throws {
            guard !series_title.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else {
                throw Failure.invalidRequest("请填写系列名称。")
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
            guard pages >= 1 else {
                throw Failure.invalidRequest("CBZ 至少需要包含 1 页可读图片。")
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
                throw Failure.invalidRequest("本地 CBZ 文件大小无效。")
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

    static func importsURL(in library: ShioriServerLibrary) -> URL {
        library.base.appendingPathComponent("api/v1/imports")
    }

    static func importURL(id: String, in library: ShioriServerLibrary) throws -> URL {
        guard library.validID(id) else { throw Failure.invalidResponse }
        return library.base.appendingPathComponent("api/v1/imports/\(id)")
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
    static func seriesIdentity(for seriesTitle: String) -> (legacyID: String, feed: String) {
        let normalized = seriesTitle.trimmingCharacters(in: .whitespacesAndNewlines)
        let digest = SHA256.hash(data: Data(normalized.utf8))
        let short = digest.prefix(6).map { String(format: "%02x", $0) }.joined()
        return ("urn:comic:series:\(short)", "series/\(short).xml")
    }

    /// Stable per-content+path idempotency key so retrying the same registration replays the same job.
    static func idempotencyKey(sha256: String, relativePath: String) -> String {
        let pathDigest = SHA256.hash(data: Data(relativePath.utf8))
        let shortPath = pathDigest.prefix(8).map { String(format: "%02x", $0) }.joined()
        let shortContent = String(sha256.prefix(24))
        return "mac-cbz-\(shortContent)-\(shortPath)"
    }

    /// Suggests "<Series>/<Series> - 卷01.cbz" when a volume number is known,
    /// otherwise preserves the original filename under "<Series>/".
    static func suggestedRelativePath(seriesTitle: String, volume: String, originalFilename: String) -> String {
        let cleanSeries = sanitizeSegment(seriesTitle, fallback: "未命名系列")
        let trimmedVolume = volume.trimmingCharacters(in: .whitespacesAndNewlines)
        let filename: String
        if let number = Int(trimmedVolume), number > 0 {
            let padded = number < 10 ? String(format: "%02d", number) : String(number)
            filename = sanitizeSegment("\(cleanSeries) - 卷\(padded).cbz", fallback: "volume.cbz")
        } else {
            let base = originalFilename.lowercased().hasSuffix(".cbz") ? originalFilename : originalFilename + ".cbz"
            filename = sanitizeSegment(base, fallback: "volume.cbz")
        }
        return "\(cleanSeries)/\(filename)"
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
        save(Array(current.prefix(50)))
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
