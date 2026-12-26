import AppKit
import Foundation
import SwiftData
import SwiftUI
@testable import Lino
import Testing

@Suite(.serialized)
struct SpaceSwitcherSettingsTests {
    @Test func sortsContainersByCreatedAtWhenNoCustomOrderExists() {
        let now = Date()
        let first = TabContainer(name: "First", emoji: "1️⃣")
        first.createdAt = now.addingTimeInterval(-200)
        let second = TabContainer(name: "Second", emoji: "2️⃣")
        second.createdAt = now.addingTimeInterval(-100)
        let third = TabContainer(name: "Third", emoji: "3️⃣")
        third.createdAt = now

        let sorted = SettingsStore.sortedContainers([third, first, second], order: [])
        let sortedIDs = sorted.map(\.id)
        #expect(sortedIDs == [first.id, second.id, third.id])
    }

    @Test func sortsContainersByCustomOrderAndAppendsUnknownByCreatedAt() {
        let now = Date()
        let first = TabContainer(name: "First", emoji: "1️⃣")
        first.createdAt = now.addingTimeInterval(-300)
        let second = TabContainer(name: "Second", emoji: "2️⃣")
        second.createdAt = now.addingTimeInterval(-200)
        let third = TabContainer(name: "Third", emoji: "3️⃣")
        third.createdAt = now.addingTimeInterval(-100)
        let fourth = TabContainer(name: "Fourth", emoji: "4️⃣")
        fourth.createdAt = now

        let sorted = SettingsStore.sortedContainers(
            [first, second, third, fourth],
            order: [third.id, first.id]
        )
        let sortedIDs = sorted.map(\.id)
        let expectedIDs = [third.id, first.id, second.id, fourth.id]
        #expect(sortedIDs == expectedIDs)
    }

    @Test @MainActor func reordersContainersAndPersistsSpaceOrder() {
        let settings = SettingsStore.shared
        let originalOrder = settings.spaceOrder
        defer { settings.spaceOrder = originalOrder }

        let now = Date()
        let first = TabContainer(name: "A", emoji: "🅰️")
        first.createdAt = now.addingTimeInterval(-200)
        let second = TabContainer(name: "B", emoji: "🅱️")
        second.createdAt = now.addingTimeInterval(-100)
        let third = TabContainer(name: "C", emoji: "©️")
        third.createdAt = now

        settings.spaceOrder = []
        let all = [first, second, third]

        settings.reorderContainers(all, moving: third.id, to: first.id)
        let firstMoveOrder = [third.id, first.id, second.id]
        #expect(settings.spaceOrder == firstMoveOrder)
        let firstSortedIDs = settings.sortedContainers(all).map(\.id)
        #expect(firstSortedIDs == firstMoveOrder)

        settings.reorderContainers(all, moving: first.id, to: second.id)
        let secondMoveOrder = [third.id, second.id, first.id]
        #expect(settings.spaceOrder == secondMoveOrder)
        let secondSortedIDs = settings.sortedContainers(all).map(\.id)
        #expect(secondSortedIDs == secondMoveOrder)

        // Verify UserDefaults persistence
        let storedIDs = (UserDefaults.standard.stringArray(forKey: "settings.sidebar.spaceOrder") ?? [])
            .compactMap(UUID.init(uuidString:))
        #expect(storedIDs == [third.id, second.id, first.id])

        // Verify deleting a container cleans up stale UUID from spaceOrder
        settings.removeContainerFromOrder(second.id)
        #expect(settings.spaceOrder == [third.id, first.id])
    }

    @Test @MainActor func persistsShowSpaceTabCountSetting() {
        let settings = SettingsStore.shared
        let original = settings.showSpaceTabCount
        defer { settings.showSpaceTabCount = original }

        settings.showSpaceTabCount = false
        #expect(UserDefaults.standard.bool(forKey: "settings.sidebar.showSpaceTabCount") == false)

        settings.showSpaceTabCount = true
        #expect(UserDefaults.standard.bool(forKey: "settings.sidebar.showSpaceTabCount") == true)
    }

