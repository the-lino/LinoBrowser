import Foundation
import SwiftUI

struct InlineCompletion: Equatable, Sendable {
    let typedPrefix: String
    let suffix: String
    let targetURL: URL
    let title: String
    let faviconURL: URL?
    let faviconLocalFile: URL?
}

struct TabSearchCandidate: Sendable {
    let id: UUID
    let title: String
    let url: URL
    let faviconURL: URL?
    let faviconLocalFile: URL?
}

struct PinyinKeys: Sendable, Equatable {
    let full: String
    let initials: String

    var isEmpty: Bool { full.isEmpty && initials.isEmpty }
}

/// Fast zero-allocation UTF-8 substring check for already-lowercased ASCII needles.
/// Avoids Swift `String.contains`'s Unicode grapheme-cluster normalization overhead on 5,000-row scans.
@inline(__always)
func utf8BytesContains(_ haystack: String, needle: [UInt8]) -> Bool {
    let nCount = needle.count
    guard nCount > 0 else { return true }
    let first = needle[0]
    let found = haystack.utf8.withContiguousStorageIfAvailable { buf -> Bool in
        let hCount = buf.count
        guard hCount >= nCount else { return false }
        let limit = hCount - nCount
        var i = 0
        while i <= limit {
            if buf[i] == first {
                var j = 1
                while j < nCount && buf[i + j] == needle[j] {
                    j += 1
                }
                if j == nCount { return true }
            }
            i += 1
        }
        return false
    }
    if let found { return found }
    let hBytes = Array(haystack.utf8)
    let hCount = hBytes.count
    guard hCount >= nCount else { return false }
    let limit = hCount - nCount
    var i = 0
    while i <= limit {
        if hBytes[i] == first {
            var j = 1
            while j < nCount && hBytes[i + j] == needle[j] {
                j += 1
            }
            if j == nCount { return true }
        }
        i += 1
    }
    return false
}

@inline(__always)
func utf8BytesHasPrefix(_ haystack: String, prefix: [UInt8]) -> Bool {
    let pCount = prefix.count
    guard pCount > 0 else { return true }
    let found = haystack.utf8.withContiguousStorageIfAvailable { buf -> Bool in
        guard buf.count >= pCount else { return false }
        for i in 0..<pCount {
            if buf[i] != prefix[i] { return false }
        }
        return true
    }
    if let found { return found }
    var idx = 0
    for byte in haystack.utf8 {
        if byte != prefix[idx] { return false }
        idx += 1
        if idx == pCount { return true }
    }
    return false
}

enum PinyinSearchIndex {
    private static let cacheLock = NSLock()
    private static var cache: [String: PinyinKeys] = [:]
    private static let maxCacheEntries = 16_384

    static func containsHanCharacter(_ text: String) -> Bool {
        // Fast ASCII check before decoding UnicodeScalars.
        if text.isEmpty || text.utf8.allSatisfy({ $0 < 0x80 }) {
            return false
        }
        for scalar in text.unicodeScalars {
            let v = scalar.value
            if (v >= 0x4E00 && v <= 0x9FFF)
                || (v >= 0x3400 && v <= 0x4DBF)
                || (v >= 0xF900 && v <= 0xFAFF)
                || (v >= 0x20000 && v <= 0x2FA1F)
            {
                return true
            }
        }
        return false
    }

    static func isPureLowercaseASCIIAlpha(_ token: String) -> Bool {
        !token.isEmpty && token.utf8.allSatisfy { $0 >= 97 && $0 <= 122 }
    }

    static func keys(for text: String) -> PinyinKeys {
        // Fast path: skip ASCII and non-Han Unicode (em-dash, middot, emoji, etc.) without hitting ICU.
        if !containsHanCharacter(text) {
            return PinyinKeys(full: "", initials: "")
        }

        cacheLock.lock()
        if let cached = cache[text] {
            cacheLock.unlock()
            return cached
        }
        cacheLock.unlock()

        let result = computeKeysUncached(for: text)
        cacheLock.lock()
        if cache.count >= maxCacheEntries {
            cache.removeAll(keepingCapacity: true)
        }
        cache[text] = result
        cacheLock.unlock()
        return result
    }

    /// Warms a slice of Han titles in one lock pass (compute outside lock, insert batch under lock).
    static func prewarmBatch<S: Sequence>(_ titles: S) where S.Element == String {
        var missing: [String] = []
        cacheLock.lock()
        for title in titles where cache[title] == nil {
            missing.append(title)
        }
        cacheLock.unlock()
        guard !missing.isEmpty else { return }

        var computed: [(String, PinyinKeys)] = []
        computed.reserveCapacity(missing.count)
        for title in missing where containsHanCharacter(title) {
            computed.append((title, computeKeysUncached(for: title)))
        }
        guard !computed.isEmpty else { return }

        cacheLock.lock()
        if cache.count + computed.count >= maxCacheEntries {
            cache.removeAll(keepingCapacity: true)
        }
        for (title, keys) in computed {
            cache[title] = keys
        }
        cacheLock.unlock()
    }

