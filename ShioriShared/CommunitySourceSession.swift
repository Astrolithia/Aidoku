import AidokuMacRunner
import Combine
import Foundation

@MainActor
final class CommunitySourceSession: ObservableObject {
    @Published private(set) var signedInSettingKey: String?
    @Published private(set) var isSigningIn = false
    @Published private(set) var zeroSessionNotice: String?
    @Published private(set) var remembersZeroSession = false
    @Published private(set) var remembersNoySession = false
    @Published private(set) var noySessionNotice: String?
    @Published private(set) var remembersTokenSession = false
    @Published private(set) var tokenSessionNotice: String?
    @Published private(set) var copySessionVersion = 0
    var isSignedIn: Bool { signedInSettingKey != nil }

    private static var sessions: [String: CommunitySourceSession] = [:]
    private let zaimanhuaDefaults: CommunityZaimanhuaDefaults?
    private let copyDefaults: CommunityCopyDefaults?
    private let picacomicDefaults: CommunityPicacomicDefaults?
    private let noyDefaults: CommunityNoyAcgDefaults?
    private let tokenVault: CommunityTokenVault?
    private var activeCopyMirror: URL?
    private var activeNoyDomain: String?
    private var tokenRestore: Task<Void, Never>?
    private var tokenRetryAfter = Date.distantPast
    private var usesToken: Bool { tokenVault != nil }
    private let usesZeroSession: Bool
    private let usesNoySession: Bool
    private let usesWenkuSession: Bool
    private let isMihonSource: Bool
    private let extractsBaoziCover: Bool
    private var baoziCovers: [String: CommunityWorkRecovery.BaoziCoverObservation] = [:]
    private var baoziCoverOrder: [String] = []
    private var wenkuUserAgent: String?
    private var activeWenkuTransport: CommunityWenkuVerification?
    private var pendingWenkuVerification: CommunityWenkuVerification?
    private var zeroSession: URLSession?
    private var zeroRestore: Task<Void, Never>?
    private var zeroRetryAfter = Date.distantPast
    private var noySession: URLSession?
    private var noyRestore: Task<Void, Never>?
    private var noyRetryAfter = Date.distantPast
    private var session: URLSession
    private var copyAuthSession: URLSession?
    private var pendingSignIn: URLSession?
    private var generation = 0

    private let offline: Bool

    // Never look up an existing session or vault by an untrusted legacy manifest ID.
    static func legacyOffline() -> CommunitySourceSession { CommunitySourceSession(sourceID: "") }

    private init(sourceID: String) {
        offline = sourceID.isEmpty
        let kind = CommunityTokenLogin(rawValue: sourceID)
        tokenVault = kind.map(CommunityTokenVault.init)
        copyDefaults = kind == .copy ? CommunityCopyDefaults(live: true) : nil
        picacomicDefaults = kind == .picacomic ? CommunityPicacomicDefaults(live: true) : nil
        usesZeroSession = sourceID == CommunityZeroLogin.sourceID
        usesNoySession = sourceID == CommunityNoyAcgLogin.sourceID
        noyDefaults = usesNoySession ? CommunityNoyAcgDefaults(live: true) : nil
        usesWenkuSession = sourceID == CommunityWenkuLogin.sourceID
        isMihonSource = MihonSourceStore.isMihonSourceID(sourceID)
        extractsBaoziCover = sourceID == CommunityWorkRecovery.baoziSourceID
        remembersZeroSession = usesZeroSession && CommunityZeroSessionVault.rememberedID != nil
        remembersNoySession = usesNoySession && CommunityNoyAcgSessionVault.rememberedID != nil
        zaimanhuaDefaults = kind == .zaimanhua ? .init(preferences: .standard) : nil
        session = URLSession(configuration: Self.makeConfiguration(usesToken: kind == .zaimanhua || kind == .picacomic))
        copyAuthSession = kind == .copy ? URLSession(configuration: Self.makeConfiguration(usesToken: true)) : nil
        remembersTokenSession = tokenVault?.id != nil
        if kind == .copy { CommunityCopyDefaults.removeLegacyAuthentication() }
        if kind == .picacomic { CommunityPicacomicDefaults.removeLegacyAuthentication() }
        if usesNoySession { CommunityNoyAcgDefaults.removeLegacyAuthentication() }
    }

    static func forSource(_ id: String) -> CommunitySourceSession {
        if let existing = sessions[id] { return existing }
        let session = CommunitySourceSession(sourceID: id)
        sessions[id] = session
        return session
    }

