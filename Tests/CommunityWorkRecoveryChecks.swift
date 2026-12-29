import Foundation

@main
struct CommunityWorkRecoveryChecks {
    typealias Recovery = CommunityWorkRecovery

    static func main() throws {
        let old = Recovery.ID(sourceID: "zh.zerobyw", mangaKey: "1771")
        let current = Recovery.ID(sourceID: "zh.zerobyw", mangaKey: "22668")
        let otherSource = Recovery.ID(sourceID: "zh.other", mangaKey: "1771")
        try checkDiagnostic(old: old, current: current, otherSource: otherSource)
        try checkCovers(old: old, current: current, otherSource: otherSource)
        try checkBaoziCoverRecovery()
        try expect(Recovery.suggestedSearch("citrus柑橘味香气 【1-41话 全是中文】【已完结】", from: old.sourceID) == "citrus",
                   "find the old work by its meaningful editable keyword, not an automatically chosen ID")
        try expect(Recovery.suggestedSearch("citrus + 柑橘味香氣【1-6卷 全是中文】", from: old.sourceID) == "citrus +",
                   "keep a sequel's plus sign when suggesting a keyword")
        try expect(Recovery.suggestedSearch("  黑膠之旅 ", from: otherSource.sourceID) == "黑膠之旅",
                   "keep other source titles unchanged apart from surrounding whitespace")
        print("Community saved work recovery checks passed")
    }

    private static func checkDiagnostic(old: Recovery.ID, current: Recovery.ID, otherSource: Recovery.ID) throws {
        let url = Recovery.diagnosticURL(for: old)
        let otherURL = Recovery.diagnosticURL(for: current)
        let notFound = Data("Manga not found.".utf8)
        func check(_ status: Int, _ body: Data = Data("Manga not found.".utf8)) -> Bool {
            Recovery.confirmsMissing(old, finalURL: url, status: status, data: body)
        }
        try expect(url?.absoluteString == "https://www.zerobyw33.com/pc/details/?kuid=1771" && check(200),
                   "only the official exact-ID response confirms an unavailable original")
        try expect(!check(200, Data("<h1>Example</h1>".utf8)) && !check(200, Data("<h1>Manga not found.</h1>".utf8))
                   && !check(200, Data()) && !check(200, Data("请先登录".utf8)),
                   "ordinary details, empty bodies, banners and auth pages do not indicate removal")
        for status in [401, 403, 404, 410, 429, 500, 503] {
            try expect(!check(status), "an HTTP failure is inconclusive even if its body contains the marker")
        }
        try expect(!Recovery.confirmsMissing(old, finalURL: otherURL, status: 200, data: notFound)
                   && !Recovery.confirmsMissing(old, finalURL: URL(string: "https://www.zerobyw33.com/login"), status: 200, data: notFound)
                   && !Recovery.confirmsMissing(old, finalURL: nil, status: 200, data: notFound),
                   "a redirect or absent response URL does not prove this original is missing")
        try expect(Recovery.diagnosticURL(for: otherSource) == nil
                   && Recovery.diagnosticURL(for: .init(sourceID: old.sourceID, mangaKey: "1771&kuid=1")) == nil,
                   "do not probe other sources, noncanonical keys, or untrusted query values")
    }

    private static func checkCovers(old: Recovery.ID, current: Recovery.ID, otherSource: Recovery.ID) throws {
        let original = "http://tupa.zerobyw33.com/manhua/example.jpg"
        func repair(_ existing: String?, returned: Recovery.ID, address: String = "http://tupa.zerobyw33.com/manhua/example.jpg") -> String? {
            Recovery.missingCover(current: existing, expected: old, candidate: .init(work: returned, address: address))
        }
        try expect(repair(nil, returned: old) == "https://tupa.zerobyw33.com/manhua/example.jpg",
                   "fill a missing cover from the exact stored identity and keep the existing HTTPS compatibility rule")
        try expect(repair("relative.jpg", returned: old) != nil && repair(original, returned: old) == nil,
                   "repair a malformed address, but never replace a cover that was filled while the lookup ran")
        try expect(repair(nil, returned: current) == nil && repair(nil, returned: otherSource) == nil,
                   "a new edition or matching key from another source cannot repair the old record")
        try expect(repair(nil, returned: old, address: "file:///tmp/cover.png") == nil
                   && repair(nil, returned: old, address: "https://user:pass@example.org/cover.png") == nil,
                   "a cover must be a web URL without embedded credentials")
    }

