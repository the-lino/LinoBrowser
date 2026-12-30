import AppKit
import SwiftData
import SwiftUI
import UniformTypeIdentifiers

struct PinnedTabsList: View {
    let containerID: UUID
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
    let onMoveToContainer: (Tab, TabContainer) -> Void
    let containers: [TabContainer]
    @Environment(\.windowServices) private var windowServices
    @EnvironmentObject var tabManager: TabManager
    @EnvironmentObject var privacyMode: PrivacyMode
    @Environment(\.theme) var theme

    @ObservedObject private var folderStore = PinnedFolderStore.shared
    @State private var activeAgentTabIDs: Set<UUID> = []
    @State private var agentInterfaceEnabled: Bool = SettingsStore.shared.agentInterfaceEnabled
    @State private var splitRevision: UInt64 = 0

    @State private var hoveredFolderDropID: UUID?

    private var activeSpaceID: UUID? {
        containerID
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
        let allSpaceTabs = tabManager.activeContainer?.tabs ?? tabs
        let splitGroups = tabManager.splitViewStore.groups(for: containerID)
        let rootRows = SidebarSplitRowBuilder.buildRows(
            sectionTabs: rootTabs,
            allSpaceTabs: allSpaceTabs,
            groups: splitGroups,
            section: .pinned
        )
        let _ = splitRevision
        let isDragActive = draggedItem != nil

        LazyVStack(spacing: 8) {
            PinnedSectionHeaderView(
                isPrivate: privacyMode.isPrivate,
                onNewFolder: {
                    presentCreateFolderDialog(initialTabID: nil)
                },
                onImportFromBrowser: {
                    openBrowserDataImporter(preferredContainerID: activeSpaceID)
                },
                onImportHTML: {
                    importBookmarksHTML()
                }
            )
            .overlay {
                if isDragActive {
                    Color.clear
                        .onDrop(
                            of: [.text],
                            delegate: PinnedFolderDropDelegate(
                                targetFolderID: nil,
                                draggedItem: $draggedItem,
                                hoveredFolderDropID: $hoveredFolderDropID,
                                tabManager: tabManager,
                                folderStore: folderStore,
                                isPrivate: privacyMode.isPrivate,
                                dragCoordinator: dragCoordinator
                            )
                        )
                }
            }

            if tabs.isEmpty && folders.isEmpty {
                EmptyPinnedTabs()
            } else {
                ForEach(folders) { folder in
                    let folderTabs = tabs(in: folder)
                    if !privacyMode.isPrivate || !folderTabs.isEmpty {
                        VStack(alignment: .leading, spacing: 4) {
                            PinnedFolderHeaderRow(
                                folder: folder,
                                tabCount: folderTabs.count,
                                isDropTargeted: hoveredFolderDropID == folder.id,
                                isEditable: !privacyMode.isPrivate,
                                onToggle: {
                                    guard let spaceID = activeSpaceID else { return }
                                    withAnimation(.easeInOut(duration: 0.16)) {
                                        folderStore.toggleExpanded(folder.id, in: spaceID)
                                    }
                                },
                                onRename: {
                                    presentRenameFolderDialog(folder)
                                },
                                onDelete: {
                                    guard let spaceID = activeSpaceID else { return }
                                    withAnimation(.easeInOut(duration: 0.16)) {
                                        folderStore.deleteFolder(folder.id, in: spaceID)
                                    }
                                }
                            )
                            .overlay {
                                if isDragActive {
                                    Color.clear
                                        .onDrop(
                                            of: [.text],
                                            delegate: PinnedFolderDropDelegate(
                                                targetFolderID: folder.id,
                                                draggedItem: $draggedItem,
                                                hoveredFolderDropID: $hoveredFolderDropID,
                                                tabManager: tabManager,
                                                folderStore: folderStore,
                                                isPrivate: privacyMode.isPrivate,
                                                dragCoordinator: dragCoordinator
                                            )
                                        )
                                }
                            }

                            if folder.isExpanded {
                                Group {
                                    if folderTabs.isEmpty {
                                        let isDropTarget = hoveredFolderDropID == folder.id
                                        Text("Drag tabs here")
                                            .font(.system(size: 12))
                                            .foregroundStyle(
                                                isDropTarget ? theme.accent : theme.mutedForeground.opacity(0.8)
                                            )
                                            .frame(maxWidth: .infinity)
                                            .frame(height: 30)
                                            .background(
                                                isDropTarget
                                                    ? theme.accent.opacity(0.10)
                                                    : theme.invertedSolidWindowBackgroundColor.opacity(0.045),
                                                in: .rect(cornerRadius: 10)
                                            )
                                            .overlay(
                                                RoundedRectangle(cornerRadius: 10, style: .continuous)
                                                    .stroke(
                                                        isDropTarget
                                                            ? theme.accent.opacity(0.5)
                                                            : theme.invertedSolidWindowBackgroundColor.opacity(0.18),
                                                        style: StrokeStyle(lineWidth: 1, dash: [4, 4])
                                                    )
                                            )
                                            .overlay {
                                                if isDragActive {
                                                    Color.clear
                                                        .onDrop(
                                                            of: [.text],
                                                            delegate: PinnedFolderDropDelegate(
                                                                targetFolderID: folder.id,
                                                                draggedItem: $draggedItem,
                                                                hoveredFolderDropID: $hoveredFolderDropID,
                                                                tabManager: tabManager,
                                                                folderStore: folderStore,
                                                                isPrivate: privacyMode.isPrivate,
                                                                dragCoordinator: dragCoordinator
                                                            )
                                                        )
                                                }
                                            }
                                    } else {
                                        let folderRows = SidebarSplitRowBuilder.buildRows(
                                            sectionTabs: folderTabs,
                                            allSpaceTabs: allSpaceTabs,
                                            groups: splitGroups,
                                            section: .pinned
                                        )
                                        VStack(spacing: 4) {
                                            ForEach(folderRows) { row in
                                                pinnedRowView(
                                                    row: row,
                                                    activeTabID: activeTabID,
                                                    folders: folders,
                                                    currentFolderID: folder.id
                                                )
                                            }
                                        }
                                    }
                                }
                                .padding(.leading, 14)
                                .overlay(alignment: .leading) {
                                    Rectangle()
                                        .fill(theme.foreground.opacity(0.08))
                                        .frame(width: 1)
                                        .padding(.leading, 7)
                                        .padding(.vertical, 4)
                                }
                            }
                        }
                    }
                }

                ForEach(rootRows) { row in
                    pinnedRowView(
                        row: row,
                        activeTabID: activeTabID,
                        folders: folders,
                        currentFolderID: nil
                    )
                }
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .overlay {
            if isDragActive {
                Color.clear
                    .allowsHitTesting(false)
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
            }
        }
        .onAppear {
            activeAgentTabIDs = AgentActivityTracker.shared.activeTabIDs
            agentInterfaceEnabled = SettingsStore.shared.agentInterfaceEnabled
            splitRevision = tabManager.splitViewStore.revision
        }
        .onReceive(AgentActivityTracker.shared.$activeTabIDs.removeDuplicates()) { ids in
            activeAgentTabIDs = ids
        }
        .onReceive(SettingsStore.shared.$agentInterfaceEnabled.removeDuplicates()) { enabled in
            agentInterfaceEnabled = enabled
        }
        .onReceive(tabManager.splitViewStore.$revision.removeDuplicates()) { rev in
            splitRevision = rev
        }
    }

    private func presentCreateFolderDialog(initialTabID: UUID?) {
        guard let spaceID = activeSpaceID, let dialogManager = windowServices?.dialogManager else { return }
        dialogManager.show { id in
            PinnedFolderModal(
                title: "New Bookmark Folder",
                fieldLabel: "Choose a folder name",
                hint: "Organize pinned tabs into a collapsible group.",
                iconName: "folder.badge.plus",
                initialName: "",
                confirmLabel: "Save",
                onConfirm: { name in
                    let folder = folderStore.createFolder(name: name, in: spaceID)
                    if let initialTabID {
                        folderStore.moveTab(initialTabID, to: folder.id, in: spaceID)
                    }
                    dialogManager.dismiss(id: id)
                },
                onDismiss: { dialogManager.dismiss(id: id) }
            )
        }
    }

    private func presentRenameFolderDialog(_ folder: PinnedFolder) {
        guard let spaceID = activeSpaceID, let dialogManager = windowServices?.dialogManager else { return }
        dialogManager.show { id in
            PinnedFolderModal(
                title: "Rename Folder",
                fieldLabel: "Choose a folder name",
                hint: "Update the name of this bookmark folder.",
                iconName: "folder",
                initialName: folder.name,
                confirmLabel: "Save",
                onConfirm: { name in
                    folderStore.renameFolder(folder.id, to: name, in: spaceID)
                    dialogManager.dismiss(id: id)
                },
                onDismiss: { dialogManager.dismiss(id: id) }
            )
        }
    }

    private func importBookmarksHTML() {
        guard let container = tabs.first?.container ?? tabManager.activeContainer else { return }
        let panel = NSOpenPanel()
        panel.canChooseDirectories = false
        panel.allowsMultipleSelection = false
        panel.allowedContentTypes = [UTType.html]
        panel.message = L10n.string("Select a Chrome/Safari/Firefox exported bookmarks HTML file")
        guard panel.runModal() == .OK, let fileURL = panel.url else { return }

        do {
            let summary = try PinnedBookmarksHTMLImporter.importFolders(
                from: fileURL,
                into: container,
                modelContext: tabManager.modelContext,
                folderStore: folderStore
            )
            ToastManager.shared.show(
                L10n.format("Imported %lld folder(s), %lld bookmark(s)", summary.foldersCreated, summary.tabsAdded)
            )
        } catch {
            ToastManager.shared.show(L10n.format("Import failed: %@", error.localizedDescription))
        }
    }

    @ViewBuilder
    private func pinnedRowView(
        row: SidebarTabRow,
        activeTabID: UUID?,
        folders: [PinnedFolder],
        currentFolderID: UUID?
    ) -> some View {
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
                onPinToggle: { tab in
                    if !privacyMode.isPrivate, let spaceID = activeSpaceID {
                        folderStore.moveTab(tab.id, to: nil, in: spaceID)
                    }
                    onPinToggle(tab)
                },
                onFavoriteToggle: { tab in
                    if !privacyMode.isPrivate, let spaceID = activeSpaceID {
                        folderStore.moveTab(tab.id, to: nil, in: spaceID)
                    }
                    onFavoriteToggle(tab)
                },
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
                if draggedItem != nil {
                    Color.clear
                        .onDrop(
                            of: [.text],
                            delegate: PinnedTabWithFolderDropDelegate(
                                item: splitTabs[0],
                                targetFolderID: currentFolderID,
                                draggedItem: $draggedItem,
                                dragCoordinator: dragCoordinator,
                                modelContext: tabManager.modelContext,
                                folderStore: folderStore,
                                isPrivate: privacyMode.isPrivate
                            )
                        )
                }
            }
        case let .single(tab):
            pinnedTabRow(tab: tab, activeTabID: activeTabID, folders: folders, currentFolderID: currentFolderID)
        }
    }

