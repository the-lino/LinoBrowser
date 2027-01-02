import AppKit
import Foundation
import os.log
import WebKit

private let logger = Logger(subsystem: "com.linobrowser.lino", category: "WebExtensionManager")

@available(macOS 15.4, *)
@MainActor
final class LinoExtensionTab: NSObject, WKWebExtensionTab {
    let tabID: UUID
    weak var webView: WKWebView?
    weak var windowRef: LinoExtensionWindow?

    init(tabID: UUID, webView: WKWebView, window: LinoExtensionWindow) {
        self.tabID = tabID
        self.webView = webView
        self.windowRef = window
        super.init()
    }

    func window(for context: WKWebExtensionContext) -> (any WKWebExtensionWindow)? {
        windowRef
    }

    func indexInWindow(for context: WKWebExtensionContext) -> Int {
        windowRef?.tabList.firstIndex(where: { $0 === self }) ?? NSNotFound
    }

    func webView(for context: WKWebExtensionContext) -> WKWebView? {
        webView
    }

    func title(for context: WKWebExtensionContext) -> String? {
        webView?.title
    }

    func url(for context: WKWebExtensionContext) -> URL? {
        webView?.url
    }

    func isLoadingComplete(for context: WKWebExtensionContext) -> Bool {
        !(webView?.isLoading ?? false)
    }

    func isSelected(for context: WKWebExtensionContext) -> Bool {
        windowRef?.activeTabRef === self
    }

    func shouldGrantPermissionsOnUserGesture(for context: WKWebExtensionContext) -> Bool {
        true
    }

    func loadURL(
        _ url: URL,
        for context: WKWebExtensionContext,
        completionHandler: @escaping ((any Error)?) -> Void
    ) {
        webView?.load(URLRequest(url: url))
        completionHandler(nil)
    }

    func reload(
        fromOrigin: Bool,
        for context: WKWebExtensionContext,
        completionHandler: @escaping ((any Error)?) -> Void
    ) {
        if fromOrigin {
            webView?.reloadFromOrigin()
        } else {
            webView?.reload()
        }
        completionHandler(nil)
    }

    func activate(
        for context: WKWebExtensionContext,
        completionHandler: @escaping ((any Error)?) -> Void
    ) {
        if let windowRef {
            windowRef.activeTabRef = self
        }
        webView?.window?.makeKeyAndOrderFront(nil)
        completionHandler(nil)
    }

    func close(
        for context: WKWebExtensionContext,
        completionHandler: @escaping ((any Error)?) -> Void
    ) {
        NotificationCenter.default.post(name: .closeActiveTab, object: webView?.window)
        completionHandler(nil)
    }
}

@available(macOS 15.4, *)
@MainActor
final class LinoExtensionWindow: NSObject, WKWebExtensionWindow {
    let spaceID: UUID
    let isPrivate: Bool
    var tabList: [LinoExtensionTab] = [] {
        didSet { cachedLiveTabs = nil }
    }
    weak var activeTabRef: LinoExtensionTab?
    private var cachedLiveTabs: [any WKWebExtensionTab]?

    init(spaceID: UUID, isPrivate: Bool) {
        self.spaceID = spaceID
        self.isPrivate = isPrivate
        super.init()
    }

    func tabs(for context: WKWebExtensionContext) -> [any WKWebExtensionTab] {
        if let cached = cachedLiveTabs,
           cached.count == tabList.count,
           !tabList.contains(where: { $0.webView == nil })
        {
            return cached
        }
        if tabList.contains(where: { $0.webView == nil }) {
            tabList.removeAll { $0.webView == nil }
        }
        let live: [any WKWebExtensionTab] = tabList
        cachedLiveTabs = live
        return live
    }

    func activeTab(for context: WKWebExtensionContext) -> (any WKWebExtensionTab)? {
        if let active = activeTabRef, active.webView != nil {
            return active
        }
        return tabList.last(where: { $0.webView != nil })
    }

    func windowType(for context: WKWebExtensionContext) -> WKWebExtension.WindowType {
        .normal
    }

    func windowState(for context: WKWebExtensionContext) -> WKWebExtension.WindowState {
        .normal
    }

    func isPrivate(for context: WKWebExtensionContext) -> Bool {
        isPrivate
    }

    func frame(for context: WKWebExtensionContext) -> CGRect {
        NSApp.mainWindow?.frame ?? NSRect(x: 0, y: 0, width: 1280, height: 800)
    }

    func screenFrame(for context: WKWebExtensionContext) -> CGRect {
        NSScreen.main?.frame ?? NSRect(x: 0, y: 0, width: 1440, height: 900)
    }
}

/// Manages per-Space `WKWebExtensionController` instances and loaded `WKWebExtensionContext`s.
@available(macOS 15.4, *)
@MainActor
final class WebExtensionManager: NSObject, WKWebExtensionControllerDelegate, ObservableObject {
    struct CommandInfo: Identifiable, Equatable {
        let id: String
        let title: String
        let shortcut: WebExtensionCommandShortcut
    }

    static let shared = WebExtensionManager()

    /// Appended to `navigator.userAgent` inside extension contexts (background workers/pages,
    /// popups, options) so extensions that sniff browser identity (e.g. Bitwarden's
    /// `PlatformUtilsService.getDevice()`) resolve a browser type without triggering
    /// Safari App Extension `sendNativeMessage` loops.
    static let extensionApplicationNameForUserAgent = "Chrome/145.0.0.0 Safari/605.1.15"

    @Published private(set) var loadErrorsByID: [UUID: String] = [:]

    private let store: WebExtensionStore
    private final class WeakNSViewBox {
        weak var view: NSView?
        init(_ view: NSView) { self.view = view }
    }

