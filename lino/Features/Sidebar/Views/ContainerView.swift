import SwiftUI

struct ContainerView: View {
    let container: TabContainer
    let selectedContainer: String
    let containers: [TabContainer]

    @Environment(\.windowServices) private var windowServices
    @EnvironmentObject var privacyMode: PrivacyMode

    @State private var draggedItem: UUID?
    @State private var scrollGate = SidebarScrollGate()
    @State private var dragCoordinator = TabDragCoordinator()
    @State private var hasMoreContentBelow = false
    @State private var selectedTabIDs: Set<UUID> = []
    @State private var selectionAnchorTabID: UUID?
    @State private var escapeKeyMonitor: Any?

    var body: some View {
        let grouped = partitionedTabs
        let orderedSelectableTabs = grouped.pinned + grouped.normal
        VStack(alignment: .leading, spacing: 16) {
            SidebarURLDisplaySlot()
            if privacyMode.isPrivate {
                VStack(alignment: .center, spacing: 8) {
                    Text("Private Browsing")
                        .font(.title2)
                        .fontWeight(.semibold)
                        .foregroundColor(.primary)

                    Text("Your activity is not being saved")
                        .font(.subheadline)
                        .foregroundColor(.secondary)
                }
                .frame(maxWidth: .infinity, alignment: .center)
                .padding()
                .background(
                    RoundedRectangle(cornerRadius: 12)
                        .fill(Color.gray.opacity(0.1))
                )
                .padding(.horizontal)
            }

            if !privacyMode.isPrivate || !grouped.favorites.isEmpty {
                FavTabsGrid(
                    tabs: grouped.favorites,
                    draggedItem: $draggedItem,
                    dragCoordinator: dragCoordinator,
                    onDrag: dragTab,
                    selectedContainerId: selectedContainer,
                    onSelect: selectTab,
                    onFavoriteToggle: toggleFavorite,
                    onClose: removeTab,
                    onDuplicate: duplicateTab,
                    onMoveToContainer: moveTab
                )
            }

            ScrollView(.vertical, showsIndicators: false) {
                LazyVStack(alignment: .leading, spacing: 16) {
                    if !privacyMode.isPrivate || !grouped.pinned.isEmpty {
                        PinnedTabsList(
                            containerID: container.id,
                            tabs: grouped.pinned,
                            draggedItem: $draggedItem,
                            scrollGate: scrollGate,
                            dragCoordinator: dragCoordinator,
                            selectedTabIDs: selectedTabIDs,
                            onDrag: dragTab,
                            onSelect: { handleTabTap($0, orderedTabs: orderedSelectableTabs) },
                            onTileSelected: { tileSelectedTabs(preset: $0, orderedTabs: orderedSelectableTabs) },
                            onClearSelection: clearMultiSelection,
                            onPinToggle: togglePin,
                            onFavoriteToggle: toggleFavorite,
                            onClose: removeTab,
                            onDuplicate: duplicateTab,
                            onMoveToContainer: moveTab,
                            containers: containers
                        )
                        Divider()
                    }
                    NormalTabsList(
                        tabs: grouped.normal,
                        draggedItem: $draggedItem,
                        scrollGate: scrollGate,
                        dragCoordinator: dragCoordinator,
                        selectedTabIDs: selectedTabIDs,
                        onDrag: dragTab,
                        onSelect: { handleTabTap($0, orderedTabs: orderedSelectableTabs) },
                        onTileSelected: { tileSelectedTabs(preset: $0, orderedTabs: orderedSelectableTabs) },
                        onClearSelection: clearMultiSelection,
                        onPinToggle: togglePin,
                        onFavoriteToggle: toggleFavorite,
                        onClose: removeTab,
                        onDuplicate: duplicateTab,
                        onMoveToContainer: moveTab,
                        onAddNewTab: addNewTab,
                        containers: containers
                    )
                }
                .padding(.bottom, 8)
            }
            .mask(
                VStack(spacing: 0) {
                    Color.black
                    if hasMoreContentBelow {
                        LinearGradient(
                            stops: [
                                .init(color: .black, location: 0.0),
                                .init(color: .black.opacity(0.45), location: 0.6),
                                .init(color: .clear, location: 1.0)
                            ],
                            startPoint: .top,
                            endPoint: .bottom
                        )
                        .frame(height: 14)
                    }
                }
            )
            .onScrollGeometryChange(for: Bool.self) { geo in
                geo.contentSize.height - (geo.contentOffset.y + geo.visibleRect.height) > 4
            } action: { _, hasMore in
                if hasMoreContentBelow != hasMore {
                    hasMoreContentBelow = hasMore
                }
            }
            .onScrollPhaseChange { _, newPhase in
                scrollGate.isScrolling = (newPhase != .idle)
            }
        }
        .onReceive(SplitTabDragSession.shared.$activeTabID.removeDuplicates()) { activeDragID in
            if activeDragID == nil, draggedItem != nil {
                draggedItem = nil
                dragCoordinator.reset()
            }
        }
        .onChange(of: container.id) { _, _ in
            clearMultiSelection()
        }
        .onChange(of: selectedTabIDs.isEmpty) { _, isEmpty in
            syncEscapeMonitor(active: !isEmpty)
        }
        .onDisappear {
            syncEscapeMonitor(active: false)
        }
    }

