import AidokuMacRunner
import Foundation

/// Tiny, offline source with a fixed search hit, a chapter and a text page. Build it in memory
/// so this regression needs neither a third-party site nor a precompiled plugin or Rust toolchain.
enum CommunitySourceFixture {
    static func module() throws -> Data {
        let encoder = PostcardEncoder()
        var book = Manga(sourceKey: "", key: "book", title: "Lantern")
        let search = try encoder.encode(MangaPageResult(entries: [book], hasNextPage: false))
        book.chapters = [Chapter(key: "one", title: "Light")]
        let details = try encoder.encode(book)
        // Postcard: one text page, no thumbnail, no description flag or description.
        let page = Data([1, 1, 5] + Array("Hello".utf8) + [0, 0, 0])

        func size(_ n: Int) -> [UInt8] {
            if n < 128 { return [UInt8(n)] }
            return [UInt8(n & 127) | 128] + size(n >> 7)
        }
        func vector(_ bytes: [UInt8]) -> [UInt8] { size(bytes.count) + bytes }
        func section(_ id: UInt8, _ bytes: [UInt8]) -> [UInt8] { [id] + vector(bytes) }
        func function(_ arguments: UInt8, returnsValue: Bool) -> [UInt8] {
            [0x60, arguments] + [UInt8](repeating: 0x7f, count: Int(arguments)) + (returnsValue ? [1, 0x7f] : [0])
        }

        var bytes: [UInt8] = [0, 97, 115, 109, 1, 0, 0, 0]
        let types = function(3, returnsValue: true) + function(2, returnsValue: true) + function(1, returnsValue: false)
        bytes += section(1, [3] + types)
        bytes += section(3, [4, 0, 0, 1, 2])
        bytes += section(5, [1, 0, 1]) // one memory page
        let names = ["get_search_manga_list", "get_manga_update", "get_page_list", "free_result"]
        var exports: [UInt8] = [4]
        for (index, name) in names.enumerated() {
            exports += vector(Array(name.utf8)) + [0, UInt8(index)]
        }
        bytes += section(7, exports)
        var code: [UInt8] = [4], data: [UInt8] = [3]
        for (index, payload) in [search, details, page].enumerated() {
            // Fixed non-overlapping offsets (positive signed LEB128), each result prefixed
            // with the runner's little-endian length and capacity header.
            let offset = 1024 * (index + 1)
            let address: [UInt8] = [0x41] + size(offset) + [0x0b]
            code += vector([0] + address)
            precondition(payload.count + 8 < 1024)
            let length = withUnsafeBytes(of: UInt32(payload.count + 8).littleEndian) { Array($0) }
            data += [0] + address + vector(length + length + Array(payload))
        }
        code += vector([0, 0x0b]) // free_result: static data, nothing to release
        bytes += section(10, code)
        bytes += section(11, data)
        return Data(bytes)
    }
}