    /// Runs a batch read closure directly against the underlying cache dictionary under a single
    /// lock acquisition — zero dictionary copy / COW overhead and zero per-item lock churn.
    static func withCacheRead<R>(_ body: ([String: PinyinKeys]) -> R) -> R {
        cacheLock.lock()
        defer { cacheLock.unlock() }
        return body(cache)
    }

    private static func computeKeysUncached(for text: String) -> PinyinKeys {
        let mutable = NSMutableString(string: text)
        CFStringTransform(mutable, nil, kCFStringTransformMandarinLatin, false)
        CFStringTransform(mutable, nil, kCFStringTransformStripDiacritics, false)
        let latin = (mutable as String).lowercased()

        var full = ""
        full.reserveCapacity(latin.count)
        var initials = ""
        initials.reserveCapacity(text.count)

        var inWord = false
        for scalar in latin.unicodeScalars {
            let isAlnum = (scalar.value >= 97 && scalar.value <= 122) || (scalar.value >= 48 && scalar.value <= 57)
            if isAlnum {
                let ch = Character(scalar)
                full.append(ch)
                if !inWord {
                    initials.append(ch)
                    inWord = true
                }
            } else {
                inWord = false
            }
        }

        return PinyinKeys(full: full, initials: initials)
    }

    static func matches(text: String, token: String) -> Bool {
        guard isPureLowercaseASCIIAlpha(token) else { return false }
        let k = keys(for: text)
        guard !k.isEmpty else { return false }
        let needle = Array(token.utf8)
        return utf8BytesContains(k.initials, needle: needle) || utf8BytesContains(k.full, needle: needle)
    }

    @inline(__always)
    static func matchesKeys(_ k: PinyinKeys, needle: [UInt8]) -> Bool {
        guard !k.isEmpty else { return false }
        return utf8BytesContains(k.initials, needle: needle) || utf8BytesContains(k.full, needle: needle)
    }

    static func score(text: String, token: String) -> Double {
        guard isPureLowercaseASCIIAlpha(token) else { return 0 }
        let k = keys(for: text)
        guard !k.isEmpty else { return 0 }
        let needle = Array(token.utf8)
        return scoreKeys(k, token: token, needle: needle)
    }

    @inline(__always)
    static func scoreKeys(_ k: PinyinKeys, token: String, needle: [UInt8]) -> Double {
        guard !k.isEmpty else { return 0 }
        if k.initials == token { return 145 }
        if utf8BytesHasPrefix(k.initials, prefix: needle) { return 130 }
        if utf8BytesHasPrefix(k.full, prefix: needle) { return 115 }
        if utf8BytesContains(k.initials, needle: needle) { return 80 }
        if utf8BytesContains(k.full, needle: needle) { return 65 }
        return 0
    }
}

enum LauncherSuggestionRanker {
    private static let trackingQueryParams: Set<String> = [
        "fbclid", "gclid", "mc_cid", "mc_eid", "ref", "spm", "source",
        "client", "rls", "ie", "oe", "opi", "ved", "ei", "sa", "rct", "usg", "uact", "sca_esv"
    ]

    // MARK: - URL Normalization & Display

    static func strippedHost(for url: URL) -> String {
        guard let host = url.host?.lowercased(), !host.isEmpty else { return "" }
        if host.hasPrefix("www.") {
            return String(host.dropFirst(4))
        }
        return host
    }

    static func displayURL(for url: URL) -> String {
        let host = strippedHost(for: url)
        guard !host.isEmpty else { return url.absoluteString }

        var result = host
        if let port = url.port {
            result += ":\(port)"
        }

        let path = url.path
        if !path.isEmpty, path != "/" {
            let trimmedPath = path.hasSuffix("/") ? String(path.dropLast()) : path
            result += trimmedPath
        }

        if let query = url.query, !query.isEmpty {
            if let components = URLComponents(url: url, resolvingAgainstBaseURL: false),
               let items = components.queryItems, !items.isEmpty
            {
                let kept = items.filter { item in
                    let name = item.name.lowercased()
                    return !name.hasPrefix("utm_") && !trackingQueryParams.contains(name)
                }
                if !kept.isEmpty {
                    let rendered = kept
                        .map { item in
                            if let value = item.value, !value.isEmpty {
                                return "\(item.name)=\(value)"
                            }
                            return item.name
                        }
                        .joined(separator: "&")
                    if rendered.count <= 60 {
                        result += "?\(rendered)"
                    } else {
                        result += "?\(rendered.prefix(57))..."
                    }
                }
            } else if query.count <= 60 {
                result += "?\(query)"
            }
        }
        return result
    }

    static func canonicalURLKey(for url: URL) -> String {
        let host = strippedHost(for: url)
        guard !host.isEmpty else { return url.absoluteString.lowercased() }

        var key = host
        if let port = url.port {
            key += ":\(port)"
        }

        let path = url.path.lowercased()
        if !path.isEmpty, path != "/" {
            let trimmedPath = path.hasSuffix("/") ? String(path.dropLast()) : path
            key += trimmedPath
        }

        if let query = url.query, !query.isEmpty,
           let components = URLComponents(url: url, resolvingAgainstBaseURL: false),
           let queryItems = components.queryItems, !queryItems.isEmpty
        {
            let kept = queryItems
                .filter { item in
                    let name = item.name.lowercased()
                    return !name.hasPrefix("utm_") && !trackingQueryParams.contains(name)
                }
                .sorted { $0.name < $1.name }
                .map { "\($0.name.lowercased())=\(($0.value ?? "").lowercased())" }
            if !kept.isEmpty {
                key += "?" + kept.joined(separator: "&")
            }
        }
        return key
    }