    static func discard(_ id: String) {
        if let session = sessions.removeValue(forKey: id) { session.signOut() }
        else if id == CommunityZeroLogin.sourceID { CommunityZeroSessionVault.forget() }
        else if id == CommunityNoyAcgLogin.sourceID {
            CommunityNoyAcgSessionVault.forget()
            CommunityNoyAcgDefaults.removeLegacyAuthentication()
        }
        else if let kind = CommunityTokenLogin(rawValue: id) {
            CommunityTokenVault(kind).forget()
            if kind == .copy { CommunityCopyDefaults.removeLegacyAuthentication() }
            if kind == .picacomic { CommunityPicacomicDefaults.removeLegacyAuthentication() }
        }
    }

    var interpreterConfiguration: AidokuMacRunner.InterpreterConfiguration {
        let store: (any SourceDefaultsStore)? =
            (zaimanhuaDefaults as (any SourceDefaultsStore)?)
            ?? (copyDefaults as (any SourceDefaultsStore)?)
            ?? (picacomicDefaults as (any SourceDefaultsStore)?)
            ?? (noyDefaults as (any SourceDefaultsStore)?)
        return .init(printHandler: { _ in }, requestHandler: { [self] request in
            try await data(for: request)
        }, defaultsStore: store)
    }

    func data(for request: URLRequest) async throws -> (Data, URLResponse) {
        guard !offline else { throw URLError(.notConnectedToInternet) }
#if os(macOS) && DEBUG
        if CommunityShelfFixture.isActive { return try CommunityShelfFixture.response(for: request) }
#endif
        if let zeroSession, CommunityZeroLogin.permits(request.url) {
            let active = generation
            let result = try await zeroSession.data(for: request)
            if generation == active, request.httpMethod == "GET", let url = request.url, CommunityZeroLogin.isHome(url),
               case .guest = CommunityZeroLogin.verify(result.0, response: result.1) {
                signOut()
                zeroSessionNotice = "Zero 登录已失效，请重新登录。"
            }
            return result
        }
        if usesNoySession {
            let domain = CommunityNoyAcgLogin.activeDomain()
            if let activeNoyDomain, activeNoyDomain != domain {
                noyServerDidChange()
            }
            if let noySession, CommunityNoyAcgLogin.permitsAPI(request.url, domain: domain) {
                let active = generation
                let result = try await noySession.data(for: request, delegate: NoLoginRedirects.shared)
                if generation == active, CommunityNoyAcgLogin.isExpiredPayload(result.0) {
                    signOut()
                    noySessionNotice = "NoyAcg 登录已失效，请重新登录。"
                }
                return result
            }
            var anon = request
            anon.httpShouldHandleCookies = false
            anon.setValue(nil, forHTTPHeaderField: "Cookie")
            anon.setValue(nil, forHTTPHeaderField: "Authorization")
            return try await session.data(for: anon)
        }
        if usesWenkuSession {
            var scoped = request
            if CommunityWenkuLogin.permits(request.url) {
                if let activeWenkuTransport, activeWenkuTransport.hasVerified {
                    return try await activeWenkuTransport.performSessionRequest(scoped)
                }
                if let wenkuUserAgent { scoped.setValue(wenkuUserAgent, forHTTPHeaderField: "User-Agent") }
                return try await session.data(for: scoped, delegate: CommunityWenkuNetworkPolicy())
            }
            // Covers and external requests remain anonymous; website cookies never go to a CDN or redirect.
            scoped.httpShouldHandleCookies = false
            scoped.setValue(nil, forHTTPHeaderField: "Cookie")
            scoped.setValue(nil, forHTTPHeaderField: "Authorization")
            return try await session.data(for: scoped, delegate: NoLoginRedirects.shared)
        }
        let authValue = request.value(forHTTPHeaderField: "Authorization")
        let hasAuthorization = authValue != nil && authValue?.isEmpty == false
        let hasCookie = request.value(forHTTPHeaderField: "Cookie") != nil
        if let picacomicDefaults, hasAuthorization || hasCookie {
            guard CommunityPicacomicLogin.permitsSessionRequest(request, token: picacomicDefaults.token) else {
                throw URLError(.userAuthenticationRequired)
            }
            let active = generation
            let result = try await session.data(for: request, delegate: NoLoginRedirects.shared)
            if generation == active, let http = result.1 as? HTTPURLResponse,
               CommunityPicacomicLogin.isExpired(status: http.statusCode, data: result.0) {
                expireTokenSession()
            }
            return result
        }
        if let copyDefaults, let copyAuthSession, hasAuthorization || hasCookie {
            guard activeCopyMirror == copyDefaults.mirror,
                  CommunityTokenLogin.permitsCopySession(request, token: copyDefaults.token, mirror: activeCopyMirror) else {
                throw URLError(.userAuthenticationRequired)
            }
            let active = generation
            let result = try await copyAuthSession.data(for: request, delegate: NoLoginRedirects.shared)
            // Only the primary mirror's authenticated read can confirm expiry; the fallback can reject valid tokens.
            if generation == active, activeCopyMirror == copyDefaults.mirror, request.httpMethod == "GET", let url = request.url,
               CommunityTokenLogin.copy.verify(result.0, response: result.1, expected: url) == .expired {
                expireTokenSession()
            }
            return result
        }
        guard let zaimanhuaDefaults, hasAuthorization || hasCookie else {
            if isMihonSource, hasAuthorization {
                return try await session.data(for: request, delegate: NoLoginRedirects.shared)
            }
            let result = try await session.data(for: request)
            if extractsBaoziCover, (request.httpMethod ?? "GET").uppercased() == "GET",
               let http = result.1 as? HTTPURLResponse, http.statusCode == 200,
               let observation = CommunityWorkRecovery.baoziCoverObservation(
                from: result.0, requestURL: request.url, finalURL: http.url
               ) {
                recordBaoziCover(observation)
            }
            return result
        }
        guard CommunityZaimanhuaLogin.permitsSessionRequest(request, token: zaimanhuaDefaults.token) else {
            throw URLError(.userAuthenticationRequired)
        }
        let active = generation
        let (data, response) = try await session.data(for: request, delegate: NoLoginRedirects.shared)
        if generation == active, let response = response as? HTTPURLResponse, response.url == request.url,
           CommunityZaimanhuaLogin.isExpired(status: response.statusCode, data: data) {
            expireTokenSession()
        }
        return (data, response)
    }

