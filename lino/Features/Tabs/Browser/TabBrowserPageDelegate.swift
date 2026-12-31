import AppKit
import SwiftUI
import WebKit

final class TabBrowserPageDelegate: BrowserPageDelegate {
    weak var tab: Tab?
    weak var mediaController: MediaController?
    weak var passwordCoordinator: PasswordAutofillCoordinator?

    private var historyUpdateWorkItem: DispatchWorkItem?
    private var lastRecordedHistoryKey: String?
    private var lastRecordedHistoryURL: String?
    private var lastRecordedHistoryHost: String?
    private var lastRecordedHistoryTitle: String?
    private var lastProcessTerminationAt: Date?
    private var rapidProcessTerminationCount: Int = 0
    static let rapidTerminationWindowSeconds: TimeInterval = 15
    private var userscriptDetectionTask: Task<Void, Never>?
    private var activeUserscriptDetectedURL: URL?
    private var activeUserscriptPageURL: URL?

    func browserPage(
        _ page: BrowserPage,
        decidePolicyFor navigationAction: BrowserNavigationAction
    ) -> BrowserNavigationActionDisposition {
        guard navigationAction.modifierFlags.contains(.command),
              navigationAction.request.url != nil
        else {
            return .allow
        }

        return .openInNewTab
    }

    func browserPage(_ page: BrowserPage, didUpdateUserscriptMenuCommands commands: [UserscriptMenuCommand]) {
        guard let tab else { return }
        if Thread.isMainThread {
            if tab.userscriptMenuCommands != commands {
                tab.userscriptMenuCommands = commands
            }
        } else {
            DispatchQueue.main.async { [weak tab] in
                guard let tab, tab.userscriptMenuCommands != commands else { return }
                tab.userscriptMenuCommands = commands
            }
        }
    }

    func browserPage(_ page: BrowserPage, didDetectUserscriptURL url: URL, isExplicitUserAction: Bool) {
        Task { @MainActor [weak self] in
            self?.handleDetectedUserscriptURL(url, isExplicitUserAction: isExplicitUserAction)
        }
    }

    @MainActor
    private func clearPendingUserscriptDetection(for tab: Tab) {
        userscriptDetectionTask?.cancel()
        userscriptDetectionTask = nil
        activeUserscriptDetectedURL = nil
        activeUserscriptPageURL = nil
        if tab.pendingUserscriptInstall != nil {
            tab.pendingUserscriptInstall = nil
        }
        if tab.isUserscriptInstallPopoverPresented {
            tab.isUserscriptInstallPopoverPresented = false
        }
    }

    @MainActor
    private func handleDetectedUserscriptURL(_ url: URL, isExplicitUserAction: Bool) {
        guard let tab else { return }

        if tab.pendingUserscriptInstall?.detectedURL == url {
            if isExplicitUserAction {
                tab.isUserscriptInstallPopoverPresented = true
            }
            return
        }

        if activeUserscriptDetectedURL == url, userscriptDetectionTask != nil {
            return
        }

        userscriptDetectionTask?.cancel()
        activeUserscriptDetectedURL = url

        userscriptDetectionTask = Task { @MainActor [weak self, weak tab] in
            do {
                let draft = try await UserscriptStore.shared.prepareInstall(fromURL: url, fetchRequires: true)
                guard !Task.isCancelled,
                      let self,
                      let tab,
                      self.activeUserscriptDetectedURL == url
                else { return }

                guard UserscriptMetadataParser.hasUserScriptHeader(in: draft.source) else {
                    self.userscriptDetectionTask = nil
                    self.activeUserscriptDetectedURL = nil
                    return
                }

                let existing = UserscriptStore.shared.findExistingRecord(
                    matching: draft.metadata,
                    sourceURL: draft.sourceURL
                )
                let state = PendingUserscriptInstallState(
                    draft: draft,
                    sourceHost: url.host ?? tab.url.host ?? "",
                    detectedURL: url,
                    existingRecordID: existing?.id,
                    existingVersion: existing?.metadata.version
                )
                tab.pendingUserscriptInstall = state
                tab.isUserscriptInstallPopoverPresented = isExplicitUserAction || !state.isReinstall
                self.userscriptDetectionTask = nil
            } catch {
                guard !Task.isCancelled, let self, self.activeUserscriptDetectedURL == url else { return }
                self.userscriptDetectionTask = nil
                self.activeUserscriptDetectedURL = nil
                if isExplicitUserAction {
                    ToastManager.shared.show(
                        L10n.format("Failed to load userscript: %@", error.localizedDescription),
                        icon: .system("exclamationmark.triangle.fill")
                    )
                }
            }
        }
    }