    static func normalizedTitleKey(for title: String) -> String {
        title
            .trimmingCharacters(in: .whitespacesAndNewlines)
            .lowercased()
            .split(whereSeparator: \.isWhitespace)
            .joined(separator: " ")
    }

    static func tokens(from query: String) -> [String] {
        query
            .trimmingCharacters(in: .whitespacesAndNewlines)
            .lowercased()
            .split(whereSeparator: \.isWhitespace)
            .map(String.init)
    }

    // MARK: - History Multi-Token Matching, Frecency & Deduplication

    static func matchHistory(_ items: [HistoryMatch], query: String) -> [HistoryMatch] {
        let queryTokens = tokens(from: query)
        guard !queryTokens.isEmpty else { return items }

        var matched: [HistoryMatch] = []
        matched.reserveCapacity(min(items.count, 64))

        if queryTokens.count == 1 {
            let token = queryTokens[0]
            let isASCII = token.utf8.allSatisfy { $0 < 0x80 }
            let needle = isASCII ? Array(token.utf8) : []
            let allowPinyin = isASCII && PinyinSearchIndex.isPureLowercaseASCIIAlpha(token)
            var coldHanItems: [HistoryMatch] = []

            PinyinSearchIndex.withCacheRead { pinyinCache in
                for (index, item) in items.enumerated() {
                    if index & 0x7F == 0, Task.isCancelled {
                        matched.removeAll()
                        coldHanItems.removeAll()
                        return
                    }
                    if item.isRedirectOrJunk {
                        continue
                    }
                    if isASCII {
                        if utf8BytesContains(item.searchableURL, needle: needle)
                            || utf8BytesContains(item.searchableTitle, needle: needle)
                        {
                            matched.append(item)
                        } else if allowPinyin, item.hasHanTitle {
                            if let cached = pinyinCache[item.title] {
                                if PinyinSearchIndex.matchesKeys(cached, needle: needle) {
                                    matched.append(item)
                                }
                            } else {
                                coldHanItems.append(item)
                            }
                        }
                    } else {
                        if item.searchableURL.contains(token) || item.searchableTitle.contains(token) {
                            matched.append(item)
                        }
                    }
                }
            }
            if !coldHanItems.isEmpty, !Task.isCancelled {
                PinyinSearchIndex.prewarmBatch(coldHanItems.map(\.title))
                PinyinSearchIndex.withCacheRead { pinyinCache in
                    for item in coldHanItems {
                        if let k = pinyinCache[item.title], PinyinSearchIndex.matchesKeys(k, needle: needle) {
                            matched.append(item)
                        }
                    }
                }
            }
            return matched
        }

        let tokenMeta = queryTokens.map { token -> (token: String, isASCII: Bool, needle: [UInt8], allowPinyin: Bool) in
            let isASCII = token.utf8.allSatisfy { $0 < 0x80 }
            return (
                token,
                isASCII,
                isASCII ? Array(token.utf8) : [],
                isASCII && PinyinSearchIndex.isPureLowercaseASCIIAlpha(token)
            )
        }
        var coldMultiHanItems: [HistoryMatch] = []
        PinyinSearchIndex.withCacheRead { pinyinCache in
            for (index, item) in items.enumerated() {
                if index & 0x7F == 0, Task.isCancelled {
                    matched.removeAll()
                    coldMultiHanItems.removeAll()
                    return
                }
                if item.isRedirectOrJunk {
                    continue
                }
                var allMatch = true
                var needsColdPinyin = false
                for meta in tokenMeta {
                    let hit: Bool
                    if meta.isASCII {
                        if utf8BytesContains(item.searchableURL, needle: meta.needle)
                            || utf8BytesContains(item.searchableTitle, needle: meta.needle)
                        {
                            hit = true
                        } else if meta.allowPinyin, item.hasHanTitle {
                            if let k = pinyinCache[item.title] {
                                hit = PinyinSearchIndex.matchesKeys(k, needle: meta.needle)
                            } else {
                                needsColdPinyin = true
                                hit = true
                            }
                        } else {
                            hit = false
                        }
                    } else {
                        hit = item.searchableURL.contains(meta.token) || item.searchableTitle.contains(meta.token)
                    }
                    if !hit {
                        allMatch = false
                        break
                    }
                }
                if allMatch {
                    if needsColdPinyin {
                        coldMultiHanItems.append(item)
                    } else {
                        matched.append(item)
                    }
                }
            }
        }
        if !coldMultiHanItems.isEmpty, !Task.isCancelled {
            PinyinSearchIndex.prewarmBatch(coldMultiHanItems.map(\.title))
            PinyinSearchIndex.withCacheRead { pinyinCache in
                for item in coldMultiHanItems {
                    var allMatch = true
                    for meta in tokenMeta {
                        let hit: Bool
                        if meta.isASCII {
                            hit = utf8BytesContains(item.searchableURL, needle: meta.needle)
                                || utf8BytesContains(item.searchableTitle, needle: meta.needle)
                                || (meta.allowPinyin && item.hasHanTitle && (pinyinCache[item.title].map { PinyinSearchIndex.matchesKeys($0, needle: meta.needle) } ?? false))
                        } else {
                            hit = item.searchableURL.contains(meta.token) || item.searchableTitle.contains(meta.token)
                        }
                        if !hit {
                            allMatch = false
                            break
                        }
                    }
                    if allMatch {
                        matched.append(item)
                    }
                }
            }
        }
        return matched
    }

