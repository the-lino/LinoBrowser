import Foundation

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

private final class PinyinCacheBox: NSObject {
    let keys: PinyinKeys
    init(_ keys: PinyinKeys) { self.keys = keys }
}

enum PinyinSearchIndex {
    private static let cache: NSCache<NSString, PinyinCacheBox> = {
        let c = NSCache<NSString, PinyinCacheBox>()
        c.countLimit = 4096
        return c
    }()

    static func keys(for text: String) -> PinyinKeys {
        // Fast path: pure ASCII strings have no Chinese/diacritic characters to transform.
        if text.isEmpty || text.utf8.allSatisfy({ $0 < 0x80 }) {
            return PinyinKeys(full: "", initials: "")
        }

        let cacheKey = text as NSString
        if let cached = cache.object(forKey: cacheKey) {
            return cached.keys
        }

        let mutable = NSMutableString(string: text)
        CFStringTransform(mutable, nil, kCFStringTransformToLatin, false)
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

        let result = PinyinKeys(full: full, initials: initials)
        cache.setObject(PinyinCacheBox(result), forKey: cacheKey)
        return result
    }

    static func matches(text: String, token: String) -> Bool {
        guard !token.isEmpty, token.utf8.allSatisfy({ $0 < 0x80 }) else { return false }
        let k = keys(for: text)
        guard !k.isEmpty else { return false }
        return k.initials.contains(token) || k.full.contains(token)
    }

    static func score(text: String, token: String) -> Double {
        guard !token.isEmpty, token.utf8.allSatisfy({ $0 < 0x80 }) else { return 0 }
        let k = keys(for: text)
        guard !k.isEmpty else { return 0 }
        if k.initials == token { return 145 }
        if k.initials.hasPrefix(token) { return 130 }
        if k.full.hasPrefix(token) { return 115 }
        if k.initials.contains(token) { return 80 }
        if k.full.contains(token) { return 65 }
        return 0
    }
}

enum LauncherSuggestionRanker {
    private static let trackingQueryParams: Set<String> = [
        "fbclid", "gclid", "mc_cid", "mc_eid", "ref", "spm", "source"
    ]

    private static let pinyinCacheLock = NSLock()
    private static var pinyinCache: [String: (initials: String, full: String)] = [:]
    private static let maxPinyinCacheEntries = 4096

    // MARK: - Pinyin Indexing (CJK titles)

    static func containsCJK(_ text: String) -> Bool {
        for scalar in text.unicodeScalars {
            let v = scalar.value
            if (0x4E00 ... 0x9FFF).contains(v)
                || (0x3400 ... 0x4DBF).contains(v)
                || (0x20000 ... 0x2A6DF).contains(v)
                || (0xF900 ... 0xFAFF).contains(v)
            {
                return true
            }
        }
        return false
    }

    static func isASCIIAlnumQuery(_ token: String) -> Bool {
        guard !token.isEmpty else { return false }
        return token.unicodeScalars.allSatisfy { scalar in
            let v = scalar.value
            return (0x30 ... 0x39).contains(v)
                || (0x41 ... 0x5A).contains(v)
                || (0x61 ... 0x7A).contains(v)
        }
    }

    static func pinyinIndex(for text: String) -> (initials: String, full: String)? {
        guard !text.isEmpty, containsCJK(text) else { return nil }

        pinyinCacheLock.lock()
        if let cached = pinyinCache[text] {
            pinyinCacheLock.unlock()
            return cached
        }
        pinyinCacheLock.unlock()

        let mutable = NSMutableString(string: text)
        CFStringTransform(mutable, nil, kCFStringTransformToLatin, false)
        CFStringTransform(mutable, nil, kCFStringTransformStripCombiningMarks, false)
        let latin = (mutable as String).lowercased()

        var initials = ""
        var full = ""
        var atWordStart = true
        for scalar in latin.unicodeScalars {
            let v = scalar.value
            let isAlnum = (0x30 ... 0x39).contains(v) || (0x61 ... 0x7A).contains(v)
            if isAlnum {
                full.unicodeScalars.append(scalar)
                if atWordStart {
                    initials.unicodeScalars.append(scalar)
                    atWordStart = false
                }
            } else {
                atWordStart = true
            }
        }

        let entry = (initials: initials, full: full)
        pinyinCacheLock.lock()
        if pinyinCache.count >= maxPinyinCacheEntries {
            pinyinCache.removeAll(keepingCapacity: true)
        }
        pinyinCache[text] = entry
        pinyinCacheLock.unlock()
        return entry
    }

    static func pinyinMatchScore(title: String, token: String) -> Double {
        guard isASCIIAlnumQuery(token), let index = pinyinIndex(for: title) else { return 0 }
        if index.initials == token { return 145 }
        if index.initials.hasPrefix(token) { return 130 }
        if index.full.hasPrefix(token) { return 120 }
        if index.initials.contains(token) { return 95 }
        if index.full.contains(token) { return 70 }
        return 0
    }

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
            result += "?\(query)"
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

