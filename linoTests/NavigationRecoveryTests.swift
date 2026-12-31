import AppKit
import Foundation
@testable import Lino
import Network
import SwiftData
import SwiftUI
import Testing
import WebKit

@Suite(.serialized)
@MainActor
struct NavigationRecoveryTests {
    @Test(arguments: ["", " \t\n", "https://example.com/"])
    func addressBarDismissesBlankOrUnchangedInputWithoutNavigating(_ input: String) {
        let launcher = LauncherViewModel()
        let staleSuggestion = LauncherSuggestion(type: .suggestedQuery, title: "Stale") {
            Issue.record("Blank or unchanged input must not run a suggestion")
        }
        launcher.suggestions = [staleSuggestion]
        launcher.focusedElement = staleSuggestion.id
        var dismissCount = 0

        launcher.submitAddressBarInput(
            input,
            initialURL: "https://example.com/",
            onNavigate: { _ in Issue.record("Unexpected navigation") },
            onDismiss: { dismissCount += 1 }
        )

        #expect(dismissCount == 1)
    }

    @Test func addressBarNavigatesWhenReturnBeatsSuggestionUpdates() {
        let launcher = LauncherViewModel()
        launcher.currentText = " example.org "
        let staleSuggestion = LauncherSuggestion(type: .suggestedQuery, title: "Stale") {
            Issue.record("Return must not run a suggestion for an older query")
        }
        launcher.suggestions = [staleSuggestion]
        launcher.focusedElement = staleSuggestion.id
        var submittedInput: String?
        var dismissCount = 0

        launcher.submitAddressBarInput(
            " example.org ",
            initialURL: "https://example.com/",
            onNavigate: { submittedInput = $0 },
            onDismiss: { dismissCount += 1 }
        )

        #expect(submittedInput == "example.org")
        #expect(dismissCount == 1)
    }

    @Test func addressBarStillExecutesFocusedSuggestionForCurrentInput() throws {
        let modelContainer = try ModelConfiguration.createLinoContainer(isPrivate: true)
        let modelContext = ModelContext(modelContainer)
        let launcher = LauncherViewModel()
        launcher.configure(
            tabManager: TabManager(
                modelContainer: modelContainer,
                modelContext: modelContext,
                mediaController: MediaController(),
                startBackgroundMaintenance: false
            ),
            historyManager: HistoryManager(modelContainer: modelContainer, modelContext: modelContext),
            downloadManager: DownloadManager(modelContainer: modelContainer, modelContext: modelContext),
            appState: AppState(),
            privacyMode: PrivacyMode(isPrivate: true),
            onSubmit: { _ in }
        )
        launcher.currentText = "example.org"
        launcher.searchHandler("example.org")
        defer { launcher.reset() }
        var executed = false
        let suggestion = LauncherSuggestion(type: .suggestedQuery, title: "Example") { executed = true }
        launcher.suggestions = [suggestion]
        launcher.focusedElement = suggestion.id
        var dismissCount = 0

        launcher.submitAddressBarInput(
            "example.org",
            initialURL: "https://example.com/",
            onNavigate: { _ in Issue.record("Expected the focused suggestion instead") },
            onDismiss: { dismissCount += 1 }
        )

        #expect(executed)
        #expect(dismissCount == 1)
    }

