import AppKit
import Foundation
@testable import Lino
import SwiftData
import SwiftUI
import Testing

@Suite(.serialized)
struct OnboardingManagerTests {
    @MainActor
    @Test func detectsExistingUserData() throws {
        let config = ModelConfiguration(isStoredInMemoryOnly: true)
        let modelContainer = try ModelContainer(for: TabContainer.self, History.self, Download.self, configurations: config)
        let context = ModelContext(modelContainer)

        // Empty store -> fresh user
        #expect(OnboardingManager.hasExistingUserData(in: context) == false)

        // Only a bare "Default" container -> still fresh user
        let defaultSpace = TabContainer(name: "Default", emoji: "•")
        context.insert(defaultSpace)
        try context.save()
        #expect(OnboardingManager.hasExistingUserData(in: context) == false)

        // Adding a tab -> existing user
        let tab = Tab(
            url: URL(string: "https://example.com")!,
            title: "Example",
            container: defaultSpace,
            type: .normal,
            order: 0,
            isPrivate: false
        )
        context.insert(tab)
        defaultSpace.tabs.append(tab)
        try context.save()
        #expect(OnboardingManager.hasExistingUserData(in: context) == true)
    }

    @MainActor
    @Test func skipsOnboardingWhenExistingDataDetected() throws {
        let key = "settings.onboarding.completed"
        let previousValue = UserDefaults.standard.object(forKey: key)
        defer {
            if let previousValue {
                UserDefaults.standard.set(previousValue, forKey: key)
            } else {
                UserDefaults.standard.removeObject(forKey: key)
            }
            SettingsStore.shared.hasCompletedOnboarding = UserDefaults.standard.bool(forKey: key)
        }

        UserDefaults.standard.removeObject(forKey: key)
        SettingsStore.shared.hasCompletedOnboarding = false
        UserDefaults.standard.removeObject(forKey: key)

        let emptyConfig = ModelConfiguration(isStoredInMemoryOnly: true)
        let emptyContainer = try ModelContainer(for: TabContainer.self, History.self, Download.self, configurations: emptyConfig)
        let manager = OnboardingManager()
        #expect(manager.shouldShowOnFirstLaunch { emptyContainer } == true)

        let populatedConfig = ModelConfiguration(isStoredInMemoryOnly: true)
        let populatedContainer = try ModelContainer(for: TabContainer.self, History.self, Download.self, configurations: populatedConfig)
        let ctx = ModelContext(populatedContainer)
        let space = TabContainer(name: "Work", emoji: "💼")
        ctx.insert(space)
        try ctx.save()

        #expect(manager.shouldShowOnFirstLaunch { populatedContainer } == false)
        #expect(SettingsStore.shared.hasCompletedOnboarding == true)
    }

    @MainActor
    @Test func importStepContinueDoesNotImportUntilReadyStep() async throws {
        let vm = OnboardingViewModel(
            initializationTiming: OnboardingInitializationTiming(
                minimumDuration: 0.05,
                completionRampDuration: 0.01,
                completionHoldDuration: 0.0,
                tickInterval: 0.005
            )
        ) { _ in }

        vm.currentStep = .importData
        vm.selectedSources = [.chrome]

        vm.goNext()

        // Continuing past Import Data must not start importing or bootstrapping yet.
        #expect(vm.currentStep == .privacyAndAgent)
        #expect(vm.isBootstrapping == false)
        #expect(vm.isImporting == false)

        // Verify the expanded 8-step order flows through Spaces & Media/Shortcuts into Ready.
        vm.goNext()
        #expect(vm.currentStep == .spaces)
        vm.goNext()
        #expect(vm.currentStep == .mediaAndShortcuts)
        vm.goNext()
        #expect(vm.currentStep == .ready)
        #expect(vm.isBootstrapping == false)
    }

