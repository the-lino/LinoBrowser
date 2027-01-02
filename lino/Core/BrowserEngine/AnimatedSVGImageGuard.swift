import Foundation
import Network
import WebKit

/// Detects heavy animated `image/svg+xml` `<img>` resources (which trigger severe WebKit
/// `LegacyRenderSVGRoot` + `WebKit.GPU` path-stroking stalls and full-layer `updateEventRegions`
/// churn) and rasterizes them once to compact static PNG data URLs in an inert private `WKWebView`.
///
/// Static SVGs (logos, icons, diagrams) and tiny UI loading spinners are left completely untouched.
final class AnimatedSVGImageGuard {
    static let shared = AnimatedSVGImageGuard()

    /// `_WKResourceLoadInfoResourceTypeImage` in WebKit's private `_WKResourceLoadInfo`.
    static let resourceTypeImage = 4

    /// Maximum SVG payload size fetched/scanned (8 MB safety ceiling).
    private static let maxSVGBytes = 8 * 1024 * 1024
    /// Minimum byte size for an animated SVG to be treated as heavy on its own.
    private static let heavyAnimatedByteThreshold = 8_192
    /// Minimum `@keyframes` count for frame-by-frame CSS-as-GIF animated SVGs.
    private static let heavyKeyframeThreshold = 2
    /// Minimum shape + `<use>` element count for an animated SVG to be treated as heavy.
    private static let heavyShapeAndUseThreshold = 16
    private static let maxCachedURLs = 256
    private static let maxCachedHosts = 64
    private static let maxCleanProbeHosts = 256
    private static let maxPersistedMonitoredHosts = 32
    private static let maxURLsPerHost = 64
    private static let persistedMonitoredHostsKey = "lino.animatedSVGMonitoredHosts"

    private enum CacheEntry {
        case staticSafe
        case rasterized(String)
    }

    private let lock = NSLock()
    private var cache: [String: CacheEntry] = [:]
    private var cacheOrder: [String] = []
    private var inFlight: [String: Task<String?, Never>] = [:]
    private var hostToAnimatedURLs: [String: [String]] = [:]
    private var hostOrder: [String] = []
    private var monitoredHosts: Set<String> = []
    private var monitoredHostOrder: [String] = []
    private var persistedMonitoredHostOrder: [String] = []
    private var checkedCleanHosts: Set<String> = []
    private var checkedCleanHostOrder: [String] = []
    private var scopedSessions: [String: URLSession] = [:]

    private let defaultSession: URLSession = {
        let config = URLSessionConfiguration.ephemeral
        config.httpShouldSetCookies = false
        config.httpCookieAcceptPolicy = .never
        config.urlCache = nil
        config.timeoutIntervalForRequest = 6
        config.timeoutIntervalForResource = 10
        config.httpMaximumConnectionsPerHost = 4
        return URLSession(configuration: config)
    }()

    private init() {
        if let saved = UserDefaults.standard.stringArray(forKey: Self.persistedMonitoredHostsKey) {
            for raw in saved.prefix(Self.maxPersistedMonitoredHosts) {
                let host = raw.lowercased()
                if !host.isEmpty, monitoredHosts.insert(host).inserted {
                    monitoredHostOrder.append(host)
                    persistedMonitoredHostOrder.append(host)
                }
            }
        }
    }

    /// Pure heuristic: returns `true` only when `data` is an animated SVG heavy enough to trigger
    /// WebKit's `SVGImage` / `WebKit.GPU` repaint and stroking stalls.
    /// Uses zero-allocation ASCII UTF-8 byte scanning so 600 KB+ SVGs never allocate lowercased Strings.
    nonisolated static func isHeavyAnimatedSVG(_ data: Data) -> Bool {
        guard !data.isEmpty, data.count <= maxSVGBytes else { return false }
        return data.withUnsafeBytes { rawBuf -> Bool in
            let bytes = rawBuf.bindMemory(to: UInt8.self)
            guard !bytes.isEmpty else { return false }
            guard containsASCIIFolded(bytes, needle: svgTagBytes) else { return false }

            let keyframeCount = countASCIIFolded(bytes, needle: keyframesBytes, limit: heavyKeyframeThreshold)
            let hasSMILAnimate = containsASCIIFolded(bytes, needle: animateTagBytes)
                || containsTagWithDelimiter(bytes, needle: setTagBytes, allowSlashOrClose: false)

            guard keyframeCount > 0 || hasSMILAnimate else {
                return false
            }

            if data.count >= heavyAnimatedByteThreshold || keyframeCount >= heavyKeyframeThreshold {
                return true
            }

            let shapeAndUseCount = countShapeAndUseTags(in: bytes)
            return shapeAndUseCount >= heavyShapeAndUseThreshold
        }
    }

