import AppKit
import Foundation
@testable import Lino
import SwiftData
import Testing

@Suite(.serialized)
struct SplitViewStoreTests {
    @MainActor
    private func makeTabManager(splitStore: SplitViewStore? = nil) throws -> (TabManager, TabContainer, ModelContext) {
        let modelContainer = try ModelConfiguration.createLinoContainer(isPrivate: true)
        let modelContext = ModelContext(modelContainer)
        let media = MediaController()
        let manager = TabManager(
            modelContainer: modelContainer,
            modelContext: modelContext,
            mediaController: media,
            startBackgroundMaintenance: false,
            isPrivateWindow: false,
            splitViewStore: splitStore ?? SplitViewStore.ephemeral()
        )
        manager.suppressesWebViewCreation = true
        let container = manager.activeContainer ?? manager.createContainer(name: "Work", emoji: "🧪")
        return (manager, container, modelContext)
    }

    @MainActor
    private func makeTab(
        title: String,
        urlString: String,
        container: TabContainer,
        type: TabType = .normal,
        order: Int,
        context: ModelContext,
        manager: TabManager
    ) -> Tab {
        let tab = Tab(
            url: URL(string: urlString)!,
            title: title,
            container: container,
            type: type,
            order: order,
            tabManager: manager,
            isPrivate: false
        )
        context.insert(tab)
        container.tabs.append(tab)
        return tab
    }

    // MARK: - Store Persistence & Topology

    @Test @MainActor func createsSwapsTogglesResizesUnsplitsAndPersistsAcrossReload() throws {
        let tempFile = FileManager.default.temporaryDirectory
            .appendingPathComponent("lino-split-store-\(UUID().uuidString).json")
        defer { try? FileManager.default.removeItem(at: tempFile) }

        let spaceA = UUID()
        let spaceB = UUID()
        let tab1 = UUID()
        let tab2 = UUID()
        let tab3 = UUID()

        let store = SplitViewStore(fileURL: tempFile, persistsToDisk: true)
        #expect(store.createOrUpdateSplit(anchorTabID: tab1, newTabID: tab1, in: spaceA) == nil)

        let created = try #require(
            store.createOrUpdateSplit(anchorTabID: tab1, newTabID: tab2, in: spaceA, axis: .horizontal)
        )
        #expect(created.group.tabIDs == [tab1, tab2])
        #expect(created.group.axis == .horizontal)
        #expect(created.group.primaryRatio == 0.5)
        #expect(created.displacedTabIDs.isEmpty)
        #expect(store.groups(for: spaceB).isEmpty)

        // Resize ratio clamps to [0.2, 0.8]
        store.updateRatios([0.05, 0.95], for: created.group.id, spaceID: spaceA, persist: true)
        #expect(store.group(id: created.group.id, in: spaceA)?.primaryRatio == SplitViewGroup.minPrimaryRatio)

        store.updateRatios([0.65, 0.35], for: created.group.id, spaceID: spaceA, persist: true)
        #expect(abs((store.group(id: created.group.id, in: spaceA)?.primaryRatio ?? 0) - 0.65) < 0.0001)

        // Swap reverses both pane order and ratio
        let swapped = try #require(store.swapPanes(in: created.group.id, spaceID: spaceA))
        #expect(swapped.tabIDs == [tab2, tab1])
        #expect(abs(swapped.primaryRatio - 0.35) < 0.0001)

        // Toggle axis
        let toggled = try #require(store.toggleAxis(in: created.group.id, spaceID: spaceA))
        #expect(toggled.axis == .vertical)

        // Reload from disk verifies JSON persistence
        let reloaded = SplitViewStore(fileURL: tempFile, persistsToDisk: true)
        let loadedGroup = try #require(reloaded.group(containing: tab1, in: spaceA))
        #expect(loadedGroup.tabIDs == [tab2, tab1])
        #expect(loadedGroup.axis == .vertical)
        #expect(abs(loadedGroup.primaryRatio - 0.35) < 0.0001)

