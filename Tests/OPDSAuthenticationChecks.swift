import Foundation

@main
struct OPDSAuthenticationChecks {
    static func main() throws {
        let root = URL(string: "https://library.example/opds/index.xml")!
        let origin = OPDSOrigin(root)!
        let legacy = #"{"id":"3BD9B0E8-E651-405D-BC55-A380620BE671","name":"Old","address":"https://library.example/opds/index.xml","username":"","remembersPassword":false}"#
        let previous = try JSONDecoder().decode(OPDSSavedServer.self, from: Data(legacy.utf8))
        precondition(previous.matches(root, username: "", authentication: .standard))
        precondition(!previous.matches(root, username: "", authentication: .bearer))
        let saved = OPDSSavedServer(id: UUID(), name: "Library", address: root, username: "", remembersPassword: true, authentication: .bearer)
        let encoded = try JSONEncoder().encode(saved)
        let restored = try JSONDecoder().decode(OPDSSavedServer.self, from: encoded)
        precondition(restored == saved && restored.mode == .bearer)
        precondition(restored.matches(URL(string: "https://LIBRARY.example:443/opds/index.xml")!, username: "", authentication: .bearer))
        precondition(!restored.matches(root, username: "", authentication: .standard))
        precondition(!restored.matches(root.appendingPathComponent("other"), username: "", authentication: .bearer))
        precondition(OPDSSavedServer.persistableAddress(URL(string: "https://library.example/feed?temporary=1")!) == nil)

        let auth = try OPDSCredentials(authentication: .bearer, username: "ignored", secret: " example-only-42==\n")
        let basic = try OPDSCredentials(authentication: .standard, username: "demo", secret: "password")
        let anonymous = try OPDSCredentials(authentication: .standard, username: "", secret: "ignored")
        for secret in ["", "  ", "Bearer value", "a\r\nb", "a\u{0}b", "a\tb"] {
            do {
                _ = try OPDSCredentials(authentication: .bearer, username: "", secret: secret)
                preconditionFailure("invalid input accepted")
            } catch is OPDSCredentials.InvalidToken {}
        }
        let header = "Authorization"
        for path in ["index.xml", "recent.xml", "covers/123.jpg", "books/123/download"] {
            let url = URL(string: path, relativeTo: root)!.absoluteURL
            let request = auth.request(for: url, origin: origin, accepts: "*/*")!
            precondition(request.value(forHTTPHeaderField: header) == "Bearer example-only-42==")
            precondition(request.url == url)
            for other in [basic, anonymous] {
                let clean = other.request(for: url, origin: origin, accepts: "*/*")!
                precondition(clean.value(forHTTPHeaderField: header) == nil)
            }
        }
        for external in ["https://other.example", "https://library.example:8443", "http://library.example", "https://user@library.example"] {
            precondition(auth.request(for: URL(string: external)!, origin: origin, accepts: "*") == nil)
        }
        var route = OPDSDownloadRoute(url: root, origin: origin)!
        for (location, authenticated) in [("/file", true), ("https://cdn.example/file", false), ("https://library.example/back", false)] {
            let followed = try route.follow(status: 302, location: location)
            precondition(followed)
            let request = auth.request(for: route.url, origin: origin, accepts: "*", usesCredentials: route.usesCredentials)!
            precondition((request.value(forHTTPHeaderField: header) != nil) == authenticated)
        }
        let first = OPDSLocalIdentity.acquisitionKey(url: root, account: "", authentication: saved.mode)
        precondition(first != nil && first == OPDSLocalIdentity.acquisitionKey(url: root, account: "", authentication: restored.mode))
        precondition(first != OPDSLocalIdentity.acquisitionKey(url: root, account: ""))
        precondition(first != OPDSLocalIdentity.acquisitionKey(url: root, account: "", format: .epub, authentication: .bearer))
        print("OPDS authentication, legacy profiles, origin isolation and local identity checks passed")
    }
}
