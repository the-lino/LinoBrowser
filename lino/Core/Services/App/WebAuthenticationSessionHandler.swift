import AppKit
import AuthenticationServices
@preconcurrency import WebKit

/// Handles macOS `ASWebAuthenticationSession` requests routed to Lino as the default browser,
/// preventing external apps from falling back to Safari during OAuth/SSO sign-in flows.
final class WebAuthenticationSessionHandler: NSObject, ASWebAuthenticationSessionWebBrowserSessionHandling {
    static let shared = WebAuthenticationSessionHandler()

    @MainActor
    private var activeControllers: [UUID: SessionWindowController] = [:]

    override private init() {
        super.init()
    }

    func begin(_ request: ASWebAuthenticationSessionRequest!) {
        guard let request else { return }
        DispatchQueue.main.async {
            self.startSession(for: request)
        }
    }

    func cancel(_ request: ASWebAuthenticationSessionRequest!) {
        guard let request else { return }
        DispatchQueue.main.async {
            self.cancelSession(uuid: request.uuid)
        }
    }

    static func matchesCallback(
        _ url: URL,
        callback: ASWebAuthenticationSession.Callback?,
        fallbackScheme: String?
    ) -> Bool {
        if let callback {
            return callback.matchesURL(url)
        }
        guard let fallbackScheme, !fallbackScheme.isEmpty, let scheme = url.scheme else {
            return false
        }
        return scheme.caseInsensitiveCompare(fallbackScheme) == .orderedSame
    }

    static func makeInitialRequest(
        for url: URL,
        additionalHeaders: [String: String]?
    ) -> URLRequest {
        var request = URLRequest(url: url)
        if let additionalHeaders {
            for (field, value) in additionalHeaders where request.value(forHTTPHeaderField: field) == nil {
                request.setValue(value, forHTTPHeaderField: field)
            }
        }
        return request
    }

    @MainActor
    private func startSession(for request: ASWebAuthenticationSessionRequest) {
        if let existing = activeControllers.removeValue(forKey: request.uuid) {
            existing.dismissWithoutCancelling()
        }

        let dataStore: WKWebsiteDataStore = request.shouldUseEphemeralSession
            ? .nonPersistent()
            : (WindowServicesHost.preferredActiveDataStore() ?? .default())

        let controller = SessionWindowController(
            request: request,
            dataStore: dataStore,
            onFinish: { [weak self] uuid in
                self?.activeControllers.removeValue(forKey: uuid)
            }
        )
        activeControllers[request.uuid] = controller
        controller.present()
    }

    @MainActor
    private func cancelSession(uuid: UUID) {
        guard let controller = activeControllers.removeValue(forKey: uuid) else { return }
        controller.dismissWithoutCancelling()
    }
}

@MainActor
private final class SessionWindowController: NSObject, NSWindowDelegate, WKNavigationDelegate, WKUIDelegate {
    private let request: ASWebAuthenticationSessionRequest
    private let onFinish: (UUID) -> Void
    private let window: NSWindow
    private let webView: WKWebView
    private var popupEntries: [(window: NSWindow, webView: WKWebView)] = []
    private var isResolved = false

    init(
        request: ASWebAuthenticationSessionRequest,
        dataStore: WKWebsiteDataStore,
        onFinish: @escaping (UUID) -> Void
    ) {
        self.request = request
        self.onFinish = onFinish

        let configuration = WKWebViewConfiguration()
        configuration.websiteDataStore = dataStore
        configuration.processPool = BrowserEngine.shared.processPool(isPrivate: request.shouldUseEphemeralSession)

        let webView = WKWebView(frame: NSRect(x: 0, y: 0, width: 520, height: 680), configuration: configuration)
        webView.customUserAgent = MacDevicePreset.defaultSafariUA
        self.webView = webView

        let window = NSWindow(
            contentRect: NSRect(x: 0, y: 0, width: 520, height: 680),
            styleMask: [.titled, .closable, .miniaturizable, .resizable],
            backing: .buffered,
            defer: false
        )
        window.title = request.url.host ?? "Lino"
        window.minSize = NSSize(width: 400, height: 480)
        window.contentView = webView
        window.isReleasedWhenClosed = false
        window.center()
        self.window = window

        super.init()

        window.delegate = self
        webView.navigationDelegate = self
        webView.uiDelegate = self
    }

    func present() {
        let initialRequest = WebAuthenticationSessionHandler.makeInitialRequest(
            for: request.url,
            additionalHeaders: request.additionalHeaderFields
        )
        webView.load(initialRequest)
        window.makeKeyAndOrderFront(nil)
        NSApp.activate(ignoringOtherApps: true)
    }

    func dismissWithoutCancelling() {
        isResolved = true
        cleanupAndClose()
    }

    private func complete(with callbackURL: URL) {
        guard !isResolved else { return }
        isResolved = true
        request.complete(withCallbackURL: callbackURL)
        cleanupAndClose()
        onFinish(request.uuid)
    }

    private func closeAllPopups() {
        let popups = popupEntries
        popupEntries.removeAll()
        for entry in popups {
            entry.webView.navigationDelegate = nil
            entry.webView.uiDelegate = nil
            entry.webView.stopLoading()
            entry.window.delegate = nil
            entry.window.close()
        }
    }

    private func cleanupAndClose() {
        closeAllPopups()
        webView.navigationDelegate = nil
        webView.uiDelegate = nil
        webView.stopLoading()
        window.delegate = nil
        window.close()
    }

