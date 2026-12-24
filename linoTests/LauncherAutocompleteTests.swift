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

    @Test func pinyinInitialsMatchChineseTitles() throws {
        let zhihu = try makeHistory(url: "https://www.zhihu.com/", title: "知乎 - 有问题，就会有答案", visitCount: 5, secondsAgo: 30)
        let bilibili = try makeHistory(url: "https://www.bilibili.com/", title: "哔哩哔哩", visitCount: 3, secondsAgo: 60)
        let github = try makeHistory(url: "https://github.com/", title: "GitHub", visitCount: 8, secondsAgo: 10)

        let zhMatches = LauncherSuggestionRanker.matchHistory([zhihu, bilibili, github], query: "zh")
        #expect(zhMatches.map(\.urlString) == ["https://www.zhihu.com/"])

        let fullPinyinMatches = LauncherSuggestionRanker.matchHistory([zhihu, bilibili, github], query: "zhihu")
        #expect(fullPinyinMatches.map(\.urlString) == ["https://www.zhihu.com/"])

        let blMatches = LauncherSuggestionRanker.matchHistory([zhihu, bilibili, github], query: "blbl")
        #expect(blMatches.map(\.urlString) == ["https://www.bilibili.com/"])
    }

    @Test @MainActor func emptyQueryShowsAllBookmarksSortedByRecencyAndSearchGroupsCorrectly() async throws {
        let modelContainer = try ModelConfiguration.createLinoContainer(isPrivate: true)
        let modelContext = ModelContext(modelContainer)
        let container = TabContainer(name: "Test", emoji: "📚")
        modelContext.insert(container)

        let now = Date()
        for idx in 0..<50 {
            let url = try #require(URL(string: "https://bookmark-\(idx).example.com/"))
            let tab = Tab(
                url: url,
                title: idx == 0 ? "知乎" : "Bookmark \(idx)",
                container: container,
                type: idx % 2 == 0 ? .pinned : .fav,
                order: idx,
                isPrivate: true
            )
            tab.lastAccessedAt = now.addingTimeInterval(Double(-idx * 60))
            container.tabs.append(tab)
        }
        let normalTab = Tab(
            url: try #require(URL(string: "https://normal.example.com/")),
            title: "Normal Tab",
            container: container,
            type: .normal,
            order: 100,
            isPrivate: true
        )
        container.tabs.append(normalTab)

        let historyManager = HistoryManager(modelContainer: modelContainer, modelContext: modelContext)
        let downloadManager = DownloadManager(modelContainer: modelContainer, modelContext: modelContext)
        let tabManager = TabManager(
            modelContainer: modelContainer,
            modelContext: modelContext,
            mediaController: MediaController()
        )
        tabManager.activeContainer = container
        let vm = LauncherViewModel()
        vm.configure(
            tabManager: tabManager,
            historyManager: historyManager,
            downloadManager: downloadManager,
            appState: AppState(),
            privacyMode: PrivacyMode(isPrivate: true),
            onSubmit: { _ in }
        )

        vm.searchHandler("")
        #expect(vm.suggestions.count == 50)
        #expect(vm.suggestions.first?.title == "知乎")
        #expect(vm.suggestions.last?.title == "Bookmark 49")

        vm.searchHandler("zh")
        try await Task.sleep(nanoseconds: 150_000_000)
        #expect(vm.suggestions.first?.title == "知乎")
        #expect(vm.suggestions.first?.isBookmark == true)
        #expect(vm.suggestions.last?.type == .suggestedQuery)
    }
}
