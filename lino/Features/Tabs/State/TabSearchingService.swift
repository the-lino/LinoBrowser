import SwiftData
import SwiftUI

// MARK: - Tab Searching Providing

protocol TabSearchingProviding {
    func search(
        _ text: String,
        activeContainer: TabContainer?,
        modelContext: ModelContext
    ) -> [Tab]

    func bookmarks(in activeContainer: TabContainer?) -> [Tab]
}

// MARK: - Tab Searching Service

final class TabSearchingService: TabSearchingProviding {
    func bookmarks(in activeContainer: TabContainer?) -> [Tab] {
        guard let activeContainer else { return [] }
        return activeContainer.tabs
            .filter { $0.type == .fav || $0.type == .pinned }
            .sorted { lhs, rhs in
                let lhsDate = lhs.lastAccessedAt ?? .distantPast
                let rhsDate = rhs.lastAccessedAt ?? .distantPast
                if lhsDate != rhsDate {
                    return lhsDate > rhsDate
                }
                if lhs.type != rhs.type {
                    return lhs.type == .fav
                }
                return Tab.sidebarSortOrder(lhs, rhs)
            }
    }

    func search(
        _ text: String,
        activeContainer: TabContainer? = nil,
        modelContext: ModelContext
    ) -> [Tab] {
        guard let activeContainer else { return [] }
        let trimmedText = text.trimmingCharacters(in: .whitespaces)
        let now = Date()

        if trimmedText.isEmpty {
            return bookmarks(in: activeContainer)
        }

        var scoredBookmarks: [(tab: Tab, score: Double)] = []
        var scoredNormal: [(tab: Tab, score: Double)] = []

        for tab in activeContainer.tabs {
            guard let score = LauncherSuggestionRanker.scoreTabSearch(
                title: tab.title,
                url: tab.url,
                lastAccessedAt: tab.lastAccessedAt,
                query: trimmedText,
                now: now
            ) else { continue }

            if tab.type == .fav || tab.type == .pinned {
                scoredBookmarks.append((tab, score))
            } else {
                scoredNormal.append((tab, score))
            }
        }

        scoredBookmarks.sort { lhs, rhs in
            if lhs.score != rhs.score { return lhs.score > rhs.score }
            let lhsDate = lhs.tab.lastAccessedAt ?? .distantPast
            let rhsDate = rhs.tab.lastAccessedAt ?? .distantPast
            if lhsDate != rhsDate { return lhsDate > rhsDate }
            return Tab.sidebarSortOrder(lhs.tab, rhs.tab)
        }
        scoredNormal.sort { lhs, rhs in
            if lhs.score != rhs.score { return lhs.score > rhs.score }
            let lhsDate = lhs.tab.lastAccessedAt ?? .distantPast
            let rhsDate = rhs.tab.lastAccessedAt ?? .distantPast
            if lhsDate != rhsDate { return lhsDate > rhsDate }
            return Tab.sidebarSortOrder(lhs.tab, rhs.tab)
        }

        // Never truncate matching bookmarks; keep normal tab matches reasonably bounded.
        return scoredBookmarks.map(\.tab) + scoredNormal.prefix(40).map(\.tab)
    }
}
