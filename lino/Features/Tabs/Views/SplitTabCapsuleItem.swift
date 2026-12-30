import SwiftUI

/// Arc / Zen-style side-by-side Split Capsule for the sidebar.
///
/// Renders a paired `SplitViewGroup` inside a single 34pt rounded capsule matching `TabItem`'s
/// exact visual rhythm. Clicking either half activates the split group and focuses that pane;
/// hovering a half reveals its full title tooltip and compact close button; right-clicking
/// exposes dedicated Unsplit, Swap, Orientation, and tab management actions.
struct SplitTabCapsuleItem: View, Equatable {
    private struct TabRenderSnapshot: Equatable {
        let id: UUID
        let title: String
        let faviconLocalFile: URL?
        let favicon: URL?
        let faviconVersion: Int
        let isWebViewReady: Bool
        let isPlayingMedia: Bool
        let type: TabType
        let isAgentActive: Bool
    }

    let group: SplitViewGroup
    let tabs: [Tab]
    let activeTabID: UUID?
    let draggedItem: UUID?
    let activeAgentTabIDs: Set<UUID>
    let agentInterfaceEnabled: Bool
    var scrollGate: SidebarScrollGate?
    let onDrag: (UUID) -> NSItemProvider
    let onSelect: (Tab) -> Void
    let onPinToggle: (Tab) -> Void
    let onFavoriteToggle: (Tab) -> Void
    let onClose: (Tab) -> Void
    let onDuplicate: (Tab) -> Void
    let onMoveToContainer: (Tab, TabContainer) -> Void
    let onUnsplit: (Tab) -> Void
    var onUnsplitAll: (() -> Void)? = nil
    let onSwap: (Tab) -> Void
    let onToggleAxis: (Tab) -> Void
    var onApplyPreset: ((SplitLayoutPreset) -> Void)? = nil
    let availableContainers: [TabContainer]

    private let snapshots: [TabRenderSnapshot]
    private let focusedTabIDInGroup: UUID?

    @Environment(\.theme) private var theme
    @Environment(\.colorScheme) private var colorScheme
    @State private var hoveredTabID: UUID?

    init(
        group: SplitViewGroup,
        tabs: [Tab],
        activeTabID: UUID?,
        draggedItem: UUID?,
        activeAgentTabIDs: Set<UUID>,
        agentInterfaceEnabled: Bool,
        scrollGate: SidebarScrollGate? = nil,
        onDrag: @escaping (UUID) -> NSItemProvider,
        onSelect: @escaping (Tab) -> Void,
        onPinToggle: @escaping (Tab) -> Void,
        onFavoriteToggle: @escaping (Tab) -> Void,
        onClose: @escaping (Tab) -> Void,
        onDuplicate: @escaping (Tab) -> Void,
        onMoveToContainer: @escaping (Tab, TabContainer) -> Void,
        onUnsplit: @escaping (Tab) -> Void,
        onUnsplitAll: (() -> Void)? = nil,
        onSwap: @escaping (Tab) -> Void,
        onToggleAxis: @escaping (Tab) -> Void,
        onApplyPreset: ((SplitLayoutPreset) -> Void)? = nil,
        availableContainers: [TabContainer]
    ) {
        self.group = group
        self.tabs = tabs
        self.activeTabID = activeTabID
        self.draggedItem = draggedItem
        self.activeAgentTabIDs = activeAgentTabIDs
        self.agentInterfaceEnabled = agentInterfaceEnabled
        self.scrollGate = scrollGate
        self.onDrag = onDrag
        self.onSelect = onSelect
        self.onPinToggle = onPinToggle
        self.onFavoriteToggle = onFavoriteToggle
        self.onClose = onClose
        self.onDuplicate = onDuplicate
        self.onMoveToContainer = onMoveToContainer
        self.onUnsplit = onUnsplit
        self.onUnsplitAll = onUnsplitAll
        self.onSwap = onSwap
        self.onToggleAxis = onToggleAxis
        self.onApplyPreset = onApplyPreset
        self.availableContainers = availableContainers
        self.focusedTabIDInGroup = activeTabID.flatMap { id in
            tabs.contains(where: { $0.id == id }) ? id : nil
        }
        self.snapshots = tabs.map { tab in
            TabRenderSnapshot(
                id: tab.id,
                title: tab.title,
                faviconLocalFile: tab.faviconLocalFile,
                favicon: tab.favicon,
                faviconVersion: tab.faviconVersion,
                isWebViewReady: tab.isWebViewReady,
                isPlayingMedia: tab.isPlayingMedia,
                type: tab.type,
                isAgentActive: agentInterfaceEnabled && activeAgentTabIDs.contains(tab.id)
            )
        }
    }

    static func == (lhs: SplitTabCapsuleItem, rhs: SplitTabCapsuleItem) -> Bool {
        lhs.group == rhs.group
            && lhs.focusedTabIDInGroup == rhs.focusedTabIDInGroup
            && lhs.draggedItem == rhs.draggedItem
            && lhs.availableContainers.count == rhs.availableContainers.count
            && lhs.snapshots == rhs.snapshots
    }

