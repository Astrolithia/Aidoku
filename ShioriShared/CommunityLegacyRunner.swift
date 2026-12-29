import AidokuMacRunner
import Foundation
import ImageIO
import Wasm3
#if canImport(UIKit)
import UIKit
#else
import AppKit
#endif

/// Each Source owns an interpreter. Calls never suspend while guest descriptors are live.
actor CommunityLegacyRunner: AidokuMacRunner.Runner {
    nonisolated let features: SourceFeatures
    nonisolated let listings: [Listing]
    private let host: LegacyHost
    private let hasDetails: Bool

    init(_ module: CommunityLegacyModule, listingNames: [String]) throws {
        listings = module.hasListing ? listingNames.map { Listing(id: $0, name: $0) } : []
        features = SourceFeatures(providesListings: !listings.isEmpty)
        host = try LegacyHost(module)
        hasDetails = module.hasDetails
    }

    func getMangaList(listing: Listing, page: Int) async throws -> MangaPageResult {
        guard let page = Int32(exactly: page), page > 0,
              let declared = listings.first(where: { $0 == listing }) else { throw LegacyFailure.result }
        // Upstream constructs a Listing by name; its unused flags default to zero.
        let fields: [String: Any] = ["name": declared.name, "flags": Int64(0)]
        return try host.invoke("get_manga_listing", fields, page: page)
    }

    func getSearchMangaList(query: String?, page: Int, filters: [FilterValue]) async throws -> MangaPageResult {
        guard let page = Int32(exactly: page), page > 0, filters.isEmpty else { throw LegacyFailure.result }
        let titles: [[String: Any]] = query.map { [["type": Int64(7), "name": "Title", "value": $0]] } ?? []
        return try host.invoke("get_manga_list", LegacyHost.List(titles), page: page)
    }

    func getMangaUpdate(manga: Manga, needsDetails: Bool, needsChapters: Bool) async throws -> Manga {
        // LegacySource passes the details result to get_chapter_list. A saved history
        // entry may contain only the key and title even when the plugin needs more fields.
        var details = manga
        if hasDetails && (needsDetails || needsChapters) {
            details = try host.invoke("get_manga_details", manga)
            guard details.key == manga.key else { throw LegacyFailure.result }
        }
        var book = needsDetails ? details : manga
        if needsChapters {
            let list: LegacyHost.List = try host.invoke("get_chapter_list", details)
            guard let chapters = list.items as? [Chapter], Set(chapters.map(\.key)).count == chapters.count else {
                throw LegacyFailure.result
            }
            book.chapters = chapters
        }
        return book
    }

    func getPageList(manga: Manga, chapter: Chapter) async throws -> [Page] {
        var fields: [String: Any] = ["id": chapter.key, "mangaId": manga.key]
        fields["title"] = chapter.title
        fields["chapterNum"] = chapter.chapterNumber.map { Double($0) }
        fields["volumeNum"] = chapter.volumeNumber.map { Double($0) }
        fields["scanlator"] = chapter.scanlators?.joined(separator: ", ")
        let list: LegacyHost.List = try host.invoke("get_page_list", fields)
        guard let pages = list.items as? [Page], !pages.isEmpty else { throw LegacyFailure.result }
        return pages
    }
}

nonisolated private enum LegacyFailure: LocalizedError {
    case result, remotePage
    var errorDescription: String? {
        switch self {
        case .result: "旧版图源返回了无效数据，或使用了暂不支持的接口。请更新图源。"
        case .remotePage: "旧版图源只能离线读取，无法加载远程图片。请改用新版图源。"
        }
    }
}

