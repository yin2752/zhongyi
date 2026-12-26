#if os(macOS)
import AppKit
import CodexBarCore
import Foundation
import WebKit

/// Persistent built-in WebKit session for Gemini App Chat (`gemini.google.com/usage`).
/// Independent of Google Chrome (immune to Chrome DBSC rotation, requires zero Full Disk Access and zero Keychain prompts).
@MainActor
final class GeminiWebSession: NSObject {
    static let shared = GeminiWebSession()

    private static let safariAppNameForUA = "Version/18.3 Safari/605.1.15"
    private static let usageURL = URL(string: "https://gemini.google.com/usage")!

    private var loginWindow: NSWindow?
    private var loginWebView: WKWebView?
    private var loginDelegate: LoginNavDelegate?
    private var loginOnSuccess: (() -> Void)?
    private var loginCheckWorkItem: DispatchWorkItem?

    private override init() {
        super.init()
    }

    // MARK: - Interactive Login Window (One-Time Sign-In)

    func presentLoginWindow(onSignedIn: @escaping @MainActor () -> Void) {
        self.loginOnSuccess = onSignedIn

        if let existing = self.loginWindow, existing.isVisible {
            NSApp.activate(ignoringOtherApps: true)
            existing.makeKeyAndOrderFront(nil)
            return
        }

        let config = Self.makeWebViewConfiguration()
        let webView = WKWebView(frame: .zero, configuration: config)
        webView.allowsBackForwardNavigationGestures = true
        webView.uiDelegate = self

        let navDelegate = LoginNavDelegate(
            onGeminiPageFinished: { [weak self] wv in
                self?.scheduleLoginVerification(on: wv)
            })
        webView.navigationDelegate = navDelegate

        let window = NSWindow(
            contentRect: NSRect(x: 0, y: 0, width: 540, height: 700),
            styleMask: [.titled, .closable, .resizable, .miniaturizable],
            backing: .buffered,
            defer: false)
        window.title = "登录 Gemini（独立持久会话 · 仅需一次）"
        window.isReleasedWhenClosed = false
        window.delegate = self
        window.center()

        let root = NSView(frame: NSRect(x: 0, y: 0, width: 540, height: 700))
        root.autoresizingMask = [.width, .height]

        let barHeight: CGFloat = 44
        let bar = NSView(frame: NSRect(x: 0, y: 700 - barHeight, width: 540, height: barHeight))
        bar.autoresizingMask = [.width, .minYMargin]
        bar.wantsLayer = true
        bar.layer?.backgroundColor = NSColor.windowBackgroundColor.cgColor

        let hint = NSTextField(labelWithString: "请在此登录 Google 账号；显示出用量页面后会自动同步并关闭")
        hint.font = .systemFont(ofSize: 12)
        hint.textColor = .secondaryLabelColor
        hint.lineBreakMode = .byTruncatingTail
        hint.frame = NSRect(x: 14, y: 13, width: 390, height: 18)
        hint.autoresizingMask = [.width]
        bar.addSubview(hint)

        let doneBtn = NSButton(title: "已完成登录", target: self, action: #selector(self.loginDoneClicked))
        doneBtn.bezelStyle = .rounded
        doneBtn.controlSize = .regular
        doneBtn.frame = NSRect(x: 422, y: 8, width: 106, height: 28)
        doneBtn.autoresizingMask = [.minXMargin]
        bar.addSubview(doneBtn)

        let sep = NSBox(frame: NSRect(x: 0, y: 0, width: 540, height: 1))
        sep.boxType = .separator
        sep.autoresizingMask = [.width]
        bar.addSubview(sep)

        webView.frame = NSRect(x: 0, y: 0, width: 540, height: 700 - barHeight)
        webView.autoresizingMask = [.width, .height]

        root.addSubview(webView)
        root.addSubview(bar)
        window.contentView = root

        self.loginWindow = window
        self.loginWebView = webView
        self.loginDelegate = navDelegate

        NSApp.activate(ignoringOtherApps: true)
        window.makeKeyAndOrderFront(nil)
        webView.load(URLRequest(url: Self.usageURL))
    }

    @objc private func loginDoneClicked() {
        let cb = self.loginOnSuccess
        self.closeLoginWindow()
        cb?()
    }

    private func closeLoginWindow() {
        self.loginCheckWorkItem?.cancel()
        self.loginCheckWorkItem = nil
        self.loginWebView?.stopLoading()
        self.loginWebView?.navigationDelegate = nil
        self.loginWebView?.uiDelegate = nil
        self.loginWebView = nil
        self.loginDelegate = nil
        self.loginWindow?.delegate = nil
        self.loginWindow?.orderOut(nil)
        self.loginWindow = nil
        self.loginOnSuccess = nil
    }

    private func scheduleLoginVerification(on webView: WKWebView) {
        self.loginCheckWorkItem?.cancel()
        let item = DispatchWorkItem { [weak self, weak webView] in
            guard let self, let webView, self.loginWebView === webView else { return }
            Task { @MainActor [weak self, weak webView] in
                guard let self, let webView, self.loginWebView === webView else { return }
                if let _ = try? await Self.fetchUsageInsideWebView(webView) {
                    let cb = self.loginOnSuccess
                    self.closeLoginWindow()
                    cb?()
                }
            }
        }
        self.loginCheckWorkItem = item
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.9, execute: item)
    }