    private func detectUserscriptOnFinishedPage(_ page: BrowserPage, url: URL) {
        if UserscriptAutoDetector.isUserscriptURL(url) {
            Task { @MainActor [weak self] in
                self?.handleDetectedUserscriptURL(url, isExplicitUserAction: true)
            }
            return
        }

        if let directURL = UserscriptAutoDetector.directUserscriptURL(forPageURL: url) {
            Task { @MainActor [weak self] in
                self?.activeUserscriptPageURL = url
                self?.handleDetectedUserscriptURL(directURL, isExplicitUserAction: false)
            }
            return
        }

        if UserscriptAutoDetector.greasyForkScriptInfo(for: url) != nil {
            let expectedURL = url
            page.evaluateJavaScript("document.querySelector('a.install-link')?.href || null") { [weak self] result, _ in
                let resolvedURL: URL? = {
                    if let href = result as? String,
                       let parsed = URL(string: href),
                       UserscriptAutoDetector.isUserscriptURL(parsed)
                    {
                        return parsed
                    }
                    return UserscriptAutoDetector.greasyForkFallbackInstallURL(for: expectedURL)
                }()
                guard let resolvedURL else { return }
                Task { @MainActor [weak self] in
                    guard let self, self.tab?.url == expectedURL else { return }
                    self.activeUserscriptPageURL = expectedURL
                    self.handleDetectedUserscriptURL(resolvedURL, isExplicitUserAction: false)
                }
            }
        }
    }

    func browserPage(_ page: BrowserPage, didRequestOpenInSplitView url: URL) {
        guard let tab,
              let tabManager = tab.tabManager
        else {
            return
        }
        MainActor.assumeIsolated {
            _ = tabManager.openURLInSplitView(
                url,
                alongside: tab,
                axis: .horizontal,
                historyManager: tab.historyManager,
                downloadManager: tab.downloadManager
            )
        }
    }

    func browserPage(_ page: BrowserPage, didRequestOpenInNewTab url: URL) {
        guard let tab,
              let tabManager = tab.tabManager,
              let historyManager = tab.historyManager
        else {
            return
        }

        MainActor.assumeIsolated {
            if tab.isAgentControlled {
                let shouldFocus = tabManager.activeTab?.id == tab.id && NSApp.isActive
                let opened = tabManager.openTabInContainer(
                    tab.container,
                    url: url,
                    historyManager: historyManager,
                    downloadManager: tab.downloadManager,
                    focusAfterOpening: shouldFocus,
                    loadSilently: !shouldFocus,
                    isAgentControlled: true
                )
                AgentSessionStore.shared.recordPopupTab(openerTabID: tab.id, popupTabID: opened.id)
                return
            }
            _ = tabManager.openTab(
                url: url,
                historyManager: historyManager,
                downloadManager: tab.downloadManager,
                isPrivate: tab.isPrivate
            )
        }
    }

