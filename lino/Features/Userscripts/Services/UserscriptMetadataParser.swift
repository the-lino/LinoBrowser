import Foundation

enum UserscriptMetadataParser {
    /// Returns `true` when `source` contains a valid `// ==UserScript==` ... `// ==/UserScript==` block.
    static func hasUserScriptHeader(in source: String) -> Bool {
        let stripped = source.hasPrefix("\u{FEFF}") ? String(source.dropFirst()) : source
        let normalized = stripped.replacingOccurrences(of: "\r\n", with: "\n")
            .replacingOccurrences(of: "\r", with: "\n")
        var sawStart = false
        for rawLine in normalized.components(separatedBy: "\n") {
            let trimmed = rawLine.trimmingCharacters(in: .whitespaces)
            if !sawStart {
                if trimmed == "// ==UserScript==" {
                    sawStart = true
                }
            } else if trimmed == "// ==/UserScript==" {
                return true
            }
        }
        return false
    }

    static func parse(source: String, fallbackName: String = "Untitled Userscript") -> UserscriptMetadata {
        let stripped = source.hasPrefix("\u{FEFF}") ? String(source.dropFirst()) : source
        let normalized = stripped.replacingOccurrences(of: "\r\n", with: "\n")
            .replacingOccurrences(of: "\r", with: "\n")
        let lines = normalized.components(separatedBy: "\n")

        var inBlock = false
        var name: String?
        var namespace: String?
        var version: String?
        var description: String?
        var author: String?
        var iconURL: String?
        var downloadURL: String?
        var updateURL: String?
        var matches: [String] = []
        var includes: [String] = []
        var excludes: [String] = []
        var runAt: UserscriptRunAt = .documentEnd
        var grants: [String] = []
        var requires: [String] = []
        var connects: [String] = []
        var noFrames = false
        var injectInto: String?

        for rawLine in lines {
            let trimmed = rawLine.trimmingCharacters(in: .whitespaces)
            if !inBlock {
                if trimmed == "// ==UserScript==" {
                    inBlock = true
                }
                continue
            }
            if trimmed == "// ==/UserScript==" {
                break
            }
            guard trimmed.hasPrefix("//") else { continue }
            let body = trimmed.dropFirst(2).trimmingCharacters(in: .whitespaces)
            guard body.hasPrefix("@") else { continue }

            let directivePart = body.dropFirst()
            let key: String
            let value: String
            if let splitIndex = directivePart.firstIndex(where: { $0 == " " || $0 == "\t" }) {
                key = String(directivePart[..<splitIndex]).lowercased()
                value = directivePart[splitIndex...].trimmingCharacters(in: .whitespaces)
            } else {
                key = String(directivePart).lowercased()
                value = ""
            }

            switch key {
            case "name":
                if name == nil, !value.isEmpty { name = value }
            case "namespace":
                if namespace == nil, !value.isEmpty { namespace = value }
            case "version":
                if version == nil, !value.isEmpty { version = value }
            case "description":
                if description == nil, !value.isEmpty { description = value }
            case "author":
                if author == nil, !value.isEmpty { author = value }
            case "icon", "iconurl", "defaulticon":
                if iconURL == nil, !value.isEmpty { iconURL = value }
            case "downloadurl":
                if downloadURL == nil, !value.isEmpty { downloadURL = value }
            case "updateurl":
                if updateURL == nil, !value.isEmpty { updateURL = value }
            case "match":
                if !value.isEmpty { matches.append(value) }
            case "include":
                if !value.isEmpty { includes.append(value) }
            case "exclude", "exclude-match":
                if !value.isEmpty { excludes.append(value) }
            case "run-at":
                if !value.isEmpty { runAt = UserscriptRunAt(rawDirective: value) }
            case "grant":
                if !value.isEmpty { grants.append(value) }
            case "require":
                if !value.isEmpty { requires.append(value) }
            case "connect":
                if !value.isEmpty { connects.append(value) }
            case "noframes":
                noFrames = true
            case "inject-into":
                if !value.isEmpty { injectInto = value.lowercased() }
            default:
                break
            }
        }

        let resolvedName: String = {
            if let name, !name.isEmpty { return name }
            let cleanFallback = fallbackName
                .replacingOccurrences(of: ".user.js", with: "")
                .trimmingCharacters(in: .whitespacesAndNewlines)
            return cleanFallback.isEmpty ? "Untitled Userscript" : cleanFallback
        }()

        return UserscriptMetadata(
            name: resolvedName,
            namespace: namespace,
            version: version ?? "1.0",
            description: description,
            author: author,
            iconURL: iconURL,
            downloadURL: downloadURL,
            updateURL: updateURL,
            matches: matches,
            includes: includes,
            excludes: excludes,
            runAt: runAt,
            grants: grants,
            requires: requires,
            connects: connects,
            noFrames: noFrames,
            injectInto: injectInto
        )
    }
}

