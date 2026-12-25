import os.log
import SwiftUI

private let logger = Logger(subsystem: "com.linobrowser.lino", category: "SearchEngineService")

enum SearchEngineID: String, CaseIterable {
    case youtube = "YouTube"
    case chatgpt = "ChatGPT"
    case claude = "Claude"
    case google = "Google"
    case grok = "Grok"
    case perplexity = "Perplexity"
    case reddit = "Reddit"
    case t3chat = "T3Chat"
    // swiftlint:disable:next identifier_name
    case x = "X"
    case gemini = "Gemini"
    case copilot = "Copilot"
    case githubCopilot = "GitHub Copilot"
    case metaAI = "Meta AI"
}

struct SuggestResponse: Decodable {
    let query: String
    let suggestions: [String]

    init(from decoder: Decoder) throws {
        var container = try decoder.unkeyedContainer()
        self.query = try container.decode(String.self)
        self.suggestions = try container.decode([String].self)
        // Skip the rest (3rd and 4th elements)
    }
}

class SearchEngineService: ObservableObject {
    static let shared = SearchEngineService()

    private struct EnginesCacheKey: Hashable {
        let revision: Int
        let schemeTag: Int8 // 0 = nil, 1 = light, 2 = dark
    }

    private struct EngineCacheEntry {
        let engines: [SearchEngine]
        let byName: [String: SearchEngine]
        let byAlias: [String: SearchEngine]
    }

    private static let sharedCacheLock = NSLock()
    private static var sharedEngineCache: [EnginesCacheKey: EngineCacheEntry] = [:]

    private static let youtubeColor = Color(hex: "#FC0D1B")
    private static let claudeColor = Color(hex: "#DE7C4C")
    private static let duckDuckGoColor = Color(hex: "#DE5833")
    private static let kagiColor = Color(hex: "#FFB319")
    private static let bingColor = Color(hex: "#02B7E9")
    private static let perplexityColor = Color(hex: "#20808D")
    private static let redditColor = Color(hex: "#FF4500")
    private static let t3ChatColor = Color(hex: "#960971")
    private static let geminiColor = Color(hex: "#4285F4")
    private static let copilotColor = Color(hex: "#0078D4")
    private static let githubCopilotColor = Color(hex: "#24292F")
    private static let metaAIColor = Color(hex: "#0866FF")

    private var theme: Theme?
    private let settingsStore = SettingsStore.shared

    func setTheme(_ theme: Theme) {
        self.theme = theme
    }

    var settings: SettingsStore {
        return settingsStore
    }

    /// All built-in search engine IDs derived from the built-in engines
    var builtInEngineIDs: [SearchEngineID] {
        return builtInSearchEngines.compactMap { SearchEngineID(rawValue: $0.name) }
    }

    /// Check if a name corresponds to a built-in search engine
    func isBuiltInEngine(_ name: String) -> Bool {
        return builtInSearchEngines.contains { $0.name == name }
    }

    /// Get SearchEngineID from engine name if it exists
    func getSearchEngineID(from name: String) -> SearchEngineID? {
        return SearchEngineID(rawValue: name)
    }

    var builtInSearchEngines: [SearchEngine] {
        Self.makeBuiltInSearchEngines(for: theme)
    }