    func signIn(
        source: AidokuMacRunner.Source,
        setting: AidokuMacRunner.Setting,
        username: String,
        password: String,
        rememberSession: Bool = false
    ) async throws {
        guard !offline, !isSigningIn, source.features.handlesBasicLogin,
              case .login(let login) = setting.value, login.method == .basic,
              let folder = source.url else { throw SignInError.unavailable }

        if usesToken, setting.key != CommunityTokenLogin.settingKey || username.utf8.count > 512 { throw SignInError.unavailable }
        if usesWenkuSession, setting.key != CommunityWenkuLogin.settingKey { throw SignInError.unavailable }
        if usesNoySession, setting.key != CommunityNoyAcgLogin.settingKey || username.utf8.count > 512 { throw SignInError.unavailable }
        let wenku = usesWenkuSession ? CommunityWenkuVerification() : nil
        let stage = zaimanhuaDefaults.map { _ in CommunityZaimanhuaDefaults() }
        let mirror = copyDefaults?.mirror
        if copyDefaults != nil, mirror == nil { throw SignInError.noSecureHost }
        let copyStage = copyDefaults.map { _ in CommunityCopyDefaults(mirror: mirror) }
        let picaStage = picacomicDefaults.map { _ in CommunityPicacomicDefaults(live: false) }
        let noyDomain = usesNoySession ? CommunityNoyAcgLogin.activeDomain() : nil
        let noyStage = usesNoySession ? CommunityNoyAcgDefaults(live: false) : nil
        let store: (any SourceDefaultsStore)? =
            (stage as (any SourceDefaultsStore)?)
            ?? (copyStage as (any SourceDefaultsStore)?)
            ?? (picaStage as (any SourceDefaultsStore)?)
            ?? (noyStage as (any SourceDefaultsStore)?)
        let websitePolicy = HTTPSLoginPolicy(urls: source.urls, zeroOnly: usesZeroSession)
        guard usesToken || usesNoySession || !websitePolicy.hosts.isEmpty else { throw SignInError.noSecureHost }
        let config = Self.makeConfiguration(usesToken: usesToken)
        let cookies = config.httpCookieStorage
        let delegate: any URLSessionTaskDelegate
        if wenku != nil { delegate = CommunityWenkuNetworkPolicy() }
        else if usesToken || usesNoySession { delegate = NoLoginRedirects.shared }
        else { delegate = websitePolicy }
        let authSession = URLSession(configuration: config, delegate: delegate, delegateQueue: nil)
        let attempt = generation
        pendingSignIn = authSession
        pendingWenkuVerification = wenku
        isSigningIn = true
        if usesZeroSession { zeroSessionNotice = nil }
        if usesNoySession { noySessionNotice = nil }
        if usesToken { tokenSessionNotice = nil }
        defer {
            authSession.invalidateAndCancel()
            stage?.clear()
            copyStage?.clear()
            picaStage?.clear()
            noyStage?.clear()
            pendingSignIn = nil
            wenku?.cancelIfUnpromoted()
            pendingWenkuVerification = nil
            isSigningIn = false
        }

        // Use a fresh interpreter so a rejected attempt cannot overwrite an existing session.
        let authSource = try await AidokuMacRunner.Source(
            url: folder,
            interpreterConfig: .init(printHandler: { _ in }, requestHandler: { request in
                let permitted = if let stage {
                    CommunityZaimanhuaLogin.permitsSignIn(request, token: stage.token)
                } else if copyStage != nil {
                    CommunityTokenLogin.permitsCopySignIn(request, mirror: mirror)
                } else if picaStage != nil {
                    CommunityPicacomicLogin.permitsSignIn(request)
                } else if let noyDomain {
                    CommunityNoyAcgLogin.permitsSignIn(request, domain: noyDomain)
                } else {
                    websitePolicy.permits(request.url)
                }
                guard permitted else { throw URLError(.unsupportedURL) }
                if let wenku { return try await wenku.data(for: request, using: authSession) }
                return try await authSession.data(for: request)
            }, defaultsStore: store)
        )
        guard authSource.key == source.key, authSource.features.handlesBasicLogin else {
            throw SignInError.unavailable
        }
        let accepted: Bool
        do { accepted = try await authSource.handleBasicLogin(key: setting.key, username: username, password: password) }
        catch {
            if let verificationFailure = wenku?.failure { throw verificationFailure }
            throw error
        }
        try Task.checkCancellation()
        guard generation == attempt else { throw CancellationError() }
        if let verificationFailure = wenku?.failure { throw verificationFailure }
        guard accepted else { throw SignInError.rejected }

        if usesToken {
            guard copyDefaults?.mirror == mirror else { throw CancellationError() }
            guard let token = stage?.token ?? copyStage?.token ?? picaStage?.token,
                  CommunityTokenLogin.validToken(token) else {
                throw SignInError.noSession
            }
            if let stage, let zaimanhuaDefaults {
                guard zaimanhuaDefaults.adopt(stage, username: username) else { throw SignInError.noSession }
            } else if let picaStage, let picacomicDefaults {
                guard picacomicDefaults.adopt(picaStage, username: username) else { throw SignInError.noSession }
            } else {
                copyDefaults?.adopt(token: token, username: username)
                activeCopyMirror = mirror
            }
            replaceSession(with: [])
            generation &+= 1
            signedInSettingKey = setting.key
            if copyDefaults != nil { copySessionVersion &+= 1 }
            await persistToken(.init(token: token, username: username, mirror: mirror), remember: rememberSession)
            Self.notifySessionChanged(for: source.key)
            return
        } else if usesNoySession, let noyDomain {
            let received = cookies?.cookies ?? []
            let scoped = received.filter { CommunityNoyAcgLogin.isCookieForDomain($0, domain: noyDomain) }
            guard !scoped.isEmpty else { throw SignInError.noSession }
            noySession?.invalidateAndCancel()
            noySession = Self.makeNoySession(scoped)
            noyDefaults?.adopt(username: username)
            activeNoyDomain = noyDomain
            forgetNoySession()
            generation &+= 1
            signedInSettingKey = setting.key
            if rememberSession, setting.key == CommunityNoyAcgLogin.settingKey {
                await saveNoySession(scoped, username: username, domain: noyDomain)
            }
            Self.notifySessionChanged(for: source.key)
            return
        } else {
            var received = cookies?.cookies ?? []
            if let wenku, wenku.hasVerified {
                let webCookies = await wenku.allWebsiteCookies()
                received.append(contentsOf: webCookies)
            }
            if usesZeroSession {
                let scoped = received.filter(CommunityZeroLogin.isCookieForWebsite)
                guard !scoped.isEmpty else { throw SignInError.noSession }
                zeroSession?.invalidateAndCancel()
                zeroSession = Self.makeZeroSession(scoped)
                forgetZeroSession()
                generation &+= 1
                signedInSettingKey = setting.key
                if rememberSession, setting.key == CommunityZeroLogin.settingKey { await saveZeroSession(scoped) }
                Self.notifySessionChanged(for: source.key)
                return
            }
            let acceptedCookies = usesWenkuSession ? received.filter(CommunityWenkuLogin.isWebsiteCookie) : received
            guard !acceptedCookies.isEmpty else { throw SignInError.noSession }
            replaceSession(with: acceptedCookies)
            if let wenku {
                wenkuUserAgent = wenku.userAgent
                activeWenkuTransport?.cancel()
                if wenku.hasVerified {
                    wenku.promoteToActiveSession()
                    activeWenkuTransport = wenku
                } else {
                    activeWenkuTransport = nil
                }
            }
        }
        generation &+= 1
        signedInSettingKey = setting.key
        Self.notifySessionChanged(for: source.key)
    }