/// Synchronous callbacks are confined to the runner. Wasm3 caches its callbacks globally;
/// weak references ensure the cache can't keep a source, its memory or a query alive.
nonisolated private final class LegacyHost {
    final class List {
        var items: [Any]
        init(_ items: [Any] = []) { self.items = items }
    }

    private let vm: Module
    private var values = [Int32: Any]()
    private var next: Int32 = 0
    private var remaining = 0
    private var failed = false
    private var remotePage = false
    private var pixelsLeft = 0

    init(_ module: CommunityLegacyModule) throws {
        let runtime = try Environment().createRuntime(stackSize: 204_800)
        vm = try runtime.parseAndLoadModule(bytes: module.bytes)
        for name in module.imports { try link(name) }
        for entry in ["get_manga_list", "get_chapter_list", "get_page_list"] {
            _ = try vm.findFunction(name: entry)
        }
        if module.hasDetails { _ = try vm.findFunction(name: "get_manga_details") }
        reset()
        try vm.findFunction(name: "initialize").call()
        guard !failed else { throw LegacyFailure.result }
        reset()
    }

    private func reset() {
        values.removeAll()
        next = 0
        remaining = 16 * 1024 * 1024
        failed = false
        remotePage = false
        pixelsLeft = 8_000_000
    }

    func invoke<T>(_ name: String, _ input: Any, page: Int32? = nil) throws -> T {
        try Task.checkCancellation()
        defer { reset() }
        do {
            let fn = try vm.findFunction(name: name)
            let id = put(input)
            let result: Int32
            if let page { result = try fn.call(id, page) } else { result = try fn.call(id) }
            guard !failed, let output = values[result] as? T else { throw LegacyFailure.result }
            return output
        } catch { throw remotePage ? LegacyFailure.remotePage : LegacyFailure.result }
    }

    private func reject() -> Int32 { failed = true; return -1 }

    private func put(_ value: Any?) -> Int32 {
        guard let value else { return -1 }
        guard !failed, next < 65_536 else { return reject() }
        values[next] = value
        defer { next += 1 }
        return next
    }

    private func bytes(_ offset: Int32, _ length: Int32) -> [UInt8]? {
        guard !failed, length >= 0, length <= 4_194_304, length <= remaining, offset >= 0,
              let data = try? vm.runtime.memory().readBytes(offset: UInt32(offset), length: UInt32(length)) else {
            failed = true
            return nil
        }
        remaining -= Int(length)
        return data
    }

    private func string(_ p: Int32, _ n: Int32) -> String? {
        if n == 0 { return nil }
        guard let data = bytes(p, n), let value = String(bytes: data, encoding: .utf8), !value.utf8.contains(0) else {
            failed = true
            return nil
        }
        return value
    }

    // Never forward guest URLs to the cover cache, reader, download queue or signed-in session.
    // A URLSession redirect veto alone cannot constrain the address selected after DNS resolution.
    private func inlineImage(_ p: Int32, _ n: Int32) -> Int32 {
        guard let encoded = bytes(p, n), let data = Data(base64Encoded: Data(encoded)),
              data.starts(with: [137, 80, 78, 71, 13, 10, 26, 10]) || data.starts(with: [255, 216, 255]),
              let source = CGImageSourceCreateWithData(data as CFData, nil),
              let type = CGImageSourceGetType(source) as String?, ["public.jpeg", "public.png"].contains(type),
              CGImageSourceGetCount(source) == 1,
              let props = CGImageSourceCopyPropertiesAtIndex(source, 0, nil) as? [CFString: Any],
              let width = props[kCGImagePropertyPixelWidth] as? Int, (1...8192).contains(width),
              let height = props[kCGImagePropertyPixelHeight] as? Int, (1...8192).contains(height),
              width * height <= pixelsLeft,
              let image = CGImageSourceCreateImageAtIndex(source, 0, nil), image.width == width, image.height == height,
              CGImageSourceGetStatusAtIndex(source, 0) == .statusComplete else { return reject() }
        pixelsLeft -= width * height
#if canImport(UIKit)
        let value = UIImage(cgImage: image)
#else
        let value = AidokuMacRunner.PlatformImage(NSImage(cgImage: image, size: .zero))
#endif
        return put(Page(content: .image(value)))
    }

    private func write(_ descriptor: Int32, _ offset: Int32, _ count: Int32) {
        guard !failed, offset >= 0, count >= 0, count <= remaining,
              let value = values[descriptor] as? String, count <= value.utf8.count else { failed = true; return }
        remaining -= Int(count)
        do { try vm.runtime.memory().write(bytes: Array(value.utf8.prefix(Int(count))), offset: UInt32(offset)) }
        catch { failed = true }
    }

    private func tags(_ offsets: Int32, _ lengths: Int32, _ count: Int32) -> [String]? {
        if count == 0 { return nil }
        guard (1...256).contains(count), let starts = bytes(offsets, count * 4), let sizes = bytes(lengths, count * 4) else {
            failed = true
            return nil
        }
        func word(_ data: [UInt8], _ index: Int) -> Int32 {
            data.withUnsafeBytes { Int32(littleEndian: $0.loadUnaligned(fromByteOffset: index * 4, as: Int32.self)) }
        }
        return (0..<Int(count)).compactMap { string(word(starts, $0), word(sizes, $0)) }
    }

    private func append(_ descriptor: Int32, _ item: Int32) {
        guard !failed, let list = values[descriptor] as? List, let value = values[item],
              !(value is List), !(value is MangaPageResult), list.items.count < 16_384, remaining >= 64 else {
            failed = true
            return
        }
        remaining -= 64
        list.items.append(value)
    }

    private func arrayGet(_ descriptor: Int32, _ index: Int32) -> Int32 {
        guard let list = values[descriptor] as? List, list.items.indices.contains(Int(index)) else { return -1 }
        return put(list.items[Int(index)])
    }

    private func objectGet(_ descriptor: Int32, _ key: Int32, _ length: Int32) -> Int32 {
        guard let field = string(key, length) else { return -1 }
        if let info = values[descriptor] as? [String: Any] { return put(info[field]) }
        guard let book = values[descriptor] as? Manga else { return -1 }
        switch field {
        case "id": return put(book.key)
        case "title": return put(book.title)
        case "author": return put(book.authors?.joined(separator: ", "))
        case "artist": return put(book.artists?.joined(separator: ", "))
        case "description": return put(book.description)
        case "cover": return put(book.cover)
        case "url": return put(book.url?.absoluteString)
        case "tags": return put(List(book.tags ?? []))
        default: return -1
        }
    }

    private func type(_ descriptor: Int32) -> Int32 {
        switch values[descriptor] {
        case is Int64: 1
        case is Double: 2
        case is String: 3
        case is Bool: 4
        case is List: 5
        case is [String: Any], is Manga: 6
        case is NSNull: 0
        default: 9
        }
    }

    private func result(_ id: Int32, _ more: Int32) -> Int32 {
        guard let list = values[id] as? List, list.items.count <= remaining / 256,
              let books = list.items as? [Manga], Set(books.map(\.key)).count == books.count else { return reject() }
        remaining -= books.count * 256
        return put(MangaPageResult(entries: books, hasNextPage: more != 0))
    }

    private func link(_ symbol: String) throws {
        let name = String(symbol.drop(while: { $0 != "." }).dropFirst())
        switch symbol {
        case "std.create_array":
            try vm.linkFunction(name: name, namespace: "std") { [weak self] () -> Int32 in self?.put(List()) ?? -1 }
        case "std.array_append":
            try vm.linkFunction(name: name, namespace: "std") { [weak self] (a: Int32, b: Int32) -> Void in self?.append(a, b) }
        case "std.array_get":
            try vm.linkFunction(name: name, namespace: "std") { [weak self] (a: Int32, b: Int32) -> Int32 in self?.arrayGet(a, b) ?? -1 }
        case "std.array_len":
            try vm.linkFunction(name: name, namespace: "std") { [weak self] (a: Int32) -> Int32 in
                Int32((self?.values[a] as? List)?.items.count ?? 0)
            }
        case "std.object_get":
            try vm.linkFunction(name: name, namespace: "std") { [weak self] (a: Int32, p: Int32, n: Int32) -> Int32 in
                self?.objectGet(a, p, n) ?? -1
            }
        case "std.destroy":
            try vm.linkFunction(name: name, namespace: "std") { [weak self] (a: Int32) -> Void in self?.values[a] = nil }
        case "std.copy":
            try vm.linkFunction(name: name, namespace: "std") { [weak self] (a: Int32) -> Int32 in self?.put(self?.values[a]) ?? -1 }
        case "std.typeof":
            try vm.linkFunction(name: name, namespace: "std") { [weak self] (a: Int32) -> Int32 in self?.type(a) ?? 9 }
        case "std.create_string":
            try vm.linkFunction(name: name, namespace: "std") { [weak self] (p: Int32, n: Int32) -> Int32 in
                self?.put(n == 0 ? "" : self?.string(p, n)) ?? -1
            }
        case "std.string_len":
            try vm.linkFunction(name: name, namespace: "std") { [weak self] (a: Int32) -> Int32 in
                Int32(clamping: (self?.values[a] as? String)?.utf8.count ?? -1)
            }
        case "std.read_string":
            try vm.linkFunction(name: name, namespace: "std") { [weak self] (a: Int32, p: Int32, n: Int32) -> Void in self?.write(a, p, n) }
        case "std.read_int":
            try vm.linkFunction(name: name, namespace: "std") { [weak self] (a: Int32) -> Int64 in self?.values[a] as? Int64 ?? -1 }
        case "std.read_float":
            try vm.linkFunction(name: name, namespace: "std") { [weak self] (a: Int32) -> Double in self?.values[a] as? Double ?? -1 }
        case "aidoku.create_manga_result":
            try vm.linkFunction(name: name, namespace: "aidoku") { [weak self] (a: Int32, more: Int32) -> Int32 in
                self?.result(a, more) ?? -1
            }
        case "aidoku.create_manga": try linkBook()
        case "aidoku.create_chapter": try linkChapter()
        case "aidoku.create_page":
            try vm.linkFunction(name: name, namespace: "aidoku") { [weak self] (_: Int32, _: Int32, n: Int32, p: Int32, base64: Int32, t: Int32, len: Int32) -> Int32 in
                guard let self else { return -1 }
                if n != 0 { remotePage = true; return reject() }
                if base64 > 0, len == 0 { return inlineImage(p, base64) }
                if base64 == 0, let text = string(t, len) { return put(Page(content: .text(text))) }
                return reject()
            }
        default: throw CommunityLocalSourcePackage.Failure.legacy
        }
    }

    private func linkBook() throws {
        let create: (Int32, Int32, Int32, Int32, Int32, Int32, Int32, Int32, Int32, Int32,
                     Int32, Int32, Int32, Int32, Int32, Int32, Int32, Int32, Int32, Int32) -> Int32 = {
            [weak self] p, n, _, _, t, tn, a, an, artist, artistN, d, dn, _, _, tag, lengths, count, status, rating, viewer in
            guard let self else { return -1 }
            guard n <= 4096, tn <= 4096, let key = string(p, n) else { return reject() }
            let direction: Viewer = switch viewer {
            case 1: .rightToLeft
            case 2: .leftToRight
            case 3: .vertical
            case 4: .webtoon
            default: .unknown
            }
            return put(Manga(sourceKey: "", key: key, title: string(t, tn) ?? key,
                             artists: string(artist, artistN).map { [$0] }, authors: string(a, an).map { [$0] },
                             description: string(d, dn), tags: tags(tag, lengths, count),
                             status: PublishingStatus(rawValue: UInt8(clamping: status)) ?? .unknown,
                             contentRating: ContentRating(rawValue: UInt8(clamping: Int(rating) + 1)) ?? .unknown,
                             viewer: direction))
        }
        try vm.linkFunction(name: "create_manga", namespace: "aidoku", function: create)
    }

    private func linkChapter() throws {
        let create: (Int32, Int32, Int32, Int32, Float, Float, Double, Int32, Int32, Int32, Int32, Int32, Int32) -> Int32 = {
            [weak self] p, n, t, tn, volume, number, date, s, sn, _, _, l, ln in
            guard let self else { return -1 }
            guard n <= 4096, tn <= 4096, let key = string(p, n), volume.isFinite, number.isFinite, date.isFinite,
                  volume < 10_000_000, number < 10_000_000, date < 253_402_300_800 else { return reject() }
            return put(Chapter(key: key, title: string(t, tn), chapterNumber: number >= 0 ? number : nil,
                               volumeNumber: volume >= 0 ? volume : nil, dateUploaded: date > 0 ? Date(timeIntervalSince1970: date) : nil,
                               scanlators: string(s, sn).map { [$0] }, language: string(l, ln)))
        }
        try vm.linkFunction(name: "create_chapter", namespace: "aidoku", function: create)
    }
}