    private var controllersByKey: [String: WKWebExtensionController] = [:]
    private var contextsBySpaceAndID: [String: [UUID: WKWebExtensionContext]] = [:]
    private var windowsByKey: [String: LinoExtensionWindow] = [:]
    private var toolbarAnchorsByKey: [String: WeakNSViewBox] = [:]
    private var activeControllerKey: String?
    private weak var activePopupPopover: NSPopover?
    private weak var activePopupAction: WKWebExtension.Action?
    private var activePopupCloseObserver: NSObjectProtocol?
    private var fallbackPopupPopover: NSPopover?
    private var fallbackPopupCloseObserver: NSObjectProtocol?
    private var activePopupWindow: NSWindow?
    private var activeOptionsWindows: [String: NSWindow] = [:]
    private var windowCloseObservers: [ObjectIdentifier: NSObjectProtocol] = [:]
    private var observer: NSObjectProtocol?
    private var keyMonitor: Any?

    /// Set true while Settings is actively capturing a new shortcut so the global monitor doesn't fire commands.
    var isRecordingShortcut: Bool = false

    init(store: WebExtensionStore = .shared) {
        self.store = store
        super.init()
        observer = NotificationCenter.default.addObserver(
            forName: .webExtensionsChanged,
            object: nil,
            queue: .main
        ) { [weak self] note in
            guard let spaceID = note.userInfo?["spaceID"] as? UUID else { return }
            Task { @MainActor [weak self] in
                await self?.syncExtensions(for: spaceID)
            }
        }
    }

    deinit {
        if let observer {
            NotificationCenter.default.removeObserver(observer)
        }
        if let activePopupCloseObserver {
            NotificationCenter.default.removeObserver(activePopupCloseObserver)
        }
        if let fallbackPopupCloseObserver {
            NotificationCenter.default.removeObserver(fallbackPopupCloseObserver)
        }
        for token in windowCloseObservers.values {
            NotificationCenter.default.removeObserver(token)
        }
        if let keyMonitor {
            NSEvent.removeMonitor(keyMonitor)
        }
    }

    private func installKeyMonitorIfNeeded() {
        guard keyMonitor == nil else { return }
        keyMonitor = NSEvent.addLocalMonitorForEvents(matching: [.keyDown]) { [weak self] event in
            guard let self else { return event }
            return MainActor.assumeIsolated {
                guard !self.isRecordingShortcut,
                      let activeKey = self.activeControllerKey,
                      let contexts = self.contextsBySpaceAndID[activeKey],
                      !contexts.isEmpty
                else { return event }
                let relevantMods = event.modifierFlags.intersection([.command, .option, .control, .shift])
                guard !relevantMods.isEmpty else { return event }
                for (_, context) in contexts {
                    if context.performCommand(for: event) {
                        return nil
                    }
                }
                return event
            }
        }
    }

    private func removeKeyMonitorIfIdle() {
        let hasAnyLoaded = contextsBySpaceAndID.values.contains { !$0.isEmpty }
        if !hasAnyLoaded, let keyMonitor {
            NSEvent.removeMonitor(keyMonitor)
            self.keyMonitor = nil
        }
    }

    private func controllerKey(spaceID: UUID, isPrivate: Bool) -> String {
        "\(spaceID.uuidString):\(isPrivate ? "private" : "persistent")"
    }

    /// Returns a controller for attaching to page `WKWebView`s only when the Space has at least one
    /// enabled page-interacting extension, avoiding WebKit per-subresource extension IPC overhead on
    /// Spaces with no extensions or only standalone popup extensions.
    func existingOrNeededController(
        for spaceID: UUID,
        dataStore: WKWebsiteDataStore? = nil,
        isPrivate: Bool = false
    ) -> WKWebExtensionController? {
        guard store.hasPageInteractingExtensions(for: spaceID, isPrivate: isPrivate) else {
            return nil
        }
        let key = controllerKey(spaceID: spaceID, isPrivate: isPrivate)
        if let existing = controllersByKey[key] {
            return existing
        }
        return controller(for: spaceID, dataStore: dataStore, isPrivate: isPrivate)
    }

    /// Returns (and lazily initializes) the isolated `WKWebExtensionController` for a Space.
    func controller(
        for spaceID: UUID,
        dataStore: WKWebsiteDataStore? = nil,
        isPrivate: Bool = false
    ) -> WKWebExtensionController {
        let key = controllerKey(spaceID: spaceID, isPrivate: isPrivate)
        if let existing = controllersByKey[key] {
            return existing
        }

        let configuration: WKWebExtensionController.Configuration = isPrivate
            ? .nonPersistent()
            : WKWebExtensionController.Configuration(identifier: spaceID)
        if let dataStore {
            configuration.defaultWebsiteDataStore = dataStore
        }
        let extWebViewConfig = configuration.webViewConfiguration ?? WKWebViewConfiguration()
        extWebViewConfig.applicationNameForUserAgent = Self.extensionApplicationNameForUserAgent
        configuration.webViewConfiguration = extWebViewConfig

        let controller = WKWebExtensionController(configuration: configuration)
        controller.delegate = self
        controllersByKey[key] = controller
        contextsBySpaceAndID[key] = [:]
        let window = LinoExtensionWindow(spaceID: spaceID, isPrivate: isPrivate)
        windowsByKey[key] = window
        controller.didOpenWindow(window)
        controller.didFocusWindow(window)

        Task { @MainActor [weak self] in
            await self?.syncExtensions(for: spaceID, isPrivate: isPrivate)
        }

        return controller
    }

    // MARK: - Window & Tab Registration (for chrome.tabs / chrome.commands)