    static let sessionChanged = Notification.Name("CommunitySourceSession.sessionChanged")

    static func notifySessionChanged(for sourceID: String) {
        NotificationCenter.default.post(name: sessionChanged, object: sourceID)
    }

    func prepareTokenSession(for source: AidokuMacRunner.Source) async {
        if usesNoySession {
            await restoreNoyIfNeeded()
            return
        }
        guard let vault = tokenVault else { return }
        let previousMirror = copyDefaults?.mirror
        copyDefaults?.configure(urls: source.urls)
        if activeCopyMirror != nil, activeCopyMirror != copyDefaults?.mirror { copyMirrorDidChange() }
        if previousMirror != copyDefaults?.mirror { tokenRetryAfter = .distantPast }
        guard source.features.handlesBasicLogin, !isSigningIn, !isSignedIn, let id = vault.id else { return }
        if let tokenRestore { await tokenRestore.value; return }
        guard Date.now >= tokenRetryAfter else { return }
        tokenRetryAfter = Date.now.addingTimeInterval(30)
        let attempt = generation
        let task = Task { await restoreToken(vault, id: id, generation: attempt) }
        tokenRestore = task
        await task.value
        tokenRestore = nil
    }

    private func restoreToken(_ vault: CommunityTokenVault, id: UUID, generation attempt: Int) async {
        func stillCurrent() -> Bool { !Task.isCancelled && !isSigningIn && generation == attempt && vault.id == id }
        do {
            let saved = try await vault.load(id)
            guard stillCurrent() else { return }
            guard let saved, let request = vault.kind.probe(for: saved), let url = request.url else {
                forgetTokenSession()
                tokenSessionNotice = "没有可恢复的登录会话，请重新登录。"
                return
            }
            guard saved.mirror == copyDefaults?.mirror else {
                copyMirrorDidChange()
                return
            }
            let (bytes, response) = try await (copyAuthSession ?? session).bytes(for: request, delegate: NoLoginRedirects.shared)
            defer { bytes.task.cancel() }
            let limit = 128 * 1024
            var data = Data()
            if (response as? HTTPURLResponse)?.statusCode == 200 {
                guard response.expectedContentLength <= Int64(limit) else { throw URLError(.dataLengthExceedsMaximum) }
                for try await byte in bytes {
                    guard data.count < limit else { throw URLError(.dataLengthExceedsMaximum) }
                    data.append(byte)
                }
            }
            guard stillCurrent(), saved.mirror == copyDefaults?.mirror else { return }
            switch vault.kind.verify(data, response: response, expected: url) {
            case .accepted:
                zaimanhuaDefaults?.adopt(token: saved.token, username: saved.username)
                copyDefaults?.adopt(token: saved.token, username: saved.username)
                picacomicDefaults?.adopt(token: saved.token, username: saved.username)
                activeCopyMirror = saved.mirror
                signedInSettingKey = CommunityTokenLogin.settingKey
                if copyDefaults != nil { copySessionVersion &+= 1 }
                tokenSessionNotice = nil
            case .expired:
                expireTokenSession()
            case .inconclusive:
                tokenSessionNotice = "暂时无法验证登录。已保留会话，稍后重新打开图源可重试。"
            }
        } catch {
            if stillCurrent() { tokenSessionNotice = "暂时无法恢复登录。已保留会话，稍后重新打开图源可重试。" }
        }
    }

