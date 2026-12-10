#if DEBUG
import Foundation
#if canImport(FoundationNetworking)
import FoundationNetworking
#endif

/// Synthetic data for the distinct, offline acceptance app. Release and ordinary Debug builds do not use it.
nonisolated enum CommunityShelfFixture {
    static let bundleID = "com.astrolithia.AidokuMac.Acceptance"
    static var isActive: Bool { Bundle.main.bundleIdentifier == bundleID }
    static let root = FileManager.default.temporaryDirectory.appendingPathComponent("AidokuMacAcceptance-\(UUID().uuidString)", isDirectory: true)

    enum Source: String, CaseIterable, Sendable {
        // The exact source ID is necessary to exercise the existing Zero diagnostic in the isolated app.
        case zero = "zh.zerobyw"
        case intermittent = "test.acceptance.retry"

        var name: String { self == .zero ? "验收 · zero 搬运网" : "验收 · 模拟断线源" }
    }

    enum Book: String, CaseIterable, Sendable {
        case stable = "1001", intermittent = "1003", missingCover = "1002", missingOriginal = "1771", replacement = "22668"

        var source: Source { self == .intermittent ? .intermittent : .zero }
        var title: String {
            switch self {
            case .stable: "验收 A · 稳定更新"
            case .intermittent: "验收 B · 重试后更新"
            case .missingCover: "验收 C · 有效作品缺封面"
            case .missingOriginal: "citrus柑橘味香气【1-41话 全是中文】【已完结】"
            case .replacement: "citrus · 验收新版（卷版）"
            }
        }
        var startsOnShelf: Bool { self != .replacement }
        var seededKeys: Set<String> { startsOnShelf ? ["1"] : [] }
        var coverURL: URL? {
            guard self != .missingOriginal else { return nil }
            return URL(string: "https://aidoku-acceptance.invalid/cover/\(rawValue).png")
        }
        var savedCover: URL? { self == .missingCover ? nil : coverURL }
        var id: CommunityWorkRecovery.ID { .init(sourceID: source.rawValue, mangaKey: rawValue) }

        func catalogue(restored: Bool, stableOffline: Bool = false) -> Catalogue {
            switch self {
            case .stable: stableOffline ? .offline : .available([3, 2, 1])
            case .intermittent: restored ? .available([2, 1]) : .offline
            case .missingCover: .available([1])
            case .missingOriginal: .missing
            case .replacement: .available([2, 1])
            }
        }
    }

    enum Catalogue: Equatable, Sendable {
        case available([Int]), offline, missing
    }

    // A generated 64×96 test chart, not artwork from a source.
    static let image = Data(base64Encoded: "iVBORw0KGgoAAAANSUhEUgAAAEAAAABgCAIAAAAip+O/AAABQ0lEQVR42u3PiQkCQRQE0cnBGASD0EQMcaMzBBFB3XWPOf7RDQ0VQL1yuU/UFQEEEEAAAQQQQIDOHtO1UN8TA973rIDPPSXg954PsLgnA/zfMwFW72kAW/ccgJ17AsD+PTrg8B4aUHOPC6i8BwXU3yMCmu7hAK33WICOeyBA3z0KoPseAjBynw8YvE8GjN9nAkzu0wBW9zkAw/sEgO19NMD8PhTgcR8HcLoPAvjdRwBc790B3ve+gIB7R0DMvRcg7N4FEHlvDwi+NwbE31sCUu7NAFn3NoDEewNA7v0oIP1+CIBw3w8Aue8E4Nz3AKDumwFo920AwPsGAOZ9LQD2vgqAfH8MAL8/AODf7wEo7jcBLPfrAKL7FQDX/RJAdz8DMN5/AafzjbRCff8CUN8LIIAAAggggAACCCCAAAIIIIAAvD0BTjDBiAvGom8AAAAASUVORK5CYII=")!

    /// There is no fallback to the network. Keep the final URL of the synthetic missing-ID reply exact.
    static func response(for request: URLRequest) throws -> (Data, HTTPURLResponse) {
        guard request.httpMethod == "GET", let url = request.url else { throw URLError(.notConnectedToInternet) }
        let data: Data
        let type: String
        if url == CommunityWorkRecovery.diagnosticURL(for: Book.missingOriginal.id) {
            data = Data("Manga not found.".utf8)
            type = "text/html"
        } else if Book.allCases.contains(where: { url == $0.coverURL }) {
            data = image
            type = "image/png"
        } else {
            throw URLError(.notConnectedToInternet)
        }
        guard let response = HTTPURLResponse(url: url, statusCode: 200, httpVersion: nil, headerFields: ["Content-Type": type]) else {
            throw URLError(.badServerResponse)
        }
        return (data, response)
    }
}
#endif
