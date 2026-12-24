import Foundation
import SwiftData
@testable import Lino
import Testing

@Suite(.serialized)
struct LauncherBookmarksAndPinyinTests {
    @MainActor
    private func makeInMemoryModelStack() throws -> (ModelContainer, ModelContext) {
        let container = try ModelConfiguration.createLinoContainer(isPrivate: true)
        return (container, ModelContext(container))
    }

    @Test func pinyinIndexExtractsInitialsAndFullPinyinWithASCIIFastPath() {
        let ascii = PinyinSearchIndex.keys(for: "GitHub Issues")
        #expect(ascii.isEmpty)

        let zhihu = PinyinSearchIndex.keys(for: "知乎 - 有问题，就会有答案")
        #expect(zhihu.initials.hasPrefix("zh"))
        #expect(zhihu.full.hasPrefix("zhihu"))
        #expect(PinyinSearchIndex.matches(text: "知乎 - 有问题，就会有答案", token: "zh"))
        #expect(PinyinSearchIndex.matches(text: "知乎 - 有问题，就会有答案", token: "zhihu"))

        let bilibili = PinyinSearchIndex.keys(for: "哔哩哔哩 (゜-゜)つロ 干杯~")
        #expect(bilibili.initials.hasPrefix("blbl"))
        #expect(bilibili.full.hasPrefix("bilibili"))
        #expect(PinyinSearchIndex.matches(text: "哔哩哔哩", token: "blbl"))
        #expect(PinyinSearchIndex.matches(text: "微信读书", token: "wxds"))
    }

    @Test func historyMatcherSupportsChinesePinyinInitialsAndFullPinyin() throws {
        let zhihuURL = try #require(URL(string: "https://www.zhihu.com/"))
        let githubURL = try #require(URL(string: "https://github.com/"))
        let items = [
            HistoryMatch(url: zhihuURL, title: "知乎 - 有问题，就会有答案", faviconURL: zhihuURL, lastAccessedAt: Date(), visitCount: 5),
            HistoryMatch(url: githubURL, title: "GitHub", faviconURL: githubURL, lastAccessedAt: Date(), visitCount: 10)
        ]

        let byInitials = LauncherSuggestionRanker.matchHistory(items, query: "zh")
        #expect(byInitials.count == 1)
        #expect(byInitials.first?.url == zhihuURL)

        let byFull = LauncherSuggestionRanker.matchHistory(items, query: "zhihu")
        #expect(byFull.count == 1)
        #expect(byFull.first?.url == zhihuURL)
    }

    @Test @MainActor func emptyQueryShowsAllBookmarksInActiveSpaceSortedByRecentWithoutCap() throws {
        let (modelContainer, modelContext) = try makeInMemoryModelStack()
        let spaceA = TabContainer(name: "Work", emoji: "💼")
        let spaceB = TabContainer(name: "Personal", emoji: "🏠")
        modelContext.insert(spaceA)
        modelContext.insert(spaceB)

        let now = Date()
        // Add 55 bookmarks (mix of .fav and .pinned) in Space A to prove no 8- or 40-item cap.
        for i in 0..<55 {
            let url = try #require(URL(string: "https://bookmark\(i).example.com/"))
            let tab = Tab(
                url: url,
                title: "Bookmark \(i)",
                container: spaceA,
                type: i % 3 == 0 ? .fav : .pinned,
                order: i,
                isPrivate: false
            )
            // Higher index = more recently used.
            tab.lastAccessedAt = now.addingTimeInterval(TimeInterval(-1000 + i))
            modelContext.insert(tab)
            spaceA.tabs.append(tab)
        }

        // Add normal tab in Space A and bookmark in Space B (neither should appear as Space A bookmarks).
        let normalTab = Tab(
            url: try #require(URL(string: "https://normal.example.com/")),
            title: "Normal Tab",
            container: spaceA,
            type: .normal,
            order: 100,
            isPrivate: false
        )
        modelContext.insert(normalTab)
        spaceA.tabs.append(normalTab)

        let otherSpaceBookmark = Tab(
            url: try #require(URL(string: "https://other-space.example.com/")),
            title: "Other Space Bookmark",
            container: spaceB,
            type: .pinned,
            order: 0,
            isPrivate: false
        )
        modelContext.insert(otherSpaceBookmark)
        spaceB.tabs.append(otherSpaceBookmark)
        try modelContext.save()

        let historyManager = HistoryManager(modelContainer: modelContainer, modelContext: modelContext)
        let downloadManager = DownloadManager(modelContainer: modelContainer, modelContext: modelContext)
        let mediaController = MediaController()
        let tabManager = TabManager(
            modelContainer: modelContainer,
            modelContext: modelContext,
            mediaController: mediaController,
            startBackgroundMaintenance: false
        )
        tabManager.activateContainer(spaceA, activateLastAccessedTab: false)

        let vm = LauncherViewModel()
        vm.configure(
            tabManager: tabManager,
            historyManager: historyManager,
            downloadManager: downloadManager,
            appState: AppState(),
            privacyMode: PrivacyMode(isPrivate: false),
            onSubmit: { _ in },
            showBookmarksOnEmptyQuery: true
        )

        vm.searchHandler("")

        let bookmarkRows = vm.suggestions.filter { $0.type == .bookmark }
        #expect(bookmarkRows.count == 55)
        #expect(bookmarkRows.first?.title == "Bookmark 54")
        #expect(bookmarkRows.last?.title == "Bookmark 0")
        #expect(!vm.suggestions.contains { $0.title == "Other Space Bookmark" })
        #expect(!vm.suggestions.contains { $0.title == "Normal Tab" })
        // Search + AI entries follow bookmarks on empty query.
        #expect(vm.suggestions.contains { $0.section == .search })
        #expect(vm.suggestions.contains { $0.section == .ai })
        #expect(vm.focusedElement == bookmarkRows.first?.id)

        // URLBar mode (showBookmarksOnEmptyQuery: false) stays compact without full bookmark list.
        vm.showBookmarksOnEmptyQuery = false
        vm.searchHandler("")
        #expect(vm.suggestions.filter { $0.type == .bookmark }.isEmpty)
        #expect(vm.suggestions.contains { $0.section == .search })
    }

