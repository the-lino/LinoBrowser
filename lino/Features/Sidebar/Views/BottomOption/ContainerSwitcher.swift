import AppKit
import SwiftData
import SwiftUI

private struct ContainerItemFramePreferenceKey: PreferenceKey {
    static var defaultValue: [UUID: CGRect] = [:]

    static func reduce(value: inout [UUID: CGRect], nextValue: () -> [UUID: CGRect]) {
        value.merge(nextValue(), uniquingKeysWith: { _, new in new })
    }
}

private struct ContainerContentWidthPreferenceKey: PreferenceKey {
    static var defaultValue: CGFloat = 0

    static func reduce(value: inout CGFloat, nextValue: () -> CGFloat) {
        value = max(value, nextValue())
    }
}

private struct TooltipWidthPreferenceKey: PreferenceKey {
    static var defaultValue: CGFloat = 0

    static func reduce(value: inout CGFloat, nextValue: () -> CGFloat) {
        value = max(value, nextValue())
    }
}

private final class ContainerSwitcherController: ObservableObject {
    var onScroll: ((NSEvent) -> NSEvent?)?
    private var monitor: Any?
    private var edgeScrollTimer: Timer?
    private var edgeScrollDirection: CGFloat = 0
    private var onEdgeScrollTick: ((CGFloat) -> Void)?

    func startScrollMonitor() {
        guard monitor == nil else { return }
        monitor = NSEvent.addLocalMonitorForEvents(matching: .scrollWheel) { [weak self] event in
            guard let self, let onScroll = self.onScroll else { return event }
            return onScroll(event)
        }
    }

    func stopScrollMonitor() {
        if let monitor {
            NSEvent.removeMonitor(monitor)
            self.monitor = nil
        }
    }

    func updateEdgeScroll(direction: CGFloat, onTick: @escaping (CGFloat) -> Void) {
        onEdgeScrollTick = onTick
        guard direction != 0 else {
            stopEdgeScroll()
            return
        }
        edgeScrollDirection = direction
        guard edgeScrollTimer == nil else { return }
        let timer = Timer(timeInterval: 1.0 / 60.0, repeats: true) { [weak self] _ in
            guard let self, self.edgeScrollDirection != 0 else { return }
            self.onEdgeScrollTick?(self.edgeScrollDirection)
        }
        RunLoop.main.add(timer, forMode: .common)
        edgeScrollTimer = timer
    }

    func stopEdgeScroll() {
        edgeScrollTimer?.invalidate()
        edgeScrollTimer = nil
        edgeScrollDirection = 0
        onEdgeScrollTick = nil
    }

    func stopAll() {
        stopScrollMonitor()
        stopEdgeScroll()
        onScroll = nil
    }

    deinit {
        stopAll()
    }
}

struct ContainerSwitcher: View {
    private enum DragMode: Equatable {
        case none
        case scrolling
        case reordering(UUID)
        case ignored
    }

    private static let coordinateSpaceName = "ContainerSwitcherViewport"
    private static let dragActivationThreshold: CGFloat = 4
    private static let itemSpacing: CGFloat = 2
    private static let edgeAutoScrollInset: CGFloat = 20
    private static let edgeAutoScrollStep: CGFloat = 4

    var allowsReordering: Bool = true
    let onContainerSelected: (TabContainer) -> Void

    @Environment(\.theme) private var theme
    @Environment(\.window) private var window: NSWindow?
    @EnvironmentObject var tabManager: TabManager
    @EnvironmentObject var dialogManager: DialogManager
    @EnvironmentObject var privacyMode: PrivacyMode
    @ObservedObject private var settings = SettingsStore.shared
    @Query(sort: \TabContainer.createdAt, order: .forward) var rawContainers: [TabContainer]

    @State private var hoveredContainer: UUID?
    @State private var isSwitcherHovered = false
    @State private var viewportWidth: CGFloat = 0
    @State private var contentWidth: CGFloat = 0
    @State private var scrollOffset: CGFloat = 0
    @State private var itemFrames: [UUID: CGRect] = [:]
    @State private var tooltipWidth: CGFloat = 0
    @State private var pendingRevealContainerID: UUID?
    @State private var userScrolledAwayFromActive = false