    func registerWebView(_ webView: WKWebView, tabID: UUID, spaceID: UUID, isPrivate: Bool) {
        let key = controllerKey(spaceID: spaceID, isPrivate: isPrivate)
        guard let controller = controllersByKey[key], let window = windowsByKey[key] else { return }
        window.tabList.removeAll { $0.tabID == tabID || $0.webView == nil }

        let extTab = LinoExtensionTab(tabID: tabID, webView: webView, window: window)
        let previous = window.activeTabRef
        window.tabList.append(extTab)
        window.activeTabRef = extTab
        activeControllerKey = key

        controller.didOpenTab(extTab)
        controller.didActivateTab(extTab, previousActiveTab: previous)
        controller.didFocusWindow(window)
    }

    func activateTab(tabID: UUID, spaceID: UUID, isPrivate: Bool) {
        let key = controllerKey(spaceID: spaceID, isPrivate: isPrivate)
        activeControllerKey = controllersByKey[key] != nil ? key : nil
        guard let controller = controllersByKey[key],
              let window = windowsByKey[key],
              let extTab = window.tabList.first(where: { $0.tabID == tabID && $0.webView != nil })
        else { return }
        let previous = window.activeTabRef
        window.activeTabRef = extTab
        if previous !== extTab {
            controller.didActivateTab(extTab, previousActiveTab: previous)
        }
        controller.didFocusWindow(window)
    }

    func unregisterTab(tabID: UUID, spaceID: UUID, isPrivate: Bool) {
        let key = controllerKey(spaceID: spaceID, isPrivate: isPrivate)
        guard let controller = controllersByKey[key], let window = windowsByKey[key] else { return }
        if let idx = window.tabList.firstIndex(where: { $0.tabID == tabID }) {
            let removed = window.tabList.remove(at: idx)
            if window.activeTabRef === removed {
                window.activeTabRef = window.tabList.last(where: { $0.webView != nil })
            }
            controller.didCloseTab(removed, windowIsClosing: false)
        }
    }

    /// Unloads and discards the non-persistent extension controller for a Private Space when its window closes or unmirrors.
    func releasePrivateController(for spaceID: UUID) {
        teardownController(forKey: controllerKey(spaceID: spaceID, isPrivate: true))
    }

    /// Unloads and discards both persistent and private extension controllers for a deleted Space.
    func purgeSpace(_ spaceID: UUID) {
        teardownController(forKey: controllerKey(spaceID: spaceID, isPrivate: false))
        teardownController(forKey: controllerKey(spaceID: spaceID, isPrivate: true))
    }

    private func teardownController(forKey key: String) {
        NativeMessagingBridgeManager.shared.disconnectAll(forControllerKey: key)
        if activeControllerKey == key {
            closeActivePopups()
            activeControllerKey = nil
        }
        let controller = controllersByKey.removeValue(forKey: key)
        let contexts = contextsBySpaceAndID.removeValue(forKey: key) ?? [:]
        let window = windowsByKey.removeValue(forKey: key)
        toolbarAnchorsByKey.removeValue(forKey: key)

        if let controller {
            for (extID, context) in contexts {
                let optionsKey = "options-\(context.uniqueIdentifier)"
                if let optionsWindow = activeOptionsWindows.removeValue(forKey: optionsKey) {
                    teardownTrackedWindow(optionsWindow)
                    optionsWindow.close()
                }
                try? controller.unload(context)
                loadErrorsByID.removeValue(forKey: extID)
            }
            if let window {
                controller.didCloseWindow(window)
            }
            controller.delegate = nil
        }
        removeKeyMonitorIfIdle()
    }

    /// Synchronizes loaded `WKWebExtensionContext`s with enabled `WebExtensionRecord`s for a Space.
    func syncExtensions(for spaceID: UUID, isPrivate: Bool? = nil) async {
        let targets: [(key: String, isPrivate: Bool)]
        if let isPrivate {
            targets = [(controllerKey(spaceID: spaceID, isPrivate: isPrivate), isPrivate)]
        } else {
            targets = [
                (controllerKey(spaceID: spaceID, isPrivate: false), false),
                (controllerKey(spaceID: spaceID, isPrivate: true), true)
            ].filter { controllersByKey[$0.key] != nil }
        }

        for target in targets {
            let key = target.key
            guard let controller = controllersByKey[key] else { continue }
            let enabledRecords = store.enabledExtensions(for: spaceID, isPrivate: target.isPrivate)
            let enabledIDs = Set(enabledRecords.map(\.id))
            var loadedMap = contextsBySpaceAndID[key] ?? [:]

            // Unload disabled or deleted extensions
            for (extID, context) in loadedMap where !enabledIDs.contains(extID) {
                NativeMessagingBridgeManager.shared.disconnectAll(forExtensionID: extID)
                try? controller.unload(context)
                loadedMap.removeValue(forKey: extID)
                loadErrorsByID.removeValue(forKey: extID)
            }

            // Clear stale load errors for extensions that are no longer enabled
            for extID in Array(loadErrorsByID.keys) where !enabledIDs.contains(extID) {
                if !contextsBySpaceAndID.values.contains(where: { $0[extID] != nil }) {
                    loadErrorsByID.removeValue(forKey: extID)
                }
            }

            // Load newly enabled extensions
            for record in enabledRecords where loadedMap[record.id] == nil {
                let resourceDir = store.resourceDirectory(for: record)
                do {
                    let webExtension = try await WKWebExtension(resourceBaseURL: resourceDir)
                    let context = WKWebExtensionContext(for: webExtension)
                    context.uniqueIdentifier = record.id.uuidString
                    context.hasAccessToPrivateData = target.isPrivate || record.isAllowedInPrivateBrowsing

                    // Grant manifest-declared permissions already reviewed during install confirmation;
                    // optional permissions remain prompt-gated via delegate callbacks.
                    for permission in webExtension.requestedPermissions {
                        context.setPermissionStatus(.grantedExplicitly, for: permission)
                    }
                    for pattern in webExtension.allRequestedMatchPatterns {
                        context.setPermissionStatus(.grantedExplicitly, for: pattern)
                    }

                    try controller.load(context)
                    applySavedShortcuts(from: record, to: context)
                    loadedMap[record.id] = context
                    loadErrorsByID.removeValue(forKey: record.id)
                } catch {
                    loadErrorsByID[record.id] = error.localizedDescription
                    logger.error("Failed to load WebExtension \(record.name, privacy: .public): \(error.localizedDescription, privacy: .public)")
                }
            }

            // Refresh shortcuts and private-data access on already-loaded contexts
            for record in enabledRecords {
                if let existingContext = loadedMap[record.id] {
                    existingContext.hasAccessToPrivateData = target.isPrivate || record.isAllowedInPrivateBrowsing
                    applySavedShortcuts(from: record, to: existingContext)
                }
            }

            contextsBySpaceAndID[key] = loadedMap
        }

        if contextsBySpaceAndID.values.contains(where: { !$0.isEmpty }) {
            installKeyMonitorIfNeeded()
        } else {
            removeKeyMonitorIfIdle()
        }
    }

