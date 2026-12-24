import AppKit
import SwiftData
import SwiftUI
import UniformTypeIdentifiers

struct PinnedTabsList: View {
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
    let onMoveToContainer: (Tab, TabContainer) -> Void
    let containers: [TabContainer]
    @Environment(\.windowServices) private var windowServices
    @EnvironmentObject var tabManager: TabManager
    @Environment(\.theme) var theme

    @ObservedObject private var folderStore = PinnedFolderStore.shared
    @State private var activeAgentTabIDs: Set<UUID> = []
    @State private var agentInterfaceEnabled: Bool = SettingsStore.shared.agentInterfaceEnabled

    @State private var isCreatingFolder = false
    @State private var newFolderName = ""
    @State private var pendingTabForNewFolder: UUID?
    @State private var renamingFolder: PinnedFolder?
    @State private var renameFolderText = ""
    @State private var hoveredFolderDropID: UUID?

    private var activeSpaceID: UUID? {
        tabs.first?.container.id ?? tabManager.activeContainer?.id
    }

    private var spaceFolders: [PinnedFolder] {
        guard let spaceID = activeSpaceID else { return [] }
        return folderStore.folders(for: spaceID)
    }

    private var ungroupedTabs: [Tab] {
        guard let spaceID = activeSpaceID else { return tabs }
        return tabs.filter { folderStore.folderID(for: $0.id, in: spaceID) == nil }
    }

    private func tabs(in folder: PinnedFolder) -> [Tab] {
        guard let spaceID = activeSpaceID else { return [] }
        return tabs.filter { folderStore.folderID(for: $0.id, in: spaceID) == folder.id }
    }