        if let components = URLComponents(url: url, resolvingAgainstBaseURL: false),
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
        for item in items {
            var allMatch = true
            for token in queryTokens {
                if !item.searchableURL.contains(token),
                   !item.searchableTitle.contains(token),
                   !PinyinSearchIndex.matches(text: item.title, token: token)
                {
                    allMatch = false
                    break
                }
            }
            if allMatch {
                matched.append(item)
            }
        }
        return matched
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

        var score = 0.0
        for token in queryTokens {
            var tokenScore = 0.0
            if host == token || host.hasPrefix(token + ".") {
                tokenScore = max(tokenScore, 700)
            } else if host.hasPrefix(token) {
                tokenScore = max(tokenScore, 520)
            } else if (host + path).hasPrefix(token) {
                tokenScore = max(tokenScore, 460)
            } else if host.contains(token) {
                tokenScore = max(tokenScore, 220)
            } else if path.contains(token) || lowerURL.contains(token) {
                tokenScore = max(tokenScore, 90)
            }

            if lowerTitle == token {
                tokenScore = max(tokenScore, 650)
            } else if lowerTitle.hasPrefix(token) {
                tokenScore = max(tokenScore, 420)
            } else if containsWordPrefix(lowerTitle, token: token) {
                tokenScore = max(tokenScore, 280)
            } else if lowerTitle.contains(token) {
                tokenScore = max(tokenScore, 180)
            }

            let pinyinScore = PinyinSearchIndex.score(text: title, token: token)
            if pinyinScore > 0 {
                tokenScore = max(tokenScore, pinyinScore * 2.2)
            }

            guard tokenScore > 0 else { return nil }
            score += tokenScore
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
        let host = item.normalizedHost
        let path = item.normalizedPath
        let isRoot = item.isRootURL
        var score = 0.0
        var hostMatched = false

        if queryTokens.count == 1, let token = queryTokens.first {
            if host == token || host.hasPrefix(token + ".") {
                score += 700
                hostMatched = true
            } else if host.hasPrefix(token) {
                score += 500
                hostMatched = true
            } else if (host + path).hasPrefix(token) {
                score += 450
                hostMatched = true
            } else if host.contains(token) {
                score += 180
                hostMatched = true
            }

            if item.searchableTitle.hasPrefix(token) {
                score += 150
            } else if containsWordPrefix(item.searchableTitle, token: token) {
                score += 110
            } else if item.searchableTitle.contains(token) {
                score += 55
            } else {
                score += PinyinSearchIndex.score(text: item.title, token: token)
            }

            if !hostMatched, item.searchableURL.contains(token) {
                score += 45
            }
        } else {
            var allInTitle = true
            var allInURL = true
            for token in queryTokens {
                if host.hasPrefix(token) {
                    score += 130
                    hostMatched = true
                } else if host.contains(token) {
                    score += 75
                    hostMatched = true
                } else if item.searchableURL.contains(token) {
                    score += 40
                } else {
                    allInURL = false
                }

                if item.searchableTitle.hasPrefix(token) || containsWordPrefix(item.searchableTitle, token: token) {
                    score += 90
                } else if item.searchableTitle.contains(token) {
                    score += 45
                } else {
                    let pinyin = PinyinSearchIndex.score(text: item.title, token: token)
                    if pinyin > 0 {
                        score += pinyin * 0.7
                    } else {
                        allInTitle = false
                    }
                }
            }
            if allInTitle { score += 60 }
            if allInURL { score += 50 }
        }

        if isRoot {
            score += hostMatched ? 180 : 60
        }

        // Visit frequency (logarithmic so one ultra-visited URL doesn't break everything)
        score += log2(Double(max(1, item.visitCount)) + 1.0) * 55.0

        // Recency decay buckets
        let age = max(0, now.timeIntervalSince(item.lastAccessedAt))
        if age < 3600 {
            score += 120
        } else if age < 86400 {
            score += 90
        } else if age < 86400 * 7 {
            score += 55
        } else if age < 86400 * 30 {
            score += 25
        } else {
            score += 5
        }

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

        let scores = items.map { scoreHistory($0, tokens: queryTokens, fullQuery: fullQuery, now: now) }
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
            let host = item.normalizedHost
            let countsAsSubpage = !host.isEmpty && !item.isRootURL
            // Cheap cap check first so capped hosts skip the URLComponents-based canonical key.
            if countsAsSubpage, subpagesByHost[host, default: 0] >= maxSubpagesPerHost { continue }

            let canonical = canonicalURLKey(for: item.url)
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
        // Check open tabs first if a tab's host directly starts with the query
        for tab in tabs {
            let host = strippedHost(for: tab.url)
            guard !host.isEmpty, host.hasPrefix(lowerQuery), host.count > lowerQuery.count else { continue }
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

        // Otherwise check ranked history items
        for history in histories {
            if isSingleChar, history.visitCount < 5 { continue }
            let host = strippedHost(for: history.url)
            guard !host.isEmpty, host.hasPrefix(lowerQuery), host.count > lowerQuery.count else { continue }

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
