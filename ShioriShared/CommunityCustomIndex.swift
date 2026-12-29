import CryptoKit
import Foundation

private nonisolated final class IndexNoRedirect: NSObject, URLSessionTaskDelegate {
    func urlSession(_ session: URLSession, task: URLSessionTask, willPerformHTTPRedirection response: HTTPURLResponse,
                    newRequest request: URLRequest, completionHandler: @escaping @Sendable (URLRequest?) -> Void) {
        completionHandler(nil)
    }
}

/// Custom indexes are opt-in, never merged into the default catalog or WebDAV's automatic installer.
nonisolated enum CommunityCustomIndex {
    enum Failure: LocalizedError {
        case address, transport, invalid, mismatch, limit, removed, changed
        var errorDescription: String? {
            switch self {
            case .address: "请填写不含账号、查询参数或片段的 HTTPS 索引地址。只支持标准端口和同站下载。"
            case .transport: "无法访问该地址。请检查网络与地址；不接受重定向。"
            case .invalid: "无法读取新版图源索引，或其中的图源标识重复。"
            case .mismatch: "文件的图源标识或版本与索引不符，已取消安装。"
            case .limit: "索引数量或下载内容超过上限。"
            case .removed: "此索引已移除，请重新添加后再预览。"
            case .changed: "安装来源、版本或接口类型不匹配，未替换原图源。请刷新索引后重试。"
            }
        }
    }

    // Written by the loader outside the archive allowlist. A fresh nonce invalidates
    // outstanding previews even if another window reinstalls the very same version.
    struct Receipt: Codable, Equatable, Sendable {
        private let origin: Data
        private let installation: UUID
        let id: String
        let version: Int
        let legacy: Bool

        init(index: URL, package: CommunityLocalSourcePackage) {
            origin = Self.fingerprint(index)
            installation = UUID()
            id = package.id
            version = package.version
            legacy = package.legacy
        }

        private static func fingerprint(_ url: URL) -> Data {
            Data(SHA256.hash(data: Data(url.absoluteString.utf8)))
        }

        func permits(index: URL, id: String, version: Int) -> Bool {
            self.id == id && self.version < version && origin == Self.fingerprint(index)
        }
    }

    private static let key = "shiori.customSourceIndexes.v1"
    static let changed = Notification.Name("CommunityCustomIndex.changed")

    static func address(_ input: String) throws -> URL {
        let text = input.trimmingCharacters(in: .whitespacesAndNewlines)
        guard text.utf8.count <= 2048, !text.contains("\\"),
              let url = URL(string: text, encodingInvalidCharacters: false), url.scheme?.lowercased() == "https",
              let host = url.host?.lowercased(), host.contains("."), !host.hasSuffix(".local"),
              !host.hasSuffix("."), !host.contains(":"), host.last?.isLetter == true,
              url.user == nil, url.password == nil, url.query == nil, url.fragment == nil,
              url.port == nil || url.port == 443 else { throw Failure.address }
        return url
    }

    static func saved(in defaults: UserDefaults = .standard) -> [URL] {
        (defaults.stringArray(forKey: key) ?? []).compactMap { try? address($0) }
    }

    @MainActor static func set(_ url: URL, included: Bool, in defaults: UserDefaults = .standard) throws {
        let value = try address(url.absoluteString)
        var urls = saved(in: defaults)
        if included {
            guard !urls.contains(value) else { return }
            guard urls.count < 20 else { throw Failure.limit }
            urls.append(value)
        } else { urls.removeAll { $0 == value } }
        defaults.set(urls.map(\.absoluteString), forKey: key)
        NotificationCenter.default.post(name: changed, object: nil)
    }

    static func download(_ path: String, from index: URL) throws -> URL {
        guard !path.isEmpty, !path.contains("\\"),
              let url = URL(string: path, relativeTo: index)?.absoluteURL,
              url.host?.lowercased() == index.host?.lowercased(), url.pathExtension.lowercased() == "aix" else {
            throw Failure.address
        }
        return try address(url.absoluteString)
    }

    @concurrent static func catalog(_ url: URL, session: URLSession? = nil) async throws -> CommunitySourceCatalog {
        let data = try await fetch(address(url.absoluteString), limit: 5_000_000, session: session)
        guard let catalog = try? JSONDecoder().decode(CommunitySourceCatalog.self, from: data),
              catalog.sources.count <= 10_000, Set(catalog.sources.map(\.id)).count == catalog.sources.count,
              catalog.sources.allSatisfy({ CommunitySourceLoader.validSourceID($0.id) && !$0.id.hasPrefix(".")
                  && $0.version >= 0 && !$0.name.isEmpty && $0.name.utf8.count <= 512 }) else { throw Failure.invalid }
        return catalog
    }

    @concurrent static func package(_ entry: CommunitySourceCatalog.Entry, from index: URL, session: URLSession? = nil) async throws -> CommunityLocalSourcePackage {
        let url = try download(entry.downloadURL, from: address(index.absoluteString))
        let data = try await fetch(url, limit: 20_000_000, session: session)
        let package = try CommunityLocalSourcePackage.inspect(data, from: index)
        guard package.id == entry.id, package.version == entry.version else { throw Failure.mismatch }
        return package
    }

    private static func fetch(_ url: URL, limit: Int, session provided: URLSession?) async throws -> Data {
        let config = URLSessionConfiguration.ephemeral
        config.urlCache = nil
        config.urlCredentialStorage = nil
        config.httpCookieStorage = nil
        config.httpShouldSetCookies = false
        config.timeoutIntervalForRequest = 25
        config.timeoutIntervalForResource = 90
        let session = provided ?? URLSession(configuration: config)
        defer { if provided == nil { session.invalidateAndCancel() } }
        do {
            let (bytes, response) = try await session.bytes(for: URLRequest(url: url), delegate: IndexNoRedirect())
            guard let http = response as? HTTPURLResponse, http.statusCode == 200, http.url == url else { throw Failure.transport }
            guard http.expectedContentLength <= limit else { throw Failure.limit }
            var data = Data()
            for try await byte in bytes {
                guard data.count < limit else { throw Failure.limit }
                data.append(byte)
            }
            try Task.checkCancellation()
            return data
        } catch let failure as Failure { throw failure }
        catch { try Task.checkCancellation(); throw Failure.transport }
    }
}