    // MARK: - Sign Out / Clear Session

    func clearSession() async {
        let store = WKWebsiteDataStore.default()
        let types = WKWebsiteDataStore.allWebsiteDataTypes()
        let records = await store.dataRecords(ofTypes: types)
        let googleRecords = records.filter { rec in
            let name = rec.displayName.lowercased()
            return name.contains("google") || name.contains("gemini")
        }
        if !googleRecords.isEmpty {
            await store.removeData(ofTypes: types, for: googleRecords)
        }
    }

    // MARK: - Fast + Self-Healing Fetch

    /// Fetches live Gemini App Chat quota using the app's persistent WebKit session.
    /// Fast path uses stored WebKit cookies directly (0 WebKit CPU); if short-lived tokens rotated/expired,
    /// spawns a brief hidden offscreen WebKit page to let Google refresh its own session cookies, then tears down.
    func fetchUsage() async throws -> OrbSample {
        // 1. Fast path: read cookies directly from WKWebsiteDataStore.default().
        let cookieHeader = await self.currentGeminiCookieHeader()
        if let cookieHeader {
            do {
                let outcome = try await OrbSource.fetchGeminiWithCookieForWebSession(cookieHeader)
                if !outcome.incomingCookies.isEmpty {
                    await self.storeIncomingCookies(outcome.incomingCookies)
                }
                return outcome.sample
            } catch let err as OrbFetchError {
                if err == .verificationRequired || err == .rateLimited || err == .networkError {
                    throw err
                }
                // On authExpired / parseError / noWindows, fall through to self-healing offscreen WebKit refresh.
            }
        }

        // 2. Self-healing WebKit path: load gemini.google.com/usage in a temporary offscreen WKWebView
        // so Google's web runtime refreshes __Secure-1PSIDTS automatically, then execute the GraphQL query inside WebKit.
        return try await self.fetchViaOffscreenWebView()
    }

    private func currentGeminiCookieHeader() async -> String? {
        let store = WKWebsiteDataStore.default().httpCookieStore
        let all = await store.allCookies()
        let now = Date()
        let matching = all.filter { cookie in
            if let exp = cookie.expiresDate, exp <= now { return false }
            let domain = cookie.domain.lowercased()
            let clean = domain.trimmingCharacters(in: CharacterSet(charactersIn: "."))
            guard clean == "gemini.google.com" || (clean == "google.com" && domain.hasPrefix(".")) else { return false }
            let path = cookie.path.isEmpty ? "/" : cookie.path
            return path == "/" || "/usage".hasPrefix(path) || "/_/BardChatUi".hasPrefix(path)
        }
        guard !matching.isEmpty else { return nil }
        var byName: [String: HTTPCookie] = [:]
        var order: [String] = []
        for cookie in matching {
            guard !cookie.name.isEmpty, !cookie.value.isEmpty else { continue }
            if let existing = byName[cookie.name] {
                let existingHost = existing.domain.trimmingCharacters(in: CharacterSet(charactersIn: "."))
                let newHost = cookie.domain.trimmingCharacters(in: CharacterSet(charactersIn: "."))
                if newHost.count > existingHost.count || (newHost == existingHost && cookie.path.count > existing.path.count) {
                    byName[cookie.name] = cookie
                }
            } else {
                byName[cookie.name] = cookie
                order.append(cookie.name)
            }
        }
        let hasAuth = byName.keys.contains(where: {
            $0 == "__Secure-1PSID" || $0 == "__Secure-3PSID" || $0 == "SID" || $0 == "SAPISID"
        })
        guard hasAuth else { return nil }
        let header = order.compactMap { name in byName[name].map { "\(name)=\($0.value)" } }.joined(separator: "; ")
        return header.isEmpty ? nil : header
    }

    private func storeIncomingCookies(_ cookies: [HTTPCookie]) async {
        let store = WKWebsiteDataStore.default().httpCookieStore
        for cookie in cookies {
            await store.setCookie(cookie)
        }
    }

