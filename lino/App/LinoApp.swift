import AppKit
import AuthenticationServices
import Foundation
import SwiftData
import SwiftUI

class AppDelegate: NSObject, NSApplicationDelegate {
    private(set) static weak var shared: AppDelegate?

    private var pendingIncomingURLs: [URL] = []
    private var hasRegisteredBrowserWindow = false
    var hasFinishedLaunching = false

    private var isRunningUnderXCTest: Bool {
        ProcessInfo.processInfo.environment["XCTestConfigurationFilePath"] != nil
    }

    override init() {
        super.init()
        Self.shared = self
    }

    func registerBrowserWindow(_ window: NSWindow) {
        let shouldReject = MainActor.assumeIsolated {
            OnboardingWindowController.shared.isFirstLaunchActive
                || (!isRunningUnderXCTest && OnboardingManager.shared.shouldShowOnFirstLaunch())
        }
        if shouldReject {
            window.orderOut(nil)
            window.close()
            MainActor.assumeIsolated {
                _ = presentFirstLaunchOnboardingIfNeeded()
            }
            return
        }

        hasRegisteredBrowserWindow = true
        guard !pendingIncomingURLs.isEmpty else { return }
        let urls = pendingIncomingURLs
        pendingIncomingURLs.removeAll()
        if window.isMiniaturized {
            window.deminiaturize(nil)
        }
        window.makeKeyAndOrderFront(nil)
        NSApp.activate(ignoringOtherApps: true)
        for url in urls {
            let userInfo: [AnyHashable: Any] = ["url": url]
            DispatchQueue.main.async {
                NotificationCenter.default.post(name: .openURL, object: window, userInfo: userInfo)
            }
        }
    }

    private func isAuxiliaryWindow(_ window: NSWindow) -> Bool {
        if MainActor.assumeIsolated({ OnboardingWindowController.shared.isOnboardingWindow(window) }) {
            return true
        }
        let auxiliaryTitles = [
            "Settings", "Passwords", "Welcome",
            L10n.string("Settings"), L10n.string("Passwords"), L10n.string("Welcome")
        ]
        if auxiliaryTitles.contains(window.title) {
            return true
        }
        // Web Inspector / DevTools windows must not intercept Cmd+Q / .quitRequested.
        if window.title.hasPrefix("DevTools") || window.title.hasPrefix("Web Inspector") {
            return true
        }
        return false
    }

    func isSettingsWindow(_ window: NSWindow) -> Bool {
        window.identifier?.rawValue.contains("settings") == true
            || window.title == "Settings"
            || window.title == L10n.string("Settings")
    }

    func isBrowserWindow(_ window: NSWindow) -> Bool {
        !isAuxiliaryWindow(window) && window.canBecomeMain && !window.isExcludedFromWindowsMenu
    }

    private func preferredBrowserWindow() -> NSWindow? {
        if let key = NSApp.keyWindow, isBrowserWindow(key), key.isVisible { return key }
        if let visible = NSApp.orderedWindows.first(where: { $0.isVisible && isBrowserWindow($0) }) { return visible }
        if let miniaturized = NSApp.windows.first(where: { $0.isMiniaturized && isBrowserWindow($0) }) { return miniaturized }
        return nil
    }

    func applicationWillFinishLaunching(_ notification: Notification) {
        registerAppleEventHandlers()
        ASWebAuthenticationSessionWebBrowserSessionManager.shared.sessionHandler = WebAuthenticationSessionHandler.shared
    }

    func applicationDidFinishLaunching(_ notification: Notification) {
        registerAppleEventHandlers()
        // Disable automatic window tabbing for all NSWindow instances
        NSWindow.allowsAutomaticWindowTabbing = false
        AppSupportMigrator.migrateIfNeeded()
        AppearanceManager.shared.updateAppearance()
        BrowserEngine.shared.initializeIfNeeded()
        hasFinishedLaunching = true
        if !isRunningUnderXCTest {
            // Shift-left launch path: present the initial window before kicking disk/filter prewarms
            // so cold AdBlock metadata/rule loads never delay first-window paint.
            presentInitialWindowIfNeeded()
            FaviconService.shared.prewarmDiskFilenameCache()
            AgentBridgeServer.shared.startIfEnabled()
            DispatchQueue.main.async {
                AdBlockEngine.shared.prewarm(for: SettingsStore.shared.configuredSpacePrivacySettings())
            }
        }
        #if DEBUG
            Bundle(path: "/Applications/InjectionIII.app/Contents/Resources/macOSInjection.bundle")?.load()
            Bundle(path: "/Applications/InjectionIII.app/Contents/Resources/macOSSwiftUISupport.bundle")?.load()
        #endif
    }