    @Test @MainActor func nonEmptyQueryMatchesPinyinAndGroupsBookmarksBeforeHistoryAndSearch() async throws {
        let (modelContainer, modelContext) = try makeInMemoryModelStack()
        let space = TabContainer(name: "Main", emoji: "🚀")
        modelContext.insert(space)

        let zhihuURL = try #require(URL(string: "https://www.zhihu.com/"))
        let zhihuTab = Tab(
            url: zhihuURL,
            title: "知乎 - 有问题，就会有答案",
            container: space,
            type: .fav,
            order: 1,
            isPrivate: false
        )
        modelContext.insert(zhihuTab)
        space.tabs.append(zhihuTab)

        let zhuanlanURL = try #require(URL(string: "https://zhuanlan.zhihu.com/p/123"))
        let historyEntry = History(
            url: zhuanlanURL,
            title: "知乎专栏技术文章",
            faviconURL: zhuanlanURL,
            createdAt: Date(),
            lastAccessedAt: Date(),
            visitCount: 3,
            containerID: space.id,
            container: nil
        )
        modelContext.insert(historyEntry)
        try modelContext.save()

        let historyManager = HistoryManager(modelContainer: modelContainer, modelContext: modelContext)
        let downloadManager = DownloadManager(modelContainer: modelContainer, modelContext: modelContext)
        let mediaController = MediaController()
        let tabManager = TabManager(
            modelContainer: modelContainer,
            modelContext: modelContext,
            mediaController: mediaController,
            startBackgroundMaintenance: false
        )
        tabManager.activateContainer(space, activateLastAccessedTab: false)

        let vm = LauncherViewModel()
        vm.configure(
            tabManager: tabManager,
            historyManager: historyManager,
            downloadManager: downloadManager,
            appState: AppState(),
            privacyMode: PrivacyMode(isPrivate: false),
            onSubmit: { _ in }
        )

        vm.currentText = "zh"
        vm.searchHandler("zh")

        // Wait briefly for localSearchTask (HistoryStoreActor) to complete.
        for _ in 0..<40 {
            if vm.suggestions.contains(where: { $0.type == .bookmark }) {
                break
            }
            try await Task.sleep(nanoseconds: 20_000_000)
        }

        let bookmarkIdx = vm.suggestions.firstIndex { $0.section == .bookmarks }
        let historyIdx = vm.suggestions.firstIndex { $0.section == .history }
        let searchIdx = vm.suggestions.firstIndex { $0.section == .search }

        let bIdx = try #require(bookmarkIdx)
        let sIdx = try #require(searchIdx)
        #expect(vm.suggestions[bIdx].title.contains("知乎"))
        #expect(bIdx < sIdx)
        if let hIdx = historyIdx {
            #expect(bIdx < hIdx)
            #expect(hIdx < sIdx)
        }
    }
}
