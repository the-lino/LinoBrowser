import Foundation
#if DEBUG && canImport(Inject)
import Inject
#endif
import SwiftData
import SwiftUI
@preconcurrency import WebKit

private struct WindowServicesEnvironmentKey: EnvironmentKey {
    static let defaultValue: WindowServicesHost? = nil
}

extension EnvironmentValues {
    var windowServices: WindowServicesHost? {
        get { self[WindowServicesEnvironmentKey.self] }
        set { self[WindowServicesEnvironmentKey.self] = newValue }
    }
}

final class PrivacyMode: ObservableObject {
    @Published var isPrivate: Bool

    init(isPrivate: Bool) {
        self.isPrivate = isPrivate
    }
}

/// Lightweight observable box so attaching/detaching the host `NSWindow` updates
/// `EnvironmentValues.window` in place without rebuilding every `NSHostingView.rootView`.
@MainActor
final class WindowHostBox: ObservableObject {
    weak var window: NSWindow? {
        willSet {
            if window !== newValue {
                objectWillChange.send()
            }
        }
    }
}

/// Holds window-scoped services with zero `@Published` properties so `LinoRoot.body`
/// never re-evaluates while individual AppKit panes observe only what they need.
@MainActor
final class WindowServicesHost: ObservableObject {
    private static let liveHosts = NSHashTable<WindowServicesHost>.weakObjects()

    let appState = AppState()
    let keyModifierListener = KeyModifierListener()
    let updateService = UpdateService.shared
    let mediaController: MediaController
    let tabManager: TabManager
    let historyManager: HistoryManager
    let downloadManager: DownloadManager
    let privacyMode: PrivacyMode
    let sidebarManager = SidebarManager()
    let toolbarManager = ToolbarManager()
    let dialogManager = DialogManager()
    let windowHostBox = WindowHostBox()
    let tabContext: ModelContext
    let historyContext: ModelContext
    let downloadContext: ModelContext

    weak var window: NSWindow? {
        didSet {
            if windowHostBox.window !== window {
                windowHostBox.window = window
            }
        }
    }
    private var notificationTokens: [NSObjectProtocol] = []
    private var keyHandlerIDs: [UUID] = []
    private var isRegistered = false

    /// Flushes any coalesced SwiftData saves when the app loses focus so tab state is never lost.
    static func flushAllPendingSaves() {
        for host in liveHosts.allObjects {
            host.tabManager.flushDeferredSaveIfNeeded()
        }
    }

    /// Returns `true` when any live window has open tabs in `spaceID` that were created before
    /// page-interacting extensions were enabled and need a quick rebuild to attach `WKWebExtensionController`.
    static func hasTabsNeedingExtensionAttachment(in spaceID: UUID) -> Bool {
        liveHosts.allObjects.contains { $0.tabManager.hasTabsNeedingExtensionAttachment(in: spaceID) }
    }

    /// Rebuilds open tabs lacking a `WKWebExtensionController` in `spaceID` across all live windows.
    @discardableResult
    static func reattachWebExtensions(in spaceID: UUID) -> Int {
        var total = 0
        for host in liveHosts.allObjects {
            total += host.tabManager.reattachWebExtensions(in: spaceID)
        }
        return total
    }

    /// Opens a URL tab in a live window matching `spaceID` / `isPrivate` for `WKWebExtension` `tabs.create`.
    static func openTabForWebExtension(
        url: URL,
        spaceID: UUID,
        isPrivate: Bool,
        activate: Bool
    ) -> UUID? {
        let matchingHosts = liveHosts.allObjects.filter { $0.privacyMode.isPrivate == isPrivate }
        let preferredHost = matchingHosts.first(where: { $0.tabManager.activeContainer?.id == spaceID })
            ?? matchingHosts.first(where: { $0.window === NSApp.keyWindow })
            ?? matchingHosts.first
        guard let host = preferredHost else { return nil }
        if host.tabManager.activeContainer?.id != spaceID,
           let target = host.tabManager.containersForRead.first(where: { $0.id == spaceID })
        {
            host.tabManager.activateContainer(target)
        }
        let tab = host.tabManager.openTab(
            url: url,
            historyManager: host.historyManager,
            downloadManager: host.downloadManager,
            focusAfterOpening: activate,
            isPrivate: isPrivate,
            loadSilently: !activate
        )
        return tab?.id
    }