    private static let svgTagBytes: [UInt8] = Array("<svg".utf8)
    private static let keyframesBytes: [UInt8] = Array("@keyframes".utf8)
    private static let animateTagBytes: [UInt8] = Array("<animate".utf8)
    private static let setTagBytes: [UInt8] = Array("<set".utf8)
    private static let shapeTagByteArrays: [[UInt8]] = [
        Array("<path".utf8),
        Array("<circle".utf8),
        Array("<rect".utf8),
        Array("<ellipse".utf8),
        Array("<polygon".utf8),
        Array("<polyline".utf8),
        Array("<line".utf8),
        Array("<use".utf8),
    ]

    @inline(__always)
    private nonisolated static func asciiLower(_ b: UInt8) -> UInt8 {
        (b >= 65 && b <= 90) ? (b &+ 32) : b
    }

    @inline(__always)
    private nonisolated static func isTagDelimiter(_ b: UInt8, allowSlashOrClose: Bool) -> Bool {
        if b == 0x20 || b == 0x09 || b == 0x0A || b == 0x0D { return true }
        return allowSlashOrClose && (b == 0x2F || b == 0x3E)
    }

    private nonisolated static func containsASCIIFolded(_ bytes: UnsafeBufferPointer<UInt8>, needle: [UInt8]) -> Bool {
        countASCIIFolded(bytes, needle: needle, limit: 1) > 0
    }

    private nonisolated static func countASCIIFolded(
        _ bytes: UnsafeBufferPointer<UInt8>,
        needle: [UInt8],
        limit: Int
    ) -> Int {
        let nCount = needle.count
        guard nCount > 0, bytes.count >= nCount else { return 0 }
        let firstLower = needle[0]
        let firstUpper = (firstLower >= 97 && firstLower <= 122) ? (firstLower &- 32) : firstLower
        let end = bytes.count - nCount
        var count = 0
        var i = 0
        while i <= end {
            let b = bytes[i]
            if b == firstLower || b == firstUpper {
                var matched = true
                var j = 1
                while j < nCount {
                    if asciiLower(bytes[i + j]) != needle[j] {
                        matched = false
                        break
                    }
                    j += 1
                }
                if matched {
                    count += 1
                    if count >= limit { return count }
                    i += nCount
                    continue
                }
            }
            i += 1
        }
        return count
    }

    private nonisolated static func containsTagWithDelimiter(
        _ bytes: UnsafeBufferPointer<UInt8>,
        needle: [UInt8],
        allowSlashOrClose: Bool
    ) -> Bool {
        let nCount = needle.count
        guard nCount > 0, bytes.count > nCount else { return false }
        let first = needle[0]
        let end = bytes.count - nCount - 1
        var i = 0
        while i <= end {
            if bytes[i] == first {
                var matched = true
                var j = 1
                while j < nCount {
                    if asciiLower(bytes[i + j]) != needle[j] {
                        matched = false
                        break
                    }
                    j += 1
                }
                if matched && isTagDelimiter(bytes[i + nCount], allowSlashOrClose: allowSlashOrClose) {
                    return true
                }
            }
            i += 1
        }
        return false
    }

    private nonisolated static func countShapeAndUseTags(in bytes: UnsafeBufferPointer<UInt8>) -> Int {
        let count = bytes.count
        guard count > 5 else { return 0 }
        var total = 0
        var i = 0
        while i < count - 4 {
            if bytes[i] == 0x3C { // '<'
                let second = asciiLower(bytes[i + 1])
                if second == 0x70 || second == 0x63 || second == 0x72 || second == 0x65 || second == 0x6C || second == 0x75 {
                    for tag in shapeTagByteArrays {
                        let tLen = tag.count
                        guard i + tLen < count, asciiLower(bytes[i + 1]) == tag[1] else { continue }
                        var matched = true
                        var j = 2
                        while j < tLen {
                            if asciiLower(bytes[i + j]) != tag[j] {
                                matched = false
                                break
                            }
                            j += 1
                        }
                        if matched && isTagDelimiter(bytes[i + tLen], allowSlashOrClose: true) {
                            total += 1
                            if total >= heavyShapeAndUseThreshold {
                                return total
                            }
                            i += tLen
                            break
                        }
                    }
                }
            }
            i += 1
        }
        return total
    }