    @State private var dragMode: DragMode = .none
    @State private var scrollDragStartOffset: CGFloat = 0
    @State private var dragPointerX: CGFloat?
    @State private var dragPointerOffsetFromCenter: CGFloat = 0
    @StateObject private var controller = ContainerSwitcherController()

    private var maxScrollOffset: CGFloat {
        max(0, contentWidth - viewportWidth)
    }

    private var canScroll: Bool {
        maxScrollOffset > 0.5
    }

    var body: some View {
        let orderedContainers = settings.sortedContainers(rawContainers)

        GeometryReader { geometry in
            let currentViewportWidth = geometry.size.width

            ZStack(alignment: .leading) {
                HStack(alignment: .center, spacing: Self.itemSpacing) {
                    ForEach(orderedContainers, id: \.id) { container in
                        containerButton(for: container, orderedContainers: orderedContainers)
                    }
                }
                .fixedSize(horizontal: true, vertical: false)
                .background(
                    GeometryReader { contentGeo in
                        Color.clear.preference(
                            key: ContainerContentWidthPreferenceKey.self,
                            value: contentGeo.size.width
                        )
                    }
                )
                .offset(x: canScroll ? -scrollOffset : max(0, (currentViewportWidth - contentWidth) / 2))
            }
            .frame(width: currentViewportWidth, height: ContainerConstants.UI.normalButtonWidth, alignment: .leading)
            .clipped()
            .mask(scrollEdgeMask)
            .contentShape(Rectangle())
            .gesture(backgroundScrollGesture)
            .coordinateSpace(name: Self.coordinateSpaceName)
            .onAppear {
                viewportWidth = currentViewportWidth
                installScrollWheelMonitor()
                userScrolledAwayFromActive = false
                pendingRevealContainerID = tabManager.activeContainer?.id
                flushPendingReveal(animated: false)
            }
            .onChange(of: currentViewportWidth) { _, newWidth in
                viewportWidth = newWidth
                clampScrollOffset()
                requestRevealActiveIfTracking(animated: false)
            }
            .onDisappear {
                controller.stopAll()
            }
        }
        .frame(height: ContainerConstants.UI.normalButtonWidth)
        .onPreferenceChange(ContainerContentWidthPreferenceKey.self) { newWidth in
            contentWidth = newWidth
            clampScrollOffset()
            requestRevealActiveIfTracking(animated: false)
        }
        .onPreferenceChange(ContainerItemFramePreferenceKey.self) { frames in
            itemFrames = frames
            flushPendingReveal(animated: false)
        }
        .onHover { hovering in
            isSwitcherHovered = hovering
            if !hovering {
                hoveredContainer = nil
            }
        }
        .onChange(of: tabManager.activeContainer?.id) { _, activeID in
            userScrolledAwayFromActive = false
            pendingRevealContainerID = activeID
            flushPendingReveal(animated: true)
        }
        .overlay(alignment: .topLeading) {
            hoverTooltipOverlay(orderedContainers: orderedContainers)
        }
    }

    // MARK: - Container Button