    private var isGroupActive: Bool {
        guard let activeTabID else { return false }
        return tabs.contains(where: { $0.id == activeTabID })
    }

    private var isAnyDragging: Bool {
        guard let draggedItem else { return false }
        return tabs.contains(where: { $0.id == draggedItem })
    }

    private var showCenterDivider: Bool {
        !isGroupActive && hoveredTabID == nil
    }

    private var isTwoRowLayout: Bool {
        tabs.count >= 3
    }

    var body: some View {
        let outerShape = RoundedRectangle(cornerRadius: 10, style: .continuous)

        Group {
            if isTwoRowLayout {
                let firstRow = Array(tabs.prefix(2))
                let secondRow = Array(tabs.dropFirst(2))
                VStack(spacing: 2) {
                    capsuleRow(firstRow, rowHeight: 28)

                    Capsule()
                        .fill(
                            theme.invertedSolidWindowBackgroundColor.opacity(
                                colorScheme == .dark ? 0.14 : 0.11
                            )
                        )
                        .frame(height: 1)
                        .padding(.horizontal, 6)
                        .opacity(showCenterDivider ? 1 : 0.35)

                    capsuleRow(secondRow, rowHeight: 28)
                }
            } else {
                capsuleRow(tabs, rowHeight: 28)
                    .frame(height: 28)
            }
        }
        .padding(3)
        .frame(height: isTwoRowLayout ? 64 : 34)
        .background(outerBackground, in: outerShape)
        .overlay {
            outerShape
                .stroke(outerBorderColor, lineWidth: 0.5)
                .allowsHitTesting(false)
        }
        .opacity(isAnyDragging ? 0.45 : 1.0)
        .animation(.easeOut(duration: 0.14), value: focusedTabIDInGroup)
        .animation(.easeOut(duration: 0.12), value: hoveredTabID)
    }

    @ViewBuilder
    private func capsuleRow(_ rowTabs: [Tab], rowHeight: CGFloat) -> some View {
        HStack(spacing: 2) {
            ForEach(Array(rowTabs.enumerated()), id: \.element.id) { index, tab in
                if index > 0 {
                    Capsule()
                        .fill(
                            theme.invertedSolidWindowBackgroundColor.opacity(
                                colorScheme == .dark ? 0.16 : 0.13
                            )
                        )
                        .frame(width: 1, height: 14)
                        .opacity(showCenterDivider ? 1 : 0)
                }

                splitHalf(for: tab)
            }
        }
        .frame(height: rowHeight)
    }

    private var outerBackground: Color {
        if isGroupActive {
            return colorScheme == .dark
                ? theme.invertedSolidWindowBackgroundColor.opacity(0.08)
                : theme.activeTabBackground.opacity(0.14)
        }
        return theme.invertedSolidWindowBackgroundColor.opacity(colorScheme == .dark ? 0.065 : 0.055)
    }

    private var outerBorderColor: Color {
        if isGroupActive {
            return colorScheme == .dark
                ? Color.white.opacity(0.12)
                : theme.activeTabBackground.opacity(0.18)
        }
        return theme.invertedSolidWindowBackgroundColor.opacity(colorScheme == .dark ? 0.12 : 0.09)
    }