    /// Returns `true` if `host` was already probed clean this session (non-Discourse, no SVG avatars)
    /// so subsequent navigations skip `didFinish` `evaluateJavaScript(pageProbeScript)` completely.
    /// Loopback hosts (`127.0.0.1`, `localhost`) are never skipped so local dev & tests always probe.
    func shouldSkipPageProbe(forHost host: String?) -> Bool {
        guard let host = host?.lowercased(), !host.isEmpty else { return true }
        if host == "127.0.0.1" || host == "localhost" || host == "::1" {
            return false
        }
        lock.lock()
        defer { lock.unlock() }
        return checkedCleanHosts.contains(host)
    }

    func markHostCheckedClean(_ host: String?) {
        guard let host = host?.lowercased(), !host.isEmpty else { return }
        if host == "127.0.0.1" || host == "localhost" || host == "::1" {
            return
        }
        lock.lock()
        defer { lock.unlock() }
        guard !monitoredHosts.contains(host) else { return }
        if checkedCleanHosts.insert(host).inserted {
            checkedCleanHostOrder.append(host)
            while checkedCleanHostOrder.count > Self.maxCleanProbeHosts {
                let evicted = checkedCleanHostOrder.removeFirst()
                checkedCleanHosts.remove(evicted)
            }
        }
    }

    /// Returns `true` if `host` is known to serve SVG `<img>` resources (or Discourse animated
    /// avatars) and should attach `_WKResourceLoadDelegate` during navigation/scrolling.
    func shouldMonitorHost(_ host: String?) -> Bool {
        guard let host = host?.lowercased(), !host.isEmpty else { return false }
        lock.lock()
        defer { lock.unlock() }
        return monitoredHosts.contains(host) || (hostToAnimatedURLs[host]?.isEmpty == false)
    }

    /// Marks `host` for `_WKResourceLoadDelegate` monitoring across subsequent navigations/scrolls.
    /// Non-private hosts are persisted (bounded FIFO) so Discourse/animated-SVG hosts attach
    /// `_WKResourceLoadDelegate` before the very first avatar loads on subsequent app launches.
    func markHostForMonitoring(_ host: String?, isPrivate: Bool = false) {
        guard let host = host?.lowercased(), !host.isEmpty else { return }
        var persistedSnapshot: [String]?
        lock.lock()
        checkedCleanHosts.remove(host)
        if monitoredHosts.insert(host).inserted {
            monitoredHostOrder.append(host)
            while monitoredHostOrder.count > Self.maxCachedHosts {
                let evicted = monitoredHostOrder.removeFirst()
                monitoredHosts.remove(evicted)
            }
        }
        if !isPrivate, !persistedMonitoredHostOrder.contains(host) {
            persistedMonitoredHostOrder.append(host)
            while persistedMonitoredHostOrder.count > Self.maxPersistedMonitoredHosts {
                persistedMonitoredHostOrder.removeFirst()
            }
            persistedSnapshot = persistedMonitoredHostOrder
        }
        lock.unlock()
        if let persistedSnapshot {
            UserDefaults.standard.set(persistedSnapshot, forKey: Self.persistedMonitoredHostsKey)
        }
    }