    @ViewBuilder
    private func pinnedTabRow(
        tab: Tab,
        activeTabID: UUID?,
        folders: [PinnedFolder],
        currentFolderID: UUID?
    ) -> some View {
        let activeSplitCount = tabManager.activeSplitGroup?.paneCount ?? 1
        let canSplit = tabManager.activeTab != nil
            && tabManager.activeTab?.id != tab.id
            && tabManager.activeTab?.container.id == tab.container.id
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
            onPinToggle: {
                if !privacyMode.isPrivate, let spaceID = activeSpaceID {
                    folderStore.moveTab(tab.id, to: nil, in: spaceID)
                }
                onPinToggle(tab)
            },
            onFavoriteToggle: {
                if !privacyMode.isPrivate, let spaceID = activeSpaceID {
                    folderStore.moveTab(tab.id, to: nil, in: spaceID)
                }
                onFavoriteToggle(tab)
            },
            onClose: { onClose(tab) },
            onDuplicate: { onDuplicate(tab) },
            onMoveToContainer: { onMoveToContainer(tab, $0) },
            availableContainers: containers,
            pinnedFolders: privacyMode.isPrivate ? [] : folders,
            currentFolderID: currentFolderID,
            onMoveToFolder: privacyMode.isPrivate ? nil : { destinationFolderID in
                guard let spaceID = activeSpaceID else { return }
                withAnimation(.easeInOut(duration: 0.16)) {
                    folderStore.moveTab(tab.id, to: destinationFolderID, in: spaceID)
                    if let destinationFolderID {
                        folderStore.setExpanded(true, for: destinationFolderID, in: spaceID)
                    }
                }
            },
            onCreateFolderWithTab: privacyMode.isPrivate ? nil : {
                presentCreateFolderDialog(initialTabID: tab.id)
            },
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
            if draggedItem != nil {
                Color.clear
                    .onDrop(
                        of: [.text],
                        delegate: PinnedTabWithFolderDropDelegate(
                            item: tab,
                            targetFolderID: currentFolderID,
                            draggedItem: $draggedItem,
                            dragCoordinator: dragCoordinator,
                            modelContext: tabManager.modelContext,
                            folderStore: folderStore,
                            isPrivate: privacyMode.isPrivate
                        )
                    )
            }
        }
    }
}