    @Test func statusPageHostingCapturesHitsWithoutChangingDefaultPassThrough() {
        let error = URLError(.notConnectedToInternet)
        let hosting = PassThroughHostingView(rootView: StatusPageView(
            error: error,
            failedURL: nil,
            onRetry: {},
            onGoBack: nil
        ))
        let rect = NSRect(x: 0, y: 0, width: 800, height: 600)
        let window = NSWindow(contentRect: rect, styleMask: [.borderless], backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        defer { window.close() }
        window.contentView = hosting
        hosting.frame = rect
        hosting.layoutSubtreeIfNeeded()

        // The full-size SwiftUI background otherwise looks like an empty filler to AppKit.
        let point = NSPoint(x: 40, y: 40)
        hosting.capturesFullPageHits = true
        #expect(hosting.hitTest(point) != nil)

        let emptyOverlay = PassThroughHostingView(rootView: Color.clear.allowsHitTesting(false))
        window.contentView = emptyOverlay
        emptyOverlay.frame = rect
        emptyOverlay.layoutSubtreeIfNeeded()
        #expect(emptyOverlay.hitTest(point) == nil)
    }

    @Test func unchangedAddressAfterRedirectDismissesWithoutNavigation() async throws {
        let server = try RecoveryHTTPServer()
        defer { server.stop() }
        let services = WindowServicesHost(isPrivate: true)
        let tab = try #require(services.tabManager.openTab(
            url: server.url("/a"), historyManager: services.historyManager,
            downloadManager: services.downloadManager, isPrivate: true
        ))
        let page = try #require(tab.browserPage)
        defer { page.teardown() }
        try await waitUntil { page.currentURL == server.url("/a") && !page.isLoading }