    /// Tears down every live WKWebView across windows so WebKit helpers exit with the app.
    static func teardownAllWindowsForTermination() {
        for host in liveHosts.allObjects {
            host.tabManager.teardownAllLiveWebViews()
        }
    }

    /// Returns the persistent WebKit data store for the active non-private Space, if a browser window is live.
    static func preferredActiveDataStore() -> WKWebsiteDataStore? {
        let nonPrivateHosts = liveHosts.allObjects.filter { !$0.privacyMode.isPrivate }
        let preferredHost = nonPrivateHosts.first(where: { $0.window === NSApp.keyWindow })
            ?? nonPrivateHosts.first(where: { $0.window?.isVisible == true })
            ?? nonPrivateHosts.first
        guard let container = preferredHost?.tabManager.activeContainer, !container.isEphemeral else {
            return nil
        }
        return BrowserEngine.shared.makeProfile(identifier: container.id, isPrivate: false).dataStore
    }

    /// Reuses an existing persistent `ModelContainer` so private windows mirror Spaces without opening duplicate SQLite handles.
    static func preferredPersistentModelContainer() -> ModelContainer? {
        if let live = liveHosts.allObjects.first(where: { !$0.privacyMode.isPrivate }) {
            return live.tabManager.modelContainer
        }
        return SharedSettingsModelContainer.shared
    }

    init(isPrivate: Bool) {
        self.privacyMode = PrivacyMode(isPrivate: isPrivate)

        let container: ModelContainer
        let modelContext: ModelContext
        do {
            container = try ModelConfiguration.createLinoContainer(isPrivate: isPrivate)
            modelContext = ModelContext(container)
        } catch {
            deleteSwiftDataStore("LinoData.sqlite")
            fatalError("Failed to initialize ModelContainer: \(error)")
        }

        self.tabContext = modelContext
        self.downloadContext = modelContext
        self.historyContext = modelContext

        self.historyManager = HistoryManager(
            modelContainer: container,
            modelContext: modelContext
        )
        let media = MediaController()
        self.mediaController = media
        self.tabManager = TabManager(
            modelContainer: container,
            modelContext: modelContext,
            mediaController: media,
            isPrivateWindow: isPrivate,
            persistentModelContainerProvider: {
                WindowServicesHost.preferredPersistentModelContainer()
            }
        )
        self.downloadManager = DownloadManager(
            modelContainer: container,
            modelContext: modelContext
        )
        self.tabManager.defaultHistoryManager = self.historyManager
        self.tabManager.defaultDownloadManager = self.downloadManager
        Self.liveHosts.add(self)
    }

    deinit {
        for token in notificationTokens {
            NotificationCenter.default.removeObserver(token)
        }
        keyModifierListener.stop()
    }