    /// Lightweight one-shot `didFinish` probe (runs once per unmonitored page instead of paying
    /// per-subresource `_WKResourceLoadDelegate` IPC on 100% of websites). Detects Discourse forums
    /// and pages with `.svg` / avatar `<img>` candidates so `_WKResourceLoadDelegate` attaches only
    /// on hosts that can serve animated `image/svg+xml` images.
    static let pageProbeScript = """
    (function(){
      try {
        var isDiscourse = !!document.querySelector('meta[name="generator" i][content*="Discourse" i]');
        var imgs = document.images;
        var limit = Math.min(imgs ? imgs.length : 0, 256);
        var urls = [];
        var seen = new Set();
        var hasSvgHint = isDiscourse;
        for (var i = 0; i < limit; i++) {
          var src = imgs[i].currentSrc || imgs[i].src || '';
          if (!src || (src.indexOf('http://') !== 0 && src.indexOf('https://') !== 0)) continue;
          var low = src.toLowerCase();
          var isHint = low.indexOf('.svg') !== -1 || low.indexOf('/user_avatar/') !== -1 || low.indexOf('avatar') !== -1;
          if (isHint) hasSvgHint = true;
          if ((isDiscourse || isHint) && !seen.has(src)) {
            seen.add(src);
            urls.push(src);
            if (urls.length >= 120) break;
          }
        }
        if (!hasSvgHint) return null;
        return { monitor: true, urls: urls };
      } catch (_) { return null; }
    })();
    """

    /// Returns any already-rasterized static PNG data URLs previously discovered on `host`.
    /// O(1) dictionary lookup — empty on 99.9% of sites.
    func cachedReplacements(forHost host: String) -> [String: String] {
        let normalizedHost = host.lowercased()
        lock.lock()
        defer { lock.unlock() }
        guard let urls = hostToAnimatedURLs[normalizedHost], !urls.isEmpty else {
            return [:]
        }
        var result: [String: String] = [:]
        for url in urls {
            if case let .rasterized(dataURL) = cache[url] {
                result[url] = dataURL
            }
        }
        return result
    }

    /// Inspects an `image/svg+xml` image URL; returns a static `data:image/png;base64,...` URL
    /// if and only if the SVG is a heavy animated SVG. Static SVGs and tiny spinners return `nil`.
    func inspectAndRasterizeIfHeavyAnimated(
        url: URL,
        pageHost: String?,
        isPrivate: Bool,
        socks5Port: Int?,
        knownSVGResponse: Bool = true
    ) async -> String? {
        let key = url.absoluteString
        let cacheKey = isPrivate ? "private|\(key)" : key

        let task: Task<String?, Never>
        lock.lock()
        if let entry = cache[cacheKey] {
            lock.unlock()
            switch entry {
            case .staticSafe:
                return nil
            case let .rasterized(dataURL):
                if !isPrivate, let host = pageHost?.lowercased(), !host.isEmpty {
                    recordHostAssociation(host: host, url: key)
                }
                return dataURL
            }
        }
        if let existing = inFlight[cacheKey] {
            task = existing
            lock.unlock()
        } else {
            let created = Task<String?, Never> { [weak self] in
                guard let self else { return nil }
                defer {
                    self.lock.lock()
                    self.inFlight.removeValue(forKey: cacheKey)
                    self.lock.unlock()
                }
                let session = self.makeSession(socks5Port: socks5Port)
                if !knownSVGResponse {
                    let probeResult = await self.headCheckIsSVG(url: url, session: session)
                    if probeResult == .definitelyNotSVG {
                        self.storeCache(key: cacheKey, entry: .staticSafe)
                        return nil
                    }
                }
                guard let svgData = await self.fetchSVGData(url: url, session: session) else {
                    return nil
                }
                guard Self.isHeavyAnimatedSVG(svgData) else {
                    self.storeCache(key: cacheKey, entry: .staticSafe)
                    return nil
                }
                guard let dataURL = await AnimatedSVGRasterizer.shared.rasterize(svgData: svgData) else {
                    return nil
                }
                self.storeCache(key: cacheKey, entry: .rasterized(dataURL))
                if !isPrivate, let host = pageHost?.lowercased(), !host.isEmpty {
                    self.recordHostAssociation(host: host, url: key)
                }
                return dataURL
            }
            inFlight[cacheKey] = created
            task = created
            lock.unlock()
        }
        return await task.value
    }