/// Isolates hover/popover state of the "Pinned" section header so hovering the header
/// never invalidates `PinnedTabsList` or its rows/folders.
private struct PinnedSectionHeaderView: View {
    let isPrivate: Bool
    let onNewFolder: () -> Void
    let onImportFromBrowser: () -> Void
    let onImportHTML: () -> Void

    @Environment(\.theme) private var theme
    @State private var isHeaderHovered = false
    @State private var isHeaderActionHovered = false
    @State private var isHeaderMenuPresented = false

    var body: some View {
        HStack(spacing: 6) {
            Text(verbatim: L10n.string("Pinned"))
                .font(.callout)
                .foregroundStyle(theme.mutedForeground)

            Spacer()

            if !isPrivate {
                Button {
                    isHeaderMenuPresented.toggle()
                } label: {
                    Image(systemName: "plus")
                        .font(.system(size: 11.5, weight: .medium))
                        .foregroundStyle(
                            isHeaderActionHovered || isHeaderMenuPresented
                                ? theme.foreground
                                : theme.mutedForeground
                        )
                        .frame(width: 22, height: 22)
                        .background(
                            RoundedRectangle(cornerRadius: 6, style: .continuous)
                                .fill(
                                    theme.invertedSolidWindowBackgroundColor.opacity(
                                        isHeaderActionHovered || isHeaderMenuPresented ? 0.09 : 0
                                    )
                                )
                        )
                        .contentShape(RoundedRectangle(cornerRadius: 6, style: .continuous))
                }
                .buttonStyle(.plain)
                .opacity(isHeaderHovered || isHeaderMenuPresented ? 1 : 0)
                .allowsHitTesting(isHeaderHovered || isHeaderMenuPresented)
                .onHover { isHeaderActionHovered = $0 }
                .animation(.easeOut(duration: 0.14), value: isHeaderHovered)
                .animation(.easeOut(duration: 0.12), value: isHeaderActionHovered)
                .help(L10n.string("New Folder or Import Bookmarks HTML"))
                .popover(isPresented: $isHeaderMenuPresented, arrowEdge: .bottom) {
                    PinnedHeaderActionsPopover(
                        onNewFolder: {
                            isHeaderMenuPresented = false
                            onNewFolder()
                        },
                        onImportFromBrowser: {
                            isHeaderMenuPresented = false
                            onImportFromBrowser()
                        },
                        onImportHTML: {
                            isHeaderMenuPresented = false
                            onImportHTML()
                        }
                    )
                }
            }
        }
        .padding(.top, 8)
        .frame(maxWidth: .infinity, alignment: .leading)
        .contentShape(Rectangle())
        .onHover { isHeaderHovered = $0 }
        .contextMenu {
            if !isPrivate {
                Button(action: onNewFolder) {
                    Label("New Bookmark Folder", systemImage: "folder.badge.plus")
                }
                Button(action: onImportFromBrowser) {
                    Label("Import from Browser...", systemImage: "square.and.arrow.down.on.square")
                }
                Button(action: onImportHTML) {
                    Label("Import Bookmarks HTML...", systemImage: "square.and.arrow.down")
                }
            }
        }
    }
}

