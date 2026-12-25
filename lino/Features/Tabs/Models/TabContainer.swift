import Foundation
import SwiftData

// MARK: - TabContainer

@Model
class TabContainer: ObservableObject, Identifiable {
    var id: UUID
    var name: String
    var emoji: String
    var createdAt: Date
    var lastAccessedAt: Date
    var isEphemeral: Bool = false

    @Relationship(deleteRule: .cascade) var tabs: [Tab] = []
    @Relationship(deleteRule: .cascade) var folders: [Folder] = []
    @Relationship var history: [History] = []

    init(
        id: UUID = UUID(),
        name: String = "Default",
        isActive: Bool = true,
        emoji: String = "💩",
        isEphemeral: Bool = false
    ) {
        let nowDate = Date()
        self.id = id
        self.name = name
        self.emoji = emoji
        self.createdAt = nowDate
        self.lastAccessedAt = nowDate
        self.isEphemeral = isEphemeral
    }

    func reorderTabs(from: Tab, to: Tab) {
        guard from.id != to.id else { return }

        var sectionTabs = tabs
            .filter { $0.type == to.type }
            .sorted(by: Tab.sidebarSortOrder)

        guard let toIndex = sectionTabs.firstIndex(where: { $0.id == to.id }) else { return }

        if let fromIndex = sectionTabs.firstIndex(where: { $0.id == from.id }) {
            guard fromIndex != toIndex else { return }
            let moved = sectionTabs.remove(at: fromIndex)
            sectionTabs.insert(moved, at: toIndex)
        } else {
            sectionTabs.insert(from, at: toIndex)
        }

        let maxOrder = max(sectionTabs.count, sectionTabs.map(\.order).max() ?? sectionTabs.count)
        for (offset, tab) in sectionTabs.enumerated() {
            let newOrder = maxOrder - offset
            if tab.order != newOrder {
                tab.order = newOrder
            }
        }
    }

    func moveTabToEndOfSection(_ tab: Tab, section: TabSection) {
        moveTabToSection(tab, section: section, atStart: false)
    }

    func moveTabToSection(_ tab: Tab, section: TabSection, atStart: Bool) {
        let newType = tabType(for: section)
        let sectionTabs = tabs
            .filter { $0.type == newType && $0.id != tab.id }
            .sorted(by: Tab.sidebarSortOrder)

        if tab.type != newType {
            tab.type = newType
            switch newType {
            case .pinned, .fav:
                tab.savedURL = tab.url
            case .normal:
                tab.savedURL = nil
            }
        }

        if atStart, let maxOrder = sectionTabs.first?.order {
            if tab.order <= maxOrder {
                tab.order = maxOrder + 1
            }
        } else if !atStart, let minOrder = sectionTabs.last?.order {
            if tab.order >= minOrder {
                tab.order = minOrder - 1
            }
        } else {
            let maxOrder = tabs.map(\.order).max() ?? 0
            tab.order = maxOrder + 1
        }
    }
}