enum UserscriptURLMatcher {
    static func isSupportedWebURL(_ url: URL) -> Bool {
        guard let scheme = url.scheme?.lowercased() else { return false }
        return scheme == "http" || scheme == "https"
    }

    static func matches(metadata: UserscriptMetadata, url: URL) -> Bool {
        guard isSupportedWebURL(url) else { return false }
        let urlString = url.absoluteString

        // @exclude always takes precedence.
        for exclude in metadata.excludes {
            if matchesIncludeOrExcludePattern(exclude, url: url, urlString: urlString) {
                return false
            }
        }

        if metadata.matches.isEmpty && metadata.includes.isEmpty {
            return false
        }

        for pattern in metadata.matches {
            if matchesMatchPattern(pattern, url: url) {
                return true
            }
        }

        for include in metadata.includes {
            if matchesIncludeOrExcludePattern(include, url: url, urlString: urlString) {
                return true
            }
        }

        return false
    }

    static func matchesMatchPattern(_ rawPattern: String, url: URL) -> Bool {
        guard isSupportedWebURL(url) else { return false }
        let pattern = rawPattern.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !pattern.isEmpty else { return false }
        if pattern == "<all_urls>" || pattern == "*" {
            return true
        }

        guard let schemeSep = pattern.range(of: "://") else { return false }
        let schemePattern = String(pattern[..<schemeSep.lowerBound]).lowercased()
        let urlScheme = (url.scheme ?? "").lowercased()
        switch schemePattern {
        case "*", "http*":
            guard urlScheme == "http" || urlScheme == "https" else { return false }
        case "http", "https":
            guard urlScheme == schemePattern else { return false }
        default:
            return false
        }

        let remainder = pattern[schemeSep.upperBound...]
        let hostPattern: String
        let pathPattern: String
        if let slashIndex = remainder.firstIndex(of: "/") {
            hostPattern = String(remainder[..<slashIndex]).lowercased()
            pathPattern = String(remainder[slashIndex...])
        } else {
            hostPattern = String(remainder).lowercased()
            pathPattern = "/*"
        }

        guard matchesHostPattern(hostPattern, url: url) else { return false }

        let actualPath: String = {
            let base = url.path.isEmpty ? "/" : url.path
            if let query = url.query, !query.isEmpty {
                return "\(base)?\(query)"
            }
            return base
        }()

        return matchesGlob(pathPattern, against: actualPath, caseInsensitive: false)
    }

    private static let regexCacheLock = NSLock()
    private static var compiledRegexCache: [String: NSRegularExpression] = [:]

    private static func cachedRegex(pattern: String, options: NSRegularExpression.Options) -> NSRegularExpression? {
        let key = "\(options.rawValue)|\(pattern)"
        regexCacheLock.lock()
        if let cached = compiledRegexCache[key] {
            regexCacheLock.unlock()
            return cached
        }
        regexCacheLock.unlock()

        guard let compiled = try? NSRegularExpression(pattern: pattern, options: options) else {
            return nil
        }
        regexCacheLock.lock()
        if compiledRegexCache.count >= 256 {
            compiledRegexCache.removeAll(keepingCapacity: true)
        }
        compiledRegexCache[key] = compiled
        regexCacheLock.unlock()
        return compiled
    }