    private var partitionedTabs: (favorites: [Tab], pinned: [Tab], normal: [Tab]) {
        let allTabs = container.tabs
        var favorites: [Tab] = []
        var pinned: [Tab] = []
        var normal: [Tab] = []
        normal.reserveCapacity(allTabs.count)
        for tab in allTabs {
            switch tab.type {
            case .fav:
                favorites.append(tab)
            case .pinned:
                pinned.append(tab)
            case .normal:
                normal.append(tab)
            }
        }
        if favorites.count > 1 { favorites.sort(by: Tab.sidebarSortOrder) }
        if pinned.count > 1 { pinned.sort(by: Tab.sidebarSortOrder) }
        if normal.count > 1 { normal.sort(by: Tab.sidebarSortOrder) }
        return (favorites, pinned, normal)
    }

    private func addNewTab() {
        windowServices?.appState.showLauncher = true
    }

    private func removeTab(_ tab: Tab) {
        selectedTabIDs.remove(tab.id)
        if selectionAnchorTabID == tab.id { selectionAnchorTabID = nil }
        windowServices?.tabManager.closeTab(tab: tab)
    }

    private func togglePin(_ tab: Tab) {
        windowServices?.tabManager.togglePinTab(tab)
    }

    private func toggleFavorite(_ tab: Tab) {
        windowServices?.tabManager.toggleFavTab(tab)
    }

    private func selectTab(_ tab: Tab) {
        clearMultiSelection()
        windowServices?.tabManager.activateTab(tab)
    }

    private func handleTabTap(_ tab: Tab, orderedTabs: [Tab]) {
        let flags = NSEvent.modifierFlags.intersection([.command, .shift])
        let validIDs = Set(orderedTabs.map(\.id))

        if flags.contains(.shift) {
            let anchorID = selectionAnchorTabID
                ?? windowServices?.tabManager.activeTab?.id
                ?? tab.id
            if let startIdx = orderedTabs.firstIndex(where: { $0.id == anchorID }),
               let endIdx = orderedTabs.firstIndex(where: { $0.id == tab.id })
            {
                let low = min(startIdx, endIdx)
                let high = max(startIdx, endIdx)
                var next = flags.contains(.command) ? selectedTabIDs.intersection(validIDs) : Set<UUID>()
                for idx in low...high {
                    next.insert(orderedTabs[idx].id)
                }
                selectedTabIDs = next
                if selectionAnchorTabID == nil {
                    selectionAnchorTabID = anchorID
                }
                return
            }
        }

        if flags.contains(.command) {
            var next = selectedTabIDs.intersection(validIDs)
            if next.isEmpty,
               let activeID = windowServices?.tabManager.activeTab?.id,
               activeID != tab.id,
               validIDs.contains(activeID)
            {
                next.insert(activeID)
                next.insert(tab.id)
            } else if next.contains(tab.id) {
                next.remove(tab.id)
            } else {
                next.insert(tab.id)
            }
            selectedTabIDs = next
            selectionAnchorTabID = next.isEmpty ? nil : tab.id
            return
        }

        clearMultiSelection()
        windowServices?.tabManager.activateTab(tab)
    }