    /// Filters redirect wrappers and transient auth/tracker URLs that Chrome/Firefox never surface as suggestions.
    static func isRedirectOrJunkURL(host: String, path: String, searchableURL: String) -> Bool {
        guard !host.isEmpty else { return false }
        if (host.hasPrefix("google.") || host.hasSuffix(".google.com")),
           (path == "/url" || path == "/aclk" || path.hasPrefix("/amp/"))
        {
            return true
        }
        if host == "t.co" || host == "l.facebook.com" || host == "lm.facebook.com"
            || host == "link.zhihu.com" || host == "out.reddit.com"
        {
            return true
        }
        if (path == "/redirect" || path == "/redir" || path == "/out" || path == "/jump"),
           searchableURL.contains("url=") || searchableURL.contains("target=") || searchableURL.contains("to=")
        {
            return true
        }
        if path.contains("/oauth/callback") || path.contains("/auth/callback") || path.contains("/sso/callback") {
            return true
        }
        return false
    }

    static func isSearchResultsPage(host: String, path: String, searchableURL: String) -> Bool {
        guard !host.isEmpty else { return false }
        if path == "/search" || path.hasPrefix("/search/") {
            if host.hasPrefix("google.") || host.hasSuffix(".google.com")
                || host == "bing.com" || host.hasSuffix(".bing.com")
                || host == "kagi.com" || host == "ecosia.org"
                || host == "search.yahoo.com" || host.hasPrefix("yandex.")
            {
                return true
            }
        }
        if (host == "baidu.com" || host.hasSuffix(".baidu.com")), path == "/s" {
            return true
        }
        if host == "duckduckgo.com", searchableURL.contains("?q=") || searchableURL.contains("&q=") {
            return true
        }
        return false
    }

    static func scoreTabSearch(
        title: String,
        url: URL,
        lastAccessedAt: Date?,
        query: String,
        now: Date = Date()
    ) -> Double? {
        let queryTokens = tokens(from: query)
        guard !queryTokens.isEmpty else { return nil }

        let lowerTitle = title.lowercased()
        let host = strippedHost(for: url)
        let path = url.path.lowercased()
        let lowerURL = url.absoluteString.lowercased()
        let isRoot = (path.isEmpty || path == "/") && (url.query ?? "").isEmpty

        var score = 0.0
        var anyHostMatch = false
        for token in queryTokens {
            var hostScore = 0.0
            if host == token || host.hasPrefix(token + ".") {
                hostScore = 700
                anyHostMatch = true
            } else if host.hasPrefix(token) {
                hostScore = 520
                anyHostMatch = true
            } else if (host + path).hasPrefix(token) {
                hostScore = 460
                anyHostMatch = true
            } else if host.contains(token) {
                hostScore = 240
                anyHostMatch = true
            } else if path.contains(token) || lowerURL.contains(token) {
                hostScore = 90
            }

            var titleScore = 0.0
            if lowerTitle == token {
                titleScore = 650
            } else if lowerTitle.hasPrefix(token) {
                titleScore = 420
            } else if containsWordPrefix(lowerTitle, token: token) {
                titleScore = 280
            } else if lowerTitle.contains(token) {
                titleScore = 180
            } else {
                let pinyinScore = PinyinSearchIndex.score(text: title, token: token)
                if pinyinScore > 0 {
                    titleScore = pinyinScore * 2.2
                }
            }

            let primary = max(hostScore, titleScore)
            guard primary > 0 else { return nil }
            let secondary = min(hostScore, titleScore)
            score += primary + secondary * 0.25
        }

        if isRoot, anyHostMatch {
            score += 45
        }

        let age = max(0, now.timeIntervalSince(lastAccessedAt ?? .distantPast))
        if age < 3600 {
            score += 90
        } else if age < 86400 {
            score += 60
        } else if age < 86400 * 7 {
            score += 35
        } else if age < 86400 * 30 {
            score += 15
        }
        return score
    }

    static func scoreHistory(
        _ item: HistoryMatch,
        tokens queryTokens: [String],
        fullQuery: String,
        now: Date = Date()
    ) -> Double {
        scoreHistoryInternal(item, tokens: queryTokens, fullQuery: fullQuery, now: now, pinyinCache: nil)
    }