    private func makeSession(socks5Port: Int?) -> URLSession {
        guard let socks5Port else { return defaultSession }
        let excludedDomains = SingBoxConfigBuilder.webKitExcludedDomains(
            bypassLocalNetworks: SettingsStore.shared.proxyBypassLocalNetworks,
            bypassRules: SettingsStore.shared.proxyBypassRules
        )
        let sessionKey = "\(socks5Port)|\(excludedDomains.joined(separator: ","))"
        lock.lock()
        if let existing = scopedSessions[sessionKey] {
            lock.unlock()
            return existing
        }
        lock.unlock()

        let config = URLSessionConfiguration.ephemeral
        config.httpShouldSetCookies = false
        config.httpCookieAcceptPolicy = .never
        config.urlCache = nil
        config.timeoutIntervalForRequest = 6
        config.timeoutIntervalForResource = 10
        config.httpMaximumConnectionsPerHost = 4
        if let nwPort = NWEndpoint.Port(rawValue: UInt16(clamping: socks5Port)) {
            let endpoint = NWEndpoint.hostPort(host: .ipv4(.loopback), port: nwPort)
            var proxy = ProxyConfiguration(httpCONNECTProxy: endpoint)
            proxy.excludedDomains = excludedDomains
            config.proxyConfigurations = [proxy]
        }
        let created = URLSession(configuration: config)
        var evictedSessions: [URLSession] = []
        lock.lock()
        if let existing = scopedSessions[sessionKey] {
            lock.unlock()
            created.finishTasksAndInvalidate()
            return existing
        }
        if scopedSessions.count >= 8 {
            evictedSessions = Array(scopedSessions.values)
            scopedSessions.removeAll(keepingCapacity: true)
        }
        scopedSessions[sessionKey] = created
        lock.unlock()
        for stale in evictedSessions {
            stale.finishTasksAndInvalidate()
        }
        return created
    }

    private enum HeadCheckResult {
        case isSVG
        case definitelyNotSVG
        case unknown
    }

    private func headCheckIsSVG(url: URL, session: URLSession) async -> HeadCheckResult {
        var request = URLRequest(url: url)
        request.httpMethod = "HEAD"
        request.cachePolicy = .returnCacheDataElseLoad
        request.setValue(MacDevicePreset.defaultSafariUA, forHTTPHeaderField: "User-Agent")
        request.setValue("image/svg+xml,image/*;q=0.8,*/*;q=0.5", forHTTPHeaderField: "Accept")
        do {
            let (_, response) = try await session.data(for: request)
            guard let http = response as? HTTPURLResponse else { return .unknown }
            guard (200..<300).contains(http.statusCode) else { return .unknown }
            guard let mime = response.mimeType, !mime.isEmpty else { return .unknown }
            let lowerMime = mime.lowercased()
            if lowerMime == "image/svg+xml" { return .isSVG }
            // Only fast-reject confirmed non-SVG raster images; servers/proxies that ignore HEAD
            // and return text/html or octet-stream fall through to GET.
            return lowerMime.hasPrefix("image/") ? .definitelyNotSVG : .unknown
        } catch {
            return .unknown
        }
    }

    private func fetchSVGData(url: URL, session: URLSession) async -> Data? {
        var request = URLRequest(url: url)
        request.cachePolicy = .reloadIgnoringLocalCacheData
        request.setValue(MacDevicePreset.defaultSafariUA, forHTTPHeaderField: "User-Agent")
        request.setValue("image/svg+xml,image/*;q=0.8,*/*;q=0.5", forHTTPHeaderField: "Accept")
        do {
            let (data, response) = try await session.data(for: request)
            guard let http = response as? HTTPURLResponse,
                  (200..<300).contains(http.statusCode),
                  let mime = response.mimeType,
                  mime.caseInsensitiveCompare("image/svg+xml") == .orderedSame,
                  !data.isEmpty,
                  data.count <= Self.maxSVGBytes
            else {
                return nil
            }
            return data
        } catch {
            return nil
        }
    }

    private func storeCache(key: String, entry: CacheEntry) {
        lock.lock()
        defer { lock.unlock() }
        if cache[key] == nil {
            cacheOrder.append(key)
        }
        cache[key] = entry
        while cacheOrder.count > Self.maxCachedURLs {
            let evicted = cacheOrder.removeFirst()
            cache.removeValue(forKey: evicted)
        }
    }

    private func recordHostAssociation(host: String, url: String) {
        lock.lock()
        defer { lock.unlock() }
        var list = hostToAnimatedURLs[host] ?? []
        if list.isEmpty {
            hostOrder.append(host)
        }
        if !list.contains(url) {
            list.append(url)
            if list.count > Self.maxURLsPerHost {
                list.removeFirst(list.count - Self.maxURLsPerHost)
            }
            hostToAnimatedURLs[host] = list
        }
        while hostOrder.count > Self.maxCachedHosts {
            let evictedHost = hostOrder.removeFirst()
            hostToAnimatedURLs.removeValue(forKey: evictedHost)
        }
    }

