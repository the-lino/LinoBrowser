import SwiftUI

@MainActor
class LauncherViewModel: ObservableObject {
    let searchEngineService = SearchEngineService.shared

    @Published var suggestions: [LauncherSuggestion] = []
    @Published var inlineCompletion: InlineCompletion?

    /// Focus updates live on a dedicated observable object so hovering rows or pressing Up/Down
    /// never invalidates `URLBarInlineEditor` / `LauncherMain` / `LauncherTextField`.
    let focusState = LauncherFocusState()

    var focusedElement: UUID {
        get { focusState.focusedID }
        set {
            if focusState.focusedID != newValue {
                focusState.focusedID = newValue
            }
        }
    }

    /// Kept in sync with the view's text binding so closures can read current input.
    var currentText: String = ""
    var suppressInlineCompletion: Bool = false

    private var suggestionsInput: String?
    private var autoSuggestionRequestID = 0
    private var localSearchTask: Task<Void, Never>?
    private var remoteSuggestionTask: Task<Void, Never>?
    private var latestTabs: [Tab] = []
    private var latestHistories: [HistoryMatch] = []
    private var latestRemoteSuggestions: [String] = []
    private var hasUserMovedFocus = false

    private static let maxTotalCoreSuggestions = 8
    private static let maxBookmarkSuggestions = 3
    private static let maxOpenTabSuggestions = 2
    private static let maxHistorySuggestions = 3
    private static let maxRemoteSuggestions = 4
    private static let localSearchDebounceNs: UInt64 = 35_000_000
    private static let remoteSuggestionDebounceNs: UInt64 = 140_000_000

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
    var splitTargetMode: LauncherTargetMode = .newTab

    func configure(
        tabManager: TabManager,
        historyManager: HistoryManager,
        downloadManager: DownloadManager,
        appState: AppState,
        privacyMode: PrivacyMode,
        onSubmit: @escaping (String?) -> Void,
        onDismiss: (() -> Void)? = nil,
        navigateInCurrentTab: Bool = false,
        showBookmarksOnEmptyQuery: Bool = true,
        splitTargetMode: LauncherTargetMode = .newTab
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
        self.splitTargetMode = splitTargetMode
    }

    private func openResolvedURL(_ url: URL) {
        guard let tabManager, let historyManager, let privacyMode else { return }
        if case let .splitView(anchorTabID, axis) = splitTargetMode,
           let anchorTab = tabManager.activeContainer?.tabs.first(where: { $0.id == anchorTabID })
               ?? tabManager.activeTab
        {
            tabManager.openURLInSplitView(
                url,
                alongside: anchorTab,
                axis: axis,
                historyManager: historyManager,
                downloadManager: downloadManager
            )
        } else if navigateInCurrentTab {
            tabManager.activeTab?.loadURL(url.absoluteString)
        } else {
            tabManager.openTab(
                url: url,
                historyManager: historyManager,
                downloadManager: downloadManager,
                isPrivate: privacyMode.isPrivate
            )
        }
    }

    private func openOrSplitExistingTab(_ tab: Tab) {
        guard let tabManager, let historyManager, let downloadManager, let privacyMode else { return }
        if case let .splitView(anchorTabID, axis) = splitTargetMode,
           let anchorTab = tabManager.activeContainer?.tabs.first(where: { $0.id == anchorTabID })
               ?? tabManager.activeTab,
           anchorTab.id != tab.id,
           anchorTab.container.id == tab.container.id
        {
            tabManager.splitTab(anchorTab, with: tab, axis: axis, focusSecondary: true)
            return
        }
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
            suggestionsInput = text
            suggestions = defaultSuggestions()
            focusedElement = suggestions.first?.id ?? UUID()
            return
        }

        let requestID = nextAutoSuggestionRequestID()
        latestRemoteSuggestions = []