    static func matchesIncludeOrExcludePattern(_ rawPattern: String, url: URL, urlString: String) -> Bool {
        let pattern = rawPattern.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !pattern.isEmpty else { return false }
        if pattern == "*" || pattern == "<all_urls>" {
            return true
        }

        // Regex literal syntax: /pattern/ or /pattern/i
        if pattern.hasPrefix("/"), let lastSlash = pattern.lastIndex(of: "/"), lastSlash > pattern.startIndex {
            let regexBody = String(pattern[pattern.index(after: pattern.startIndex)..<lastSlash])
            let flags = String(pattern[pattern.index(after: lastSlash)...])
            if flags.allSatisfy({ "gimsuy".contains($0) }) {
                var options: NSRegularExpression.Options = []
                if flags.contains("i") { options.insert(.caseInsensitive) }
                if let regex = cachedRegex(pattern: regexBody, options: options) {
                    let range = NSRange(urlString.startIndex..<urlString.endIndex, in: urlString)
                    return regex.firstMatch(in: urlString, options: [], range: range) != nil
                }
                return false
            }
        }

        // If it looks like a Chrome @match pattern (e.g. https://*.example.com/*), honor subdomain wildcard too.
        if pattern.contains("://") && matchesMatchPattern(pattern, url: url) {
            return true
        }

        return matchesGlob(pattern, against: urlString, caseInsensitive: true)
    }

    private static func matchesHostPattern(_ hostPattern: String, url: URL) -> Bool {
        guard let rawHost = url.host?.lowercased(), !rawHost.isEmpty else { return false }
        if hostPattern == "*" || hostPattern == "*:*" {
            return true
        }

        let patternHost: String
        let patternPort: String?
        if let colon = hostPattern.lastIndex(of: ":"), !hostPattern.contains("]") {
            patternHost = String(hostPattern[..<colon])
            patternPort = String(hostPattern[hostPattern.index(after: colon)...])
        } else {
            patternHost = hostPattern
            patternPort = nil
        }

        if let patternPort, patternPort != "*" {
            let actualPort = url.port.map(String.init) ?? (url.scheme?.lowercased() == "https" ? "443" : "80")
            guard actualPort == patternPort else { return false }
        }

        if patternHost == "*" {
            return true
        }
        if patternHost.hasPrefix("*.") {
            let suffix = String(patternHost.dropFirst(2))
            guard !suffix.isEmpty else { return false }
            return rawHost == suffix || rawHost.hasSuffix("." + suffix)
        }
        if patternHost.contains("*") {
            return matchesGlob(patternHost, against: rawHost, caseInsensitive: true)
        }
        return rawHost == patternHost
    }

    private static func matchesGlob(_ pattern: String, against target: String, caseInsensitive: Bool) -> Bool {
        if pattern == "*" {
            return true
        }
        if pattern == "/*" {
            return target.hasPrefix("/")
        }
        if !pattern.contains("*") {
            return caseInsensitive
                ? target.caseInsensitiveCompare(pattern) == .orderedSame
                : target == pattern
        }
        // Fast path for single trailing wildcard (e.g. `/watch*`, `https://example.com/app/*`)
        if pattern.hasSuffix("*"), !pattern.dropLast().contains("*") {
            let prefix = pattern.dropLast()
            if caseInsensitive {
                return target.count >= prefix.count
                    && target.prefix(prefix.count).caseInsensitiveCompare(prefix) == .orderedSame
            }
            return target.hasPrefix(prefix)
        }
        let regexSource = "^" + globToRegexBody(pattern) + "$"
        let options: NSRegularExpression.Options = caseInsensitive ? [.caseInsensitive] : []
        guard let regex = cachedRegex(pattern: regexSource, options: options) else {
            return false
        }
        let range = NSRange(target.startIndex..<target.endIndex, in: target)
        return regex.firstMatch(in: target, options: [], range: range) != nil
    }

    private static func globToRegexBody(_ pattern: String) -> String {
        var out = ""
        out.reserveCapacity(pattern.count * 2)
        for ch in pattern {
            if ch == "*" {
                out.append(".*")
            } else {
                out.append(NSRegularExpression.escapedPattern(for: String(ch)))
            }
        }
        return out
    }

    /// Produces a JSON config for the JS shim's per-frame URL matcher so subframes
    /// only execute when their own `location.href` matches `@match`/`@include`/`@exclude`.
    static func jsMatcherConfigJSON(for metadata: UserscriptMetadata) -> String {
        let payload: [String: Any] = [
            "matches": metadata.matches,
            "includes": metadata.includes,
            "excludes": metadata.excludes,
            "noFrames": metadata.noFrames
        ]
        guard let data = try? JSONSerialization.data(withJSONObject: payload, options: []),
              let str = String(data: data, encoding: .utf8)
        else {
            return "{\"matches\":[],\"includes\":[],\"excludes\":[],\"noFrames\":false}"
        }
        return str
    }
}

