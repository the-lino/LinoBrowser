import Foundation
import SwiftData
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
        #expect(sorted.map(\.id) == [first.id, second.id, third.id])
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
        #expect(sorted.map(\.id) == [third.id, first.id, second.id, fourth.id])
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
        #expect(settings.spaceOrder == [third.id, first.id, second.id])
        #expect(settings.sortedContainers(all).map(\.id) == [third.id, first.id, second.id])

        settings.reorderContainers(all, moving: first.id, to: second.id)
        #expect(settings.spaceOrder == [third.id, second.id, first.id])
        #expect(settings.sortedContainers(all).map(\.id) == [third.id, second.id, first.id])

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
}