    @Test @MainActor func persistsHapticFeedbackSetting() {
        let settings = SettingsStore.shared
        let original = settings.hapticFeedbackEnabled
        defer { settings.hapticFeedbackEnabled = original }

        settings.hapticFeedbackEnabled = false
        #expect(UserDefaults.standard.bool(forKey: "settings.general.hapticFeedbackEnabled") == false)

        settings.hapticFeedbackEnabled = true
        #expect(UserDefaults.standard.bool(forKey: "settings.general.hapticFeedbackEnabled") == true)
    }

    @Test func countsOnlyNormalTabsIncludingUnloadedOnes() throws {
        let modelContainer = try ModelConfiguration.createLinoContainer(isPrivate: true)
        let modelContext = ModelContext(modelContainer)
        let space = TabContainer(name: "Work", emoji: "💼")
        modelContext.insert(space)

        let url = try #require(URL(string: "https://example.com"))
        let normalLoaded = Tab(url: url, title: "Normal 1", container: space, type: .normal, order: 0, isPrivate: false)
        normalLoaded.isWebViewReady = true
        let normalUnloaded = Tab(url: url, title: "Normal 2", container: space, type: .normal, order: 1, isPrivate: false)
        normalUnloaded.isWebViewReady = false
        let pinnedTab = Tab(url: url, title: "Pinned", container: space, type: .pinned, order: 2, isPrivate: false)
        pinnedTab.isWebViewReady = true
        let favTab = Tab(url: url, title: "Fav", container: space, type: .fav, order: 3, isPrivate: false)
        favTab.isWebViewReady = false

        space.tabs = [normalLoaded, normalUnloaded, pinnedTab, favTab]

        #expect(ContainerSwitcher.openTabCount(in: space) == 2)
    }

    @Test func targetReorderDestinationHandlesFastMultiSlotDrag() {
        let a = UUID()
        let b = UUID()
        let c = UUID()
        let d = UUID()
        let ordered = [a, b, c, d]
        let frames: [UUID: CGRect] = [
            a: CGRect(x: 0, y: 0, width: 28, height: 28),   // midX = 14
            b: CGRect(x: 30, y: 0, width: 28, height: 28),  // midX = 44
            c: CGRect(x: 60, y: 0, width: 28, height: 28),  // midX = 74
            d: CGRect(x: 90, y: 0, width: 28, height: 28)   // midX = 104
        ]

        // Single fast callback jumping A across both B and C
        #expect(
            ContainerSwitcher.targetReorderDestination(
                draggedID: a,
                orderedIDs: ordered,
                slotFrames: frames,
                desiredCenterX: 80
            ) == c
        )