    @MainActor
    @Test func readyStepWaitsForBothRealImportAndMinimumDurationBeforeCompleting() async throws {
        let key = "settings.onboarding.completed"
        let previousValue = UserDefaults.standard.object(forKey: key)
        defer {
            if let previousValue {
                UserDefaults.standard.set(previousValue, forKey: key)
            } else {
                UserDefaults.standard.removeObject(forKey: key)
            }
            SettingsStore.shared.hasCompletedOnboarding = UserDefaults.standard.bool(forKey: key)
        }

        let expectedContainerID = UUID()
        var completedContainerID: UUID?
        var completedCount = 0
        let startedAt = Date()

        let timing = OnboardingInitializationTiming(
            minimumDuration: 0.12,
            completionRampDuration: 0.02,
            completionHoldDuration: 0.01,
            tickInterval: 0.008
        )

        let vm = OnboardingViewModel(
            initializationTiming: timing,
            realBootstrapOverride: {
                try? await Task.sleep(nanoseconds: 250_000_000)
                return expectedContainerID
            }
        ) { containerID in
            completedContainerID = containerID
            completedCount += 1
        }

        vm.currentStep = .ready
        vm.selectedSources = [.chrome]
        vm.goNext()

        #expect(vm.isBootstrapping == true)
        #expect(vm.bootstrapPhase == .importing)

        let deadline = Date().addingTimeInterval(2.0)
        while completedCount == 0 && Date() < deadline {
            try? await Task.sleep(nanoseconds: 20_000_000)
        }

        let elapsed = Date().timeIntervalSince(startedAt)
        #expect(completedCount == 1)
        #expect(completedContainerID == expectedContainerID)
        #expect(vm.bootstrapProgress >= 0.999)
        // Must wait for the slower real import (~0.25s) as well as minimum duration (~0.12s).
        #expect(elapsed >= 0.24)
    }

    @MainActor
    @Test func readyStepCompletesSmoothlyWhenNoBrowserSelected() async throws {
        let key = "settings.onboarding.completed"
        let previousValue = UserDefaults.standard.object(forKey: key)
        defer {
            if let previousValue {
                UserDefaults.standard.set(previousValue, forKey: key)
            } else {
                UserDefaults.standard.removeObject(forKey: key)
            }
            SettingsStore.shared.hasCompletedOnboarding = UserDefaults.standard.bool(forKey: key)
        }

        var completedCount = 0
        let startedAt = Date()
        let timing = OnboardingInitializationTiming(
            minimumDuration: 0.14,
            completionRampDuration: 0.015,
            completionHoldDuration: 0.01,
            tickInterval: 0.006
        )

        let vm = OnboardingViewModel(initializationTiming: timing) { _ in
            completedCount += 1
        }

        vm.currentStep = .ready
        vm.selectedSources = []
        vm.goNext()

        #expect(vm.isBootstrapping == true)
        #expect(vm.bootstrapPhase == .initializing)

        let deadline = Date().addingTimeInterval(2.0)
        while completedCount == 0 && Date() < deadline {
            try? await Task.sleep(nanoseconds: 15_000_000)
        }

        let elapsed = Date().timeIntervalSince(startedAt)
        #expect(completedCount == 1)
        #expect(elapsed >= 0.13)
    }

    @MainActor
    @Test func onboardingDemoSandboxActivatesTabsWithoutCreatingWebViews() {
        let sandbox = OnboardingDemoSandbox()
        #expect(sandbox.containers.count == 3)
        #expect(sandbox.tabManager.suppressesWebViewCreation == true)

        sandbox.activateDemoTab(in: 1, tabIndex: 0)
        #expect(sandbox.tabManager.activeContainer?.id == sandbox.containers[1].id)
        #expect(sandbox.tabManager.activeTab != nil)
        #expect(sandbox.tabManager.activeTab?.browserPage == nil)
    }