    private func applySavedShortcuts(from record: WebExtensionRecord, to context: WKWebExtensionContext) {
        guard let overrides = record.commandShortcuts, !overrides.isEmpty else { return }
        for command in context.commands {
            if let override = overrides[command.id] {
                command.activationKey = override.activationKey
                command.modifierFlags = NSEvent.ModifierFlags(rawValue: override.modifierFlagsRaw)
            }
        }
    }

    func commands(for record: WebExtensionRecord, isPrivate: Bool = false) async -> [CommandInfo] {
        _ = controller(for: record.spaceID, isPrivate: isPrivate)
        await syncExtensions(for: record.spaceID, isPrivate: isPrivate)
        guard let context = loadedContext(for: record.id, spaceID: record.spaceID, isPrivate: isPrivate) else {
            return []
        }
        return context.commands.map { cmd in
            let maskedFlags = cmd.modifierFlags.intersection([.command, .option, .control, .shift])
            return CommandInfo(
                id: cmd.id,
                title: cmd.title.isEmpty ? cmd.id : cmd.title,
                shortcut: WebExtensionCommandShortcut(
                    activationKey: cmd.activationKey,
                    modifierFlagsRaw: maskedFlags.rawValue
                )
            )
        }
    }

    func updateCommandShortcut(
        for record: WebExtensionRecord,
        commandID: String,
        activationKey: String?,
        modifierFlags: NSEvent.ModifierFlags,
        isPrivate: Bool = false
    ) {
        let masked = modifierFlags.intersection([.command, .option, .control, .shift])
        let shortcut = WebExtensionCommandShortcut(
            activationKey: activationKey,
            modifierFlagsRaw: activationKey == nil ? 0 : masked.rawValue
        )
        store.setCommandShortcut(shortcut, forCommandID: commandID, extensionID: record.id, in: record.spaceID)
        if let context = loadedContext(for: record.id, spaceID: record.spaceID, isPrivate: isPrivate),
           let cmd = context.commands.first(where: { $0.id == commandID })
        {
            cmd.activationKey = shortcut.activationKey
            cmd.modifierFlags = NSEvent.ModifierFlags(rawValue: shortcut.modifierFlagsRaw)
        }
    }

    func loadedContext(for extensionID: UUID, spaceID: UUID, isPrivate: Bool = false) -> WKWebExtensionContext? {
        let key = controllerKey(spaceID: spaceID, isPrivate: isPrivate)
        return contextsBySpaceAndID[key]?[extensionID]
    }

    func openOptionsPage(for record: WebExtensionRecord, isPrivate: Bool = false) async {
        _ = controller(for: record.spaceID, isPrivate: isPrivate)
        await syncExtensions(for: record.spaceID, isPrivate: isPrivate)
        guard let context = loadedContext(for: record.id, spaceID: record.spaceID, isPrivate: isPrivate) else {
            ToastManager.shared.show(L10n.string("Extension is not loaded."))
            return
        }
        presentOptionsWindow(for: context, title: "\(record.name) — Options")
    }

    func registerToolbarAnchorView(_ view: NSView, spaceID: UUID, isPrivate: Bool) {
        let key = controllerKey(spaceID: spaceID, isPrivate: isPrivate)
        toolbarAnchorsByKey[key] = WeakNSViewBox(view)
    }

    private func toolbarAnchorView(for spaceID: UUID, isPrivate: Bool) -> NSView? {
        let key = controllerKey(spaceID: spaceID, isPrivate: isPrivate)
        if let view = toolbarAnchorsByKey[key]?.view, view.window != nil {
            return view
        }
        return nil
    }

    /// Terminates only a GUI extension `WKWebView` (popup or options window) so its WebContent/GPU
    /// rendering process exits immediately when closed, without unloading the extension's background
    /// service worker or content scripts.
    static func teardownGUIWebView(_ webView: WKWebView?) {
        guard let webView else { return }
        let isClosedSelector = NSSelectorFromString("_isClosed")
        var alreadyClosed = false
        if let method = class_getInstanceMethod(type(of: webView), isClosedSelector) {
            typealias GetterFn = @convention(c) (AnyObject, Selector) -> Bool
            alreadyClosed = unsafeBitCast(method_getImplementation(method), to: GetterFn.self)(webView, isClosedSelector)
        }
        if !alreadyClosed {
            webView.stopLoading()
            webView.setAllMediaPlaybackSuspended(true, completionHandler: nil)
            webView.closeAllMediaPresentations(completionHandler: nil)
        }
        webView.navigationDelegate = nil
        webView.uiDelegate = nil
        webView.removeFromSuperview()

        guard !alreadyClosed else { return }
        let closeSelector = NSSelectorFromString("_close")
        if let method = class_getInstanceMethod(type(of: webView), closeSelector) {
            typealias CloseFn = @convention(c) (AnyObject, Selector) -> Void
            let close = unsafeBitCast(method_getImplementation(method), to: CloseFn.self)
            close(webView, closeSelector)
        }
    }

