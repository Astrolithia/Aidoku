import Foundation

/// User-supplied OpenList credentials are never sent to the catalogue, or vice versa.
nonisolated struct OpenListUpload: Codable, Sendable {
    let address: String
    let directory: String
    let token: String

    func request(relativePath: String, size: Int64) throws -> URLRequest {
        guard let parts = URLComponents(string: address), parts.query == nil,
              !parts.percentEncodedPath.contains("%"), !address.contains("\\"),
              !parts.path.split(separator: "/").contains(where: { $0 == "." || $0 == ".." }),
              let base = parts.url, OPDSOrigin(base) != nil else {
            throw ShioriIngest.Failure.invalidRequest("请填写 OpenList 的 HTTPS 站点地址，不含账号、查询参数或片段。")
        }
        guard !token.isEmpty, token.utf8.allSatisfy({ (33...126).contains($0) }) else {
            throw ShioriIngest.Failure.invalidRequest("请填写 OpenList 专用令牌，不加 Bearer 前缀。")
        }
        guard directory == "/" || (directory.hasPrefix("/") && ShioriIngest.isValidRelativePath(String(directory.dropFirst()))),
              ShioriIngest.isValidRelativePath(relativePath), size > 0 else {
            throw ShioriIngest.Failure.invalidRequest("请检查 OpenList 目录与文件路径。目录以 / 开头，不含 .. 或空路径段。")
        }
        let path = (directory == "/" ? "/" : directory + "/") + relativePath
        let unreserved = CharacterSet(charactersIn: "ABCDEFGHIJKLMNOPQRSTUVWXYZabcdefghijklmnopqrstuvwxyz0123456789-._~")
        guard let encoded = path.addingPercentEncoding(withAllowedCharacters: unreserved) else {
            throw ShioriIngest.Failure.invalidRequest("无法编码上传路径。")
        }
        var request = URLRequest(url: base.appendingPathComponent("api/fs/put"), cachePolicy: .reloadIgnoringLocalCacheData)
        request.httpMethod = "PUT"
        request.setValue(token, forHTTPHeaderField: "Authorization")
        request.setValue(encoded, forHTTPHeaderField: "File-Path")
        request.setValue("false", forHTTPHeaderField: "Overwrite")
        request.setValue("false", forHTTPHeaderField: "As-Task")
        request.setValue("application/octet-stream", forHTTPHeaderField: "Content-Type")
        request.setValue(String(size), forHTTPHeaderField: "Content-Length")
        return request
    }

    static func validate(status: Int, data: Data) throws {
        struct Envelope: Decodable { let code: Int; let message: String? }
        let result = status == 200 ? try? JSONDecoder().decode(Envelope.self, from: data) : nil
        let code = status == 200 ? result?.code : status
        if code == 403, result?.message == "file exists" {
            throw ShioriIngest.Failure.invalidRequest("OpenList 目标已存在。请先核验，未覆盖文件。")
        }
        switch code {
        case 200: return
        case 401, 403: throw ShioriIngest.Failure.invalidRequest("OpenList 拒绝直传。请检查专用令牌和目录写入权限。")
        case 409: throw ShioriIngest.Failure.invalidRequest("OpenList 目标已存在。请先核验，未覆盖文件。")
        case 429: throw ShioriIngest.Failure.rateLimited
        default: throw ShioriIngest.Failure.invalidRequest("OpenList 未确认直传成功。请检查站点、目录和空间，先核验再决定是否补传。")
        }
    }
}