private struct PinnedFolderModal: View {
    let title: String
    let fieldLabel: String
    let hint: String
    let iconName: String
    let initialName: String
    let confirmLabel: String
    let onConfirm: (String) -> Void
    let onDismiss: () -> Void

    @Environment(\.theme) private var theme
    @State private var name: String = ""

    private var trimmedName: String {
        name.trimmingCharacters(in: .whitespacesAndNewlines)
    }

    var body: some View {
        LinoDialogCard(
            width: 440,
            height: 268
        ) {
            VStack(alignment: .leading, spacing: 16) {
                Image(systemName: iconName)
                    .font(.system(size: 32, weight: .light))
                    .foregroundStyle(theme.mutedForeground)
                    .frame(height: 38, alignment: .leading)

                Text(LocalizedStringKey(title))
                    .font(.system(size: 22, weight: .semibold))
                    .foregroundStyle(theme.foreground)

                VStack(alignment: .leading, spacing: 8) {
                    Text(LocalizedStringKey(fieldLabel))
                        .font(.system(size: 13))
                        .foregroundStyle(theme.mutedForeground)

                    LinoInput(
                        text: $name,
                        placeholder: "e.g., Work, Reading, Tools...",
                        size: .md,
                        onSubmit: submit
                    )

                    HStack(spacing: 4) {
                        Image(systemName: "info.circle")
                            .font(.system(size: 11))
                        Text(LocalizedStringKey(hint))
                            .font(.system(size: 11))
                    }
                    .foregroundStyle(theme.mutedForeground)
                }

                Spacer(minLength: 0)

                HStack {
                    LinoButton(label: "Cancel", variant: .secondary, keyboardShortcut: "esc", action: onDismiss)
                    Spacer()
                    LinoButton(
                        label: confirmLabel,
                        isDisabled: trimmedName.isEmpty,
                        keyboardShortcut: "return",
                        action: submit
                    )
                }
            }
        }
        .onAppear {
            name = initialName
        }
    }