    private static func makeBuiltInSearchEngines(for theme: Theme?) -> [SearchEngine] {
        let fg = theme?.foreground ?? .white
        let bg = theme?.background ?? .black
        return [
            SearchEngine(
                name: "YouTube",
                color: youtubeColor,
                icon: "",
                aliases: ["youtube", "you", "youtu", "yo", "yt"],
                searchURL: "https://www.youtube.com/results?search_query={query}",
                isAIChat: false
            ),
            SearchEngine(
                name: "ChatGPT",
                color: fg,
                icon: "openai-capsule-logo",
                aliases: ["chat", "chatgpt", "gpt", "cgpt", "openai", "cha"],
                searchURL: "https://chatgpt.com?q={query}",
                isAIChat: true,
                foregroundColor: bg
            ),
            SearchEngine(
                name: "Claude",
                color: claudeColor,
                icon: "claude-capsule-logo",
                aliases: ["claude", "cl", "cla", "anthropic"],
                searchURL: "https://claude.ai?q={query}",
                isAIChat: true
            ),
            SearchEngine(
                name: "Google",
                color: .blue,
                icon: "google-capsule-logo",
                aliases: ["google", "goo", "g", "search"],
                searchURL:
                "https://www.google.com/search?client=safari&rls=en&ie=UTF-8&oe=UTF-8&q={query}",
                isAIChat: false,
                autoSuggestions: Self.googleSuggestions
            ),
            SearchEngine(
                name: "DuckDuckGo",
                color: duckDuckGoColor,
                icon: "duckduckgo-capsule-logo",
                aliases: ["duckduckgo", "ddg", "duck"],
                searchURL: "https://duckduckgo.com/?q={query}",
                isAIChat: false
            ),
            SearchEngine(
                name: "Kagi",
                color: kagiColor,
                icon: "kagi-capsule-logo",
                aliases: ["kagi", "kg"],
                searchURL: "https://kagi.com/search?q={query}",
                isAIChat: false
            ),
            SearchEngine(
                name: "Bing",
                color: bingColor,
                icon: "bing-capsule-logo",
                aliases: ["bing", "b", "microsoft"],
                searchURL: "https://www.bing.com/search?q={query}",
                isAIChat: false
            ),
            SearchEngine(
                name: "Grok",
                color: fg,
                icon: "grok-capsule-logo",
                aliases: ["grok", "gr", "gro"],
                searchURL: "https://grok.com?q={query}",
                isAIChat: true,
                foregroundColor: bg
            ),
            SearchEngine(
                name: "Perplexity",
                color: perplexityColor,
                icon: "perplexity-capsule-logo",
                aliases: ["perplexity", "perplex", "pplx", "ppl", "per"],
                searchURL: "https://www.perplexity.ai/search?q={query}",
                isAIChat: true
            ),
            SearchEngine(
                name: "Reddit",
                color: redditColor,
                icon: "reddit-capsule-logo",
                aliases: ["reddit", "r", "rd", "rdit", "red"],
                searchURL: "https://www.reddit.com/search/?q={query}",
                isAIChat: false
            ),
            SearchEngine(
                name: "T3Chat",
                color: t3ChatColor,
                icon: "t3chat-capsule-logo",
                aliases: ["t3chat", "t3", "t3c", "tchat"],
                searchURL: "https://t3.chat/new?q={query}",
                isAIChat: true
            ),
            SearchEngine(
                name: "X",
                color: fg,
                icon: "x-capsule-logo",
                aliases: ["x", "x.com", "twitter", "tw", "twtr", "twit", "twitt", "twitte"],
                searchURL: "https://twitter.com/search?q={query}",
                isAIChat: false,
                foregroundColor: bg
            ),
            SearchEngine(
                name: "Gemini",
                color: geminiColor,
                icon: "gemini-color-capsule-logo",
                aliases: ["gemini", "gem", "bard", "google ai", "gai"],
                searchURL: "https://gemini.google.com/app?q={query}",
                isAIChat: true
            ),
            SearchEngine(
                name: "Copilot",
                color: copilotColor,
                icon: "copilot-color-capsule-logo",
                aliases: ["copilot", "microsoft copilot", "bing chat", "bing", "ms copilot"],
                searchURL: "https://copilot.microsoft.com/?q={query}",
                isAIChat: true
            ),
            SearchEngine(
                name: "GitHub Copilot",
                color: githubCopilotColor,
                icon: "copilot-color-capsule-logo",
                aliases: ["github copilot", "gh copilot", "github ai", "ghc"],
                searchURL: "https://github.com/copilot?q={query}",
                isAIChat: true,
                foregroundColor: .white
            ),
            SearchEngine(
                name: "Meta AI",
                color: metaAIColor,
                icon: "",
                aliases: ["meta ai", "meta", "llama", "facebook ai", "mai"],
                searchURL: "https://www.meta.ai/?q={query}",
                isAIChat: true
            )
        ]
    }

    private func cachedEngineEntry() -> EngineCacheEntry {
        let rev = settingsStore.customSearchEnginesRevision
        let schemeTag: Int8 = switch theme?.colorScheme {
        case .none: 0
        case .light: 1
        case .dark: 2
        @unknown default: 0
        }
        let key = EnginesCacheKey(revision: rev, schemeTag: schemeTag)

        Self.sharedCacheLock.lock()
        if let entry = Self.sharedEngineCache[key] {
            Self.sharedCacheLock.unlock()
            return entry
        }
        Self.sharedCacheLock.unlock()

        var engines = Self.makeBuiltInSearchEngines(for: theme)
        let customEngines = settingsStore.customSearchEngines.map { custom in
            SearchEngine(
                name: custom.name,
                color: custom.faviconBackgroundColor ?? .blue,
                icon: "",
                aliases: custom.aliases,
                searchURL: custom.searchURL,
                isAIChat: custom.isAIChat
            )
        }
        engines.append(contentsOf: customEngines)

        var byName: [String: SearchEngine] = Dictionary(minimumCapacity: engines.count)
        var byAlias: [String: SearchEngine] = Dictionary(minimumCapacity: engines.count * 4)
        for engine in engines {
            if byName[engine.name] == nil {
                byName[engine.name] = engine
            }
            for alias in engine.aliases {
                let lower = alias.lowercased()
                if byAlias[lower] == nil {
                    byAlias[lower] = engine
                }
            }
        }
        let entry = EngineCacheEntry(engines: engines, byName: byName, byAlias: byAlias)

        Self.sharedCacheLock.lock()
        if Self.sharedEngineCache.count >= 12 {
            Self.sharedEngineCache.removeAll(keepingCapacity: true)
        }
        Self.sharedEngineCache[key] = entry
        Self.sharedCacheLock.unlock()
        return entry
    }

