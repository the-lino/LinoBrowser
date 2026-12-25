import Foundation
import SwiftData
@testable import Lino
import Testing

@Suite(.serialized)
struct LauncherAutocompleteTests {
    private func makeHistory(
        url urlString: String,
        title: String,
        visitCount: Int = 1,
        secondsAgo: TimeInterval = 60
    ) throws -> HistoryMatch {
        let url = try #require(URL(string: urlString))
        return HistoryMatch(
            url: url,
            title: title,
            faviconURL: url,
            lastAccessedAt: Date().addingTimeInterval(-secondsAgo),
            visitCount: visitCount
        )
    }

    @Test func multiTokenAndFrecencyRankingPromotesRootAndFrequentHost() throws {
        let now = Date()
        let subpageRecent = try makeHistory(
            url: "https://linux.do/t/topic/3365745/19",
            title: "【开源推广】让你的 Gemini web 成为本地 agent",
            visitCount: 1,
            secondsAgo: 30
        )
        let rootFrequent = try makeHistory(
            url: "https://linux.do/",
            title: "LINUX DO - 新的理想型社区",
            visitCount: 25,
            secondsAgo: 3600 * 6
        )
        let unrelatedRecent = try makeHistory(
            url: "https://example.com/blog/linux-notes",
            title: "Linux Notes",
            visitCount: 1,
            secondsAgo: 10
        )

        let matched = LauncherSuggestionRanker.matchHistory(
            [subpageRecent, rootFrequent, unrelatedRecent],
            query: "linux"
        )
        let ranked = LauncherSuggestionRanker.rankAndDeduplicateHistory(
            matched,
            query: "linux",
            limit: 5,
            now: now
        )

        #expect(ranked.first?.urlString == "https://linux.do/")

        // Multi-token match ("linux gemini") finds the topic across URL + title
        let multiTokenMatches = LauncherSuggestionRanker.matchHistory(
            [subpageRecent, rootFrequent, unrelatedRecent],
            query: "linux gemini"
        )
        #expect(multiTokenMatches.count == 1)
        #expect(multiTokenMatches.first?.urlString == "https://linux.do/t/topic/3365745/19")
    }

    @Test func deduplicatesPaginatedThreadsCanonicalURLsAndCapsPerHost() throws {
        let now = Date()
        let sameTitle = "【开源推广】让你的 Gemini web 成为能操作你本地电脑的 agent - 开发调优 - LINUX DO"
        let items = try [
            makeHistory(url: "https://linux.do/", title: "LINUX DO", visitCount: 20, secondsAgo: 120),
            makeHistory(url: "http://www.linux.do", title: "LINUX DO", visitCount: 2, secondsAgo: 300),
            makeHistory(url: "https://linux.do/t/topic/3365745/19", title: sameTitle, visitCount: 1, secondsAgo: 10),
            makeHistory(url: "https://linux.do/t/topic/3365745/13", title: sameTitle, visitCount: 1, secondsAgo: 20),
            makeHistory(url: "https://linux.do/t/topic/3365745/6", title: sameTitle, visitCount: 1, secondsAgo: 30),
            makeHistory(url: "https://linux.do/t/topic/3365745/5", title: sameTitle, visitCount: 1, secondsAgo: 40),
            makeHistory(url: "https://linux.do/t/topic/999/1", title: "Another linux topic", visitCount: 1, secondsAgo: 50),
            makeHistory(url: "https://linux.do/t/topic/888/1", title: "Third linux topic", visitCount: 1, secondsAgo: 60),
            makeHistory(url: "https://archlinux.org/", title: "Arch Linux", visitCount: 5, secondsAgo: 200)
        ]

        let ranked = LauncherSuggestionRanker.rankAndDeduplicateHistory(
            items,
            query: "linux",
            limit: 10,
            maxSubpagesPerHost: 2,
            now: now
        )

        // http://www.linux.do and https://linux.do/ collapse into one
        let rootMatches = ranked.filter { LauncherSuggestionRanker.canonicalURLKey(for: $0.url) == "linux.do" }
        #expect(rootMatches.count == 1)

        // All 4 /t/topic/3365745/* entries with identical title collapse into 1
        let topicMatches = ranked.filter { $0.urlString.contains("/t/topic/3365745/") }
        #expect(topicMatches.count == 1)
        #expect(topicMatches.first?.urlString == "https://linux.do/t/topic/3365745/19")

        // Per-host subpage cap (2) prevents linux.do subpages from crowding out archlinux.org
        let linuxDoSubpages = ranked.filter {
            LauncherSuggestionRanker.strippedHost(for: $0.url) == "linux.do" && $0.url.path != "/"
        }
        #expect(linuxDoSubpages.count == 2)
        #expect(ranked.contains { $0.urlString == "https://archlinux.org/" })
    }