    func applicationWillResignActive(_ notification: Notification) {
        WindowServicesHost.flushAllPendingSaves()
    }

    func applicationWillTerminate(_ notification: Notification) {
        AgentBridgeServer.shared.stop()
        if #available(macOS 15.4, *) {
            NativeMessagingBridgeManager.shared.disconnectAllSessions()
        }
        // Release WKWebViews before process exit so com.apple.WebKit.* helpers
        // (WebContent / GPU / Networking) and sing-box don't linger as orphans.
        WindowServicesHost.teardownAllWindowsForTermination()
        SingBoxManager.shared.stopAll()
        BrowserEngine.shared.shutdown()
    }

    func applicationShouldTerminate(_ sender: NSApplication) -> NSApplication.TerminateReply {
        if UpdateService.isRelaunchingForUpdate {
            return .terminateNow
        }
        guard let targetWindow = preferredBrowserWindow() else {
            return .terminateNow
        }
        NotificationCenter.default.post(name: .quitRequested, object: targetWindow)
        return .terminateLater
    }

    func application(_ application: NSApplication, open urls: [URL]) {
        handleIncomingURLs(urls)
    }

    func application(
        _ application: NSApplication,
        continue userActivity: NSUserActivity,
        restorationHandler: @escaping ([any NSUserActivityRestoring]) -> Void
    ) -> Bool {
        guard userActivity.activityType == NSUserActivityTypeBrowsingWeb,
              let url = userActivity.webpageURL
        else {
            return false
        }
        handleIncomingURLs([url])
        return true
    }

    private func registerAppleEventHandlers() {
        let manager = NSAppleEventManager.shared()
        manager.setEventHandler(
            self,
            andSelector: #selector(handleGetURLEvent(_:withReplyEvent:)),
            forEventClass: AEEventClass(kInternetEventClass),
            andEventID: AEEventID(kAEGetURL)
        )
        manager.setEventHandler(
            self,
            andSelector: #selector(handleOpenDocumentsEvent(_:withReplyEvent:)),
            forEventClass: AEEventClass(kCoreEventClass),
            andEventID: AEEventID(kAEOpenDocuments)
        )
    }

    @objc private func handleGetURLEvent(
        _ event: NSAppleEventDescriptor,
        withReplyEvent replyEvent: NSAppleEventDescriptor
    ) {
        guard let urlString = event.paramDescriptor(forKeyword: AEKeyword(keyDirectObject))?.stringValue,
              let url = URL(string: urlString) ?? URL(string: urlString, encodingInvalidCharacters: true)
        else { return }
        handleIncomingURLs([url])
    }

    @objc private func handleOpenDocumentsEvent(
        _ event: NSAppleEventDescriptor,
        withReplyEvent replyEvent: NSAppleEventDescriptor
    ) {
        guard let directObject = event.paramDescriptor(forKeyword: AEKeyword(keyDirectObject)) else { return }
        var urls: [URL] = []
        if directObject.descriptorType == typeAEList {
            let count = directObject.numberOfItems
            if count > 0 {
                for index in 1...count {
                    if let item = directObject.atIndex(index),
                       let coerced = item.coerce(toDescriptorType: typeFileURL),
                       let url = URL(dataRepresentation: coerced.data, relativeTo: nil)
                    {
                        urls.append(url)
                    }
                }
            }
        } else if let coerced = directObject.coerce(toDescriptorType: typeFileURL),
                  let url = URL(dataRepresentation: coerced.data, relativeTo: nil)
        {
            urls.append(url)
        }
        handleIncomingURLs(urls)
    }

    @MainActor
    var requiresFirstLaunchOnboarding: Bool {
        OnboardingWindowController.shared.isFirstLaunchActive
            || OnboardingManager.shared.shouldShowOnFirstLaunch()
    }

    @MainActor
    private func dismissNonOnboardingAppWindows() {
        for win in NSApp.windows where isBrowserWindow(win) || isSettingsWindow(win) {
            win.orderOut(nil)
            win.close()
        }
    }

    @MainActor
    @discardableResult
    func presentFirstLaunchOnboardingIfNeeded() -> Bool {
        guard requiresFirstLaunchOnboarding else { return false }
        dismissNonOnboardingAppWindows()
        OnboardingWindowController.shared.show(mode: .firstLaunch) { [weak self] preferredContainerID in
            self?.openBrowserWindowAfterOnboarding(preferredContainerId: preferredContainerID)
        }
        return true
    }

    @discardableResult
    func openNewBrowserWindow(isPrivate: Bool = false) -> NSWindow? {
        MainActor.assumeIsolated {
            if presentFirstLaunchOnboardingIfNeeded() {
                return nil
            }
            return WindowFactory.makeMainWindow(
                contentViewController: BrowserShellViewController(services: WindowServicesHost(isPrivate: isPrivate)),
                minSize: NSSize(width: 500, height: 360)
            )
        }
    }

    @MainActor
    private func presentInitialWindowIfNeeded() {
        if ASWebAuthenticationSessionWebBrowserSessionManager.shared.wasLaunchedByAuthenticationServices {
            return
        }
        if presentFirstLaunchOnboardingIfNeeded() {
            return
        }
        guard !OnboardingWindowController.shared.hasWindow else { return }
        if !pendingIncomingURLs.isEmpty {
            if preferredBrowserWindow() == nil {
                openNewBrowserWindow()
            }
            return
        }
        if preferredBrowserWindow() == nil {
            openNewBrowserWindow()
        }
    }

    @MainActor
    func openBrowserWindowAfterOnboarding(preferredContainerId: UUID?) {
        if let existing = preferredBrowserWindow() {
            existing.makeKeyAndOrderFront(nil)
            NSApp.activate(ignoringOtherApps: true)
        } else {
            openNewBrowserWindow()
        }

        if let preferredContainerId {
            DispatchQueue.main.async {
                NotificationCenter.default.post(
                    name: .browserDataDidImport,
                    object: nil,
                    userInfo: ["preferredContainerId": preferredContainerId]
                )
            }
        }
    }

    func applicationShouldHandleReopen(_ sender: NSApplication, hasVisibleWindows flag: Bool) -> Bool {
        if MainActor.assumeIsolated({ presentFirstLaunchOnboardingIfNeeded() }) {
            return false
        }
        if let browser = preferredBrowserWindow() {
            if browser.isMiniaturized {
                browser.deminiaturize(nil)
            }
            browser.makeKeyAndOrderFront(nil)
            NSApp.activate(ignoringOtherApps: true)
            return false
        }
        if MainActor.assumeIsolated({ OnboardingWindowController.shared.hasWindow }) {
            MainActor.assumeIsolated {
                OnboardingWindowController.shared.bringToFront()
            }
            return false
        }
        openNewBrowserWindow()
        return false
    }

    func getWindow() -> NSWindow? {
        if MainActor.assumeIsolated({ presentFirstLaunchOnboardingIfNeeded() }) {
            return nil
        }
        if let browser = preferredBrowserWindow() {
            browser.makeKeyAndOrderFront(nil)
            return browser
        }
        return openNewBrowserWindow()
    }

    func handleIncomingURLs(_ urls: [URL]) {
        guard !urls.isEmpty else { return }
        if !hasFinishedLaunching {
            pendingIncomingURLs.append(contentsOf: urls)
            return
        }
        if MainActor.assumeIsolated({ presentFirstLaunchOnboardingIfNeeded() }) {
            pendingIncomingURLs.append(contentsOf: urls)
            return
        }
        guard hasRegisteredBrowserWindow, let window = preferredBrowserWindow() else {
            pendingIncomingURLs.append(contentsOf: urls)
            if preferredBrowserWindow() == nil {
                openNewBrowserWindow()
            }
            return
        }
        if window.isMiniaturized {
            window.deminiaturize(nil)
        }
        window.makeKeyAndOrderFront(nil)
        NSApp.activate(ignoringOtherApps: true)
        for url in urls {
            let userInfo: [AnyHashable: Any] = ["url": url]
            DispatchQueue.main.async {
                NotificationCenter.default.post(name: .openURL, object: window, userInfo: userInfo)
            }
        }
    }
}

