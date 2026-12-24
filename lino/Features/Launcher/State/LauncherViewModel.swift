import SwiftUI

@MainActor
class LauncherViewModel: ObservableObject {
    let searchEngineService = SearchEngineService()

    @Published var suggestions: [LauncherSuggestion] = []
    @Published var focusedElement: UUID = .init()
    @Published var keyboardScrollToken: Int = 0
    @Published var inlineCompletion: InlineCompletion?

    /// Kept in sync with the view's text binding so closures can read current input.
    var currentText: String = ""
    var suppressInlineCompletion: Bool = false

    private var autoSuggestionRequestID = 0
    private var localSearchTask: Task<Void, Never>?
    private var remoteSuggestionTask: Task<Void, Never>?
    private var latestTabs: [Tab] = []
    private var latestHistories: [HistoryMatch] = []
    private var latestRemoteSuggestions: [String] = []
    private var hasUserMovedFocus = false

    private static let maxOpenTabSuggestions = 6
    private static let maxHistorySuggestions = 12
    private static let maxRemoteSuggestions = 4
    private static let remoteSuggestionDebounceNs: UInt64 = 120_000_000

    // Dependencies injected from the view layer
    private(set) var tabManager: TabManager?
    private(set) var historyManager: HistoryManager?
    private(set) var downloadManager: DownloadManager?
    private(set) var appState: AppState?
    private(set) var privacyMode: PrivacyMode?
    private(set) var onSubmit: ((String?) -> Void)?
    private(set) var onDismiss: (() -> Void)?
    var navigateInCurrentTab: Bool = false
    var showBookmarksOnEmptyQuery: Bool = true

    func configure(
        tabManager: TabManager,
        historyManager: HistoryManager,
        downloadManager: DownloadManager,
        appState: AppState,
        privacyMode: PrivacyMode,
        onSubmit: @escaping (String?) -> Void,
        onDismiss: (() -> Void)? = nil,
        navigateInCurrentTab: Bool = false,
        showBookmarksOnEmptyQuery: Bool = true
    ) {
        self.tabManager = tabManager
        self.historyManager = historyManager
        self.downloadManager = downloadManager
        self.appState = appState
        self.privacyMode = privacyMode
        self.onSubmit = onSubmit
        self.onDismiss = onDismiss
        self.navigateInCurrentTab = navigateInCurrentTab
        self.showBookmarksOnEmptyQuery = showBookmarksOnEmptyQuery
    }

    // MARK: - Search Logic

    func searchHandler(_ text: String, isDeleting: Bool = false) {
        guard let tabManager, let historyManager else { return }

        localSearchTask?.cancel()
        localSearchTask = nil
        remoteSuggestionTask?.cancel()
        remoteSuggestionTask = nil

        hasUserMovedFocus = false
        suppressInlineCompletion = isDeleting
        if isDeleting {
            inlineCompletion = nil
        } else if let current = inlineCompletion {
            // Synchronously carry forward or clear the inline completion on the same tick
            // so the text field never appends a stale suffix to the new input during async search.
            let full = current.typedPrefix + current.suffix
            if !text.isEmpty,
               !text.contains(where: \.isWhitespace),
               full.lowercased().hasPrefix(text.lowercased()),
               full.count > text.count
            {
                inlineCompletion = InlineCompletion(
                    typedPrefix: text,
                    suffix: String(full.dropFirst(text.count)),
                    targetURL: current.targetURL,
                    title: current.title,
                    faviconURL: current.faviconURL,
                    faviconLocalFile: current.faviconLocalFile
                )
            } else {
                inlineCompletion = nil
            }
        }

        let trimmed = text.trimmingCharacters(in: .whitespaces)
        guard !trimmed.isEmpty else {
            invalidateAutoSuggestionRequests()
            inlineCompletion = nil
            latestTabs = []
            latestHistories = []
            latestRemoteSuggestions = []
            suggestions = defaultSuggestions()
            focusedElement = suggestions.first?.id ?? UUID()
            return
        }

        let requestID = nextAutoSuggestionRequestID()
        latestRemoteSuggestions = []

        // Only synthesize synchronous fallback rows when transitioning from empty so
        // Return works with 0ms lag without causing collapse-and-expand flicker mid-typing.
        if suggestions.isEmpty {
            var immediate: [LauncherSuggestion] = []
            appendOpenURLSuggestionIfNeeded(trimmed, into: &immediate)
            appendSearchWithDefaultEngineSuggestion(trimmed, into: &immediate)
            appendAISuggestionsIfNeeded(trimmed, into: &immediate)
            suggestions = immediate
            focusedElement = immediate.first?.id ?? UUID()
        }

        // Start remote search suggestions in parallel (120ms debounce) instead of waiting on local search.
        requestAutoSuggestions(text, requestID: requestID)

        // Local tab + in-memory history search runs immediately (~1-2ms) with no artificial sleep.
        let tabs = tabManager.search(trimmed)
        let activeContainerId = tabManager.activeContainer?.id ?? UUID()
        localSearchTask = Task { @MainActor [weak self] in
            guard let self else { return }
            let histories = await historyManager.searchMatches(
                trimmed,
                activeContainerId: activeContainerId,
                limit: Self.maxHistorySuggestions
            )
            guard !Task.isCancelled, self.autoSuggestionRequestID == requestID else { return }
            self.latestTabs = tabs
            self.latestHistories = histories
            self.rebuildSuggestions(for: text)
        }
    }

