import AidokuMacRunner
import Foundation

/// New manifests always win. Never retry a failing modern interpreter as a legacy plugin.
nonisolated struct CommunitySourceManifest {
    typealias Failure = CommunityLocalSourcePackage.Failure
    let info: SourceInfo.Info
    let legacy: Bool
    let legacyListings: [String]

    private struct OldManifest: Decodable {
        struct Info: Decodable {
            let id, name, lang: String
            let version: Int
            let nsfw: Int?
        }
        struct Language: Decodable { let code: String }
        let info: Info
        let languages: [Language]?
    }

    init(_ data: Data) throws {
        let decoder = JSONDecoder()
        if let current = try? decoder.decode(SourceInfo.self, from: data) {
            info = current.info
            legacy = false
            legacyListings = []
        } else {
            guard let raw = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
                  let metadata = raw["info"] as? [String: Any], metadata["languages"] == nil,
                  let old = try? decoder.decode(OldManifest.self, from: data) else { throw Failure.invalid }
            let codes = old.languages?.map(\.code) ?? []
            let languages = codes.isEmpty ? [old.info.lang] : codes
            guard languages.count <= 128, languages.allSatisfy({ !$0.isEmpty && $0.utf8.count <= 64 }),
                  let rating = SourceContentRating(rawValue: old.info.nsfw ?? 0) else { throw Failure.legacy }
            info = .init(id: old.info.id, name: old.info.name, altNames: nil, version: old.info.version,
                         url: nil, urls: nil, contentRating: rating, languages: languages)
            // Listings were previously ignored. Bad optional metadata must not disable search.
            var seen = Set<String>()
            let entries = raw["listings"] as? [Any] ?? []
            legacyListings = entries.prefix(128).compactMap { entry in
                guard let name = (entry as? [String: Any])?["name"] as? String,
                      name.utf8.count <= 256, !name.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty,
                      name.rangeOfCharacter(from: .controlCharacters) == nil, seen.insert(name).inserted else { return nil }
                return name
            }
            legacy = true
        }
    }
}

