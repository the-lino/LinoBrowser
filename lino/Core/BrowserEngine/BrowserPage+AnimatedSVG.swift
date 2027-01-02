import Foundation
import ObjectiveC
@preconcurrency import WebKit

/// On-demand `_WKResourceLoadDelegate` & animated SVG rasterization bridge extracted from `BrowserPage`.
/// Keeps `_WKResourceLoadDelegate` detached (`nil`) on plain websites and caches confirmed clean hosts
/// per session so subsequent navigations incur zero `didFinish` `evaluateJavaScript` probe overhead.
extension BrowserPage {
    private static let setResourceLoadDelegateSelector = NSSelectorFromString("_setResourceLoadDelegate:")
    private static let resourceLoadTypeSelector = NSSelectorFromString("resourceType")

    static func setResourceLoadDelegate(_ delegate: AnyObject?, on webView: WKWebView) {
        guard let method = class_getInstanceMethod(type(of: webView), setResourceLoadDelegateSelector) else { return }
        typealias SetterFn = @convention(c) (AnyObject, Selector, AnyObject?) -> Void
        let fn = unsafeBitCast(method_getImplementation(method), to: SetterFn.self)
        fn(webView, setResourceLoadDelegateSelector, delegate)
    }

    /// Attaches `_WKResourceLoadDelegate` only for hosts known to serve `image/svg+xml` images
    /// (e.g. Discourse forums / animated SVG avatars), eliminating per-subresource NetworkProcess
    /// to UIProcess IPC across all other websites.
    func syncResourceLoadDelegate(for url: URL?) {
        let shouldAttach = AnimatedSVGImageGuard.shared.shouldMonitorHost(url?.host)
        guard shouldAttach != isResourceLoadDelegateAttached else { return }
        isResourceLoadDelegateAttached = shouldAttach
        Self.setResourceLoadDelegate(shouldAttach ? self : nil, on: webView)
    }

    func probePageForAnimatedSVGMonitoringIfNeeded() {
        guard !isTornDown, freezeState == .active, !isResourceLoadDelegateAttached else { return }
        guard let pageURL = webView.url,
              let scheme = pageURL.scheme?.lowercased(),
              scheme == "http" || scheme == "https",
              let host = pageURL.host, !host.isEmpty
        else { return }
        guard !AnimatedSVGImageGuard.shared.shouldSkipPageProbe(forHost: host) else { return }

        let startGen = navigationGeneration
        webView.evaluateJavaScript(AnimatedSVGImageGuard.pageProbeScript) { [weak self] result, _ in
            guard let self,
                  !self.isTornDown,
                  self.freezeState == .active,
                  self.navigationGeneration == startGen,
                  let dict = result as? [String: Any]
            else { return }
            guard (dict["monitor"] as? Bool) == true else {
                AnimatedSVGImageGuard.shared.markHostCheckedClean(host)
                return
            }
            AnimatedSVGImageGuard.shared.markHostForMonitoring(host, isPrivate: self.profile.isPrivate)
            self.syncResourceLoadDelegate(for: self.webView.url)
            if let urls = dict["urls"] as? [String] {
                for raw in urls {
                    if let candidateURL = URL(string: raw) {
                        self.inspectAnimatedSVGURLIfNeeded(candidateURL, knownSVGResponse: false)
                    }
                }
            }
        }
    }

    private static func resourceLoadType(of resourceLoad: AnyObject) -> Int? {
        guard let method = class_getInstanceMethod(type(of: resourceLoad), resourceLoadTypeSelector) else {
            return nil
        }
        typealias GetterFn = @convention(c) (AnyObject, Selector) -> Int
        let fn = unsafeBitCast(method_getImplementation(method), to: GetterFn.self)
        return fn(resourceLoad, resourceLoadTypeSelector)
    }

    @objc(webView:resourceLoad:didReceiveResponse:)
    func webView(_ webView: WKWebView, resourceLoad: AnyObject, didReceiveResponse response: URLResponse) {
        guard !isTornDown, freezeState == .active else { return }
        // Fast integer reject before String/MIME inspection so XHR/JSON/JS/CSS responses never allocate.
        guard Self.resourceLoadType(of: resourceLoad) == AnimatedSVGImageGuard.resourceTypeImage else { return }
        guard let mime = response.mimeType,
              mime.caseInsensitiveCompare("image/svg+xml") == .orderedSame
        else { return }
        guard let url = response.url,
              let scheme = url.scheme?.lowercased(),
              scheme == "http" || scheme == "https"
        else { return }
        inspectAnimatedSVGURLIfNeeded(url)
    }