    private static func checkBaoziCoverRecovery() throws {
        let id = Recovery.ID(sourceID: Recovery.baoziSourceID, mangaKey: "aotushijie-qichuangshe")
        let allowedHosts: Set<String> = ["www.webmota.com", "tw.webmota.com", "www.baozimh.com"]
        let detailURL = URL(string: "https://www.webmota.com/comic/aotushijie-qichuangshe")!
        let mirrorURL = URL(string: "https://tw.webmota.com/comic/aotushijie-qichuangshe")!
        let html = Data("""
        <html><head>
        <meta data-n-head="ssr" data-hid="og:image" property="og:image" content="https://static-tw.baozimh.com/cover/aotushijie-qichuangshe.jpg?w=285&amp;h=375&amp;q=100">
        <meta name="twitter:image" content="https://static-tw.baozimh.com/cover/fallback.jpg">
        </head><body></body></html>
        """.utf8)
        let observed = Recovery.baoziCoverObservation(from: html, requestURL: detailURL, finalURL: mirrorURL)
        try expect(
            observed == .init(
                mangaKey: "aotushijie-qichuangshe",
                host: "tw.webmota.com",
                address: "https://static-tw.baozimh.com/cover/aotushijie-qichuangshe.jpg?w=285&h=375&q=100"
            ),
            "extract property=og:image from Baozi detail HTML and decode &amp; across mirror redirects"
        )
        try expect(
            Recovery.baoziRecoveredCover(for: id, returnedURL: detailURL, observation: observed, allowedHosts: allowedHosts)
                == "https://static-tw.baozimh.com/cover/aotushijie-qichuangshe.jpg?w=285&h=375&q=100",
            "recover Baozi cover when source manifest allows the observed and returned hosts"
        )

        let twitterOnly = Data("""
        <html><head>
        <meta property="og:image" content="https://static-tw.baozimh.com/cover/default_cover.png">
        <meta content='https://static-tw.baozimh.com/cover/xiesecangqiong-beixiang.jpg?w=285&amp;h=375&amp;q=100' name='twitter:image'>
        </head></html>
        """.utf8)
        let twitterObs = Recovery.baoziCoverObservation(from: twitterOnly, requestURL: detailURL, finalURL: detailURL)
        try expect(
            twitterObs?.address == "https://static-tw.baozimh.com/cover/xiesecangqiong-beixiang.jpg?w=285&h=375&q=100",
            "ignore default_cover.png and fall back to twitter:image regardless of attribute order or quotes"
        )

        let wrongComic = URL(string: "https://www.webmota.com/comic/other-work")!
        let suffixedSlug = URL(string: "https://www.webmota.com/comic/aotushijie-qichuangshe_yq6j54")!
        let suffixedObs = Recovery.baoziCoverObservation(from: html, requestURL: detailURL, finalURL: suffixedSlug)
        try expect(
            suffixedObs?.mangaKey == "aotushijie-qichuangshe"
                && Recovery.baoziRecoveredCover(for: id, returnedURL: detailURL, observation: suffixedObs, allowedHosts: allowedHosts)
                    == "https://static-tw.baozimh.com/cover/aotushijie-qichuangshe.jpg?w=285&h=375&q=100",
            "accept Baozi's canonical _<alnum> comic slug redirect and index it under the requested manga key"
        )
        let homeURL = URL(string: "https://www.webmota.com/")!
        let evilHost = URL(string: "https://evil.invalid/comic/aotushijie-qichuangshe")!
        try expect(
            Recovery.baoziCoverObservation(from: html, requestURL: detailURL, finalURL: wrongComic) == nil
                && Recovery.baoziCoverObservation(from: html, requestURL: detailURL, finalURL: homeURL) == nil,
            "reject redirects to another comic or non-comic path"
        )
        let untrusted = Recovery.baoziCoverObservation(from: html, requestURL: evilHost, finalURL: evilHost)
        try expect(
            Recovery.baoziRecoveredCover(for: id, returnedURL: detailURL, observation: untrusted, allowedHosts: allowedHosts) == nil
                && Recovery.baoziRecoveredCover(for: .init(sourceID: "zh.other", mangaKey: id.mangaKey), returnedURL: detailURL, observation: observed, allowedHosts: allowedHosts) == nil
                && Recovery.baoziRecoveredCover(for: id, returnedURL: wrongComic, observation: observed, allowedHosts: allowedHosts) == nil,
            "require exact source ID, matching comic identity, and declared manifest hosts"
        )
        let placeholderOnly = Data("<head><meta property=\"og:image\" content=\"https://static-tw.baozimh.com/cover/default_cover.png\"></head>".utf8)
        try expect(
            Recovery.baoziCoverObservation(from: placeholderOnly, requestURL: detailURL, finalURL: detailURL) == nil,
            "never save Baozi's placeholder image as a real cover"
        )
    }

    private static func expect(_ condition: Bool, _ reason: String) throws {
        if !condition { throw Failure(reason: reason) }
    }

    private struct Failure: Error { let reason: String }
}