    private func persistToken(_ saved: CommunityTokenLogin.Saved, remember: Bool) async {
        guard let vault = tokenVault else { return }
        forgetTokenSession()
        guard remember else { return }
        let attempt = generation
        do {
            let id = try await vault.stage(saved)
            guard generation == attempt, !Task.isCancelled, isSignedIn, copyDefaults?.mirror == saved.mirror else {
                vault.discard(id)
                return
            }
            vault.use(id)
            remembersTokenSession = true
        } catch {
            if generation == attempt { tokenSessionNotice = "未能将会话存入钥匙串。本次登录仍然有效。" }
        }
    }

    func forgetTokenSession() {
        guard let tokenVault else { return }
        tokenVault.forget()
        remembersTokenSession = false
        tokenSessionNotice = nil
    }

    func copyMirrorDidChange() {
        guard copyDefaults != nil else { return }
        let hadSession = isSignedIn || remembersTokenSession
        signOut()
        if hadSession { tokenSessionNotice = "站点已切换，请在当前站点重新登录。" }
    }

    private func expireTokenSession() {
        signOut()
        tokenSessionNotice = "登录会话已失效，请重新登录。"
    }

    func restoreZeroIfNeeded() async {
        guard usesZeroSession, !isSignedIn, !isSigningIn else { return }
        if let zeroRestore { await zeroRestore.value; return }
        guard Date.now >= zeroRetryAfter, let id = CommunityZeroSessionVault.rememberedID else { return }
        zeroRetryAfter = Date.now.addingTimeInterval(60)
        let task = Task { [weak self] in await self?.restoreZeroSession(id) ?? () }
        zeroRestore = task
        await task.value
        zeroRestore = nil
    }

