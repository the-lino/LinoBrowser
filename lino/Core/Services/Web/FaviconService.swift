import AppKit
import CoreImage
import FaviconFinder
import Foundation
import Network
import SwiftUI
import WebKit

final class FaviconService: ObservableObject {
    static let shared = FaviconService()

    /// How long a disk-cached favicon is trusted before a visit refreshes it in the background (matches Nook).
    static let diskCacheMaxAge: TimeInterval = 24 * 60 * 60

    private struct FetchedPayload {
        let image: NSImage
        let data: Data
        let sourceURL: URL
    }

    private static let pngSignature: [UInt8] = [0x89, 0x50, 0x4E, 0x47, 0x0D, 0x0A, 0x1A, 0x0A]
    private static let maxIconBytes = 2 * 1024 * 1024
    private static let staleRefreshCooldown: TimeInterval = 30 * 60
    private static let maxDiskFaviconFiles = 1500
    private static let targetDiskFaviconFilesAfterPrune = 1200

    private let cache: NSCache<NSString, NSImage> = {
        let cache = NSCache<NSString, NSImage>()
        cache.countLimit = 300
        cache.totalCostLimit = 32 * 1024 * 1024
        return cache
    }()

    private let session: URLSession = {
        let config = URLSessionConfiguration.default
        config.timeoutIntervalForRequest = 8
        config.timeoutIntervalForResource = 12
        config.httpMaximumConnectionsPerHost = 4
        config.requestCachePolicy = .returnCacheDataElseLoad
        config.urlCache = URLCache(
            memoryCapacity: 8 * 1024 * 1024,
            diskCapacity: 32 * 1024 * 1024
        )
        return URLSession(configuration: config)
    }()

    private let stateLock = NSLock()
    private var colorCache: [String: Color] = [:]
    private var sourceURLCache: [String: URL] = [:]
    private var inFlightTasks: [String: Task<FetchedPayload?, Never>] = [:]
    private var scopedSessions: [String: URLSession] = [:]
    private var savedFaviconFilenames: Set<String>?
    private var savedFaviconModifiedAt: [String: Date] = [:]
    private var staleRefreshRetryAfter: [String: Date] = [:]
    private var isLoadingSavedFilenames = false

    func getFavicon(for searchURL: String) -> NSImage? {
        guard let domain = extractDomain(from: searchURL) else { return nil }

        if let cachedFavicon = cache.object(forKey: domain as NSString) {
            return cachedFavicon
        }

        fetchAndCacheFavicon(for: domain)
        return nil
    }

    func getFaviconColor(for searchURL: String) -> Color? {
        guard let domain = extractDomain(from: searchURL) else { return nil }

        stateLock.lock()
        let cachedColor = colorCache[domain]
        stateLock.unlock()
        if let cachedColor {
            return cachedColor
        }

        if let favicon = cache.object(forKey: domain as NSString) {
            let color = Color(favicon.averageColor())
            stateLock.lock()
            if colorCache.count >= 512 {
                colorCache.removeAll(keepingCapacity: false)
            }
            colorCache[domain] = color
            stateLock.unlock()
            return color
        }

        fetchAndCacheFavicon(for: domain)
        return nil
    }

    func faviconURL(for domain: String) -> URL? {
        let normalizedDomain = normalizeDomain(domain)
        stateLock.lock()
        let cached = sourceURLCache[normalizedDomain]
        stateLock.unlock()
        return cached ?? canonicalURL(for: normalizedDomain)
    }

    func faviconURL(forSearchURL searchURL: String) -> URL? {
        guard let domain = extractDomain(from: searchURL) else { return nil }
        return canonicalURL(for: domain)
    }

    private func extractDomain(from searchURL: String) -> String? {
        let trimmed = searchURL.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return nil }

        let sanitized = trimmed.replacingOccurrences(of: "{query}", with: "")

        if let host = URL(string: sanitized)?.host {
            return normalizeDomain(host)
        }

        if let host = URL(string: "https://\(sanitized)")?.host {
            return normalizeDomain(host)
        }