    private func tileSelectedTabs(preset: SplitLayoutPreset, orderedTabs: [Tab]) {
        let chosen = orderedTabs.filter { selectedTabIDs.contains($0.id) }
        clearMultiSelection()
        guard chosen.count >= 2 else { return }
        _ = windowServices?.tabManager.tileTabs(Array(chosen.prefix(SplitViewGroup.maxPanes)), preset: preset)
    }

    private func clearMultiSelection() {
        if !selectedTabIDs.isEmpty {
            selectedTabIDs.removeAll()
        }
        selectionAnchorTabID = nil
    }

    private func syncEscapeMonitor(active: Bool) {
        if active {
            guard escapeKeyMonitor == nil else { return }
            escapeKeyMonitor = NSEvent.addLocalMonitorForEvents(matching: [.keyDown]) { event in
                if event.keyCode == 53 { // Escape
                    DispatchQueue.main.async {
                        clearMultiSelection()
                    }
                    return nil
                }
                return event
            }
        } else if let monitor = escapeKeyMonitor {
            NSEvent.removeMonitor(monitor)
            escapeKeyMonitor = nil
        }
    }

    private func moveTab(
        _ tab: Tab,
        _ newContainer: TabContainer
    ) {
        selectedTabIDs.remove(tab.id)
        if selectionAnchorTabID == tab.id { selectionAnchorTabID = nil }
        windowServices?.tabManager
            .moveTabToContainer(
                tab,
                toContainer: newContainer
            )
        ToastManager.shared.show(
            L10n.format("Moved to %@ %@", newContainer.emoji, newContainer.name),
            icon: .system("arrow.right.arrow.left")
        )
    }

    private func dragTab(_ tabId: UUID) -> NSItemProvider {
        dragCoordinator.reset()
        let dragSessionID = SplitTabDragSession.shared.begin(tabID: tabId, spaceID: container.id)
        // Defer hiding the source row by one turn so AppKit snapshots the crisp, visible tab card
        // as the drag preview before the source slot transitions to a placeholder.
        DispatchQueue.main.async {
            draggedItem = tabId
        }
        let provider = TabItemProvider(object: tabId.uuidString as NSString)
        let encodedID = Data(tabId.uuidString.utf8)
        provider.registerDataRepresentation(
            forTypeIdentifier: SplitTabDragSession.dragPasteboardTypeIdentifier,
            visibility: .ownProcess
        ) { completion in
            completion(encodedID, nil)
            return nil
        }
        provider.didEnd = {
            DispatchQueue.main.async {
                if NSEvent.pressedMouseButtons == 0 {
                    draggedItem = nil
                    dragCoordinator.reset()
                }
                SplitTabDragSession.shared.endIfIdle(sessionID: dragSessionID)
            }
        }
        return provider
    }

    private func duplicateTab(_ tab: Tab) {
        windowServices?.tabManager.duplicateTab(tab)
    }
}

/// Isolates `ToolbarManager` observation so `showFullURL` toggles never re-evaluate `ContainerView` or re-sort tabs.
private struct SidebarURLDisplaySlot: View {
    @EnvironmentObject private var toolbarManager: ToolbarManager

    var body: some View {
        if toolbarManager.isToolbarHidden {
            SidebarURLDisplay()
        }
    }
}

class TabItemProvider: NSItemProvider {
    var didEnd: (() -> Void)?
    deinit {
        didEnd?()
    }
}