    var body: some View {
        let activeTabID = tabManager.activeTab?.id
        let folders = spaceFolders
        let rootTabs = ungroupedTabs

        LazyVStack(spacing: 6) {
            HStack(spacing: 6) {
                Text("Pinned")
                    .font(.callout)
                    .foregroundColor(theme.mutedForeground)
                Spacer()
                Menu {
                    Button {
                        pendingTabForNewFolder = nil
                        newFolderName = ""
                        isCreatingFolder = true
                    } label: {
                        Label("New Bookmark Folder", systemImage: "folder.badge.plus")
                    }
                    Button {
                        importBookmarksHTML()
                    } label: {
                        Label("Import Bookmarks HTML...", systemImage: "square.and.arrow.down")
                    }
                } label: {
                    Image(systemName: "folder.badge.plus")
                        .font(.system(size: 12))
                        .foregroundColor(theme.mutedForeground)
                        .frame(width: 22, height: 22)
                        .contentShape(Rectangle())
                }
                .menuStyle(.borderlessButton)
                .menuIndicator(.hidden)
                .fixedSize()
                .help("New Folder or Import Bookmarks HTML")
            }
            .padding(.top, 8)
            .frame(maxWidth: .infinity, alignment: .leading)
            .onDrop(
                of: [.text],
                delegate: PinnedFolderDropDelegate(
                    targetFolderID: nil,
                    draggedItem: $draggedItem,
                    hoveredFolderDropID: $hoveredFolderDropID,
                    tabManager: tabManager,
                    folderStore: folderStore,
                    dragCoordinator: dragCoordinator
                )
            )

            if tabs.isEmpty && folders.isEmpty {
                EmptyPinnedTabs()
            } else {
                ForEach(folders) { folder in
                    let folderTabs = tabs(in: folder)
                    VStack(alignment: .leading, spacing: 4) {
                        PinnedFolderHeaderRow(
                            folder: folder,
                            tabCount: folderTabs.count,
                            isDropTargeted: hoveredFolderDropID == folder.id,
                            onToggle: {
                                guard let spaceID = activeSpaceID else { return }
                                withAnimation(.easeInOut(duration: 0.16)) {
                                    folderStore.toggleExpanded(folder.id, in: spaceID)
                                }
                            },
                            onRename: {
                                renameFolderText = folder.name
                                renamingFolder = folder
                            },
                            onDelete: {
                                guard let spaceID = activeSpaceID else { return }
                                withAnimation(.easeInOut(duration: 0.16)) {
                                    folderStore.deleteFolder(folder.id, in: spaceID)
                                }
                            }
                        )
                        .onDrop(
                            of: [.text],
                            delegate: PinnedFolderDropDelegate(
                                targetFolderID: folder.id,
                                draggedItem: $draggedItem,
                                hoveredFolderDropID: $hoveredFolderDropID,
                                tabManager: tabManager,
                                folderStore: folderStore,
                                dragCoordinator: dragCoordinator
                            )
                        )

                        if folder.isExpanded {
                            if folderTabs.isEmpty {
                                Text("Drag tabs here")
                                    .font(.system(size: 11.5))
                                    .foregroundColor(theme.mutedForeground.opacity(0.75))
                                    .padding(.leading, 26)
                                    .padding(.vertical, 4)
                                    .frame(maxWidth: .infinity, alignment: .leading)
                                    .onDrop(
                                        of: [.text],
                                        delegate: PinnedFolderDropDelegate(
                                            targetFolderID: folder.id,
                                            draggedItem: $draggedItem,
                                            hoveredFolderDropID: $hoveredFolderDropID,
                                            tabManager: tabManager,
                                            folderStore: folderStore,
                                            dragCoordinator: dragCoordinator
                                        )
                                    )
                            } else {
                                VStack(spacing: 4) {
                                    ForEach(folderTabs) { tab in
                                        pinnedTabRow(tab: tab, activeTabID: activeTabID, folders: folders, currentFolderID: folder.id)
                                    }
                                }
                                .padding(.leading, 12)
                            }
                        }
                    }
                }

                ForEach(rootTabs) { tab in
                    pinnedTabRow(tab: tab, activeTabID: activeTabID, folders: folders, currentFolderID: nil)
                }
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .onDrop(
            of: [.text],
            delegate: SectionDropDelegate(
                items: tabs,
                draggedItem: $draggedItem,
                targetSection: .pinned,
                tabManager: tabManager,
                dragCoordinator: dragCoordinator
            )
        )
        .alert("New Bookmark Folder", isPresented: $isCreatingFolder) {
            TextField("Folder name", text: $newFolderName)
            Button("Cancel", role: .cancel) {
                pendingTabForNewFolder = nil
            }
            Button("Create") {
                guard let spaceID = activeSpaceID else { return }
                let folder = folderStore.createFolder(name: newFolderName, in: spaceID)
                if let tabID = pendingTabForNewFolder {
                    folderStore.moveTab(tabID, to: folder.id, in: spaceID)
                    pendingTabForNewFolder = nil
                }
            }
        }
        .alert(
            "Rename Folder",
            isPresented: Binding(
                get: { renamingFolder != nil },
                set: { if !$0 { renamingFolder = nil } }
            ),
            presenting: renamingFolder
        ) { folder in
            TextField("Folder name", text: $renameFolderText)
            Button("Cancel", role: .cancel) {
                renamingFolder = nil
            }
            Button("Save") {
                if let spaceID = activeSpaceID {
                    folderStore.renameFolder(folder.id, to: renameFolderText, in: spaceID)
                }
                renamingFolder = nil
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

    private func importBookmarksHTML() {
        guard let container = tabs.first?.container ?? tabManager.activeContainer else { return }
        let panel = NSOpenPanel()
        panel.canChooseDirectories = false
        panel.allowsMultipleSelection = false
        panel.allowedContentTypes = [UTType.html]
        panel.message = "Select a Chrome/Safari/Firefox exported bookmarks HTML file"
        guard panel.runModal() == .OK, let fileURL = panel.url else { return }

        do {
            let summary = try PinnedBookmarksHTMLImporter.importFolders(
                from: fileURL,
                into: container,
                modelContext: tabManager.modelContext,
                folderStore: folderStore
            )
            ToastManager.shared.show(
                "Imported \(summary.foldersCreated) folder(s), \(summary.tabsAdded) bookmark(s)"
            )
        } catch {
            ToastManager.shared.show("Import failed: \(error.localizedDescription)")
        }
    }

    @ViewBuilder
    private func pinnedTabRow(
        tab: Tab,
        activeTabID: UUID?,
        folders: [PinnedFolder],
        currentFolderID: UUID?
    ) -> some View {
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
            onPinToggle: {
                if let spaceID = activeSpaceID {
                    folderStore.moveTab(tab.id, to: nil, in: spaceID)
                }
                onPinToggle(tab)
            },
            onFavoriteToggle: {
                if let spaceID = activeSpaceID {
                    folderStore.moveTab(tab.id, to: nil, in: spaceID)
                }
                onFavoriteToggle(tab)
            },
            onClose: { onClose(tab) },
            onDuplicate: { onDuplicate(tab) },
            onMoveToContainer: { onMoveToContainer(tab, $0) },
            availableContainers: containers,
            pinnedFolders: folders,
            currentFolderID: currentFolderID,
            onMoveToFolder: { destinationFolderID in
                guard let spaceID = activeSpaceID else { return }
                withAnimation(.easeInOut(duration: 0.16)) {
                    folderStore.moveTab(tab.id, to: destinationFolderID, in: spaceID)
                    if let destinationFolderID {
                        folderStore.setExpanded(true, for: destinationFolderID, in: spaceID)
                    }
                }
            },
            onCreateFolderWithTab: {
                pendingTabForNewFolder = tab.id
                newFolderName = ""
                isCreatingFolder = true
            }
        )
        .equatable()
        .onDrag { onDrag(tab.id) }
        .onDrop(
            of: [.text],
            delegate: PinnedTabWithFolderDropDelegate(
                item: tab,
                targetFolderID: currentFolderID,
                draggedItem: $draggedItem,
                dragCoordinator: dragCoordinator,
                modelContext: tabManager.modelContext,
                folderStore: folderStore
            )
        )
    }
}

private struct PinnedFolderHeaderRow: View {
    let folder: PinnedFolder
    let tabCount: Int
    let isDropTargeted: Bool
    let onToggle: () -> Void
    let onRename: () -> Void
    let onDelete: () -> Void

    @Environment(\.theme) private var theme
    @State private var isHovering = false

    var body: some View {
        HStack(spacing: 6) {
            Image(systemName: folder.isExpanded ? "chevron.down" : "chevron.right")
                .font(.system(size: 10, weight: .semibold))
                .foregroundColor(theme.mutedForeground)
                .frame(width: 12)

            Image(systemName: folder.isExpanded ? "folder.fill" : "folder")
                .font(.system(size: 13))
                .foregroundColor(theme.mutedForeground)

            Text(folder.name)
                .font(.system(size: 13, weight: .medium))
                .foregroundColor(theme.foreground)
                .lineLimit(1)

            Spacer(minLength: 4)

            Text("\(tabCount)")
                .font(.system(size: 11))
                .foregroundColor(theme.mutedForeground)
        }
        .padding(.horizontal, 8)
        .frame(height: 30)
        .background(
            isDropTargeted
                ? theme.accent.opacity(0.18)
                : (isHovering ? theme.invertedSolidWindowBackgroundColor.opacity(0.06) : Color.clear),
            in: .rect(cornerRadius: 8)
        )
        .overlay {
            if isDropTargeted {
                RoundedRectangle(cornerRadius: 8, style: .continuous)
                    .stroke(theme.accent.opacity(0.6), lineWidth: 1)
            }
        }
        .contentShape(RoundedRectangle(cornerRadius: 8, style: .continuous))
        .onTapGesture(perform: onToggle)
        .onHover { isHovering = $0 }
        .contextMenu {
            Button(action: onRename) {
                Label("Rename Folder...", systemImage: "pencil")
            }
            Button(role: .destructive, action: onDelete) {
                Label("Delete Folder", systemImage: "trash")
            }
        }
    }
}

/// Drops a dragged tab onto a folder header (or onto the "Pinned" header to ungroup back to root).
private struct PinnedFolderDropDelegate: DropDelegate {
    let targetFolderID: UUID?
    @Binding var draggedItem: UUID?
    @Binding var hoveredFolderDropID: UUID?
    let tabManager: TabManager
    let folderStore: PinnedFolderStore
    var dragCoordinator: TabDragCoordinator?

    func dropEntered(info: DropInfo) {
        hoveredFolderDropID = targetFolderID
    }

    func dropExited(info: DropInfo) {
        if hoveredFolderDropID == targetFolderID {
            hoveredFolderDropID = nil
        }
    }

    func dropUpdated(info: DropInfo) -> DropProposal? {
        DropProposal(operation: .move)
    }

    func performDrop(info: DropInfo) -> Bool {
        hoveredFolderDropID = nil
        if let uuid = draggedItem {
            assignTab(uuid)
            draggedItem = nil
            dragCoordinator?.reset()
            return true
        }
        guard let provider = info.itemProviders(for: [.text]).first else { return false }
        provider.loadObject(ofClass: NSString.self) { object, _ in
            guard let string = object as? String, let uuid = UUID(uuidString: string) else { return }
            DispatchQueue.main.async {
                self.assignTab(uuid)
                self.draggedItem = nil
                self.dragCoordinator?.reset()
            }
        }
        return true
    }

    @MainActor
    private func assignTab(_ uuid: UUID) {
        guard let container = tabManager.activeContainer,
              let tab = container.tabs.first(where: { $0.id == uuid })
        else { return }

        withAnimation(TabDragCoordinator.reorderAnimation) {
            if tab.type != .pinned {
                container.moveTabToEndOfSection(tab, section: .pinned)
            }
            folderStore.moveTab(tab.id, to: targetFolderID, in: container.id)
            if let targetFolderID {
                folderStore.setExpanded(true, for: targetFolderID, in: container.id)
            }
        }
        try? tabManager.modelContext.save()
    }
}

/// Extends `TabDropDelegate` so dragging onto a pinned tab also adopts that tab's folder (or root).
private struct PinnedTabWithFolderDropDelegate: DropDelegate {
    let item: Tab
    let targetFolderID: UUID?
    @Binding var draggedItem: UUID?
    var dragCoordinator: TabDragCoordinator?
    var modelContext: ModelContext?
    let folderStore: PinnedFolderStore

    private var inner: TabDropDelegate {
        TabDropDelegate(
            item: item,
            draggedItem: $draggedItem,
            targetSection: .pinned,
            dragCoordinator: dragCoordinator,
            modelContext: modelContext
        )
    }

    func dropEntered(info: DropInfo) {
        if let uuid = draggedItem, uuid != item.id {
            folderStore.moveTab(uuid, to: targetFolderID, in: item.container.id)
        }
        inner.dropEntered(info: info)
    }

    func dropUpdated(info: DropInfo) -> DropProposal? {
        inner.dropUpdated(info: info)
    }

    func performDrop(info: DropInfo) -> Bool {
        inner.performDrop(info: info)
    }
}