    private static func scoreHistoryInternal(
        _ item: HistoryMatch,
        tokens queryTokens: [String],
        fullQuery: String,
        now: Date,
        pinyinCache: [String: PinyinKeys]?
    ) -> Double {
        let host = item.normalizedHost
        let path = item.normalizedPath
        let isRoot = item.isRootURL
        let isSERP = item.isSearchResultsPage
        let hasQuery = item.hasQuery
        var score = 0.0
        var hostMatched = false

        if queryTokens.count == 1, let token = queryTokens.first {
            let isASCII = token.utf8.allSatisfy { $0 < 0x80 }
            let needle = isASCII ? Array(token.utf8) : []

            if !isSERP {
                if host == token || (isASCII ? (utf8BytesHasPrefix(host, prefix: needle) && host.utf8.dropFirst(needle.count).first == 46) : host.hasPrefix(token + ".")) {
                    score += hasQuery ? 260 : 700
                    hostMatched = true
                } else if isASCII ? utf8BytesHasPrefix(host, prefix: needle) : host.hasPrefix(token) {
                    score += hasQuery ? 200 : 500
                    hostMatched = true
                } else if (host + path).hasPrefix(token) {
                    score += hasQuery ? 180 : 450
                    hostMatched = true
                } else if host.contains("." + token + ".") {
                    score += 360
                    hostMatched = true
                } else if isASCII ? utf8BytesContains(host, needle: needle) : host.contains(token) {
                    score += 180
                    hostMatched = true
                }
            }

            if isASCII ? utf8BytesHasPrefix(item.searchableTitle, prefix: needle) : item.searchableTitle.hasPrefix(token) {
                score += 150
            } else if containsWordPrefix(item.searchableTitle, token: token) {
                score += 110
            } else if isASCII ? utf8BytesContains(item.searchableTitle, needle: needle) : item.searchableTitle.contains(token) {
                score += 55
            } else if item.hasHanTitle, isASCII, PinyinSearchIndex.isPureLowercaseASCIIAlpha(token) {
                if let cached = pinyinCache?[item.title] {
                    score += PinyinSearchIndex.scoreKeys(cached, token: token, needle: needle)
                } else if pinyinCache == nil {
                    score += PinyinSearchIndex.score(text: item.title, token: token)
                }
            }

            if !hostMatched, isASCII ? utf8BytesContains(item.searchableURL, needle: needle) : item.searchableURL.contains(token) {
                score += isSERP ? 15 : 45
            }
        } else {
            var allInTitle = true
            var allInURL = true
            for token in queryTokens {
                let isASCII = token.utf8.allSatisfy { $0 < 0x80 }
                let needle = isASCII ? Array(token.utf8) : []
                if !isSERP, isASCII ? utf8BytesHasPrefix(host, prefix: needle) : host.hasPrefix(token) {
                    score += 130
                    hostMatched = true
                } else if !isSERP, isASCII ? utf8BytesContains(host, needle: needle) : host.contains(token) {
                    score += 75
                    hostMatched = true
                } else if isASCII ? utf8BytesContains(item.searchableURL, needle: needle) : item.searchableURL.contains(token) {
                    score += isSERP ? 15 : 40
                } else {
                    allInURL = false
                }

                if (isASCII ? utf8BytesHasPrefix(item.searchableTitle, prefix: needle) : item.searchableTitle.hasPrefix(token))
                    || containsWordPrefix(item.searchableTitle, token: token)
                {
                    score += 90
                } else if isASCII ? utf8BytesContains(item.searchableTitle, needle: needle) : item.searchableTitle.contains(token) {
                    score += 45
                } else if item.hasHanTitle, isASCII, PinyinSearchIndex.isPureLowercaseASCIIAlpha(token) {
                    let pinyin: Double
                    if let cached = pinyinCache?[item.title] {
                        pinyin = PinyinSearchIndex.scoreKeys(cached, token: token, needle: needle)
                    } else if pinyinCache == nil {
                        pinyin = PinyinSearchIndex.score(text: item.title, token: token)
                    } else {
                        pinyin = 0
                    }
                    if pinyin > 0 {
                        score += pinyin * 0.7
                    } else {
                        allInTitle = false
                    }
                } else {
                    allInTitle = false
                }
            }
            if allInTitle { score += 60 }
            if allInURL, !isSERP { score += 50 }
        }

        if isRoot {
            score += hostMatched ? 220 : 70
        } else if isSERP {
            score -= 180
        } else {
            // Chrome ScoredHistoryMatch heuristic: penalize long query-string URLs so clean app/origin pages win.
            if hasQuery {
                score -= 95
                if item.urlString.count > 100 {
                    score -= 75
                }
            } else if item.urlString.count > 120 {
                score -= 40
            }
        }

        // Firefox-style frecency: visit frequency weighted by recency decay.
        let age = max(0, now.timeIntervalSince(item.lastAccessedAt))
        let recencyWeight: Double
        if age < 3600 {
            recencyWeight = 1.4
            score += 120
        } else if age < 86400 * 4 {
            recencyWeight = 1.15
            score += 90
        } else if age < 86400 * 14 {
            recencyWeight = 0.85
            score += 55
        } else if age < 86400 * 31 {
            recencyWeight = 0.6
            score += 25
        } else {
            recencyWeight = 0.35
            score += 5
        }
        score += log2(Double(max(1, item.visitCount)) + 1.0) * 60.0 * recencyWeight

        return score
    }