    @Test func findsInlineCompletionForHostPrefixAndSkipsMultiWordQueries() throws {
        let root = try makeHistory(url: "https://linux.do/", title: "LINUX DO", visitCount: 12, secondsAgo: 60)
        let topic = try makeHistory(
            url: "https://linux.do/t/topic/3365745/19",
            title: "Gemini Agent",
            visitCount: 1,
            secondsAgo: 10
        )

        let completion = LauncherSuggestionRanker.findInlineCompletion(
            for: "linux",
            tabs: [],
            histories: [root, topic]
        )
        #expect(completion?.suffix == ".do/")
        #expect(completion?.targetURL.absoluteString == "https://linux.do/")

        // Multi-word queries must never trigger inline autocomplete
        let multiWord = LauncherSuggestionRanker.findInlineCompletion(
            for: "linux mint",
            tabs: [],
            histories: [root, topic]
        )
        #expect(multiWord == nil)

        // Path-level prefix completion
        let pathCompletion = LauncherSuggestionRanker.findInlineCompletion(
            for: "linux.do/t",
            tabs: [],
            histories: [root, topic]
        )
        #expect(pathCompletion?.suffix == "/topic/3365745/19")
        #expect(pathCompletion?.targetURL.absoluteString == "https://linux.do/t/topic/3365745/19")
    }

    @Test func filtersDuplicateRemoteSuggestionsMatchingTypedQuery() {
        let filtered = LauncherSuggestionRanker.filterRemoteSuggestions(
            ["linuxdo", "linux", "LINUX", "linux mint", "linuxdo", "  "],
            excludingQuery: "linux",
            existingTitles: ["linux - Google"],
            limit: 4
        )
        #expect(filtered == ["linuxdo", "linux mint"])
    }

    @Test func formatsDisplayURLAndEncodesSpecialQueryCharacters() throws {
        let root = try #require(URL(string: "https://www.linux.do/"))
        #expect(LauncherSuggestionRanker.displayURL(for: root) == "linux.do")

        let topic = try #require(URL(string: "https://linux.do/t/topic/3365745/19"))
        #expect(LauncherSuggestionRanker.displayURL(for: topic) == "linux.do/t/topic/3365745/19")

        let service = SearchEngineService()
        let google = try #require(service.getSearchEngine(.google))
        let searchURL = try #require(service.createSearchURL(for: google, query: "C++ & Swift"))
        #expect(searchURL.absoluteString.contains("C%2B%2B%20%26%20Swift"))
    }