    private func restoreZeroSession(_ id: UUID) async {
        let attempt = generation
        do {
            let cookies = try await CommunityZeroSessionVault.cookies(for: id)
            guard mayRestoreZero(id, generation: attempt) else { return }
            if cookies.isEmpty {
                forgetZeroSession(id)
                zeroSessionNotice = "没有可恢复的 Zero 登录，请重新登录。"
                return
            }
            let candidate = Self.makeZeroSession(cookies)
            var adopted = false
            defer { if !adopted { candidate.invalidateAndCancel() } }
            var request = URLRequest(url: CommunityZeroLogin.home, cachePolicy: .reloadIgnoringLocalCacheData, timeoutInterval: 10)
            request.setValue(CommunityWorkRecovery.zeroUserAgent, forHTTPHeaderField: "User-Agent")
            let (bytes, response) = try await candidate.bytes(for: request)
            defer { bytes.task.cancel() }
            let limit = 4 * 1024 * 1024
            guard response.expectedContentLength <= Int64(limit) else { return }
            var data = Data()
            for try await byte in bytes {
                guard data.count < limit else { return }
                data.append(byte)
            }
            guard mayRestoreZero(id, generation: attempt) else { return }
            switch CommunityZeroLogin.verify(data, response: response) {
            case .signedIn:
                zeroSession = candidate
                adopted = true
                signedInSettingKey = CommunityZeroLogin.settingKey
                remembersZeroSession = true
                zeroSessionNotice = nil
            case .guest:
                forgetZeroSession(id)
                zeroSessionNotice = "Zero 登录已失效，请重新登录。"
            case .inconclusive:
                zeroSessionNotice = "暂时无法确认 Zero 登录，已保留记住的会话。"
            }
        } catch {
            if mayRestoreZero(id, generation: attempt) {
                zeroSessionNotice = "暂时无法恢复 Zero 登录，已保留记住的会话。"
            }
        }
    }

    private func mayRestoreZero(_ id: UUID, generation attempt: Int) -> Bool {
        !Task.isCancelled && generation == attempt && !isSigningIn && !isSignedIn && CommunityZeroSessionVault.rememberedID == id
    }

    private func saveZeroSession(_ cookies: [HTTPCookie]) async {
        let snapshot = CommunityZeroLogin.snapshot(from: cookies)
        guard !snapshot.isEmpty else {
            zeroSessionNotice = "登录成功，但网站未提供可保存的会话。"
            return
        }
        let attempt = generation
        do {
            let id = try await CommunityZeroSessionVault.stage(snapshot)
            guard generation == attempt, !Task.isCancelled, isSignedIn else {
                CommunityZeroSessionVault.delete(id)
                return
            }
            CommunityZeroSessionVault.use(id)
            remembersZeroSession = true
        } catch {
            if generation == attempt { zeroSessionNotice = "登录成功，但无法将会话存入钥匙串。" }
        }
    }

    func forgetZeroSession(_ id: UUID? = nil) {
        guard usesZeroSession else { return }
        CommunityZeroSessionVault.forget(ifMatching: id)
        remembersZeroSession = CommunityZeroSessionVault.rememberedID != nil
    }

    private static func makeZeroSession(_ cookies: [HTTPCookie]) -> URLSession {
        let config = URLSessionConfiguration.ephemeral
        config.urlCredentialStorage = nil
        config.urlCache = nil
        config.waitsForConnectivity = false
        for cookie in cookies { config.httpCookieStorage?.setCookie(cookie) }
        return URLSession(configuration: config, delegate: HTTPSLoginPolicy(urls: [CommunityZeroLogin.home], zeroOnly: true), delegateQueue: nil)
    }

    // MARK: - NoyAcg Session Restoration & Vault

    func noyServerDidChange() {
        guard usesNoySession else { return }
        let hadSession = isSignedIn || remembersNoySession
        signOut()
        if hadSession { noySessionNotice = "NoyAcg 分流已切换，请在当前分流重新登录。" }
    }

    func restoreNoyIfNeeded() async {
        guard usesNoySession, !isSignedIn, !isSigningIn else { return }
        if let noyRestore { await noyRestore.value; return }
        guard Date.now >= noyRetryAfter, let id = CommunityNoyAcgSessionVault.rememberedID else { return }
        noyRetryAfter = Date.now.addingTimeInterval(45)
        let task = Task { [weak self] in await self?.restoreNoySession(id) ?? () }
        noyRestore = task
        await task.value
        noyRestore = nil
    }