    private func showNativeActionPopup(
        _ action: WKWebExtension.Action,
        popover: NSPopover,
        relativeTo anchor: NSView
    ) {
        if let activePopupCloseObserver {
            NotificationCenter.default.removeObserver(activePopupCloseObserver)
            self.activePopupCloseObserver = nil
        }

        popover.behavior = .transient
        action.popupWebView?.isInspectable = SettingsStore.shared.webInspectorEnabled
        activePopupPopover = popover
        activePopupAction = action

        activePopupCloseObserver = NotificationCenter.default.addObserver(
            forName: NSPopover.didCloseNotification,
            object: popover,
            queue: .main
        ) { [weak self, weak action, weak popover] _ in
            Task { @MainActor [weak self, weak action, weak popover] in
                // WebKit owns and reuses action.popupWebView across opens; let closePopup() manage
                // unloading instead of force-closing it via teardownGUIWebView.
                action?.closePopup()
                if let self, self.activePopupPopover === popover || self.activePopupPopover == nil {
                    if let token = self.activePopupCloseObserver {
                        NotificationCenter.default.removeObserver(token)
                        self.activePopupCloseObserver = nil
                    }
                    self.activePopupPopover = nil
                    self.activePopupAction = nil
                }
            }
        }

        popover.show(relativeTo: anchor.bounds, of: anchor, preferredEdge: .maxY)
    }

    private func closeActivePopups() {
        if let token = activePopupCloseObserver {
            NotificationCenter.default.removeObserver(token)
            activePopupCloseObserver = nil
        }
        if let action = activePopupAction {
            activePopupPopover?.performClose(nil)
            action.closePopup()
        } else {
            activePopupPopover?.performClose(nil)
        }
        activePopupPopover = nil
        activePopupAction = nil

        if let token = fallbackPopupCloseObserver {
            NotificationCenter.default.removeObserver(token)
            fallbackPopupCloseObserver = nil
        }
        if let fallback = fallbackPopupPopover {
            (fallback.contentViewController as? ExtensionAutoSizingPopupViewController)?.teardown()
            fallback.performClose(nil)
            fallback.contentViewController = nil
        }
        fallbackPopupPopover = nil

        if let panel = activePopupWindow {
            teardownTrackedWindow(panel)
            panel.close()
        }
        activePopupWindow = nil
    }

    private func teardownTrackedWindow(_ window: NSWindow) {
        let id = ObjectIdentifier(window)
        if let token = windowCloseObservers.removeValue(forKey: id) {
            NotificationCenter.default.removeObserver(token)
        }
        Self.teardownGUIWebView(window.contentView as? WKWebView)
        window.contentView = nil
    }

    private func observeWindowClose(_ window: NSWindow, optionsKey: String?) {
        let id = ObjectIdentifier(window)
        if let existing = windowCloseObservers.removeValue(forKey: id) {
            NotificationCenter.default.removeObserver(existing)
        }
        windowCloseObservers[id] = NotificationCenter.default.addObserver(
            forName: NSWindow.willCloseNotification,
            object: window,
            queue: .main
        ) { [weak self, weak window] _ in
            Task { @MainActor [weak self, weak window] in
                guard let self, let window else { return }
                self.teardownTrackedWindow(window)
                if self.activePopupWindow === window {
                    self.activePopupWindow = nil
                }
                if let optionsKey, self.activeOptionsWindows[optionsKey] === window {
                    self.activeOptionsWindows.removeValue(forKey: optionsKey)
                }
            }
        }
    }

    func openPopup(
        for record: WebExtensionRecord,
        isPrivate: Bool = false,
        relativeTo anchorView: NSView? = nil
    ) async {
        _ = controller(for: record.spaceID, isPrivate: isPrivate)
        await syncExtensions(for: record.spaceID, isPrivate: isPrivate)
        guard let context = loadedContext(for: record.id, spaceID: record.spaceID, isPrivate: isPrivate) else {
            ToastManager.shared.show(L10n.string("Extension is not loaded."))
            return
        }

        closeActivePopups()

        let key = controllerKey(spaceID: record.spaceID, isPrivate: isPrivate)
        let activeTab = windowsByKey[key]?.activeTabRef
        let effectiveAnchor: NSView? = {
            if let anchorView, anchorView.window != nil { return anchorView }
            return toolbarAnchorView(for: record.spaceID, isPrivate: isPrivate)
        }()

        // Primary path: Apple WebKit's native WKWebExtension.Action.popupPopover —
        // auto-sizes to intrinsic HTML/CSS dimensions and anchors beneath the toolbar icon like Chrome/Safari.
        if let anchor = effectiveAnchor,
           let action = context.action(for: activeTab) ?? context.action(for: nil),
           action.presentsPopup,
           let popover = action.popupPopover
        {
            showNativeActionPopup(action, popover: popover, relativeTo: anchor)
            return
        }

        if let popupURL = resolvePopupURL(for: record, context: context),
           let ctxConfig = context.webViewConfiguration
        {
            if let anchor = effectiveAnchor {
                presentAnchoredPopupPopover(
                    url: popupURL,
                    configuration: ctxConfig,
                    relativeTo: anchor
                )
            } else {
                presentExtensionWindow(
                    url: popupURL,
                    configuration: ctxConfig,
                    title: record.name,
                    size: NSSize(width: 400, height: 520),
                    isPopup: true,
                    key: "popup-\(record.id.uuidString)"
                )
            }
            return
        }

        if context.optionsPageURL != nil {
            presentOptionsWindow(for: context, title: "\(record.name) — Options")
        } else {
            context.performAction(for: activeTab)
        }
    }