    func browserPage(
        _ page: BrowserPage,
        didCreatePopupPage popupPage: BrowserPage,
        for navigationAction: BrowserNavigationAction
    ) -> Bool {
        guard let tab, let tabManager = tab.tabManager else {
            return false
        }

        return MainActor.assumeIsolated {
            let shouldFocus: Bool = {
                if tab.isAgentControlled {
                    return tabManager.activeTab?.id == tab.id && NSApp.isActive
                }
                return tabManager.activeTab == nil || tabManager.activeTab?.id == tab.id
            }()
            let popupTab = tabManager.openPopupTab(
                in: tab.container,
                url: navigationAction.request.url,
                page: popupPage,
                openerTab: tab,
                historyManager: tab.historyManager,
                downloadManager: tab.downloadManager,
                focusAfterOpening: shouldFocus,
                isPrivate: tab.isPrivate
            )
            if tab.isAgentControlled {
                popupTab.isAgentControlled = true
                AgentSessionStore.shared.recordPopupTab(openerTabID: tab.id, popupTabID: popupTab.id)
            }
            return true
        }
    }

    func browserPage(_ page: BrowserPage, didUpdateNavigation event: BrowserNavigationEvent) {
        guard let tab else { return }

        switch event.phase {
        case .started:
            tab.clearNavigationError()
            tab.maintainSnapShots()
            passwordCoordinator?.handleNavigationStarted(to: event.url)
            if event.url != activeUserscriptDetectedURL && event.url != activeUserscriptPageURL {
                MainActor.assumeIsolated {
                    clearPendingUserscriptDetection(for: tab)
                }
            }
            if tab.isLoading != event.isLoading {
                tab.isLoading = event.isLoading
            }
            tab.loadingProgress = event.progress
            tab.navigationState.update(
                isLoading: event.isLoading,
                canGoBack: page.canGoBack,
                canGoForward: page.canGoForward
            )
            if let url = event.url {
                tab.updateURL(url)
            }

        case .committed:
            tab.clearNavigationError()
            if tab.isAgentControlled {
                let tabID = tab.id
                MainActor.assumeIsolated {
                    AgentDialogBroker.shared.cancelPending(for: tabID)
                }
            }
            if tab.isLoading != event.isLoading {
                tab.isLoading = event.isLoading
            }
            tab.loadingProgress = event.progress
            tab.navigationState.update(
                isLoading: event.isLoading,
                canGoBack: tab.canGoBack,
                canGoForward: page.canGoForward
            )
            if let url = event.url {
                tab.updateURL(url)
                tab.applySavedZoomForCurrentURL()
                tab.setFavicon(allowNetworkFetch: false)
            }
            if let title = event.title, !title.isEmpty, tab.title != title {
                tab.title = title
                MainActor.assumeIsolated {
                    mediaController?.syncTitleForTab(tab.id, newTitle: title)
                }
            }

        case .stateUpdated:
            if tab.isLoading != event.isLoading {
                tab.isLoading = event.isLoading
            }
            if let url = event.url, !tab.hasNavigationError, tab.url != url {
                tab.updateURL(url)
            }
            tab.navigationState.update(
                isLoading: event.isLoading,
                canGoBack: tab.canGoBack,
                canGoForward: page.canGoForward
            )

        case .titleUpdated:
            if let title = event.title, !title.isEmpty, tab.title != title {
                tab.title = title
                MainActor.assumeIsolated {
                    mediaController?.syncTitleForTab(tab.id, newTitle: title)
                }
            }

        case .finished:
            if tab.isLoading != event.isLoading {
                tab.isLoading = event.isLoading
            }
            tab.loadingProgress = event.progress
            tab.navigationState.update(
                isLoading: event.isLoading,
                canGoBack: tab.canGoBack,
                canGoForward: page.canGoForward
            )
            if let title = event.title, !title.isEmpty, tab.title != title {
                tab.title = title
                MainActor.assumeIsolated {
                    mediaController?.syncTitleForTab(tab.id, newTitle: title)
                }
            }
            if let url = event.url {
                tab.updateURL(url)
                tab.setFavicon(allowNetworkFetch: true)
                recordFinishedHistoryIfNeeded(for: tab)
                tab.updateHeaderColor()
                detectUserscriptOnFinishedPage(page, url: url)
            }
            // Resync sidebar mouse shield after history/bfcache restores so a
            // leftover `lino-sb-shield` cannot keep eating dragenter.
            NotificationCenter.default.post(name: .tabDidFinishNavigation, object: tab)
        }
    }