        // Single fast callback jumping D all the way across C, B, and A
        #expect(
            ContainerSwitcher.targetReorderDestination(
                draggedID: d,
                orderedIDs: ordered,
                slotFrames: frames,
                desiredCenterX: 5
            ) == a
        )

        // Small movement staying inside own slot returns nil
        #expect(
            ContainerSwitcher.targetReorderDestination(
                draggedID: b,
                orderedIDs: ordered,
                slotFrames: frames,
                desiredCenterX: 50
            ) == nil
        )
    }

    @Test func reorderedIDsComputesDraftOrderWithoutMutatingSettingsStore() {
        let now = Date()
        let first = TabContainer(name: "A", emoji: "🅰️")
        first.createdAt = now.addingTimeInterval(-200)
        let second = TabContainer(name: "B", emoji: "🅱️")
        second.createdAt = now.addingTimeInterval(-100)
        let third = TabContainer(name: "C", emoji: "©️")
        third.createdAt = now

        let all = [first, second, third]
        let initialOrder = [first.id, second.id, third.id]
        let draft = SettingsStore.reorderedIDs(
            for: all,
            currentOrder: initialOrder,
            moving: first.id,
            to: third.id
        )
        #expect(draft == [second.id, third.id, first.id])

        let unchanged = SettingsStore.reorderedIDs(
            for: all,
            currentOrder: initialOrder,
            moving: first.id,
            to: first.id
        )
        #expect(unchanged == nil)
    }

    @Test @MainActor func removeContainerSettingsAndOrphanPruneCleanUpSpaceOrder() {
        let settings = SettingsStore.shared
        let originalOrder = settings.spaceOrder
        defer { settings.spaceOrder = originalOrder }

        let alive = UUID()
        let deleted = UUID()
        let orphaned = UUID()
        settings.spaceOrder = [alive, deleted, orphaned]

        settings.removeContainerSettings(for: deleted)
        #expect(settings.spaceOrder == [alive, orphaned])

        let suiteName = "SpaceSwitcherSettingsTests.\(UUID().uuidString)"
        let isolatedDefaults = UserDefaults(suiteName: suiteName)!
        defer { isolatedDefaults.removePersistentDomain(forName: suiteName) }
        isolatedDefaults.set([alive.uuidString, orphaned.uuidString], forKey: "settings.sidebar.spaceOrder")

        let pruned = settings.pruneOrphanedContainerSettings(keeping: [alive], userDefaults: isolatedDefaults)
        #expect(pruned == 1)
        let remainingOrder = isolatedDefaults.stringArray(forKey: "settings.sidebar.spaceOrder")
        #expect(remainingOrder == [alive.uuidString])
    }

    @Test func targetReorderDestinationHandlesUnequalWidthsWithoutOscillation() {
        let narrow = UUID()
        let wide = UUID()
        // Narrow slot (no badge): 0..28 (mid 14); wide slot (with badge): 30..80 (mid 55)
        let framesBefore: [UUID: CGRect] = [
            narrow: CGRect(x: 0, y: 0, width: 28, height: 28),
            wide: CGRect(x: 30, y: 0, width: 50, height: 28)
        ]
        let destBefore = ContainerSwitcher.targetReorderDestination(
            draggedID: narrow,
            orderedIDs: [narrow, wide],
            slotFrames: framesBefore,
            desiredCenterX: 56
        )
        #expect(destBefore == wide)

        // After swap: wide is 0..50 (mid 25), narrow is 52..80 (mid 66). Same cursor X (56) must not swap back.
        let framesAfter: [UUID: CGRect] = [
            wide: CGRect(x: 0, y: 0, width: 50, height: 28),
            narrow: CGRect(x: 52, y: 0, width: 28, height: 28)
        ]
        let destAfter = ContainerSwitcher.targetReorderDestination(
            draggedID: narrow,
            orderedIDs: [wide, narrow],
            slotFrames: framesAfter,
            desiredCenterX: 56
        )
        #expect(destAfter == nil)
    }

    @Test @MainActor func scrollEventConsumptionIsStrictlyWindowScoped() {
        let windowA = NSWindow(contentRect: .zero, styleMask: [.titled], backing: .buffered, defer: true)
        let windowB = NSWindow(contentRect: .zero, styleMask: [.titled], backing: .buffered, defer: true)

        let sameWindow = ContainerSwitcher.shouldConsumeScrollEvent(
            eventWindow: windowA,
            ownerWindow: windowA,
            hasWindowServices: true
        )
        let otherWindow = ContainerSwitcher.shouldConsumeScrollEvent(
            eventWindow: windowB,
            ownerWindow: windowA,
            hasWindowServices: true
        )
        let unattachedBrowser = ContainerSwitcher.shouldConsumeScrollEvent(
            eventWindow: windowB,
            ownerWindow: nil,
            hasWindowServices: true
        )
        let standalonePreview = ContainerSwitcher.shouldConsumeScrollEvent(
            eventWindow: windowA,
            ownerWindow: nil,
            hasWindowServices: false
        )

        #expect(sameWindow)
        #expect(!otherWindow)
        #expect(!unattachedBrowser)
        #expect(standalonePreview)
    }

    @Test @MainActor func pageControllerLiveTransitionCommitsDestinationPage() async throws {
        struct PageItem: Equatable {
            let id: String
        }

        let pages = [PageItem(id: "xinha"), PageItem(id: "oliverhu"), PageItem(id: "empty-test")]
        let controller = NSPageViewContainerController<PageItem, EmptyView>()
        controller.pageObjects = pages
        controller.idFromObject = \.id
        controller.idToObject = { [weak controller] id in
            controller?.pageObjects.first { $0.id == id }
        }
        controller.objectToView = { _ in EmptyView() }
        controller.transitionStyle = .horizontalStrip

        let window = NSWindow(
            contentRect: NSRect(x: -2000, y: -2000, width: 240, height: 480),
            styleMask: [.titled],
            backing: .buffered,
            defer: false
        )
        window.contentViewController = controller
        window.orderBack(nil)
        defer { window.orderOut(nil) }
        window.layoutIfNeeded()
        controller.updateSelectedIndex(2, animated: false)

        let beforePage = (controller.selectedViewController as? NSPageViewContentController<PageItem, EmptyView>)?.object
        #expect(beforePage == pages[2])
        #expect(controller.responds(to: #selector(NSPageControllerDelegate.pageControllerDidEndLiveTransition(_:))))

        // Trigger a live transition back from empty space (index 2) to populated space (index 1).
        controller.navigateBack(nil)
        for _ in 0 ..< 30 {
            try await Task.sleep(nanoseconds: 50_000_000)
            let current = (controller.selectedViewController as? NSPageViewContentController<PageItem, EmptyView>)?.object
            if current == pages[1] {
                break
            }
        }

        let afterPage = (controller.selectedViewController as? NSPageViewContentController<PageItem, EmptyView>)?.object
        #expect(controller.selectedIndex == 1)
        #expect(afterPage == pages[1])

        // Simulate a programmatic index update arriving mid-live-transition: it must defer
        // rather than calling completeTransition() under AppKit's active scroll tracking block.
        controller.pageControllerWillStartLiveTransition(controller)
        controller.updateSelectedIndex(0, animated: false)
        #expect(controller.pendingSelectedIndex == 0)
        #expect(controller.selectedIndex == 1)
        controller.pageControllerDidEndLiveTransition(controller)
        try await Task.sleep(nanoseconds: 80_000_000)
        let deferredPage = (controller.selectedViewController as? NSPageViewContentController<PageItem, EmptyView>)?.object
        #expect(controller.selectedIndex == 0)
        #expect(deferredPage == pages[0])
    }

    @Test func randomSpaceEmojiPicksNonEmptyUnusedEmoji() {
        let allButOne = Set(ContainerConstants.defaultSpaceEmojis.dropLast())
        let expected = ContainerConstants.defaultSpaceEmojis.last!
        let picked = ContainerConstants.randomSpaceEmoji(excluding: allButOne)
        #expect(picked == expected)

        let fallback = ContainerConstants.randomSpaceEmoji(excluding: Set(ContainerConstants.defaultSpaceEmojis))
        #expect(ContainerConstants.defaultSpaceEmojis.contains(fallback))
    }

    @Test @MainActor func resizeAwareNSViewHitTestsInSuperviewFrameCoordinates() {
        let parent = NSView(frame: NSRect(x: 0, y: 0, width: 260, height: 500))
        // Non-zero origin (matching SidebarTopChromeSlot ~42pt + FloatingSidebar 6pt inset).
        let pageView = ResizeAwareNSView(frame: NSRect(x: 6, y: 42, width: 248, height: 400))
        parent.addSubview(pageView)

        // Bottom 42pt of pageView lies inside frame (y=42..442) but outside local bounds (y=0..400).
        #expect(pageView.hitTest(NSPoint(x: 120, y: 430)) === pageView)
        // Rightmost 6pt of pageView lies inside frame (x=6..254) but outside local bounds (x=0..248).
        #expect(pageView.hitTest(NSPoint(x: 250, y: 200)) === pageView)
        // Above pageView frame (in SidebarTopChromeSlot) must return nil.
        #expect(pageView.hitTest(NSPoint(x: 120, y: 20)) == nil)
        // Disabled hit-testing must return nil everywhere.
        pageView.isHitTestingEnabled = false
        #expect(pageView.hitTest(NSPoint(x: 120, y: 200)) == nil)
    }

    @Test @MainActor func pageControllerPendingSelectedIndexBlocksStaleDidTransitionTo() async {
        struct PageItem: Equatable { let id: String }
        let pages = [PageItem(id: "a"), PageItem(id: "b"), PageItem(id: "c")]
        let controller = NSPageViewContainerController<PageItem, EmptyView>()
        controller.pageObjects = pages
        controller.idFromObject = \.id
        controller.idToObject = { id in pages.first { $0.id == id } }
        controller.objectToView = { _ in EmptyView() }

        var emittedIndices: [Int] = []
        controller.onSelectedIndexChanged = { emittedIndices.append($0) }

        controller.pendingSelectedIndex = 2
        controller.pageController(controller, didTransitionTo: pages[1])
        try? await Task.sleep(nanoseconds: 50_000_000)
        #expect(emittedIndices.isEmpty)
    }
}
