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

    private static func expect(_ condition: Bool, _ reason: String) throws {
        if !condition { throw Failure(reason: reason) }
    }

    private struct Failure: Error { let reason: String }
}
