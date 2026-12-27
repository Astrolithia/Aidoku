import AidokuMacRunner
import Foundation
import ZIPFoundation

/// The preview owns the exact bytes the user approves. No plugin code runs during inspection.
nonisolated struct CommunityLocalSourcePackage: Sendable {
    enum Failure: LocalizedError {
        case file, tooLarge, invalid, legacy, incompatible, conflict

        var errorDescription: String? {
            switch self {
            case .file: "无法读取文件，请在本机选择一个可访问的 .aix 文件。"
            case .tooLarge: "图源包超出限制：文件和解压内容分别最多 20 MB，单个组件最多 10 MB。"
            case .invalid: "图源包不完整、已损坏或标识无效。请选择包含 Payload/source.json 和 main.wasm 的 .aix。"
            case .legacy: "这是旧版图源，暂不支持旧版接口。请使用新版 .aix。"
            case .incompatible: "无法加载此图源的新版搜索、章节或阅读接口。请检查版本或重新获取文件。"
            case .conflict: "本机已有同一标识的图源或目录。为保护现有插件，本次没有覆盖任何内容。"
            }
        }
    }

    let id: String
    let name: String
    let version: Int
    private let files: [String: Data]
    private static let limit = 20_000_000

    @concurrent static func read(_ url: URL) async throws -> Self {
        guard url.isFileURL, url.pathExtension.lowercased() == "aix" else { throw Failure.file }
        let scoped = url.startAccessingSecurityScopedResource()
        defer { if scoped { url.stopAccessingSecurityScopedResource() } }
        let data: Data
        do {
            let resource = try url.resourceValues(forKeys: [.isRegularFileKey, .isSymbolicLinkKey, .fileSizeKey])
            guard resource.isRegularFile == true, resource.isSymbolicLink != true else { throw Failure.file }
            guard let size = resource.fileSize, size <= limit else { throw Failure.tooLarge }
            let handle = try FileHandle(forReadingFrom: url)
            defer { try? handle.close() }
            data = try handle.read(upToCount: limit + 1) ?? Data()
            guard data.count <= limit else { throw Failure.tooLarge }
        } catch let failure as Failure { throw failure }
        catch { throw Failure.file }
        return try inspect(data)
    }

    static func inspect(_ data: Data) throws -> Self {
        guard data.count <= limit else { throw Failure.tooLarge }
        do { return try Self(data: data) }
        catch is CancellationError { throw CancellationError() }
        catch let failure as Failure { throw failure }
        catch { throw Failure.invalid }
    }

    private init(data: Data) throws {
        let archive = try Archive(data: data, accessMode: .read)
        let allowed = ["source.json", "main.wasm", "filters.json", "settings.json", "icon.png"]
        var extracted = [String: Data]()
        var remaining = Self.limit
        for (index, entry) in archive.enumerated() {
            try Task.checkCancellation()
            guard index < 512 else { throw Failure.invalid }
            // Never materialize an archive-supplied path, even for unrelated metadata or links.
            guard let name = allowed.first(where: { entry.path == "Payload/" + $0 }) else { continue }
            guard entry.type == .file, extracted[name] == nil else { throw Failure.invalid }
            guard entry.uncompressedSize <= UInt64(min(remaining, 10_000_000)) else { throw Failure.tooLarge }
            let size = Int(entry.uncompressedSize)
            var contents = Data()
            let crc = try archive.extract(entry) { chunk in
                try Task.checkCancellation()
                guard chunk.count <= size - contents.count else { throw Failure.invalid }
                contents.append(chunk)
            }
            guard contents.count == size, crc == entry.checksum else { throw Failure.invalid }
            remaining -= size
            extracted[name] = contents
        }
        guard let json = extracted["source.json"], let wasm = extracted["main.wasm"] else { throw Failure.invalid }
        guard let manifest = try? JSONDecoder().decode(AidokuMacRunner.SourceInfo.self, from: json) else {
            if let object = try? JSONSerialization.jsonObject(with: json) as? [String: Any],
               let info = object["info"] as? [String: Any], info["lang"] is String, info["languages"] == nil {
                throw Failure.legacy
            }
            throw Failure.invalid
        }
        let info = manifest.info
        let title = info.name.trimmingCharacters(in: .whitespacesAndNewlines)
        guard CommunitySourceLoader.validSourceID(info.id), !info.id.hasPrefix("."),
              info.version >= 0, !title.isEmpty, info.name.utf8.count <= 512,
              info.name.rangeOfCharacter(from: .controlCharacters) == nil else { throw Failure.invalid }
        try Self.checkExports(wasm)
        id = info.id
        name = title
        version = info.version
        files = extracted
    }

    func write(to directory: URL) throws {
        for (name, data) in files {
            try data.write(to: directory.appendingPathComponent(name), options: .withoutOverwriting)
        }
    }

    // A valid WASM container alone isn't a source. Check the export section without instantiating
    // the module. The runner still validates and loads the staged module after confirmation.
    private static func checkExports(_ wasm: Data) throws {
        guard wasm.starts(with: [0, 97, 115, 109, 1, 0, 0, 0]) else { throw Failure.invalid }
        var cursor = 8
        func uint(_ end: Int) throws -> Int {
            var value = 0
            for shift in stride(from: 0, through: 28, by: 7) {
                guard cursor < end else { throw Failure.invalid }
                let byte = Int(wasm[cursor])
                cursor += 1
                guard shift < 28 || byte <= 15 else { throw Failure.invalid }
                value |= (byte & 127) << shift
                if byte < 128 { return value }
            }
            throw Failure.invalid
        }
        var missing: Set<String> = ["get_search_manga_list", "get_manga_update", "get_page_list"]
        var sawExports = false
        while cursor < wasm.count {
            let kind = wasm[cursor]
            cursor += 1
            let size = try uint(wasm.count)
            guard size <= wasm.count - cursor else { throw Failure.invalid }
            let end = cursor + size
            if kind == 7 {
                guard !sawExports else { throw Failure.invalid }
                sawExports = true
                let count = try uint(end)
                guard count <= 16_384 else { throw Failure.invalid }
                for _ in 0..<count {
                    let length = try uint(end)
                    guard length < end - cursor else { throw Failure.invalid }
                    let name = wasm[cursor..<(cursor + length)]
                    cursor += length
                    if wasm[cursor] == 0 { missing.remove(String(decoding: name, as: UTF8.self)) }
                    cursor += 1
                    _ = try uint(end)
                }
                guard cursor == end else { throw Failure.invalid }
            }
            cursor = end
        }
        guard missing.isEmpty else { throw Failure.incompatible }
    }
}