    func browserPage(_ page: BrowserPage, didFailNavigationWith error: Error, failingURL: URL?) {
        tab?.setNavigationError(error, for: failingURL)
    }

    func browserPageWebContentProcessDidTerminate(_ page: BrowserPage) {
        guard let tab else { return }
        let handleTermination: @MainActor () -> Void = {
            self.handleWebContentProcessTermination(for: tab, now: Date())
        }
        if Thread.isMainThread {
            MainActor.assumeIsolated(handleTermination)
        } else {
            Task { @MainActor in
                handleTermination()
            }
        }
    }

    @MainActor
    func handleWebContentProcessTermination(for tab: Tab, now: Date = Date()) {
        let isVisible = (tab.tabManager?.visibleTabIDs.contains(tab.id) ?? false)
            || (tab.tabManager?.activeTab?.id == tab.id)
        guard isVisible else {
            rapidProcessTerminationCount = 0
            lastProcessTerminationAt = nil
            tab.destroyWebView(preserveInteractionState: true)
            return
        }

        if let last = lastProcessTerminationAt,
           now.timeIntervalSince(last) <= Self.rapidTerminationWindowSeconds
        {
            rapidProcessTerminationCount += 1
        } else {
            rapidProcessTerminationCount = 1
        }
        lastProcessTerminationAt = now

        // Break rapid OOM crash-reload loops (Safari/Chrome safeguard) instead of spinning forever.
        if rapidProcessTerminationCount >= 2 {
            let error = NSError(
                domain: WKError.errorDomain,
                code: WKError.webContentProcessTerminated.rawValue,
                userInfo: [
                    NSLocalizedDescriptionKey: L10n.string("This webpage was reloaded repeatedly because it ran out of memory.")
                ]
            )
            tab.setNavigationError(error, for: tab.currentPageURL ?? tab.url)
            return
        }

        tab.reload()
    }