    static func rankAndDeduplicateHistory(
        _ items: [HistoryMatch],
        query: String,
        limit: Int,
        maxSubpagesPerHost: Int = 2,
        now: Date = Date()
    ) -> [HistoryMatch] {
        guard limit > 0, !items.isEmpty else { return [] }

        let queryTokens = tokens(from: query)
        let fullQuery = query.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        let needsPinyin = queryTokens.contains { PinyinSearchIndex.isPureLowercaseASCIIAlpha($0) }
        if needsPinyin {
            let hanTitles = items.compactMap { $0.hasHanTitle ? $0.title : nil }
            if !hanTitles.isEmpty {
                PinyinSearchIndex.prewarmBatch(hanTitles)
            }
        }
        let scores: [Double] = PinyinSearchIndex.withCacheRead { pinyinCache in
            items.map {
                scoreHistoryInternal($0, tokens: queryTokens, fullQuery: fullQuery, now: now, pinyinCache: pinyinCache)
            }
        }
        // Sort indices, not HistoryMatch copies (many String/URL fields => heavy retain/release during sort).
        let order = items.indices.sorted { lhs, rhs in
            if scores[lhs] != scores[rhs] {
                return scores[lhs] > scores[rhs]
            }
            return items[lhs].lastAccessedAt > items[rhs].lastAccessedAt
        }

        var result: [HistoryMatch] = []
        result.reserveCapacity(min(limit, items.count))
        var seenCanonicalURLs = Set<String>()
        var seenHostTitles = Set<String>()
        var subpagesByHost: [String: Int] = [:]

        for index in order {
            let item = items[index]
            if item.isRedirectOrJunk {
                continue
            }
            let host = item.normalizedHost
            let countsAsSubpage = !host.isEmpty && !item.isRootURL
            // Cheap cap check first so capped hosts skip the URLComponents-based canonical key.
            if countsAsSubpage, subpagesByHost[host, default: 0] >= maxSubpagesPerHost { continue }

            let canonical: String
            if !item.hasQuery, !host.isEmpty, item.url.port == nil {
                let p = item.normalizedPath
                if p.isEmpty || p == "/" {
                    canonical = host
                } else {
                    canonical = p.hasSuffix("/") ? host + String(p.dropLast()) : host + p
                }
            } else {
                canonical = canonicalURLKey(for: item.url)
            }
            guard seenCanonicalURLs.insert(canonical).inserted else { continue }

            let titleKey = normalizedTitleKey(for: item.title)
            if !host.isEmpty, !titleKey.isEmpty {
                let hostTitleKey = "\(host)|\(titleKey)"
                guard seenHostTitles.insert(hostTitleKey).inserted else { continue }
            }

            if countsAsSubpage {
                subpagesByHost[host, default: 0] += 1
            }

            result.append(item)
            if result.count >= limit {
                break
            }
        }

        return result
    }

    // MARK: - Top Hit & Inline Autocomplete

    static func findInlineCompletion(
        for rawQuery: String,
        tabs: [TabSearchCandidate],
        histories: [HistoryMatch]
    ) -> InlineCompletion? {
        // Inline autocomplete only triggers on non-empty single-token input without leading/trailing whitespace.
        guard !rawQuery.isEmpty,
              !rawQuery.contains(where: \.isWhitespace)
        else { return nil }

        let lowerQuery = rawQuery.lowercased()
        if lowerQuery.hasPrefix("http://") || lowerQuery.hasPrefix("https://") {
            return nil
        }

        let isSingleChar = lowerQuery.count == 1

        // Case 1: Path-level prefix completion (e.g. "linux.do/t" -> "linux.do/t/topic/...")
        if lowerQuery.contains("/") {
            for tab in tabs {
                let displayed = displayURL(for: tab.url)
                if displayed.lowercased().hasPrefix(lowerQuery), displayed.count > rawQuery.count {
                    let suffix = String(displayed.dropFirst(rawQuery.count))
                    return InlineCompletion(
                        typedPrefix: rawQuery,
                        suffix: suffix,
                        targetURL: tab.url,
                        title: tab.title.isEmpty ? displayed : tab.title,
                        faviconURL: tab.faviconURL,
                        faviconLocalFile: tab.faviconLocalFile
                    )
                }
            }
            for history in histories {
                let displayed = displayURL(for: history.url)
                if displayed.lowercased().hasPrefix(lowerQuery), displayed.count > rawQuery.count {
                    let suffix = String(displayed.dropFirst(rawQuery.count))
                    return InlineCompletion(
                        typedPrefix: rawQuery,
                        suffix: suffix,
                        targetURL: history.url,
                        title: history.title.isEmpty ? displayed : history.title,
                        faviconURL: history.faviconURL,
                        faviconLocalFile: history.faviconLocalFile
                    )
                }
            }
            return nil
        }

        // Case 2: Host-prefix completion (e.g. "linux" -> "linux.do/")
        // Prefer root origin URL of the best matching host.
        if let match = bestHostPrefixMatch(lowerQuery: lowerQuery, rawQuery: rawQuery, isSingleChar: isSingleChar, tabs: tabs, histories: histories) {
            return match
        }

        return nil
    }