    private func fetchViaOffscreenWebView() async throws -> OrbSample {
        let config = Self.makeWebViewConfiguration()
        let webView = WKWebView(frame: NSRect(x: 0, y: 0, width: 960, height: 720), configuration: config)
        let hostWindow = NSWindow(
            contentRect: NSRect(x: -12000, y: -12000, width: 960, height: 720),
            styleMask: [.borderless],
            backing: .buffered,
            defer: false)
        hostWindow.isOpaque = false
        hostWindow.alphaValue = 0.0
        hostWindow.ignoresMouseEvents = true
        hostWindow.isReleasedWhenClosed = false
        hostWindow.collectionBehavior = [.ignoresCycle]
        hostWindow.contentView = webView
        hostWindow.orderBack(nil)

        defer {
            webView.stopLoading()
            webView.navigationDelegate = nil
            hostWindow.contentView = nil
            hostWindow.orderOut(nil)
            hostWindow.close()
        }

        let navResult = await Self.loadUsagePage(in: webView, timeoutSeconds: 22)
        switch navResult {
        case .signedInGemini:
            // Give Google's page JS a brief moment to complete any background cookie rotation.
            try? await Task.sleep(nanoseconds: 1_200_000_000)
            try Task.checkCancellation()
            return try await Self.fetchUsageInsideWebView(webView)
        case .redirectedToLogin:
            throw OrbFetchError.webViewSignInRequired
        case .verificationRequired:
            throw OrbFetchError.verificationRequired
        case .networkFailure:
            throw OrbFetchError.networkError
        }
    }

    private enum NavLoadResult {
        case signedInGemini
        case redirectedToLogin
        case verificationRequired
        case networkFailure
    }

    private static func loadUsagePage(in webView: WKWebView, timeoutSeconds: Double) async -> NavLoadResult {
        await withCheckedContinuation { continuation in
            let state = ContinuationBox<NavLoadResult>(continuation: continuation)
            let delegate = OffscreenNavDelegate(
                onResolve: { result in
                    state.resume(with: result)
                })
            webView.navigationDelegate = delegate
            // Retain delegate until resumed.
            state.attach(delegate)

            let timeoutItem = DispatchWorkItem { [weak webView] in
                if let host = webView?.url?.host?.lowercased(), host.contains("gemini.google.com") {
                    state.resume(with: .signedInGemini)
                } else if let host = webView?.url?.host?.lowercased(), host.contains("accounts.google.com") {
                    state.resume(with: .redirectedToLogin)
                } else {
                    state.resume(with: .networkFailure)
                }
            }
            state.attachTimeout(timeoutItem)
            DispatchQueue.main.asyncAfter(deadline: .now() + timeoutSeconds, execute: timeoutItem)

            webView.load(URLRequest(url: Self.usageURL, cachePolicy: .reloadIgnoringLocalCacheData, timeoutInterval: timeoutSeconds))
        }
    }

    private static func fetchUsageInsideWebView(_ webView: WKWebView) async throws -> OrbSample {
        let prefixes = ["", "/u/1", "/u/2", "/u/3"]
        var lastError: OrbFetchError = .webViewSignInRequired

        for prefix in prefixes {
            try Task.checkCancellation()
            let urlString = OrbSource.geminiURL(prefix: prefix).absoluteString
            let js = """
            const resp = await fetch(targetURL, {
                method: 'GET',
                credentials: 'include',
                cache: 'no-store',
                headers: { 'Accept': '*/*' }
            });
            const text = await resp.text();
            return { status: resp.status, url: resp.url || '', body: text };
            """
            let raw: Any?
            do {
                raw = try await webView.callAsyncJavaScript(
                    js,
                    arguments: ["targetURL": urlString],
                    in: nil,
                    contentWorld: .page)
            } catch is CancellationError {
                throw CancellationError()
            } catch {
                throw OrbFetchError.networkError
            }

            guard let dict = raw as? [String: Any],
                  let status = dict["status"] as? Int,
                  let body = dict["body"] as? String
            else {
                lastError = .parseError
                continue
            }
            let finalURL = (dict["url"] as? String ?? "").lowercased()
            if finalURL.contains("google.com/sorry") {
                throw OrbFetchError.verificationRequired
            }
            if finalURL.contains("accounts.google.com") || status == 401 || status == 403 {
                lastError = .webViewSignInRequired
                continue
            }
            if status == 429 { throw OrbFetchError.rateLimited }
            if status >= 500 { throw OrbFetchError.serverError(status) }
            guard status == 200 else {
                lastError = .serverError(status)
                continue
            }

            let data = Data(body.utf8)
            do {
                return try OrbSource.parse(.gemini, data: data, at: Date())
            } catch let err as OrbFetchError {
                switch err {
                case .authExpired(403), .noUsageWindows:
                    lastError = err
                    continue
                case .authExpired:
                    lastError = .webViewSignInRequired
                    continue
                default:
                    throw err
                }
            }
        }
        throw lastError
    }

