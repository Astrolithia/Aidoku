import AidokuMacRunner
import Foundation

@main
struct CommunityThirdPartyLoginChecks {
    static func main() throws {
        try checkPicacomicPolicyAndDefaults()
        try checkNoyAcgPolicyAndDefaults()
        try checkMultiSelectPreferences()
        print("PASS: Picacomic JWT login/HMAC probe, NoyAcg multi-server cookie/defaults login, and multi-select source preferences")
    }

    private static func checkPicacomicPolicyAndDefaults() throws {
        // 1. Sign-in endpoint accepts empty Authorization header (as sent by zh.picacomic Wasm) on picaapi.picacomic.com only
        var signInReq = URLRequest(url: URL(string: "https://picaapi.picacomic.com/auth/sign-in")!)
        signInReq.httpMethod = "POST"
        signInReq.setValue("", forHTTPHeaderField: "Authorization")
        try expect(CommunityPicacomicLogin.permitsSignIn(signInReq), "allow zh.picacomic POST /auth/sign-in with empty Authorization")

        for bad in [
            "http://picaapi.picacomic.com/auth/sign-in",
            "https://manhuabika.com/auth/sign-in",
            "https://picaapi.picacomic.com/auth/sign-in?redirect=1",
            "https://picaapi.picacomic.com/comics"
        ] {
            var r = URLRequest(url: URL(string: bad)!)
            r.httpMethod = "POST"
            try expect(!CommunityPicacomicLogin.permitsSignIn(r), "reject unsafe Picacomic sign-in URL \(bad)")
        }

        // 2. Authenticated session requests & signed HMAC-SHA256 profile probe
        let jwt = "eyJhbGciOiJIUzI1NiIsInR5cCI6IkpXVCJ9.shiori.signature"
        guard let probe = CommunityPicacomicLogin.profileProbeRequest(token: jwt) else {
            throw Failure(reason: "missing Picacomic profile probe")
        }
        try expect(CommunityPicacomicLogin.permitsSessionRequest(probe, token: jwt), "signed probe matches session policy")
        try expect(!CommunityPicacomicLogin.permitsSessionRequest(probe, token: "different-jwt"), "reject mismatched JWT")
        try expect((probe.value(forHTTPHeaderField: "signature")?.count ?? 0) == 64, "HMAC-SHA256 hex signature is 64 chars")

        let tokenKind = CommunityTokenLogin.picacomic
        let saved = CommunityTokenLogin.Saved(token: jwt, username: "reader@example.com", mirror: nil)
        guard let kindProbe = tokenKind.probe(for: saved), let probeURL = kindProbe.url else {
            throw Failure(reason: "CommunityTokenLogin.picacomic probe missing")
        }
        let okResp = HTTPURLResponse(url: probeURL, statusCode: 200, httpVersion: nil, headerFields: nil)!
        let okBody = Data(#"{"code":200,"message":"success","data":{"user":{"_id":"1","name":"Shiori"}}}"#.utf8)
        try expect(tokenKind.verify(okBody, response: okResp, expected: probeURL) == .accepted, "valid Picacomic profile accepted")
        let expResp = HTTPURLResponse(url: probeURL, statusCode: 401, httpVersion: nil, headerFields: nil)!
        try expect(tokenKind.verify(Data(), response: expResp, expected: probeURL) == .expired, "401 marks Picacomic token expired")

        // 3. Staged vs Live Defaults Store (credentials never touch disk; ordinary preferences persist)
        let suiteName = "shiori.pica.checks.\(UUID().uuidString)"
        let prefs = UserDefaults(suiteName: suiteName)!
        defer { prefs.removePersistentDomain(forName: suiteName) }

        let live = CommunityPicacomicDefaults(live: true, preferences: prefs)
        let stage = CommunityPicacomicDefaults(live: false, preferences: prefs)
        live.setValue("2", forKey: "appChannel")
        try expect(stage.object(forKey: "appChannel") as? String == "2", "staged login sees selected appChannel")

        // Simulate zh.picacomic Wasm handle_basic_login sequence
        stage.setValue("reader@example.com", forKey: "username")
        stage.setValue("top-secret-pass", forKey: "password")
        try expect(stage.object(forKey: "username") as? String == "reader@example.com", "staged store holds transient username")
        try expect(stage.object(forKey: "password") as? String == "top-secret-pass", "staged store holds transient password for net::login()")
        stage.setValue(jwt, forKey: "token")

        try expect(live.adopt(stage, username: "reader@example.com"), "live store adopts staged JWT")
        stage.clear()
        try expect(stage.object(forKey: "password") == nil && live.object(forKey: "password") == nil, "password wiped after login")
        try expect(live.token == jwt, "live store serves JWT to Wasm defaults.get")
        for secretKey in ["token", "username", "password"] {
            try expect(prefs.object(forKey: "zh.picacomic.\(secretKey)") == nil, "Picacomic secrets never reach UserDefaults")
        }
    }

    private static func checkNoyAcgPolicyAndDefaults() throws {
        let suiteName = "shiori.noy.checks.\(UUID().uuidString)"
        let prefs = UserDefaults(suiteName: suiteName)!
        defer { prefs.removePersistentDomain(forName: suiteName) }

        try expect(CommunityNoyAcgLogin.activeDomain(in: prefs) == "noymanga.com", "default NoyAcg server is noymanga.com")
        prefs.set("noyteam.online", forKey: "zh.noyacg.server")
        try expect(CommunityNoyAcgLogin.activeDomain(in: prefs) == "noyteam.online", "respect configured NoyAcg mirror")
        prefs.set("evil.example", forKey: "zh.noyacg.server")
        try expect(CommunityNoyAcgLogin.activeDomain(in: prefs) == "noymanga.com", "reject undeclared NoyAcg server domain")

        var loginReq = URLRequest(url: URL(string: "https://api.noyteam.online/api/login")!)
        loginReq.httpMethod = "POST"
        try expect(CommunityNoyAcgLogin.permitsSignIn(loginReq, domain: "noyteam.online"), "allow POST https://api.<server>/api/login")
        try expect(!CommunityNoyAcgLogin.permitsSignIn(loginReq, domain: "noymanga.com"), "enforce active NoyAcg server match")

        var imgReq = URLRequest(url: URL(string: "https://img.noyteam.online/123/1.webp")!)
        imgReq.httpMethod = "GET"
        try expect(!CommunityNoyAcgLogin.permitsAPI(imgReq.url, domain: "noyteam.online"), "image CDN never receives NoyAcg session cookies")

        let cookie = HTTPCookie(properties: [
            .name: "NOY_SESSION",
            .value: "abc123xyz",
            .domain: "api.noyteam.online",
            .path: "/",
            .secure: "TRUE"
        ])!
        let snap = CommunityNoyAcgLogin.snapshot(from: [cookie], domain: "noyteam.online")
        let restored = CommunityNoyAcgLogin.restore(snap, domain: "noyteam.online")
        try expect(restored.count == 1 && restored[0].value == "abc123xyz", "round-trip NoyAcg session cookie")
        try expect(CommunityNoyAcgLogin.isExpiredPayload(Data(#"{"status":"login"}"#.utf8)), "detect NoyAcg relogin sentinel")

        let live = CommunityNoyAcgDefaults(live: true, preferences: prefs)
        try expect(live.object(forKey: "login.username") == nil, "guest before login")
        live.adopt(username: "noy_reader")
        try expect(live.object(forKey: "login.username") as? String == "noy_reader", "auth::is_logged_in() sees login.username")
        try expect(prefs.object(forKey: "zh.noyacg.login.username") == nil, "login.username stays in memory, not UserDefaults")
        live.clear()
        try expect(live.object(forKey: "login.username") == nil, "signOut clears login.username")
    }

    private static func checkMultiSelectPreferences() throws {
        let suiteName = "shiori.multiselect.checks.\(UUID().uuidString)"
        let defaults = UserDefaults(suiteName: suiteName)!
        defer { defaults.removePersistentDomain(forName: suiteName) }

        let json = Data(#"""
        [
          {
            "type": "group",
            "title": "內容設定",
            "items": [
              {
                "type": "multi-select",
                "key": "adult_mode",
                "title": "內容分級",
                "values": ["false", "true"],
                "titles": ["全年齡內容", "限制級內容"],
                "default": ["false"],
                "requires": "login",
                "refreshes": ["filters", "content"]
              }
            ]
          }
        ]
        """#.utf8)
        let settings = try JSONDecoder().decode([Setting].self, from: json)
        let signedInScope = CommunitySourcePreferences.Scope(
            sourceID: "zh.noyacg",
            installedIDs: ["zh.noyacg"],
            activeLoginKey: "login"
        )
        let prefs = CommunitySourcePreferences(settings: settings, scope: signedInScope)
        try expect(!prefs.hasUnsupportedSettings && prefs.groups.count == 1, "multi-select is natively supported")
        let control = prefs.groups[0].controls[0]
        try expect(prefs.isEnabled(control, in: defaults), "active login unlocks NoyAcg adult_mode")
        try expect(prefs.values(in: defaults)[control.id] == .multiSelection(["false"]), "default multi-select value")
        try expect(prefs.store(.multiSelection(["false", "true"]), for: control.id, in: defaults), "store multi-select array")
        try expect(defaults.stringArray(forKey: "zh.noyacg.adult_mode") == ["false", "true"], "Runner-compatible [String] stored")
        try expect(!prefs.store(.multiSelection(["undeclared"]), for: control.id, in: defaults), "reject undeclared multi-select option")
    }

    private static func expect(_ condition: Bool, _ reason: String) throws {
        if !condition { throw Failure(reason: reason) }
    }

    private struct Failure: Error, CustomStringConvertible {
        let reason: String
        var description: String { reason }
    }
}