func deleteSwiftDataStore(_ loc: String) {
    let fileManager = FileManager.default
    let linoDir = AppSupportMigrator.migrateIfNeeded()
    let storeURL = linoDir.appending(path: loc)
    let shmURL = URL(fileURLWithPath: storeURL.path + "-shm")
    let walURL = URL(fileURLWithPath: storeURL.path + "-wal")
    try? fileManager.removeItem(at: storeURL)
    try? fileManager.removeItem(at: shmURL)
    try? fileManager.removeItem(at: walURL)
}

enum LauncherTargetMode: Equatable {
    case newTab
    case splitView(anchorTabID: UUID, axis: SplitViewAxis)

    var isSplitView: Bool {
        if case .splitView = self { return true }
        return false
    }
}

class AppState: ObservableObject {
    @Published var showLauncher: Bool = false
    @Published var launcherTargetMode: LauncherTargetMode = .newTab
    @Published var launcherSearchText: String = ""
    @Published var showFinderIn: UUID?
    @Published var isFloatingTabSwitchVisible: Bool = false
    @Published var isFullscreen: Bool = false
    @Published var editingURLBarTabID: UUID? {
        didSet {
            let nextEditing = editingURLBarTabID != nil
            if isURLBarEditing != nextEditing {
                isURLBarEditing = nextEditing
            }
        }
    }
    @Published var isURLBarEditing: Bool = false {
        didSet {
            if !isURLBarEditing, editingURLBarTabID != nil {
                editingURLBarTabID = nil
            }
        }
    }