    private func inspectAnimatedSVGURLIfNeeded(_ url: URL, knownSVGResponse: Bool = true) {
        let urlString = url.absoluteString
        guard inspectedSVGURLsForCurrentNav.count < Self.maxInspectedSVGURLsPerNav else {
            if isResourceLoadDelegateAttached {
                isResourceLoadDelegateAttached = false
                Self.setResourceLoadDelegate(nil, on: webView)
            }
            return
        }
        guard inspectedSVGURLsForCurrentNav.insert(urlString).inserted else { return }
        if inspectedSVGURLsForCurrentNav.count >= Self.maxInspectedSVGURLsPerNav,
           isResourceLoadDelegateAttached
        {
            isResourceLoadDelegateAttached = false
            Self.setResourceLoadDelegate(nil, on: webView)
        }

        let proxyBinding = pageConfiguration.environmentSettings.proxyBinding
        let socks5Port: Int?
        if proxyBinding == .system {
            socks5Port = nil
        } else if proxyBinding.requiresSingBox {
            guard let port = SingBoxManager.shared.runningPortIfMatching(
                for: profile.identifier,
                binding: proxyBinding,
                customNodes: SettingsStore.shared.customProxyNodes,
                savedProxies: SettingsStore.shared.savedProxies,
                bypassLocalNetworks: SettingsStore.shared.proxyBypassLocalNetworks,
                bypassRules: SettingsStore.shared.proxyBypassRules
            ) else {
                return
            }
            socks5Port = port
        } else {
            return
        }

        let startGen = navigationGeneration
        let pageHost = webView.url?.host
        let isPrivate = profile.isPrivate
        Task { [weak self] in
            guard let dataURL = await AnimatedSVGImageGuard.shared.inspectAndRasterizeIfHeavyAnimated(
                url: url,
                pageHost: pageHost,
                isPrivate: isPrivate,
                socks5Port: socks5Port,
                knownSVGResponse: knownSVGResponse
            ) else { return }
            await MainActor.run {
                guard let self,
                      !self.isTornDown,
                      self.freezeState == .active,
                      self.navigationGeneration == startGen
                else { return }
                self.enqueueStaticSVGReplacement(originalURL: urlString, dataURL: dataURL)
            }
        }
    }

    func replayCachedStaticSVGReplacementsIfNeeded() {
        guard !isTornDown, freezeState == .active, !profile.isPrivate else { return }
        guard let host = webView.url?.host, !host.isEmpty else { return }
        let cached = AnimatedSVGImageGuard.shared.cachedReplacements(forHost: host)
        guard !cached.isEmpty else { return }
        for (urlString, dataURL) in cached {
            pendingStaticSVGReplacements[urlString] = dataURL
        }
        flushStaticSVGReplacementsNow()
    }

    private func enqueueStaticSVGReplacement(originalURL: String, dataURL: String) {
        pendingStaticSVGReplacements[originalURL] = dataURL
        guard staticSVGFlushTask == nil else { return }
        staticSVGFlushTask = Task { @MainActor [weak self] in
            try? await Task.sleep(nanoseconds: 80_000_000)
            guard let self, !Task.isCancelled else { return }
            self.flushStaticSVGReplacementsNow()
        }
    }

    func flushStaticSVGReplacementsNow() {
        staticSVGFlushTask?.cancel()
        staticSVGFlushTask = nil
        guard !isTornDown, freezeState == .active, !pendingStaticSVGReplacements.isEmpty else { return }
        if isActivelyScrolling {
            performWhenNotScrolling { [weak self] in
                self?.flushStaticSVGReplacementsNow()
            }
            return
        }
        let batch = pendingStaticSVGReplacements
        pendingStaticSVGReplacements.removeAll()
        webView.callAsyncJavaScript(
            AnimatedSVGImageGuard.applyReplacementsScript,
            arguments: ["replacements": batch],
            in: nil,
            in: .page,
            completionHandler: nil
        )
    }
}
