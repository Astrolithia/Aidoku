import Foundation
#if canImport(FoundationNetworking)
import FoundationNetworking
#endif

@main
struct CommunityZaimanhuaLoginChecks {
    static func main() throws {
        try checkRequests()
        try checkStores()
        try expect(CommunityZaimanhuaLogin.isExpired(status: 401, data: Data()), "unauthorized HTTP response ends the memory session")
        try expect(CommunityZaimanhuaLogin.isExpired(status: 200, data: Data(#"{"errno":99}"#.utf8)), "plugin API reports expired tokens with errno 99")
        try expect(!CommunityZaimanhuaLogin.isExpired(status: 200, data: Data(#"{"errno":0,"data":[]}"#.utf8))
                   && !CommunityZaimanhuaLogin.isExpired(status: 503, data: Data()), "normal responses and transient failures keep the session")
        print("Community Zaimanhua authentication checks passed")
    }

    private static func checkRequests() throws {
        let login = "https://account-api.zaimanhua.com/v1/login/passwd"
        try expect(CommunityZaimanhuaLogin.permitsSignIn(request(login, method: "POST"), token: nil), "v7's official credential POST is allowed")
        for url in [login + "?to=other", login + "/extra", login + "#next", login.replacingOccurrences(of: "https:", with: "http:"),
                    "https://account-api.zaimanhua.com.example.org/v1/login/passwd", "https://www.zaimanhua.com/v1/login/passwd",
                    "https://user@account-api.zaimanhua.com/v1/login/passwd", "https://account-api.zaimanhua.com:8443/v1/login/passwd"] {
            try expect(!CommunityZaimanhuaLogin.permitsSignIn(request(url, method: "POST"), token: nil), "no credential POST to \(url)")
        }
        try expect(!CommunityZaimanhuaLogin.permitsSignIn(request(login), token: nil), "unexpected method is rejected")
        let profile = request("https://account-api.zaimanhua.com/v1/userInfo/get", token: "sample")
        try expect(CommunityZaimanhuaLogin.permitsSignIn(profile, token: "sample")
                   && !CommunityZaimanhuaLogin.permitsSignIn(profile, token: nil), "profile lookup requires the token obtained in the same attempt")
        let content = request("https://v4api.zaimanhua.com/app/v1/comic", token: "sample")
        try expect(CommunityZaimanhuaLogin.permitsSessionRequest(content, token: "sample")
                   && !CommunityZaimanhuaLogin.permitsSessionRequest(content, token: "replaced"), "content uses the current session token, never an older one")
        try expect(!CommunityZaimanhuaLogin.permitsSessionRequest(request("https://img.zaimanhua.com/cover", token: "sample"), token: "sample"),
                   "image hosts never get a bearer token")
    }

    private static func checkStores() throws {
        let suite = "AidokuZaimanhuaChecks-\(UUID().uuidString)"
        guard let preferences = UserDefaults(suiteName: suite) else { throw Failure(reason: "could not create isolated suite") }
        defer { preferences.removePersistentDomain(forName: suite) }
        let live = CommunityZaimanhuaDefaults(preferences: preferences)
        let stage = CommunityZaimanhuaDefaults()
        let tokenKey = CommunityZaimanhuaLogin.tokenKey
        let profileKey = CommunityZaimanhuaLogin.profileKey
        let usernameKey = CommunityZaimanhuaLogin.usernameKey
        live.setValue(true, forKey: "chapterComments")
        try expect(preferences.bool(forKey: "zh.zaimanhua.chapterComments") && stage.object(forKey: "chapterComments") == nil,
                   "only ordinary preferences persist, and staged login cannot see them")
        live.setValue("not-a-bool", forKey: "chapterComments")
        try expect(preferences.bool(forKey: "zh.zaimanhua.chapterComments"), "ordinary settings cannot persist string tokens")
        preferences.set("preexisting", forKey: "zh.zaimanhua.auth_token")
        try expect(live.token == nil && stage.token == nil, "never read a token from UserDefaults")
        preferences.removeObject(forKey: "zh.zaimanhua.auth_token")
        stage.setValue("sample", forKey: tokenKey)
        stage.setValue(Data([4, 3]), forKey: profileKey)
        stage.setValue("password", forKey: "login.password")
        try expect(live.token == nil && stage.object(forKey: "login.password") == nil, "no token before commit and never retain the password")
        try expect(live.adopt(stage, username: "reader") && live.token == "sample", "accept the token even with no cookies")
        stage.clear()
        try expect(live.object(forKey: profileKey) as? Data == Data([4, 3]) && live.object(forKey: usernameKey) as? String == "reader",
                   "success copies only account state needed by the live source")
        stage.setValue("   ", forKey: tokenKey)
        try expect(!live.adopt(stage, username: "failed") && live.token == "sample", "rejected or empty replacement leaves the old session intact")
        for key in [tokenKey, usernameKey, profileKey, "login.password"] {
            try expect(preferences.object(forKey: "zh.zaimanhua.\(key)") == nil, "account data never reaches disk")
        }
        live.clear()
        live.setValue(Data([7]), forKey: profileKey)
        live.setValue("late-token", forKey: tokenKey)
        try expect(live.token == nil && live.object(forKey: profileKey) == nil && live.object(forKey: usernameKey) == nil
                   && preferences.bool(forKey: "zh.zaimanhua.chapterComments"), "logout clears secrets, not preferences; stale writes cannot resurrect a session")
    }

    private static func request(_ string: String, method: String = "GET", token: String? = nil) -> URLRequest {
        var request = URLRequest(url: URL(string: string)!)
        request.httpMethod = method
        if let token { request.setValue("Bearer \(token)", forHTTPHeaderField: "Authorization") }
        return request
    }

    private static func expect(_ condition: Bool, _ reason: String) throws {
        if !condition { throw Failure(reason: reason) }
    }

    private struct Failure: Error { let reason: String }
}