    private func submit() {
        guard !trimmedName.isEmpty else { return }
        onConfirm(trimmedName)
    }
}

private struct PinnedHeaderActionsPopover: View {
    let onNewFolder: () -> Void
    let onImportFromBrowser: () -> Void
    let onImportHTML: () -> Void

    @Environment(\.theme) private var theme
    @State private var hoveredItem: String?

    var body: some View {
        VStack(alignment: .leading, spacing: 2) {
            actionRow(
                id: "new-folder",
                title: "New Bookmark Folder",
                systemImage: "folder.badge.plus",
                action: onNewFolder
            )
            actionRow(
                id: "import-browser",
                title: "Import from Browser...",
                systemImage: "square.and.arrow.down.on.square",
                action: onImportFromBrowser
            )
            actionRow(
                id: "import-html",
                title: "Import Bookmarks HTML...",
                systemImage: "square.and.arrow.down",
                action: onImportHTML
            )
        }
        .padding(6)
        .frame(minWidth: 196)
    }

    @ViewBuilder
    private func actionRow(
        id: String,
        title: String,
        systemImage: String,
        action: @escaping () -> Void
    ) -> some View {
        let isHovered = hoveredItem == id
        Button(action: action) {
            HStack(spacing: 8) {
                Image(systemName: systemImage)
                    .font(.system(size: 12.5, weight: .regular))
                    .foregroundStyle(isHovered ? theme.foreground : theme.mutedForeground)
                    .frame(width: 16)
                Text(LocalizedStringKey(title))
                    .font(.system(size: 12.5, weight: .regular))
                    .foregroundStyle(theme.foreground)
                Spacer(minLength: 8)
            }
            .padding(.horizontal, 8)
            .frame(height: 28)
            .background(
                RoundedRectangle(cornerRadius: 6, style: .continuous)
                    .fill(isHovered ? theme.invertedSolidWindowBackgroundColor.opacity(0.08) : .clear)
            )
            .contentShape(RoundedRectangle(cornerRadius: 6, style: .continuous))
        }
        .buttonStyle(.plain)
        .onHover { hoveredItem = $0 ? id : (hoveredItem == id ? nil : hoveredItem) }
    }
}