    @ViewBuilder
    private func containerButton(for container: TabContainer, orderedContainers: [TabContainer]) -> some View {
        let isActive = tabManager.activeContainer?.id == container.id
        let isHovered = hoveredContainer == container.id && dragMode == .none
        let isDraggingThis = dragMode == .reordering(container.id)
        let tabCount = Self.openTabCount(in: container)
        let showsTabCount = settings.showSpaceTabCount && tabCount > 0
        let fontSize: CGFloat = container.emoji == ContainerConstants.defaultEmoji ? 24 : 12
        let dragOffsetX = visualDragOffsetX(for: container.id)

        // Outer slot remains stationary so GeometryReader always measures the true un-offset slot frame.
        ZStack {
            HStack(spacing: 3) {
                Text(container.emoji)
                    .font(.system(size: fontSize))
                    .foregroundColor(container.emoji == ContainerConstants.defaultEmoji ? .primary : .secondary)

                if showsTabCount {
                    Text("\(tabCount)")
                        .font(.system(size: 10, weight: .medium).monospacedDigit())
                        .foregroundStyle(isActive ? theme.foreground.opacity(0.85) : theme.mutedForeground)
                        .lineLimit(1)
                        .fixedSize()
                }
            }
            .padding(.horizontal, showsTabCount ? 6 : 0)
            .frame(
                minWidth: ContainerConstants.UI.normalButtonWidth,
                minHeight: ContainerConstants.UI.normalButtonWidth,
                maxHeight: ContainerConstants.UI.normalButtonWidth
            )
            .grayscale(!isActive && !isHovered && !isDraggingThis ? 0.5 : 0)
            .opacity(isDraggingThis ? 0.95 : (!isActive ? 0.55 : 1))
            .background(
                isDraggingThis
                    ? theme.invertedSolidWindowBackgroundColor.opacity(0.22)
                    : isActive
                    ? theme.invertedSolidWindowBackgroundColor.opacity(0.15)
                    : isHovered
                    ? theme.invertedSolidWindowBackgroundColor.opacity(0.1)
                    : .clear
            )
            .cornerRadius(8)
            .shadow(
                color: isDraggingThis ? Color.black.opacity(0.16) : .clear,
                radius: isDraggingThis ? 4 : 0,
                y: isDraggingThis ? 2 : 0
            )
            .scaleEffect(isDraggingThis ? 1.05 : 1.0)
            .offset(x: dragOffsetX)
        }
        .contentShape(RoundedRectangle(cornerRadius: 8))
        .background(
            GeometryReader { slotGeo in
                Color.clear.preference(
                    key: ContainerItemFramePreferenceKey.self,
                    value: [container.id: slotGeo.frame(in: .named(Self.coordinateSpaceName))]
                )
            }
        )
        .zIndex(isDraggingThis ? 10 : 0)
        .animation(.easeOut(duration: 0.15), value: isActive || isHovered)
        .accessibilityElement(children: .combine)
        .accessibilityLabel(container.name)
        .accessibilityValue(showsTabCount ? "\(tabCount)" : "")
        .accessibilityAddTraits(isActive ? [.isButton, .isSelected] : .isButton)
        .accessibilityAction {
            onContainerSelected(container)
        }
        .onHover { isHovering in
            guard dragMode == .none else { return }
            withAnimation(.easeOut(duration: 0.12)) {
                if isHovering {
                    hoveredContainer = container.id
                } else if hoveredContainer == container.id {
                    hoveredContainer = nil
                }
            }
        }
        .highPriorityGesture(itemInteractionGesture(for: container, orderedContainers: orderedContainers))
        .contextMenu {
            if !privacyMode.isPrivate {
                Button("Edit Container") {
                    dialogManager.show { id in
                        EditContainerModal(
                            container: container,
                            dismiss: { dialogManager.dismiss(id: id) }
                        )
                        .environmentObject(tabManager)
                    }
                }
                Button("Duplicate Space") {
                    _ = tabManager.duplicateContainer(container)
                }
                Button("New Ephemeral Space") {
                    _ = tabManager.createContainer(name: L10n.string("Ephemeral"), emoji: "🕶️", isEphemeral: true)
                }
                Divider()
                Button("Delete Container") {
                    dialogManager.confirm(
                        title: L10n.format("Delete \"%@\"?", container.name),
                        message: L10n.string("All tabs and history in this space will be permanently removed."),
                        icon: .spaceCards,
                        confirmLabel: L10n.string("Delete"),
                        variant: .destructive
                    ) {
                        tabManager.deleteContainer(container)
                    }
                }
                .disabled(orderedContainers.count == 1) // disabled to avoid crashes
            }
        }
    }

    // MARK: - Hover Tooltip

