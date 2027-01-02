import ContentBlockerConverter
import Foundation

struct AdBlockUpdateOutcome {
    let changedBuckets: Set<AdBlockBucket>
    let metadata: AdBlockMetadata
    let didCheckRemote: Bool
    let errorMessage: String?
}

final class AdBlockFilterUpdater {
    private let storage: AdBlockStorage
    private let session: URLSession

    init(storage: AdBlockStorage = .shared) {
        self.storage = storage
        let config = URLSessionConfiguration.ephemeral
        config.timeoutIntervalForRequest = 20
        config.timeoutIntervalForResource = 45
        config.requestCachePolicy = .reloadIgnoringLocalCacheData
        self.session = URLSession(configuration: config)
    }

    func performUpdate(force: Bool) async -> AdBlockUpdateOutcome {
        var metadata = storage.loadMetadata()
        let now = Date()

        if !force,
           let lastAttempt = metadata.lastAttemptedUpdate,
           now.timeIntervalSince(lastAttempt) < 24 * 60 * 60
        {
            return AdBlockUpdateOutcome(
                changedBuckets: [],
                metadata: metadata,
                didCheckRemote: false,
                errorMessage: nil
            )
        }

        metadata.lastAttemptedUpdate = now

        var changedBuckets: Set<AdBlockBucket> = []
        var firstError: String?

        for bucket in AdBlockBucket.allCases {
            var bucketSourceChanged = false

            for source in bucket.sources {
                do {
                    let result = try await fetchIfModified(
                        source: source,
                        etag: metadata.etags[source.id],
                        lastModified: metadata.lastModified[source.id]
                    )
                    if let newETag = result.etag {
                        metadata.etags[source.id] = newETag
                    }
                    if let newLastModified = result.lastModified {
                        metadata.lastModified[source.id] = newLastModified
                    }
                    if let text = result.body {
                        try storage.saveSourceText(text, for: source.id)
                        bucketSourceChanged = true
                    }
                } catch {
                    if firstError == nil {
                        firstError = error.localizedDescription
                    }
                }
            }

            let needsSchemaRecompile = metadata.compilerVersion != AdBlockMetadata.currentCompilerVersion
            if bucketSourceChanged || needsSchemaRecompile || storage.loadCompiledJSON(for: bucket) == nil {
                if let compiled = convertBucket(bucket) {
                    let optimized = Self.optimizeSafariRulesJSON(compiled.safariRulesJSON)
                    let sanitizedAdvanced = Self.sanitizeAdvancedRules(compiled.advancedRulesText)
                    do {
                        try storage.saveCompiledOutput(
                            safariJSON: optimized.json,
                            advancedRules: sanitizedAdvanced,
                            for: bucket
                        )
                        let newHash = AdBlockStorage.shortHash(of: optimized.json)
                        if metadata.bucketHashes[bucket.rawValue] != newHash || needsSchemaRecompile {
                            changedBuckets.insert(bucket)
                        }
                        metadata.bucketHashes[bucket.rawValue] = newHash
                        metadata.bucketSafariRuleCounts[bucket.rawValue] = optimized.ruleCount
                        metadata.bucketAdvancedRuleCounts[bucket.rawValue] = Self.countNonEmptyLines(in: sanitizedAdvanced)
                    } catch {
                        if firstError == nil {
                            firstError = error.localizedDescription
                        }
                    }
                }
            }
        }

        if !changedBuckets.isEmpty || metadata.compilerVersion != AdBlockMetadata.currentCompilerVersion {
            storage.clearCompiledMasks()
            metadata.maskHashes.removeAll()
            metadata.maskSafariRuleCounts.removeAll()
        }

        metadata.compilerVersion = AdBlockMetadata.currentCompilerVersion
        if firstError == nil || !changedBuckets.isEmpty {
            metadata.lastUpdated = now
        }
        storage.saveMetadata(metadata)

        return AdBlockUpdateOutcome(
            changedBuckets: changedBuckets,
            metadata: metadata,
            didCheckRemote: true,
            errorMessage: firstError
        )
    }