    func registerHandlers() {
        guard !isRegistered else { return }
        isRegistered = true
        let windowProvider: () -> NSWindow? = { [weak self] in self?.window }

        // Dialog keyboard shortcuts (highest priority — checked first)
        keyHandlerIDs.append(keyModifierListener.registerKeyDownHandler { [weak self] event in
            guard let self, event.window === self.window else { return false }
            // Escape: dismiss top dialog
            if event.keyCode == 53, !self.dialogManager.dialogs.isEmpty {
                DispatchQueue.main.async { self.dialogManager.dismissTop() }
                return true
            }
            // Return: confirm top dialog (only if it carries a confirm action)
            if event.keyCode == 36, let onConfirm = self.dialogManager.dialogs.last?.onConfirm {
                DispatchQueue.main.async {
                    onConfirm()
                    self.dialogManager.dismissTop()
                }
                return true
            }
            return false
        })

        keyHandlerIDs.append(keyModifierListener.registerKeyDownHandler { [weak self] event in
            guard let self,
                  event.window === self.window,
                  !self.appState.isFloatingTabSwitchVisible
            else { return false }
            if event.keyCode == 48, event.modifierFlags.contains(.control) {
                self.keyModifierListener.primeModifierFlags(event.modifierFlags)
                DispatchQueue.main.async {
                    self.appState.isFloatingTabSwitchVisible = true
                }
                return true
            }
            return false
        })

        func observe(_ name: Notification.Name, handler: @escaping @MainActor (Notification) -> Void) {
            let token = NotificationCenter.default.addObserver(forName: name, object: nil, queue: .main) { note in
                MainActor.assumeIsolated {
                    handler(note)
                }
            }
            notificationTokens.append(token)
        }

        // Cmd+Q quit confirmation
        observe(.quitRequested) { [weak self] note in
            guard let self else { return }
            let win = windowProvider()
            guard note.object as? NSWindow === win ?? NSApp.keyWindow else { return }
            guard win != nil else {
                NSApp.reply(toApplicationShouldTerminate: true)
                return
            }
            self.dialogManager.confirm(
                title: "Quit Lino?",
                message: "Are you sure you want to quit?",
                iconImage: Image("LinoColorLogo"),
                confirmLabel: "Quit",
                variant: .destructive,
                onConfirm: { NSApp.reply(toApplicationShouldTerminate: true) },
                onCancel: { NSApp.reply(toApplicationShouldTerminate: false) }
            )
        }

        observe(.showLauncher) { [weak self] note in
            guard let self, note.object as? NSWindow === windowProvider() ?? NSApp.keyWindow else { return }
            if self.tabManager.activeTab != nil {
                self.appState.resetLauncherMode()
                self.appState.showLauncher.toggle()
            }
        }
        observe(.newSplitView) { [weak self] note in
            guard let self, note.object as? NSWindow === windowProvider() ?? NSApp.keyWindow else { return }
            guard let activeTab = self.tabManager.activeTab else { return }
            if let activeGroup = self.tabManager.activeSplitGroup, activeGroup.paneCount >= SplitViewGroup.maxPanes {
                ToastManager.shared.show(
                    L10n.string("Split View supports up to 4 panes"),
                    icon: .system("rectangle.split.2x2")
                )
                return
            }
            self.appState.presentSplitLauncher(anchorTabID: activeTab.id, axis: .horizontal)
        }
        observe(.focusAdjacentSplitPane) { [weak self] note in
            guard let self, note.object as? NSWindow === windowProvider() ?? NSApp.keyWindow else { return }
            self.tabManager.focusAdjacentSplitPane()
        }
        observe(.swapSplitPanes) { [weak self] note in
            guard let self, note.object as? NSWindow === windowProvider() ?? NSApp.keyWindow else { return }
            self.tabManager.swapActiveSplitPanes()
        }
        observe(.toggleSplitAxis) { [weak self] note in
            guard let self, note.object as? NSWindow === windowProvider() ?? NSApp.keyWindow else { return }
            self.tabManager.cycleActiveSplitLayout()
        }
        observe(.unsplitActiveTab) { [weak self] note in
            guard let self, note.object as? NSWindow === windowProvider() ?? NSApp.keyWindow else { return }
            self.tabManager.unsplitActiveTab()
        }
        observe(.unsplitAllSplitPanes) { [weak self] note in
            guard let self, note.object as? NSWindow === windowProvider() ?? NSApp.keyWindow else { return }
            self.tabManager.unsplitAllActive()
        }
        observe(.closeActiveTab) { [weak self] note in
            guard let self, note.object as? NSWindow === windowProvider() ?? NSApp.keyWindow else { return }
            self.tabManager.closeActiveTab()
        }
        observe(.restoreLastTab) { [weak self] note in
            guard let self, note.object as? NSWindow === windowProvider() ?? NSApp.keyWindow else { return }
            self.tabManager.restoreLastTab()
        }
        observe(.findInPage) { [weak self] note in
            guard let self, note.object as? NSWindow === windowProvider() ?? NSApp.keyWindow else { return }
            if let activeTab = self.tabManager.activeTab { self.appState.showFinderIn = activeTab.id }
        }
        observe(.toggleFullURL) { [weak self] note in
            guard let self, note.object as? NSWindow === windowProvider() ?? NSApp.keyWindow else { return }
            self.toolbarManager.showFullURL.toggle()
        }
        observe(.toggleToolbar) { [weak self] note in
            guard let self, note.object as? NSWindow === windowProvider() ?? NSApp.keyWindow else { return }
            withAnimation(.easeInOut(duration: 0.2)) {
                self.toolbarManager.isToolbarHidden.toggle()
            }
        }
        observe(.reloadPage) { [weak self] note in
            guard let self, note.object as? NSWindow === windowProvider() ?? NSApp.keyWindow else { return }
            self.tabManager.activeTab?.reload()
        }
        observe(.goBack) { [weak self] note in
            guard let self, note.object as? NSWindow === windowProvider() ?? NSApp.keyWindow else { return }
            self.tabManager.activeTab?.goBack()
        }
        observe(.goForward) { [weak self] note in
            guard let self, note.object as? NSWindow === windowProvider() ?? NSApp.keyWindow else { return }
            self.tabManager.activeTab?.goForward()
        }
        observe(.togglePinTab) { [weak self] note in
            guard let self, note.object as? NSWindow === windowProvider() ?? NSApp.keyWindow else { return }
            if let tab = self.tabManager.activeTab { self.tabManager.togglePinTab(tab) }
        }
        observe(.nextTab) { [weak self] note in
            guard let self, note.object as? NSWindow === windowProvider() ?? NSApp.keyWindow else { return }
            self.appState.isFloatingTabSwitchVisible = true
        }
        observe(.previousTab) { [weak self] note in
            guard let self, note.object as? NSWindow === windowProvider() ?? NSApp.keyWindow else { return }
            self.appState.isFloatingTabSwitchVisible = true
        }
        observe(.setAppearance) { note in
            guard note.object as? NSWindow === windowProvider() ?? NSApp.keyWindow else { return }
            if let raw = note.userInfo?["appearance"] as? String,
               let mode = AppAppearance(rawValue: raw)
            {
                AppearanceManager.shared.appearance = mode
            }
        }
        observe(.selectTabAtIndex) { [weak self] note in
            guard let self, note.object as? NSWindow === windowProvider() ?? NSApp.keyWindow else { return }
            if let index = note.userInfo?["index"] as? Int {
                self.tabManager.selectTabAtIndex(index)
            }
        }
        #if DEBUG
            observe(.debugPasswordAutofill) { [weak self] note in
                guard let self, note.object as? NSWindow === windowProvider() ?? NSApp.keyWindow,
                      let tab = self.tabManager.activeTab,
                      let kind = note.userInfo?["kind"] as? String
                else { return }
                PasswordAutofillCoordinator.presentDebugPreview(kind, on: tab)
            }
        #endif
        observe(.openURL) { [weak self] note in
            guard let self else { return }
            let targetWindow = windowProvider() ?? NSApp.keyWindow
            if let sender = note.object as? NSWindow {
                guard sender === targetWindow else { return }
            } else {
                guard NSApp.keyWindow === targetWindow else { return }
            }
            guard let url = note.userInfo?["url"] as? URL else { return }
            self.tabManager.openTab(
                url: url,
                historyManager: self.historyManager,
                downloadManager: self.downloadManager,
                focusAfterOpening: true,
                isPrivate: self.privacyMode.isPrivate
            )
        }
        observe(.spacePrivacySettingsChanged) { [weak self] note in
            guard let self, let containerId = note.userInfo?["containerId"] as? UUID else { return }
            let reloadTabs = (note.userInfo?["reloadTabs"] as? Bool) ?? false
            self.tabManager.refreshPrivacySettings(for: containerId, reloadTabs: reloadTabs)
        }
        observe(.adBlockRulesDidUpdate) { [weak self] _ in
            self?.tabManager.refreshAllPrivacySettings(reloadTabs: false)
        }
        observe(.spaceEnvironmentSettingsChanged) { [weak self] note in
            guard let self, let containerId = note.userInfo?["containerId"] as? UUID else { return }
            let reloadTabs = (note.userInfo?["reloadTabs"] as? Bool) ?? false
            self.tabManager.refreshPrivacySettings(for: containerId, reloadTabs: reloadTabs)
        }
        observe(.webInspectorSettingChanged) { [weak self] note in
            guard let self else { return }
            let enabled = (note.userInfo?["enabled"] as? Bool) ?? SettingsStore.shared.webInspectorEnabled
            self.tabManager.updateInspectableDebuggingOnLiveTabs(enabled)
        }
        observe(.clearCacheAndReload) { [weak self] note in
            guard let self, note.object as? NSWindow === windowProvider() ?? NSApp.keyWindow else { return }
            if let activeTab = self.tabManager.activeTab {
                let host = activeTab.url.host ?? ""
                let domain = host.hasPrefix("www.") ? String(host.dropFirst(4)) : host
                PrivacyService.clearCacheForHost(
                    for: domain,
                    container: activeTab.container
                ) {
                    DispatchQueue.main.async {
                        activeTab.reload()
                        ToastManager.shared.show(L10n.format("Cache cleared for %@", domain), icon: .system("trash"))
                    }
                }
            }
        }
        observe(.clearCookiesAndReload) { [weak self] note in
            guard let self, note.object as? NSWindow === windowProvider() ?? NSApp.keyWindow else { return }
            if let activeTab = self.tabManager.activeTab {
                let host = activeTab.url.host ?? ""
                let domain = host.hasPrefix("www.") ? String(host.dropFirst(4)) : host
                PrivacyService.clearCookiesForHost(
                    for: domain,
                    container: activeTab.container
                ) {
                    DispatchQueue.main.async {
                        activeTab.reload()
                        ToastManager.shared.show(L10n.format("Cookies cleared for %@", domain), icon: .system("trash"))
                    }
                }
            }
        }
        observe(.clearSpaceCache) { [weak self] note in
            guard let self, note.object as? NSWindow === windowProvider() ?? NSApp.keyWindow else { return }
            guard let container = self.tabManager.activeContainer else { return }
            PrivacyService.clearCache(container) {
                DispatchQueue.main.async {
                    ToastManager.shared.show(L10n.string("Cache cleared"), icon: .system("trash"))
                }
            }
        }
        observe(.clearSpaceCookies) { [weak self] note in
            guard let self, note.object as? NSWindow === windowProvider() ?? NSApp.keyWindow else { return }
            guard let container = self.tabManager.activeContainer else { return }
            PrivacyService.clearCookies(container) {
                DispatchQueue.main.async {
                    ToastManager.shared.show(L10n.string("Cookies cleared"), icon: .system("trash"))
                }
            }
        }
        observe(.clearSpaceHistory) { [weak self] note in
            guard let self, note.object as? NSWindow === windowProvider() ?? NSApp.keyWindow else { return }
            guard let container = self.tabManager.activeContainer else { return }
            let containerId = container.id
            let modelContainer = self.tabManager.modelContainer
            Task { @MainActor in
                if await HistoryManager.clearHistory(for: containerId, modelContainer: modelContainer) {
                    ToastManager.shared.show(L10n.string("History cleared"), icon: .system("trash"))
                }
            }
        }
        observe(.openDevTools) { [weak self] note in
            guard let self, note.object as? NSWindow === windowProvider() ?? NSApp.keyWindow else { return }
            self.tabManager.activeTab?.browserPage?.openDevTools()
        }
        observe(.zoomIn) { [weak self] note in
            guard let self, note.object as? NSWindow === windowProvider() ?? NSApp.keyWindow else { return }
            self.tabManager.activeTab?.zoomIn()
        }
        observe(.zoomOut) { [weak self] note in
            guard let self, note.object as? NSWindow === windowProvider() ?? NSApp.keyWindow else { return }
            self.tabManager.activeTab?.zoomOut()
        }
        observe(.zoomReset) { [weak self] note in
            guard let self, note.object as? NSWindow === windowProvider() ?? NSApp.keyWindow else { return }
            self.tabManager.activeTab?.resetPageZoom()
        }
        observe(.browserDataDidImport) { [weak self] note in
            guard let self else { return }
            let preferredContainerId = note.userInfo?["preferredContainerId"] as? UUID
            self.tabManager.reloadImportedContainers(selecting: preferredContainerId)
        }
        if privacyMode.isPrivate {
            observe(.privateSpaceVisibilityDidChange) { [weak self] _ in
                self?.tabManager.syncPrivateSpacesFromPersistentStore()
            }
        }
    }