    @ViewBuilder
    private func hoverTooltipOverlay(orderedContainers: [TabContainer]) -> some View {
        if dragMode == .none,
           let hoveredID = hoveredContainer,
           let container = orderedContainers.first(where: { $0.id == hoveredID }),
           let frame = itemFrames[hoveredID],
           !container.name.isEmpty
        {
            let desiredX = frame.midX - tooltipWidth / 2
            let clampedX = min(max(0, desiredX), max(0, viewportWidth - tooltipWidth))

            Text(container.name)
                .font(.system(size: 11, weight: .medium))
                .foregroundStyle(theme.foreground)
                .lineLimit(1)
                .truncationMode(.tail)
                .frame(maxWidth: max(80, viewportWidth))
                .padding(.horizontal, 8)
                .padding(.vertical, 4)
                .background(
                    RoundedRectangle(cornerRadius: 6, style: .continuous)
                        .fill(theme.popoverBackground)
                        .shadow(color: Color.black.opacity(0.18), radius: 6, x: 0, y: 2)
                )
                .overlay(
                    RoundedRectangle(cornerRadius: 6, style: .continuous)
                        .stroke(theme.foreground.opacity(0.1), lineWidth: 0.5)
                )
                .background(
                    GeometryReader { tipGeo in
                        Color.clear.preference(
                            key: TooltipWidthPreferenceKey.self,
                            value: tipGeo.size.width
                        )
                    }
                )
                .onPreferenceChange(TooltipWidthPreferenceKey.self) { width in
                    if width > 0 {
                        tooltipWidth = width
                    }
                }
                .fixedSize()
                .offset(x: clampedX, y: -30)
                .allowsHitTesting(false)
                .transition(.opacity.combined(with: .scale(scale: 0.94, anchor: .bottom)))
        }
    }

    // MARK: - Scroll Edge Mask

    @ViewBuilder
    private var scrollEdgeMask: some View {
        if canScroll {
            let showLeftFade = scrollOffset > 1
            let showRightFade = scrollOffset < maxScrollOffset - 1
            HStack(spacing: 0) {
                if showLeftFade {
                    LinearGradient(
                        colors: [.clear, .black],
                        startPoint: .leading,
                        endPoint: .trailing
                    )
                    .frame(width: 12)
                }
                Color.black
                if showRightFade {
                    LinearGradient(
                        colors: [.black, .clear],
                        startPoint: .leading,
                        endPoint: .trailing
                    )
                    .frame(width: 12)
                }
            }
        } else {
            Rectangle()
        }
    }

    // MARK: - Gestures

    private func itemInteractionGesture(
        for container: TabContainer,
        orderedContainers: [TabContainer]
    ) -> some Gesture {
        DragGesture(minimumDistance: 0, coordinateSpace: .named(Self.coordinateSpaceName))
            .onChanged { value in
                handleItemDragChanged(value, for: container, orderedContainers: orderedContainers)
            }
            .onEnded { value in
                handleItemDragEnded(value, for: container)
            }
    }

    private var backgroundScrollGesture: some Gesture {
        DragGesture(minimumDistance: Self.dragActivationThreshold, coordinateSpace: .named(Self.coordinateSpaceName))
            .onChanged { value in
                guard canScroll else { return }
                if dragMode == .none {
                    dragMode = .scrolling
                    hoveredContainer = nil
                    userScrolledAwayFromActive = true
                    pendingRevealContainerID = nil
                    scrollDragStartOffset = scrollOffset
                }
                if dragMode == .scrolling {
                    scrollOffset = clampedScrollOffset(scrollDragStartOffset - value.translation.width)
                }
            }
            .onEnded { value in
                guard dragMode == .scrolling else { return }
                let target = clampedScrollOffset(scrollDragStartOffset - value.predictedEndTranslation.width)
                withAnimation(.interpolatingSpring(stiffness: 180, damping: 24)) {
                    scrollOffset = target
                }
                dragMode = .none
            }
    }