    func ensureBucketCompiledIfNeeded(_ bucket: AdBlockBucket) -> (json: String, metadata: AdBlockMetadata)? {
        let initialMeta = storage.loadMetadata()
        let isCurrentSchema = initialMeta.compilerVersion == AdBlockMetadata.currentCompilerVersion
        if isCurrentSchema,
           let existingJSON = storage.loadCompiledJSON(for: bucket),
           initialMeta.bucketHashes[bucket.rawValue] != nil
        {
            return (existingJSON, initialMeta)
        }

        if !isCurrentSchema {
            var didUpgradeSchema = false
            storage.updateMetadata { current in
                if current.compilerVersion != AdBlockMetadata.currentCompilerVersion {
                    current.bucketHashes.removeAll()
                    current.maskHashes.removeAll()
                    current.maskSafariRuleCounts.removeAll()
                    current.compilerVersion = AdBlockMetadata.currentCompilerVersion
                    didUpgradeSchema = true
                }
            }
            if didUpgradeSchema {
                storage.clearFilterEngines()
                storage.clearCompiledMasks()
            }
        }

        guard let compiled = convertBucket(bucket) else {
            return nil
        }

        let optimized = Self.optimizeSafariRulesJSON(compiled.safariRulesJSON)
        let sanitizedAdvanced = Self.sanitizeAdvancedRules(compiled.advancedRulesText)
        do {
            try storage.saveCompiledOutput(
                safariJSON: optimized.json,
                advancedRules: sanitizedAdvanced,
                for: bucket
            )
            let hash = AdBlockStorage.shortHash(of: optimized.json)
            let advCount = Self.countNonEmptyLines(in: sanitizedAdvanced)
            let updatedMeta = storage.updateMetadata { current in
                current.compilerVersion = AdBlockMetadata.currentCompilerVersion
                current.bucketHashes[bucket.rawValue] = hash
                current.bucketSafariRuleCounts[bucket.rawValue] = optimized.ruleCount
                current.bucketAdvancedRuleCounts[bucket.rawValue] = advCount
                if current.lastUpdated == nil {
                    current.lastUpdated = Date()
                }
            }
            return (optimized.json, updatedMeta)
        } catch {
            return nil
        }
    }

    /// Compiles all buckets in `mask` into a single deduplicated, WebKit-optimized Safari Content Blocker JSON
    /// so WebKit traverses 1 DFA instead of up to 4 separate DFAs on every resource load.
    /// Returns `nil` if the combined rule count exceeds WebKit's 150,000-rule limit so callers can fall back per bucket.
    func ensureCombinedMaskCompiledIfNeeded(_ mask: AdBlockCategoryMask) -> (json: String, metadata: AdBlockMetadata)? {
        let buckets = mask.buckets
        guard !buckets.isEmpty else { return nil }

        let initialMeta = storage.loadMetadata()
        let isCurrentSchema = initialMeta.compilerVersion == AdBlockMetadata.currentCompilerVersion
        if isCurrentSchema,
           let existingJSON = storage.loadCompiledMaskJSON(for: mask),
           initialMeta.maskHashes[mask.storageKey] != nil
        {
            return (existingJSON, initialMeta)
        }

        if !isCurrentSchema {
            var didUpgradeSchema = false
            storage.updateMetadata { current in
                if current.compilerVersion != AdBlockMetadata.currentCompilerVersion {
                    current.bucketHashes.removeAll()
                    current.maskHashes.removeAll()
                    current.maskSafariRuleCounts.removeAll()
                    current.compilerVersion = AdBlockMetadata.currentCompilerVersion
                    didUpgradeSchema = true
                }
            }
            if didUpgradeSchema {
                storage.clearFilterEngines()
                storage.clearCompiledMasks()
            }
        }

        guard let compiled = convertBuckets(buckets) else {
            return nil
        }

        // Default combined masks stay lean & network-first so WebKit's subresource DFA stays compact
        // (~3-6 MB instead of 40-56 MB); per-domain cosmetic CSS runs on demand via FilterEngine when advancedBlocking is on.
        let optimized = Self.optimizeSafariRulesJSON(compiled.safariRulesJSON, includeCosmeticCSS: false)
        // Stay safely below WebKit's 150,000-rule ceiling per WKContentRuleList.
        guard optimized.ruleCount <= 145_000 else {
            return nil
        }

        let sanitizedAdvanced = Self.sanitizeAdvancedRules(compiled.advancedRulesText)
        do {
            try storage.saveCompiledMaskOutput(
                safariJSON: optimized.json,
                advancedRules: sanitizedAdvanced,
                for: mask
            )
            let hash = AdBlockStorage.shortHash(of: optimized.json)
            let updatedMeta = storage.updateMetadata { current in
                current.compilerVersion = AdBlockMetadata.currentCompilerVersion
                current.maskHashes[mask.storageKey] = hash
                current.maskSafariRuleCounts[mask.storageKey] = optimized.ruleCount
                if current.lastUpdated == nil {
                    current.lastUpdated = Date()
                }
            }
            return (optimized.json, updatedMeta)
        } catch {
            return nil
        }
    }

    func convertBucket(_ bucket: AdBlockBucket) -> ConversionResult? {
        convertBuckets([bucket])
    }

