import AppKit
import SwiftUI

struct FavTabsGrid: View {
    @Environment(\.theme) var theme
    @Environment(\.windowServices) private var windowServices
    @EnvironmentObject var tabManager: TabManager
    let tabs: [Tab]
    @Binding var draggedItem: UUID?
    var dragCoordinator: TabDragCoordinator?
    let onDrag: (UUID) -> NSItemProvider
    let selectedContainerId: String
    let onSelect: (Tab) -> Void
    let onFavoriteToggle: (Tab) -> Void
    let onClose: (Tab) -> Void
    let onDuplicate: (Tab) -> Void
    let onMoveToContainer:
        (
            Tab,
            TabContainer
        ) -> Void

    @State private var activeAgentTabIDs: Set<UUID> = []
    @State private var agentInterfaceEnabled: Bool = SettingsStore.shared.agentInterfaceEnabled

    private var adaptiveColumns: [GridItem] {
        let maxColumns = 3
        let columnCount = min(max(1, tabs.count), maxColumns)
        return Array(repeating: GridItem(spacing: 10), count: columnCount)
    }

    var body: some View {
        let activeTabID = tabManager.activeTab?.id
        let isDragActive = draggedItem != nil
        LazyVGrid(columns: adaptiveColumns, spacing: 10) {
            if tabs.isEmpty {
                EmptyFavTabItem()
            } else {
                ForEach(tabs) { tab in
                    FavTabItem(
                        tab: tab,
                        isSelected: activeTabID == tab.id,
                        isDragging: draggedItem == tab.id,
                        isAgentActive: agentInterfaceEnabled && activeAgentTabIDs.contains(tab.id),
                        onTap: { onSelect(tab) },
                        onRestoreActive: {
                            guard let windowServices else { return }
                            tab.restoreTransientState(
                                historyManager: windowServices.historyManager,
                                downloadManager: windowServices.downloadManager,
                                tabManager: windowServices.tabManager,
                                isPrivate: windowServices.privacyMode.isPrivate
                            )
                        },
                        onFavoriteToggle: { onFavoriteToggle(tab) },
                        onClose: { onClose(tab) },
                        onDuplicate: { onDuplicate(tab) },
                        onMoveToContainer: { onMoveToContainer(tab, $0) }
                    )
                    .equatable()
                    .onDrag { onDrag(tab.id) }
                    .overlay {
                        if isDragActive {
                            Color.clear
                                .onDrop(
                                    of: [.text],
                                    delegate: TabDropDelegate(
                                        item: tab,
                                        draggedItem: $draggedItem,
                                        targetSection: .fav,
                                        dragCoordinator: dragCoordinator,
                                        modelContext: tabManager.modelContext
                                    )
                                )
                        }
                    }
                }
            }
        }
        .animation(TabDragCoordinator.reorderAnimation, value: adaptiveColumns.count)
        .overlay {
            if isDragActive {
                Color.clear
                    .allowsHitTesting(false)
                    .onDrop(
                        of: [.text],
                        delegate: SectionDropDelegate(
                            items: tabs,
                            draggedItem: $draggedItem,
                            targetSection: .fav,
                            tabManager: tabManager,
                            dragCoordinator: dragCoordinator
                        )
                    )
            }
        }
        .onAppear {
            activeAgentTabIDs = AgentActivityTracker.shared.activeTabIDs
            agentInterfaceEnabled = SettingsStore.shared.agentInterfaceEnabled
        }
        .onReceive(AgentActivityTracker.shared.$activeTabIDs.removeDuplicates()) { ids in
            activeAgentTabIDs = ids
        }
        .onReceive(SettingsStore.shared.$agentInterfaceEnabled.removeDuplicates()) { enabled in
            agentInterfaceEnabled = enabled
        }
    }
}
