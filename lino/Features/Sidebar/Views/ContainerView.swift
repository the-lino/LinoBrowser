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

    var body: some View {
        let grouped = partitionedTabs
        VStack(alignment: .leading, spacing: 16) {
            SidebarURLDisplaySlot()
            if privacyMode.isPrivate {
                HStack(spacing: 8) {
                    Image(systemName: "eye.slash.fill")
                        .font(.system(size: 12, weight: .semibold))
                        .foregroundColor(.secondary)
                    Text("Private Browsing")
                        .font(.system(size: 12.5, weight: .semibold))
                        .foregroundColor(.primary)
                    Spacer()
                    if container.name != "Default" {
                        HStack(spacing: 4) {
                            Text(container.emoji)
                                .font(.system(size: 11))
                            Text(container.name)
                                .font(.system(size: 11.5, weight: .medium))
                                .foregroundColor(.secondary)
                                .lineLimit(1)
                        }
                    }
                }
                .padding(.horizontal, 10)
                .padding(.vertical, 6)
                .background(
                    RoundedRectangle(cornerRadius: 8, style: .continuous)
                        .fill(Color.gray.opacity(0.12))
                )
            }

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

            ScrollView(.vertical, showsIndicators: false) {
                LazyVStack(alignment: .leading, spacing: 16) {
                    PinnedTabsList(
                        tabs: grouped.pinned,
                        draggedItem: $draggedItem,
                        scrollGate: scrollGate,
                        dragCoordinator: dragCoordinator,
                        onDrag: dragTab,
                        onSelect: selectTab,
                        onPinToggle: togglePin,
                        onFavoriteToggle: toggleFavorite,
                        onClose: removeTab,
                        onDuplicate: duplicateTab,
                        onMoveToContainer: moveTab,
                        containers: containers
                    )
                    Divider()
                    NormalTabsList(
                        tabs: grouped.normal,
                        draggedItem: $draggedItem,
                        scrollGate: scrollGate,
                        dragCoordinator: dragCoordinator,
                        onDrag: dragTab,
                        onSelect: selectTab,
                        onPinToggle: togglePin,
                        onFavoriteToggle: toggleFavorite,
                        onClose: removeTab,
                        onDuplicate: duplicateTab,
                        onMoveToContainer: moveTab,
                        onAddNewTab: addNewTab,
                        containers: containers
                    )
                }
            }
            .onScrollPhaseChange { _, newPhase in
                scrollGate.isScrolling = (newPhase != .idle)
            }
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
        if favorites.count > 1 { favorites.sort { $0.order > $1.order } }
        if pinned.count > 1 { pinned.sort { $0.order > $1.order } }
        if normal.count > 1 { normal.sort { $0.order > $1.order } }
        return (favorites, pinned, normal)
    }

    private func addNewTab() {
        windowServices?.appState.showLauncher = true
    }

    private func removeTab(_ tab: Tab) {
        windowServices?.tabManager.closeTab(tab: tab)
    }

    private func togglePin(_ tab: Tab) {
        windowServices?.tabManager.togglePinTab(tab)
    }

    private func toggleFavorite(_ tab: Tab) {
        windowServices?.tabManager.toggleFavTab(tab)
    }

    private func selectTab(_ tab: Tab) {
        windowServices?.tabManager.activateTab(tab)
    }

    private func moveTab(
        _ tab: Tab,
        _ newContainer: TabContainer
    ) {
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
        // Defer hiding the source row by one turn so AppKit snapshots the crisp, visible tab card
        // as the drag preview before the source slot transitions to a placeholder.
        DispatchQueue.main.async {
            draggedItem = tabId
        }
        let provider = TabItemProvider(object: tabId.uuidString as NSString)
        provider.didEnd = {
            DispatchQueue.main.async {
                draggedItem = nil
                dragCoordinator.reset()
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
