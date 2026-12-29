#if os(macOS)
import AppKit
#elseif os(iOS)
import UIKit
#endif
import Combine
import SwiftUI
import WebKit

/// One user-initiated login attempt, one nonpersistent browser, at most one challenge/retry.
/// When Cloudflare gates `www.wenku8.net`, the user completes verification manually in the visible
/// `WKWebView`, and subsequent same-origin `https://www.wenku8.net` requests run through that same
/// WebKit network context so `cf_clearance` matches WebKit's TLS fingerprint and Client Hints.
@MainActor
final class CommunityWenkuVerification: NSObject, ObservableObject, WKNavigationDelegate, WKHTTPCookieStoreObserver {
    enum Failure: LocalizedError {
        case cancelled, timedOut, unavailable, notVerified

        var errorDescription: String? {
            switch self {
            case .cancelled: "已取消网站验证，没有继续登录。"
            case .timedOut: "网站验证等待超时，请重新登录后再试。"
            case .unavailable: "无法打开网站验证窗口，请稍后重试。"
            case .notVerified: "网站仍要求验证，本次未继续重试。请重新登录后再试。"
            }
        }
    }

    @Published private(set) var notice = "请在下方完成官网验证，无需在网页中重新输入账号密码。"
    private(set) var failure: Failure?
    private(set) var userAgent: String?
    private(set) var hasVerified = false
    private var isPromotedToSession = false
    let webView: WKWebView
#if os(macOS)
    private var window: NSWindow?
    private weak var sheetParentWindow: NSWindow?
#elseif os(iOS)
    private var presentedController: UIViewController?
#endif
    private var completion: CheckedContinuation<[HTTPCookie], Error>?
    private var timeout: Task<Void, Never>?
    private var inspectedCookies = false
    private var oldClearance: Set<String> = []

    override init() {
        let config = WKWebViewConfiguration()
        config.websiteDataStore = .nonPersistent()
        webView = WKWebView(frame: .init(x: 0, y: 0, width: 760, height: 540), configuration: config)
        super.init()
        webView.navigationDelegate = self
        config.websiteDataStore.httpCookieStore.add(self)
    }

    func promoteToActiveSession() {
        isPromotedToSession = true
        webView.configuration.websiteDataStore.httpCookieStore.remove(self)
    }

    func cancelIfUnpromoted() {
        guard !isPromotedToSession else { return }
        cancel()
    }

    func allWebsiteCookies() async -> [HTTPCookie] {
        let all = await webView.configuration.websiteDataStore.httpCookieStore.allCookies()
        return all.filter(CommunityWenkuLogin.isWebsiteCookie)
    }

    func data(for original: URLRequest, using transport: URLSession) async throws -> (Data, URLResponse) {
        if let failure { throw failure }
        try Task.checkCancellation()
        guard CommunityWenkuLogin.permitsLoginRequest(original) else { throw URLError(.unsupportedURL) }

        // Once verified in WebKit, stay on WebKit's TLS + cookie stack so cf_clearance remains valid.
        if hasVerified {
            let retried = try await performWebKitFetch(original)
            if CommunityWenkuLogin.requiresVerification(retried.0, response: retried.1) {
                failure = .notVerified
                throw Failure.notVerified
            }
            return retried
        }

        var request = original
        if let userAgent {
            request.setValue(userAgent, forHTTPHeaderField: "User-Agent")
        }
        let result = try await transport.data(for: request)
        guard CommunityWenkuLogin.requiresVerification(result.0, response: result.1) else { return result }
        do {
            let jar = transport.configuration.httpCookieStorage
            let seed = (jar?.cookies ?? []).filter(CommunityWenkuLogin.isWebsiteCookie)
            let existingWebCookies = await allWebsiteCookies()
            oldClearance = Set((seed + existingWebCookies).filter(CommunityWenkuLogin.isClearance).map(\.value))
            for cookie in seed {
                await webView.configuration.websiteDataStore.httpCookieStore.setCookie(cookie)
            }
            try Task.checkCancellation()
            // Never send a password body, arbitrary query or Authorization header into the WebView navigation.
            let path = original.url?.path == "/login.php" ? "login.php" : ""
            let url = path.isEmpty ? CommunityWenkuLogin.home : CommunityWenkuLogin.home.appendingPathComponent(path)
            let verified = try await verify(at: url)
            try Task.checkCancellation()
            if let failure { throw failure }
            hasVerified = true
            if let jar {
                for cookie in verified { jar.setCookie(cookie) }
            }
            let retried = try await performWebKitFetch(original)
            if CommunityWenkuLogin.requiresVerification(retried.0, response: retried.1) {
                throw Failure.notVerified
            }
            return retried
        } catch {
            if let error = error as? Failure { failure = error }
            throw error
        }
    }