    var searchEngines: [SearchEngine] {
        cachedEngineEntry().engines
    }

    func findSearchEngine(for alias: String) -> SearchEngine? {
        cachedEngineEntry().byAlias[alias.lowercased()]
    }

    func getDefaultSearchEngine(for containerId: UUID? = nil) -> SearchEngine? {
        let entry = cachedEngineEntry()
        // First check per-container setting
        if let containerId,
           let defaultId = settingsStore.defaultSearchEngineId(for: containerId),
           let engine = entry.byName[defaultId]
        {
            return engine
        }

        // Then check global default setting
        if let globalDefaultId = settingsStore.globalDefaultSearchEngine,
           let engine = entry.byName[globalDefaultId]
        {
            return engine
        }

        // Fallback to Google if no custom default is set
        return entry.byName["Google"]
    }

    func getDefaultAIChat(for containerId: UUID? = nil) -> SearchEngine? {
        let entry = cachedEngineEntry()
        if let containerId,
           let defaultId = settingsStore.defaultAIEngineId(for: containerId),
           let engine = entry.byName[defaultId], engine.isAIChat
        {
            return engine
        }

        // Fallback to ChatGPT if no custom default is set
        return entry.byName["ChatGPT"]
    }

    func getSearchEngine(_ engineName: SearchEngineID) -> SearchEngine? {
        cachedEngineEntry().byName[engineName.rawValue]
    }

    func getSearchEngine(byName name: String) -> SearchEngine? {
        cachedEngineEntry().byName[name]
    }

    func getSearchURLForEngine(engineName: SearchEngineID, query: String) -> URL? {
        if let engine = getSearchEngine(engineName) {
            if let url = createSearchURL(
                for: engine,
                query: query
            ) {
                return url
            }
        }
        return nil
    }

    private static let queryValueAllowedCharacters: CharacterSet = {
        var allowed = CharacterSet.urlQueryAllowed
        allowed.remove(charactersIn: "&=+#")
        return allowed
    }()

    func createSearchURL(for engine: SearchEngine, query: String) -> URL? {
        let encodedQuery =
            query.addingPercentEncoding(withAllowedCharacters: Self.queryValueAllowedCharacters) ?? ""
        let urlString = engine.searchURL.replacingOccurrences(of: "{query}", with: encodedQuery)
        return URL(string: urlString)
    }

    func createSearchURL(for match: LauncherMatch, query: String) -> URL? {
        let encodedQuery =
            query.addingPercentEncoding(withAllowedCharacters: Self.queryValueAllowedCharacters) ?? ""
        let urlString = match.searchURL.replacingOccurrences(of: "{query}", with: encodedQuery)
        return URL(string: urlString)
    }

    func createSuggestionsURL(urlString: String, query: String) -> URL? {
        Self.createSuggestionsURLStatic(urlString: urlString, query: query)
    }

    private static func createSuggestionsURLStatic(urlString: String, query: String) -> URL? {
        let encodedQuery =
            query.addingPercentEncoding(withAllowedCharacters: Self.queryValueAllowedCharacters) ?? ""
        let urlString = urlString.replacingOccurrences(of: "{query}", with: encodedQuery)
        return URL(string: urlString)
    }

    static func googleSuggestions(_ query: String) async -> [String] {
        guard
            let url = createSuggestionsURLStatic(
                urlString:
                "https://suggestqueries.google.com/complete/search?client=firefox&q={query}",
                query: query
            )
        else {
            return []
        }

        do {
            let (data, _) = try await URLSession.shared.data(from: url)
            guard !Task.isCancelled else { return [] }
            let decoded = try JSONDecoder().decode(SuggestResponse.self, from: data)
            return decoded.suggestions
        } catch is CancellationError {
            return []
        } catch {
            logger.error("Error fetching Google suggestions: \(error.localizedDescription)")
            return []
        }
    }

    func googleSuggestions(_ query: String) async -> [String] {
        await Self.googleSuggestions(query)
    }
}