    func clearInlineCompletion() {
        suppressInlineCompletion = true
        inlineCompletion = nil
        hasUserMovedFocus = false
        guard !currentText.trimmingCharacters(in: .whitespaces).isEmpty else { return }
        rebuildSuggestions(for: currentText)
    }

    func reset() {
        localSearchTask?.cancel()
        localSearchTask = nil
        invalidateAutoSuggestionRequests()
        suggestions = []
        focusedElement = UUID()
        inlineCompletion = nil
        suppressInlineCompletion = false
        latestTabs = []
        latestHistories = []
        latestRemoteSuggestions = []
        hasUserMovedFocus = false
        currentText = ""
    }

    func defaultSuggestions() -> [LauncherSuggestion] {
        guard let tabManager else { return [] }
        let containerId = tabManager.activeContainer?.id
        let searchEngine = searchEngineService.getDefaultSearchEngine(for: containerId)
        let engineName = searchEngine?.name ?? "Google"

        var result: [LauncherSuggestion] = []
        if showBookmarksOnEmptyQuery {
            var seenCanonicalURLs = Set<String>()
            appendBookmarks(
                tabManager.bookmarksInActiveContainer(),
                seenCanonicalURLs: &seenCanonicalURLs,
                into: &result
            )
        }

        result.append(contentsOf: [
            LauncherSuggestion(
                id: LauncherSuggestion.stableID(namespace: "default-empty-search", key: engineName),
                type: .suggestedQuery,
                section: .search,
                title: L10n.format("Search on %@", engineName),
                action: { [weak self] in self?.onSubmit?(nil) }
            ),
            createAISuggestion(engineName: .grok),
            createAISuggestion(engineName: .chatgpt),
            createAISuggestion(engineName: .claude),
            createAISuggestion(engineName: .gemini)
        ])
        return result
    }

    func executeCommand() {
        if let suggestion = suggestions.first(where: { $0.id == focusedElement }) {
            suggestion.action()
            onDismiss?()
        }
    }

    func moveFocusedElement(_ dir: MoveDirection) {
        guard let idx = suggestions.firstIndex(where: { $0.id == focusedElement }) else { return }
        let offset = dir == .up ? -1 : 1
        let newIndex = (idx + offset + suggestions.count) % suggestions.count
        focusedElement = suggestions[newIndex].id
        hasUserMovedFocus = newIndex != 0
        keyboardScrollToken &+= 1
    }

    // MARK: - Ranking & Assembly