    private func presentAnchoredPopupPopover(
        url: URL,
        configuration: WKWebViewConfiguration,
        relativeTo anchorView: NSView
    ) {
        let vc = ExtensionAutoSizingPopupViewController(
            url: url,
            configuration: configuration,
            initialSize: NSSize(width: 360, height: 480)
        )
        let popover = NSPopover()
        popover.behavior = .transient
        popover.contentViewController = vc
        popover.contentSize = vc.preferredContentSize
        vc.onPreferredSizeChanged = { [weak popover] newSize in
            popover?.contentSize = newSize
        }
        fallbackPopupPopover = popover
        fallbackPopupCloseObserver = NotificationCenter.default.addObserver(
            forName: NSPopover.didCloseNotification,
            object: popover,
            queue: .main
        ) { [weak self, weak popover, weak vc] _ in
            Task { @MainActor [weak self, weak popover, weak vc] in
                vc?.teardown()
                popover?.contentViewController = nil
                if let self, self.fallbackPopupPopover === popover || self.fallbackPopupPopover == nil {
                    if let token = self.fallbackPopupCloseObserver {
                        NotificationCenter.default.removeObserver(token)
                        self.fallbackPopupCloseObserver = nil
                    }
                    self.fallbackPopupPopover = nil
                }
            }
        }
        popover.show(relativeTo: anchorView.bounds, of: anchorView, preferredEdge: .maxY)
    }

    private func resolvePopupURL(for record: WebExtensionRecord, context: WKWebExtensionContext) -> URL? {
        if let webViewURL = context.action(for: nil)?.popupWebView?.url {
            return webViewURL
        }
        let manifestURL = store.resourceDirectory(for: record).appendingPathComponent("manifest.json")
        if let data = try? WebExtensionStore.readJSONDataStrippingBOM(from: manifestURL),
           let json = try? JSONSerialization.jsonObject(with: data) as? [String: Any]
        {
            let actionDict = (json["action"] as? [String: Any])
                ?? (json["browser_action"] as? [String: Any])
                ?? (json["page_action"] as? [String: Any])
            let sidePanelPath = (json["side_panel"] as? [String: Any])?["default_path"] as? String
            let sidebarPanelPath = (json["sidebar_action"] as? [String: Any])?["default_panel"] as? String

            let rawPath = (actionDict?["default_popup"] as? String)
                ?? sidePanelPath
                ?? sidebarPanelPath
            if let rawPath, !rawPath.isEmpty {
                let cleaned = rawPath.hasPrefix("/") ? String(rawPath.dropFirst()) : rawPath
                return URL(string: cleaned, relativeTo: context.baseURL)?.absoluteURL
                    ?? context.baseURL.appendingPathComponent(cleaned)
            }
        }
        return nil
    }

    private func presentOptionsWindow(for context: WKWebExtensionContext, title: String) {
        guard let optionsURL = context.optionsPageURL,
              let ctxConfig = context.webViewConfiguration
        else {
            ToastManager.shared.show(L10n.string("This extension has no options page."))
            return
        }
        presentExtensionWindow(
            url: optionsURL,
            configuration: ctxConfig,
            title: title,
            size: NSSize(width: 920, height: 680),
            isPopup: false,
            key: "options-\(context.uniqueIdentifier)"
        )
    }

    private func presentExtensionWindow(
        url: URL,
        configuration: WKWebViewConfiguration,
        title: String,
        size: NSSize,
        isPopup: Bool,
        key: String
    ) {
        let webView = WKWebView(frame: NSRect(origin: .zero, size: size), configuration: configuration)
        webView.isInspectable = SettingsStore.shared.webInspectorEnabled
        webView.load(URLRequest(url: url))

        if isPopup {
            if let oldPanel = activePopupWindow {
                teardownTrackedWindow(oldPanel)
                oldPanel.close()
            }
            let panel = NSPanel(
                contentRect: NSRect(origin: .zero, size: size),
                styleMask: [.titled, .closable, .resizable],
                backing: .buffered,
                defer: false
            )
            panel.title = title
            panel.isReleasedWhenClosed = false
            panel.isExcludedFromWindowsMenu = true
            panel.contentView = webView
            observeWindowClose(panel, optionsKey: nil)
            panel.center()
            panel.makeKeyAndOrderFront(nil)
            NSApp.activate(ignoringOtherApps: true)
            activePopupWindow = panel
        } else {
            if let existing = activeOptionsWindows[key] {
                Self.teardownGUIWebView(existing.contentView as? WKWebView)
                existing.contentView = webView
                observeWindowClose(existing, optionsKey: key)
                existing.makeKeyAndOrderFront(nil)
                NSApp.activate(ignoringOtherApps: true)
                return
            }
            let window = NSWindow(
                contentRect: NSRect(origin: .zero, size: size),
                styleMask: [.titled, .closable, .miniaturizable, .resizable],
                backing: .buffered,
                defer: false
            )
            window.title = title
            window.isReleasedWhenClosed = false
            window.isExcludedFromWindowsMenu = true
            window.contentView = webView
            observeWindowClose(window, optionsKey: key)
            window.center()
            window.makeKeyAndOrderFront(nil)
            NSApp.activate(ignoringOtherApps: true)
            activeOptionsWindows[key] = window
        }
    }

    private func confirmRuntimePermission(
        extensionName: String,
        detail: String
    ) -> Bool {
        let alert = NSAlert()
        alert.alertStyle = .informational
        alert.messageText = L10n.format("Allow \"%@\" additional access?", extensionName)
        alert.informativeText = detail
        alert.addButton(withTitle: L10n.string("Allow"))
        alert.addButton(withTitle: L10n.string("Deny"))
        return alert.runModal() == .alertFirstButtonReturn
    }