    private func handleItemDragChanged(
        _ value: DragGesture.Value,
        for container: TabContainer,
        orderedContainers: [TabContainer]
    ) {
        let distance = hypot(value.translation.width, value.translation.height)

        if dragMode == .none {
            guard distance >= Self.dragActivationThreshold else { return }
            hoveredContainer = nil
            pendingRevealContainerID = nil

            let isCommandPressed = NSEvent.modifierFlags.contains(.command)
            if allowsReordering, isCommandPressed, !privacyMode.isPrivate, orderedContainers.count > 1 {
                dragMode = .reordering(container.id)
                let startCenter = itemFrames[container.id]?.midX ?? value.startLocation.x
                dragPointerOffsetFromCenter = startCenter - value.startLocation.x
                dragPointerX = value.location.x
            } else if canScroll {
                dragMode = .scrolling
                userScrolledAwayFromActive = true
                scrollDragStartOffset = scrollOffset
            } else {
                dragMode = .ignored
            }
        }

        switch dragMode {
        case .reordering(let draggedID):
            dragPointerX = value.location.x
            updateEdgeAutoScroll(draggedID: draggedID, pointerX: value.location.x)
            reorderIfCrossedNeighbor(draggedID: draggedID, pointerX: value.location.x)
        case .scrolling:
            scrollOffset = clampedScrollOffset(scrollDragStartOffset - value.translation.width)
        case .none, .ignored:
            break
        }
    }

    private func handleItemDragEnded(_ value: DragGesture.Value, for container: TabContainer) {
        controller.stopEdgeScroll()
        switch dragMode {
        case .none:
            onContainerSelected(container)
        case .scrolling:
            let target = clampedScrollOffset(scrollDragStartOffset - value.predictedEndTranslation.width)
            withAnimation(.interpolatingSpring(stiffness: 180, damping: 24)) {
                scrollOffset = target
            }
        case .reordering(let draggedID):
            reorderIfCrossedNeighbor(draggedID: draggedID, pointerX: value.location.x)
            withAnimation(.spring(response: 0.22, dampingFraction: 0.85)) {
                dragPointerX = nil
                dragPointerOffsetFromCenter = 0
            }
        case .ignored:
            break
        }
        dragMode = .none
    }

    private func visualDragOffsetX(for containerID: UUID) -> CGFloat {
        guard dragMode == .reordering(containerID),
              let pointerX = dragPointerX,
              let slotFrame = itemFrames[containerID]
        else { return 0 }
        let desiredCenterX = pointerX + dragPointerOffsetFromCenter
        return desiredCenterX - slotFrame.midX
    }

    static func openTabCount(in container: TabContainer) -> Int {
        container.tabs.reduce(into: 0) { count, tab in
            if tab.type == .normal {
                count += 1
            }
        }
    }

    static func targetReorderDestination(
        draggedID: UUID,
        orderedIDs: [UUID],
        slotFrames: [UUID: CGRect],
        desiredCenterX: CGFloat
    ) -> UUID? {
        guard let currentIndex = orderedIDs.firstIndex(of: draggedID),
              let currentFrame = slotFrames[draggedID]
        else { return nil }

        if desiredCenterX < currentFrame.midX {
            var targetID: UUID?
            for index in stride(from: currentIndex - 1, through: 0, by: -1) {
                let candidateID = orderedIDs[index]
                guard let candidateFrame = slotFrames[candidateID] else { continue }
                if desiredCenterX < candidateFrame.midX {
                    targetID = candidateID
                } else {
                    break
                }
            }
            return targetID
        } else if desiredCenterX > currentFrame.midX {
            var targetID: UUID?
            for index in (currentIndex + 1) ..< orderedIDs.count {
                let candidateID = orderedIDs[index]
                guard let candidateFrame = slotFrames[candidateID] else { continue }
                if desiredCenterX > candidateFrame.midX {
                    targetID = candidateID
                } else {
                    break
                }
            }
            return targetID
        }
        return nil
    }