    func convertBuckets(_ buckets: [AdBlockBucket]) -> ConversionResult? {
        var combinedLines: [String] = []
        var seen: Set<String> = []
        for bucket in buckets {
            for source in bucket.sources {
                guard let text = storage.loadSourceText(for: source.id) else { continue }
                text.enumerateLines { rawLine, _ in
                    let trimmed = rawLine.trimmingCharacters(in: .whitespacesAndNewlines)
                    guard !trimmed.isEmpty, !trimmed.hasPrefix("!") else { return }
                    if Self.isBareSubdomainCNAMETrackerRule(trimmed) {
                        return
                    }
                    if seen.insert(trimmed).inserted {
                        combinedLines.append(trimmed)
                    }
                }
            }
        }
        guard !combinedLines.isEmpty else { return nil }

        return ContentBlockerConverter().convertArray(
            rules: combinedLines,
            safariVersion: SafariVersion.autodetect(),
            advancedBlocking: true,
            maxJsonSizeBytes: nil,
            progress: nil
        )
    }

    /// Post-processes Safari Content Blocker JSON to eliminate WebKit `DFABytecodeInterpreter` and `StyleResolver`
    /// bottlenecks while preserving ad/tracker blocking semantics:
    /// 1. Converts domain-scoped `css-display-none` rules from `url-filter: ".*"`/`"^https?://"` + `if-domain` into
    ///    per-domain URL-trie prefixes (`^[^:]+://+([^:/]+\.)?<domain>[/:]`) with `resource-type: ["document"]` so
    ///    subresource (`<img>`/script/XHR) loads never scan 5,000+ CSS triggers.
    /// 2. Restricts pre-block `ignore-previous-rules` (`$elemhide` exceptions) to `["document"]`.
    /// 3. Strips lossless trailing `.*`/`.*$` and prunes remaining non-exact mid-`.*` rules that force WebKit to split
    ///    into hundreds of linear `DFACheckpoint` fallback sub-DFAs per subresource load.
    /// 4. Coalesces contiguous `.*` + `if-domain`-only `ignore-previous-rules` entries into one rule.
    static func optimizeSafariRulesJSON(
        _ rawJSON: String,
        includeCosmeticCSS: Bool = true
    ) -> (json: String, ruleCount: Int) {
        guard let data = rawJSON.data(using: .utf8),
              let rules = try? JSONSerialization.jsonObject(with: data) as? [[String: Any]]
        else {
            return (rawJSON, 0)
        }

        var seenNonCSSAction = false
        var optimized: [[String: Any]] = []
        optimized.reserveCapacity(rules.count)

        // Coalesce contiguous domain-scoped `css-display-none` rules into per-domain URL-trie entries,
        // flushing before any non-CSS barrier so `$elemhide` `ignore-previous-rules` order is preserved.
        var pendingCSSOrder: [String] = []
        var pendingCSSByDomainKey: [String: [String]] = [:]

        func flushPendingCSS() {
            guard !pendingCSSOrder.isEmpty else { return }
            let maxSelectorsPerRule = 40
            for domainKey in pendingCSSOrder {
                guard let selectors = pendingCSSByDomainKey[domainKey], !selectors.isEmpty,
                      let urlFilter = cssDomainKeyToURLFilter(domainKey)
                else { continue }
                var start = 0
                while start < selectors.count {
                    let end = min(selectors.count, start + maxSelectorsPerRule)
                    let chunk = selectors[start..<end].joined(separator: ", ")
                    optimized.append([
                        "trigger": [
                            "url-filter": urlFilter,
                            "resource-type": ["document"]
                        ],
                        "action": [
                            "type": "css-display-none",
                            "selector": chunk
                        ]
                    ])
                    start = end
                }
            }
            pendingCSSOrder.removeAll(keepingCapacity: true)
            pendingCSSByDomainKey.removeAll(keepingCapacity: true)
        }

        for var rule in rules {
            guard var action = rule["action"] as? [String: Any],
                  let actionType = action["type"] as? String,
                  var trigger = rule["trigger"] as? [String: Any]
            else {
                continue
            }

            if actionType == "css-display-none" {
                if !includeCosmeticCSS {
                    continue
                }
                // Drop unscoped global `css-display-none` rules (4,000+ selectors dumped into every page's StyleResolver).
                // Keep only domain-scoped, non-`:has()` CSS rules so fast scrolling & virtualized DOM remounts stay smooth.
                guard let domains = trigger["if-domain"] as? [String], !domains.isEmpty else {
                    continue
                }
                if let selector = action["selector"] as? String {
                    let filtered = filterSafeDomainCSSSelectors(selector)
                    if filtered.isEmpty {
                        continue
                    }
                    action["selector"] = filtered
                    rule["action"] = action
                }
                let rawFilter = (trigger["url-filter"] as? String) ?? ".*"
                if (rawFilter == ".*" || rawFilter == "^https?://"),
                   trigger["unless-domain"] == nil,
                   trigger["load-type"] == nil,
                   trigger["load-context"] == nil,
                   trigger["if-top-url"] == nil,
                   trigger["unless-top-url"] == nil,
                   trigger["if-frame-url"] == nil,
                   let selector = action["selector"] as? String
                {
                    var convertedAny = false
                    var unencodedDomains: [String] = []
                    for rawDomain in domains {
                        guard let key = normalizedCSSDomainKey(rawDomain) else {
                            unencodedDomains.append(rawDomain)
                            continue
                        }
                        if pendingCSSByDomainKey[key] == nil {
                            pendingCSSOrder.append(key)
                            pendingCSSByDomainKey[key] = [selector]
                        } else {
                            pendingCSSByDomainKey[key]?.append(selector)
                        }
                        convertedAny = true
                    }
                    if convertedAny && unencodedDomains.isEmpty {
                        continue
                    }
                    if !unencodedDomains.isEmpty {
                        trigger["if-domain"] = unencodedDomains
                    }
                }

                // Fallback for CSS rules with custom path filters or unsupported domain encodings.
                let stripped = stripTrailingDotStar(rawFilter)
                if isPathologicalDFAURLFilter(stripped) {
                    continue
                }
                flushPendingCSS()
                trigger["url-filter"] = stripped == ".*" ? "^https?://" : stripped
                if trigger["resource-type"] == nil {
                    trigger["resource-type"] = ["document"]
                }
                rule["trigger"] = trigger
                optimized.append(rule)
                continue
            }

            flushPendingCSS()

            if let rawFilter = trigger["url-filter"] as? String {
                let stripped = stripTrailingDotStar(rawFilter)
                // Non-exact mid-`.*`, `.+`, or repeated character-class regex bombs force WebKit ContentExtensions
                // to split into linear `DFACheckpoint` fallback sub-DFAs evaluated on every subresource load.
                if isPathologicalDFAURLFilter(stripped) {
                    continue
                }
                if stripped != rawFilter {
                    trigger["url-filter"] = stripped
                    rule["trigger"] = trigger
                }
            }

            if actionType == "ignore-previous-rules" && !seenNonCSSAction {
                if !includeCosmeticCSS {
                    continue
                }
                if trigger["resource-type"] == nil {
                    trigger["resource-type"] = ["document"]
                    rule["trigger"] = trigger
                }
            } else if actionType != "ignore-previous-rules" {
                seenNonCSSAction = true
            }

            if actionType == "ignore-previous-rules",
               (trigger["url-filter"] as? String) == ".*",
               let newDomains = trigger["if-domain"] as? [String],
               isPlainDomainOnlyTrigger(trigger),
               var prev = optimized.last,
               (prev["action"] as? [String: Any])?["type"] as? String == "ignore-previous-rules",
               var prevTrigger = prev["trigger"] as? [String: Any],
               (prevTrigger["url-filter"] as? String) == ".*",
               var prevDomains = prevTrigger["if-domain"] as? [String],
               isPlainDomainOnlyTrigger(prevTrigger),
               (prevTrigger["resource-type"] as? [String]) == (trigger["resource-type"] as? [String])
            {
                prevDomains.append(contentsOf: newDomains)
                prevTrigger["if-domain"] = prevDomains
                prev["trigger"] = prevTrigger
                optimized[optimized.count - 1] = prev
                continue
            }

            optimized.append(rule)
        }

        flushPendingCSS()
        let coalesced = coalesceContiguousIfDomainRules(optimized)

        guard let encodedData = try? JSONSerialization.data(
            withJSONObject: coalesced,
            options: [.sortedKeys, .withoutEscapingSlashes]
        ),
            let encoded = String(data: encodedData, encoding: .utf8)
        else {
            return (rawJSON, rules.count)
        }
        return (encoded, coalesced.count)
    }

