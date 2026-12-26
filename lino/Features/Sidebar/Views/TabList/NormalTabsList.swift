import SwiftData
import SwiftUI

struct NormalTabsList: View {
    let tabs: [Tab]
    @Binding var draggedItem: UUID?
    var scrollGate: SidebarScrollGate?
    var dragCoordinator: TabDragCoordinator?
    let onDrag: (UUID) -> NSItemProvider
    let onSelect: (Tab) -> Void
    let onPinToggle: (Tab) -> Void
    let onFavoriteToggle: (Tab) -> Void
    let onClose: (Tab) -> Void
    let onDuplicate: (Tab) -> Void
    let onMoveToContainer:
        (
            Tab,
            TabContainer
        ) -> Void
    let onAddNewTab: () -> Void
    let containers: [TabContainer]
    @Environment(\.windowServices) private var windowServices
    @EnvironmentObject var tabManager: TabManager

    @State private var activeAgentTabIDs: Set<UUID> = []
    @State private var agentInterfaceEnabled: Bool = SettingsStore.shared.agentInterfaceEnabled
    @State private var showSpaceTabCount: Bool = SettingsStore.shared.showSpaceTabCount

    var body: some View {
        let activeTabID = tabManager.activeTab?.id
        LazyVStack(spacing: 8) {
            NewTabButton(
                openTabCount: showSpaceTabCount && !tabs.isEmpty ? tabs.count : nil,
                addNewTab: onAddNewTab
            )
            ForEach(tabs) { tab in
                TabItem(
                    tab: tab,
                    isSelected: activeTabID == tab.id,
                    isDragging: draggedItem == tab.id,
                    isAgentActive: agentInterfaceEnabled && activeAgentTabIDs.contains(tab.id),
                    scrollGate: scrollGate,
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
                    onPinToggle: { onPinToggle(tab) },
                    onFavoriteToggle: { onFavoriteToggle(tab) },
                    onClose: { onClose(tab) },
                    onDuplicate: { onDuplicate(tab) },
                    onMoveToContainer: { onMoveToContainer(tab, $0) },
                    availableContainers: containers
                )
                .equatable()
                .onDrag { onDrag(tab.id) }
                .onDrop(
                    of: [.text],
                    delegate: TabDropDelegate(
                        item: tab,
                        draggedItem: $draggedItem,
                        targetSection: .normal,
                        dragCoordinator: dragCoordinator,
                        modelContext: tabManager.modelContext
                    )
                )
            }
        }
        .onDrop(
            of: [.text],
            delegate: SectionDropDelegate(
                items: tabs,
                draggedItem: $draggedItem,
                targetSection: .normal,
                tabManager: tabManager,
                dragCoordinator: dragCoordinator
            )
        )
        .onAppear {
            activeAgentTabIDs = AgentActivityTracker.shared.activeTabIDs
            agentInterfaceEnabled = SettingsStore.shared.agentInterfaceEnabled
            showSpaceTabCount = SettingsStore.shared.showSpaceTabCount
        }
        .onReceive(AgentActivityTracker.shared.$activeTabIDs.removeDuplicates()) { ids in
            activeAgentTabIDs = ids
        }
        .onReceive(SettingsStore.shared.$agentInterfaceEnabled.removeDuplicates()) { enabled in
            agentInterfaceEnabled = enabled
        }
        .onReceive(SettingsStore.shared.$showSpaceTabCount.removeDuplicates()) { enabled in
            showSpaceTabCount = enabled
        }
    }
}
