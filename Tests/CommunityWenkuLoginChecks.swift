import Foundation
#if canImport(FoundationNetworking)
import FoundationNetworking
#endif

@main
struct CommunityWenkuLoginChecks {
    static func main() throws {
        typealias Policy = CommunityWenkuLogin
        for address in ["https://www.wenku8.net/", "https://www.wenku8.net:443/login.php"] {
            try expect(Policy.permits(URL(string: address)), "only the official HTTPS origin is allowed")
        }
        for address in ["http://www.wenku8.net/", "https://wenku8.net/", "https://www.wenku8.net:444/",
                        "https://www.wenku8.net.example.invalid/", "https://img.wenku8.com/",
                        "https://user:pass@www.wenku8.net/", "https://www.wenku8.net/#secret"] {
            try expect(!Policy.permits(URL(string: address)), "reject a foreign, downgraded or credential-bearing origin")
        }
        var request = URLRequest(url: URL(string: "https://www.wenku8.net/login.php")!)
        request.httpMethod = "POST"
        request.setValue("application/x-www-form-urlencoded", forHTTPHeaderField: "Content-Type")
        request.httpBody = Data("synthetic=fixture".utf8)
        try expect(Policy.permitsLoginRequest(request), "allow the source's original form request")
        request.setValue("Bearer synthetic", forHTTPHeaderField: "Authorization")
        try expect(!Policy.permitsLoginRequest(request), "never import another source's authorization")
        request.setValue(nil, forHTTPHeaderField: "Authorization")
        request.url = URL(string: "https://www.wenku8.net/login.php?password=synthetic")!
        try expect(!Policy.permitsLoginRequest(request), "credential-like queries do not enter the verification flow")
        func response(_ address: String, status: Int, headers: [String: String]) -> HTTPURLResponse {
            HTTPURLResponse(url: URL(string: address)!, statusCode: status, httpVersion: nil, headerFields: headers)!
        }
        let html = Data("<title>Just a moment...</title><script>__cf_chl_fixture</script>".utf8)
        try expect(Policy.requiresVerification(html, response: response("https://www.wenku8.net/login.php", status: 403,
                                                                       headers: ["Server": "cloudflare"])), "a challenge opens the user verification flow")
        try expect(Policy.requiresVerification(Data(), response: response("https://www.wenku8.net/", status: 200,
                                                                         headers: ["cf-mitigated": "challenge"])), "recognize Cloudflare's explicit challenge header")
        try expect(!Policy.requiresVerification(Data("ordinary page".utf8), response: response("https://www.wenku8.net/", status: 200,
                                                                                             headers: ["Server": "cloudflare"])), "ordinary CDN responses are not a challenge")
        try expect(!Policy.requiresVerification(html, response: response("https://other.invalid/", status: 403,
                                                                        headers: ["cf-mitigated": "challenge"])), "foreign origins cannot prompt for website verification")
        print("Wenku login policy checks passed")
    }

    private static func expect(_ condition: Bool, _ message: String) throws {
        if !condition { throw Failure(message: message) }
    }
    private struct Failure: Error { let message: String }
}