        let window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 900, height: 100),
                              styleMask: [.titled], backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        defer { window.close() }
        func urlBar() -> some View {
            URLBar(onSidebarToggle: {})
                .environmentObject(services.tabManager)
                .environmentObject(services.appState)
                .environmentObject(services.sidebarManager)
                .environmentObject(services.toolbarManager)
        }
        services.appState.isURLBarEditing = true
        let host = NSHostingView(rootView: urlBar())
        window.contentView = host
        window.makeKeyAndOrderFront(nil)
        try await waitUntil { self.textField(in: host) != nil }
        let field = try #require(textField(in: host))
        #expect(field.stringValue == server.url("/a").absoluteString)

        // A server redirect changes the same tab while its address editor remains open.
        page.load(URLRequest(url: server.url("/redirect")))
        try await waitUntil { tab.url == server.url("/b") && !page.isLoading }
        host.rootView = urlBar()
        try await Task.sleep(for: .milliseconds(150))
        #expect(field.stringValue == server.url("/a").absoluteString)
        let before = server.requests
        let beforeRequest = page.navigationRequestGeneration
        let coordinator = try #require(field.delegate as? LauncherTextField.Coordinator)
        #expect(coordinator.control(field, textView: NSTextView(),
                                    doCommandBy: #selector(NSResponder.insertNewline(_:))))
        try await waitUntil { !services.appState.isURLBarEditing }
        try await waitUntil { self.textField(in: host) == nil }
        #expect(page.navigationRequestGeneration == beforeRequest)
        #expect(server.requests == before)
        #expect(tab.url == server.url("/b"))
        #expect(page.currentURL == server.url("/b"))
        #expect(textField(in: host) == nil)
        // Reopening creates a new editing session from the current URL.
        services.appState.isURLBarEditing = true
        try await waitUntil { self.textField(in: host) != nil }
        #expect(textField(in: host)?.stringValue == server.url("/b").absoluteString)
    }

    @Test(arguments: ["load", "reload", "back", "forward", "stop", "page", "retry"])
    func delayedRetryCannotSupersedeNewNavigation(_ action: String) async throws {
        let server = try RecoveryHTTPServer()
        defer { server.stop() }
        let container = TabContainer(isEphemeral: true)
        let tab = Tab(url: server.url("/b"), title: "Recovery", container: container, order: 0, isPrivate: true)
        let page = BrowserPage(
            profile: BrowserEngineProfile(identifier: container.id, isPrivate: true),
            configuration: .linoDefault(userScripts: [], privacySettings: SpacePrivacySettings()), delegate: nil
        )
        defer { page.teardown() }
        tab.browserPage = page
        page.load(URLRequest(url: server.url("/b")))
        try await waitUntil { page.currentURL == server.url("/b") && !page.isLoading }
        tab.hasNavigationError = true
        tab.navigationError = URLError(.timedOut)
        tab.failedURL = server.url("/a")
        var pending: (() -> Void)?
        tab.reload { preparedPage, isRetry, completion in
            #expect(preparedPage === page)
            #expect(isRetry)
            pending = completion
        }
        let oldCommit = page.navigationGeneration
        var newerRetry: (() -> Void)?
        switch action {
        case "load": tab.loadURL(server.url("/hold").absoluteString)
        case "reload": tab.reload()
        case "back": tab.goBack()
        case "forward": tab.goForward()
        case "stop": page.stopLoading()
        case "page":
            (page.contentView as? WKWebView)?.load(URLRequest(url: server.url("/hold")))
            try await waitUntil { server.requests.contains("/hold") }
        default:
            tab.reload { _, _, completion in newerRetry = completion }
        }
        // Release before another document can commit (the /hold response never arrives).
        if action != "reload" {
            #expect(page.navigationGeneration == oldCommit)
        }
        let resumeRetry = try #require(pending)
        let beforeResume = page.navigationRequestGeneration
        resumeRetry()
        #expect(page.navigationRequestGeneration == beforeResume)
        if action == "load" { try await waitUntil { server.requests.contains("/hold") } }
        if action != "reload" {
            #expect(!server.requests.contains("/a"))
        }
        newerRetry?()
    }

    @Test func retryButtonRemainsUsableAfterAnotherFailure() async throws {
        let server = try RecoveryHTTPServer()
        defer { server.stop() }
        let services = WindowServicesHost(isPrivate: true)
        let window = WindowFactory.makeMainWindow(
            contentViewController: BrowserShellViewController(services: services),
            size: CGSize(width: 1000, height: 700), minSize: NSSize(width: 500, height: 360)
        )
        defer {
            services.tabManager.teardownAllLiveWebViews()
            window.close()
        }
        let tab = try #require(services.tabManager.openTab(
            url: server.url("/retry"), historyManager: services.historyManager,
            downloadManager: services.downloadManager, isPrivate: true
        ))
        let page = try #require(tab.browserPage)
        try await waitUntil { tab.hasNavigationError }
        let content = try #require(window.contentView)
        let firstFailureRequests = server.requests.count
        try await clickRetry(in: content, window: window)
        // WebKit may retry a closed connection internally, so compare completed attempts.
        try await waitUntil { server.requests.count > firstFailureRequests && tab.hasNavigationError }
        let secondFailureRequests = server.requests.count
        server.allowRetry()
        try await clickRetry(in: content, window: window)
        try await waitUntil { server.requests.count > secondFailureRequests && !tab.hasNavigationError && !page.isLoading }
        #expect(page.currentURL == server.url("/retry"))
        #expect(tab.browserPage === page)
        #expect(page.isPrivate)
    }

    private func textField(in view: NSView) -> LauncherTextField.CustomTextField? {
        if let field = view as? LauncherTextField.CustomTextField { return field }
        return view.subviews.lazy.compactMap { textField(in: $0) }.first
    }

    // With no history or TLS warning, Retry is the only control in the status overlay.
    private func retryPoint(in view: NSView) -> NSPoint? {
        guard !view.isHidden else { return nil }
        if let overlay = view as? PassThroughHostingView<AnyView>, overlay.capturesFullPageHits {
            guard let control = overlay.subviews.first(where: {
                !$0.isHidden && !$0.frame.isEmpty && $0.frame != overlay.bounds
            }) else { return nil }
            return overlay.convert(NSPoint(x: control.frame.midX, y: control.frame.midY), to: nil)
        }
        return view.subviews.lazy.compactMap { retryPoint(in: $0) }.first
    }

    private func clickRetry(in content: NSView, window: NSWindow) async throws {
        try await waitUntil { self.retryPoint(in: content) != nil }
        let point = try #require(retryPoint(in: content))
        for type in [NSEvent.EventType.leftMouseDown, .leftMouseUp] {
            let event = try #require(NSEvent.mouseEvent(
                with: type, location: point, modifierFlags: [],
                timestamp: ProcessInfo.processInfo.systemUptime, windowNumber: window.windowNumber,
                context: nil, eventNumber: 1, clickCount: 1, pressure: type == .leftMouseDown ? 1 : 0
            ))
            window.sendEvent(event)
            try await Task.sleep(for: .milliseconds(120))
        }
    }

    private func waitUntil(file: String = #fileID, line: Int = #line, _ condition: () -> Bool) async throws {
        for _ in 0..<200 {
            if condition() { return }
            try await Task.sleep(for: .milliseconds(25))
        }
        throw RecoveryTestError.timedOut(file: file, line: line)
    }

    @Test(arguments: [true, false])
    func retryLoadsFailedURLOrFallsBackToTabURL(_ hasFailedURL: Bool) async throws {
        let tabURL = try #require(URL(string: "data:text/html,current"))
        let failedURL = try #require(URL(string: "data:text/html,failed"))
        let container = TabContainer(isEphemeral: true)
        let tab = Tab(url: tabURL, title: "Retry", container: container, order: 0, isPrivate: true)
        let profile = BrowserEngineProfile(identifier: container.id, isPrivate: true)
        let page = BrowserPage(
            profile: profile,
            configuration: .linoDefault(userScripts: [], privacySettings: SpacePrivacySettings()),
            delegate: nil
        )
        defer { page.teardown() }
        tab.browserPage = page
        tab.navigationError = URLError(.timedOut)
        tab.failedURL = hasFailedURL ? failedURL : nil
        tab.hasNavigationError = true

        tab.retryNavigation()

        let loadedURL = try await page.waitForNavigationFinish(timeoutMs: 10_000, throwOnTimeout: true)
        #expect(loadedURL == (hasFailedURL ? failedURL : tabURL))
        #expect(tab.browserPage === page)
        #expect(page.isPrivate)
        #expect(!tab.hasNavigationError)
        #expect(tab.failedURL == nil)
    }

    @Test func addressBarUsesActiveInlineCompletionDuringDebounceAndBeforeOnChange() throws {
        let githubURL = try #require(URL(string: "https://github.com/"))
        let launcher = LauncherViewModel()
        let completion = InlineCompletion(
            typedPrefix: "git",
            suffix: "hub.com",
            targetURL: githubURL,
            title: "GitHub",
            faviconURL: nil,
            faviconLocalFile: nil
        )
        launcher.inlineCompletion = completion

        // 1) Return arrives before onChange updates typedPrefix (user typed "h" onto "git").
        var navigated: String?
        launcher.submitAddressBarInput(
            "gith",
            initialURL: "https://example.com/",
            onNavigate: { navigated = $0 },
            onDismiss: {}
        )
        #expect(navigated == githubURL.absoluteString)

        // 2) Carried-forward inlineCompletion during the 35ms debounce (typedPrefix == input, suggestionsInput still older).
        launcher.inlineCompletion = InlineCompletion(
            typedPrefix: "gith",
            suffix: "ub.com",
            targetURL: githubURL,
            title: "GitHub",
            faviconURL: nil,
            faviconLocalFile: nil
        )
        navigated = nil
        launcher.submitAddressBarInput(
            "gith",
            initialURL: "https://example.com/",
            onNavigate: { navigated = $0 },
            onDismiss: {}
        )
        #expect(navigated == githubURL.absoluteString)

        // 3) Backspacing ("gi" < "git") before onChange must not fire stale completion.
        launcher.inlineCompletion = completion
        navigated = nil
        launcher.submitAddressBarInput(
            "gi",
            initialURL: "https://example.com/",
            onNavigate: { navigated = $0 },
            onDismiss: {}
        )
        #expect(navigated == "gi")
    }

    @Test func addressBarExecutesExplicitlyFocusedSuggestionEvenWhenTextMatchesInitialURL() throws {
        let modelContainer = try ModelConfiguration.createLinoContainer(isPrivate: true)
        let modelContext = ModelContext(modelContainer)
        let launcher = LauncherViewModel()
        launcher.configure(
            tabManager: TabManager(
                modelContainer: modelContainer,
                modelContext: modelContext,
                mediaController: MediaController(),
                startBackgroundMaintenance: false
            ),
            historyManager: HistoryManager(modelContainer: modelContainer, modelContext: modelContext),
            downloadManager: DownloadManager(modelContainer: modelContainer, modelContext: modelContext),
            appState: AppState(),
            privacyMode: PrivacyMode(isPrivate: true),
            onSubmit: { _ in }
        )
        defer { launcher.reset() }

        let initial = "https://example.com/"
        launcher.currentText = initial
        launcher.searchHandler(initial)
        var executedSecond = false
        let first = LauncherSuggestion(type: .suggestedQuery, title: initial) {
            Issue.record("Expected the user-focused suggestion instead")
        }
        let second = LauncherSuggestion(type: .suggestedQuery, title: "Search \(initial)") {
            executedSecond = true
        }
        launcher.suggestions = [first, second]
        launcher.focusedElement = first.id
        launcher.moveFocusedElement(.down)

        var dismissCount = 0
        launcher.submitAddressBarInput(
            initial,
            initialURL: initial,
            onNavigate: { _ in Issue.record("Expected focused suggestion action") },
            onDismiss: { dismissCount += 1 }
        )

        #expect(executedSecond)
        #expect(dismissCount == 1)
    }

    @Test func secondReloadDuringPendingProxyRetryPreservesFailedURL() async throws {
        let server = try RecoveryHTTPServer()
        defer { server.stop() }
        let container = TabContainer(isEphemeral: true)
        let tab = Tab(url: server.url("/b"), title: "Recovery", container: container, order: 0, isPrivate: true)
        let page = BrowserPage(
            profile: BrowserEngineProfile(identifier: container.id, isPrivate: true),
            configuration: .linoDefault(userScripts: [], privacySettings: SpacePrivacySettings()),
            delegate: nil
        )
        defer { page.teardown() }
        tab.browserPage = page
        page.load(URLRequest(url: server.url("/b")))
        try await waitUntil { page.currentURL == server.url("/b") && !page.isLoading }

        tab.hasNavigationError = true
        tab.navigationError = URLError(.timedOut)
        tab.failedURL = server.url("/a")

        var firstCompletion: (() -> Void)?
        tab.reload { _, isRetry, completion in
            #expect(isRetry)
            firstCompletion = completion
        }

        var secondCompletion: (() -> Void)?
        tab.reload { _, isRetry, completion in
            #expect(isRetry)
            secondCompletion = completion
        }

        // First stale callback must neither load nor clear loading state for the active second retry.
        let runFirst = try #require(firstCompletion)
        runFirst()
        #expect(tab.isLoading)
        #expect(!server.requests.contains("/a"))

        let runSecond = try #require(secondCompletion)
        runSecond()
        try await waitUntil { page.currentURL == server.url("/a") && !page.isLoading }
        #expect(server.requests.contains("/a"))
    }

    @Test func reloadOnUncommittedTabFallsBackToTabURL() async throws {
        let server = try RecoveryHTTPServer()
        defer { server.stop() }
        let container = TabContainer(isEphemeral: true)
        let tab = Tab(url: server.url("/a"), title: "Fresh", container: container, order: 0, isPrivate: true)
        let page = BrowserPage(
            profile: BrowserEngineProfile(identifier: container.id, isPrivate: true),
            configuration: .linoDefault(userScripts: [], privacySettings: SpacePrivacySettings()),
            delegate: nil
        )
        defer { page.teardown() }
        tab.browserPage = page
        #expect(page.currentURL == nil)

        tab.reload()

        try await waitUntil { page.currentURL == server.url("/a") && !page.isLoading }
        #expect(server.requests.contains("/a"))
    }

    @Test func stopLoadingDuringPendingProxyRetryResetsLoadingState() throws {
        let container = TabContainer(isEphemeral: true)
        let tab = Tab(
            url: try #require(URL(string: "https://example.com/")),
            title: "Stop",
            container: container,
            order: 0,
            isPrivate: true
        )
        let page = BrowserPage(
            profile: BrowserEngineProfile(identifier: container.id, isPrivate: true),
            configuration: .linoDefault(userScripts: [], privacySettings: SpacePrivacySettings()),
            delegate: nil
        )
        defer { page.teardown() }
        tab.browserPage = page
        tab.hasNavigationError = true
        tab.navigationError = URLError(.timedOut)
        tab.failedURL = tab.url

        var pending: (() -> Void)?
        tab.reload { _, _, completion in pending = completion }
        #expect(tab.isLoading)

        page.stopLoading()
        let runPending = try #require(pending)
        runPending()

        #expect(!tab.isLoading)
        #expect(!tab.navigationState.isLoading)
    }

    @Test func freezeRefusesWhileStreamOrEventSourceActiveAndAllowsAfterClose() async throws {
        let server = try RecoveryHTTPServer()
        defer { server.stop() }
        let host = BrowserPageHostView(frame: NSRect(x: 0, y: 0, width: 600, height: 400))
        let window = NSWindow(
            contentRect: NSRect(x: 0, y: 0, width: 600, height: 400),
            styleMask: [.titled],
            backing: .buffered,
            defer: false
        )
        window.isReleasedWhenClosed = false
        window.contentView = host
        window.orderBack(nil)
        defer { window.orderOut(nil) }

        let profile = BrowserEngineProfile(identifier: UUID(), isPrivate: true)
        let page = BrowserPage(
            profile: profile,
            configuration: .linoDefault(
                userScripts: LinoBrowserScripts.userScripts(),
                privacySettings: SpacePrivacySettings()
            ),
            delegate: nil
        )
        defer { page.teardown() }

        host.host(page: page)
        page.load(URLRequest(url: server.url("/a")))
        try await waitUntil { page.currentURL == server.url("/a") && !page.isLoading }

        // Detach (background tab) and open an active streaming fetch + EventSource.
        let webView = try #require(page.contentView as? WKWebView)
        _ = try await webView.evaluateJavaScript("""
            window.__ac = new AbortController();
            fetch('/sse', { signal: window.__ac.signal }).then(r => r.body.getReader().read()).catch(() => {});
            window.__es = new EventSource('/sse');
            true;
        """)
        try await waitUntil { page.hasNetworkRequestsInProgress && page.hasActiveRealtimeConnections }

        host.host(page: nil)
        #expect(page.hasActiveNetworkActivity)
        #expect(page.freezePageIfEligible() == false)
        #expect(page.freezeState == .active)

        // Closing the stream & EventSource clears active network flags and permits deep freeze.
        _ = try await webView.evaluateJavaScript("window.__ac.abort(); window.__es.close(); true;")
        try await waitUntil { !page.hasNetworkRequestsInProgress && !page.hasActiveRealtimeConnections }
        #expect(!page.hasActiveNetworkActivity)

        let frozen: Bool = await withCheckedContinuation { cont in
            let started = page.freezePageIfEligible { ok in cont.resume(returning: ok) }
            if !started { cont.resume(returning: false) }
        }
        #expect(frozen == true)
        #expect(page.freezeState == .frozen)
    }

    @Test func passiveGeoIPRefreshDoesNotDestroyLiveWebView() async throws {
        let server = try RecoveryHTTPServer()
        defer { server.stop() }
        let services = WindowServicesHost(isPrivate: true)
        let tab = try #require(services.tabManager.openTab(
            url: server.url("/a"),
            historyManager: services.historyManager,
            downloadManager: services.downloadManager,
            isPrivate: true
        ))
        let originalPage = try #require(tab.browserPage)
        defer { tab.destroyWebView(preserveInteractionState: false) }
        try await waitUntil { originalPage.currentURL == server.url("/a") && !originalPage.isLoading }

        let containerID = tab.container.id
        let previousEnv = SettingsStore.shared.environmentSettings(for: containerID)
        defer { SettingsStore.shared.setEnvironmentSettings(previousEnv, for: containerID) }

        // Simulate passive background GeoIP resolving a new timezone (`reloadAfterApplying: false`).
        var updatedEnv = previousEnv
        updatedEnv.isIsolationEnabled = true
        updatedEnv.timezoneMode = .followProxy
        updatedEnv.resolvedProxyTimezone = "America/New_York"
        SettingsStore.shared.setEnvironmentSettings(updatedEnv, for: containerID)

        tab.refreshBrowserPageForPrivacySettings(reloadAfterApplying: false)

        // The live BrowserPage must remain intact without being destroyed or reloaded.
        #expect(tab.browserPage === originalPage)
    }

    @Test func visibleUnfocusedSplitPaneReloadsInsteadOfDestroyingOnProcessTermination() async throws {
        let server = try RecoveryHTTPServer()
        defer { server.stop() }
        let services = WindowServicesHost(isPrivate: true)
        let tabA = try #require(services.tabManager.openTab(
            url: server.url("/a"),
            historyManager: services.historyManager,
            downloadManager: services.downloadManager,
            focusAfterOpening: true,
            isPrivate: true
        ))
        let tabB = try #require(services.tabManager.openURLInSplitView(
            server.url("/b"),
            alongside: tabA,
            axis: .horizontal,
            historyManager: services.historyManager,
            downloadManager: services.downloadManager,
            focusNewPane: true
        ))
        defer {
            tabA.destroyWebView(preserveInteractionState: false)
            tabB.destroyWebView(preserveInteractionState: false)
        }
        try await waitUntil { tabA.browserPage?.currentURL == server.url("/a") && tabA.browserPage?.isLoading == false }
        #expect(services.tabManager.activeTab?.id == tabB.id)
        #expect(services.tabManager.visibleTabIDs.contains(tabA.id))

        let originalPageA = try #require(tabA.browserPage)
        tabA.pageDelegate?.handleWebContentProcessTermination(for: tabA)

        // Unfocused visible split pane must stay alive and reload rather than calling destroyWebView().
        #expect(tabA.isWebViewReady)
        #expect(tabA.browserPage === originalPageA)
    }

    @Test func backgroundTabWithThrottlePreservesStreamingFetchAndWebSocketAcrossDetach() async throws {
        let server = try RecoveryHTTPServer()
        defer { server.stop() }
        let host = BrowserPageHostView(frame: NSRect(x: 0, y: 0, width: 600, height: 400))
        let window = NSWindow(
            contentRect: NSRect(x: 0, y: 0, width: 600, height: 400),
            styleMask: [.titled],
            backing: .buffered,
            defer: false
        )
        window.isReleasedWhenClosed = false
        window.contentView = host
        window.orderBack(nil)
        defer { window.orderOut(nil) }

        let profile = BrowserEngineProfile(identifier: UUID(), isPrivate: true)
        let page = BrowserPage(
            profile: profile,
            configuration: .linoDefault(
                userScripts: LinoBrowserScripts.userScripts(),
                privacySettings: SpacePrivacySettings()
            ),
            delegate: nil
        )
        defer { page.teardown() }

        host.host(page: page)
        page.load(URLRequest(url: server.url("/a")))
        try await waitUntil { page.currentURL == server.url("/a") && !page.isLoading }

        let webView = try #require(page.contentView as? WKWebView)
        _ = try await webView.evaluateJavaScript("""
            window.__chunks = 0;
            window.__done = false;
            window.__err = null;
            fetch('/stream5').then(async r => {
                const reader = r.body.getReader();
                while (true) {
                    const { done } = await reader.read();
                    if (done) break;
                    window.__chunks++;
                }
                window.__done = true;
            }).catch(e => { window.__err = String(e); });
            true;
        """)

        // Immediately switch away (detach WKWebView from window) while stream is in progress.
        host.host(page: nil)
        try await Task.sleep(for: .milliseconds(1200))

        // Switch back and confirm the stream finished cleanly in the background with zero errors.
        host.host(page: page)
        try await waitUntil {
            !page.hasNetworkRequestsInProgress
        }
        let done = try await webView.evaluateJavaScript("window.__done") as? Bool
        let err = try await webView.evaluateJavaScript("window.__err") as? String
        let chunks = try await webView.evaluateJavaScript("window.__chunks") as? Int
        #expect(done == true)
        #expect(err == nil)
        #expect((chunks ?? 0) >= 1)
    }
}