    /// Losslessly coalesces contiguous `ignore-previous-rules` or `block` rules that have identical
    /// triggers apart from `if-domain` (merging and deduplicating domain lists). Cuts compiled
    /// `WKContentRuleList` DFA binaries by ~20-25% (e.g. 548x `adsbygoogle.js` exceptions -> 1 rule),
    /// reducing page-fault stalls during subresource loads on memory-constrained Macs.
    private static func coalesceContiguousIfDomainRules(_ rules: [[String: Any]]) -> [[String: Any]] {
        guard rules.count > 1 else { return rules }
        var result: [[String: Any]] = []
        result.reserveCapacity(rules.count)

        var idx = 0
        while idx < rules.count {
            let actionType = (rules[idx]["action"] as? [String: Any])?["type"] as? String ?? ""
            var end = idx + 1
            while end < rules.count,
                  ((rules[end]["action"] as? [String: Any])?["type"] as? String ?? "") == actionType
            {
                end += 1
            }

            if (actionType == "ignore-previous-rules" || actionType == "block") && (end - idx) > 1 {
                var groupOrder: [String] = []
                var groupTrigger: [String: [String: Any]] = [:]
                var groupAction: [String: [String: Any]] = [:]
                var groupDomains: [String: [String]] = [:]
                var groupDomainSet: [String: Set<String>] = [:]

                for i in idx..<end {
                    let rule = rules[i]
                    guard let trigger = rule["trigger"] as? [String: Any],
                          let action = rule["action"] as? [String: Any],
                          let domains = trigger["if-domain"] as? [String],
                          !domains.isEmpty,
                          trigger["unless-domain"] == nil
                    else {
                        result.append(rule)
                        continue
                    }

                    var keyTrigger = trigger
                    keyTrigger.removeValue(forKey: "if-domain")
                    guard let keyData = try? JSONSerialization.data(
                        withJSONObject: keyTrigger,
                        options: [.sortedKeys, .withoutEscapingSlashes]
                    ),
                        let key = String(data: keyData, encoding: .utf8)
                    else {
                        result.append(rule)
                        continue
                    }

                    if groupTrigger[key] == nil {
                        groupOrder.append(key)
                        groupTrigger[key] = keyTrigger
                        groupAction[key] = action
                        var unique: [String] = []
                        var seen = Set<String>()
                        unique.reserveCapacity(domains.count)
                        for d in domains where seen.insert(d).inserted {
                            unique.append(d)
                        }
                        groupDomains[key] = unique
                        groupDomainSet[key] = seen
                    } else {
                        for d in domains {
                            if groupDomainSet[key]?.insert(d).inserted == true {
                                groupDomains[key]?.append(d)
                            }
                        }
                    }
                }

                for key in groupOrder {
                    guard var tr = groupTrigger[key],
                          let act = groupAction[key],
                          let doms = groupDomains[key]
                    else { continue }
                    tr["if-domain"] = doms
                    result.append(["trigger": tr, "action": act])
                }
            } else {
                result.append(contentsOf: rules[idx..<end])
            }
            idx = end
        }
        return result
    }

