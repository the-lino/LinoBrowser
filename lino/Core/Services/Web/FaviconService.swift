import AppKit
import CoreImage
import Foundation
import Network
import SwiftUI

final class FaviconService: ObservableObject {
    static let shared = FaviconService()

    private struct FetchedPayload {
        let image: NSImage
        let data: Data
        let sourceURL: URL
    }

    private static let pngSignature: [UInt8] = [0x89, 0x50, 0x4E, 0x47, 0x0D, 0x0A, 0x1A, 0x0A]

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
    private var isLoadingSavedFilenames = false

    private static let linkTagRegex = try? NSRegularExpression(
        pattern: #"<link\b[^>]*>"#,
        options: [.caseInsensitive]
    )
    private static let attrRegex = try? NSRegularExpression(
        pattern: #"([a-zA-Z0-9_-]+)\s*=\s*(?:"([^"]*)"|'([^']*)'|([^\s>]+))"#,
        options: [.caseInsensitive]
    )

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

    func cachedFaviconFileURL(for url: URL) -> URL? {
        guard let host = url.host, !host.isEmpty else { return nil }
        return cachedFaviconFileURL(forHost: host)
    }

    func cachedFaviconFileURL(forHost host: String) -> URL? {
        let domain = Self.normalizedDomain(from: host)
        guard !domain.isEmpty else { return nil }
        let dir = FileManager.default.faviconDirectory
        let saveURL = Self.faviconSaveURL(forDomain: domain, in: dir)
        return isSavedFaviconKnownOnDisk(filename: saveURL.lastPathComponent, in: dir) ? saveURL : nil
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
        let key = "\(isPrivate)|\(socks5Port ?? 0)"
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
            config.proxyConfigurations = [ProxyConfiguration(httpCONNECTProxy: endpoint)]
        }
        let created = URLSession(configuration: config)
        stateLock.lock()
        if let existing = scopedSessions[key] {
            stateLock.unlock()
            created.finishTasksAndInvalidate()
            return (existing, false)
        }
        scopedSessions[key] = created
        stateLock.unlock()
        return (created, false)
    }

    private func deduplicatedFetchTask(
        for domain: String,
        pageURL: URL? = nil,
        preferredIconURL: URL?,
        isPrivate: Bool = false,
        socks5Port: Int? = nil
    ) -> Task<FetchedPayload?, Never> {
        var taskKey = (isPrivate || socks5Port != nil)
            ? "\(domain)|priv:\(isPrivate)|socks:\(socks5Port ?? 0)"
            : domain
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
                for: domain,
                pageURL: pageURL,
                preferredIconURL: preferredIconURL,
                session: fetchSession
            )
            self.storePayload(payload, for: domain)
            self.stateLock.lock()
            self.inFlightTasks.removeValue(forKey: taskKey)
            self.stateLock.unlock()
            return payload
        }
        inFlightTasks[taskKey] = task
        stateLock.unlock()
        return task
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

    func markSavedFaviconOnDisk(filename: String) {
        stateLock.lock()
        if savedFaviconFilenames == nil {
            savedFaviconFilenames = [filename]
        } else {
            savedFaviconFilenames?.insert(filename)
        }
        stateLock.unlock()
    }

    private func storePayload(_ payload: FetchedPayload?, for domain: String) {
        guard let payload else { return }
        cache.setObject(payload.image, forKey: domain as NSString)
        stateLock.lock()
        if sourceURLCache.count >= 512 {
            sourceURLCache.removeAll(keepingCapacity: false)
        }
        sourceURLCache[domain] = payload.sourceURL
        stateLock.unlock()
    }

    func clearMemoryCaches() {
        cache.removeAllObjects()
        session.configuration.urlCache?.removeAllCachedResponses()
        stateLock.lock()
        colorCache.removeAll(keepingCapacity: false)
        sourceURLCache.removeAll(keepingCapacity: false)
        stateLock.unlock()
    }

    private func fetchFaviconPayload(
        for domain: String,
        pageURL: URL?,
        preferredIconURL: URL?,
        session fetchSession: URLSession
    ) async -> FetchedPayload? {
        // 1) Fast path: download exact DOM-reported icon URL directly (zero HTML re-fetch)
        if let preferredIconURL,
           Self.isLikelyDirectIconURL(preferredIconURL),
           let direct = await downloadImage(from: preferredIconURL, session: fetchSession)
        {
            return direct
        }

        // 2) Try actual page origin first (preserving www. / custom ports to avoid HTTP redirects & apex 404s)
        let candidateOrigins = Self.siteCandidateOrigins(for: domain, pageURL: pageURL)
        for origin in candidateOrigins {
            if let discoveredURL = await discoverBestIconURL(from: origin, session: fetchSession),
               let discovered = await downloadImage(from: discoveredURL, session: fetchSession)
            {
                return discovered
            }

            if let rootIconURL = URL(string: "/favicon.ico", relativeTo: origin)?.absoluteURL,
               let fallback = await downloadImage(from: rootIconURL, session: fetchSession)
            {
                return fallback
            }
        }

        return nil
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

    private func discoverBestIconURL(from siteURL: URL, session fetchSession: URLSession) async -> URL? {
        var request = URLRequest(url: siteURL)
        request.setValue(MacDevicePreset.defaultSafariUA, forHTTPHeaderField: "User-Agent")

        guard let (bytes, response) = try? await fetchSession.bytes(for: request),
              let http = response as? HTTPURLResponse,
              (200 ... 299).contains(http.statusCode)
        else {
            return nil
        }

        var capped = Data()
        capped.reserveCapacity(16_384)
        do {
            for try await byte in bytes {
                capped.append(byte)
                if capped.count >= 65_536 {
                    break
                }
            }
        } catch {
            if capped.isEmpty {
                return nil
            }
        }
        guard !capped.isEmpty,
              let html = String(data: capped, encoding: .utf8)
              ?? String(data: capped, encoding: .isoLatin1)
        else {
            return nil
        }

        let resolvedBase = response.url ?? siteURL
        return Self.extractBestIconURL(fromHTML: html, baseURL: resolvedBase)
    }

    /// Lightweight zero-dependency HTML `<link rel="...icon...">` extractor.
    static func extractBestIconURL(fromHTML html: String, baseURL: URL) -> URL? {
        guard let linkTagRegex, let attrRegex else { return nil }

        let headEndRange = html.range(of: "</head>", options: .caseInsensitive)
        let searchSlice = headEndRange.map { String(html[..<$0.upperBound]) } ?? html
        let nsSearch = searchSlice as NSString
        let fullRange = NSRange(location: 0, length: nsSearch.length)

        var bestURL: URL?
        var bestScore = -1

        for match in linkTagRegex.matches(in: searchSlice, range: fullRange) {
            let tag = nsSearch.substring(with: match.range)
            let nsTag = tag as NSString
            let tagRange = NSRange(location: 0, length: nsTag.length)

            var rel = ""
            var href = ""
            var sizes = ""
            var typeAttr = ""

            for attr in attrRegex.matches(in: tag, range: tagRange) {
                let key = nsTag.substring(with: attr.range(at: 1)).lowercased()
                let value: String = {
                    for group in 2 ... 4 {
                        let r = attr.range(at: group)
                        if r.location != NSNotFound {
                            return nsTag.substring(with: r)
                        }
                    }
                    return ""
                }()

                switch key {
                case "rel": rel = value.lowercased()
                case "href": href = value
                case "sizes": sizes = value.lowercased()
                case "type": typeAttr = value.lowercased()
                default: break
                }
            }

            let relTokens = Set(rel.split(whereSeparator: \.isWhitespace).map(String.init))
            let isRegularIcon = relTokens.contains("icon") && !relTokens.contains("mask-icon")
            let isAppleTouchIcon = !isRegularIcon && (
                relTokens.contains("apple-touch-icon") || relTokens.contains("apple-touch-icon-precomposed")
            )

            guard !href.isEmpty,
                  isRegularIcon || isAppleTouchIcon,
                  let resolved = URL(string: href, relativeTo: baseURL)?.absoluteURL,
                  let scheme = resolved.scheme?.lowercased(),
                  scheme == "http" || scheme == "https" || (scheme == "data" && resolved.absoluteString.lowercased().hasPrefix("data:image/"))
            else {
                continue
            }

            let ext = resolved.pathExtension.lowercased()
            let isSVG = ext == "svg"
                || typeAttr.contains("svg")
                || resolved.absoluteString.lowercased().hasPrefix("data:image/svg")

            let score: Int
            if isSVG {
                // Prefer raster icons over SVG; keep SVG as fallback when no raster icon is present.
                score = isRegularIcon ? 10 : 5
            } else {
                // Always prefer standard browser icons over apple-touch-icon (sites like Bilibili put video thumbnails in apple-touch-icon).
                let tierBase = isRegularIcon ? 1000 : 500
                let quality: Int
                if let xIdx = sizes.firstIndex(of: "x"),
                   let dim = Int(sizes[..<xIdx].filter(\.isNumber)),
                   dim > 0
                {
                    if dim >= 32, dim <= 128 {
                        quality = 200 + dim
                    } else if dim > 128 {
                        quality = 150 - min(dim - 128, 100)
                    } else {
                        quality = dim
                    }
                } else if ext == "png" || ext == "webp" {
                    quality = 70
                } else if ext == "ico" || ext == "jpg" || ext == "jpeg" {
                    quality = 60
                } else {
                    quality = 50
                }
                score = tierBase + quality
            }

            if score > bestScore {
                bestScore = score
                bestURL = resolved
            }
        }

        return bestURL
    }

    private func downloadImage(from url: URL, session fetchSession: URLSession) async -> FetchedPayload? {
        let data: Data
        let finalURL: URL
        if url.scheme?.lowercased() == "data" {
            guard let decoded = try? Data(contentsOf: url),
                  !decoded.isEmpty,
                  decoded.count <= 2 * 1024 * 1024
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
                  downloaded.count <= 2 * 1024 * 1024
            else {
                return nil
            }
            data = downloaded
            finalURL = response.url ?? url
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
        completion: @escaping (URL?, Bool) -> Void
    ) {
        let normalizedDomain = normalizeDomain(domain)
        stateLock.lock()
        let cachedSourceURL = sourceURLCache[normalizedDomain]
        stateLock.unlock()
        let wantsUpdatedDirectIcon = Self.isLikelyDirectIconURL(faviconURL) && cachedSourceURL != faviconURL

        if !wantsUpdatedDirectIcon, let cachedFavicon = cache.object(forKey: normalizedDomain as NSString) {
            let sourceURL = self.faviconURL(for: normalizedDomain)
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
                    self.markSavedFaviconOnDisk(filename: saveURL.lastPathComponent)
                    DispatchQueue.main.async { completion(sourceURL, true) }
                } catch {
                    DispatchQueue.main.async { completion(nil, false) }
                }
            }
            return
        }

        let task = deduplicatedFetchTask(
            for: normalizedDomain,
            pageURL: pageURL,
            preferredIconURL: faviconURL,
            isPrivate: isPrivate,
            socks5Port: socks5Port
        )
        Task(priority: .utility) {
            guard let payload = await task.value else {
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
                    self.markSavedFaviconOnDisk(filename: saveURL.lastPathComponent)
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
