import AppKit
import WebKit

/// Shows a provider's own login page in a web view. Sign-in is complete when
/// the provider's session appears: a cookie for Claude/ChatGPT, or the
/// `userToken` in web storage for DeepSeek.
@MainActor
final class LoginWindowController: NSWindowController, NSWindowDelegate, WKNavigationDelegate, WKUIDelegate, WKHTTPCookieStoreObserver {
    private let provider: Provider
    private let webView: WKWebView
    private let dataStore: WKWebsiteDataStore
    private var finished = false
    private var tokenTimer: Timer?
    private var loadedPlatformPage = false
    private var baselineCaptured = false
    private var baselineToken: String?
    var onSuccess: (() -> Void)?
    /// DeepSeek only: hands the Platform session token to the usage service.
    var onToken: ((String) -> Void)?
    var onClose: (() -> Void)?

    init(provider: Provider, dataStore: WKWebsiteDataStore) {
        self.provider = provider
        self.dataStore = dataStore
        let config = WKWebViewConfiguration()
        config.websiteDataStore = dataStore
        webView = WKWebView(frame: NSRect(x: 0, y: 0, width: 480, height: 720), configuration: config)
        webView.customUserAgent = Browser.userAgent

        let window = NSWindow(
            contentRect: NSRect(x: 0, y: 0, width: 480, height: 720),
            styleMask: [.titled, .closable, .resizable, .miniaturizable],
            backing: .buffered,
            defer: false
        )
        window.title = "Sign in to \(provider.displayName)"
        window.contentView = webView
        window.center()
        window.isReleasedWhenClosed = false
        super.init(window: window)

        window.delegate = self
        webView.navigationDelegate = self
        webView.uiDelegate = self
        dataStore.httpCookieStore.add(self)
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }

    func start() {
        webView.load(URLRequest(url: provider.loginURL))
        if provider.usesWebStorageToken { startTokenPolling() }
        showWindow(nil)
        NSApp.activate(ignoringOtherApps: true)
        window?.makeKeyAndOrderFront(nil)
    }

    private func checkForSession() {
        guard !finished, !provider.usesWebStorageToken else { return }
        Task { @MainActor in
            let cookies = await dataStore.httpCookieStore.allCookies()
            guard provider.hasSessionCookie(cookies), !finished else { return }
            finished = true
            dataStore.httpCookieStore.remove(self)
            window?.close()
            onSuccess?()
        }
    }

    /// DeepSeek's Platform writes `localStorage.userToken` once the login (or
    /// the emailed code) succeeds, so poll for it while the window is open.
    private func startTokenPolling() {
        let timer = Timer.scheduledTimer(withTimeInterval: 1.5, repeats: true) { [weak self] _ in
            Task { @MainActor in self?.checkWebStorageToken() }
        }
        tokenTimer = timer
    }

    private func checkWebStorageToken() {
        guard !finished, loadedPlatformPage else { return }
        webView.evaluateJavaScript("localStorage.getItem('userToken')") { [weak self] value, _ in
            Task { @MainActor in
                guard let self, !self.finished else { return }
                let current = WebStorageToken.parse(value as? String ?? "")

                // A stale token from an earlier session is usually still in
                // localStorage. Ignore whatever is there when the window opens
                // and only complete once the value actually changes.
                guard self.baselineCaptured else {
                    self.baselineCaptured = true
                    self.baselineToken = current
                    return
                }
                guard let current, current != self.baselineToken else { return }
                self.complete(with: current)
            }
        }
    }

    private func complete(with token: String) {
        guard !finished else { return }
        finished = true
        tokenTimer?.invalidate()
        tokenTimer = nil
        dataStore.httpCookieStore.remove(self)
        onToken?(token)
        window?.close()
        onSuccess?()
    }

    // MARK: WKHTTPCookieStoreObserver
    nonisolated func cookiesDidChange(in cookieStore: WKHTTPCookieStore) {
        Task { @MainActor in self.checkForSession() }
    }

    // MARK: WKNavigationDelegate
    func webView(_ webView: WKWebView, didFinish navigation: WKNavigation!) {
        if let host = webView.url?.host, host.hasSuffix("deepseek.com") {
            loadedPlatformPage = true
        }
        checkForSession()
    }

    // Google / SSO popups: load them in the same view instead of dropping them.
    func webView(_ webView: WKWebView, createWebViewWith configuration: WKWebViewConfiguration,
                 for navigationAction: WKNavigationAction, windowFeatures: WKWindowFeatures) -> WKWebView? {
        if navigationAction.targetFrame == nil { webView.load(navigationAction.request) }
        return nil
    }

    // MARK: NSWindowDelegate
    func windowWillClose(_ notification: Notification) {
        tokenTimer?.invalidate()
        tokenTimer = nil
        dataStore.httpCookieStore.remove(self)
        onClose?()
    }
}