    /// On-demand JS executed ONLY via `callAsyncJavaScript` when a heavy animated SVG `<img>`
    /// has been detected on the current page. Zero overhead on pages without heavy animated SVGs.
    static let applyReplacementsScript = """
    if (!replacements || typeof replacements !== 'object') return 0;
    let map = window.__linoStaticSvgMap;
    if (!(map instanceof Map)) {
        map = new Map();
        try {
            Object.defineProperty(window, '__linoStaticSvgMap', {
                enumerable: false,
                configurable: true,
                value: map
            });
        } catch (_) {
            window.__linoStaticSvgMap = map;
        }
    }

    const MAX_SVG_MAP = 256;
    const keys = Object.keys(replacements);
    if (keys.length === 0) return 0;
    for (let i = 0; i < keys.length; i++) {
        const k = keys[i];
        const v = replacements[k];
        if (typeof k === 'string' && typeof v === 'string' && v.startsWith('data:image/')) {
            if (!map.has(k) && map.size >= MAX_SVG_MAP) {
                const oldest = map.keys().next().value;
                if (oldest !== undefined) map.delete(oldest);
            }
            map.set(k, v);
        }
    }

    function replaceImg(img) {
        if (!img || img.tagName !== 'IMG') return false;
        const cur = img.currentSrc || img.src || '';
        const attrSrc = img.getAttribute('src') || '';
        const replacement = map.get(cur) || (attrSrc ? map.get(attrSrc) : undefined);
        if (!replacement || img.src === replacement) return false;
        const parent = img.parentElement;
        if (parent && parent.tagName === 'PICTURE') {
            const sources = parent.getElementsByTagName('source');
            for (let i = 0; i < sources.length; i++) {
                const ss = sources[i].getAttribute('srcset') || '';
                if (ss && (ss.includes(cur) || (attrSrc && ss.includes(attrSrc)))) {
                    sources[i].removeAttribute('srcset');
                }
            }
        }
        if (img.hasAttribute('srcset')) {
            img.removeAttribute('srcset');
        }
        img.src = replacement;
        return true;
    }

    let replaced = 0;
    const imgs = document.images;
    for (let i = 0; i < imgs.length; i++) {
        if (replaceImg(imgs[i])) replaced++;
    }

    if (!window.__linoStaticSvgObserver && document.documentElement) {
        const pending = new Set();
        let flushTimer = null;
        let idleHandle = 0;
        function runFlush() {
            flushTimer = null;
            idleHandle = 0;
            let processed = 0;
            for (const node of pending) {
                pending.delete(node);
                if (!node || !node.isConnected) continue;
                if (node.tagName === 'IMG') {
                    replaceImg(node);
                } else if (node.getElementsByTagName) {
                    const nested = node.getElementsByTagName('img');
                    for (let i = 0; i < nested.length; i++) {
                        replaceImg(nested[i]);
                    }
                }
                processed++;
                if (processed >= 80) break;
            }
            if (pending.size > 0) scheduleFlush();
        }
        function scheduleFlush() {
            if (flushTimer !== null || idleHandle !== 0) return;
            if (typeof window.requestIdleCallback === 'function') {
                idleHandle = window.requestIdleCallback(runFlush, { timeout: 120 });
            } else {
                flushTimer = setTimeout(runFlush, 80);
            }
        }
        const observer = new MutationObserver((mutations) => {
            for (let i = 0; i < mutations.length; i++) {
                const m = mutations[i];
                if (m.type === 'attributes') {
                    if (m.target && m.target.tagName === 'IMG') {
                        pending.add(m.target);
                    }
                } else if (m.addedNodes && m.addedNodes.length > 0) {
                    for (let j = 0; j < m.addedNodes.length; j++) {
                        const n = m.addedNodes[j];
                        if (n && n.nodeType === 1 && pending.size < 256) pending.add(n);
                    }
                }
            }
            if (pending.size > 0) {
                scheduleFlush();
            }
        });
        observer.observe(document.documentElement, {
            childList: true,
            subtree: true,
            attributes: true,
            attributeFilter: ['src', 'srcset']
        });
        try {
            Object.defineProperty(window, '__linoStaticSvgObserver', {
                enumerable: false,
                configurable: true,
                value: observer
            });
        } catch (_) {
            window.__linoStaticSvgObserver = observer;
        }
    }

    return replaced;
    """
}