        // Adding a 3rd tab displaces the companion non-destructively
        let replaced = try #require(
            reloaded.createOrUpdateSplit(
                anchorTabID: tab1,
                newTabID: tab3,
                in: spaceA,
                axis: .horizontal,
                insertFirst: true
            )
        )
        #expect(replaced.group.tabIDs == [tab3, tab1])
        #expect(replaced.displacedTabIDs == [tab2])
        #expect(reloaded.group(containing: tab2, in: spaceA) == nil)

        // Pruning drops groups whose members no longer exist
        reloaded.pruneMissingTabs(validTabIDs: [tab1], in: spaceA)
        #expect(reloaded.groups(for: spaceA).isEmpty)
    }

    // MARK: - TabManager Integration & Same-Space Guard

    @Test @MainActor func rejectsCrossSpaceSplitAndHandlesCloseVsUnsplitSemantics() throws {
        let (manager, spaceA, context) = try makeTabManager()
        let spaceB = manager.createContainer(name: "Personal", emoji: "🏠")

        let tabA1 = makeTab(title: "GitHub", urlString: "https://github.com", container: spaceA, order: 3, context: context, manager: manager)
        let tabA2 = makeTab(title: "Docs", urlString: "https://developer.apple.com", container: spaceA, order: 2, context: context, manager: manager)
        let tabB1 = makeTab(title: "Mail", urlString: "https://mail.example.com", container: spaceB, order: 1, context: context, manager: manager)

        manager.activateTab(tabA1)

        // Strictly reject cross-Space split
        #expect(manager.splitTab(tabA1, with: tabB1) == nil)
        #expect(manager.activeSplitGroup == nil)
        #expect(manager.visibleTabs.map(\.id) == [tabA1.id])

        // Pair same-Space tabs
        let group = try #require(manager.splitTab(tabA1, with: tabA2, axis: .horizontal, focusSecondary: true))
        #expect(group.tabIDs == [tabA1.id, tabA2.id])
        #expect(manager.activeTab?.id == tabA2.id)
        #expect(manager.visibleTabs.map(\.id) == [tabA1.id, tabA2.id])

        // Focus adjacent switches focus without leaving split
        manager.focusAdjacentSplitPane()
        #expect(manager.activeTab?.id == tabA1.id)
        #expect(manager.visibleTabs.map(\.id) == [tabA1.id, tabA2.id])

        // Unsplit dissolves group while keeping BOTH tabs open
        manager.unsplitActiveTab()
        #expect(manager.activeSplitGroup == nil)
        #expect(manager.visibleTabs.map(\.id) == [tabA1.id])
        #expect(spaceA.tabs.contains(where: { $0.id == tabA1.id }))
        #expect(spaceA.tabs.contains(where: { $0.id == tabA2.id }))

        // Re-split and close focused pane -> closes ONLY focused pane, focuses remaining sibling
        _ = manager.splitTab(tabA1, with: tabA2, axis: .horizontal, focusSecondary: true)
        #expect(manager.activeTab?.id == tabA2.id)
        manager.closeActiveTab()

        #expect(manager.activeSplitGroup == nil)
        #expect(manager.activeTab?.id == tabA1.id)
        #expect(!spaceA.tabs.contains(where: { $0.id == tabA2.id }))
        #expect(spaceA.tabs.contains(where: { $0.id == tabA1.id }))
    }

    @Test @MainActor func movingTabToAnotherSpaceAutoUnsplitsOldSpace() throws {
        let (manager, spaceA, context) = try makeTabManager()
        let spaceB = manager.createContainer(name: "Other", emoji: "🌍")

        let tab1 = makeTab(title: "One", urlString: "https://one.example.com", container: spaceA, order: 2, context: context, manager: manager)
        let tab2 = makeTab(title: "Two", urlString: "https://two.example.com", container: spaceA, order: 1, context: context, manager: manager)
        manager.activateTab(tab1)
        _ = manager.splitTab(tab1, with: tab2)
        #expect(manager.activeSplitGroup != nil)

        manager.moveTabToContainer(tab2, toContainer: spaceB)
        #expect(manager.activeSplitGroup == nil)
        #expect(manager.splitViewStore.groups(for: spaceA.id).isEmpty)
    }

    // MARK: - 3-State Freeze & Memory Protection

    @Test @MainActor func freezeAndEvictionProtectBothVisibleSplitPanes() throws {
        let (manager, space, context) = try makeTabManager()
        let now = Date()
        let longAgo = now.addingTimeInterval(-3600)

        let leftTab = makeTab(title: "Left", urlString: "https://left.example.com", container: space, order: 3, context: context, manager: manager)
        let rightTab = makeTab(title: "Right", urlString: "https://right.example.com", container: space, order: 2, context: context, manager: manager)
        let bgTab = makeTab(title: "Background", urlString: "https://bg.example.com", container: space, order: 1, context: context, manager: manager)

        leftTab.isWebViewReady = true
        rightTab.isWebViewReady = true
        bgTab.isWebViewReady = true

        manager.activateTab(leftTab)
        _ = manager.splitTab(leftTab, with: rightTab, focusSecondary: false)

        // Force old access timestamps on all three to test freeze/eviction protection directly
        leftTab.lastAccessedAt = longAgo
        rightTab.lastAccessedAt = longAgo
        bgTab.lastAccessedAt = longAgo

        var frozenIDs: [UUID] = []
        let frozenCount = manager.freezeIdleBackgroundTabs(
            now: now,
            normalMinIdleSeconds: 60,
            containers: [space],
            freezeAction: { tab in
                frozenIDs.append(tab.id)
                return true
            }
        )
        #expect(frozenCount == 1)
        #expect(frozenIDs == [bgTab.id])
        #expect(!frozenIDs.contains(leftTab.id))
        #expect(!frozenIDs.contains(rightTab.id))

        // Runaway eviction must also spare unfocused visible split sibling
        let evicted = manager.evictRunawayIdleWebViewIfNeeded(
            now: now,
            minIdleSeconds: 60,
            thresholdBytes: 100 * 1024 * 1024,
            containers: [space],
            footprintProvider: { tab in
                tab.id == rightTab.id ? (2 * 1024 * 1024 * 1024) : (10 * 1024 * 1024)
            }
        )
        #expect(evicted == false)
        #expect(rightTab.isWebViewReady == true)
    }

    // MARK: - Sidebar Row Deduplication

    @Test @MainActor func sidebarSplitRowBuilderDeduplicatesCrossSectionSplits() throws {
        let (manager, space, context) = try makeTabManager()
        let pinnedTab = makeTab(title: "Pinned", urlString: "https://pinned.example.com", container: space, type: .pinned, order: 3, context: context, manager: manager)
        let normalPaired = makeTab(title: "Paired Normal", urlString: "https://paired.example.com", container: space, type: .normal, order: 2, context: context, manager: manager)
        let normalSolo = makeTab(title: "Solo Normal", urlString: "https://solo.example.com", container: space, type: .normal, order: 1, context: context, manager: manager)

        let group = SplitViewGroup(spaceID: space.id, tabIDs: [pinnedTab.id, normalPaired.id], axis: .horizontal)

        let pinnedRows = SidebarSplitRowBuilder.buildRows(
            sectionTabs: [pinnedTab],
            allSpaceTabs: [pinnedTab, normalPaired, normalSolo],
            groups: [group],
            section: .pinned
        )
        let normalRows = SidebarSplitRowBuilder.buildRows(
            sectionTabs: [normalPaired, normalSolo],
            allSpaceTabs: [pinnedTab, normalPaired, normalSolo],
            groups: [group],
            section: .normal
        )

        #expect(pinnedRows.count == 1)
        if case let .split(emittedGroup, members) = pinnedRows[0] {
            #expect(emittedGroup.id == group.id)
            #expect(members.map(\.id) == [pinnedTab.id, normalPaired.id])
        } else {
            Issue.record("Expected split capsule in pinned section")
        }

        // Normal section must NOT duplicate `normalPaired`; only `normalSolo` remains.
        #expect(normalRows.count == 1)
        if case let .single(solo) = normalRows[0] {
            #expect(solo.id == normalSolo.id)
        } else {
            Issue.record("Expected only solo normal tab in normal section")
        }
    }

    // MARK: - Split Geometry, Drop Zones & Multi-Card Shadows

    @Test @MainActor func splitLayoutGeometryComputesExactHorizontalAndVerticalFrames() {
        let container = CGRect(x: 6, y: 6, width: 1006, height: 706)

        let horizontal = BrowserContentPaneViewController.computeSplitLayout(
            containerFrame: container,
            axis: .horizontal,
            primaryRatio: 0.5,
            gap: 6
        )
        #expect(horizontal.firstCardFrame == CGRect(x: 6, y: 6, width: 500, height: 706))
        #expect(horizontal.dividerFrame == CGRect(x: 506, y: 6, width: 6, height: 706))
        #expect(horizontal.secondCardFrame == CGRect(x: 512, y: 6, width: 500, height: 706))

        let vertical = BrowserContentPaneViewController.computeSplitLayout(
            containerFrame: container,
            axis: .vertical,
            primaryRatio: 0.5,
            gap: 6
        )
        // Unflipped AppKit coordinates: Pane 0 sits at the top, Pane 1 at the bottom
        #expect(vertical.secondCardFrame == CGRect(x: 6, y: 6, width: 1006, height: 350))
        #expect(vertical.dividerFrame == CGRect(x: 6, y: 356, width: 1006, height: 6))
        #expect(vertical.firstCardFrame == CGRect(x: 6, y: 362, width: 1006, height: 350))
    }

    @Test @MainActor func splitDropOverlayResolvesFullHalfAndEdgeHotZones() {
        let bounds = CGRect(x: 0, y: 0, width: 1000, height: 700)
        // Middle 50% vertical body resolves cleanly to left/right
        #expect(SplitTabDropOverlayView.dropZone(for: NSPoint(x: 40, y: 350), in: bounds) == .leading)
        #expect(SplitTabDropOverlayView.dropZone(for: NSPoint(x: 350, y: 350), in: bounds) == .leading)
        #expect(SplitTabDropOverlayView.dropZone(for: NSPoint(x: 650, y: 350), in: bounds) == .trailing)
        #expect(SplitTabDropOverlayView.dropZone(for: NSPoint(x: 960, y: 350), in: bounds) == .trailing)
        // Entering horizontally from the sidebar near top/bottom stays horizontal when closer to left edge
        #expect(SplitTabDropOverlayView.dropZone(for: NSPoint(x: 50, y: 600), in: bounds) == .leading)
        #expect(SplitTabDropOverlayView.dropZone(for: NSPoint(x: 50, y: 100), in: bounds) == .leading)
        // Top & bottom trapezoids own their full edge length up to the 45° normalized corner diagonals
        #expect(SplitTabDropOverlayView.dropZone(for: NSPoint(x: 150, y: 680), in: bounds) == .top)
        #expect(SplitTabDropOverlayView.dropZone(for: NSPoint(x: 500, y: 560), in: bounds) == .top)
        #expect(SplitTabDropOverlayView.dropZone(for: NSPoint(x: 850, y: 680), in: bounds) == .top)
        #expect(SplitTabDropOverlayView.dropZone(for: NSPoint(x: 150, y: 20), in: bounds) == .bottom)
        #expect(SplitTabDropOverlayView.dropZone(for: NSPoint(x: 500, y: 140), in: bounds) == .bottom)
        #expect(SplitTabDropOverlayView.dropZone(for: NSPoint(x: 850, y: 20), in: bounds) == .bottom)
        // Horizontal centerline hysteresis prevents left/right flicker
        #expect(SplitTabDropOverlayView.dropZone(for: NSPoint(x: 510, y: 350), in: bounds, previousZone: .leading) == .leading)
        #expect(SplitTabDropOverlayView.dropZone(for: NSPoint(x: 530, y: 350), in: bounds, previousZone: .leading) == .trailing)
        #expect(SplitTabDropOverlayView.dropZone(for: NSPoint(x: 490, y: 350), in: bounds, previousZone: .trailing) == .trailing)
        // Vertical sticky margin keeps top/bottom locked on small jitter past 25%
        #expect(SplitTabDropOverlayView.dropZone(for: NSPoint(x: 500, y: 515), in: bounds, previousZone: .top) == .top)
        // Outside bounds returns nil
        #expect(SplitTabDropOverlayView.dropZone(for: NSPoint(x: -10, y: 350), in: bounds) == nil)
    }

    @Test @MainActor func splitTabDragSessionSynchronouslyNotifiesAndIgnoresStaleTokens() {
        let session = SplitTabDragSession.shared
        session.end()
        var notifications = 0
        let observerID = session.addObserver { notifications += 1 }
        defer {
            session.removeObserver(observerID)
            session.end()
        }

        let tabA = UUID()
        let tabB = UUID()
        let space = UUID()

        let tokenA = session.begin(tabID: tabA, spaceID: space)
        #expect(session.isActive == true)
        #expect(session.activeTabID == tabA)
        #expect(notifications == 1)

        let tokenB = session.begin(tabID: tabB, spaceID: space)
        #expect(session.activeTabID == tabB)
        #expect(notifications == 2)

        // Stale token from previous drag must not wipe out active drag B
        session.endIfIdle(sessionID: tokenA)
        #expect(session.isActive == true)
        #expect(session.activeTabID == tabB)

        session.endIfIdle(sessionID: tokenB)
        #expect(session.isActive == false)
    }

    @Test @MainActor func cardShadowViewSupportsMultipleIndependentSplitCards() {
        let shadowView = CardShadowNSView(frame: NSRect(x: 0, y: 0, width: 1200, height: 800))
        let leftRect = CGRect(x: 6, y: 6, width: 590, height: 788)
        let rightRect = CGRect(x: 602, y: 6, width: 592, height: 788)

        shadowView.updateShadows(frames: [leftRect, rightRect], cornerRadius: 13)
        let sublayers = shadowView.layer?.sublayers ?? []
        #expect(sublayers.count == 2)
        #expect(sublayers[0].isHidden == false)
        #expect(sublayers[1].isHidden == false)
        #expect(sublayers[0].frame == leftRect)
        #expect(sublayers[1].frame == rightRect)
        #expect(sublayers[1].shadowPath != nil)

        // Collapsing back to single card hides secondary shadow layer cleanly
        shadowView.updateShadows(frames: [CGRect(x: 6, y: 6, width: 1188, height: 788)], cornerRadius: 13)
        #expect(sublayers[0].isHidden == false)
        #expect(sublayers[1].isHidden == true)
    }

    @Test func paneToolbarDensityResolvesNarrowBreakpointsCleanly() {
        #expect(PaneToolbarDensity.resolve(for: 260, isInSplitView: false) == .ultraCompact)
        #expect(PaneToolbarDensity.resolve(for: 339, isInSplitView: false) == .ultraCompact)
        #expect(PaneToolbarDensity.resolve(for: 340, isInSplitView: false) == .compact)
        #expect(PaneToolbarDensity.resolve(for: 459, isInSplitView: false) == .compact)
        #expect(PaneToolbarDensity.resolve(for: 460, isInSplitView: false) == .regular)
        // Split View accounts for extra pane controls with earlier compact thresholds
        #expect(PaneToolbarDensity.resolve(for: 379, isInSplitView: true) == .ultraCompact)
        #expect(PaneToolbarDensity.resolve(for: 380, isInSplitView: true) == .compact)
        #expect(PaneToolbarDensity.resolve(for: 539, isInSplitView: true) == .compact)
        #expect(PaneToolbarDensity.resolve(for: 540, isInSplitView: true) == .regular)
    }
}