    private func rebuildSuggestions(for text: String) {
        guard let tabManager else { return }
        let trimmed = text.trimmingCharacters(in: .whitespaces)
        guard !trimmed.isEmpty else { return }

        let activeTabID = tabManager.activeTab?.id
        let matchedBookmarks = latestTabs.filter { $0.type == .fav || $0.type == .pinned }
        let eligibleNormalTabs = latestTabs.filter { $0.type == .normal && $0.id != activeTabID }
        let tabCandidates = (matchedBookmarks + eligibleNormalTabs).map {
            TabSearchCandidate(
                id: $0.id,
                title: $0.title,
                url: $0.url,
                faviconURL: $0.favicon,
                faviconLocalFile: $0.faviconLocalFile
            )
        }

        let explicitURL = resolvedExplicitURL(from: trimmed)
        let potentialCompletion = explicitURL == nil
            ? LauncherSuggestionRanker.findInlineCompletion(
                for: text,
                tabs: tabCandidates,
                histories: latestHistories
            )
            : nil
        let completion: InlineCompletion? = suppressInlineCompletion ? nil : potentialCompletion
        inlineCompletion = completion

        var rebuilt: [LauncherSuggestion] = []
        var seenCanonicalURLs = Set<String>()

        // 1. Top Hit (explicit URL or inline host/path completion)
        // If inline completion matches a bookmark, promote the bookmark row directly so
        // Enter switches to the bookmark tab instead of opening a duplicate tab.
        if let url = explicitURL {
            rebuilt.append(makeOpenURLSuggestion(title: trimmed, url: url))
            seenCanonicalURLs.insert(LauncherSuggestionRanker.canonicalURLKey(for: url))
        } else if let completion {
            let completionKey = LauncherSuggestionRanker.canonicalURLKey(for: completion.targetURL)
            if let matchingBookmark = matchedBookmarks.first(where: {
                LauncherSuggestionRanker.canonicalURLKey(for: $0.url) == completionKey
            }) {
                appendBookmarks([matchingBookmark], seenCanonicalURLs: &seenCanonicalURLs, into: &rebuilt)
            } else {
                rebuilt.append(makeTopHitSuggestion(from: completion))
                seenCanonicalURLs.insert(completionKey)
            }
        }

        // 2. Bookmarks / Pinned tabs (never truncated)
        appendBookmarks(
            matchedBookmarks,
            seenCanonicalURLs: &seenCanonicalURLs,
            into: &rebuilt
        )

        // 3. Open normal tabs
        appendOpenTabs(
            eligibleNormalTabs,
            maxCount: Self.maxOpenTabSuggestions,
            seenCanonicalURLs: &seenCanonicalURLs,
            into: &rebuilt
        )

        // 4. History
        appendHistorySuggestions(
            latestHistories,
            maxCount: Self.maxHistorySuggestions,
            seenCanonicalURLs: &seenCanonicalURLs,
            into: &rebuilt
        )

        // 5. Search (default engine + remote suggestions)
        appendSearchWithDefaultEngineSuggestion(trimmed, into: &rebuilt)
        appendRemoteSuggestions(
            latestRemoteSuggestions,
            query: trimmed,
            maxCount: Self.maxRemoteSuggestions,
            into: &rebuilt
        )

        // 6. AI suggestions (when query is conversational / natural language)
        appendAISuggestionsIfNeeded(trimmed, into: &rebuilt)

        let previousFocused = focusedElement
        suggestions = rebuilt
        if !rebuilt.isEmpty {
            if hasUserMovedFocus, rebuilt.contains(where: { $0.id == previousFocused }) {
                focusedElement = previousFocused
            } else {
                focusedElement = rebuilt.first?.id ?? UUID()
            }
        }
    }

    // MARK: - Private Helpers