    @Test @MainActor func reorderTabsMovesDirectlyToTargetAcrossMultipleRows() throws {
        let modelContainer = try ModelConfiguration.createLinoContainer(isPrivate: true)
        let modelContext = ModelContext(modelContainer)
        let container = TabContainer(name: "Main", emoji: "🌐")
        modelContext.insert(container)

        let url = try #require(URL(string: "https://example.com"))
        let tabA = Tab(url: url, title: "A", container: container, type: .normal, order: 4, isPrivate: true)
        let tabB = Tab(url: url, title: "B", container: container, type: .normal, order: 3, isPrivate: true)
        let tabC = Tab(url: url, title: "C", container: container, type: .normal, order: 2, isPrivate: true)
        let tabD = Tab(url: url, title: "D", container: container, type: .normal, order: 1, isPrivate: true)
        container.tabs.append(contentsOf: [tabA, tabB, tabC, tabD])

        func orderedTitles() -> [String] {
            container.tabs.filter { $0.type == .normal }.sorted { $0.order > $1.order }.map(\.title)
        }

        // Drag A down onto C -> [B, C, A, D]
        container.reorderTabs(from: tabA, to: tabC)
        #expect(orderedTitles() == ["B", "C", "A", "D"])

        // Drag D up onto B -> [D, B, C, A]
        container.reorderTabs(from: tabD, to: tabB)
        #expect(orderedTitles() == ["D", "B", "C", "A"])

        // Move C to end of pinned section
        container.moveTabToEndOfSection(tabC, section: .pinned)
        #expect(tabC.type == .pinned)
        #expect(orderedTitles() == ["D", "B", "A"])

        // Move A to start of pinned section (simulating dragging downward from above)
        container.moveTabToSection(tabA, section: .pinned, atStart: true)
        let pinnedTitles = container.tabs.filter { $0.type == .pinned }.sorted { $0.order > $1.order }.map(\.title)
        #expect(pinnedTitles == ["A", "C"])
    }

    @Test func dragCoordinatorThrottlesCrossSectionBounce() {
        let coordinator = TabDragCoordinator()
        #expect(coordinator.shouldAllowSectionChange(now: 1.0) == true)
        #expect(coordinator.shouldAllowSectionChange(now: 1.1) == false)
        #expect(coordinator.shouldAllowSectionChange(now: 1.35) == true)

        coordinator.reset()
        #expect(coordinator.shouldAllowSectionChange(now: 1.36) == true)
    }

    @Test func rankHistoryRemainsFastAtLargeScale() throws {
        let now = Date()
        let favicon = try #require(URL(string: "https://example.com/favicon.ico"))
        var items: [HistoryMatch] = []
        items.reserveCapacity(5000)
        for idx in 0..<5000 {
            let host = idx % 25 == 0 ? "chatgpt.com" : "site\(idx % 200).example.org"
            let url = try #require(URL(string: "https://\(host)/thread/\(idx)"))
            items.append(HistoryMatch(
                url: url,
                title: idx % 25 == 0 ? "ChatGPT Session \(idx)" : "Article \(idx)",
                faviconURL: favicon,
                lastAccessedAt: now.addingTimeInterval(-Double(idx * 60)),
                visitCount: (idx % 12) + 1
            ))
        }
        let rootChatGPT = try #require(URL(string: "https://chatgpt.com/"))
        items.append(HistoryMatch(
            url: rootChatGPT,
            title: "ChatGPT",
            faviconURL: favicon,
            lastAccessedAt: now,
            visitCount: 80
        ))

        let sample = try #require(items.last)
        #expect(sample.normalizedHost == "chatgpt.com")
        #expect(sample.isRootURL == true)

        let t0 = CFAbsoluteTimeGetCurrent()
        let matched = LauncherSuggestionRanker.matchHistory(items, query: "chatgpt")
        let ranked = LauncherSuggestionRanker.rankAndDeduplicateHistory(matched, query: "chatgpt", limit: 12, now: now)
        let elapsedMs = (CFAbsoluteTimeGetCurrent() - t0) * 1000.0

        #expect(ranked.first?.url == rootChatGPT)
        #expect(ranked.count <= 12)
        #expect(elapsedMs < 250.0, "Expected 5k-entry ranking well under 250ms, took \(elapsedMs)ms")
    }

    @Test func demotesSearchEngineResultPagesBelowRealSitesAndRoot() throws {
        let now = Date()
        let googleRoot = try makeHistory(
            url: "https://google.com/",
            title: "Google",
            visitCount: 5,
            secondsAgo: 3600
        )
        let googleSERP = try makeHistory(
            url: "https://www.google.com/search?client=safari&q=test",
            title: "test - Google 搜索",
            visitCount: 1,
            secondsAgo: 10
        )
        let gemini = try makeHistory(
            url: "https://gemini.google.com/app",
            title: "Google Gemini",
            visitCount: 5,
            secondsAgo: 120
        )

        let ranked = LauncherSuggestionRanker.rankAndDeduplicateHistory(
            [googleSERP, gemini, googleRoot],
            query: "google",
            limit: 5,
            now: now
        )
        #expect(ranked.count == 3)
        #expect(ranked[0].urlString == "https://google.com/")
        #expect(ranked[1].urlString == "https://gemini.google.com/app")
        #expect(ranked[2].urlString == "https://www.google.com/search?client=safari&q=test")
    }