    /// Identifies `url-filter` patterns that cause WebKit `DFABytecodeCompiler` state explosions
    /// or fallback `DFACheckpoint` sub-DFAs evaluated linearly across subresource loads:
    /// - Non-exact mid-`.*` or `.+` quantifiers
    /// - Repeated character-class wildcard chains (6+ `[...]` groups, e.g. 35x `[a-z0-9]`)
    static func isPathologicalDFAURLFilter(_ pattern: String) -> Bool {
        guard pattern != ".*" else { return false }
        if pattern.contains(".*") || pattern.contains(".+") {
            return true
        }
        var openBrackets = 0
        var escaped = false
        for ch in pattern {
            if escaped {
                escaped = false
                continue
            }
            if ch == "\\" {
                escaped = true
                continue
            }
            if ch == "[" {
                openBrackets += 1
                if openBrackets >= 6 {
                    return true
                }
            }
        }
        return false
    }

    /// Strips redundant trailing `.*` / `.*$` quantifiers from non-exact Safari `url-filter` patterns.
    static func stripTrailingDotStar(_ pattern: String) -> String {
        guard pattern != ".*" else { return pattern }
        var result = pattern
        while true {
            if result.hasSuffix(".*$"), result.count > 3 {
                result.removeLast(3)
            } else if result.hasSuffix(".*"), result.count > 2 {
                result.removeLast(2)
            } else {
                break
            }
        }
        return result
    }

    private static func normalizedCSSDomainKey(_ rawDomain: String) -> String? {
        let lower = rawDomain.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        let includeSubdomains = lower.hasPrefix("*")
        let host = includeSubdomains ? String(lower.dropFirst()) : lower
        guard !host.isEmpty,
              host.allSatisfy({ $0.isASCII && ($0.isLetter || $0.isNumber || $0 == "." || $0 == "-") })
        else {
            return nil
        }
        return includeSubdomains ? "*\(host)" : host
    }

    private static func cssDomainKeyToURLFilter(_ domainKey: String) -> String? {
        let includeSubdomains = domainKey.hasPrefix("*")
        let host = includeSubdomains ? String(domainKey.dropFirst()) : domainKey
        guard !host.isEmpty else { return nil }
        let escaped = host.replacingOccurrences(of: ".", with: "\\.")
        if includeSubdomains {
            return "^[^:]+://+([^:/]+\\.)?\(escaped)[/:]"
        }
        return "^[^:]+://+\(escaped)[/:]"
    }

    private static func isPlainDomainOnlyTrigger(_ trigger: [String: Any]) -> Bool {
        trigger["unless-domain"] == nil
            && trigger["load-type"] == nil
            && trigger["load-context"] == nil
            && trigger["if-top-url"] == nil
            && trigger["unless-top-url"] == nil
            && trigger["if-frame-url"] == nil
    }

