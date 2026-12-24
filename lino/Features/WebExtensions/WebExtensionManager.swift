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
}

@available(macOS 15.4, *)
@MainActor
final class LinoExtensionWindow: NSObject, WKWebExtensionWindow {
    let spaceID: UUID
    let isPrivate: Bool
    var tabList: [LinoExtensionTab] = []
    weak var activeTabRef: LinoExtensionTab?

    init(spaceID: UUID, isPrivate: Bool) {
        self.spaceID = spaceID
        self.isPrivate = isPrivate
        super.init()
    }

    func tabs(for context: WKWebExtensionContext) -> [any WKWebExtensionTab] {
        tabList.filter { $0.webView != nil }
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
final class WebExtensionManager: NSObject, WKWebExtensionControllerDelegate {
    struct CommandInfo: Identifiable, Equatable {
        let id: String
        let title: String
        let shortcut: WebExtensionCommandShortcut
    }

    static let shared = WebExtensionManager()

    private let store: WebExtensionStore
    private var controllersByKey: [String: WKWebExtensionController] = [:]
    private var contextsBySpaceAndID: [String: [UUID: WKWebExtensionContext]] = [:]
    private var windowsByKey: [String: LinoExtensionWindow] = [:]
    private var activePopupWindow: NSWindow?
    private var activeOptionsWindows: [String: NSWindow] = [:]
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
        installKeyMonitor()
    }

    deinit {
        if let observer {
            NotificationCenter.default.removeObserver(observer)
        }
        if let keyMonitor {
            NSEvent.removeMonitor(keyMonitor)
        }
    }

    private func installKeyMonitor() {
        keyMonitor = NSEvent.addLocalMonitorForEvents(matching: [.keyDown]) { [weak self] event in
            guard let self else { return event }
            return MainActor.assumeIsolated {
                guard !self.isRecordingShortcut else { return event }
                let relevantMods = event.modifierFlags.intersection([.command, .option, .control, .shift])
                guard !relevantMods.isEmpty else { return event }
                for (_, contexts) in self.contextsBySpaceAndID {
                    for (_, context) in contexts {
                        if context.performCommand(for: event) {
                            return nil
                        }
                    }
                }
                return event
            }
        }
    }

    private func controllerKey(spaceID: UUID, isPrivate: Bool) -> String {
        "\(spaceID.uuidString):\(isPrivate ? "private" : "persistent")"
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

        controller.didOpenTab(extTab)
        controller.didActivateTab(extTab, previousActiveTab: previous)
        controller.didFocusWindow(window)
    }

    func activateTab(tabID: UUID, spaceID: UUID, isPrivate: Bool) {
        let key = controllerKey(spaceID: spaceID, isPrivate: isPrivate)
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
                try? controller.unload(context)
                loadedMap.removeValue(forKey: extID)
            }

            // Load newly enabled extensions
            for record in enabledRecords where loadedMap[record.id] == nil {
                let resourceDir = store.resourceDirectory(for: record)
                do {
                    let webExtension = try await WKWebExtension(resourceBaseURL: resourceDir)
                    let context = WKWebExtensionContext(for: webExtension)
                    context.uniqueIdentifier = record.id.uuidString
                    context.hasAccessToPrivateData = target.isPrivate || record.isAllowedInPrivateBrowsing

                    // User explicitly enabled this extension in Settings; grant its declared permissions & host patterns
                    // (including optional_host_permissions so custom AI API endpoints like Qwen/Bailian/OpenAI work).
                    for permission in webExtension.requestedPermissions {
                        context.setPermissionStatus(.grantedExplicitly, for: permission)
                    }
                    for pattern in webExtension.allRequestedMatchPatterns {
                        context.setPermissionStatus(.grantedExplicitly, for: pattern)
                    }
                    for pattern in webExtension.optionalPermissionMatchPatterns {
                        context.setPermissionStatus(.grantedExplicitly, for: pattern)
                    }

                    try controller.load(context)
                    applySavedShortcuts(from: record, to: context)
                    loadedMap[record.id] = context
                } catch {
                    logger.error("Failed to load WebExtension \(record.name, privacy: .public): \(error.localizedDescription, privacy: .public)")
                }
            }

            // Also refresh shortcuts and private-data access on already-loaded contexts
            for record in enabledRecords {
                if let existingContext = loadedMap[record.id] {
                    existingContext.hasAccessToPrivateData = target.isPrivate || record.isAllowedInPrivateBrowsing
                    applySavedShortcuts(from: record, to: existingContext)
                }
            }

            contextsBySpaceAndID[key] = loadedMap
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
            ToastManager.shared.show("Extension is not loaded.")
            return
        }
        presentOptionsWindow(for: context, title: "\(record.name) — Options")
    }

    func openPopup(
        for record: WebExtensionRecord,
        isPrivate: Bool = false,
        relativeTo anchorView: NSView? = nil
    ) async {
        _ = controller(for: record.spaceID, isPrivate: isPrivate)
        await syncExtensions(for: record.spaceID, isPrivate: isPrivate)
        guard let context = loadedContext(for: record.id, spaceID: record.spaceID, isPrivate: isPrivate) else {
            ToastManager.shared.show("Extension is not loaded.")
            return
        }

        if let anchorView,
           let action = context.action(for: nil),
           action.presentsPopup,
           let popover = action.popupPopover
        {
            popover.show(relativeTo: anchorView.bounds, of: anchorView, preferredEdge: .maxY)
            return
        }

        if let popupURL = resolvePopupURL(for: record, context: context),
           let ctxConfig = context.webViewConfiguration
        {
            presentExtensionWindow(
                url: popupURL,
                configuration: ctxConfig,
                title: record.name,
                size: NSSize(width: 420, height: 560),
                isPopup: true,
                key: "popup-\(record.id.uuidString)"
            )
            return
        }

        // Fallback: open options page if no popup is defined, otherwise perform default action
        if context.optionsPageURL != nil {
            presentOptionsWindow(for: context, title: "\(record.name) — Options")
        } else {
            context.performAction(for: nil)
        }
    }

    private func resolvePopupURL(for record: WebExtensionRecord, context: WKWebExtensionContext) -> URL? {
        if let webViewURL = context.action(for: nil)?.popupWebView?.url {
            return webViewURL
        }
        let manifestURL = store.resourceDirectory(for: record).appendingPathComponent("manifest.json")
        if let data = try? Data(contentsOf: manifestURL),
           let json = try? JSONSerialization.jsonObject(with: data) as? [String: Any]
        {
            let actionDict = (json["action"] as? [String: Any])
                ?? (json["browser_action"] as? [String: Any])
                ?? (json["page_action"] as? [String: Any])
            if let defaultPopup = actionDict?["default_popup"] as? String, !defaultPopup.isEmpty {
                let cleaned = defaultPopup.hasPrefix("/") ? String(defaultPopup.dropFirst()) : defaultPopup
                return context.baseURL.appendingPathComponent(cleaned)
            }
        }
        return nil
    }

    private func presentOptionsWindow(for context: WKWebExtensionContext, title: String) {
        guard let optionsURL = context.optionsPageURL,
              let ctxConfig = context.webViewConfiguration
        else {
            ToastManager.shared.show("This extension has no options page.")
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
            activePopupWindow?.close()
            let panel = NSPanel(
                contentRect: NSRect(origin: .zero, size: size),
                styleMask: [.titled, .closable, .resizable],
                backing: .buffered,
                defer: false
            )
            panel.title = title
            panel.isReleasedWhenClosed = false
            panel.contentView = webView
            panel.center()
            panel.makeKeyAndOrderFront(nil)
            NSApp.activate(ignoringOtherApps: true)
            activePopupWindow = panel
        } else {
            if let existing = activeOptionsWindows[key] {
                existing.contentView = webView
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
            window.contentView = webView
            window.center()
            window.makeKeyAndOrderFront(nil)
            NSApp.activate(ignoringOtherApps: true)
            activeOptionsWindows[key] = window
        }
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
        openNewTabUsing configuration: WKWebExtension.TabConfiguration,
        for extensionContext: WKWebExtensionContext,
        completionHandler: @escaping ((any WKWebExtensionTab)?, (any Error)?) -> Void
    ) {
        if let url = configuration.url {
            NotificationCenter.default.post(name: .openURL, object: nil, userInfo: ["url": url])
        }
        completionHandler(nil, nil)
    }

    func webExtensionController(
        _ controller: WKWebExtensionController,
        promptForPermissions permissions: Set<WKWebExtension.Permission>,
        in tab: (any WKWebExtensionTab)?,
        for extensionContext: WKWebExtensionContext,
        completionHandler: @escaping (Set<WKWebExtension.Permission>, Date?) -> Void
    ) {
        completionHandler(permissions, nil)
    }

    func webExtensionController(
        _ controller: WKWebExtensionController,
        promptForPermissionMatchPatterns matchPatterns: Set<WKWebExtension.MatchPattern>,
        in tab: (any WKWebExtensionTab)?,
        for extensionContext: WKWebExtensionContext,
        completionHandler: @escaping (Set<WKWebExtension.MatchPattern>, Date?) -> Void
    ) {
        completionHandler(matchPatterns, nil)
    }

    func webExtensionController(
        _ controller: WKWebExtensionController,
        promptForPermissionToAccess urls: Set<URL>,
        in tab: (any WKWebExtensionTab)?,
        for extensionContext: WKWebExtensionContext,
        completionHandler: @escaping (Set<URL>, Date?) -> Void
    ) {
        completionHandler(urls, nil)
    }
}