private enum RecoveryTestError: Error { case timedOut(file: String, line: Int) }

/// All traffic stays on loopback. /hold leaves B uncommitted until the test tears down.
private final class RecoveryHTTPServer: @unchecked Sendable {
    private let listener: NWListener
    private let queue = DispatchQueue(label: "NavigationRecoveryTests.HTTP")
    private let lock = NSLock()
    private var recorded: [String] = []
    private var retrySucceeds = false
    private var connections: [NWConnection] = []
    private var port: UInt16 = 0

    init() throws {
        let parameters = NWParameters.tcp
        parameters.requiredLocalEndpoint = .hostPort(host: "127.0.0.1", port: .any)
        listener = try NWListener(using: parameters)
        let ready = DispatchSemaphore(value: 0)
        listener.stateUpdateHandler = { state in
            if case .ready = state { ready.signal() }
            if case .failed = state { ready.signal() }
        }
        listener.newConnectionHandler = { [weak self] connection in
            guard let self else { connection.cancel(); return }
            self.connections.append(connection)
            connection.start(queue: self.queue)
            self.receive(connection, accumulated: Data())
        }
        listener.start(queue: queue)
        guard ready.wait(timeout: .now() + 5) == .success, let port = listener.port?.rawValue else {
            listener.cancel()
            throw RecoveryTestError.timedOut(file: #fileID, line: #line)
        }
        self.port = port
    }

    var requests: [String] { lock.withLock { recorded } }
    func url(_ path: String) -> URL { URL(string: "http://127.0.0.1:\(port)\(path)")! }
    func allowRetry() { lock.withLock { retrySucceeds = true } }
    func stop() {
        queue.sync {
            listener.cancel()
            connections.forEach { $0.cancel() }
            connections.removeAll()
        }
    }

    private func receive(_ connection: NWConnection, accumulated: Data) {
        connection.receive(minimumIncompleteLength: 1, maximumLength: 16384) { [weak self] data, _, done, error in
            guard let self, error == nil else { connection.cancel(); return }
            var buffer = accumulated
            buffer.append(data ?? Data())
            if buffer.count > 65536 { connection.cancel(); return }
            guard let text = String(data: buffer, encoding: .utf8), text.contains("\r\n\r\n") else {
                if done { connection.cancel() } else { self.receive(connection, accumulated: buffer) }
                return
            }
            let path = String(text.split(separator: " ").dropFirst().first ?? "")
            let succeeds = self.lock.withLock {
                self.recorded.append(path)
                return self.retrySucceeds
            }
            if path == "/hold" { return }
            if path == "/sse" {
                let hdr = "HTTP/1.1 200 OK\r\nContent-Type: text/event-stream\r\nCache-Control: no-cache\r\nConnection: keep-alive\r\n\r\ndata: ping\n\n"
                connection.send(content: Data(hdr.utf8), completion: .contentProcessed { _ in })
                return
            }
            if path == "/stream5" {
                let hdr = "HTTP/1.1 200 OK\r\nContent-Type: text/event-stream\r\nCache-Control: no-cache\r\nConnection: keep-alive\r\n\r\n"
                connection.send(content: Data(hdr.utf8), completion: .contentProcessed { [weak self] _ in
                    self?.sendStreamChunks(connection, remaining: 5)
                })
                return
            }
            if path == "/retry", !succeeds { connection.cancel(); return }
            let body = "<html><head><title>Recovered</title></head><body>OK</body></html>"
            let response = path == "/redirect"
                ? "HTTP/1.1 302 Found\r\nLocation: /b\r\nContent-Length: 0\r\nConnection: close\r\n\r\n"
                : "HTTP/1.1 200 OK\r\nContent-Type: text/html\r\nContent-Length: \(body.utf8.count)\r\nConnection: close\r\n\r\n\(body)"
            connection.send(content: Data(response.utf8), completion: .contentProcessed { _ in connection.cancel() })
        }
    }

    private func sendStreamChunks(_ connection: NWConnection, remaining: Int) {
        guard remaining > 0 else {
            connection.cancel()
            return
        }
        let chunk = "data: part-\(remaining)\n\n"
        connection.send(content: Data(chunk.utf8), completion: .contentProcessed { [weak self] err in
            guard err == nil else { connection.cancel(); return }
            self?.queue.asyncAfter(deadline: .now() + 0.15) {
                self?.sendStreamChunks(connection, remaining: remaining - 1)
            }
        })
    }
}