    private static func bestHostPrefixMatch(
        lowerQuery: String,
        rawQuery: String,
        isSingleChar: Bool,
        tabs: [TabSearchCandidate],
        histories: [HistoryMatch]
    ) -> InlineCompletion? {
        func makeTabCompletion(_ tab: TabSearchCandidate, host: String) -> InlineCompletion {
            let rootURL = rootURLForHost(from: tab.url)
            let rootHistory = histories.first { canonicalURLKey(for: $0.url) == canonicalURLKey(for: rootURL) }
            let suffix = String(host.dropFirst(lowerQuery.count)) + "/"
            let isTabRoot = (tab.url.path.isEmpty || tab.url.path == "/") && (tab.url.query ?? "").isEmpty
            return InlineCompletion(
                typedPrefix: rawQuery,
                suffix: suffix,
                targetURL: isTabRoot ? tab.url : rootURL,
                title: isTabRoot ? (tab.title.isEmpty ? host : tab.title) : (rootHistory?.title ?? host),
                faviconURL: rootHistory?.faviconURL ?? tab.faviconURL,
                faviconLocalFile: rootHistory?.faviconLocalFile ?? tab.faviconLocalFile
            )
        }

        func makeHistoryCompletion(_ history: HistoryMatch, host: String) -> InlineCompletion {
            let rootURL = rootURLForHost(from: history.url)
            let rootKey = canonicalURLKey(for: rootURL)
            let rootHistory = histories.first { canonicalURLKey(for: $0.url) == rootKey }
            let suffix = String(host.dropFirst(lowerQuery.count)) + "/"
            let target = rootHistory?.url ?? rootURL
            let title = rootHistory?.title.isEmpty == false ? rootHistory!.title : host
            return InlineCompletion(
                typedPrefix: rawQuery,
                suffix: suffix,
                targetURL: target,
                title: title,
                faviconURL: rootHistory?.faviconURL ?? history.faviconURL,
                faviconLocalFile: rootHistory?.faviconLocalFile ?? history.faviconLocalFile
            )
        }

        let exactDotPrefix = lowerQuery + "."

        // Pass 1: exact domain label match (e.g. "google" -> "google.com") in tabs, then history
        for tab in tabs {
            let host = strippedHost(for: tab.url)
            if host.hasPrefix(exactDotPrefix) {
                return makeTabCompletion(tab, host: host)
            }
        }
        for history in histories {
            if isSingleChar, history.visitCount < 5 { continue }
            if isRedirectOrJunkURL(host: history.normalizedHost, path: history.normalizedPath, searchableURL: history.searchableURL) {
                continue
            }
            let host = strippedHost(for: history.url)
            if host.hasPrefix(exactDotPrefix) {
                return makeHistoryCompletion(history, host: host)
            }
        }

        // Pass 2: general host prefix match in tabs, then ranked history
        for tab in tabs {
            let host = strippedHost(for: tab.url)
            guard !host.isEmpty, host.hasPrefix(lowerQuery), host.count > lowerQuery.count else { continue }
            return makeTabCompletion(tab, host: host)
        }

        for history in histories {
            if isSingleChar, history.visitCount < 5 { continue }
            if isRedirectOrJunkURL(host: history.normalizedHost, path: history.normalizedPath, searchableURL: history.searchableURL) {
                continue
            }
            let host = strippedHost(for: history.url)
            guard !host.isEmpty, host.hasPrefix(lowerQuery), host.count > lowerQuery.count else { continue }
            return makeHistoryCompletion(history, host: host)
        }

        return nil
    }

    private static func rootURLForHost(from url: URL) -> URL {
        var components = URLComponents()
        components.scheme = url.scheme ?? "https"
        components.host = url.host
        components.port = url.port
        components.path = "/"
        return components.url ?? url
    }

    // MARK: - Remote Suggestion Deduplication & Ordering Mode

    static func filterRemoteSuggestions(
        _ remoteSuggestions: [String],
        excludingQuery query: String,
        existingTitles: Set<String> = [],
        limit: Int
    ) -> [String] {
        guard limit > 0 else { return [] }
        let normalizedQuery = query.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        var seen = Set(existingTitles.map { $0.trimmingCharacters(in: .whitespacesAndNewlines).lowercased() })
        if !normalizedQuery.isEmpty {
            seen.insert(normalizedQuery)
        }

        var filtered: [String] = []
        filtered.reserveCapacity(min(limit, remoteSuggestions.count))
        for suggestion in remoteSuggestions {
            let trimmed = suggestion.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !trimmed.isEmpty else { continue }
            let lower = trimmed.lowercased()
            guard seen.insert(lower).inserted else { continue }
            filtered.append(trimmed)
            if filtered.count >= limit {
                break
            }
        }
        return filtered
    }

    static func isURLOrHostLikeQuery(_ query: String, hasInlineCompletion: Bool) -> Bool {
        if hasInlineCompletion { return true }
        let trimmed = query.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty, !trimmed.contains(where: \.isWhitespace) else { return false }
        if isValidURL(trimmed) { return true }
        return trimmed.contains(".") && !trimmed.hasSuffix(".")
    }

    // MARK: - Unified Omnibox Relevance & Blending (Chrome / Firefox / Edge Style)

    enum BlendedKind: Int, Sendable {
        case bookmark = 0
        case openTab = 1
        case remoteSearch = 2
        case history = 3
    }

    struct BlendedItem<Payload> {
        let kind: BlendedKind
        let score: Double
        let canonicalURLKey: String?
        let payload: Payload
    }