    private static func makeWebViewConfiguration() -> WKWebViewConfiguration {
        let config = WKWebViewConfiguration()
        config.websiteDataStore = .default()
        config.applicationNameForUserAgent = Self.safariAppNameForUA
        config.preferences.javaScriptCanOpenWindowsAutomatically = true
        return config
    }

    // MARK: - Helper Delegates

    @MainActor
    private final class ContinuationBox<Value: Sendable> {
        private var continuation: CheckedContinuation<Value, Never>?
        private var retainedDelegate: AnyObject?
        private var timeoutItem: DispatchWorkItem?

        init(continuation: CheckedContinuation<Value, Never>) {
            self.continuation = continuation
        }

        func attach(_ delegate: AnyObject) {
            self.retainedDelegate = delegate
        }

        func attachTimeout(_ item: DispatchWorkItem) {
            self.timeoutItem = item
        }

        func resume(with value: Value) {
            guard let cont = self.continuation else { return }
            self.continuation = nil
            self.timeoutItem?.cancel()
            self.timeoutItem = nil
            self.retainedDelegate = nil
            cont.resume(returning: value)
        }
    }

    @MainActor
    private final class OffscreenNavDelegate: NSObject, WKNavigationDelegate {
        private let onResolve: (NavLoadResult) -> Void
        private var loginRedirectWorkItem: DispatchWorkItem?

        init(onResolve: @escaping (NavLoadResult) -> Void) {
            self.onResolve = onResolve
        }

        func webView(_ webView: WKWebView, didStartProvisionalNavigation navigation: WKNavigation!) {
            self.loginRedirectWorkItem?.cancel()
            self.loginRedirectWorkItem = nil
        }

        func webView(_ webView: WKWebView, didFinish navigation: WKNavigation!) {
            self.loginRedirectWorkItem?.cancel()
            self.loginRedirectWorkItem = nil
            let url = webView.url?.absoluteString.lowercased() ?? ""
            if url.contains("google.com/sorry") {
                self.onResolve(.verificationRequired)
            } else if url.contains("accounts.google.com") {
                // Allow a brief grace window in case Google is completing a silent JS cookie-rotation redirect.
                let item = DispatchWorkItem { [weak self, weak webView] in
                    let current = webView?.url?.absoluteString.lowercased() ?? ""
                    if current.contains("gemini.google.com") {
                        self?.onResolve(.signedInGemini)
                    } else {
                        self?.onResolve(.redirectedToLogin)
                    }
                }
                self.loginRedirectWorkItem = item
                DispatchQueue.main.asyncAfter(deadline: .now() + 2.0, execute: item)
            } else if url.contains("gemini.google.com") {
                self.onResolve(.signedInGemini)
            }
        }

        func webView(_ webView: WKWebView, didFail navigation: WKNavigation!, withError error: Error) {
            let ns = error as NSError
            if ns.domain == NSURLErrorDomain && ns.code == NSURLErrorCancelled { return }
            self.loginRedirectWorkItem?.cancel()
            self.onResolve(.networkFailure)
        }

        func webView(_ webView: WKWebView, didFailProvisionalNavigation navigation: WKNavigation!, withError error: Error) {
            let ns = error as NSError
            if ns.domain == NSURLErrorDomain && ns.code == NSURLErrorCancelled { return }
            if ns.domain == "WebKitErrorDomain" && ns.code == 102 { return }
            self.loginRedirectWorkItem?.cancel()
            self.onResolve(.networkFailure)
        }
    }

    @MainActor
    private final class LoginNavDelegate: NSObject, WKNavigationDelegate {
        private let onGeminiPageFinished: (WKWebView) -> Void

        init(onGeminiPageFinished: @escaping (WKWebView) -> Void) {
            self.onGeminiPageFinished = onGeminiPageFinished
        }

        func webView(_ webView: WKWebView, didFinish navigation: WKNavigation!) {
            let url = webView.url?.absoluteString.lowercased() ?? ""
            if url.contains("gemini.google.com") && !url.contains("accounts.google.com") {
                self.onGeminiPageFinished(webView)
            }
        }
    }
}

extension GeminiWebSession: WKUIDelegate, NSWindowDelegate {
    func webView(
        _ webView: WKWebView,
        createWebViewWith configuration: WKWebViewConfiguration,
        for navigationAction: WKNavigationAction,
        windowFeatures: WKWindowFeatures) -> WKWebView?
    {
        if navigationAction.targetFrame == nil, let url = navigationAction.request.url {
            webView.load(URLRequest(url: url))
        }
        return nil
    }

    func windowWillClose(_ notification: Notification) {
        let cb = self.loginOnSuccess
        self.closeLoginWindow()
        cb?()
    }
}
#endif