        return nil
    }

    private func normalizeDomain(_ domain: String) -> String {
        Self.normalizedDomain(from: domain)
    }

    static func normalizedDomain(from host: String) -> String {
        let lowercased = host.lowercased()
        return lowercased.hasPrefix("www.") ? String(lowercased.dropFirst(4)) : lowercased
    }

    /// Port-aware cache key (`host` or `host_port` for non-default ports), matching Nook's `FaviconCache.key(for:)`.
    static func cacheKey(for url: URL) -> String? {
        guard let host = url.host, !host.isEmpty else { return nil }
        let normalized = normalizedDomain(from: host)
        guard !normalized.isEmpty else { return nil }
        let defaultPort = (url.scheme?.lowercased() == "https") ? 443 : 80
        if let port = url.port, port != defaultPort {
            return "\(normalized)_\(port)"
        }
        return normalized
    }

    static func sanitizeFaviconDomain(_ domain: String) -> String {
        var result = String()
        result.reserveCapacity(domain.count)
        for scalar in domain.unicodeScalars {
            let v = scalar.value
            let isAllowed = (v >= 0x30 && v <= 0x39)
                || (v >= 0x41 && v <= 0x5A)
                || (v >= 0x61 && v <= 0x7A)
                || v == 0x2E || v == 0x5F || v == 0x2D
            result.append(isAllowed ? Character(scalar) : "_")
        }
        return result
    }

    static func faviconSaveURL(
        forDomain domain: String,
        in directory: URL = FileManager.default.faviconDirectory
    ) -> URL {
        let normalized = normalizedDomain(from: domain)
        let safeDomain = sanitizeFaviconDomain(normalized)
        return directory.appendingPathComponent("\(safeDomain).png")
    }

    static func faviconSaveURL(
        for url: URL,
        in directory: URL = FileManager.default.faviconDirectory
    ) -> URL? {
        guard let key = cacheKey(for: url) else { return nil }
        return faviconSaveURL(forDomain: key, in: directory)
    }

    func cachedFaviconFileURL(for url: URL) -> URL? {
        guard let key = Self.cacheKey(for: url) else { return nil }
        let dir = FileManager.default.faviconDirectory
        let saveURL = Self.faviconSaveURL(forDomain: key, in: dir)
        return isSavedFaviconKnownOnDisk(filename: saveURL.lastPathComponent, in: dir) ? saveURL : nil
    }

    func cachedFaviconFileURL(forHost host: String) -> URL? {
        let domain = Self.normalizedDomain(from: host)
        guard !domain.isEmpty else { return nil }
        let dir = FileManager.default.faviconDirectory
        let saveURL = Self.faviconSaveURL(forDomain: domain, in: dir)
        return isSavedFaviconKnownOnDisk(filename: saveURL.lastPathComponent, in: dir) ? saveURL : nil
    }

    func isSavedFaviconStale(at fileURL: URL, now: Date = Date()) -> Bool {
        let key = fileURL.path
        stateLock.lock()
        let cachedModified = savedFaviconModifiedAt[key]
        let retryAfter = staleRefreshRetryAfter[key]
        stateLock.unlock()

        if let retryAfter, now < retryAfter {
            return false
        }

        if let cachedModified {
            // Re-check disk only once the cached timestamp crosses the 24h TTL so hot-path
            // navigation / SPA title updates never run synchronous `stat()` syscalls on main thread.
            if now.timeIntervalSince(cachedModified) <= Self.diskCacheMaxAge {
                return false
            }
        }

        guard let attrs = try? FileManager.default.attributesOfItem(atPath: key),
              let modified = attrs[.modificationDate] as? Date
        else {
            return false
        }
        stateLock.lock()
        if savedFaviconModifiedAt.count >= 1024 {
            savedFaviconModifiedAt.removeAll(keepingCapacity: true)
        }
        savedFaviconModifiedAt[key] = modified
        stateLock.unlock()
        return now.timeIntervalSince(modified) > Self.diskCacheMaxAge
    }

    private func recordFailedRefreshCooldown(for fileURL: URL, now: Date = Date()) {
        let key = fileURL.path
        stateLock.lock()
        if staleRefreshRetryAfter.count >= 512 {
            staleRefreshRetryAfter.removeAll(keepingCapacity: true)
        }
        staleRefreshRetryAfter[key] = now.addingTimeInterval(Self.staleRefreshCooldown)
        stateLock.unlock()
    }

    private func canonicalURL(for domain: String) -> URL? {
        guard !domain.isEmpty else { return nil }
        return URL(string: "https://\(domain)")
    }

    static func siteCandidateOrigins(for domain: String, pageURL: URL?) -> [URL] {
        var origins: [URL] = []
        var seen = Set<String>()

        func appendOrigin(_ url: URL?) {
            guard let url,
                  let scheme = url.scheme?.lowercased(),
                  scheme == "http" || scheme == "https",
                  let host = url.host?.lowercased(),
                  !host.isEmpty
            else { return }
            var comps = URLComponents()
            comps.scheme = scheme
            comps.host = host
            comps.port = url.port
            guard let origin = comps.url else { return }
            if seen.insert(origin.absoluteString).inserted {
                origins.append(origin)
            }
        }

        appendOrigin(pageURL)
        appendOrigin(URL(string: "https://\(domain)"))
        if !domain.hasPrefix("www.") {
            appendOrigin(URL(string: "https://www.\(domain)"))
        }
        return origins
    }

    func fetchFaviconSync(for searchURL: String, completion: @escaping (NSImage?) -> Void) {
        guard let domain = extractDomain(from: searchURL) else {
            completion(nil)
            return
        }
        if let cachedFavicon = cache.object(forKey: domain as NSString) {
            completion(cachedFavicon)
            return
        }
        fetchAndCacheFavicon(for: domain, completion: completion)
    }

    private func fetchAndCacheFavicon(
        for domain: String,
        preferredIconURL: URL? = nil,
        completion: ((NSImage?) -> Void)? = nil
    ) {
        if let cachedFavicon = cache.object(forKey: domain as NSString) {
            completion?(cachedFavicon)
            return
        }

        let task = deduplicatedFetchTask(for: domain, preferredIconURL: preferredIconURL)
        Task(priority: .utility) {
            let payload = await task.value
            if let completion {
                await MainActor.run {
                    completion(payload?.image)
                }
            }
        }
    }

    private func makeSession(isPrivate: Bool, socks5Port: Int?) -> (session: URLSession, shouldInvalidate: Bool) {
        if !isPrivate, socks5Port == nil {
            return (session, false)
        }
        let excludedDomains: [String] = socks5Port != nil
            ? SingBoxConfigBuilder.webKitExcludedDomains(
                bypassLocalNetworks: SettingsStore.shared.proxyBypassLocalNetworks,
                bypassRules: SettingsStore.shared.proxyBypassRules
            )
            : []
        let key = "\(isPrivate)|\(socks5Port ?? 0)|\(excludedDomains.joined(separator: ","))"
        stateLock.lock()
        if let existing = scopedSessions[key] {
            stateLock.unlock()
            return (existing, false)
        }
        stateLock.unlock()

        let config = URLSessionConfiguration.ephemeral
        config.timeoutIntervalForRequest = 8
        config.timeoutIntervalForResource = 12
        config.httpMaximumConnectionsPerHost = 4
        if let socks5Port, let nwPort = NWEndpoint.Port(rawValue: UInt16(clamping: socks5Port)) {
            let endpoint = NWEndpoint.hostPort(host: .ipv4(.loopback), port: nwPort)
            var proxy = ProxyConfiguration(httpCONNECTProxy: endpoint)
            proxy.excludedDomains = excludedDomains
            config.proxyConfigurations = [proxy]
        }
        let created = URLSession(configuration: config)
        var evictedSessions: [URLSession] = []
        stateLock.lock()
        if let existing = scopedSessions[key] {
            stateLock.unlock()
            created.finishTasksAndInvalidate()
            return (existing, false)
        }
        if scopedSessions.count >= 8 {
            evictedSessions = Array(scopedSessions.values)
            scopedSessions.removeAll(keepingCapacity: true)
        }
        scopedSessions[key] = created
        stateLock.unlock()
        for stale in evictedSessions {
            stale.finishTasksAndInvalidate()
        }
        return (created, false)
    }

    private func deduplicatedFetchTask(
        for cacheKey: String,
        pageURL: URL? = nil,
        preferredIconURL: URL?,
        isPrivate: Bool = false,
        socks5Port: Int? = nil
    ) -> Task<FetchedPayload?, Never> {
        var taskKey = (isPrivate || socks5Port != nil)
            ? "\(cacheKey)|priv:\(isPrivate)|socks:\(socks5Port ?? 0)"
            : cacheKey
        if let preferredIconURL, Self.isLikelyDirectIconURL(preferredIconURL) {
            taskKey += "|icon:\(preferredIconURL.absoluteString)"
        }

        stateLock.lock()
        if let existing = inFlightTasks[taskKey] {
            stateLock.unlock()
            return existing
        }

        let task = Task<FetchedPayload?, Never>(priority: .utility) { [weak self] in
            guard let self else { return nil }
            let (fetchSession, shouldInvalidate) = self.makeSession(isPrivate: isPrivate, socks5Port: socks5Port)
            defer {
                if shouldInvalidate {
                    fetchSession.finishTasksAndInvalidate()
                }
            }
            let payload = await self.fetchFaviconPayload(
                for: cacheKey,
                pageURL: pageURL,
                preferredIconURL: preferredIconURL,
                isPrivate: isPrivate,
                socks5Port: socks5Port,
                session: fetchSession
            )
            if !isPrivate {
                self.storePayload(payload, for: cacheKey)
            }
            self.stateLock.lock()
            self.inFlightTasks.removeValue(forKey: taskKey)
            self.stateLock.unlock()
            return payload
        }
        inFlightTasks[taskKey] = task
        stateLock.unlock()
        return task
    }

    /// Shift-left prewarm: populates the disk favicon filename set off the main thread at startup.
    func prewarmDiskFilenameCache() {
        let dir = FileManager.default.faviconDirectory
        stateLock.lock()
        guard savedFaviconFilenames == nil, !isLoadingSavedFilenames else {
            stateLock.unlock()
            return
        }
        isLoadingSavedFilenames = true
        stateLock.unlock()

        DispatchQueue.global(qos: .utility).async { [weak self] in
            var names = (try? FileManager.default.contentsOfDirectory(atPath: dir.path)) ?? []
            if names.count > Self.maxDiskFaviconFiles {
                names = Self.pruneExcessDiskFavicons(names: names, in: dir)
            }
            let set = Set(names)
            guard let self else { return }
            self.stateLock.lock()
            if self.savedFaviconFilenames == nil {
                self.savedFaviconFilenames = set
            } else {
                self.savedFaviconFilenames?.formUnion(set)
            }
            self.isLoadingSavedFilenames = false
            self.stateLock.unlock()
        }
    }

    private static func pruneExcessDiskFavicons(names: [String], in directory: URL) -> [String] {
        let fm = FileManager.default
        let entries: [(name: String, mtime: Date)] = names.map { name in
            let url = directory.appendingPathComponent(name)
            let mtime = (try? url.resourceValues(forKeys: [.contentModificationDateKey]))?.contentModificationDate ?? .distantPast
            return (name, mtime)
        }
        let sorted = entries.sorted { $0.mtime < $1.mtime }
        let removeCount = max(0, sorted.count - targetDiskFaviconFilesAfterPrune)
        var removed = Set<String>()
        removed.reserveCapacity(removeCount)
        for item in sorted.prefix(removeCount) {
            try? fm.removeItem(at: directory.appendingPathComponent(item.name))
            removed.insert(item.name)
        }
        return names.filter { !removed.contains($0) }
    }

    /// Disk-cache check backed by an asynchronously populated filename set, with a single-file fallback before warm-up completes.
    func isSavedFaviconKnownOnDisk(filename: String, in directory: URL) -> Bool {
        stateLock.lock()
        if let savedFaviconFilenames {
            let exists = savedFaviconFilenames.contains(filename)
            stateLock.unlock()
            return exists
        }
        let shouldStartLoad = !isLoadingSavedFilenames
        if shouldStartLoad {
            isLoadingSavedFilenames = true
        }
        stateLock.unlock()

        if shouldStartLoad {
            DispatchQueue.global(qos: .utility).async { [weak self] in
                let names = (try? FileManager.default.contentsOfDirectory(atPath: directory.path)) ?? []
                let set = Set(names)
                guard let self else { return }
                self.stateLock.lock()
                if self.savedFaviconFilenames == nil {
                    self.savedFaviconFilenames = set
                } else {
                    self.savedFaviconFilenames?.formUnion(set)
                }
                self.isLoadingSavedFilenames = false
                self.stateLock.unlock()
            }
        }
        return FileManager.default.fileExists(atPath: directory.appendingPathComponent(filename).path)
    }

    func markSavedFaviconOnDisk(filename: String, fileURL: URL? = nil, modifiedAt: Date = Date()) {
        stateLock.lock()
        if savedFaviconFilenames == nil {
            savedFaviconFilenames = [filename]
        } else {
            savedFaviconFilenames?.insert(filename)
        }
        if let path = fileURL?.path {
            if savedFaviconModifiedAt.count >= 1024 {
                savedFaviconModifiedAt.removeAll(keepingCapacity: true)
            }
            savedFaviconModifiedAt[path] = modifiedAt
            staleRefreshRetryAfter.removeValue(forKey: path)
        }
        stateLock.unlock()
    }

    private func storePayload(_ payload: FetchedPayload?, for key: String) {
        guard let payload else { return }
        let pixelCost: Int
        if let rep = payload.image.representations.first, rep.pixelsWide > 0, rep.pixelsHigh > 0 {
            pixelCost = rep.pixelsWide * rep.pixelsHigh * 4
        } else {
            pixelCost = max(4096, Int(payload.image.size.width * payload.image.size.height * 4))
        }
        cache.setObject(payload.image, forKey: key as NSString, cost: max(4096, pixelCost))
        stateLock.lock()
        if sourceURLCache.count >= 512 {
            sourceURLCache.removeAll(keepingCapacity: false)
        }
        sourceURLCache[key] = payload.sourceURL
        stateLock.unlock()
    }

    func clearMemoryCaches() {
        cache.removeAllObjects()
        session.configuration.urlCache?.removeAllCachedResponses()
        stateLock.lock()
        colorCache.removeAll(keepingCapacity: false)
        sourceURLCache.removeAll(keepingCapacity: false)
        savedFaviconModifiedAt.removeAll(keepingCapacity: false)
        staleRefreshRetryAfter.removeAll(keepingCapacity: false)
        stateLock.unlock()
    }

    private func fetchFaviconPayload(
        for cacheKey: String,
        pageURL: URL?,
        preferredIconURL: URL?,
        isPrivate: Bool,
        socks5Port: Int?,
        session fetchSession: URLSession
    ) async -> FetchedPayload? {
        // 1) Fast path: download exact DOM-reported icon URL directly (zero HTML re-fetch).
        if let preferredIconURL,
           Self.isLikelyDirectIconURL(preferredIconURL),
           let direct = await downloadImage(from: preferredIconURL, session: fetchSession)
        {
            return direct
        }

        // 2) Open-source FaviconFinder (HTML via SwiftSoup, Web App Manifest, meta-refresh, /favicon.ico + apex fallback).
        // FaviconFinder uses URLSession.shared internally, so skip it for private/ephemeral or SingBox-proxied spaces.
        let domain = pageURL?.host.map(Self.normalizedDomain(from:)) ?? cacheKey
        if !isPrivate, socks5Port == nil {
            let finderTargets = Self.finderCandidateURLs(for: domain, pageURL: pageURL)
            for targetURL in finderTargets {
                if let discovered = await fetchViaFaviconFinder(url: targetURL, session: fetchSession) {
                    return discovered
                }
            }
        }

        // 3) Root /favicon.ico fallback (also serves private/proxied spaces and sites whose <link> targets 403).
        for origin in Self.siteCandidateOrigins(for: domain, pageURL: pageURL) {
            if let rootIconURL = URL(string: "/favicon.ico", relativeTo: origin)?.absoluteURL,
               let fallback = await downloadImage(from: rootIconURL, session: fetchSession)
            {
                return fallback
            }
        }

        return nil
    }

    private static func finderCandidateURLs(for domain: String, pageURL: URL?) -> [URL] {
        var targets: [URL] = []
        var seen = Set<String>()
        func append(_ url: URL?) {
            guard let url,
                  let scheme = url.scheme?.lowercased(),
                  scheme == "http" || scheme == "https",
                  seen.insert(url.absoluteString).inserted
            else { return }
            targets.append(url)
        }
        append(pageURL)
        append(URL(string: "https://\(domain)"))
        return targets
    }

    private func fetchViaFaviconFinder(url: URL, session fetchSession: URLSession) async -> FetchedPayload? {
        let configuration = FaviconFinder.Configuration(
            preferredSource: .html,
            preferences: [
                .html: FaviconFormatType.icon.rawValue
            ],
            checkForMetaRefreshRedirect: true,
            httpHeaders: [
                "User-Agent": MacDevicePreset.defaultSafariUA
            ],
            acceptHeaderImage: false
        )

        guard let found = try? await FaviconFinder(url: url, configuration: configuration).fetchFaviconURLs(),
              !found.isEmpty
        else {
            return nil
        }

        for candidate in Self.rankedCandidateURLs(from: found).prefix(6) {
            if let payload = await downloadImage(from: candidate.source, session: fetchSession) {
                return payload
            }
        }
        return nil
    }

    /// Ranks `FaviconFinder` results: standard browser icons (`icon` / `shortcut icon`) and manifest icons first,
    /// keeping `apple-touch-icon` as a fallback (sites like Bilibili place video thumbnails in `apple-touch-icon`).
    static func rankedCandidateURLs(from candidates: [FaviconURL]) -> [FaviconURL] {
        var seen = Set<String>()
        let unique = candidates.filter { seen.insert($0.source.absoluteString).inserted }

        return unique.sorted { lhs, rhs in
            score(for: lhs) > score(for: rhs)
        }
    }

    private static func score(for candidate: FaviconURL) -> Int {
        let isSVG = candidate.source.pathExtension.lowercased() == "svg"
            || candidate.source.absoluteString.lowercased().hasPrefix("data:image/svg")

        let tierBase: Int
        switch candidate.format {
        case .icon, .shortcutIcon:
            tierBase = isSVG ? 700 : 1000
        case .launcherIcon4x, .launcherIcon3x, .launcherIcon2x, .launcherIcon1_5x, .launcherIcon1x, .launcherIcon0_75x:
            tierBase = isSVG ? 650 : 850
        case .ico:
            tierBase = 800
        case .appleTouchIcon, .appleTouchIconPrecomposed:
            tierBase = isSVG ? 400 : 500
        case .metaThumbnail, .metaOpenGraphImage:
            tierBase = 100
        }

        let sizeBonus: Int
        if let size = candidate.size {
            let dim = Int(max(size.width, size.height))
            if dim >= 32, dim <= 128 {
                sizeBonus = 200 + dim
            } else if dim > 128 {
                sizeBonus = 150 - min(dim - 128, 100)
            } else {
                sizeBonus = dim
            }
        } else {
            let ext = candidate.source.pathExtension.lowercased()
            switch ext {
            case "png", "webp": sizeBonus = 70
            case "ico", "jpg", "jpeg": sizeBonus = 60
            default: sizeBonus = 50
            }
        }
        return tierBase + sizeBonus
    }

    static func isLikelyDirectIconURL(_ url: URL) -> Bool {
        guard let scheme = url.scheme?.lowercased() else {
            return false
        }
        if scheme == "data" {
            return url.absoluteString.lowercased().hasPrefix("data:image/")
        }
        guard scheme == "http" || scheme == "https" else {
            return false
        }
        let path = url.path
        return !path.isEmpty && path != "/"
    }

    static func looksLikeSVG(data: Data, url: URL, mimeType: String?) -> Bool {
        if let mime = mimeType?.lowercased(), mime.contains("svg") {
            return true
        }
        if url.pathExtension.lowercased() == "svg"
            || url.absoluteString.lowercased().hasPrefix("data:image/svg")
        {
            return true
        }
        let prefix = data.prefix(1024)
        if let head = String(data: prefix, encoding: .utf8)?.lowercased(),
           head.contains("<svg")
        {
            return true
        }
        return false
    }

    private func downloadImage(from url: URL, session fetchSession: URLSession) async -> FetchedPayload? {
        let data: Data
        let finalURL: URL
        var mimeType: String?

        if url.scheme?.lowercased() == "data" {
            guard let decoded = try? Data(contentsOf: url),
                  !decoded.isEmpty,
                  decoded.count <= Self.maxIconBytes
            else {
                return nil
            }
            data = decoded
            finalURL = url
        } else {
            var request = URLRequest(url: url)
            request.setValue(MacDevicePreset.defaultSafariUA, forHTTPHeaderField: "User-Agent")

            guard let (downloaded, response) = try? await fetchSession.data(for: request),
                  let http = response as? HTTPURLResponse,
                  (200 ... 299).contains(http.statusCode),
                  !downloaded.isEmpty,
                  downloaded.count <= Self.maxIconBytes
            else {
                return nil
            }
            data = downloaded
            finalURL = response.url ?? url
            mimeType = http.mimeType
        }

        // Rasterize SVG via inert WebKit canvas instead of NSImage(data:) (CoreSVG fails or crashes on filtered SVGs).
        if Self.looksLikeSVG(data: data, url: finalURL, mimeType: mimeType) {
            guard let pngBytes = await SVGFaviconRasterizer.shared.rasterize(svgData: data),
                  let image = NSImage(data: pngBytes),
                  image.size.width > 0,
                  image.size.height > 0
            else {
                return nil
            }
            return FetchedPayload(image: image, data: pngBytes, sourceURL: finalURL)
        }

        guard let image = NSImage(data: data),
              image.size.width > 0,
              image.size.height > 0
        else {
            return nil
        }

        let isAlreadyPNG = data.count >= Self.pngSignature.count
            && data.prefix(Self.pngSignature.count).elementsEqual(Self.pngSignature)
        guard let pngBytes = isAlreadyPNG ? data : image.pngData() else {
            return nil
        }

        return FetchedPayload(
            image: image,
            data: pngBytes,
            sourceURL: finalURL
        )
    }

    func downloadAndSaveFavicon(
        for domain: String,
        pageURL: URL? = nil,
        faviconURL: URL,
        to saveURL: URL,
        isPrivate: Bool = false,
        socks5Port: Int? = nil,
        forceRefresh: Bool = false,
        completion: @escaping (URL?, Bool) -> Void
    ) {
        let cacheKey = pageURL.flatMap(Self.cacheKey(for:)) ?? normalizeDomain(domain)
        stateLock.lock()
        let cachedSourceURL = sourceURLCache[cacheKey]
        stateLock.unlock()
        let wantsUpdatedDirectIcon = Self.isLikelyDirectIconURL(faviconURL) && cachedSourceURL != faviconURL

        if !forceRefresh, !wantsUpdatedDirectIcon, let cachedFavicon = cache.object(forKey: cacheKey as NSString) {
            let sourceURL = self.faviconURL(for: cacheKey)
            if isPrivate {
                DispatchQueue.main.async { completion(sourceURL, false) }
                return
            }
            DispatchQueue.global(qos: .utility).async {
                guard let pngData = cachedFavicon.pngData() else {
                    DispatchQueue.main.async { completion(nil, false) }
                    return
                }
                do {
                    try pngData.write(to: saveURL, options: .atomic)
                    self.markSavedFaviconOnDisk(filename: saveURL.lastPathComponent, fileURL: saveURL)
                    DispatchQueue.main.async { completion(sourceURL, true) }
                } catch {
                    DispatchQueue.main.async { completion(nil, false) }
                }
            }
            return
        }

        let task = deduplicatedFetchTask(
            for: cacheKey,
            pageURL: pageURL,
            preferredIconURL: faviconURL,
            isPrivate: isPrivate,
            socks5Port: socks5Port
        )
        Task(priority: .utility) {
            guard let payload = await task.value else {
                if !isPrivate {
                    self.recordFailedRefreshCooldown(for: saveURL)
                }
                await MainActor.run { completion(nil, false) }
                return
            }

            if isPrivate {
                await MainActor.run {
                    completion(payload.sourceURL, false)
                }
                return
            }

            let writeSucceeded: Bool = {
                do {
                    try payload.data.write(to: saveURL, options: .atomic)
                    self.markSavedFaviconOnDisk(filename: saveURL.lastPathComponent, fileURL: saveURL)
                    return true
                } catch {
                    return false
                }
            }()

            await MainActor.run {
                completion(writeSucceeded ? payload.sourceURL : nil, writeSucceeded)
            }
        }
    }
}