        // Only synthesize synchronous fallback rows when transitioning from empty so
        // Return works with 0ms lag without causing collapse-and-expand flicker mid-typing.
        if suggestions.isEmpty {
            let queryTokens = LauncherSuggestionRanker.tokens(from: trimmed)
            var immediate: [LauncherSuggestion] = []
            appendOpenURLSuggestionIfNeeded(trimmed, queryTokens: queryTokens, into: &immediate)
            appendSearchWithDefaultEngineSuggestion(trimmed, queryTokens: queryTokens, into: &immediate)
            appendAISuggestionsIfNeeded(trimmed, into: &immediate)
            suggestionsInput = text
            suggestions = immediate
            focusedElement = immediate.first?.id ?? UUID()
        }

        // Start remote search suggestions in parallel (120ms debounce) instead of waiting on local search.
        requestAutoSuggestions(text, requestID: requestID)

        // Coalesce rapid keystrokes (35ms) when rows are already visible so fast typing
        // doesn't trigger back-to-back history scans and full SwiftUI/blur relayouts per char.
        let shouldCoalesce = !suggestions.isEmpty
        let activeContainerId = tabManager.activeContainer?.id ?? UUID()
        localSearchTask = Task { @MainActor [weak self] in
            if shouldCoalesce {
                try? await Task.sleep(nanoseconds: Self.localSearchDebounceNs)
            }
            guard let self, !Task.isCancelled, self.autoSuggestionRequestID == requestID else { return }
            let tabs = tabManager.search(trimmed)
            let histories = await historyManager.searchMatches(
                trimmed,
                activeContainerId: activeContainerId,
                limit: 12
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
        suggestionsInput = nil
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

    func detachDependencies() {
        reset()
        tabManager = nil
        historyManager = nil
        downloadManager = nil
        appState = nil
        privacyMode = nil
        onSubmit = nil
        onDismiss = nil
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

    func submitAddressBarInput(
        _ input: String,
        initialURL: String,
        onNavigate: (String) -> Void,
        onDismiss: () -> Void
    ) {
        let trimmed = input.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else {
            onDismiss()
            return
        }

        let currentSuggestion: LauncherSuggestion? = suggestionsInput == input
            ? suggestions.first(where: { $0.id == focusedElement })
            : nil

        if trimmed == initialURL, !(hasUserMovedFocus && currentSuggestion != nil) {
            onDismiss()
            return
        }

        if let suggestion = currentSuggestion {
            suggestion.action()
        } else if let completion = matchingInlineCompletion(for: input) {
            onNavigate(completion.targetURL.absoluteString)
        } else {
            // Return can arrive before SwiftUI delivers the text change and builds suggestions.
            onNavigate(trimmed)
        }
        onDismiss()
    }

    private func matchingInlineCompletion(for input: String) -> InlineCompletion? {
        guard !suppressInlineCompletion,
              let completion = inlineCompletion,
              !input.isEmpty,
              !input.contains(where: \.isWhitespace)
        else {
            return nil
        }
        if completion.typedPrefix == input {
            return completion
        }
        let full = completion.typedPrefix + completion.suffix
        guard input.count >= completion.typedPrefix.count,
              full.lowercased().hasPrefix(input.lowercased())
        else {
            return nil
        }
        return completion
    }

    func executeCommand() {
        if let suggestion = suggestions.first(where: { $0.id == focusedElement }) {
            executeSuggestion(suggestion)
        }
    }

    func executeSuggestion(_ suggestion: LauncherSuggestion) {
        suggestion.action()
        onDismiss?()
    }

    func moveFocusedElement(_ dir: MoveDirection) {
        guard !suggestions.isEmpty,
              let idx = suggestions.firstIndex(where: { $0.id == focusedElement })
        else { return }
        let offset = dir == .up ? -1 : 1
        let newIndex = (idx + offset + suggestions.count) % suggestions.count
        focusState.focusedID = suggestions[newIndex].id
        focusState.keyboardScrollRevision &+= 1
        hasUserMovedFocus = newIndex != 0
    }

    func focusSuggestionFromHover(_ id: UUID) {
        if focusState.focusedID != id {
            focusState.focusedID = id
            hasUserMovedFocus = (suggestions.first?.id != id)
        }
    }

    // MARK: - Ranking & Assembly

    private func rebuildSuggestions(for text: String) {
        guard let tabManager else { return }
        let trimmed = text.trimmingCharacters(in: .whitespaces)
        guard !trimmed.isEmpty else { return }

        let now = Date()
        let queryTokens = LauncherSuggestionRanker.tokens(from: trimmed)
        let fullQuery = trimmed.lowercased()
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
        if inlineCompletion != completion {
            inlineCompletion = completion
        }

        let isNavigationIntent = explicitURL != nil || completion != nil
        var rebuilt: [LauncherSuggestion] = []
        rebuilt.reserveCapacity(Self.maxTotalCoreSuggestions + 4)
        var seenCanonicalURLs = Set<String>()

        // 1. Default Row (Row 1) & Search Fallback — Chrome / Firefox / Edge Omnibox model:
        //    - Navigation intent (explicit URL or inline host completion):
        //      Row 1 = navigate/switch to top hit, Row 2 = Search-what-you-typed (always reachable).
        //    - Search intent (normal query):
        //      Row 1 = Search-what-you-typed so pressing Enter always searches.
        if let url = explicitURL {
            rebuilt.append(makeOpenURLSuggestion(title: trimmed, url: url, queryTokens: queryTokens))
            seenCanonicalURLs.insert(LauncherSuggestionRanker.canonicalURLKey(for: url))
            appendSearchWithDefaultEngineSuggestion(trimmed, queryTokens: queryTokens, into: &rebuilt)
        } else if let completion {
            let completionKey = LauncherSuggestionRanker.canonicalURLKey(for: completion.targetURL)
            if let matchingBookmark = matchedBookmarks.first(where: {
                LauncherSuggestionRanker.canonicalURLKey(for: $0.url) == completionKey
            }), let row = makeBookmarkSuggestion(matchingBookmark, queryTokens: queryTokens) {
                rebuilt.append(row)
                seenCanonicalURLs.insert(completionKey)
            } else {
                rebuilt.append(makeTopHitSuggestion(from: completion, queryTokens: queryTokens))
                seenCanonicalURLs.insert(completionKey)
            }
            appendSearchWithDefaultEngineSuggestion(trimmed, queryTokens: queryTokens, into: &rebuilt)
        } else {
            appendSearchWithDefaultEngineSuggestion(trimmed, queryTokens: queryTokens, into: &rebuilt)
        }

        // 2. Unified Blended Candidates (Bookmarks + Open Tabs + History + Remote Search Suggestions)
        var pool: [LauncherSuggestionRanker.BlendedItem<LauncherSuggestion>] = []
        pool.reserveCapacity(
            matchedBookmarks.count + eligibleNormalTabs.count + latestHistories.count + latestRemoteSuggestions.count
        )

        for tab in matchedBookmarks {
            let canonical = LauncherSuggestionRanker.canonicalURLKey(for: tab.url)
            guard !seenCanonicalURLs.contains(canonical) else { continue }
            guard let row = makeBookmarkSuggestion(tab, queryTokens: queryTokens) else { continue }
            let rawScore = LauncherSuggestionRanker.scoreTabSearch(
                title: tab.title,
                url: tab.url,
                lastAccessedAt: tab.lastAccessedAt,
                query: trimmed,
                now: now
            ) ?? 200
            let score = LauncherSuggestionRanker.unifiedTabScore(
                rawScore: rawScore,
                tokenCount: queryTokens.count,
                isBookmark: true,
                isFavorite: tab.type == .fav,
                isNavigationIntent: isNavigationIntent
            )
            pool.append(.init(kind: .bookmark, score: score, canonicalURLKey: canonical, payload: row))
        }

        for tab in eligibleNormalTabs {
            let canonical = LauncherSuggestionRanker.canonicalURLKey(for: tab.url)
            guard !seenCanonicalURLs.contains(canonical) else { continue }
            guard let row = makeOpenTabSuggestion(tab, queryTokens: queryTokens) else { continue }
            let rawScore = LauncherSuggestionRanker.scoreTabSearch(
                title: tab.title,
                url: tab.url,
                lastAccessedAt: tab.lastAccessedAt,
                query: trimmed,
                now: now
            ) ?? 180
            let score = LauncherSuggestionRanker.unifiedTabScore(
                rawScore: rawScore,
                tokenCount: queryTokens.count,
                isBookmark: false,
                isFavorite: false,
                isNavigationIntent: isNavigationIntent
            )
            pool.append(.init(kind: .openTab, score: score, canonicalURLKey: canonical, payload: row))
        }

        for history in latestHistories {
            let canonical = LauncherSuggestionRanker.canonicalURLKey(for: history.url)
            guard !seenCanonicalURLs.contains(canonical) else { continue }
            guard let row = makeHistorySuggestion(history, queryTokens: queryTokens) else { continue }
            let score = LauncherSuggestionRanker.unifiedHistoryScore(
                history,
                tokens: queryTokens,
                fullQuery: fullQuery,
                isNavigationIntent: isNavigationIntent,
                now: now
            )
            pool.append(.init(kind: .history, score: score, canonicalURLKey: canonical, payload: row))
        }

        let existingTitles = Set(rebuilt.map(\.title))
        let filteredRemote = LauncherSuggestionRanker.filterRemoteSuggestions(
            latestRemoteSuggestions,
            excludingQuery: trimmed,
            existingTitles: existingTitles,
            limit: Self.maxRemoteSuggestions
        )
        for (rank, suggestionText) in filteredRemote.enumerated() {
            let row = LauncherSuggestion(
                id: LauncherSuggestion.stableID(namespace: "autosuggest", key: suggestionText),
                type: .suggestedQuery,
                title: suggestionText,
                queryTokens: queryTokens,
                action: { [weak self] in self?.onSubmit?(suggestionText) }
            )
            let score = LauncherSuggestionRanker.unifiedRemoteSearchScore(
                rank: rank,
                isNavigationIntent: isNavigationIntent
            )
            pool.append(.init(kind: .remoteSearch, score: score, canonicalURLKey: nil, payload: row))
        }

        let remainingSlots = max(0, Self.maxTotalCoreSuggestions - rebuilt.count)
        let blended = LauncherSuggestionRanker.blendCandidates(
            pool,
            initialSeenURLKeys: seenCanonicalURLs,
            maxTotal: remainingSlots,
            maxBookmarks: Self.maxBookmarkSuggestions,
            maxOpenTabs: Self.maxOpenTabSuggestions,
            maxHistory: Self.maxHistorySuggestions,
            maxRemoteSearch: Self.maxRemoteSuggestions
        )
        rebuilt.append(contentsOf: blended)

        // 3. AI suggestions (only when query is conversational / natural language)
        appendAISuggestionsIfNeeded(trimmed, into: &rebuilt)

        let previousFocused = focusedElement
        suggestionsInput = text
        suggestions = rebuilt
        if !rebuilt.isEmpty {
            let nextFocused: UUID = if hasUserMovedFocus, rebuilt.contains(where: { $0.id == previousFocused }) {
                previousFocused
            } else {
                rebuilt.first?.id ?? UUID()
            }
            if focusedElement != nextFocused {
                focusedElement = nextFocused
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
                if let url = self.searchEngineService.getSearchURLForEngine(
                    engineName: engineName,
                    query: query ?? self.currentText
                ) {
                    if self.splitTargetMode.isSplitView || self.navigateInCurrentTab {
                        self.openResolvedURL(url)
                    } else {
                        tabManager.openFromEngine(
                            engineName: engineName,
                            query: query ?? self.currentText,
                            historyManager: historyManager,
                            isPrivate: privacyMode.isPrivate
                        )
                    }
                }
            }
        )
    }

    private func makeBookmarkSuggestion(_ tab: Tab, queryTokens: [String] = []) -> LauncherSuggestion? {
        guard let tabManager, let historyManager, let downloadManager, let privacyMode else {
            return nil
        }
        let displayTitle = tab.title.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
            ? LauncherSuggestionRanker.displayURL(for: tab.url)
            : tab.title
        return LauncherSuggestion(
            id: tab.id,
            type: .bookmark,
            section: .bookmarks,
            title: displayTitle,
            url: tab.url,
            faviconURL: tab.favicon,
            faviconLocalFile: tab.faviconLocalFile,
            isFavoriteBookmark: tab.type == .fav,
            queryTokens: queryTokens,
            action: { [weak self] in
                self?.openOrSplitExistingTab(tab)
            }
        )
    }

    private func appendBookmarks(
        _ tabs: [Tab],
        seenCanonicalURLs: inout Set<String>,
        into target: inout [LauncherSuggestion]
    ) {
        for tab in tabs {
            let canonical = LauncherSuggestionRanker.canonicalURLKey(for: tab.url)
            guard seenCanonicalURLs.insert(canonical).inserted else { continue }
            if let row = makeBookmarkSuggestion(tab) {
                target.append(row)
            }
        }
    }

    private func makeOpenTabSuggestion(_ tab: Tab, queryTokens: [String]) -> LauncherSuggestion? {
        guard tabManager != nil else {
            return nil
        }
        return LauncherSuggestion(
            id: tab.id,
            type: .openedTab,
            title: tab.title,
            url: tab.url,
            faviconURL: tab.favicon,
            faviconLocalFile: tab.faviconLocalFile,
            queryTokens: queryTokens,
            action: { [weak self] in
                self?.openOrSplitExistingTab(tab)
            }
        )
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

    private func makeOpenURLSuggestion(title: String, url: URL, queryTokens: [String] = []) -> LauncherSuggestion {
        LauncherSuggestion(
            id: LauncherSuggestion.stableID(namespace: "open-url", key: url.absoluteString),
            type: .suggestedLink,
            section: .topHit,
            title: title,
            url: url,
            queryTokens: queryTokens,
            action: { [weak self] in
                self?.openResolvedURL(url)
            }
        )
    }

    private func makeTopHitSuggestion(from completion: InlineCompletion, queryTokens: [String] = []) -> LauncherSuggestion {
        let targetURL = completion.targetURL
        return LauncherSuggestion(
            id: LauncherSuggestion.stableID(namespace: "top-hit", key: targetURL.absoluteString),
            type: .suggestedLink,
            section: .topHit,
            title: completion.title,
            url: targetURL,
            faviconURL: completion.faviconURL,
            faviconLocalFile: completion.faviconLocalFile,
            queryTokens: queryTokens,
            action: { [weak self] in
                self?.openResolvedURL(targetURL)
            }
        )
    }

    private func appendOpenURLSuggestionIfNeeded(
        _ text: String,
        queryTokens: [String] = [],
        into target: inout [LauncherSuggestion]
    ) {
        guard let url = resolvedExplicitURL(from: text) else { return }
        target.append(makeOpenURLSuggestion(title: text, url: url, queryTokens: queryTokens))
    }

    private func appendSearchWithDefaultEngineSuggestion(
        _ text: String,
        queryTokens: [String] = [],
        into target: inout [LauncherSuggestion]
    ) {
        guard let tabManager else { return }
        let containerId = tabManager.activeContainer?.id
        let searchEngine = searchEngineService.getDefaultSearchEngine(for: containerId)
        let engineName = searchEngine?.name ?? "Google"
        target.append(
            LauncherSuggestion(
                id: LauncherSuggestion.stableID(namespace: "default-search", key: engineName),
                type: .suggestedQuery,
                title: "\(text) - \(engineName)",
                queryTokens: queryTokens,
                action: { [weak self] in self?.onSubmit?(nil) }
            )
        )
    }

    private func makeHistorySuggestion(_ history: HistoryMatch, queryTokens: [String]) -> LauncherSuggestion? {
        guard let tabManager, let historyManager, let privacyMode else { return nil }
        let navigateCurrent = self.navigateInCurrentTab
        return LauncherSuggestion(
            id: history.id,
            type: .suggestedLink,
            title: history.title,
            url: history.url,
            faviconURL: history.faviconURL,
            faviconLocalFile: history.faviconLocalFile,
            queryTokens: queryTokens,
            action: { [weak self] in
                self?.openResolvedURL(history.url)
            }
        )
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
