import Foundation

/// Pure-Foundation validation and local persistence for opt-in custom source index URLs.
/// Network catalog loading and package verification extend this type in CommunityCustomIndex.swift.
nonisolated enum CommunityCustomIndex {
    static let maxCount = 20
    static let maxAddressBytes = 2048

    enum Failure: LocalizedError {
        case address, transport, invalid, mismatch, limit, removed, changed
        var errorDescription: String? {
            switch self {
            case .address: "请填写不含账号、查询参数或片段的 HTTPS 索引地址。只支持标准端口和同站下载。"
            case .transport: "无法访问该地址。请检查网络与地址；不接受重定向。"
            case .invalid: "无法读取新版图源索引，或其中的图源标识重复。"
            case .mismatch: "文件的图源标识或版本与索引不符，已取消安装。"
            case .limit: "索引数量超过上限（最多 \(CommunityCustomIndex.maxCount) 个），或下载内容超过上限。"
            case .removed: "此索引已移除，请重新添加后再预览。"
            case .changed: "安装来源、版本或接口类型不匹配，未替换原图源。请刷新索引后重试。"
            }
        }
    }

    struct ImportResult: Equatable, Sendable {
        let added: [URL]
        let alreadySavedCount: Int
    }

    private static let key = "shiori.customSourceIndexes.v1"
    static let changed = Notification.Name("CommunityCustomIndex.changed")

    static func address(_ input: String) throws -> URL {
        let text = input.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !text.isEmpty, text.utf8.count <= maxAddressBytes, !text.contains("\\"), !text.contains("\0"),
              let url = URL(string: text, encodingInvalidCharacters: false), url.scheme?.lowercased() == "https",
              let host = url.host?.lowercased(), host.contains("."), !host.hasSuffix(".local"),
              !host.hasSuffix("."), !host.contains(":"), host.last?.isLetter == true,
              url.user == nil, url.password == nil, url.query == nil, url.fragment == nil,
              url.port == nil || url.port == 443,
              var components = URLComponents(url: url, resolvingAgainstBaseURL: false) else { throw Failure.address }
        components.scheme = "https"
        components.host = host
        components.port = nil
        guard let normalized = components.url,
              normalized.scheme == "https",
              normalized.host == host,
              normalized.user == nil, normalized.password == nil,
              normalized.query == nil, normalized.fragment == nil,
              normalized.port == nil,
              normalized.absoluteString.utf8.count <= maxAddressBytes else { throw Failure.address }
        return normalized
    }

    static func saved(in defaults: UserDefaults = .standard) -> [URL] {
        var result: [URL] = []
        var seen: Set<URL> = []
        for raw in defaults.stringArray(forKey: key) ?? [] {
            guard let url = try? address(raw), seen.insert(url).inserted else { continue }
            result.append(url)
        }
        return result
    }

    @MainActor static func set(_ url: URL, included: Bool, in defaults: UserDefaults = .standard) throws {
        let value = try address(url.absoluteString)
        var urls = saved(in: defaults)
        if included {
            guard !urls.contains(value) else { return }
            guard urls.count < maxCount else { throw Failure.limit }
            urls.append(value)
        } else { urls.removeAll { $0 == value } }
        defaults.set(urls.map(\.absoluteString), forKey: key)
        NotificationCenter.default.post(name: changed, object: nil)
    }

    /// Atomically appends missing valid index URLs without overwriting local entries or partially writing.
    /// Re-reads the live saved list and checks the 20-index cap before committing any change.
    @MainActor static func addMissing(_ urls: [URL], in defaults: UserDefaults = .standard) throws -> ImportResult {
        var existing = saved(in: defaults)
        var seen = Set(existing)
        var additions: [URL] = []
        var alreadySaved = 0
        for raw in urls {
            let valid = try address(raw.absoluteString)
            if seen.contains(valid) {
                alreadySaved += 1
                continue
            }
            seen.insert(valid)
            additions.append(valid)
        }
        guard existing.count + additions.count <= maxCount else { throw Failure.limit }
        guard !additions.isEmpty else {
            return ImportResult(added: [], alreadySavedCount: alreadySaved)
        }
        existing.append(contentsOf: additions)
        defaults.set(existing.map(\.absoluteString), forKey: key)
        NotificationCenter.default.post(name: changed, object: nil)
        return ImportResult(added: additions, alreadySavedCount: alreadySaved)
    }
}