    private func restoreNoySession(_ id: UUID) async {
        let attempt = generation
        do {
            guard let saved = try await CommunityNoyAcgSessionVault.load(for: id),
                  !Task.isCancelled, generation == attempt, !isSigningIn, !isSignedIn else {
                return
            }
            let currentDomain = CommunityNoyAcgLogin.activeDomain()
            guard saved.serverDomain == currentDomain else {
                noyServerDidChange()
                return
            }
            let cookies = CommunityNoyAcgLogin.restore(saved.cookies, domain: currentDomain)
            guard !cookies.isEmpty, let probe = CommunityNoyAcgLogin.probeRequest(domain: currentDomain) else {
                forgetNoySession(id)
                noySessionNotice = "没有可恢复的 NoyAcg 会话，请重新登录。"
                return
            }
            let candidate = Self.makeNoySession(cookies)
            var adopted = false
            defer { if !adopted { candidate.invalidateAndCancel() } }
            let (data, response) = try await candidate.data(for: probe, delegate: NoLoginRedirects.shared)
            guard !Task.isCancelled, generation == attempt, !isSigningIn, !isSignedIn,
                  CommunityNoyAcgSessionVault.rememberedID == id else {
                return
            }
            switch CommunityNoyAcgLogin.verifyProbe(data, response: response, domain: currentDomain) {
            case .signedIn:
                noySession = candidate
                adopted = true
                noyDefaults?.adopt(username: saved.username)
                activeNoyDomain = currentDomain
                signedInSettingKey = CommunityNoyAcgLogin.settingKey
                remembersNoySession = true
                noySessionNotice = nil
            case .guest:
                forgetNoySession(id)
                noySessionNotice = "NoyAcg 登录已失效，请重新登录。"
            case .inconclusive:
                noySessionNotice = "暂时无法验证 NoyAcg 登录，已保留保存的会话。"
            }
        } catch {
            if !Task.isCancelled && generation == attempt && !isSigningIn && !isSignedIn {
                noySessionNotice = "暂时无法恢复 NoyAcg 登录，已保留保存的会话。"
            }
        }
    }

    private func saveNoySession(_ cookies: [HTTPCookie], username: String, domain: String) async {
        let snapshot = CommunityNoyAcgLogin.snapshot(from: cookies, domain: domain)
        guard !snapshot.isEmpty else {
            noySessionNotice = "登录成功，但未获取到可保存的会话。"
            return
        }
        let attempt = generation
        do {
            let payload = CommunityNoyAcgLogin.SavedSession(username: username, serverDomain: domain, cookies: snapshot)
            let id = try await CommunityNoyAcgSessionVault.stage(payload)
            guard generation == attempt, !Task.isCancelled, isSignedIn else {
                CommunityNoyAcgSessionVault.delete(id)
                return
            }
            CommunityNoyAcgSessionVault.use(id)
            remembersNoySession = true
        } catch {
            if generation == attempt { noySessionNotice = "登录成功，但未能将会话存入钥匙串。" }
        }
    }

    func forgetNoySession(_ id: UUID? = nil) {
        guard usesNoySession else { return }
        CommunityNoyAcgSessionVault.forget(ifMatching: id)
        remembersNoySession = CommunityNoyAcgSessionVault.rememberedID != nil
    }

    private static func makeNoySession(_ cookies: [HTTPCookie]) -> URLSession {
        let config = URLSessionConfiguration.ephemeral
        config.urlCredentialStorage = nil
        config.urlCache = nil
        config.waitsForConnectivity = false
        for cookie in cookies { config.httpCookieStorage?.setCookie(cookie) }
        return URLSession(configuration: config, delegate: NoLoginRedirects.shared, delegateQueue: nil)
    }

    func signOut() {
        generation &+= 1
        pendingSignIn?.invalidateAndCancel()
        pendingWenkuVerification?.cancel()
        activeWenkuTransport?.cancel()
        activeWenkuTransport = nil
        wenkuUserAgent = nil
        baoziCovers.removeAll()
        baoziCoverOrder.removeAll()
        zeroRestore?.cancel()
        zeroSession?.invalidateAndCancel()
        zeroSession = nil
        zeroSessionNotice = nil
        forgetZeroSession()
        noyRestore?.cancel()
        noySession?.invalidateAndCancel()
        noySession = nil
        noySessionNotice = nil
        noyDefaults?.clear()
        activeNoyDomain = nil
        forgetNoySession()
        zaimanhuaDefaults?.clear()
        copyDefaults?.clear()
        picacomicDefaults?.clear()
        activeCopyMirror = nil
        tokenRestore?.cancel()
        forgetTokenSession()
        replaceSession(with: [])
        signedInSettingKey = nil
        if copyDefaults != nil { copySessionVersion &+= 1 }
    }