    private static func filterSimpleGlobalCSSSelectors(_ selector: String) -> String {
        var kept: [String] = []
        for rawPart in splitTopLevelCSSSelectors(selector) {
            if isSimpleIDOrClassSelector(rawPart) {
                kept.append(rawPart)
            }
        }
        return kept.joined(separator: ", ")
    }

    private static func filterSafeDomainCSSSelectors(_ selector: String) -> String {
        var kept: [String] = []
        for part in splitTopLevelCSSSelectors(selector) where !isPathologicalDomainCSSSelector(part) {
            kept.append(part)
        }
        return kept.joined(separator: ", ")
    }

    /// Splits a comma-separated CSS selector list while ignoring commas inside `(...)`, `[...]`, or quotes.
    private static func splitTopLevelCSSSelectors(_ selector: String) -> [String] {
        var parts: [String] = []
        var start = selector.startIndex
        var parenDepth = 0
        var bracketDepth = 0
        var quote: Character?
        var escaped = false

        var idx = selector.startIndex
        while idx < selector.endIndex {
            let ch = selector[idx]
            if escaped {
                escaped = false
            } else if ch == "\\" {
                escaped = true
            } else if let q = quote {
                if ch == q { quote = nil }
            } else if ch == "\"" || ch == "'" {
                quote = ch
            } else if ch == "(" {
                parenDepth += 1
            } else if ch == ")" {
                parenDepth = max(0, parenDepth - 1)
            } else if ch == "[" {
                bracketDepth += 1
            } else if ch == "]" {
                bracketDepth = max(0, bracketDepth - 1)
            } else if ch == ",", parenDepth == 0, bracketDepth == 0 {
                let piece = selector[start..<idx].trimmingCharacters(in: .whitespacesAndNewlines)
                if !piece.isEmpty { parts.append(piece) }
                start = selector.index(after: idx)
            }
            idx = selector.index(after: idx)
        }
        let tail = selector[start...].trimmingCharacters(in: .whitespacesAndNewlines)
        if !tail.isEmpty { parts.append(tail) }
        return parts
    }

    /// Extracts the rightmost top-level compound selector (respecting `[...]`, `(...)`, and quotes).
    private static func rightmostTopLevelCompound(_ selector: String) -> String {
        let trimmed = selector.trimmingCharacters(in: .whitespacesAndNewlines)
        var lastCombinatorEnd = trimmed.startIndex
        var parenDepth = 0
        var bracketDepth = 0
        var quote: Character?
        var escaped = false

        var idx = trimmed.startIndex
        while idx < trimmed.endIndex {
            let ch = trimmed[idx]
            if escaped {
                escaped = false
            } else if ch == "\\" {
                escaped = true
            } else if let q = quote {
                if ch == q { quote = nil }
            } else if ch == "\"" || ch == "'" {
                quote = ch
            } else if ch == "(" {
                parenDepth += 1
            } else if ch == ")" {
                parenDepth = max(0, parenDepth - 1)
            } else if ch == "[" {
                bracketDepth += 1
            } else if ch == "]" {
                bracketDepth = max(0, bracketDepth - 1)
            } else if parenDepth == 0, bracketDepth == 0,
                      ch.isWhitespace || ch == ">" || ch == "+" || ch == "~"
            {
                lastCombinatorEnd = trimmed.index(after: idx)
            }
            idx = trimmed.index(after: idx)
        }
        return String(trimmed[lastCombinatorEnd...])
    }

    /// Returns `true` for domain-scoped CSS selectors that force WebKit's `StyleResolver` / `:has()`
    /// invalidator into O(N) tag-bucket or subtree scans on every virtualized-list mutation (e.g. X replies):
    /// - Unbucketed generic-tag `:has(...)` (e.g. `div[class^="css-"]:has(...)`, `div:has(...)`, `li:has(...)`).
    /// - Descendant `:has(...)` containing attribute substring matchers (`*=`, `^=`, `$=`), e.g. `article[data-testid="tweet"]:has(path[d$="..."])`.
    /// - Unbucketed key selectors matching `[class^=]`/`[class*=]`/`[style^=]`/`[style*=]` without `#id` or `.class`.
    static func isPathologicalDomainCSSSelector(_ selector: String) -> Bool {
        let trimmed = selector.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return false }

        // Drop all `:has(...)` selectors from WKContentRuleList — WebKit's `:has()` invalidator
        // causes visible frame drops during rapid scroll & reverse-scroll virtualized DOM remounts.
        if trimmed.contains(":has(") {
            return true
        }

        let keyCompound = rightmostTopLevelCompound(trimmed)

