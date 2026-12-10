import Foundation

@main
struct CommunityCoverLoadingChecks {
    static func main() async throws {
        let cover = URL(string: "https://example.com/cover.jpg")!
        let another = URL(string: "https://example.com/another-cover.jpg")!
        var requests = 0
        var now = Date(timeIntervalSince1970: 1_000)
        let loader = CommunityCoverLoading<String>(byteLimit: 1024, now: { now }) { url in
            requests += 1
            await Task.yield()
            return .init(value: url.lastPathComponent, byteCount: 12)
        }

        async let first = loader.load(cover)
        async let second = loader.load(cover)
        let both = await (first, second)
        try expect(both.0 == "cover.jpg" && both.1 == both.0 && requests == 1, "identical loads share one request")
        try expect(loader.cached(cover) == "cover.jpg", "a recreated view can show the image without awaiting another load")
        try expect(loader.cached(another) == nil, "different URLs must not display each other's images")
        let otherImage = await loader.load(another)
        try expect(otherImage == "another-cover.jpg" && requests == 2, "different URLs are loaded independently")
        now.addTimeInterval(901)
        try expect(loader.cached(cover) == nil, "decoded covers expire so the HTTP cache can revalidate them")
        let refreshed = await loader.load(cover)
        try expect(refreshed == "cover.jpg" && requests == 3, "expired covers load again")

        var attempts = 0
        let retryLoader = CommunityCoverLoading<String>(byteLimit: 1024) { _ in
            attempts += 1
            return attempts == 1 ? nil : .init(value: "retry", byteCount: 28)
        }
        let failed = await retryLoader.load(cover)
        let retried = await retryLoader.load(cover)
        try expect(failed == nil && retried == "retry" && attempts == 2, "failures must not poison the cache")

        let privateLoader = CommunityCoverLoading<String>(byteLimit: 1024) { _ in
            .init(value: "visible", byteCount: 24, cacheControl: "private, NO-STORE")
        }
        let privateImage = await privateLoader.load(cover)
        try expect(privateImage == "visible" && privateLoader.cached(cover) == nil, "honor explicit no-store responses")
        let oversizedLoader = CommunityCoverLoading<String>(byteLimit: 8) { _ in
            .init(value: "large", byteCount: 9)
        }
        let oversized = await oversizedLoader.load(cover)
        try expect(oversized == "large" && oversizedLoader.cached(cover) == nil, "no cover may exceed the decoded cache budget")
        print("Community cover loading checks passed")
    }

    private static func expect(_ condition: Bool, _ reason: String) throws {
        if !condition { throw Failure(reason: reason) }
    }

    private struct Failure: Error {
        let reason: String
    }
}