    /// Executes an authenticated same-origin `https://www.wenku8.net` request inside the verified `WKWebView`
    /// during active browsing/reading so Cloudflare does not reject `URLSession`'s different TLS fingerprint.
    func performSessionRequest(_ request: URLRequest) async throws -> (Data, URLResponse) {
        try Task.checkCancellation()
        guard hasVerified, CommunityWenkuLogin.permits(request.url) else {
            throw URLError(.unsupportedURL)
        }
        return try await performWebKitFetch(request)
    }

    private func performWebKitFetch(_ request: URLRequest) async throws -> (Data, URLResponse) {
        guard let targetURL = request.url, CommunityWenkuLogin.permits(targetURL) else {
            throw URLError(.unsupportedURL)
        }
        if !CommunityWenkuLogin.permits(webView.url) {
            throw Failure.unavailable
        }

        let method = (request.httpMethod ?? "GET").uppercased()
        var safeHeaders: [String: String] = [:]
        var referrer = "https://www.wenku8.net/login.php"
        for (rawKey, value) in request.allHTTPHeaderFields ?? [:] {
            let lower = rawKey.lowercased()
            if lower == "referer" {
                if CommunityWenkuLogin.permits(URL(string: value)) {
                    referrer = value
                }
                continue
            }
            if ["content-type", "accept", "accept-language"].contains(lower) {
                safeHeaders[rawKey] = value
            }
        }
        let bodyBase64 = request.httpBody?.base64EncodedString() ?? ""

        let js = """
        const opts = {
          method: method,
          headers: headers,
          credentials: 'include',
          redirect: 'follow',
          referrer: referrer
        };
        if (bodyBase64 && bodyBase64.length > 0 && method !== 'GET' && method !== 'HEAD') {
          const bin = atob(bodyBase64);
          const bytes = new Uint8Array(bin.length);
          for (let i = 0; i < bin.length; i++) {
            bytes[i] = bin.charCodeAt(i);
          }
          opts.body = bytes;
        }
        const resp = await fetch(targetURL, opts);
        const buf = await resp.arrayBuffer();
        if (buf.byteLength > 8388608) {
          throw new Error('Response exceeds 8 MiB limit');
        }
        const arr = new Uint8Array(buf);
        const chunks = [];
        const step = 0x8000;
        for (let i = 0; i < arr.length; i += step) {
          chunks.push(String.fromCharCode.apply(null, arr.subarray(i, i + step)));
        }
        const outHeaders = {};
        resp.headers.forEach((v, k) => { outHeaders[k] = v; });
        return {
          status: resp.status,
          finalURL: resp.url || targetURL,
          headers: outHeaders,
          bodyBase64: btoa(chunks.join(''))
        };
        """

        let rawResult = try await webView.callAsyncJavaScript(
            js,
            arguments: [
                "targetURL": targetURL.absoluteString,
                "method": method,
                "headers": safeHeaders,
                "referrer": referrer,
                "bodyBase64": bodyBase64
            ],
            in: nil,
            contentWorld: .defaultClient
        )
        guard let dict = rawResult as? [String: Any],
              let status = dict["status"] as? Int,
              let finalURLString = dict["finalURL"] as? String,
              let finalURL = URL(string: finalURLString),
              CommunityWenkuLogin.permits(finalURL),
              let b64 = dict["bodyBase64"] as? String,
              let data = Data(base64Encoded: b64) else {
            throw URLError(.badServerResponse)
        }
        let headerFields = dict["headers"] as? [String: String]
        guard let http = HTTPURLResponse(
            url: finalURL,
            statusCode: status,
            httpVersion: "HTTP/2",
            headerFields: headerFields
        ) else {
            throw URLError(.badServerResponse)
        }
        return (data, http)
    }