    static func unifiedRemoteSearchScore(rank: Int, isNavigationIntent: Bool) -> Double {
        let base = isNavigationIntent ? 960.0 : 1080.0
        let step = 85.0
        return max(520.0, base - Double(rank) * step)
    }

    static func unifiedTabScore(
        rawScore: Double,
        tokenCount: Int,
        isBookmark: Bool,
        isFavorite: Bool,
        isNavigationIntent: Bool
    ) -> Double {
        let perToken = rawScore / Double(max(1, tokenCount))
        var unified = 560.0 + min(max(perToken, 0), 850.0) * 0.66
        if isBookmark {
            unified += isFavorite ? 80.0 : 55.0
        } else {
            unified += 35.0
        }
        if isNavigationIntent {
            unified += 40.0
        }
        return unified
    }

    static func unifiedHistoryScore(
        _ item: HistoryMatch,
        tokens queryTokens: [String],
        fullQuery: String,
        isNavigationIntent: Bool,
        now: Date = Date()
    ) -> Double {
        let raw = scoreHistory(item, tokens: queryTokens, fullQuery: fullQuery, now: now)
        if !item.isRootURL && isSearchResultsPage(
            host: item.normalizedHost,
            path: item.normalizedPath,
            searchableURL: item.searchableURL
        ) {
            return min(450.0, 260.0 + max(raw, 0) * 0.3)
        }
        var unified = 420.0 + min(max(raw, 0), 1200.0) * 0.56
        unified += isNavigationIntent ? 95.0 : -40.0
        return unified
    }

    /// Interleaves bookmarks, open tabs, history, and remote search suggestions by unified relevance
    /// while enforcing per-provider diversity caps and canonical URL deduplication.
    static func blendCandidates<Payload>(
        _ candidates: [BlendedItem<Payload>],
        initialSeenURLKeys: Set<String> = [],
        maxTotal: Int,
        maxBookmarks: Int = 3,
        maxOpenTabs: Int = 2,
        maxHistory: Int = 3,
        maxRemoteSearch: Int = 4
    ) -> [Payload] {
        guard maxTotal > 0, !candidates.isEmpty else { return [] }

        let sortedIndices = candidates.indices.sorted { lhs, rhs in
            let a = candidates[lhs]
            let b = candidates[rhs]
            if a.score != b.score {
                return a.score > b.score
            }
            if a.kind != b.kind {
                return a.kind.rawValue < b.kind.rawValue
            }
            return lhs < rhs
        }

        var seenURLs = initialSeenURLKeys
        var bookmarkCount = 0
        var openTabCount = 0
        var historyCount = 0
        var remoteCount = 0
        var result: [Payload] = []
        result.reserveCapacity(min(maxTotal, candidates.count))

        for idx in sortedIndices {
            let candidate = candidates[idx]
            switch candidate.kind {
            case .bookmark:
                guard bookmarkCount < maxBookmarks else { continue }
            case .openTab:
                guard openTabCount < maxOpenTabs else { continue }
            case .history:
                guard historyCount < maxHistory else { continue }
            case .remoteSearch:
                guard remoteCount < maxRemoteSearch else { continue }
            }

            if let urlKey = candidate.canonicalURLKey, !seenURLs.insert(urlKey).inserted {
                continue
            }

            switch candidate.kind {
            case .bookmark: bookmarkCount += 1
            case .openTab: openTabCount += 1
            case .history: historyCount += 1
            case .remoteSearch: remoteCount += 1
            }

            result.append(candidate.payload)
            if result.count >= maxTotal {
                break
            }
        }
        return result
    }

    static func highlightedAttributedString(
        _ text: String,
        tokens queryTokens: [String],
        fontSize: CGFloat,
        baseWeight: Font.Weight,
        highlightWeight: Font.Weight,
        highlightColor: Color? = nil
    ) -> AttributedString {
        var attributed = AttributedString(text)
        attributed.font = .system(size: fontSize, weight: baseWeight)
        guard !queryTokens.isEmpty else { return attributed }

        for token in queryTokens where !token.isEmpty {
            var searchStart = text.startIndex
            while searchStart < text.endIndex,
                  let range = text.range(
                      of: token,
                      options: [.caseInsensitive, .diacriticInsensitive],
                      range: searchStart ..< text.endIndex
                  )
            {
                if let attrRange = Range(range, in: attributed) {
                    attributed[attrRange].font = .system(size: fontSize, weight: highlightWeight)
                    if let highlightColor {
                        attributed[attrRange].foregroundColor = highlightColor
                    }
                }
                searchStart = range.upperBound
            }
        }
        return attributed
    }

    private static let wordSeparators: Set<Character> = [" ", "-", "_", "/", ".", ":", "·", "|", "—", "【", "["]

    // Hot path: runs per history item per keystroke; one scan beats building 11 separator+token needles.
    private static func containsWordPrefix(_ text: String, token: String) -> Bool {
        var searchStart = text.startIndex
        while let range = text.range(of: token, range: searchStart..<text.endIndex) {
            if range.lowerBound > text.startIndex,
               wordSeparators.contains(text[text.index(before: range.lowerBound)])
            {
                return true
            }
            searchStart = text.index(after: range.lowerBound)
        }
        return false
    }
}
