import SwiftData
import SwiftUI

struct NormalTabsList: View {
    let tabs: [Tab]
    @Binding var draggedItem: UUID?
    var scrollGate: SidebarScrollGate?
    var dragCoordinator: TabDragCoordinator?
    var selectedTabIDs: Set<UUID> = []
    let onDrag: (UUID) -> NSItemProvider
    let onSelect: (Tab) -> Void
    var onTileSelected: ((SplitLayoutPreset) -> Void)? = nil
    var onClearSelection: (() -> Void)? = nil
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
    @State private var splitRevision: UInt64 = 0

    var body: some View {
        let activeTab = tabManager.activeTab
        let activeTabID = activeTab?.id
        let spaceID = tabs.first?.container.id ?? tabManager.activeContainer?.id
        let allSpaceTabs = tabManager.activeContainer?.tabs ?? tabs
        let splitGroups = spaceID.map { tabManager.splitViewStore.groups(for: $0) } ?? []
        let rows = SidebarSplitRowBuilder.buildRows(
            sectionTabs: tabs,
            allSpaceTabs: allSpaceTabs,
            groups: splitGroups,
            section: .normal
        )
        let _ = splitRevision

        let isDragActive = draggedItem != nil
        LazyVStack(spacing: 8) {
            NewTabButton(
                openTabCount: showSpaceTabCount && !tabs.isEmpty ? tabs.count : nil,
                addNewTab: onAddNewTab
            )
            ForEach(rows) { row in
                switch row {
                case let .split(group, splitTabs):
                    SplitTabCapsuleItem(
                        group: group,
                        tabs: splitTabs,
                        activeTabID: activeTabID,
                        draggedItem: draggedItem,
                        activeAgentTabIDs: activeAgentTabIDs,
                        agentInterfaceEnabled: agentInterfaceEnabled,
                        scrollGate: scrollGate,
                        onDrag: onDrag,
                        onSelect: onSelect,
                        onPinToggle: onPinToggle,
                        onFavoriteToggle: onFavoriteToggle,
                        onClose: onClose,
                        onDuplicate: onDuplicate,
                        onMoveToContainer: onMoveToContainer,
                        onUnsplit: { tabManager.unsplitTab($0) },
                        onUnsplitAll: { tabManager.unsplitAll(containing: splitTabs[0]) },
                        onSwap: { tabManager.swapSplitPanes(containing: $0) },
                        onToggleAxis: { tabManager.toggleSplitAxis(containing: $0) },
                        onApplyPreset: { tabManager.applySplitPreset($0, containing: splitTabs[0]) },
                        availableContainers: containers
                    )
                    .equatable()
                    .overlay {
                        if isDragActive {
                            Color.clear
                                .onDrop(
                                    of: [.text],
                                    delegate: TabDropDelegate(
                                        item: splitTabs[0],
                                        draggedItem: $draggedItem,
                                        targetSection: .normal,
                                        dragCoordinator: dragCoordinator,
                                        modelContext: tabManager.modelContext
                                    )
                                )
                        }
                    }
                case let .single(tab):
                    let activeSplitCount = tabManager.activeSplitGroup?.paneCount ?? 1
                    let canSplit = activeTab != nil
                        && activeTab?.id != tab.id
                        && activeTab?.container.id == tab.container.id
                        && activeSplitCount < SplitViewGroup.maxPanes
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
                        availableContainers: containers,
                        canSplitWithActive: canSplit,
                        onSplitWithActive: { axis in
                            guard let activeTab = tabManager.activeTab else { return }
                            tabManager.splitTab(activeTab, with: tab, axis: axis, focusSecondary: true)
                        },
                        onStartNewSplit: { axis in
                            windowServices?.appState.presentSplitLauncher(anchorTabID: tab.id, axis: axis)
                        },
                        isMultiSelected: selectedTabIDs.contains(tab.id),
                        multiSelectedCount: selectedTabIDs.count,
                        onTileSelected: onTileSelected,
                        onClearMultiSelection: onClearSelection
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
                                        targetSection: .normal,
                                        dragCoordinator: dragCoordinator,
                                        modelContext: tabManager.modelContext
                                    )
                                )
                        }
                    }
                }
            }
        }
        .overlay {
            if isDragActive {
                Color.clear
                    .allowsHitTesting(false)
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
            }
        }
        .onAppear {
            activeAgentTabIDs = AgentActivityTracker.shared.activeTabIDs
            agentInterfaceEnabled = SettingsStore.shared.agentInterfaceEnabled
            showSpaceTabCount = SettingsStore.shared.showSpaceTabCount
            splitRevision = tabManager.splitViewStore.revision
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
        .onReceive(tabManager.splitViewStore.$revision.removeDuplicates()) { rev in
            splitRevision = rev
        }
    }
}