/// Rasterizes SVG favicon bytes into a 64×64 PNG using an inert, non-persistent `WKWebView`
/// (same approach as DuckDuckGo's `FaviconRasterizer`, avoiding CoreSVG failures/crashes).
@MainActor
private final class SVGFaviconRasterizer {
    static let shared = SVGFaviconRasterizer()

    private var webView: WKWebView?
    private var idleCleanupTask: Task<Void, Never>?
    private var activeRasterizations = 0

    private func ensureWebView() -> WKWebView {
        if let webView {
            return webView
        }
        let config = WKWebViewConfiguration()
        config.websiteDataStore = .nonPersistent()
        config.processPool = BrowserEngine.shared.processPool(isPrivate: true)
        config.suppressesIncrementalRendering = true
        let view = WKWebView(frame: NSRect(x: 0, y: 0, width: 64, height: 64), configuration: config)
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

    func rasterize(svgData: Data) async -> Data? {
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
            const timer = setTimeout(() => resolve(null), 2500);
            const img = new Image();
            img.onload = () => {
                clearTimeout(timer);
                try {
                    const size = 64;
                    const canvas = document.createElement('canvas');
                    canvas.width = size;
                    canvas.height = size;
                    const ctx = canvas.getContext('2d');
                    ctx.drawImage(img, 0, 0, size, size);
                    const out = canvas.toDataURL('image/png');
                    resolve(out.startsWith('data:image/png;base64,') ? out.slice(22) : null);
                } catch (_) {
                    resolve(null);
                }
            };
            img.onerror = () => {
                clearTimeout(timer);
                resolve(null);
            };
            img.src = 'data:image/svg+xml;base64,' + b64;
        });
        """

        guard let result = try? await view.callAsyncJavaScript(
            js,
            arguments: ["b64": base64],
            in: nil,
            contentWorld: .page
        ) as? String,
            let pngData = Data(base64Encoded: result),
            !pngData.isEmpty
        else {
            return nil
        }
        return pngData
    }
}

private enum SharedCIContext {
    static let instance = CIContext(options: [.workingColorSpace: kCFNull as Any])
}

extension NSImage {
    func pngData() -> Data? {
        guard let tiffData = tiffRepresentation,
              let bitmap = NSBitmapImageRep(data: tiffData)
        else { return nil }
        return bitmap.representation(using: .png, properties: [:])
    }

    func averageColor() -> NSColor {
        guard let cgImage = self.cgImage(forProposedRect: nil, context: nil, hints: nil) else {
            return NSColor.gray
        }

        let inputImage = CIImage(cgImage: cgImage)
        let extentVector = CIVector(
            x: inputImage.extent.origin.x,
            y: inputImage.extent.origin.y,
            z: inputImage.extent.size.width,
            w: inputImage.extent.size.height
        )

        guard let filter = CIFilter(
            name: "CIAreaAverage",
            parameters: [kCIInputImageKey: inputImage, kCIInputExtentKey: extentVector]
        ) else {
            return NSColor.gray
        }

        guard let outputImage = filter.outputImage else {
            return NSColor.gray
        }

        var bitmap = [UInt8](repeating: 0, count: 4)
        SharedCIContext.instance.render(
            outputImage,
            toBitmap: &bitmap,
            rowBytes: 4,
            bounds: CGRect(x: 0, y: 0, width: 1, height: 1),
            format: .RGBA8,
            colorSpace: nil
        )

        return NSColor(
            red: CGFloat(bitmap[0]) / 255,
            green: CGFloat(bitmap[1]) / 255,
            blue: CGFloat(bitmap[2]) / 255,
            alpha: CGFloat(bitmap[3]) / 255
        )
    }
}