    @Test func filtersRedirectWrappersAndPrefersCleanPagesOverLongQueryURLs() throws {
        let now = Date()
        let redirect = try makeHistory(
            url: "https://www.google.com/url?sa=t&source=web&rct=j&url=https%3A%2F%2Fexample.com&opi=89978449",
            title: "google.com",
            visitCount: 50,
            secondsAgo: 5
        )
        let flightsQuery = try makeHistory(
            url: "https://www.google.com/travel/flights?client=safari&tfs=CBwQAhopEgoyMDI2LTEyLTI1agcIARIDU0hB&hl=zh-CN&gl=cn&curr=CNY&extra=1FRQWhvRFZWTkVPREJ3K1BzRQ",
            title: "从上海到佳木斯市 | Google 机票",
            visitCount: 1,
            secondsAgo: 10
        )
        let gemini = try makeHistory(
            url: "https://gemini.google.com/app",
            title: "Google Gemini",
            visitCount: 12,
            secondsAgo: 60
        )
        let flow = try makeHistory(
            url: "https://flow.google.com/",
            title: "Google Flow",
            visitCount: 8,
            secondsAgo: 120
        )

        let matched = LauncherSuggestionRanker.matchHistory([redirect, flightsQuery, gemini, flow], query: "google")
        #expect(!matched.contains { $0.urlString.contains("/url?") })

        let ranked = LauncherSuggestionRanker.rankAndDeduplicateHistory(matched, query: "google", limit: 5, now: now)
        #expect(ranked.first?.urlString == "https://gemini.google.com/app" || ranked.first?.urlString == "https://flow.google.com/")
        #expect(ranked.last?.urlString == flightsQuery.urlString)

        // Tracking params stripped in displayURL
        let cleanDisplay = LauncherSuggestionRanker.displayURL(for: flightsQuery.url)
        #expect(!cleanDisplay.contains("client=safari"))
    }

