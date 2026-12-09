@main
struct CommunityReaderImageCacheChecks {
    static func main() throws {
        let limits = CommunityReaderCacheLimit.allCases
        try expect(limits.map(\.bytes) == [536_870_912, 1_073_741_824, 2_147_483_648, 5_368_709_120],
                   "all four byte budgets, including 5 GiB, use binary units")

        var cache = CommunityReaderImageCache<Int, String>(byteLimit: 10)
        cache.insert("first", for: 1, bytes: 3)
        cache.insert("second", for: 2, bytes: 3)
        try expect(cache[1] == "first", "an already-loaded page can be reused")
        cache.insert("third", for: 3, bytes: 5)
        try expect(cache[1] == nil && cache[2] == "second" && cache[3] == "third" && cache.totalBytes == 8,
                   "a cache hit does not change FIFO eviction order")
        cache.insert("oversized", for: 4, bytes: 11)
        try expect(cache[4] == nil && cache.totalBytes == 8, "an oversized page does not evict the rest")
        cache.insert("duplicate", for: 2, bytes: 7)
        try expect(cache[2] == "second" && cache.totalBytes == 8, "coalesced inserts do not double-charge or reorder")
        cache.setByteLimit(5)
        try expect(cache[2] == nil && cache[3] == "third" && cache.totalBytes == 5, "lowering the limit trims immediately")

        cache.setByteLimit(limits[0].bytes)
        for index in 10..<50 { cache.insert("page", for: index, bytes: 1_048_576) }
        try expect((10..<50).allSatisfy { cache[$0] == "page" }, "the old 28-page cap no longer applies")
        cache.retain { $0 == 49 }
        try expect(cache[3] == nil && cache[10] == nil && cache[49] == "page" && cache.totalBytes == 1_048_576,
                   "chapter changes release unrelated entries and preserve correct accounting")
        cache.retain { _ in false }
        try expect(cache.totalBytes == 0 && cache[49] == nil, "closing the session empties the cache")
        print("Community reader image cache checks passed")
    }

    private static func expect(_ condition: Bool, _ reason: String) throws {
        if !condition { throw Failure(reason: reason) }
    }

    private struct Failure: Error {
        let reason: String
    }
}