    private func verify(at url: URL) async throws -> [HTTPCookie] {
#if os(macOS) && DEBUG
        if CommunityShelfFixture.isActive { throw Failure.unavailable }
#endif
        guard CommunityWenkuLogin.permits(url), !Task.isCancelled, failure == nil else {
            throw Failure.unavailable
        }
#if os(macOS)
        let hostWindow = NSApp.keyWindow ?? NSApp.mainWindow ?? NSApp.windows.first(where: \.isVisible)
        guard hostWindow != nil else { throw Failure.unavailable }
#elseif os(iOS)
        guard let presenter = Self.topViewController() else { throw Failure.unavailable }
#endif
        return try await withTaskCancellationHandler {
            try await withCheckedThrowingContinuation { continuation in
                completion = continuation
#if os(macOS)
                let panel = NSWindow(
                    contentRect: .init(x: 0, y: 0, width: 760, height: 600),
                    styleMask: [.titled, .closable, .resizable],
                    backing: .buffered,
                    defer: false
                )
                panel.title = "轻小说文库 · 网站验证"
                panel.minSize = .init(width: 520, height: 440)
                panel.isReleasedWhenClosed = false
                panel.delegate = self
                panel.contentView = NSHostingView(rootView: VerificationScreen(verification: self))
                self.window = panel
                if let parent = hostWindow?.sheetParent ?? hostWindow {
                    self.sheetParentWindow = parent
                    parent.beginSheet(panel)
                } else {
                    panel.center()
                    panel.makeKeyAndOrderFront(nil)
                }
#elseif os(iOS)
                let controller = UIHostingController(rootView: VerificationScreen(verification: self))
                controller.modalPresentationStyle = .pageSheet
                controller.isModalInPresentation = true
                self.presentedController = controller
                presenter.present(controller, animated: true)
#endif
                webView.load(URLRequest(url: url))
                timeout = Task { [weak self] in
                    do { try await Task.sleep(for: .seconds(240)) } catch { return }
                    self?.finish(.failure(Failure.timedOut))
                }
            }
        } onCancel: {
            Task { @MainActor [weak self] in self?.cancel() }
        }
    }

#if os(iOS)
    private static func topViewController() -> UIViewController? {
        let scenes = UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }
        let activeScene = scenes.first { $0.activationState == .foregroundActive } ?? scenes.first
        guard let root = activeScene?.windows.first(where: \.isKeyWindow)?.rootViewController
                ?? activeScene?.windows.first?.rootViewController else {
            return nil
        }
        var current = root
        while let presented = current.presentedViewController {
            current = presented
        }
        return current
    }
#endif

    func cancel() {
        isPromotedToSession = false
        failure = failure ?? .cancelled
        finish(.failure(failure ?? .cancelled))
        webView.stopLoading()
        webView.navigationDelegate = nil
        webView.configuration.websiteDataStore.httpCookieStore.remove(self)
    }

    private func finish(_ result: Result<[HTTPCookie], Error>) {
        if case .failure(let error) = result, let error = error as? Failure { failure = error }
        let waiting = completion
        completion = nil
        timeout?.cancel()
        timeout = nil
#if os(macOS)
        if let window {
            self.window = nil
            window.delegate = nil
            webView.removeFromSuperview()
            window.contentView = nil
            if let parent = sheetParentWindow {
                sheetParentWindow = nil
                parent.endSheet(window)
            }
            window.orderOut(nil)
            window.close()
        }
#elseif os(iOS)
        if let controller = presentedController {
            presentedController = nil
            webView.removeFromSuperview()
            controller.dismiss(animated: true)
        }
#endif
        waiting?.resume(with: result)
    }

    func checkManually() { Task { await checkCompletion(manual: true) } }

    func cookiesDidChange(in cookieStore: WKHTTPCookieStore) {
        Task { await checkCompletion(manual: false) }
    }

    func webView(_ webView: WKWebView, didFinish navigation: WKNavigation!) {
        Task { await checkCompletion(manual: false) }
    }

    private func checkCompletion(manual: Bool) async {
        guard completion != nil, !inspectedCookies, !webView.isLoading, CommunityWenkuLogin.permits(webView.url) else { return }
        inspectedCookies = true
        defer { inspectedCookies = false }
        let cookies = await webView.configuration.websiteDataStore.httpCookieStore.allCookies()
        guard completion != nil, failure == nil else { return }
        let hasNewClearance = cookies.contains { CommunityWenkuLogin.isClearance($0) && !oldClearance.contains($0.value) }
        // Read-only inspection: detect only Cloudflare's interstitial challenge page, never click or solve widgets.
        let script = """
        (() => {
          const title = (document.title || '').toLowerCase();
          return title.includes('just a moment')
            || title.includes('attention required')
            || document.getElementById('challenge-error-title') !== null
            || document.getElementById('challenge-error-text') !== null
            || document.getElementById('challenge-running') !== null
            || document.getElementById('challenge-stage') !== null;
        })()
        """
        let isStillChallengePage = (try? await webView.evaluateJavaScript(script) as? Bool) ?? true
        guard completion != nil, failure == nil, !webView.isLoading,
              CommunityWenkuLogin.permits(webView.url) else {
            return
        }
        guard !isStillChallengePage && (hasNewClearance || manual) else {
            if manual {
                notice = isStillChallengePage
                    ? "验证页面还未结束，请先在上方完成官网显示的验证。"
                    : "还未收到新的验证凭据。请完成验证或点击重新载入后再试。"
            }
            return
        }
        if userAgent == nil,
           let agent = try? await webView.evaluateJavaScript("navigator.userAgent") as? String,
           !agent.isEmpty {
            userAgent = agent
        }
        finish(.success(cookies.filter(CommunityWenkuLogin.isWebsiteCookie)))
    }

    func webView(_ webView: WKWebView, decidePolicyFor navigationAction: WKNavigationAction,
                 decisionHandler: @escaping (WKNavigationActionPolicy) -> Void) {
        guard let url = navigationAction.request.url else { decisionHandler(.cancel); return }
        if navigationAction.targetFrame?.isMainFrame != false {
            decisionHandler(CommunityWenkuLogin.permits(url) && navigationAction.targetFrame != nil ? .allow : .cancel)
        } else {
            let emptyFrame = ["about:blank", "about:srcdoc"].contains(url.absoluteString)
                && CommunityWenkuLogin.permits(webView.url)
            let allowed = emptyFrame || CommunityWenkuLogin.permits(url) || Self.isChallengeFrame(url)
            decisionHandler(allowed ? .allow : .cancel)
        }
    }

    private static func isChallengeFrame(_ url: URL) -> Bool {
        guard let parts = URLComponents(url: url, resolvingAgainstBaseURL: false) else { return false }
        return parts.scheme == "https" && parts.host == "challenges.cloudflare.com"
            && parts.user == nil && parts.password == nil && (parts.port == nil || parts.port == 443)
    }

    func webView(_ webView: WKWebView, didFail navigation: WKNavigation!, withError error: Error) {
        if completion != nil { notice = "验证页未能加载，可重新载入或取消后重试。" }
    }

    func webView(_ webView: WKWebView, didFailProvisionalNavigation navigation: WKNavigation!, withError error: Error) {
        if completion != nil { notice = "无法连接官网验证页，可重新载入或取消后重试。" }
    }
}