    @Test func tabSearchRewardsCombinedHostAndTitleMatch() throws {
        let now = Date()
        let geminiURL = try #require(URL(string: "https://gemini.google.com/app"))
        let flowURL = try #require(URL(string: "https://labs.google/fx/tools/flow"))
        let geminiScore = try #require(LauncherSuggestionRanker.scoreTabSearch(
            title: "Google Gemini",
            url: geminiURL,
            lastAccessedAt: now.addingTimeInterval(-120),
            query: "google",
            now: now
        ))
        let flowScore = try #require(LauncherSuggestionRanker.scoreTabSearch(
            title: "Google Flow - Nov 23 - 16:17",
            url: flowURL,
            lastAccessedAt: now.addingTimeInterval(-120),
            query: "google",
            now: now
        ))
        #expect(geminiScore >= flowScore)
    }

    @Test @MainActor func newTabAfterClosingUsesMaxOrderAndSidebarSortBreaksTies() throws {
        let modelContainer = try ModelConfiguration.createLinoContainer(isPrivate: true)
        let modelContext = ModelContext(modelContainer)
        let container = TabContainer(name: "Main", emoji: "🌐")
        modelContext.insert(container)

        let url = try #require(URL(string: "https://example.com"))
        let tab1 = Tab(url: url, title: "Oldest", container: container, type: .normal, order: 1, isPrivate: true)
        let tab2 = Tab(url: url, title: "HighOrder", container: container, type: .normal, order: 10, isPrivate: true)
        container.tabs.append(contentsOf: [tab1, tab2])
        try modelContext.save()

        let historyManager = HistoryManager(modelContainer: modelContainer, modelContext: modelContext)
        let downloadManager = DownloadManager(modelContainer: modelContainer, modelContext: modelContext)
        let tabManager = TabManager(
            modelContainer: modelContainer,
            modelContext: modelContext,
            mediaController: MediaController(),
            startBackgroundMaintenance: false
        )
        tabManager.suppressesWebViewCreation = true
        tabManager.activateContainer(container, activateLastAccessedTab: false)

        let opened = try #require(tabManager.openTab(
            url: url,
            historyManager: historyManager,
            downloadManager: downloadManager,
            focusAfterOpening: false,
            isPrivate: true
        ))
        #expect(opened.order == 11)

        // Deterministic tie-breaking when two tabs share the same order
        let older = Tab(url: url, title: "Older", container: container, type: .normal, order: 5, isPrivate: true)
        older.createdAt = Date(timeIntervalSince1970: 100)
        let newer = Tab(url: url, title: "Newer", container: container, type: .normal, order: 5, isPrivate: true)
        newer.createdAt = Date(timeIntervalSince1970: 200)
        #expect(Tab.sidebarSortOrder(newer, older) == true)
        #expect(Tab.sidebarSortOrder(older, newer) == false)
    }

    @Test func unifiedBlendingInterleavesSearchAndLocalMatchesWithCaps() throws {
        let now = Date()
        let strongHistory = try makeHistory(
            url: "https://gemini.google.com/app",
            title: "Google Gemini",
            visitCount: 25,
            secondsAgo: 120
        )
        let weakHistory = try makeHistory(
            url: "https://mail.google.com/mail/u/0?foo=bar",
            title: "Old Thread",
            visitCount: 1,
            secondsAgo: 86400 * 20
        )
        let serpHistory = try makeHistory(
            url: "https://www.google.com/search?q=google",
            title: "google - Google Search",
            visitCount: 10,
            secondsAgo: 30
        )

        // Search-intent query: remote search suggestions beat weak/SERP history,
        // while a strong exact-match bookmark interleaves near the top.
        let bookmarkScore = LauncherSuggestionRanker.unifiedTabScore(
            rawScore: 760,
            tokenCount: 1,
            isBookmark: true,
            isFavorite: true,
            isNavigationIntent: false
        )
        let remote0 = LauncherSuggestionRanker.unifiedRemoteSearchScore(rank: 0, isNavigationIntent: false)
        let remote1 = LauncherSuggestionRanker.unifiedRemoteSearchScore(rank: 1, isNavigationIntent: false)
        let weakHistScore = LauncherSuggestionRanker.unifiedHistoryScore(
            weakHistory,
            tokens: ["google"],
            fullQuery: "google",
            isNavigationIntent: false,
            now: now
        )
        let serpScore = LauncherSuggestionRanker.unifiedHistoryScore(
            serpHistory,
            tokens: ["google"],
            fullQuery: "google",
            isNavigationIntent: false,
            now: now
        )
        let strongHistScore = LauncherSuggestionRanker.unifiedHistoryScore(
            strongHistory,
            tokens: ["google"],
            fullQuery: "google",
            isNavigationIntent: true,
            now: now
        )

        #expect(bookmarkScore > remote0)
        #expect(remote0 > remote1)
        #expect(remote1 > weakHistScore)
        #expect(weakHistScore > serpScore)
        #expect(strongHistScore > serpScore)

        let blended = LauncherSuggestionRanker.blendCandidates(
            [
                .init(kind: .history, score: weakHistScore, canonicalURLKey: "mail.google.com/mail/u/0", payload: "weak-history"),
                .init(kind: .history, score: serpScore, canonicalURLKey: "google.com/search", payload: "serp"),
                .init(kind: .remoteSearch, score: remote0, canonicalURLKey: nil, payload: "remote-0"),
                .init(kind: .remoteSearch, score: remote1, canonicalURLKey: nil, payload: "remote-1"),
                .init(kind: .bookmark, score: bookmarkScore, canonicalURLKey: "gemini.google.com/app", payload: "bookmark-gemini"),
                // Duplicate canonical URL from history must be deduplicated against the bookmark.
                .init(kind: .history, score: strongHistScore, canonicalURLKey: "gemini.google.com/app", payload: "dup-history")
            ],
            maxTotal: 4
        )

        #expect(blended == ["bookmark-gemini", "remote-0", "remote-1", "weak-history"])
    }
}