enum UserscriptAutoDetector {
    /// Returns `true` for HTTP(S) URLs pointing directly to a `.user.js` file (or response filename).
    static func isUserscriptURL(_ url: URL, suggestedFilename: String? = nil) -> Bool {
        guard UserscriptURLMatcher.isSupportedWebURL(url) else { return false }
        if url.path.lowercased().hasSuffix(".user.js") {
            return true
        }
        if let filename = suggestedFilename?.trimmingCharacters(in: .whitespacesAndNewlines).lowercased(),
           filename.hasSuffix(".user.js")
        {
            return true
        }
        return false
    }

    /// Maps known script-viewer pages (GitHub `/blob/.../*.user.js`, OpenUserJS `/scripts/<author>/<name>`)
    /// directly to their raw `.user.js` download URL without running any page JS.
    static func directUserscriptURL(forPageURL url: URL) -> URL? {
        guard UserscriptURLMatcher.isSupportedWebURL(url),
              let host = url.host?.lowercased()
        else { return nil }

        let components = url.pathComponents.filter { $0 != "/" && !$0.isEmpty }

        // GitHub blob view: https://github.com/<owner>/<repo>/blob/<ref>/<path>.user.js
        if host == "github.com" || host == "www.github.com" {
            if components.count >= 5,
               components[2] == "blob",
               components.last?.lowercased().hasSuffix(".user.js") == true
            {
                let rawPath = ([components[0], components[1]] + Array(components[3...])).joined(separator: "/")
                return URL(string: "https://raw.githubusercontent.com/\(rawPath)")
            }
            return nil
        }

        // OpenUserJS script page: https://openuserjs.org/scripts/<author>/<scriptName>
        if host == "openuserjs.org" || host == "www.openuserjs.org" {
            if components.count == 3, components[0] == "scripts" {
                let author = components[1]
                let scriptName = components[2]
                let filename = scriptName.lowercased().hasSuffix(".user.js") ? scriptName : "\(scriptName).user.js"
                return URL(string: "https://openuserjs.org/install/\(author)/\(filename)")
            }
            return nil
        }

        return nil
    }

    /// Returns `(baseHost, scriptID)` when `url` is a Greasy Fork or Sleazy Fork script detail page
    /// (e.g. `/zh-CN/scripts/444969-my-novel-reader` or `/scripts/444969`).
    static func greasyForkScriptInfo(for url: URL) -> (baseHost: String, scriptID: String)? {
        guard UserscriptURLMatcher.isSupportedWebURL(url),
              let rawHost = url.host?.lowercased()
        else { return nil }

        let baseHost: String
        if rawHost == "greasyfork.org" || rawHost == "www.greasyfork.org" {
            baseHost = "greasyfork.org"
        } else if rawHost == "sleazyfork.org" || rawHost == "www.sleazyfork.org" {
            baseHost = "sleazyfork.org"
        } else {
            return nil
        }

        let components = url.pathComponents.filter { $0 != "/" && !$0.isEmpty }
        // Accept /scripts/<id>(-<slug>)? or /<locale>/scripts/<id>(-<slug>)? only (not subpages like /code or /feedback).
        let slugPart: String?
        if components.count == 2, components[0] == "scripts" {
            slugPart = components[1]
        } else if components.count == 3, components[1] == "scripts" {
            slugPart = components[2]
        } else {
            slugPart = nil
        }

        guard let slugPart else { return nil }
        let idDigits = slugPart.prefix { $0.isNumber }
        guard !idDigits.isEmpty else { return nil }
        // Ensure what follows digits is either end of string or '-' (so "123abc" doesn't falsely match).
        if idDigits.count < slugPart.count {
            let nextChar = slugPart[slugPart.index(slugPart.startIndex, offsetBy: idDigits.count)]
            guard nextChar == "-" else { return nil }
        }
        return (baseHost, String(idDigits))
    }

    static func greasyForkFallbackInstallURL(for url: URL) -> URL? {
        guard let info = greasyForkScriptInfo(for: url) else { return nil }
        return URL(string: "https://update.\(info.baseHost)/scripts/\(info.scriptID)/script.user.js")
    }
}