#if os(macOS)
extension CommunityWenkuVerification: NSWindowDelegate {
    func windowShouldClose(_ sender: NSWindow) -> Bool {
        cancel()
        return true
    }
}
#endif

private struct VerificationScreen: View {
    @ObservedObject var verification: CommunityWenkuVerification

    var body: some View {
#if os(macOS)
        VStack(alignment: .leading, spacing: 10) {
            Label("https://www.wenku8.net", systemImage: "lock.shield")
                .font(.headline)
            Text(verification.notice).font(.callout).foregroundStyle(.secondary)
            VerificationWebView(webView: verification.webView)
                .frame(maxWidth: .infinity, maxHeight: .infinity)
            GlassEffectContainer(spacing: 10) {
                HStack(spacing: 10) {
                    Button("取消登录") { verification.cancel() }
                        .buttonStyle(.glass)
                        .keyboardShortcut(.cancelAction)
                    Button("重新载入验证页") { verification.webView.reload() }
                        .buttonStyle(.glass)
                    Spacer()
                    Button("已完成验证，继续登录") { verification.checkManually() }
                        .buttonStyle(.glassProminent)
                        .keyboardShortcut(.defaultAction)
                }
            }
        }
        .padding(14)
#else
        NavigationStack {
            VStack(alignment: .leading, spacing: 10) {
                Label("https://www.wenku8.net", systemImage: "lock.shield")
                    .font(.subheadline.weight(.semibold))
                    .padding(.horizontal)
                    .padding(.top, 8)
                Text(verification.notice)
                    .font(.footnote)
                    .foregroundStyle(.secondary)
                    .padding(.horizontal)
                VerificationWebView(webView: verification.webView)
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
                HStack(spacing: 12) {
                    Button("重新载入") { verification.webView.reload() }
                        .buttonStyle(.glass)
                    Spacer()
                    Button("已完成验证，继续登录") { verification.checkManually() }
                        .buttonStyle(.glassProminent)
                }
                .padding()
            }
            .navigationTitle("轻小说文库 · 网站验证")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("取消") { verification.cancel() }
                }
            }
        }
#endif
    }
}

#if os(macOS)
private struct VerificationWebView: NSViewRepresentable {
    let webView: WKWebView
    func makeNSView(context: Context) -> WKWebView { webView }
    func updateNSView(_ nsView: WKWebView, context: Context) { }
}
#elseif os(iOS)
private struct VerificationWebView: UIViewRepresentable {
    let webView: WKWebView
    func makeUIView(context: Context) -> WKWebView { webView }
    func updateUIView(_ uiView: WKWebView, context: Context) { }
}
#endif

/// URLSession must not forward the password POST or login cookies to a redirect on another site.
nonisolated final class CommunityWenkuNetworkPolicy: NSObject, URLSessionTaskDelegate, Sendable {
    func urlSession(_ session: URLSession, task: URLSessionTask, willPerformHTTPRedirection response: HTTPURLResponse,
                    newRequest request: URLRequest, completionHandler: @escaping @Sendable (URLRequest?) -> Void) {
        completionHandler(CommunityWenkuLogin.permits(request.url) ? request : nil)
    }
}