    @ViewBuilder
    private func splitHalf(for tab: Tab) -> some View {
        let isFocused = (activeTabID == tab.id)
        let isHovered = (hoveredTabID == tab.id)
        let isDraggingThis = (draggedItem == tab.id)
        let isAgentActive = agentInterfaceEnabled && activeAgentTabIDs.contains(tab.id)
        let innerShape = RoundedRectangle(cornerRadius: 7, style: .continuous)
        let fgColor: Color = if isFocused {
            .white
        } else if isGroupActive {
            theme.foreground.opacity(0.76)
        } else {
            theme.foreground
        }

        HStack(spacing: 5) {
            FavIcon(
                isWebViewReady: tab.isWebViewReady,
                favicon: tab.favicon,
                faviconLocalFile: tab.faviconLocalFile,
                textColor: fgColor,
                isPlayingMedia: tab.isPlayingMedia,
                adaptDarkGlyphForDarkBackground: isFocused || colorScheme == .dark
            )
            .id(tab.faviconVersion)

            Text(tab.title)
                .font(.system(size: 12.5, weight: isFocused ? .medium : .regular))
                .foregroundColor(fgColor)
                .lineLimit(1)
                .truncationMode(.tail)

            Spacer(minLength: 0)

            if isHovered, !isDraggingThis {
                Button {
                    onClose(tab)
                } label: {
                    Image(systemName: "xmark")
                        .font(.system(size: 9, weight: .semibold))
                        .foregroundColor(fgColor.opacity(0.85))
                        .frame(width: 16, height: 16)
                        .background(
                            RoundedRectangle(cornerRadius: 4.5, style: .continuous)
                                .fill(fgColor.opacity(0.14))
                        )
                }
                .buttonStyle(.plain)
                .help(L10n.string("Close Tab"))
            }
        }
        .padding(.horizontal, 6)
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .background(
            halfBackground(isFocused: isFocused, isHovered: isHovered),
            in: innerShape
        )
        .overlay {
            if isFocused {
                innerShape
                    .stroke(Color.white.opacity(colorScheme == .dark ? 0.12 : 0.08), lineWidth: 0.5)
                    .allowsHitTesting(false)
            }
        }
        .shadow(
            color: isFocused ? Color.black.opacity(colorScheme == .dark ? 0.20 : 0.12) : .clear,
            radius: 1.5,
            x: 0,
            y: 0.5
        )
        .overlay {
            if isAgentActive {
                TabAgentRainbowShimmer(tabID: tab.id, isSelected: isFocused, cornerRadius: 7)
            }
        }
        .contentShape(innerShape)
        .help(tab.title)
        .onTapGesture {
            onSelect(tab)
        }
        .onHover { hovering in
            if scrollGate?.isScrolling == true {
                if hoveredTabID == tab.id {
                    hoveredTabID = nil
                }
                return
            }
            if hovering {
                hoveredTabID = tab.id
            } else if hoveredTabID == tab.id {
                hoveredTabID = nil
            }
        }
        .onDrag {
            onDrag(tab.id)
        }
        .contextMenu {
            Button {
                onUnsplit(tab)
            } label: {
                Label(L10n.string("Unsplit Tab"), systemImage: "rectangle.split.2x1.slash")
            }

            if tabs.count >= 3, let onUnsplitAll {
                Button {
                    onUnsplitAll()
                } label: {
                    Label(L10n.string("Unsplit All"), systemImage: "rectangle.on.rectangle.slash")
                }
            }

            Button {
                onSwap(tab)
            } label: {
                Label(
                    tabs.count >= 3 ? L10n.string("Rotate Split Panes") : L10n.string("Swap Split Panes"),
                    systemImage: tabs.count >= 3 ? "arrow.triangle.2.circlepath" : "arrow.left.arrow.right"
                )
            }

            if tabs.count >= 3, let onApplyPreset {
                Menu {
                    Button {
                        onApplyPreset(.horizontal)
                    } label: {
                        Label(L10n.string("Columns Layout"), systemImage: "rectangle.split.3x1")
                    }
                    Button {
                        onApplyPreset(.vertical)
                    } label: {
                        Label(L10n.string("Rows Layout"), systemImage: "rectangle.split.1x2")
                    }
                    Button {
                        onApplyPreset(.grid)
                    } label: {
                        Label(L10n.string("Grid Layout"), systemImage: "rectangle.split.2x2")
                    }
                } label: {
                    Label(L10n.string("Split Layout"), systemImage: "rectangle.split.2x2")
                }
            } else {
                Button {
                    onToggleAxis(tab)
                } label: {
                    Label(
                        group.axis == .horizontal
                            ? L10n.string("Switch to Vertical Split")
                            : L10n.string("Switch to Horizontal Split"),
                        systemImage: group.axis == .horizontal ? "rectangle.split.1x2" : "rectangle.split.2x1"
                    )
                }
            }

            Divider()

            Button {
                onPinToggle(tab)
            } label: {
                Label(
                    tab.type == .pinned ? L10n.string("Unpin Tab") : L10n.string("Pin Tab"),
                    systemImage: tab.type == .pinned ? "pin.slash" : "pin"
                )
            }

            Button {
                onFavoriteToggle(tab)
            } label: {
                Label(
                    tab.type == .fav ? L10n.string("Remove from Favorites") : L10n.string("Add to Favorites"),
                    systemImage: tab.type == .fav ? "star.slash" : "star"
                )
            }

            Button {
                onDuplicate(tab)
            } label: {
                Label(L10n.string("Duplicate Tab"), systemImage: "doc.on.doc")
            }
            .disabled(!tab.isWebViewReady)

            if availableContainers.count > 1 {
                Menu {
                    ForEach(availableContainers) { container in
                        if container.id != tab.container.id {
                            Button {
                                onMoveToContainer(tab, container)
                            } label: {
                                Text("\(container.emoji) \(container.name)")
                            }
                        }
                    }
                } label: {
                    Label(L10n.string("Move to Space"), systemImage: "arrow.right.square")
                }
            }

            Divider()

            Button(role: .destructive) {
                onClose(tab)
            } label: {
                Label(L10n.string("Close Tab"), systemImage: "xmark")
            }
        }
    }

    private func halfBackground(isFocused: Bool, isHovered: Bool) -> Color {
        if isGroupActive, isFocused {
            return theme.activeTabBackground
        }
        if isHovered {
            return colorScheme == .dark
                ? Color.white.opacity(0.09)
                : theme.activeTabBackground.opacity(0.11)
        }
        return .clear
    }
}