    func presentSplitLauncher(anchorTabID: UUID, axis: SplitViewAxis = .horizontal) {
        launcherTargetMode = .splitView(anchorTabID: anchorTabID, axis: axis)
        showLauncher = true
    }

    func resetLauncherMode() {
        if launcherTargetMode != .newTab {
            launcherTargetMode = .newTab
        }
    }
}

enum SharedSettingsModelContainer {
    static let shared: ModelContainer? = try? ModelConfiguration.createLinoContainer(isPrivate: false)
}

@main
struct LinoApp: App {
    @NSApplicationDelegateAdaptor(AppDelegate.self) var appDelegate

    var body: some Scene {
        WindowGroup(id: "normal") {
            LinoRoot()
                .frame(minWidth: 500, minHeight: 360)
                .environmentObject(DefaultBrowserManager.shared)
        }
        .defaultSize(width: 1440, height: 900)
        .windowStyle(.hiddenTitleBar)
        .windowResizability(.contentMinSize)
        .defaultLaunchBehavior(.suppressed)
        .handlesExternalEvents(matching: [])

        WindowGroup("Private", id: "private") {
            LinoRoot(isPrivate: true)
                .frame(minWidth: 500, minHeight: 360)
                .environmentObject(DefaultBrowserManager.shared)
        }
        .defaultSize(width: 1440, height: 900)
        .windowStyle(.hiddenTitleBar)
        .windowResizability(.contentMinSize)
        .defaultLaunchBehavior(.suppressed)
        .handlesExternalEvents(matching: [])

        WindowGroup("Settings", id: "settings") {
            if let sharedModelContainer = SharedSettingsModelContainer.shared {
                SettingsWindowRoot()
                    .environmentObject(AppearanceManager.shared)
                    .environmentObject(UpdateService.shared)
                    .environmentObject(DefaultBrowserManager.shared)
                    .modelContainer(sharedModelContainer)
            } else {
                // Fallback UI when SwiftData is completely broken
                VStack {
                    Text("Settings Unavailable")
                        .font(.title)
                }
                .padding()
                .frame(width: 400, height: 300)
            }
        }
        .windowStyle(.hiddenTitleBar)
        .windowResizability(.contentSize)
        .defaultSize(width: 980, height: 640)
        .defaultLaunchBehavior(.suppressed)
        .handlesExternalEvents(matching: [])
        .commands {
            LinoCommands()
            LinoSidebarCommands()
        }
    }
}