/// Inspect signatures before giving the module to Wasm3. No execution, linking, or I/O at preview.
nonisolated struct CommunityLegacyModule {
    private typealias Failure = CommunityLocalSourcePackage.Failure
    let imports: Set<String>
    let hasDetails: Bool
    let hasListing: Bool
    let bytes: [UInt8]

    private struct Cursor {
        let data: Data
        var offset: Int
        var end: Int

        mutating func byte() throws -> UInt8 {
            guard offset < end else { throw Failure.invalid }
            defer { offset += 1 }
            return data[offset]
        }

        mutating func uint(max: Int = Int(UInt32.max)) throws -> Int {
            var value = 0
            for shift in stride(from: 0, through: 28, by: 7) {
                let n = try byte()
                guard shift < 28 || n < 16 else { throw Failure.invalid }
                value |= Int(n & 127) << shift
                if n < 128 {
                    guard value <= max else { throw Failure.invalid }
                    return value
                }
            }
            throw Failure.invalid
        }

        mutating func vector(max: Int) throws -> Data {
            let length = try uint(max: max)
            guard length <= end - offset else { throw Failure.invalid }
            defer { offset += length }
            return data[offset..<(offset + length)]
        }

        mutating func name() throws -> String {
            guard let value = String(data: try vector(max: 1024), encoding: .utf8), !value.utf8.contains(0) else {
                throw Failure.invalid
            }
            return value
        }
    }

    init(_ wasm: Data) throws {
        guard wasm.count <= 10_000_000, wasm.starts(with: [0, 97, 115, 109, 1, 0, 0, 0]) else { throw Failure.invalid }
        var cursor = Cursor(data: wasm, offset: wasm.startIndex + 8, end: wasm.endIndex)
        var types: [([UInt8], [UInt8])] = [], functions: [Int] = []
        var bindings = Set<String>(), exports = [String: Int]()
        var last: UInt8 = 0, memory: Range<Int>?, initial = 0, maxPages = 512
        var codeCount = 0
        while cursor.offset < wasm.endIndex {
            let start = cursor.offset
            let kind = try cursor.byte()
            let length = try cursor.uint(max: wasm.count)
            guard length <= wasm.endIndex - cursor.offset else { throw Failure.invalid }
            cursor.end = cursor.offset + length
            if kind != 0 {
                guard kind > last, kind <= 11, kind != 8 else { throw Failure.legacy }
                last = kind
            }
            switch kind {
            case 1:
                for _ in 0..<(try cursor.uint(max: 4096)) {
                    guard try cursor.byte() == 0x60 else { throw Failure.invalid }
                    types.append((Array(try cursor.vector(max: 64)), Array(try cursor.vector(max: 1))))
                }
            case 2:
                for _ in 0..<(try cursor.uint(max: 128)) {
                    let namespace = try cursor.name(), name = try cursor.name()
                    guard ["std", "aidoku"].contains(namespace), !name.contains("."), try cursor.byte() == 0,
                          bindings.insert(namespace + "." + name).inserted else { throw Failure.legacy }
                    functions.append(try cursor.uint(max: types.count - 1))
                }
            case 3:
                for _ in 0..<(try cursor.uint(max: 32_768)) {
                    functions.append(try cursor.uint(max: types.count - 1))
                }
            case 4:
                guard try cursor.uint() == 1, try cursor.byte() == 0x70 else { throw Failure.legacy }
                let flags = try cursor.uint(max: 1)
                _ = try cursor.uint(max: 16_384)
                if flags == 1 { _ = try cursor.uint(max: 16_384) }
            case 5:
                guard try cursor.uint() == 1 else { throw Failure.legacy }
                let flags = try cursor.uint(max: 1)
                initial = try cursor.uint(max: maxPages)
                if flags == 1 { maxPages = min(maxPages, try cursor.uint()) }
                guard initial > 0, initial <= maxPages else { throw Failure.legacy }
                memory = start..<cursor.end
            case 7:
                var names = Set<String>()
                for _ in 0..<(try cursor.uint(max: 16_384)) {
                    let name = try cursor.name(), type = try cursor.byte(), index = try cursor.uint()
                    guard names.insert(name).inserted else { throw Failure.invalid }
                    if type == 0 {
                        guard functions.indices.contains(index), index >= bindings.count else { throw Failure.invalid }
                        exports[name] = functions[index]
                    }
                }
            case 10:
                codeCount = try cursor.uint(max: 32_768)
                for _ in 0..<codeCount {
                    guard try cursor.vector(max: wasm.count).last == 0x0b else { throw Failure.invalid }
                }
            default: cursor.offset = cursor.end
            }
            guard cursor.offset == cursor.end else { throw Failure.invalid }
            cursor.end = wasm.endIndex
        }
        guard let memory, codeCount == functions.count - bindings.count else { throw Failure.legacy }
        var required = ["initialize": 0, "get_manga_list": 2, "get_chapter_list": 1, "get_page_list": 1]
        hasDetails = exports["get_manga_details"] != nil
        hasListing = exports["get_manga_listing"] != nil
        if hasDetails { required["get_manga_details"] = 1 }
        if hasListing { required["get_manga_listing"] = 2 }
        for (name, count) in required {
            guard let index = exports[name], types[index].0 == Array(repeating: 0x7f, count: count),
                  types[index].1 == (name == "initialize" ? [] : [0x7f]) else { throw Failure.legacy }
        }
        imports = bindings
        // Cap even an unbounded guest's memory.grow at 32 MiB. Never change the installed file.
        func encode(_ value: Int) -> [UInt8] {
            value < 128 ? [UInt8(value)] : [UInt8(value & 127) | 128] + encode(value >> 7)
        }
        let limits: [UInt8] = [1, 1] + encode(initial) + encode(maxPages)
        var bounded = Array(wasm)
        bounded.replaceSubrange((memory.lowerBound - wasm.startIndex)..<(memory.upperBound - wasm.startIndex),
                                with: [5, UInt8(limits.count)] + limits)
        bytes = bounded
    }
}