    @MainActor
    @Test func onboardingDemoSandboxSyncImportPreviewReplacesContainersSafely() {
        let sandbox = OnboardingDemoSandbox()
        let initialIDs = Set(sandbox.containers.map(\.id))

        // Empty selection on initial entry keeps default spaces intact without churning SwiftData.
        sandbox.syncImportPreview(
            selectedSources: [],
            destination: .separateSpaces,
            mergedName: "Imported",
            mergedEmoji: "📦"
        )
        #expect(Set(sandbox.containers.map(\.id)) == initialIDs)

        sandbox.syncImportPreview(
            selectedSources: [.chrome],
            destination: .separateSpaces,
            mergedName: "Imported",
            mergedEmoji: "📦"
        )
        #expect(sandbox.containers.count == 1)
        #expect(sandbox.tabManager.activeContainer?.id == sandbox.containers.first?.id)

        sandbox.syncImportPreview(
            selectedSources: [.chrome, .safari],
            destination: .mergedNewSpace,
            mergedName: "Imported",
            mergedEmoji: "📦"
        )
        #expect(sandbox.containers.count == 1)

        sandbox.syncImportPreview(
            selectedSources: [],
            destination: .separateSpaces,
            mergedName: "Imported",
            mergedEmoji: "📦"
        )
        #expect(sandbox.containers.count == 3)
    }

    @MainActor
    @Test func onboardingTransitionFromSearchEngineToImportDataDoesNotCrash() async throws {
        let vm = OnboardingViewModel { _ in }
        let rootView = LocalizedEnvironmentWrapper {
            OnboardingRootView(viewModel: vm)
        }
        .environmentObject(AppearanceManager.shared)
        .environmentObject(DefaultBrowserManager.shared)
        .environmentObject(ToastManager.shared)
        .withTheme()

        let size = NSSize(width: 920, height: 620)
        let hostingView = NSHostingView(rootView: rootView)
        hostingView.frame = NSRect(origin: .zero, size: size)

        let window = NSWindow(
            contentRect: NSRect(origin: .zero, size: size),
            styleMask: [.titled, .closable, .fullSizeContentView],
            backing: .buffered,
            defer: false
        )
        window.contentView = hostingView
        window.makeKeyAndOrderFront(nil)
        window.displayIfNeeded()
        defer { window.orderOut(nil) }

        func pump(_ seconds: TimeInterval = 0.25) async {
            let end = Date().addingTimeInterval(seconds)
            while Date() < end {
                RunLoop.main.run(until: Date().addingTimeInterval(0.02))
                await Task.yield()
            }
        }

        // Cover -> Language -> Appearance -> Search Engine -> Import Data -> ... -> Ready
        vm.goNext() // .language
        await pump(0.2)
        vm.goNext() // .appearance
        await pump(0.2)
        vm.goNext() // .searchEngine
        await pump(0.4)
        vm.goNext() // .importData
        await pump(1.0)

        // Also simulate toggling selected sources and destination options
        vm.selectedSources = [.chrome]
        await pump(0.3)
        vm.selectedSources = [.chrome, .safari]
        await pump(0.3)
        vm.destinationOption = .mergedNewSpace
        await pump(0.3)
        vm.destinationOption = .existingSpace
        await pump(0.3)
        vm.selectedSources = []
        await pump(0.3)

        vm.goNext() // .privacyAndAgent
        await pump(0.3)
        vm.goNext() // .spaces
        await pump(0.3)
        vm.goNext() // .mediaAndShortcuts
        await pump(0.3)
        vm.goNext() // .ready
        await pump(0.3)

        #expect(vm.currentStep == .ready)
    }

    @Test func autoCheckForUpdatesDefaultsToEnabled() {
        let key = "settings.autoUpdateEnabled"
        let previousValue = UserDefaults.standard.object(forKey: key)
        defer {
            if let previousValue {
                UserDefaults.standard.set(previousValue, forKey: key)
            } else {
                UserDefaults.standard.removeObject(forKey: key)
            }
        }

        UserDefaults.standard.removeObject(forKey: key)
        let freshStore = SettingsStore()
        #expect(freshStore.autoUpdateEnabled == true)
    }
}