    private func createAISuggestion(engineName: SearchEngineID, query: String? = nil)
        -> LauncherSuggestion
    {
        let stableID = LauncherSuggestion.stableID(namespace: "ai", key: engineName.rawValue)
        guard let engine = searchEngineService.getSearchEngine(engineName) else {
            return LauncherSuggestion(
                id: stableID,
                type: .aiChat,
                title: query ?? engineName.rawValue,
                name: engineName.rawValue,
                action: {}
            )
        }

        return LauncherSuggestion(
            id: stableID,
            type: .aiChat,
            title: query ?? engine.name,
            name: engine.name,
            icon: engine.icon.isEmpty ? nil : engine.icon,
            color: engine.color,
            engineForegroundColor: engine.foregroundColor,
            action: { [weak self] in
                guard let self, let tabManager = self.tabManager,
                      let historyManager = self.historyManager,
                      let privacyMode = self.privacyMode
                else { return }
                if self.navigateInCurrentTab, let tab = tabManager.activeTab {
                    if let url = self.searchEngineService.getSearchURLForEngine(
                        engineName: engineName,
                        query: query ?? self.currentText
                    ) {
                        tab.loadURL(url.absoluteString)
                    }
                } else {
                    tabManager.openFromEngine(
                        engineName: engineName,
                        query: query ?? self.currentText,
                        historyManager: historyManager,
                        isPrivate: privacyMode.isPrivate
                    )
                }
            }
        )
    }

    private func appendBookmarks(
        _ tabs: [Tab],
        seenCanonicalURLs: inout Set<String>,
        into target: inout [LauncherSuggestion]
    ) {
        guard let tabManager, let historyManager, let downloadManager, let privacyMode else {
            return
        }
        for tab in tabs {
            let canonical = LauncherSuggestionRanker.canonicalURLKey(for: tab.url)
            guard seenCanonicalURLs.insert(canonical).inserted else { continue }
            let displayTitle = tab.title.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
                ? LauncherSuggestionRanker.displayURL(for: tab.url)
                : tab.title
            target.append(
                LauncherSuggestion(
                    id: tab.id,
                    type: .bookmark,
                    section: .bookmarks,
                    title: displayTitle,
                    url: tab.url,
                    faviconURL: tab.favicon,
                    faviconLocalFile: tab.faviconLocalFile,
                    isFavoriteBookmark: tab.type == .fav,
                    action: {
                        if !tab.isWebViewReady {
                            tab.restoreTransientState(
                                historyManager: historyManager,
                                downloadManager: downloadManager,
                                tabManager: tabManager,
                                isPrivate: privacyMode.isPrivate
                            )
                        }
                        tabManager.activateTab(tab)
                    }
                )
            )
        }
    }

    private func appendOpenTabs(
        _ tabs: [Tab],
        maxCount: Int,
        seenCanonicalURLs: inout Set<String>,
        into target: inout [LauncherSuggestion]
    ) {
        guard maxCount > 0, let tabManager, let historyManager, let downloadManager, let privacyMode else {
            return
        }
        var added = 0
        for tab in tabs {
            if tab.id == tabManager.activeTab?.id { continue }
            if added >= maxCount { break }
            let canonical = LauncherSuggestionRanker.canonicalURLKey(for: tab.url)
            guard seenCanonicalURLs.insert(canonical).inserted else { continue }
            target.append(
                LauncherSuggestion(
                    id: tab.id,
                    type: .openedTab,
                    title: tab.title,
                    url: tab.url,
                    faviconURL: tab.favicon,
                    faviconLocalFile: tab.faviconLocalFile,
                    section: L10n.string("Bookmarks"),
                    action: {
                        if !tab.isWebViewReady {
                            tab.restoreTransientState(
                                historyManager: historyManager,
                                downloadManager: downloadManager,
                                tabManager: tabManager,
                                isPrivate: privacyMode.isPrivate
                            )
                        }
                        tabManager.activateTab(tab)
                    }
                )
            )
            added += 1
        }
    }

    private func resolvedExplicitURL(from text: String) -> URL? {
        if let candidateURL = URL(string: text), candidateURL.scheme != nil,
           candidateURL.host != nil
        {
            return candidateURL
        }
        if isValidURL(text) {
            return constructURL(from: text)
        }
        return nil
    }

    private func makeOpenURLSuggestion(title: String, url: URL) -> LauncherSuggestion {
        let navigateCurrent = self.navigateInCurrentTab
        let tabManager = self.tabManager
        let historyManager = self.historyManager
        let privacyMode = self.privacyMode
        return LauncherSuggestion(
            id: LauncherSuggestion.stableID(namespace: "open-url", key: url.absoluteString),
            type: .suggestedLink,
            section: .topHit,
            title: title,
            url: url,
            action: {
                guard let tabManager, let historyManager, let privacyMode else { return }
                if navigateCurrent {
                    tabManager.activeTab?.loadURL(url.absoluteString)
                } else {
                    tabManager.openTab(
                        url: url,
                        historyManager: historyManager,
                        isPrivate: privacyMode.isPrivate
                    )
                }
            }
        )
    }