/// Rasterizes heavy animated SVG payloads to crisp aspect-preserved static PNG data URLs
/// in an inert, non-persistent `WKWebView` sharing the private process pool (closing via `_close`
/// after 15 s idle so no WebContent process lingers).
@MainActor
final class AnimatedSVGRasterizer {
    static let shared = AnimatedSVGRasterizer()

    private var webView: WKWebView?
    private var idleCleanupTask: Task<Void, Never>?
    private var activeRasterizations = 0

    private init() {}

    private func ensureWebView() -> WKWebView {
        if let webView {
            return webView
        }
        let config = WKWebViewConfiguration()
        config.websiteDataStore = .nonPersistent()
        config.processPool = BrowserEngine.shared.processPool(isPrivate: true)
        config.suppressesIncrementalRendering = true
        let view = WKWebView(frame: NSRect(x: 0, y: 0, width: 128, height: 128), configuration: config)
        self.webView = view
        return view
    }

    private func scheduleIdleCleanup() {
        idleCleanupTask?.cancel()
        idleCleanupTask = Task { [weak self] in
            try? await Task.sleep(nanoseconds: 15_000_000_000)
            guard !Task.isCancelled,
                  let self,
                  self.activeRasterizations == 0,
                  let view = self.webView
            else { return }
            self.webView = nil
            let closeSelector = NSSelectorFromString("_close")
            if let method = class_getInstanceMethod(type(of: view), closeSelector) {
                typealias CloseFn = @convention(c) (AnyObject, Selector) -> Void
                unsafeBitCast(method_getImplementation(method), to: CloseFn.self)(view, closeSelector)
            }
        }
    }

    func rasterize(svgData: Data, maxDimension: Int = 128) async -> String? {
        activeRasterizations += 1
        idleCleanupTask?.cancel()
        idleCleanupTask = nil
        let base64 = svgData.base64EncodedString()
        let view = ensureWebView()
        defer {
            activeRasterizations -= 1
            if activeRasterizations == 0 {
                scheduleIdleCleanup()
            }
        }

        let js = """
        return await new Promise((resolve) => {
            const timer = setTimeout(() => resolve(null), 4000);
            const img = new Image();
            function capture(retryAllowed) {
                try {
                    const nw = img.naturalWidth || maxDim;
                    const nh = img.naturalHeight || maxDim;
                    const scale = Math.min(1, maxDim / Math.max(nw, nh));
                    const w = Math.max(1, Math.round(nw * scale));
                    const h = Math.max(1, Math.round(nh * scale));
                    const canvas = document.createElement('canvas');
                    canvas.width = w;
                    canvas.height = h;
                    const ctx = canvas.getContext('2d');
                    ctx.drawImage(img, 0, 0, w, h);
                    const data = ctx.getImageData(0, 0, w, h).data;
                    let hasOpaque = false;
                    for (let i = 3; i < data.length; i += 4) {
                        if (data[i] > 0) { hasOpaque = true; break; }
                    }
                    if (!hasOpaque && retryAllowed) {
                        setTimeout(() => capture(false), 150);
                        return;
                    }
                    const out = hasOpaque ? canvas.toDataURL('image/png') : null;
                    img.src = '';
                    canvas.width = 0;
                    canvas.height = 0;
                    clearTimeout(timer);
                    resolve(out && out.startsWith('data:image/png;base64,') ? out : null);
                } catch (_) {
                    img.src = '';
                    clearTimeout(timer);
                    resolve(null);
                }
            }
            img.onload = () => capture(true);
            img.onerror = () => {
                clearTimeout(timer);
                resolve(null);
            };
            img.src = 'data:image/svg+xml;base64,' + b64;
        });
        """

        guard let result = try? await view.callAsyncJavaScript(
            js,
            arguments: ["b64": base64, "maxDim": maxDimension],
            in: nil,
            contentWorld: .page
        ) as? String,
            result.hasPrefix("data:image/png;base64,")
        else {
            return nil
        }
        return result
    }
}