    private func reorderIfCrossedNeighbor(draggedID: UUID, pointerX: CGFloat) {
        let ordered = settings.sortedContainers(rawContainers)
        let desiredCenterX = pointerX + dragPointerOffsetFromCenter
        guard let targetID = Self.targetReorderDestination(
            draggedID: draggedID,
            orderedIDs: ordered.map(\.id),
            slotFrames: itemFrames,
            desiredCenterX: desiredCenterX
        ) else { return }

        withAnimation(.spring(response: 0.22, dampingFraction: 0.82)) {
            settings.reorderContainers(rawContainers, moving: draggedID, to: targetID)
        }
        performHapticFeedback(pattern: .generic)
    }

    private func updateEdgeAutoScroll(draggedID: UUID, pointerX: CGFloat) {
        guard canScroll else {
            controller.stopEdgeScroll()
            return
        }

        let direction: CGFloat
        if pointerX < Self.edgeAutoScrollInset, scrollOffset > 0 {
            direction = -1
        } else if pointerX > viewportWidth - Self.edgeAutoScrollInset, scrollOffset < maxScrollOffset {
            direction = 1
        } else {
            direction = 0
        }

        controller.updateEdgeScroll(direction: direction) { dir in
            guard dragMode == .reordering(draggedID), let currentPointerX = dragPointerX else {
                controller.stopEdgeScroll()
                return
            }
            let nextOffset = clampedScrollOffset(scrollOffset + dir * Self.edgeAutoScrollStep)
            if abs(nextOffset - scrollOffset) < 0.01 {
                controller.stopEdgeScroll()
                return
            }
            scrollOffset = nextOffset
            reorderIfCrossedNeighbor(draggedID: draggedID, pointerX: currentPointerX)
        }
    }

    // MARK: - Scrolling Helpers

    private func clampedScrollOffset(_ proposed: CGFloat) -> CGFloat {
        min(max(0, proposed), maxScrollOffset)
    }

    private func clampScrollOffset() {
        let clamped = clampedScrollOffset(scrollOffset)
        if clamped != scrollOffset {
            scrollOffset = clamped
        }
    }

    private func requestRevealActiveIfTracking(animated: Bool) {
        guard !userScrolledAwayFromActive, dragMode == .none,
              let activeID = tabManager.activeContainer?.id
        else { return }
        pendingRevealContainerID = activeID
        flushPendingReveal(animated: animated, clearPending: false)
    }

    private func flushPendingReveal(animated: Bool, clearPending: Bool = true) {
        guard let targetID = pendingRevealContainerID,
              viewportWidth > 0,
              let frame = itemFrames[targetID]
        else { return }

        if canScroll {
            let padding: CGFloat = 6
            var target = scrollOffset
            if frame.minX < padding {
                target = clampedScrollOffset(scrollOffset + (frame.minX - padding))
            } else if frame.maxX > viewportWidth - padding {
                target = clampedScrollOffset(scrollOffset + (frame.maxX - (viewportWidth - padding)))
            }
            if abs(target - scrollOffset) > 0.5 {
                if animated {
                    withAnimation(.easeOut(duration: 0.2)) {
                        scrollOffset = target
                    }
                } else {
                    scrollOffset = target
                }
            }
        }
        if clearPending {
            pendingRevealContainerID = nil
        }
    }

    private func installScrollWheelMonitor() {
        controller.onScroll = { event in
            guard isSwitcherHovered, canScroll, dragMode == .none else { return event }
            if let window, event.window !== window {
                return event
            }
            let delta = abs(event.scrollingDeltaX) > 0.1 ? event.scrollingDeltaX : event.scrollingDeltaY
            guard abs(delta) > 0.1 else { return event }
            userScrolledAwayFromActive = true
            pendingRevealContainerID = nil
            let multiplier: CGFloat = event.hasPreciseScrollingDeltas ? 1.0 : 12.0
            scrollOffset = clampedScrollOffset(scrollOffset - delta * multiplier)
            return nil
        }
        controller.startScrollMonitor()
    }
}