    func unregisterHandlers() {
        guard isRegistered else { return }
        isRegistered = false
        for token in notificationTokens {
            NotificationCenter.default.removeObserver(token)
        }
        notificationTokens.removeAll()
        for id in keyHandlerIDs {
            keyModifierListener.removeKeyDownHandler(id)
        }
        keyHandlerIDs.removeAll()
        keyModifierListener.stop()
        downloadManager.shutdown()
        if privacyMode.isPrivate {
            for container in tabManager.fetchContainers() {
                BrowserEngine.shared.releasePrivateProfile(identifier: container.id)
                if #available(macOS 15.4, *) {
                    WebExtensionManager.shared.releasePrivateController(for: container.id)
                }
            }
        }
        tabManager.shutdown()
    }

    func wrapWithEnvironment<Content: View>(
        _ content: Content,
        window: NSWindow? = nil,
        cornerRadius: CGFloat = 0
    ) -> AnyView {
        if let window, windowHostBox.window !== window {
            windowHostBox.window = window
        }
        return AnyView(
            LocalizedEnvironmentWrapper(windowBox: windowHostBox) {
                content
            }
            .environment(\.windowServices, self)
            .environment(\.browserContentCornerRadius, cornerRadius)
            .environmentObject(appState)
            .environmentObject(tabManager)
            .environmentObject(historyManager)
            .environmentObject(mediaController)
            .environmentObject(keyModifierListener)
            .environmentObject(CustomKeyboardShortcutManager.shared)
            .environmentObject(AppearanceManager.shared)
            .environmentObject(DefaultBrowserManager.shared)
            .environmentObject(downloadManager)
            .environmentObject(updateService)
            .environmentObject(privacyMode)
            .environmentObject(sidebarManager)
            .environmentObject(toolbarManager)
            .environmentObject(dialogManager)
            .environmentObject(ToastManager.shared)
            .modelContext(tabContext)
            .withTheme()
            .enableInjectionIfDebug()
        )
    }
}

struct LocalizedEnvironmentWrapper<Content: View>: View {
    @ObservedObject private var localizationManager = LocalizationManager.shared
    private let windowBox: WindowHostBox?
    let content: () -> Content

    init(windowBox: WindowHostBox? = nil, @ViewBuilder content: @escaping () -> Content) {
        self.windowBox = windowBox
        self.content = content
    }

    var body: some View {
        Group {
            if let windowBox {
                WindowEnvironmentBridge(windowBox: windowBox, content: content)
            } else {
                content()
            }
        }
        .environmentObject(localizationManager)
        .environment(\.locale, localizationManager.locale)
    }
}

private struct WindowEnvironmentBridge<Content: View>: View {
    @ObservedObject var windowBox: WindowHostBox
    let content: () -> Content

    var body: some View {
        content()
            .environment(\.window, windowBox.window)
    }
}

struct LinoRoot: View {
    @StateObject private var services: WindowServicesHost

    init(isPrivate: Bool = false) {
        _services = StateObject(wrappedValue: WindowServicesHost(isPrivate: isPrivate))
    }

    var body: some View {
        BrowserShellRepresentable(services: services)
            .ignoresSafeArea(.all)
    }
}