    // MARK: - WKWebExtensionControllerDelegate

    func webExtensionController(
        _ controller: WKWebExtensionController,
        openWindowsFor extensionContext: WKWebExtensionContext
    ) -> [any WKWebExtensionWindow] {
        guard let key = controllersByKey.first(where: { $0.value === controller })?.key,
              let window = windowsByKey[key]
        else { return [] }
        return [window]
    }

    func webExtensionController(
        _ controller: WKWebExtensionController,
        focusedWindowFor extensionContext: WKWebExtensionContext
    ) -> (any WKWebExtensionWindow)? {
        guard let key = controllersByKey.first(where: { $0.value === controller })?.key else {
            return nil
        }
        return windowsByKey[key]
    }

    func webExtensionController(
        _ controller: WKWebExtensionController,
        presentActionPopup action: WKWebExtension.Action,
        for context: WKWebExtensionContext,
        completionHandler: @escaping ((any Error)?) -> Void
    ) {
        guard let key = controllersByKey.first(where: { $0.value === controller })?.key,
              let anchor = toolbarAnchorsByKey[key]?.view,
              anchor.window != nil,
              action.presentsPopup,
              let popover = action.popupPopover
        else {
            completionHandler(nil)
            return
        }
        closeActivePopups()
        showNativeActionPopup(action, popover: popover, relativeTo: anchor)
        completionHandler(nil)
    }

    func webExtensionController(
        _ controller: WKWebExtensionController,
        openOptionsPageFor extensionContext: WKWebExtensionContext,
        completionHandler: @escaping ((any Error)?) -> Void
    ) {
        if extensionContext.optionsPageURL != nil {
            let name = extensionContext.webExtension.displayName ?? "Extension"
            presentOptionsWindow(for: extensionContext, title: "\(name) — Options")
            completionHandler(nil)
        } else {
            completionHandler(WebExtensionError.manifestNotFound)
        }
    }

    func webExtensionController(
        _ controller: WKWebExtensionController,
        openNewWindowUsing configuration: WKWebExtension.WindowConfiguration,
        for extensionContext: WKWebExtensionContext,
        completionHandler: @escaping ((any WKWebExtensionWindow)?, (any Error)?) -> Void
    ) {
        let targetURL = configuration.tabURLs.first
        if let url = targetURL {
            if url.scheme?.lowercased() == "webkit-extension",
               let ctxConfig = extensionContext.webViewConfiguration
            {
                let size = configuration.frame.size.width >= 200 && configuration.frame.size.height >= 200
                    ? configuration.frame.size
                    : NSSize(width: 420, height: 600)
                let title = extensionContext.webExtension.displayName ?? "Extension"
                presentExtensionWindow(
                    url: url,
                    configuration: ctxConfig,
                    title: title,
                    size: size,
                    isPopup: configuration.windowType == .popup,
                    key: "ext-win-\(extensionContext.uniqueIdentifier)-\(url.lastPathComponent)"
                )
            } else {
                NotificationCenter.default.post(name: .openURL, object: nil, userInfo: ["url": url])
            }
        }
        let key = controllersByKey.first(where: { $0.value === controller })?.key
        completionHandler(key.flatMap { windowsByKey[$0] }, nil)
    }

    func webExtensionController(
        _ controller: WKWebExtensionController,
        openNewTabUsing configuration: WKWebExtension.TabConfiguration,
        for extensionContext: WKWebExtensionContext,
        completionHandler: @escaping ((any WKWebExtensionTab)?, (any Error)?) -> Void
    ) {
        guard let url = configuration.url else {
            completionHandler(nil, nil)
            return
        }
        if url.scheme?.lowercased() == "webkit-extension",
           let ctxConfig = extensionContext.webViewConfiguration
        {
            let name = extensionContext.webExtension.displayName ?? "Extension"
            presentExtensionWindow(
                url: url,
                configuration: ctxConfig,
                title: name,
                size: NSSize(width: 820, height: 640),
                isPopup: false,
                key: "ext-tab-\(extensionContext.uniqueIdentifier)-\(url.lastPathComponent)"
            )
            completionHandler(nil, nil)
            return
        }
        if let key = controllersByKey.first(where: { $0.value === controller })?.key,
           let window = windowsByKey[key],
           let newTabID = WindowServicesHost.openTabForWebExtension(
               url: url,
               spaceID: window.spaceID,
               isPrivate: window.isPrivate,
               activate: configuration.shouldBeActive
           ),
           let registered = window.tabList.first(where: { $0.tabID == newTabID })
        {
            completionHandler(registered, nil)
            return
        }
        NotificationCenter.default.post(name: .openURL, object: nil, userInfo: ["url": url])
        completionHandler(nil, nil)
    }

    func webExtensionController(
        _ controller: WKWebExtensionController,
        sendMessage message: Any,
        toApplicationWithIdentifier applicationIdentifier: String?,
        for extensionContext: WKWebExtensionContext,
        replyHandler: @escaping (Any?, (any Error)?) -> Void
    ) {
        guard let (key, record) = resolveRecord(for: extensionContext, in: controller) else {
            replyHandler(nil, NativeMessagingError.extensionNotAllowed(applicationIdentifier ?? ""))
            return
        }
        let originalID = store.resolvedOriginalExtensionID(for: record)
        NativeMessagingBridgeManager.shared.sendOneShotMessage(
            message,
            toHost: applicationIdentifier,
            record: record,
            originalExtensionID: originalID,
            controllerKey: key,
            replyHandler: replyHandler
        )
    }