    func browserPage(_ page: BrowserPage, didReceiveScriptMessage message: BrowserScriptMessage) {
        guard let tab else { return }

        switch message.name {
        case "listener":
            handleURLUpdateMessage(message.body, for: tab)
        case "linkHover":
            let hovered = (message.body as? String ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
            let nextHovered = hovered.isEmpty ? nil : hovered
            if tab.hoveredLinkURL != nextHovered {
                tab.hoveredLinkURL = nextHovered
            }
        case "mediaEvent":
            handleMediaEventMessage(message.body, for: tab)
        case "themeColor":
            handleThemeColorMessage(message.body, for: tab)
        default:
            break
        }
    }

    func browserPage(
        _ page: BrowserPage,
        didReceiveAutofillMessage name: String,
        body: Any,
        frameURL: URL?,
        isMainFrame: Bool,
        replyHandler: @escaping (Any?, String?) -> Void
    ) {
        guard let passwordCoordinator else {
            replyHandler("{}", nil)
            return
        }
        passwordCoordinator.handleAutofillMessage(
            name: name,
            body: body,
            frameURL: frameURL ?? page.currentURL,
            pageURL: page.currentURL,
            isMainFrame: isMainFrame,
            replyHandler: replyHandler
        )
    }

    private func handleThemeColorMessage(_ body: Any, for tab: Tab) {
        guard !tab.colorUpdated else { return }
        var parsedColor: NSColor?
        if let dict = body as? [String: Any],
           let r = (dict["r"] as? NSNumber)?.doubleValue,
           let g = (dict["g"] as? NSNumber)?.doubleValue,
           let b = (dict["b"] as? NSNumber)?.doubleValue
        {
            parsedColor = NSColor(
                calibratedRed: CGFloat(min(max(r, 0), 255) / 255.0),
                green: CGFloat(min(max(g, 0), 255) / 255.0),
                blue: CGFloat(min(max(b, 0), 255) / 255.0),
                alpha: 1.0
            )
        } else if let cssColor = body as? String {
            parsedColor = Self.parseCSSColor(cssColor)
        }
        if let parsedColor {
            DispatchQueue.main.async {
                tab.updateBackgroundColor(Color(nsColor: parsedColor))
                tab.colorUpdated = true
            }
        }
    }

    func browserPage(
        _ page: BrowserPage,
        requestPermission permission: BrowserPermissionKind,
        origin: URL?,
        decisionHandler: @escaping (BrowserPermissionDecision) -> Void
    ) {
        let host = (origin?.host ?? page.currentURL?.host ?? "").lowercased()
        let settings = SettingsStore.shared

        if !host.isEmpty, let existing = settings.sitePermissions[host] {
            let allowed = existing.camera || existing.microphone
            decisionHandler(allowed ? .grant : .deny)
            return
        }

        let displayHost = host.isEmpty ? L10n.string("This website") : host
        let alert = NSAlert()
        alert.messageText = L10n.format("Allow %@ to use your camera and microphone?", displayHost)
        alert.informativeText = L10n.string("You can change site permissions anytime in Settings.")
        alert.alertStyle = .informational
        alert.showsSuppressionButton = true
        alert.suppressionButton?.title = L10n.string("Remember this decision for this site")
        alert.suppressionButton?.state = .on
        alert.addButton(withTitle: L10n.string("Allow"))
        alert.addButton(withTitle: L10n.string("Deny"))

        let granted = alert.runModal() == .alertFirstButtonReturn
        if !host.isEmpty, alert.suppressionButton?.state == .on {
            var entry = settings.sitePermissions[host] ?? SitePermissionSettings(
                host: host,
                camera: false,
                microphone: false,
                location: false,
                notifications: false
            )
            entry.camera = granted
            entry.microphone = granted
            settings.upsertSitePermission(entry)
        }
        decisionHandler(granted ? .grant : .deny)
    }

    func browserPage(
        _ page: BrowserPage,
        runOpenPanelWith options: BrowserOpenPanelOptions,
        completion: @escaping ([URL]?) -> Void
    ) {
        if let tab, tab.isAgentControlled {
            let tabID = tab.id
            let allowMulti = options.allowsMultipleSelection
            MainActor.assumeIsolated {
                if let armed = AgentDialogBroker.shared.consumeArmedUpload(for: tabID), !armed.isEmpty {
                    let chosen = allowMulti ? armed : [armed[0]]
                    completion(chosen)
                } else {
                    AgentDialogBroker.shared.recordNotice(
                        tabID: tabID,
                        message: "file_chooser blocked (use upload op with /tmp or ~/Downloads file path)"
                    )
                    completion(nil)
                }
            }
            return
        }
        let openPanel = NSOpenPanel()
        openPanel.canChooseFiles = true
        openPanel.canChooseDirectories = options.allowsDirectories
        openPanel.allowsMultipleSelection = options.allowsMultipleSelection
        openPanel.begin { result in
            completion(result == .OK ? openPanel.urls : nil)
        }
    }

    func browserPage(_ page: BrowserPage, runJavaScriptAlert message: String) {
        if let tab, tab.isAgentControlled {
            let tabID = tab.id
            MainActor.assumeIsolated {
                AgentDialogBroker.shared.handleAlert(tabID: tabID, message: message)
            }
            return
        }
        let alert = NSAlert()
        alert.messageText = L10n.string("Alert")
        alert.informativeText = message
        alert.alertStyle = .informational
        alert.addButton(withTitle: L10n.string("OK"))
        alert.runModal()
    }

    func browserPage(_ page: BrowserPage, runJavaScriptConfirm message: String, completion: @escaping (Bool) -> Void) {
        if let tab, tab.isAgentControlled {
            let tabID = tab.id
            MainActor.assumeIsolated {
                AgentDialogBroker.shared.handleConfirm(tabID: tabID, message: message, completion: completion)
            }
            return
        }
        let alert = NSAlert()
        alert.messageText = L10n.string("Confirm")
        alert.informativeText = message
        alert.alertStyle = .informational
        alert.addButton(withTitle: L10n.string("OK"))
        alert.addButton(withTitle: L10n.string("Cancel"))
        completion(alert.runModal() == .alertFirstButtonReturn)
    }

    func browserPage(
        _ page: BrowserPage,
        runJavaScriptPrompt prompt: String,
        defaultText: String?,
        completion: @escaping (String?) -> Void
    ) {
        if let tab, tab.isAgentControlled {
            let tabID = tab.id
            MainActor.assumeIsolated {
                AgentDialogBroker.shared.handlePrompt(
                    tabID: tabID,
                    prompt: prompt,
                    defaultText: defaultText,
                    completion: completion
                )
            }
            return
        }
        let alert = NSAlert()
        alert.messageText = L10n.string("Prompt")
        alert.informativeText = prompt
        alert.alertStyle = .informational
        alert.addButton(withTitle: L10n.string("OK"))
        alert.addButton(withTitle: L10n.string("Cancel"))

        let textField = NSTextField(frame: NSRect(x: 0, y: 0, width: 300, height: 24))
        textField.stringValue = defaultText ?? ""
        alert.accessoryView = textField
        alert.window.initialFirstResponder = textField

        if alert.runModal() == .alertFirstButtonReturn {
            completion(textField.stringValue)
        } else {
            completion(nil)
        }
    }

    func browserPageDidRequestClose(_ page: BrowserPage) {
        MainActor.assumeIsolated {
            guard let tab, let tabManager = tab.tabManager else { return }
            if tab.isAgentControlled {
                AgentSessionStore.shared.releaseTabLease(tab.id)
                AgentDialogBroker.shared.cancelPending(for: tab.id)
                AgentActivityTracker.shared.handleTabWebViewDestroyed(tabID: tab.id)
            }
            tabManager.closeTab(tab: tab, shouldTrackForRestore: false)
        }
    }

    func browserPageDidRequestActivate(_ page: BrowserPage) {
        MainActor.assumeIsolated {
            guard let tab, let tabManager = tab.tabManager else { return }
            if tabManager.activeTab?.id != tab.id {
                tabManager.activateTab(tab)
            }
            tab.pageWindow?.makeKeyAndOrderFront(nil)
        }
    }

    func browserPage(
        _ page: BrowserPage,
        requestHTTPAuthenticationFor challenge: BrowserHTTPAuthenticationChallenge,
        completion: @escaping ((username: String, password: String)?) -> Void
    ) {
        if let tab, tab.isAgentControlled {
            let tabID = tab.id
            let host = challenge.host
            MainActor.assumeIsolated {
                AgentDialogBroker.shared.recordNotice(
                    tabID: tabID,
                    message: "http_auth required for \(host) (call handoff for user login)"
                )
            }
            completion(nil)
            return
        }
        let alert = NSAlert()
        alert.messageText = L10n.string("Authentication Required")
        let target = challenge.port > 0 && challenge.port != 80 && challenge.port != 443
            ? "\(challenge.host):\(challenge.port)"
            : challenge.host
        if let realm = challenge.realm, !realm.isEmpty {
            alert.informativeText = "\(target) — \(realm)"
        } else {
            alert.informativeText = target
        }
        alert.alertStyle = .informational
        alert.addButton(withTitle: L10n.string("Sign In"))
        alert.addButton(withTitle: L10n.string("Cancel"))

        let container = NSView(frame: NSRect(x: 0, y: 0, width: 300, height: 56))
        let usernameField = NSTextField(frame: NSRect(x: 0, y: 32, width: 300, height: 24))
        usernameField.placeholderString = L10n.string("Username")
        let passwordField = NSSecureTextField(frame: NSRect(x: 0, y: 0, width: 300, height: 24))
        passwordField.placeholderString = L10n.string("Password")
        container.addSubview(usernameField)
        container.addSubview(passwordField)
        alert.accessoryView = container
        alert.window.initialFirstResponder = usernameField

        if alert.runModal() == .alertFirstButtonReturn {
            completion((username: usernameField.stringValue, password: passwordField.stringValue))
        } else {
            completion(nil)
        }
    }

    func browserPage(_ page: BrowserPage, didStartDownload download: BrowserDownloadTask) {
        MainActor.assumeIsolated {
            let downloadManager = tab?.downloadManager ?? tab?.tabManager?.defaultDownloadManager
            downloadManager?.handleDownload(download)

            guard page.isDownloadNavigation, let tab else { return }

            if let committedURL = page.lastCommittedURL {
                tab.updateURL(committedURL)
            } else if let tabManager = tab.tabManager {
                tabManager.closeTab(tab: tab)
            }
        }
    }

    func takeSnapshotAfterLoad(_ page: BrowserPage) {
        guard let tab, tab.maybeIsActive, !tab.colorUpdated else { return }
        guard !page.isLoading, page.contentView.bounds.width > 0 else { return }

        // Fast path: WebKit already parsed `<meta name="theme-color">` natively in C++ —
        // zero JS evaluation, zero IPC, and zero forced layout/getComputedStyle.
        if let nativeColor = page.nativeThemeColor {
            tab.updateBackgroundColor(Color(nsColor: nativeColor))
            tab.colorUpdated = true
            return
        }

        // Fallback for sites without `<meta name="theme-color">`: fire-and-forget on-demand JS header probe,
        // deferred while scrolling so layout probes never land mid-scroll and zero theme JS ships on every load.
        page.performWhenNotScrolling { [weak self, weak page] in
            guard let self, let page, let tab = self.tab,
                  tab.maybeIsActive, !tab.colorUpdated, !page.isLoading
            else { return }
            page.evaluateJavaScript(LinoBrowserScripts.themeColorFallbackScript, completion: nil)
        }
    }

    private static func parseCSSColor(_ raw: String) -> NSColor? {
        let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        if trimmed.hasPrefix("#") {
            let hex = String(trimmed.dropFirst())
            if hex.count == 3 {
                let expanded = hex.map { "\($0)\($0)" }.joined()
                return NSColor(hex: expanded)
            }
            if hex.count == 6 || hex.count == 8 {
                return NSColor(hex: hex)
            }
        }
        if trimmed.lowercased().hasPrefix("rgb") {
            guard let open = trimmed.firstIndex(of: "("),
                  let close = trimmed.lastIndex(of: ")")
            else { return nil }
            let parts = trimmed[trimmed.index(after: open)..<close]
                .split(whereSeparator: { $0 == "," || $0 == "/" || $0 == " " })
                .compactMap { Double($0) }
            guard parts.count >= 3 else { return nil }
            let alpha = parts.count >= 4 ? parts[3] : 1.0
            guard alpha >= 0.1 else { return nil }
            return NSColor(
                calibratedRed: CGFloat(min(max(parts[0], 0), 255) / 255.0),
                green: CGFloat(min(max(parts[1], 0), 255) / 255.0),
                blue: CGFloat(min(max(parts[2], 0), 255) / 255.0),
                alpha: 1.0
            )
        }
        return nil
    }

    private func handleURLUpdateMessage(_ body: Any?, for tab: Tab) {
        let update: URLUpdate
        if let dict = body as? [String: Any],
           let href = dict["href"] as? String,
           let title = dict["title"] as? String
        {
            update = URLUpdate(href: href, title: title, favicon: dict["favicon"] as? String)
        } else if let jsonString = body as? String,
                  let jsonData = jsonString.data(using: .utf8),
                  let decoded = try? JSONDecoder().decode(URLUpdate.self, from: jsonData)
        {
            update = decoded
        } else {
            return
        }

        let oldTitle = tab.title
        if !update.title.isEmpty, oldTitle != update.title {
            tab.title = update.title
        }
        if let updatedURL = URL(string: update.href) {
            tab.updateURL(updatedURL)
        }
        let preferredFaviconURL = update.favicon.flatMap(URL.init(string:))
        tab.setFavicon(preferredURL: preferredFaviconURL, allowNetworkFetch: true)

        scheduleHistoryUpdate(for: tab)

        if oldTitle != update.title, !update.title.isEmpty {
            MainActor.assumeIsolated {
                mediaController?.syncTitleForTab(tab.id, newTitle: update.title)
            }
        }
    }

    private func recordFinishedHistoryIfNeeded(for tab: Tab) {
        let urlString = tab.url.absoluteString
        let key = "\(urlString)|\(tab.title)"
        guard key != lastRecordedHistoryKey else { return }
        historyUpdateWorkItem?.cancel()
        historyUpdateWorkItem = nil
        lastRecordedHistoryKey = key
        lastRecordedHistoryURL = urlString
        lastRecordedHistoryHost = tab.url.host?.lowercased()
        lastRecordedHistoryTitle = tab.title
        tab.updateHistory()
    }

    private func scheduleHistoryUpdate(for tab: Tab) {
        let urlString = tab.url.absoluteString
        let key = "\(urlString)|\(tab.title)"
        guard key != lastRecordedHistoryKey else { return }

        // SPA pages (e.g. ChatGPT streaming / Discourse scroll replaceState URL updates) often mutate
        // document.title or same-host paths rapidly; debounce longer unless replacing a placeholder title.
        let sameURL = (urlString == lastRecordedHistoryURL)
        let currentHost = tab.url.host?.lowercased()
        let sameHost = (currentHost != nil && currentHost == lastRecordedHistoryHost)
        let prevTitle = lastRecordedHistoryTitle ?? ""
        let hostPlaceholder = tab.url.host.map { $0.hasPrefix("www.") ? String($0.dropFirst(4)) : $0 }
        let replacingPlaceholder = prevTitle.isEmpty || prevTitle == hostPlaceholder
        let delay: TimeInterval
        if sameURL && !replacingPlaceholder {
            delay = 3.0
        } else if sameHost && !replacingPlaceholder {
            delay = 2.0
        } else {
            delay = 0.3
        }

        historyUpdateWorkItem?.cancel()
        let workItem = DispatchWorkItem { [weak self, weak tab] in
            guard let self, let tab else { return }
            let latestURL = tab.url.absoluteString
            let latestKey = "\(latestURL)|\(tab.title)"
            guard latestKey != self.lastRecordedHistoryKey else { return }
            self.lastRecordedHistoryKey = latestKey
            self.lastRecordedHistoryURL = latestURL
            self.lastRecordedHistoryHost = tab.url.host?.lowercased()
            self.lastRecordedHistoryTitle = tab.title
            tab.updateHistory()
        }
        historyUpdateWorkItem = workItem
        DispatchQueue.main.asyncAfter(deadline: .now() + delay, execute: workItem)
    }

    private func handleMediaEventMessage(_ body: Any?, for tab: Tab) {
        guard let payloadBody = body as? String,
              let data = payloadBody.data(using: .utf8),
              let payload = try? JSONDecoder().decode(MediaEventPayload.self, from: data)
        else {
            return
        }

        MainActor.assumeIsolated {
            mediaController?.receive(event: payload, from: tab)
        }
    }

    private func extractDominantColor(from cgImage: CGImage) -> NSColor? {
        guard cgImage.width > 0, cgImage.height > 0 else { return nil }

        let colorSpace = CGColorSpaceCreateDeviceRGB()
        guard let context = CGContext(
            data: nil,
            width: 1,
            height: 1,
            bitsPerComponent: 8,
            bytesPerRow: 4,
            space: colorSpace,
            bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue
        ) else {
            return nil
        }

        context.draw(cgImage, in: CGRect(x: 0, y: 0, width: 1, height: 1))
        guard let data = context.data else { return nil }

        let pixels = data.assumingMemoryBound(to: UInt8.self)
        let alphaByte = pixels[3]
        // Ignore transparent/unpainted snapshots so they don't resolve as black
        guard alphaByte >= 25 else { return nil }

        let alpha = CGFloat(alphaByte) / 255.0
        let red = min(1.0, (CGFloat(pixels[0]) / 255.0) / alpha)
        let green = min(1.0, (CGFloat(pixels[1]) / 255.0) / alpha)
        let blue = min(1.0, (CGFloat(pixels[2]) / 255.0) / alpha)
        return NSColor(red: red, green: green, blue: blue, alpha: 1.0)
    }
}