        // Key selector outside parens with no #id/.class that relies on attribute substring matching
        // (*=, ^=, $=) or structural pseudo-classes (:first-child, :last-child, :empty, :only-child)
        // forces WebKit StyleResolver into O(N) tag-bucket scans & sibling invalidations on virtualized scroll.
        let keyWithoutParens = stripParenContents(keyCompound)
        if !keyWithoutParens.contains("#"), !keyWithoutParens.contains(".") {
            if keyWithoutParens.contains("*=")
                || keyWithoutParens.contains("^=")
                || keyWithoutParens.contains("$=")
                || keyWithoutParens.contains(":first-child")
                || keyWithoutParens.contains(":last-child")
                || keyWithoutParens.contains(":only-child")
                || keyWithoutParens.contains(":empty")
            {
                return true
            }
        }

        return false
    }

    private static func stripParenContents(_ text: String) -> String {
        var result = ""
        result.reserveCapacity(text.count)
        var depth = 0
        for ch in text {
            if ch == "(" { depth += 1 }
            else if ch == ")" { depth = max(0, depth - 1) }
            else if depth == 0 { result.append(ch) }
        }
        return result
    }

    /// True when `subject` (the compound before `:has(`) has no `#id`, no `.class`, and no discriminating
    /// attribute like `[data-testid="..."]` or `[role="..."]` — leaving WebKit to bucket it on a hot tag (`div`, `li`, etc.).
    private static func isUnbucketedGenericTagSubject(_ subject: String) -> Bool {
        let flat = stripParenContents(subject)
        if flat.contains("#") || flat.contains(".") {
            return false
        }
        // Extract leading tag name (before '[' or ':').
        let tagEnd = flat.firstIndex(where: { $0 == "[" || $0 == ":" }) ?? flat.endIndex
        let tag = String(flat[..<tagEnd]).lowercased()
        let genericTags: Set<String> = ["", "*", "div", "span", "section", "article", "li", "ul", "p", "a", "body"]
        guard genericTags.contains(tag) else { return false }

        // If any bracket attribute is NOT a generic styling/layout attr (class/style/dir/aria-label), treat as bucketed.
        var idx = tagEnd
        while idx < flat.endIndex {
            if flat[idx] == "[" {
                guard let close = flat[idx...].firstIndex(of: "]") else { return true }
                let attrInner = flat[flat.index(after: idx)..<close].trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
                let attrNameEnd = attrInner.firstIndex(where: { $0 == "=" || $0 == "^" || $0 == "*" || $0 == "$" || $0 == "~" || $0 == "|" || $0.isWhitespace }) ?? attrInner.endIndex
                let attrName = String(attrInner[..<attrNameEnd])
                if attrName != "class" && attrName != "style" && attrName != "dir" && attrName != "aria-label" {
                    return false
                }
                idx = flat.index(after: close)
            } else {
                idx = flat.index(after: idx)
            }
        }
        return true
    }

    /// Matches pure O(1)-bucketed `#id` or `.class` selectors that WebKit indexes directly in `RuleSet` hash tables.
    static func isSimpleIDOrClassSelector(_ selector: String) -> Bool {
        guard selector.count >= 2,
              let first = selector.first,
              first == "#" || first == "."
        else {
            return false
        }
        for scalar in selector.unicodeScalars.dropFirst() {
            let v = scalar.value
            let isAlphaNum = (v >= 0x30 && v <= 0x39)
                || (v >= 0x41 && v <= 0x5A)
                || (v >= 0x61 && v <= 0x7A)
            if !(isAlphaNum || v == 0x2D || v == 0x5F) { // '-' or '_'
                return false
            }
        }
        return true
    }

    /// Identifies auto-generated merchant CNAME-cloaking single-site subdomain rules like `||sst.shop.com^`
    /// (optionally with simple `$third-party` / `$script` / … suffixes) that bloat WebKit's compiled DFA.
    static func isBareSubdomainCNAMETrackerRule(_ line: String) -> Bool {
        guard line.hasPrefix("||") else { return false }
        var body = String(line.dropFirst(2))
        if let dollar = body.firstIndex(of: "$") {
            let options = body[body.index(after: dollar)...]
            // Only strip simple resource/context options; keep complex / path / exception rules.
            let allowed: Set<Substring> = [
                "third-party", "script", "image", "xmlhttprequest", "ping", "subdocument", "font", "media", "websocket"
            ]
            let parts = options.split(separator: ",")
            guard !parts.isEmpty, parts.allSatisfy({ allowed.contains($0) }) else { return false }
            body = String(body[..<dollar])
        }
        guard body.hasSuffix("^") else { return false }
        body.removeLast()
        guard !body.isEmpty else { return false }

        var dotCount = 0
        var lastDotIndex: String.Index?
        var secondLastDotIndex: String.Index?

        for idx in body.indices {
            let ch = body[idx]
            if ch == "." {
                dotCount += 1
                secondLastDotIndex = lastDotIndex
                lastDotIndex = idx
            } else if !((ch >= "a" && ch <= "z") || (ch >= "0" && ch <= "9") || ch == "-") {
                return false
            }
        }

        guard dotCount >= 2 else { return false }
        if dotCount == 2, let sldStart = secondLastDotIndex, let tldStart = lastDotIndex {
            let sld = body[body.index(after: sldStart)..<tldStart]
            if sld == "co" || sld == "com" || sld == "org" || sld == "net" || sld == "gov" || sld == "edu" || sld == "ac" {
                return false
            }
        }
        return true
    }

    /// Strips unscoped (generic) advanced rules and pathological hot-prototype Proxy rules that would
    /// otherwise tax every page, iframe, or React/animation frame:
    /// - `#?#` / `#$?#` → force `extended-css.min.js` + document-wide MutationObserver
    /// - `#%#` → inject AdGuard scriptlets + head MutationObserver on every document
    /// - `#$#` → inject global CSS (often pathological attribute substring selectors) into every document
    /// - Domain `#%#` hooks on `WeakMap.prototype` / `Map.prototype` / `Set.prototype` / `Element.prototype.replaceChildren` / `requestAnimationFrame`
    static func sanitizeAdvancedRules(_ raw: String?) -> String? {
        guard let raw, !raw.isEmpty else { return nil }
        var kept: [String] = []
        raw.enumerateLines { line, _ in
            let trimmed = line.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !trimmed.isEmpty else { return }
            // Unscoped advanced markers always start at column 0 with `#`. Domain-scoped forms are
            // `example.com#?#...` / `example.com#%#...` / `example.com#$#...`.
            if trimmed.hasPrefix("#?#")
                || trimmed.hasPrefix("#$?#")
                || trimmed.hasPrefix("#%#")
                || trimmed.hasPrefix("#$#")
            {
                return
            }
            if isPathologicalAdvancedRule(trimmed) {
                return
            }
            kept.append(trimmed)
        }
        return kept.isEmpty ? nil : kept.joined(separator: "\n")
    }

    private static let hotPrototypeTargets: [String] = [
        "WeakMap.prototype",
        "Map.prototype",
        "Set.prototype",
        "Object.prototype",
        "Array.prototype",
        "Element.prototype.replaceChildren",
        "Node.prototype.appendChild",
        "Node.prototype.insertBefore"
    ]

    /// True for domain-scoped `#%#` scriptlet or raw JS rules that wrap ultra-hot JS engine,
    /// DOM tree, or animation-frame primitives in Proxies (e.g. ChatGPT's `WeakMap.prototype.set`
    /// and `Element.prototype.replaceChildren` hooks, which tank scroll FPS and break animations).
    static func isPathologicalAdvancedRule(_ line: String) -> Bool {
        guard let markerRange = line.range(of: "#%#") else { return false }
        let payload = line[markerRange.upperBound...]
        if payload.contains("prevent-requestAnimationFrame") {
            return true
        }
        for target in hotPrototypeTargets where payload.contains(target) {
            return true
        }
        return false
    }

    private static func countNonEmptyLines(in text: String?) -> Int {
        guard let text, !text.isEmpty else { return 0 }
        var count = 0
        text.enumerateLines { line, _ in
            if !line.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                count += 1
            }
        }
        return count
    }

    private struct FetchResult {
        let body: String?
        let etag: String?
        let lastModified: String?
    }

    private func fetchIfModified(
        source: AdBlockFilterSource,
        etag: String?,
        lastModified: String?
    ) async throws -> FetchResult {
        var request = URLRequest(url: source.url)
        request.setValue("LinoBrowser/1.0", forHTTPHeaderField: "User-Agent")
        if let etag, !etag.isEmpty {
            request.setValue(etag, forHTTPHeaderField: "If-None-Match")
        }
        if let lastModified, !lastModified.isEmpty {
            request.setValue(lastModified, forHTTPHeaderField: "If-Modified-Since")
        }

        let (data, response) = try await session.data(for: request)
        guard let http = response as? HTTPURLResponse else {
            throw URLError(.badServerResponse)
        }

        let respETag = http.value(forHTTPHeaderField: "ETag")
        let respLastModified = http.value(forHTTPHeaderField: "Last-Modified")

        if http.statusCode == 304 {
            return FetchResult(body: nil, etag: respETag ?? etag, lastModified: respLastModified ?? lastModified)
        }

        guard (200 ... 299).contains(http.statusCode),
              let text = String(data: data, encoding: .utf8),
              !text.isEmpty
        else {
            throw URLError(.badServerResponse)
        }

        return FetchResult(body: text, etag: respETag, lastModified: respLastModified)
    }
}