    private func matchesCallback(_ url: URL) -> Bool {
        WebAuthenticationSessionHandler.matchesCallback(
            url,
            callback: request.callback,
            fallbackScheme: request.callbackURLScheme
        )
    }

    // MARK: - NSWindowDelegate

    func windowWillClose(_ notification: Notification) {
        if let closingWindow = notification.object as? NSWindow, closingWindow !== window {
            if let index = popupEntries.firstIndex(where: { $0.window === closingWindow }) {
                let entry = popupEntries.remove(at: index)
                entry.webView.navigationDelegate = nil
                entry.webView.uiDelegate = nil
                entry.webView.stopLoading()
                entry.window.delegate = nil
            }
            return
        }
        guard !isResolved else { return }
        isResolved = true
        let error = NSError(
            domain: ASWebAuthenticationSessionErrorDomain,
            code: ASWebAuthenticationSessionError.canceledLogin.rawValue
        )
        request.cancelWithError(error)
        closeAllPopups()
        webView.navigationDelegate = nil
        webView.uiDelegate = nil
        webView.stopLoading()
        onFinish(request.uuid)
    }

    // MARK: - WKNavigationDelegate

    func webView(
        _ webView: WKWebView,
        decidePolicyFor navigationAction: WKNavigationAction,
        decisionHandler: @escaping (WKNavigationActionPolicy) -> Void
    ) {
        guard let url = navigationAction.request.url else {
            decisionHandler(.allow)
            return
        }

        // Match callback URLs from both main-frame redirects and hidden-iframe callbacks.
        if matchesCallback(url) {
            decisionHandler(.cancel)
            complete(with: url)
            return
        }

        if BrowserPage.isExternalAppURL(url) {
            decisionHandler(.cancel)
            DispatchQueue.main.async {
                _ = BrowserPage.openExternalURLIfHandled(url)
            }
            return
        }

        decisionHandler(.allow)
    }

    func webView(_ webView: WKWebView, didReceiveServerRedirectForProvisionalNavigation navigation: WKNavigation!) {
        guard !isResolved, let url = webView.url, matchesCallback(url) else { return }
        complete(with: url)
    }

    func webView(_ webView: WKWebView, didFinish navigation: WKNavigation!) {
        let targetWindow = (webView === self.webView)
            ? window
            : popupEntries.first(where: { $0.webView === webView })?.window
        guard let targetWindow else { return }
        if let title = webView.title, !title.isEmpty {
            targetWindow.title = title
        } else if let host = webView.url?.host, !host.isEmpty {
            targetWindow.title = host
        }
    }

    // MARK: - WKUIDelegate

    @objc(_webView:getWindowFrameWithCompletionHandler:)
    func _webView(
        _ webView: WKWebView,
        getWindowFrameWithCompletionHandler completionHandler: @escaping (CGRect) -> Void
    ) {
        let candidate = webView.window?.frame ?? window.frame
        if candidate.width > 0, candidate.height > 0 {
            completionHandler(candidate)
            return
        }
        completionHandler(CGRect(
            x: 0,
            y: 0,
            width: max(webView.bounds.width, 500),
            height: max(webView.bounds.height, 660)
        ))
    }

    func webView(
        _ webView: WKWebView,
        createWebViewWith configuration: WKWebViewConfiguration,
        for navigationAction: WKNavigationAction,
        windowFeatures: WKWindowFeatures
    ) -> WKWebView? {
        if let url = navigationAction.request.url {
            if matchesCallback(url) {
                complete(with: url)
                return nil
            }
            if BrowserPage.isExternalAppURL(url) {
                DispatchQueue.main.async {
                    _ = BrowserPage.openExternalURLIfHandled(url)
                }
                return nil
            }
        }

        // Preserve window.opener for OAuth/SSO popups (e.g. "Continue with Google" postMessage flows).
        let width = CGFloat(windowFeatures.width?.doubleValue ?? 500).clamped(to: 400...960)
        let height = CGFloat(windowFeatures.height?.doubleValue ?? 660).clamped(to: 440...900)
        let popupWebView = WKWebView(frame: NSRect(x: 0, y: 0, width: width, height: height), configuration: configuration)
        popupWebView.customUserAgent = MacDevicePreset.defaultSafariUA
        popupWebView.navigationDelegate = self
        popupWebView.uiDelegate = self

        let popupWindow = NSWindow(
            contentRect: NSRect(x: 0, y: 0, width: width, height: height),
            styleMask: [.titled, .closable, .miniaturizable, .resizable],
            backing: .buffered,
            defer: false
        )
        popupWindow.title = navigationAction.request.url?.host ?? window.title
        popupWindow.minSize = NSSize(width: 360, height: 420)
        popupWindow.contentView = popupWebView
        popupWindow.isReleasedWhenClosed = false
        popupWindow.delegate = self
        popupWindow.center()
        popupWindow.makeKeyAndOrderFront(nil)

        popupEntries.append((window: popupWindow, webView: popupWebView))
        return popupWebView
    }

    func webViewDidClose(_ webView: WKWebView) {
        if let index = popupEntries.firstIndex(where: { $0.webView === webView }) {
            let entry = popupEntries.remove(at: index)
            entry.webView.navigationDelegate = nil
            entry.webView.uiDelegate = nil
            entry.webView.stopLoading()
            entry.window.delegate = nil
            entry.window.close()
            window.makeKeyAndOrderFront(nil)
            return
        }
        if webView === self.webView {
            window.close()
        }
    }
}

private extension CGFloat {
    func clamped(to range: ClosedRange<CGFloat>) -> CGFloat {
        Swift.min(Swift.max(self, range.lowerBound), range.upperBound)
    }
}