    private func makeTopHitSuggestion(from completion: InlineCompletion) -> LauncherSuggestion {
        let navigateCurrent = self.navigateInCurrentTab
        let tabManager = self.tabManager
        let historyManager = self.historyManager
        let privacyMode = self.privacyMode
        let targetURL = completion.targetURL
        return LauncherSuggestion(
            id: LauncherSuggestion.stableID(namespace: "top-hit", key: targetURL.absoluteString),
            type: .suggestedLink,
            section: .topHit,
            title: completion.title,
            url: targetURL,
            faviconURL: completion.faviconURL,
            faviconLocalFile: completion.faviconLocalFile,
            action: {
                guard let tabManager, let historyManager, let privacyMode else { return }
                if navigateCurrent {
                    tabManager.activeTab?.loadURL(targetURL.absoluteString)
                } else {
                    tabManager.openTab(
                        url: targetURL,
                        historyManager: historyManager,
                        isPrivate: privacyMode.isPrivate
                    )
                }
            }
        )
    }

    private func appendOpenURLSuggestionIfNeeded(_ text: String, into target: inout [LauncherSuggestion]) {
        guard let url = resolvedExplicitURL(from: text) else { return }
        target.append(makeOpenURLSuggestion(title: text, url: url))
    }

    private func appendSearchWithDefaultEngineSuggestion(_ text: String, into target: inout [LauncherSuggestion]) {
        guard let tabManager else { return }
        let containerId = tabManager.activeContainer?.id
        let searchEngine = searchEngineService.getDefaultSearchEngine(for: containerId)
        let engineName = searchEngine?.name ?? "Google"
        target.append(
            LauncherSuggestion(
                id: LauncherSuggestion.stableID(namespace: "default-search", key: engineName),
                type: .suggestedQuery,
                title: "\(text) - \(engineName)",
                section: L10n.string("Search"),
                action: { [weak self] in self?.onSubmit?(nil) }
            )
        )
    }

    private func appendRemoteSuggestions(
        _ remoteSuggestions: [String],
        query: String,
        maxCount: Int,
        into target: inout [LauncherSuggestion]
    ) {
        guard maxCount > 0, !remoteSuggestions.isEmpty else { return }
        let existingTitles = Set(target.map(\.title))
        let filtered = LauncherSuggestionRanker.filterRemoteSuggestions(
            remoteSuggestions,
            excludingQuery: query,
            existingTitles: existingTitles,
            limit: maxCount
        )
        for searchSuggestion in filtered {
            target.append(
                LauncherSuggestion(
                    id: LauncherSuggestion.stableID(namespace: "autosuggest", key: searchSuggestion),
                    type: .suggestedQuery,
                    title: searchSuggestion,
                    section: L10n.string("Search"),
                    action: { [weak self] in self?.onSubmit?(searchSuggestion) }
                )
            )
        }
    }

    private func requestAutoSuggestions(_ text: String, requestID: Int) {
        guard let tabManager else { return }
        let containerId = tabManager.activeContainer?.id
        let trimmed = text.trimmingCharacters(in: .whitespaces)
        // Skip remote suggestions for explicit full URLs with scheme.
        if let candidate = URL(string: trimmed), candidate.scheme != nil, candidate.host != nil {
            return
        }

        remoteSuggestionTask = Task { @MainActor [weak self] in
            try? await Task.sleep(nanoseconds: Self.remoteSuggestionDebounceNs)
            guard let self, !Task.isCancelled,
                  requestID == self.autoSuggestionRequestID,
                  self.currentText == text
            else { return }

            let searchEngine = self.searchEngineService.getDefaultSearchEngine(for: containerId)
            guard let autoSuggestions = searchEngine?.autoSuggestions else { return }
            let searchSuggestions = await autoSuggestions(trimmed)
            guard !Task.isCancelled,
                  requestID == self.autoSuggestionRequestID,
                  self.currentText == text
            else { return }

            self.latestRemoteSuggestions = searchSuggestions
            self.rebuildSuggestions(for: text)
        }
    }