    func webExtensionController(
        _ controller: WKWebExtensionController,
        connectUsing messagePort: WKWebExtension.MessagePort,
        for extensionContext: WKWebExtensionContext,
        completionHandler: @escaping ((any Error)?) -> Void
    ) {
        guard let (key, record) = resolveRecord(for: extensionContext, in: controller) else {
            completionHandler(NativeMessagingError.extensionNotAllowed(messagePort.applicationIdentifier ?? ""))
            return
        }
        let originalID = store.resolvedOriginalExtensionID(for: record)
        NativeMessagingBridgeManager.shared.connect(
            port: messagePort,
            record: record,
            originalExtensionID: originalID,
            controllerKey: key,
            completionHandler: completionHandler
        )
    }

    private func resolveRecord(
        for extensionContext: WKWebExtensionContext,
        in controller: WKWebExtensionController
    ) -> (controllerKey: String, record: WebExtensionRecord)? {
        guard let key = controllersByKey.first(where: { $0.value === controller })?.key,
              let window = windowsByKey[key],
              let extUUID = UUID(uuidString: extensionContext.uniqueIdentifier),
              let record = store.extensions(for: window.spaceID).first(where: { $0.id == extUUID })
        else {
            return nil
        }
        return (key, record)
    }

    func webExtensionController(
        _ controller: WKWebExtensionController,
        promptForPermissions permissions: Set<WKWebExtension.Permission>,
        in tab: (any WKWebExtensionTab)?,
        for extensionContext: WKWebExtensionContext,
        completionHandler: @escaping (Set<WKWebExtension.Permission>, Date?) -> Void
    ) {
        let name = extensionContext.webExtension.displayName ?? "Extension"
        let list = permissions.map(\.rawValue).sorted().joined(separator: ", ")
        let allowed = confirmRuntimePermission(extensionName: name, detail: list)
        completionHandler(allowed ? permissions : [], nil)
    }

    func webExtensionController(
        _ controller: WKWebExtensionController,
        promptForPermissionMatchPatterns matchPatterns: Set<WKWebExtension.MatchPattern>,
        in tab: (any WKWebExtensionTab)?,
        for extensionContext: WKWebExtensionContext,
        completionHandler: @escaping (Set<WKWebExtension.MatchPattern>, Date?) -> Void
    ) {
        let name = extensionContext.webExtension.displayName ?? "Extension"
        let list = matchPatterns.map(\.string).sorted().prefix(5).joined(separator: ", ")
        let allowed = confirmRuntimePermission(extensionName: name, detail: list)
        completionHandler(allowed ? matchPatterns : [], nil)
    }

    func webExtensionController(
        _ controller: WKWebExtensionController,
        promptForPermissionToAccess urls: Set<URL>,
        in tab: (any WKWebExtensionTab)?,
        for extensionContext: WKWebExtensionContext,
        completionHandler: @escaping (Set<URL>, Date?) -> Void
    ) {
        let name = extensionContext.webExtension.displayName ?? "Extension"
        let list = urls.map(\.absoluteString).sorted().prefix(5).joined(separator: ", ")
        let allowed = confirmRuntimePermission(extensionName: name, detail: list)
        completionHandler(allowed ? urls : [], nil)
    }
}

/// Hosts an extension popup `WKWebView` inside an anchored `NSPopover` and automatically fits
/// the popover frame to the page's measured DOM bounds (matching Chrome's 240–800 × 120–600 clamp).
@available(macOS 15.4, *)
@MainActor
private final class ExtensionAutoSizingPopupViewController: NSViewController, WKNavigationDelegate {
    private let initialURL: URL
    private let webConfiguration: WKWebViewConfiguration
    private var webView: WKWebView?
    var onPreferredSizeChanged: ((NSSize) -> Void)?

    init(url: URL, configuration: WKWebViewConfiguration, initialSize: NSSize) {
        self.initialURL = url
        self.webConfiguration = configuration
        super.init(nibName: nil, bundle: nil)
        self.preferredContentSize = initialSize
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) {
        fatalError("init(coder:) has not been implemented")
    }

    override func loadView() {
        let wv = WKWebView(frame: NSRect(origin: .zero, size: preferredContentSize), configuration: webConfiguration)
        wv.isInspectable = SettingsStore.shared.webInspectorEnabled
        wv.navigationDelegate = self
        self.webView = wv
        self.view = wv
        wv.load(URLRequest(url: initialURL))
    }

    override func viewDidDisappear() {
        super.viewDidDisappear()
        teardown()
    }

    func teardown() {
        WebExtensionManager.teardownGUIWebView(webView)
        webView = nil
    }

    func webView(_ webView: WKWebView, didFinish navigation: WKNavigation!) {
        measureAndResize(webView)
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.18) { [weak self, weak webView] in
            guard let self, let webView else { return }
            self.measureAndResize(webView)
        }
    }

    private func measureAndResize(_ webView: WKWebView) {
        let js = """
        (function() {
            var docEl = document.documentElement;
            var body = document.body;
            if (!body) return null;
            var bodyRect = body.getBoundingClientRect();
            var w = Math.ceil(Math.max(bodyRect.width || 0, body.scrollWidth || 0));
            var h = Math.ceil(Math.max(bodyRect.height || 0, body.scrollHeight || 0, docEl ? docEl.scrollHeight : 0));
            return { w: w, h: h };
        })();
        """
        webView.evaluateJavaScript(js) { [weak self] result, _ in
            guard let self,
                  let dict = result as? [String: Any],
                  let w = (dict["w"] as? NSNumber)?.doubleValue,
                  let h = (dict["h"] as? NSNumber)?.doubleValue,
                  w >= 120, h >= 80
            else { return }
            let clamped = NSSize(
                width: min(max(w, 240), 800),
                height: min(max(h, 120), 600)
            )
            if abs(self.preferredContentSize.width - clamped.width) > 2
                || abs(self.preferredContentSize.height - clamped.height) > 2
            {
                self.preferredContentSize = clamped
                self.onPreferredSizeChanged?(clamped)
            }
        }
    }
}
