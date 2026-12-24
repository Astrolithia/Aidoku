#if os(macOS)
import AppKit
#elseif os(iOS)
import UIKit
#endif
import Combine
import SwiftUI
import WebKit

/// One user-initiated login attempt, one nonpersistent browser, at most one challenge/retry.
/// The password POST stays in URLSession; the browser loads a clean GET for manual verification.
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
    let webView: WKWebView
#if os(macOS)
    private var window: NSWindow?
#elseif os(iOS)
    private var presentedController: UIViewController?
#endif
    private var completion: CheckedContinuation<[HTTPCookie], Error>?
    private var timeout: Task<Void, Never>?
    private var hasVerified = false
    private var inspectedCookies = false
    private var oldClearance: Set<String> = []

    override init() {
        let config = WKWebViewConfiguration()
        config.websiteDataStore = .nonPersistent()
        webView = WKWebView(frame: .zero, configuration: config)
        super.init()
        webView.navigationDelegate = self
        config.websiteDataStore.httpCookieStore.add(self)
    }

    func data(for original: URLRequest, using transport: URLSession) async throws -> (Data, URLResponse) {
        if let failure { throw failure }
        try Task.checkCancellation()
        guard CommunityWenkuLogin.permitsLoginRequest(original) else { throw URLError(.unsupportedURL) }
        if userAgent == nil {
            guard let agent = try? await webView.evaluateJavaScript("navigator.userAgent") as? String, !agent.isEmpty else {
                failure = .unavailable
                throw Failure.unavailable
            }
            userAgent = agent
            webView.customUserAgent = agent
        }
        try Task.checkCancellation()
        if let failure { throw failure }
        var request = original
        request.setValue(userAgent, forHTTPHeaderField: "User-Agent")
        let result = try await transport.data(for: request)
        guard CommunityWenkuLogin.requiresVerification(result.0, response: result.1) else { return result }
        guard !hasVerified else { failure = .notVerified; throw Failure.notVerified }
        do {
            guard let jar = transport.configuration.httpCookieStorage else { throw Failure.unavailable }
            let seed = (jar.cookies ?? []).filter(CommunityWenkuLogin.isWebsiteCookie)
            oldClearance = Set(seed.filter(CommunityWenkuLogin.isClearance).map(\.value))
            for cookie in seed { await webView.configuration.websiteDataStore.httpCookieStore.setCookie(cookie) }
            try Task.checkCancellation()
            // Never send a password body, arbitrary query or Authorization header into the WebView.
            let path = original.url?.path == "/login.php" ? "login.php" : ""
            let url = path.isEmpty ? CommunityWenkuLogin.home : CommunityWenkuLogin.home.appendingPathComponent(path)
            let verified = try await verify(at: url)
            try Task.checkCancellation()
            if let failure { throw failure }
            hasVerified = true
            for cookie in verified { jar.setCookie(cookie) }
            let retried = try await transport.data(for: request)
            if CommunityWenkuLogin.requiresVerification(retried.0, response: retried.1) {
                throw Failure.notVerified
            }
            return retried
        } catch {
            if let error = error as? Failure { failure = error }
            throw error
        }
    }

    private func verify(at url: URL) async throws -> [HTTPCookie] {
#if os(macOS) && DEBUG
        if CommunityShelfFixture.isActive { throw Failure.unavailable }
#endif
        guard CommunityWenkuLogin.permits(url), !Task.isCancelled, failure == nil else {
            throw Failure.unavailable
        }
#if os(macOS)
        guard NSApp.keyWindow != nil else { throw Failure.unavailable }
#elseif os(iOS)
        guard let presenter = Self.topViewController() else { throw Failure.unavailable }
#endif
        return try await withTaskCancellationHandler {
            try await withCheckedThrowingContinuation { continuation in
                completion = continuation
#if os(macOS)
                let window = NSWindow(contentRect: .init(x: 0, y: 0, width: 760, height: 600),
                                      styleMask: [.titled, .closable, .resizable], backing: .buffered, defer: false)
                window.title = "轻小说文库 · 网站验证"
                window.minSize = .init(width: 520, height: 440)
                window.isReleasedWhenClosed = false
                window.delegate = self
                window.contentView = NSHostingView(rootView: VerificationScreen(verification: self))
                self.window = window
                window.center()
                window.makeKeyAndOrderFront(nil)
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
            window.close()
        }
#elseif os(iOS)
        if let controller = presentedController {
            presentedController = nil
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
        guard cookies.contains(where: { CommunityWenkuLogin.isClearance($0) && !oldClearance.contains($0.value) }) else {
            if manual { notice = "还未收到新的验证凭据。请先完成官网显示的验证，再点继续。" }
            return
        }
        // Read-only inspection: never click, solve a widget or synthesize verification tokens.
        let script = """
        (() => document.title.toLowerCase().includes('just a moment')
          || document.getElementById('challenge-error-title') !== null
          || document.getElementById('challenge-error-text') !== null
          || document.querySelector('input[name="cf-turnstile-response"]') !== null)()
        """
        let challenge = try? await webView.evaluateJavaScript(script) as? Bool
        guard completion != nil, failure == nil, !webView.isLoading,
              CommunityWenkuLogin.permits(webView.url), challenge == false else {
            if manual { notice = "验证页面还未结束，请等待网站跳转后再继续。" }
            return
        }
        finish(.success(cookies.filter(CommunityWenkuLogin.isWebsiteCookie)))
    }

    func webView(_ webView: WKWebView, decidePolicyFor navigationAction: WKNavigationAction,
                 decisionHandler: @escaping (WKNavigationActionPolicy) -> Void) {
        guard let url = navigationAction.request.url else { decisionHandler(.cancel); return }
        if navigationAction.targetFrame?.isMainFrame != false {
            // No new windows, external login redirects, HTTP downgrade, custom schemes or credential URLs.
            decisionHandler(CommunityWenkuLogin.permits(url) && navigationAction.targetFrame != nil ? .allow : .cancel)
        } else {
            // The official challenge widget may render in a Cloudflare-owned HTTPS frame.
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
            HStack {
                Button("取消登录") { verification.cancel() }.keyboardShortcut(.cancelAction)
                Button("重新载入验证页") { verification.webView.reload() }
                Spacer()
                Button("已完成验证，继续登录") { verification.checkManually() }
                    .keyboardShortcut(.defaultAction)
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
                        .buttonStyle(.bordered)
                    Spacer()
                    Button("已完成验证，继续登录") { verification.checkManually() }
                        .buttonStyle(.borderedProminent)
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
