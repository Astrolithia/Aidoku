import Foundation

@main
struct OPDSDownloadRouteChecks {
    static func main() throws {
        let url = URL(string: "https://opds.example/opds/files/book.cbz")!
        let origin = OPDSOrigin(url)!
        let mirror = URL(string: "https://storage.example/file.cbz")!
        try expect(OPDSDownloadRoute(url: mirror, origin: origin) == nil, "foreign URLs cannot start a download")
        var route = OPDSDownloadRoute(url: url, origin: origin)!
        try expect(!route.acceptsResponse(from: mirror), "reject an unexpected origin in the transport response")
        let relative = try route.follow(status: 302, location: "../deliver/book.cbz")
        try expect(relative && route.url.path == "/opds/deliver/book.cbz" && route.usesCredentials,
                   "a relative HTTPS 302 keeps authenticated delivery on the same origin")
        let signed = "https://storage.example/file.cbz?sig=abc%2F123%2B%3D"
        let crossSite = try route.follow(status: 302, location: signed)
        try expect(crossSite && route.url.absoluteString == signed && !route.usesCredentials && route.acceptsResponse(from: mirror),
                   "preserve the signed URL exactly and switch to an anonymous session")
        let back = try route.follow(status: 307, location: "https://opds.example/opds/return.cbz")
        try expect(back && !route.usesCredentials, "a chain leaving the origin never regains credentials")
        let notRedirect = try route.follow(status: 206, location: signed)
        try expect(!notRedirect, "a partial HTTP response is not a redirect")
        let differentPort = try OPDSDownloadRoute(url: url, origin: origin).map { start in
            var candidate = start
            _ = try candidate.follow(status: 308, location: "https://opds.example:8443/file.cbz")
            return candidate.usesCredentials
        }
        try expect(differentPort == false, "a different port uses an anonymous session")

        let invalid: [String?] = [nil, "", "http://opds.example/file.cbz", "https://user:pass@storage.example/file.cbz",
                                  "file:///tmp/file.cbz", "https://storage.example/file.cbz#secret"]
        for item in invalid {
            var route = OPDSDownloadRoute(url: url, origin: origin)!
            do {
                _ = try route.follow(status: 302, location: item)
                throw Failure(description: "accepted an unsafe redirect")
            } catch OPDSDownloadRoute.Failure.unsafeLocation {
                try expect(route.url == url && route.usesCredentials, "an invalid redirect cannot mutate route state")
            }
        }
        var loop = OPDSDownloadRoute(url: url, origin: origin)!
        _ = try loop.follow(status: 301, location: "/hop")
        do {
            _ = try loop.follow(status: 303, location: url.absoluteString)
            throw Failure(description: "accepted a loop")
        } catch OPDSDownloadRoute.Failure.tooManyRedirects { }
        var long = OPDSDownloadRoute(url: url, origin: origin)!
        for hop in 1...5 { _ = try long.follow(status: 308, location: "/hop-\(hop)") }
        do {
            _ = try long.follow(status: 308, location: "/hop-6")
            throw Failure(description: "accepted a sixth redirect")
        } catch OPDSDownloadRoute.Failure.tooManyRedirects { }
        print("OPDS download redirect checks passed")
    }

    private static func expect(_ condition: Bool, _ message: String) throws {
        if !condition { throw Failure(description: message) }
    }

    private struct Failure: Error, CustomStringConvertible { let description: String }
}