private struct PinnedFolderHeaderRow: View {
    let folder: PinnedFolder
    let tabCount: Int
    let isDropTargeted: Bool
    let isEditable: Bool
    let onToggle: () -> Void
    let onRename: () -> Void
    let onDelete: () -> Void

    @Environment(\.theme) private var theme
    @Environment(\.colorScheme) private var colorScheme
    @State private var isHovering = false

    private var rowBackground: Color {
        if isDropTargeted {
            return theme.accent.opacity(0.12)
        }
        if isHovering {
            return theme.activeTabBackground.opacity(colorScheme == .dark ? 0.25 : 0.08)
        }
        return .clear
    }

    var body: some View {
        HStack(spacing: 8) {
            Image(systemName: "folder")
                .font(.system(size: 13.5, weight: .regular))
                .foregroundStyle(folder.isExpanded ? theme.foreground.opacity(0.72) : theme.mutedForeground)
                .frame(width: 16, height: 16)

            Text(folder.name)
                .font(.system(size: 13))
                .foregroundStyle(theme.foreground)
                .lineLimit(1)

            Spacer(minLength: 4)

            Image(systemName: "chevron.right")
                .font(.system(size: 9.5, weight: .medium))
                .foregroundStyle(theme.mutedForeground.opacity(isHovering ? 0.75 : 0.45))
                .rotationEffect(.degrees(folder.isExpanded ? 90 : 0))
                .animation(.easeInOut(duration: 0.16), value: folder.isExpanded)
        }
        .padding(.horizontal, 8)
        .frame(height: 34)
        .background(rowBackground, in: .rect(cornerRadius: 10))
        .overlay {
            if isDropTargeted {
                RoundedRectangle(cornerRadius: 10, style: .continuous)
                    .stroke(theme.accent.opacity(0.5), lineWidth: 1)
            }
        }
        .contentShape(RoundedRectangle(cornerRadius: 10, style: .continuous))
        .onTapGesture(perform: onToggle)
        .onHover { isHovering = $0 }
        .animation(.easeOut(duration: 0.12), value: isHovering)
        .contextMenu {
            if isEditable {
                Button(action: onRename) {
                    Label("Rename Folder...", systemImage: "pencil")
                }
                Button(role: .destructive, action: onDelete) {
                    Label("Delete Folder", systemImage: "trash")
                }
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
    let isPrivate: Bool
    var dragCoordinator: TabDragCoordinator?

    func dropEntered(info: DropInfo) {
        guard !isPrivate else { return }
        hoveredFolderDropID = targetFolderID
    }

    func dropExited(info: DropInfo) {
        if hoveredFolderDropID == targetFolderID {
            hoveredFolderDropID = nil
        }
    }

    func dropUpdated(info: DropInfo) -> DropProposal? {
        DropProposal(operation: isPrivate ? .forbidden : .move)
    }

    func performDrop(info: DropInfo) -> Bool {
        hoveredFolderDropID = nil
        guard !isPrivate else { return false }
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
    let isPrivate: Bool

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
        if !isPrivate, let uuid = draggedItem, uuid != item.id {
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