    private func nextAutoSuggestionRequestID() -> Int {
        autoSuggestionRequestID += 1
        remoteSuggestionTask?.cancel()
        remoteSuggestionTask = nil
        return autoSuggestionRequestID
    }

    private func invalidateAutoSuggestionRequests() {
        autoSuggestionRequestID += 1
        remoteSuggestionTask?.cancel()
        remoteSuggestionTask = nil
    }

    private func appendHistorySuggestions(
        _ histories: [HistoryMatch],
        maxCount: Int,
        seenCanonicalURLs: inout Set<String>,
        into target: inout [LauncherSuggestion]
    ) {
        guard maxCount > 0, let tabManager, let historyManager, let privacyMode else { return }
        let navigateCurrent = self.navigateInCurrentTab
        var added = 0
        for history in histories {
            if added >= maxCount { break }
            let canonical = LauncherSuggestionRanker.canonicalURLKey(for: history.url)
            guard seenCanonicalURLs.insert(canonical).inserted else { continue }
            target.append(
                LauncherSuggestion(
                    id: history.id,
                    type: .suggestedLink,
                    title: history.title,
                    url: history.url,
                    faviconURL: history.faviconURL,
                    faviconLocalFile: history.faviconLocalFile,
                    section: L10n.string("History"),
                    action: {
                        if navigateCurrent {
                            tabManager.activeTab?.loadURL(history.url.absoluteString)
                        } else {
                            tabManager.openTab(
                                url: history.url,
                                historyManager: historyManager,
                                isPrivate: privacyMode.isPrivate
                            )
                        }
                    }
                )
            )
            added += 1
        }
    }

    private func appendAISuggestionsIfNeeded(_ text: String, into target: inout [LauncherSuggestion]) {
        guard isAISuitableQuery(text) else { return }
        target.append(createAISuggestion(engineName: .grok, query: text))
        target.append(createAISuggestion(engineName: .chatgpt, query: text))
        target.append(createAISuggestion(engineName: .claude, query: text))
        target.append(createAISuggestion(engineName: .gemini, query: text))
    }

    private func isAISuitableQuery(_ query: String) -> Bool {
        let trimmed = query.trimmingCharacters(in: .whitespacesAndNewlines)
        let lowercased = trimmed.lowercased()
        let words = lowercased.split(separator: " ")

        // Negative signals: single words and URLs are not AI queries
        if words.count <= 1 { return false }
        if isValidURL(trimmed) { return false }

        // Starts with a question word
        let questionPrefixes = [
            "who ", "what ", "where ", "when ", "how ", "why ", "which ",
            "is ", "are ", "can ", "does ", "do ", "should ", "would ",
            "could ", "will ", "was ", "were ", "has ", "have "
        ]
        if questionPrefixes.contains(where: { lowercased.hasPrefix($0) }) {
            return true
        }

        // Ends with a question mark
        if trimmed.hasSuffix("?") {
            return true
        }

        // Imperative / command phrases
        let imperativePhrases = [
            "write me", "help me", "create a", "give me", "list of",
            "make a", "tell me", "show me", "find me", "build a",
            "design a", "plan a", "write a", "make me", "help with"
        ]
        if imperativePhrases.contains(where: { lowercased.contains($0) }) {
            return true
        }

        // Action keywords
        let actionKeywords = [
            "summarize", "rewrite", "explain", "generate", "how to",
            "translate", "compare", "alternatives", "improve", "suggest",
            "recommend", "analyze", "convert", "calculate", "define",
            "describe", "simplify", "debug", "optimize", "refactor",
            "review", "draft", "code", "idea", "opinion", "story",
            "joke", "email"
        ]
        if actionKeywords.contains(where: { lowercased.contains($0) }) {
            return true
        }

        // Natural language heuristic: 4+ words likely conversational
        if words.count >= 4 {
            return true
        }

        return false
    }
}