    private func replaceSession(with cookies: [HTTPCookie]) {
        if let copyAuthSession {
            // Keep guest browsing isolated from authenticated Copy calls without changing its ordinary cookie behavior.
            self.copyAuthSession = URLSession(configuration: Self.makeConfiguration(usesToken: true))
            copyAuthSession.invalidateAndCancel()
            return
        }
        let config = Self.makeConfiguration(usesToken: usesToken)
        for cookie in cookies { config.httpCookieStorage?.setCookie(cookie) }
        let old = session
        session = URLSession(configuration: config)
        old.invalidateAndCancel()
    }

    private static func makeConfiguration(usesToken: Bool) -> URLSessionConfiguration {
        let config = URLSessionConfiguration.ephemeral
        config.urlCredentialStorage = nil
        if usesToken {
            config.urlCache = nil
            config.httpShouldSetCookies = false
            config.httpCookieStorage = nil
        }
        return config
    }

    private func recordBaoziCover(_ observation: CommunityWorkRecovery.BaoziCoverObservation) {
        if baoziCovers[observation.mangaKey] == nil {
            if baoziCoverOrder.count >= 128 {
                let evicted = baoziCoverOrder.removeFirst()
                baoziCovers.removeValue(forKey: evicted)
            }
            baoziCoverOrder.append(observation.mangaKey)
        }
        baoziCovers[observation.mangaKey] = observation
    }

    func recoveredBaoziCover(
        for id: CommunityWorkRecovery.ID,
        returnedURL: URL?,
        allowedHosts: Set<String>
    ) -> String? {
        CommunityWorkRecovery.baoziRecoveredCover(
            for: id,
            returnedURL: returnedURL,
            observation: baoziCovers[id.mangaKey],
            allowedHosts: allowedHosts
        )
    }

    enum SignInError: LocalizedError {
        case unavailable, noSecureHost, rejected, noSession

        var errorDescription: String? {
            switch self {
            case .unavailable: "此扩展暂时无法使用账号密码登录。"
            case .noSecureHost: "扩展没有声明可安全登录的 HTTPS 网站。"
            case .rejected: "网站未确认登录成功，请检查账号密码，或稍后重试。"
            case .noSession: "网站没有返回可供 App 使用的登录会话。"
            }
        }
    }
}

extension CommunityZaimanhuaDefaults: SourceDefaultsStore {}

private final class NoLoginRedirects: NSObject, URLSessionTaskDelegate, Sendable {
    static let shared = NoLoginRedirects()

    nonisolated func urlSession(
        _ session: URLSession,
        task: URLSessionTask,
        willPerformHTTPRedirection response: HTTPURLResponse,
        newRequest request: URLRequest,
        completionHandler: @escaping @Sendable (URLRequest?) -> Void
    ) {
        completionHandler(nil)
    }
}

private final class HTTPSLoginPolicy: NSObject, URLSessionTaskDelegate, Sendable {
    nonisolated let hosts: Set<String>
    nonisolated let zeroOnly: Bool

    init(urls: [URL], zeroOnly: Bool = false) {
        self.zeroOnly = zeroOnly
        hosts = Set(urls.compactMap { url in
            url.scheme?.lowercased() == "https" ? url.host?.lowercased() : nil
        })
    }

    nonisolated func permits(_ url: URL?) -> Bool {
        guard let url, url.scheme?.lowercased() == "https", let host = url.host?.lowercased(),
              url.user == nil, url.password == nil else { return false }
        return zeroOnly ? CommunityZeroLogin.permits(url) : hosts.contains(host)
    }

    nonisolated func urlSession(
        _ session: URLSession,
        task: URLSessionTask,
        willPerformHTTPRedirection response: HTTPURLResponse,
        newRequest request: URLRequest,
        completionHandler: @escaping @Sendable (URLRequest?) -> Void
    ) {
        completionHandler(permits(request.url) ? request : nil)
    }
}

extension LoadedCommunitySource {
    @MainActor
    func recoveredCover(for details: AidokuMacRunner.Manga) -> String? {
        if let cover = details.cover, CommunityImageURL.coverAddress(cover) != nil {
            return cover
        }
        guard details.sourceKey == source.key, !details.key.isEmpty else { return nil }
        let allowedHosts = Set(source.urls.compactMap { url in
            url.scheme?.lowercased() == "https" ? url.host?.lowercased() : nil
        })
        return session.recoveredBaoziCover(
            for: .init(sourceID: details.sourceKey, mangaKey: details.key),
            returnedURL: details.url,
            allowedHosts: allowedHosts
        )
    }
}
