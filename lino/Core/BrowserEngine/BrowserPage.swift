import AppKit
import Combine
import Darwin
import Foundation
import ObjectiveC
@preconcurrency import WebKit

enum BrowserNavigationReadiness {
    case interactive
    case load
}

enum PageFreezeState: Equatable {
    case active
    case suspending
    case frozen
    case resuming
}

enum AgentRuntimeScriptStore {
    static let readyMessageName = "__linoAgentReady"
    private static let lock = NSLock()
    private static var cachedSource: String?

    static func precompile() {
        _ = runtimeSource()
    }

    static func runtimeSource() -> String? {
        lock.lock()
        if let cachedSource {
            lock.unlock()
            return cachedSource
        }
        lock.unlock()

        guard let url = Bundle.main.url(forResource: "agent-runtime", withExtension: "js"),
              let source = try? String(contentsOf: url, encoding: .utf8)
        else {
            return nil
        }
        lock.lock()
        cachedSource = source
        lock.unlock()
        return source
    }

    static func domReadyScriptSource() -> String {
        """
        (function(){
            try {
                const isMain = (window === window.top);
                const href = String(location.href || '');
                if (!isMain) {
                    if (!href || href === 'about:blank' || href.startsWith('javascript:')) return;
                    const host = String(location.hostname || '').toLowerCase();
                    if (host.includes('challenges.cloudflare.com') || host.includes('hcaptcha.com') || host.includes('recaptcha.net')) return;
                }
                if (window.webkit && window.webkit.messageHandlers && window.webkit.messageHandlers.\(readyMessageName)) {
                    window.webkit.messageHandlers.\(readyMessageName).postMessage({
                        isMain,
                        url: href,
                        title: String(document.title || ''),
                        origin: String(location.origin || '')
                    });
                }
            } catch (_) {}
        })();
        """
    }
}

/// Prevents `WKUserContentController` from strongly retaining `BrowserPage`.
private final class WeakScriptMessageHandler: NSObject, WKScriptMessageHandler {
    weak var target: BrowserPage?

    init(target: BrowserPage) {
        self.target = target
        super.init()
    }

    func userContentController(_ userContentController: WKUserContentController, didReceive message: WKScriptMessage) {
        target?.handleScriptMessage(message)
    }
}

/// Prevents `WKUserContentController` from strongly retaining `BrowserPage` for reply-capable autofill handlers.
private final class WeakScriptMessageHandlerWithReply: NSObject, WKScriptMessageHandlerWithReply {
    weak var target: BrowserPage?

    init(target: BrowserPage) {
        self.target = target
        super.init()
    }

    func userContentController(
        _ userContentController: WKUserContentController,
        didReceive message: WKScriptMessage,
        replyHandler: @escaping @MainActor (Any?, String?) -> Void
    ) {
        guard let target else {
            replyHandler("{}", nil)
            return
        }
        if message.name == PasskeyScriptBuilder.messageHandlerName {
            target.handlePasskeyScriptMessage(message, replyHandler: replyHandler)
            return
        }
        if message.name == UserscriptRuntimeBuilder.messageHandlerName {
            target.handleUserscriptScriptMessage(message, replyHandler: replyHandler)
            return
        }
        target.handleAutofillScriptMessage(message, replyHandler: replyHandler)
    }
}

private final class WeakBrowserPageBox {
    weak var page: BrowserPage?
    init(_ page: BrowserPage) {
        self.page = page
    }
}

/// Custom `WKWebView` subclass that provides lightweight horizontal back/forward trackpad
/// navigation gestures without enabling `WKWebView.allowsBackForwardNavigationGestures`,
/// avoiding WebKit's synchronous `recordAutomaticNavigationSnapshot()` (`_CGSHWCaptureWindowListToIOSurface`
/// + `Metal waitUntilScheduled`) main-thread stalls (~70-85 ms) on every SPA `history.pushState`.
private final class LinoWKWebView: WKWebView {
    /// Adapted from `the-ora/browser` `BrowserWebView`: recently used warm tabs stay attached
    /// (hidden) inside `BrowserPageHostView` for instant tab switches and native scroll preservation.
    /// While `receivesPointerEvents` is false, ignore AppKit tracking-area mouse/cursor/tooltip
    /// events so hidden warm tabs never fight the visible page over tooltips or cursors.
    var receivesPointerEvents = true {
        didSet {
            guard receivesPointerEvents != oldValue else { return }
            if !receivesPointerEvents {
                removeAllToolTips()
            }
        }
    }
    var handlesBackForwardSwipeGestures = true
    var onSwipeNavigate: ((_ isBack: Bool) -> Void)?
    var onScrollActivityChanged: ((_ isScrolling: Bool) -> Void)?
    var onPointerExited: (() -> Void)?
    var hoveredLinkURLProvider: (() -> String?)?
    var onOpenLinkInSplitView: ((_ url: URL) -> Void)?
    private(set) var isActivelyScrolling = false
    private var scrollSettleWorkItem: DispatchWorkItem?
    private var scrollSettleDeadline: CFAbsoluteTime = 0
    private var scrollWatchdogWorkItem: DispatchWorkItem?
    private var lastScrollEventTime: CFAbsoluteTime = 0
    private var horizontalSwipeAccumX: CGFloat = 0
    private var horizontalSwipeAccumY: CGFloat = 0
    private var trackingHorizontalSwipe = false

    override init(frame: CGRect, configuration: WKWebViewConfiguration) {
        super.init(frame: frame, configuration: configuration)
        // Ensure Finder and promised-file drags hit WKWebView directly without requiring a permanent
        // transparent overlay CALayer above the web viewport during scrolling.
        registerForDraggedTypes(Array(Set(registeredDraggedTypes + FileDropOverlayView.fileTypes)))
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) {
        fatalError("init(coder:) has not been implemented")
    }

    deinit {
        scrollSettleWorkItem?.cancel()
        scrollWatchdogWorkItem?.cancel()
    }

    override func draggingEntered(_ sender: any NSDraggingInfo) -> NSDragOperation {
        let answer = super.draggingEntered(sender)
        guard FileDropOverlayView.hasFileURL(sender.draggingPasteboard.types) else { return answer }
        return FileDropOverlayView.operationForPageForward(
            webKitAnswer: answer,
            sourceMask: sender.draggingSourceOperationMask
        )
    }

    override func draggingUpdated(_ sender: any NSDraggingInfo) -> NSDragOperation {
        let answer = super.draggingUpdated(sender)
        guard FileDropOverlayView.hasFileURL(sender.draggingPasteboard.types) else { return answer }
        return FileDropOverlayView.operationForPageForward(
            webKitAnswer: answer,
            sourceMask: sender.draggingSourceOperationMask
        )
    }

    override func prepareForDragOperation(_ sender: any NSDraggingInfo) -> Bool {
        let answer = super.prepareForDragOperation(sender)
        guard FileDropOverlayView.hasFileURL(sender.draggingPasteboard.types) else { return answer }
        return FileDropOverlayView.acceptPrepareForPageForward(hasWebView: true)
    }

    func cancelScrollTracking() {
        scrollSettleWorkItem?.cancel()
        scrollSettleWorkItem = nil
        scrollWatchdogWorkItem?.cancel()
        scrollWatchdogWorkItem = nil
        isActivelyScrolling = false
    }

    private func endScrollActivityIfNeeded() {
        scrollSettleWorkItem?.cancel()
        scrollSettleWorkItem = nil
        scrollWatchdogWorkItem?.cancel()
        scrollWatchdogWorkItem = nil
        guard isActivelyScrolling else { return }
        isActivelyScrolling = false
        onScrollActivityChanged?(false)
    }

    private func armScrollWatchdog() {
        scrollWatchdogWorkItem?.cancel()
        let item = DispatchWorkItem { [weak self] in
            guard let self else { return }
            self.scrollWatchdogWorkItem = nil
            guard self.isActivelyScrolling else { return }
            let elapsed = CFAbsoluteTimeGetCurrent() - self.lastScrollEventTime
            if elapsed >= 1.2 {
                self.endScrollActivityIfNeeded()
            } else {
                self.armScrollWatchdog()
            }
        }
        scrollWatchdogWorkItem = item
        DispatchQueue.main.asyncAfter(deadline: .now() + 1.25, execute: item)
    }

    private func beginScrollActivity(cancelSettle: Bool = true) {
        lastScrollEventTime = CFAbsoluteTimeGetCurrent()
        if cancelSettle, let item = scrollSettleWorkItem {
            item.cancel()
            scrollSettleWorkItem = nil
        }
        guard !isActivelyScrolling else { return }
        isActivelyScrolling = true
        armScrollWatchdog()
        onScrollActivityChanged?(true)
    }

    private func scheduleScrollSettle(after delay: TimeInterval) {
        let targetDeadline = CFAbsoluteTimeGetCurrent() + delay
        if scrollSettleWorkItem != nil, targetDeadline >= scrollSettleDeadline {
            // Extend deadline in place without cancelling/reallocating a DispatchWorkItem on every wheel notch.
            scrollSettleDeadline = targetDeadline
            return
        }
        scrollSettleWorkItem?.cancel()
        scrollSettleDeadline = targetDeadline
        let item = DispatchWorkItem { [weak self] in
            guard let self else { return }
            self.scrollSettleWorkItem = nil
            guard self.isActivelyScrolling else { return }
            let remaining = self.scrollSettleDeadline - CFAbsoluteTimeGetCurrent()
            if remaining > 0.015 {
                self.scheduleScrollSettle(after: remaining)
                return
            }
            self.scrollWatchdogWorkItem?.cancel()
            self.scrollWatchdogWorkItem = nil
            self.isActivelyScrolling = false
            self.onScrollActivityChanged?(false)
        }
        scrollSettleWorkItem = item
        DispatchQueue.main.asyncAfter(deadline: .now() + delay, execute: item)
    }

    private func updateScrollActivity(for event: NSEvent) {
        let phase = event.phase
        let momentum = event.momentumPhase
        if !phase.isEmpty || !momentum.isEmpty {
            if phase.contains(.began) || phase.contains(.changed)
                || momentum.contains(.began) || momentum.contains(.changed)
            {
                beginScrollActivity()
            } else if momentum.contains(.ended) || momentum.contains(.cancelled) {
                if isActivelyScrolling {
                    scheduleScrollSettle(after: 0.05)
                }
            } else if phase.contains(.ended) || phase.contains(.cancelled) {
                if isActivelyScrolling {
                    // Wait briefly for momentum .began before declaring scroll settled.
                    scheduleScrollSettle(after: 0.22)
                }
            }
        } else if event.scrollingDeltaX != 0 || event.scrollingDeltaY != 0 {
            // Discrete mouse wheel tick: keep rolling settle timer alive without reallocating per notch.
            beginScrollActivity(cancelSettle: false)
            scheduleScrollSettle(after: 0.22)
        }
    }

    override func hitTest(_ point: NSPoint) -> NSView? {
        receivesPointerEvents ? super.hitTest(point) : nil
    }

    override func mouseMoved(with event: NSEvent) {
        guard receivesPointerEvents else { return }
        super.mouseMoved(with: event)
    }

    override func mouseEntered(with event: NSEvent) {
        guard receivesPointerEvents else { return }
        super.mouseEntered(with: event)
    }

    override func mouseExited(with event: NSEvent) {
        guard receivesPointerEvents else { return }
        super.mouseExited(with: event)
        onPointerExited?()
    }

    override func cursorUpdate(with event: NSEvent) {
        guard receivesPointerEvents else { return }
        super.cursorUpdate(with: event)
    }

    override func addToolTip(
        _ rect: NSRect,
        owner: Any,
        userData data: UnsafeMutableRawPointer?
    ) -> NSView.ToolTipTag {
        guard receivesPointerEvents else { return 0 }
        return super.addToolTip(rect, owner: owner, userData: data)
    }

    override func willOpenMenu(_ menu: NSMenu, with event: NSEvent) {
        super.willOpenMenu(menu, with: event)
        guard let rawURL = hoveredLinkURLProvider?(),
              let url = URL(string: rawURL),
              let scheme = url.scheme?.lowercased(),
              scheme == "http" || scheme == "https"
        else {
            return
        }
        guard let linkItemIndex = menu.items.firstIndex(where: { item in
            let raw = item.identifier?.rawValue ?? ""
            return raw == "WKMenuItemIdentifierOpenLinkInNewWindow"
                || raw == "WKMenuItemIdentifierOpenLink"
        }) else {
            return
        }
        let splitItem = NSMenuItem(
            title: L10n.string("Open Link in Split View"),
            action: #selector(handleOpenLinkInSplitViewMenuItem(_:)),
            keyEquivalent: ""
        )
        splitItem.target = self
        splitItem.representedObject = url
        menu.insertItem(splitItem, at: linkItemIndex + 1)
    }

    @objc private func handleOpenLinkInSplitViewMenuItem(_ sender: NSMenuItem) {
        guard let url = sender.representedObject as? URL else { return }
        onOpenLinkInSplitView?(url)
    }

    override func viewDidMoveToWindow() {
        super.viewDidMoveToWindow()
        if window == nil {
            endScrollActivityIfNeeded()
            onPointerExited?()
        }
    }

    override func swipe(with event: NSEvent) {
        guard handlesBackForwardSwipeGestures else {
            super.swipe(with: event)
            return
        }
        if event.deltaX > 0, canGoBack {
            if let onSwipeNavigate {
                onSwipeNavigate(true)
            } else {
                goBack()
            }
        } else if event.deltaX < 0, canGoForward {
            if let onSwipeNavigate {
                onSwipeNavigate(false)
            } else {
                goForward()
            }
        } else {
            super.swipe(with: event)
        }
    }

    override func scrollWheel(with event: NSEvent) {
        super.scrollWheel(with: event)
        updateScrollActivity(for: event)
        // Skip swipe-gesture checks on momentum/discrete events (~80% of trackpad scroll frames).
        guard !event.phase.isEmpty,
              handlesBackForwardSwipeGestures,
              event.hasPreciseScrollingDeltas
        else {
            return
        }

        switch event.phase {
        case .began:
            // Query WindowServer/defaults swipe setting once per gesture instead of 120Hz on .changed.
            guard NSEvent.isSwipeTrackingFromScrollEventsEnabled else {
                trackingHorizontalSwipe = false
                return
            }
            trackingHorizontalSwipe = true
            horizontalSwipeAccumX = event.scrollingDeltaX
            horizontalSwipeAccumY = event.scrollingDeltaY
        case .changed:
            guard trackingHorizontalSwipe else { return }
            horizontalSwipeAccumX += event.scrollingDeltaX
            horizontalSwipeAccumY += event.scrollingDeltaY
            if abs(horizontalSwipeAccumY) > 40 && abs(horizontalSwipeAccumY) > abs(horizontalSwipeAccumX) {
                trackingHorizontalSwipe = false
            }
        case .ended:
            guard trackingHorizontalSwipe else { return }
            trackingHorizontalSwipe = false
            let dx = horizontalSwipeAccumX
            let dy = horizontalSwipeAccumY
            horizontalSwipeAccumX = 0
            horizontalSwipeAccumY = 0

            guard abs(dx) >= 120, abs(dx) > abs(dy) * 2.2 else { return }
            let wantsBack = dx > 0
            guard wantsBack ? canGoBack : canGoForward else { return }
            // Only navigate if the document itself is at the corresponding horizontal scroll edge.
            evaluateJavaScript(
                "(function(){var e=document.scrollingElement||document.documentElement;if(!e)return 0;return \(wantsBack ? "e.scrollLeft" : "Math.max(0,e.scrollWidth-e.clientWidth-e.scrollLeft)");})()"
            ) { [weak self] result, _ in
                guard let self else { return }
                let remaining = (result as? NSNumber)?.doubleValue ?? 0
                guard remaining <= 2 else { return }
                if wantsBack {
                    if let onSwipeNavigate = self.onSwipeNavigate {
                        onSwipeNavigate(true)
                    } else {
                        self.goBack()
                    }
                } else {
                    if let onSwipeNavigate = self.onSwipeNavigate {
                        onSwipeNavigate(false)
                    } else {
                        self.goForward()
                    }
                }
            }
        case .cancelled:
            trackingHorizontalSwipe = false
            horizontalSwipeAccumX = 0
            horizontalSwipeAccumY = 0
        default:
            break
        }
    }
}

final class BrowserPage: NSObject, WKNavigationDelegate, WKUIDelegate {
    static let agentWorldName = "lino.agent"
    static let agentWorld = WKContentWorld.world(name: agentWorldName)
    static let autofillWorldName = "lino.autofill"
    static let autofillWorld = WKContentWorld.world(name: autofillWorldName)
    static let userscriptWorld = WKContentWorld.world(name: UserscriptRuntimeBuilder.worldName)
    static let minimumPageZoom: CGFloat = 0.25
    static let maximumPageZoom: CGFloat = 4.0
    static let zoomSteps: [CGFloat] = [
        0.25, 0.33, 0.50, 0.67, 0.75, 0.80, 0.90,
        1.00,
        1.10, 1.25, 1.50, 1.75, 2.00, 2.50, 3.00, 4.00
    ]
    private static let pageRegistryLock = NSLock()
    private static var pagesByWebViewID: [ObjectIdentifier: WeakBrowserPageBox] = [:]
    private static let staticUserScriptCacheLock = NSLock()
    private static var staticUserScriptCache: [StaticUserScriptKey: WKUserScript] = [:]
    private static let isRedirectSelector = NSSelectorFromString("_isRedirect")
    private static let isClosedSelector = NSSelectorFromString("_isClosed")
    private static let absoluteLinkURLSelector = NSSelectorFromString("absoluteLinkURL")
    private static let webProcessIdentifierSelector = NSSelectorFromString("_webProcessIdentifier")
    private static let webProcessIsResponsiveSelector = NSSelectorFromString("_webProcessIsResponsive")
    private static let networkRequestsInProgressSelector = NSSelectorFromString("_networkRequestsInProgress")
    private static let globalPrivacyControlSelector = NSSelectorFromString("setGlobalPrivacyControlEnabled:")

    private struct StaticUserScriptKey: Hashable {
        let source: String
        let injectionTime: BrowserUserScriptInjectionTime
        let forMainFrameOnly: Bool
    }

    weak var delegate: BrowserPageDelegate?
    var ownerTabID: UUID?

    let processTimeZoneOverride: String?
    private let spaceID: UUID
    private let profile: BrowserEngineProfile
    private var pageConfiguration: BrowserPageConfiguration
    private let webView: WKWebView
    private let ownsUserContentController: Bool
    private let isPopupPage: Bool
    private let autofillSecret = UUID().uuidString
    private var registeredMessageNames: [String] = []
    private var registeredAutofillMessageNames: [String] = []
    private var hasRegisteredPasskeyHandler = false
    private var hasRegisteredAgentReadyHandler = false
    private var hasRegisteredUserscriptHandler = false
    private let userscriptStore: UserscriptStore
    private var userscriptsDidChangeObserver: NSObjectProtocol?
    private var userscriptStorageDidChangeObserver: NSObjectProtocol?
    private var lastAppliedUserscriptFingerprint: String?
    private(set) var lastInstalledUserscriptCount: Int = 0
    private var activeUserscriptIDs: Set<UUID> = []
    private(set) var userscriptMenuCommands: [UserscriptMenuCommand] = []
    private var acceptLanguageHeader: String?
    private var needsFreshRequestForAcceptLanguage = false
    private var pendingFormOrPostRedirect = false
    private var originalURL: URL?
    private var provisionalRequestURL: URL?
    private(set) var lastCommittedURL: URL?
    private(set) var isDownloadNavigation = false
    private(set) var sslBypassedHosts: Set<String> = []
    private var isReadyForNavigation = false
    private var pendingLoadRequest: URLRequest?
    private var pendingInteractionState: Any?
    private var pendingReload = false
    private(set) var hasActiveRealtimeConnections = false
    private var isBackgroundSuspensionDisabled = false
    private var navigationWaiters: [UUID: (Swift.Result<URL?, Error>) -> Void] = [:]
    private var domReadyWaiters: [UUID: (Swift.Result<URL?, Error>) -> Void] = [:]
    private var isDOMReadyForCurrentNav = false
    private var isNavigationInFlight = false
    private weak var activeNavigation: WKNavigation?
    private var isLiteRuleListDesired = false
    private var isTornDown = false
    private(set) var freezeState: PageFreezeState = .active
    private var resumeRequestedDuringSuspend = false
    private var pendingResumeActions: [() -> Void] = []
    private var freezeTransitionGeneration: UInt64 = 0
    private var freezeWatchdogWorkItem: DispatchWorkItem?
    private var pendingAllowsMagnification: Bool?
    private var pendingDeferredConfiguration: (
        profile: BrowserEngineProfile,
        userScripts: [BrowserUserScript],
        environmentSettings: SpaceEnvironmentSettings,
        userAgent: String?
    )?
    private var pendingUserscriptRebuild = false
    private static let maxInspectedSVGURLsPerNav = 512
    private struct AgentFrameEntry {
        let frameID: String
        let frameInfo: WKFrameInfo
        let url: String
        let title: String
        let origin: String
    }

    private var hasInstalledAgentRuntime = false
    private var agentFrames: [String: AgentFrameEntry] = [:]
    private var agentFrameOrder: [String] = []
    private var nextAgentFrameCounter: Int = 0
    private(set) var navigationGeneration: UInt64 = 0
    private(set) var navigationRequestGeneration: UInt64 = 0

    /// Invalidates deferred work as soon as navigation is requested, before WebKit commits.
    @discardableResult
    func beginNavigationRequest() -> UInt64 {
        navigationRequestGeneration &+= 1
        return navigationRequestGeneration
    }
    private(set) var lastNavigationErrorMessage: String?
    private var currentAdBlockURL: URL?
    private var lastAppliedAdBlockBypass: Bool?
    private var lastAppliedAdBlockFingerprint: String?
    private var hasInstalledInitialUserScripts = false
    private var cachedPageUserScripts: [WKUserScript] = []
    private var cachedChallengeSafePageUserScripts: [WKUserScript] = []
    private var cachedAutofillUserScript: WKUserScript?
    private var cachedPasskeyUserScript: WKUserScript?
    private var cachedAgentUserScripts: [WKUserScript] = []
    private var isChallengeResponseBypassActive = false
    private var lastAppliedChallengeBypass = false
    private var lastMainFrameResponseWasChallenge = false
    private var contentRuleListGeneration: UInt64 = 0
    private var backForwardNavigationToken: UInt64 = 0
    private var pendingBackForwardToken: UInt64?
    private var backForwardDidCommit = false
    private var urlObservation: NSKeyValueObservation?
    private var titleObservation: NSKeyValueObservation?
    private var loadingObservation: NSKeyValueObservation?
    private var canGoBackObservation: NSKeyValueObservation?
    private var canGoForwardObservation: NSKeyValueObservation?
    private var pinchZoomPreferenceCancellable: AnyCancellable?
    private var lastEmittedNavigationState: (url: URL?, isLoading: Bool, canGoBack: Bool, canGoForward: Bool)?
    private var hasDeferredScrollStateUpdate = false
    private var deferredScrollTitle: String?
    private var deferredScrollListenerBody: Any?
    private var scrollSettledCallbacks: [() -> Void] = []
    private var lastNativeHoveredURL: String?
    private var hasCapturedScrollForCurrentHide = false
    private var pendingStaticSVGReplacements: [String: String] = [:]
    private var staticSVGFlushTask: Task<Void, Never>?
    private var isResourceLoadDelegateAttached = false
    private var inspectedSVGURLsForCurrentNav: Set<String> = []

    // Find-in-page state
    private var activeFindQuery: String = ""
    private var activeFindTotalMatches: Int = 0
    private var activeFindOrdinal: Int = 0
    var onFindResult: ((Int, Int, Bool) -> Void)?

    var isPrivate: Bool {
        profile.isPrivate
    }

    var customUserAgent: String? {
        webView.customUserAgent
    }

    init(
        profile: BrowserEngineProfile,
        configuration: BrowserPageConfiguration,
        delegate: BrowserPageDelegate?,
        existingWebView: WKWebView? = nil,
        ownsUserContentController: Bool? = nil,
        initialURL: URL? = nil,
        initialLiteMode: Bool = false,
        userscriptStore: UserscriptStore? = nil
    ) {
        self.spaceID = profile.identifier
        self.profile = profile
        self.pageConfiguration = configuration
        self.delegate = delegate
        self.userscriptStore = userscriptStore ?? MainActor.assumeIsolated { UserscriptStore.shared }
        self.acceptLanguageHeader = configuration.environmentSettings.acceptLanguageHeader
        self.processTimeZoneOverride = BrowserEngine.normalizedTimeZoneOverride(
            configuration.environmentSettings.effectiveTimezone
        )
        self.ownsUserContentController = ownsUserContentController ?? (existingWebView == nil)
        self.isPopupPage = existingWebView != nil
        self.isLiteRuleListDesired = initialLiteMode

        if let existingWebView {
            self.webView = existingWebView
        } else {
            let webConfiguration = WKWebViewConfiguration()
            webConfiguration.websiteDataStore = profile.dataStore
            webConfiguration.processPool = BrowserEngine.shared.processPool(
                isPrivate: profile.isPrivate,
                timeZoneOverride: self.processTimeZoneOverride
            )
            webConfiguration.applicationNameForUserAgent = MacDevicePreset.safariApplicationNameForUserAgent
            webConfiguration.allowsAirPlayForMediaPlayback = configuration.allowsAirPlayForMediaPlayback
            webConfiguration.upgradeKnownHostsToHTTPS = true
            webConfiguration.preferences.setValue(
                configuration.allowsInspectableDebugging,
                forKey: "developerExtrasEnabled"
            )
            webConfiguration.preferences.setValue(
                configuration.allowsPictureInPicture,
                forKey: "allowsPictureInPictureMediaPlayback"
            )
            webConfiguration.preferences.javaScriptCanOpenWindowsAutomatically =
                configuration.allowsJavaScriptWindowsAutomatically
            webConfiguration.preferences.isElementFullscreenEnabled = true
            webConfiguration.preferences.isSiteSpecificQuirksModeEnabled = true
            webConfiguration.preferences.inactiveSchedulingPolicy = .throttle
            webConfiguration.mediaTypesRequiringUserActionForPlayback =
                configuration.mediaPlaybackRequiresUserAction ? .all : []
            Self.applyPerformancePreferences(to: webConfiguration.preferences)
            Self.invokeBoolSetter("_setInvisibleAutoplayNotPermitted:", value: true, on: webConfiguration)
            Self.invokeDoubleSetter("_setIncrementalRenderingSuppressionTimeout:", value: 1.0, on: webConfiguration)
            Self.applyStorageBlockingPolicy(for: configuration.privacySettings.cookiesPolicy, to: webConfiguration.preferences)

            let webpagePreferences = WKWebpagePreferences()
            webpagePreferences.allowsContentJavaScript = configuration.allowsJavaScript
            Self.applyNativePrivacyPolicies(
                environmentSettings: configuration.environmentSettings,
                privacySettings: configuration.privacySettings,
                to: webConfiguration.preferences,
                webpagePreferences: webpagePreferences
            )
            webConfiguration.defaultWebpagePreferences = webpagePreferences

            let contentController = WKUserContentController()
            webConfiguration.userContentController = contentController

            if #available(macOS 15.4, *),
               let extensionController = WebExtensionManager.shared.existingOrNeededController(
                   for: profile.identifier,
                   dataStore: profile.dataStore,
                   isPrivate: profile.isPrivate
               )
            {
                webConfiguration.webExtensionController = extensionController
            }

            let createdWebView = LinoWKWebView(frame: .zero, configuration: webConfiguration)
            createdWebView.handlesBackForwardSwipeGestures = configuration.allowsBackForwardNavigationGestures
            createdWebView.customUserAgent = (configuration.userAgent?.isEmpty == false)
                ? configuration.userAgent
                : MacDevicePreset.defaultSafariUA
            self.webView = createdWebView
        }

        super.init()

        Self.registerPage(self, for: webView)

        if self.ownsUserContentController {
            let contentController = webView.configuration.userContentController
            let weakHandler = WeakScriptMessageHandler(target: self)
            for messageName in configuration.scriptMessageNames {
                contentController.add(weakHandler, name: messageName)
                registeredMessageNames.append(messageName)
            }
            let weakAutofillHandler = WeakScriptMessageHandlerWithReply(target: self)
            for messageName in DuckDuckGoAutofillScriptBuilder.messageHandlerNames {
                contentController.addScriptMessageHandler(
                    weakAutofillHandler,
                    contentWorld: Self.autofillWorld,
                    name: messageName
                )
                registeredAutofillMessageNames.append(messageName)
            }
            contentController.addScriptMessageHandler(
                weakAutofillHandler,
                contentWorld: .page,
                name: PasskeyScriptBuilder.messageHandlerName
            )
            hasRegisteredPasskeyHandler = true
            if !profile.isPrivate {
                contentController.addScriptMessageHandler(
                    weakAutofillHandler,
                    contentWorld: Self.userscriptWorld,
                    name: UserscriptRuntimeBuilder.messageHandlerName
                )
                hasRegisteredUserscriptHandler = true
            }
            self.currentAdBlockURL = initialURL
            self.lastAppliedAdBlockBypass = !configuration.privacySettings.adBlock.enabled
                || configuration.privacySettings.adBlock.isDomainAllowed(for: initialURL)
            rebuildUserScripts(on: contentController, targetURL: initialURL, forceRebuildStatic: true)
            installUserscriptObserversIfNeeded()
        } else if webView.customUserAgent == nil || webView.customUserAgent?.isEmpty == true {
            webView.customUserAgent = (configuration.userAgent?.isEmpty == false)
                ? configuration.userAgent
                : MacDevicePreset.defaultSafariUA
        }

        webView.navigationDelegate = self
        webView.uiDelegate = self
        syncResourceLoadDelegate(for: initialURL)
        webView.allowsMagnification = SettingsStore.shared.pinchToZoomPageEnabled
        // Keep WebKit's built-in gesture snapshotting disabled so SPA `history.pushState`
        // navigations never block the main thread in `_CGSHWCaptureWindowListToIOSurface`;
        // `LinoWKWebView` provides lightweight zero-snapshot trackpad swipe navigation instead.
        webView.allowsBackForwardNavigationGestures = false
        if let linoWebView = webView as? LinoWKWebView {
            linoWebView.handlesBackForwardSwipeGestures = configuration.allowsBackForwardNavigationGestures
            linoWebView.onSwipeNavigate = { [weak self] isBack in
                if isBack {
                    self?.goBack()
                } else {
                    self?.goForward()
                }
            }
            linoWebView.onScrollActivityChanged = { [weak self] isScrolling in
                self?.handleScrollActivityChanged(isScrolling)
            }
            linoWebView.onPointerExited = { [weak self] in
                self?.clearNativeHoverIfNeeded()
            }
            linoWebView.hoveredLinkURLProvider = { [weak self] in
                self?.lastNativeHoveredURL
            }
            linoWebView.onOpenLinkInSplitView = { [weak self] url in
                guard let self else { return }
                self.delegate?.browserPage(self, didRequestOpenInSplitView: url)
            }
        }
        webView.wantsLayer = true
        webView.isInspectable = configuration.allowsInspectableDebugging
        if let layer = webView.layer {
            layer.isOpaque = true
        }
        applyUnderPageBackgroundColor(isDark: Self.isEffectiveDarkAppearance(for: webView))

        pinchZoomPreferenceCancellable = SettingsStore.shared.$pinchToZoomPageEnabled
            .removeDuplicates()
            .receive(on: DispatchQueue.main)
            .sink { [weak self] allowed in
                self?.setAllowsMagnification(allowed)
            }

        installKVOObservers()

        if existingWebView != nil {
            Self.applyPerformancePreferences(to: webView.configuration.preferences)
            Self.applyStorageBlockingPolicy(
                for: configuration.privacySettings.cookiesPolicy,
                to: webView.configuration.preferences
            )
            Self.applyNativePrivacyPolicies(
                environmentSettings: configuration.environmentSettings,
                privacySettings: configuration.privacySettings,
                to: webView.configuration.preferences,
                webpagePreferences: webView.configuration.defaultWebpagePreferences
            )
            if self.ownsUserContentController,
               BrowserPrivacyService.shared.needsContentRuleLists(
                   for: configuration.privacySettings,
                   liteMode: isLiteRuleListDesired
               )
            {
                let contentController = webView.configuration.userContentController
                let rulesGen = nextContentRuleListGeneration()
                let appliedSync = Thread.isMainThread && MainActor.assumeIsolated {
                    BrowserPrivacyService.shared.applyCachedContentRuleListsIfReady(
                        to: contentController,
                        privacySettings: configuration.privacySettings,
                        url: initialURL,
                        liteMode: isLiteRuleListDesired
                    )
                }
                if !appliedSync {
                    BrowserPrivacyService.shared.applyContentRuleLists(
                        to: contentController,
                        privacySettings: configuration.privacySettings,
                        url: initialURL,
                        liteMode: isLiteRuleListDesired,
                        shouldApply: { [weak self] in
                            self?.contentRuleListGeneration == rulesGen
                        }
                    ) {}
                }
            }
            self.isReadyForNavigation = true
            return
        }

        profile.applyAcceptLanguages(acceptLanguageHeader)

        let savedProxies = SettingsStore.shared.savedProxies
        let contentController = webView.configuration.userContentController
        let profileReady = profile.canNavigateImmediately(
            for: configuration.environmentSettings,
            privacySettings: configuration.privacySettings
        )
        let rulesNeedAsync: Bool
        if !BrowserPrivacyService.shared.needsContentRuleLists(
            for: configuration.privacySettings,
            liteMode: isLiteRuleListDesired
        ) {
            rulesNeedAsync = false
        } else if Thread.isMainThread,
                  MainActor.assumeIsolated({
                      BrowserPrivacyService.shared.applyCachedContentRuleListsIfReady(
                          to: contentController,
                          privacySettings: configuration.privacySettings,
                          url: initialURL,
                          liteMode: isLiteRuleListDesired
                      )
                  })
        {
            rulesNeedAsync = false
        } else {
            rulesNeedAsync = true
        }

        if profileReady && !rulesNeedAsync {
            self.isReadyForNavigation = true
            if let initialURL {
                load(URLRequest(url: initialURL))
            }
            return
        }

        if let initialURL {
            load(URLRequest(url: initialURL))
        }

        var proxyDone = false
        var privacyDone = false
        var rulesDone = !rulesNeedAsync
        let markReadyIfAllDone: () -> Void = { [weak self] in
            guard proxyDone, privacyDone, rulesDone, let self else { return }
            if !self.isReadyForNavigation {
                self.isReadyForNavigation = true
                self.flushPendingNavigationIfNeeded()
            }
        }

        profile.applyEnvironmentProxyAsync(
            configuration.environmentSettings,
            savedProxies: savedProxies
        ) {
            proxyDone = true
            markReadyIfAllDone()
        }

        profile.applyCookiePolicyIfNeeded(configuration.privacySettings.cookiesPolicy) {
            privacyDone = true
            markReadyIfAllDone()
        }

        if rulesNeedAsync {
            let initialRulesGeneration = nextContentRuleListGeneration()
            BrowserPrivacyService.shared.applyContentRuleLists(
                to: contentController,
                privacySettings: configuration.privacySettings,
                url: initialURL,
                liteMode: isLiteRuleListDesired,
                shouldApply: { [weak self] in
                    self?.contentRuleListGeneration == initialRulesGeneration
                }
            ) {
                rulesDone = true
                markReadyIfAllDone()
            }
            // Do not stall initial page loads for seconds during one-time cold rule compilation:
            // warm disk lookups finish in ~5-15ms well within this window, while cold compiles still
            // attach as soon as they complete.
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.35) {
                if !rulesDone {
                    rulesDone = true
                    markReadyIfAllDone()
                }
            }
        }
    }

    deinit {
        Self.unregisterPage(for: webView)
        urlObservation?.invalidate()
        titleObservation?.invalidate()
        loadingObservation?.invalidate()
        canGoBackObservation?.invalidate()
        canGoForwardObservation?.invalidate()
        pinchZoomPreferenceCancellable?.cancel()
        if ownsUserContentController {
            let controller = webView.configuration.userContentController
            for name in registeredMessageNames {
                controller.removeScriptMessageHandler(forName: name)
            }
            for name in registeredAutofillMessageNames {
                controller.removeScriptMessageHandler(forName: name, contentWorld: Self.autofillWorld)
            }
            if hasRegisteredPasskeyHandler {
                controller.removeScriptMessageHandler(
                    forName: PasskeyScriptBuilder.messageHandlerName,
                    contentWorld: .page
                )
            }
            if hasRegisteredAgentReadyHandler {
                controller.removeScriptMessageHandler(
                    forName: AgentRuntimeScriptStore.readyMessageName,
                    contentWorld: Self.agentWorld
                )
            }
            if hasRegisteredUserscriptHandler {
                controller.removeScriptMessageHandler(
                    forName: UserscriptRuntimeBuilder.messageHandlerName,
                    contentWorld: Self.userscriptWorld
                )
            }
        }
        removeUserscriptObservers()
        UserscriptXHRService.shared.cancelAll(forPageID: ObjectIdentifier(self))
    }

    private static func registerPage(_ page: BrowserPage, for webView: WKWebView) {
        pageRegistryLock.lock()
        pagesByWebViewID[ObjectIdentifier(webView)] = WeakBrowserPageBox(page)
        pagesByWebViewID = pagesByWebViewID.filter { $0.value.page != nil }
        pageRegistryLock.unlock()
    }

    private static func unregisterPage(for webView: WKWebView) {
        pageRegistryLock.lock()
        pagesByWebViewID.removeValue(forKey: ObjectIdentifier(webView))
        pageRegistryLock.unlock()
    }

    private static func page(for webView: WKWebView) -> BrowserPage? {
        pageRegistryLock.lock()
        let found = pagesByWebViewID[ObjectIdentifier(webView)]?.page
        pageRegistryLock.unlock()
        return found
    }

    private static func isEffectiveDarkAppearance(for view: NSView) -> Bool {
        let appearance = view.window?.effectiveAppearance ?? NSApp?.effectiveAppearance ?? view.effectiveAppearance
        return appearance.bestMatch(from: [.darkAqua, .aqua]) == .darkAqua
    }

    func applyUnderPageBackgroundColor(isDark: Bool) {
        let color = isDark
            ? NSColor(srgbRed: 15.0 / 255.0, green: 14.0 / 255.0, blue: 14.0 / 255.0, alpha: 1.0)
            : NSColor(srgbRed: 1.0, green: 1.0, blue: 1.0, alpha: 1.0)
        if webView.underPageBackgroundColor != color {
            webView.underPageBackgroundColor = color
        }
    }

    var isActivelyScrolling: Bool {
        (webView as? LinoWKWebView)?.isActivelyScrolling ?? false
    }

    /// Runs `action` immediately when idle, or once the active scroll gesture/momentum settles.
    func performWhenNotScrolling(_ action: @escaping () -> Void) {
        guard isActivelyScrolling else {
            action()
            return
        }
        scrollSettledCallbacks.append(action)
    }

    private func clearNativeHoverIfNeeded() {
        guard !isTornDown, lastNativeHoveredURL != nil else { return }
        lastNativeHoveredURL = nil
        delegate?.browserPage(
            self,
            didReceiveScriptMessage: BrowserScriptMessage(name: "linkHover", body: "")
        )
    }

    private func clearDeferredScrollUpdates() {
        hasDeferredScrollStateUpdate = false
        deferredScrollTitle = nil
        deferredScrollListenerBody = nil
        clearNativeHoverIfNeeded()
    }

    private func handleScrollActivityChanged(_ isScrolling: Bool) {
        guard !isTornDown else { return }
        if isScrolling {
            // Clear any visible link-hover pill immediately on scroll start without waiting for JS.
            clearNativeHoverIfNeeded()
            return
        }
        if hasDeferredScrollStateUpdate {
            hasDeferredScrollStateUpdate = false
            emitStateUpdatedIfChanged(from: webView)
        }
        if let deferredTitle = deferredScrollTitle {
            deferredScrollTitle = nil
            if !deferredTitle.isEmpty {
                emitNavigationEvent(
                    phase: .titleUpdated,
                    url: webView.url,
                    title: deferredTitle,
                    progress: webView.estimatedProgress * 100.0,
                    isLoading: webView.isLoading
                )
            }
        }
        if let deferredListener = deferredScrollListenerBody {
            deferredScrollListenerBody = nil
            delegate?.browserPage(
                self,
                didReceiveScriptMessage: BrowserScriptMessage(name: "listener", body: deferredListener)
            )
        }
        if !scrollSettledCallbacks.isEmpty {
            let callbacks = scrollSettledCallbacks
            scrollSettledCallbacks.removeAll()
            for callback in callbacks {
                callback()
            }
        }
    }

    private func emitStateUpdatedIfChanged(from webView: WKWebView) {
        let next = (
            url: webView.url,
            isLoading: webView.isLoading,
            canGoBack: webView.canGoBack,
            canGoForward: webView.canGoForward
        )
        if let last = lastEmittedNavigationState,
           last.url == next.url,
           last.isLoading == next.isLoading,
           last.canGoBack == next.canGoBack,
           last.canGoForward == next.canGoForward
        {
            return
        }
        // Coalesce mid-scroll same-host SPA `history.replaceState` KVO updates (e.g. Discourse/X/ChatGPT)
        // until scrolling settles so SwiftData `@Model` mutations and SwiftUI `URLBar` rebuilds never hitch scroll frames.
        if isActivelyScrolling,
           !next.isLoading,
           let last = lastEmittedNavigationState,
           !last.isLoading,
           last.canGoBack == next.canGoBack,
           last.canGoForward == next.canGoForward,
           let lastHost = last.url?.host?.lowercased(),
           let nextHost = next.url?.host?.lowercased(),
           lastHost == nextHost
        {
            hasDeferredScrollStateUpdate = true
            return
        }
        hasDeferredScrollStateUpdate = false
        lastEmittedNavigationState = next
        emitNavigationEvent(
            phase: .stateUpdated,
            url: next.url,
            title: webView.title,
            progress: webView.estimatedProgress * 100.0,
            isLoading: next.isLoading
        )
    }

    private func installKVOObservers() {
        urlObservation = webView.observe(\.url, options: [.new]) { [weak self] webView, _ in
            self?.emitStateUpdatedIfChanged(from: webView)
        }

        titleObservation = webView.observe(\.title, options: [.new]) { [weak self] webView, _ in
            guard let self, let title = webView.title, !title.isEmpty else { return }
            if self.isActivelyScrolling, !webView.isLoading {
                self.deferredScrollTitle = title
                return
            }
            self.deferredScrollTitle = nil
            self.emitNavigationEvent(
                phase: .titleUpdated,
                url: webView.url,
                title: title,
                progress: webView.estimatedProgress * 100.0,
                isLoading: webView.isLoading
            )
        }

        loadingObservation = webView.observe(\.isLoading, options: [.new]) { [weak self] webView, _ in
            self?.emitStateUpdatedIfChanged(from: webView)
        }

        canGoBackObservation = webView.observe(\.canGoBack, options: [.new]) { [weak self] webView, _ in
            self?.emitStateUpdatedIfChanged(from: webView)
        }

        canGoForwardObservation = webView.observe(\.canGoForward, options: [.new]) { [weak self] webView, _ in
            self?.emitStateUpdatedIfChanged(from: webView)
        }
    }

    private static let challengeBypassedScriptNames: Set<String> = [
        "lino-space-environment",
        "lino-fingerprinting-protection"
    ]

    static func isAntiBotChallengeResponse(_ response: URLResponse) -> Bool {
        guard let http = response as? HTTPURLResponse else { return false }
        let cfMitigated = http.value(forHTTPHeaderField: "cf-mitigated")?.lowercased() ?? ""
        if cfMitigated.contains("challenge")
            && (http.statusCode == 403 || http.statusCode == 503 || http.statusCode == 429)
        {
            return true
        }
        let awsWaf = http.value(forHTTPHeaderField: "x-amzn-waf-action")?.lowercased() ?? ""
        if (awsWaf == "challenge" || awsWaf == "captcha")
            && (http.statusCode == 202 || http.statusCode == 405 || http.statusCode == 403)
        {
            return true
        }
        let dataDome = http.value(forHTTPHeaderField: "x-datadome")?.lowercased() ?? ""
        if dataDome == "protected" && (http.statusCode == 403 || http.statusCode == 401) {
            return true
        }
        if (http.statusCode == 403 || http.statusCode == 503),
           let url = http.url
        {
            let server = http.value(forHTTPHeaderField: "server")?.lowercased() ?? ""
            let pathLower = url.path.lowercased()
            let pathSegments = pathLower.split(separator: "/")
            let queryLower = (url.query ?? "").lowercased()
            let isChallengePath = pathSegments.contains("challenge")
                || pathSegments.contains("captcha")
                || pathLower.contains("/cdn-cgi/")
                || queryLower.contains("__cf_chl")
                || queryLower.contains("cf_chl_")
            if isChallengePath && (server.contains("cloudflare") || http.value(forHTTPHeaderField: "cf-ray") != nil) {
                return true
            }
        }
        return false
    }

    private func buildStaticPageUserScripts(_ scripts: [BrowserUserScript]) -> [WKUserScript] {
        scripts.map { script in
            let key = StaticUserScriptKey(
                source: script.source,
                injectionTime: script.injectionTime,
                forMainFrameOnly: script.forMainFrameOnly
            )
            Self.staticUserScriptCacheLock.lock()
            if let cached = Self.staticUserScriptCache[key] {
                Self.staticUserScriptCacheLock.unlock()
                return cached
            }
            Self.staticUserScriptCacheLock.unlock()

            let built = WKUserScript(
                source: script.source,
                injectionTime: mapInjectionTime(script.injectionTime),
                forMainFrameOnly: script.forMainFrameOnly,
                in: .page
            )
            Self.staticUserScriptCacheLock.lock()
            if Self.staticUserScriptCache.count >= 64 {
                Self.staticUserScriptCache.removeAll(keepingCapacity: true)
            }
            Self.staticUserScriptCache[key] = built
            Self.staticUserScriptCacheLock.unlock()
            return built
        }
    }

    private func ensureCachedAgentUserScripts(on contentController: WKUserContentController) -> [WKUserScript] {
        let agentWorld = Self.agentWorld
        if !hasRegisteredAgentReadyHandler {
            let weakHandler = WeakScriptMessageHandler(target: self)
            contentController.add(weakHandler, contentWorld: agentWorld, name: AgentRuntimeScriptStore.readyMessageName)
            hasRegisteredAgentReadyHandler = true
        }
        if !cachedAgentUserScripts.isEmpty {
            return cachedAgentUserScripts
        }
        var built: [WKUserScript] = []
        if let runtimeSource = AgentRuntimeScriptStore.runtimeSource() {
            built.append(
                WKUserScript(
                    source: runtimeSource,
                    injectionTime: .atDocumentEnd,
                    forMainFrameOnly: false,
                    in: agentWorld
                )
            )
        }
        built.append(
            WKUserScript(
                source: AgentRuntimeScriptStore.domReadyScriptSource(),
                injectionTime: .atDocumentEnd,
                forMainFrameOnly: false,
                in: agentWorld
            )
        )
        cachedAgentUserScripts = built
        return built
    }

    private func installAgentUserScripts(on contentController: WKUserContentController) {
        for script in ensureCachedAgentUserScripts(on: contentController) {
            contentController.addUserScript(script)
        }
    }

    private static func isRedirectNavigation(_ action: WKNavigationAction) -> Bool {
        let selector = isRedirectSelector
        guard let method = class_getInstanceMethod(type(of: action), selector) else { return false }
        typealias GetterFn = @convention(c) (AnyObject, Selector) -> Bool
        let fn = unsafeBitCast(method_getImplementation(method), to: GetterFn.self)
        return fn(action, selector)
    }

    static func needsAcceptLanguageReissue(
        request: URLRequest,
        navigationType: WKNavigationType,
        currentURL: URL?,
        acceptLanguage: String,
        isPostOrChallengeRedirect: Bool = false,
        isPopup: Bool = false,
        isRedirect: Bool = false
    ) -> Bool {
        // Canceling and re-issuing via webView.load() turns a popup or server redirect into a
        // browser-initiated navigation, which severs window.opener and strips Sec-Fetch-Site/Referer.
        guard !isPopup,
              !isRedirect,
              !isPostOrChallengeRedirect,
              let url = request.url,
              url.scheme == "http" || url.scheme == "https",
              (request.httpMethod ?? "GET") == "GET",
              request.httpBody == nil,
              navigationType != .backForward,
              navigationType != .reload,
              navigationType != .formSubmitted,
              navigationType != .formResubmitted,
              request.value(forHTTPHeaderField: "Accept-Language") != acceptLanguage
        else { return false }
        // Never cancel anti-bot / challenge redirects or handshakes (canceling drops Sec-Fetch-Site / Referer).
        let isChallengeURL: (URL) -> Bool = { candidate in
            let hostLower = (candidate.host ?? "").lowercased()
            let pathLower = candidate.path.lowercased()
            let queryLower = (candidate.query ?? "").lowercased()
            let pathSegments = pathLower.split(separator: "/")
            return pathLower.contains("/cdn-cgi/")
                || pathSegments.contains("challenge")
                || pathSegments.contains("captcha")
                || pathSegments.contains("turnstile")
                || queryLower.contains("__cf_chl")
                || queryLower.contains("cf_chl_")
                || queryLower.contains("cf-turnstile")
                || hostLower == "challenges.cloudflare.com"
                || hostLower.hasSuffix(".challenges.cloudflare.com")
                || hostLower == "hcaptcha.com"
                || hostLower.hasSuffix(".hcaptcha.com")
                || hostLower == "recaptcha.net"
                || hostLower.hasSuffix(".recaptcha.net")
        }
        if isChallengeURL(url) || (currentURL.map(isChallengeURL) ?? false) {
            return false
        }
        // Same-document fragment jumps and same-URL JS refreshes (e.g. post-challenge reload) must not be canceled.
        if let currentURL,
           var a = URLComponents(url: url, resolvingAgainstBaseURL: false),
           var b = URLComponents(url: currentURL, resolvingAgainstBaseURL: false)
        {
            a.fragment = nil
            b.fragment = nil
            if a == b { return false }
        }
        return true
    }

    private func nextContentRuleListGeneration() -> UInt64 {
        contentRuleListGeneration &+= 1
        return contentRuleListGeneration
    }

    private func buildAutofillUserScript() -> WKUserScript? {
        let settings = SettingsStore.shared
        let isEnabled = settings.passwordsEnabled
            && (settings.passwordAutofillEnabled || settings.passwordSavePromptsEnabled)
            && !isPrivate
        guard isEnabled else {
            return nil
        }
        // Inject only the ~1 KB sentinel script into pages/iframes; the 804 KB DuckDuckGo runtime
        // is evaluated on demand via `linoRequestAutofillRuntime` only when a frame has login fields
        // or the user focuses an eligible input.
        let loaderSource = DuckDuckGoAutofillScriptBuilder.buildLoaderScript(secret: autofillSecret)
        return WKUserScript(
            source: loaderSource,
            injectionTime: .atDocumentEnd,
            forMainFrameOnly: false,
            in: Self.autofillWorld
        )
    }

    private func buildAutofillRuntimeSource() -> String? {
        let settings = SettingsStore.shared
        guard settings.passwordsEnabled, !isPrivate else {
            return nil
        }
        return DuckDuckGoAutofillScriptBuilder.buildScript(
            secret: autofillSecret,
            isEnabled: true,
            isAutofillEnabled: settings.passwordAutofillEnabled,
            isSaveEnabled: settings.passwordSavePromptsEnabled
        )
    }

    private func rebuildUserScripts(
        on contentController: WKUserContentController,
        targetURL: URL?,
        forceRebuildStatic: Bool = false
    ) {
        let nextAdvanced: (scripts: [WKUserScript], fingerprint: String)? = if let targetURL {
            switch AdBlockEngine.shared.cachedAdvancedUserScriptsIfReady(
                for: targetURL,
                privacySettings: pageConfiguration.privacySettings
            ) {
            case .hit(let cached):
                cached
            case .miss:
                nil
            }
        } else {
            nil
        }
        applyUserScripts(
            on: contentController,
            nextAdvanced: nextAdvanced,
            forceRebuildStatic: forceRebuildStatic
        )
    }

    private func applyUserScripts(
        on contentController: WKUserContentController,
        nextAdvanced: (scripts: [WKUserScript], fingerprint: String)?,
        forceRebuildStatic: Bool = false
    ) {
        if forceRebuildStatic || !hasInstalledInitialUserScripts {
            cachedPageUserScripts = buildStaticPageUserScripts(pageConfiguration.userScripts)
            cachedChallengeSafePageUserScripts = buildStaticPageUserScripts(
                pageConfiguration.userScripts.filter { script in
                    guard let name = script.name else { return true }
                    return !Self.challengeBypassedScriptNames.contains(name)
                }
            )
            cachedAutofillUserScript = buildAutofillUserScript()
            cachedPasskeyUserScript = SettingsStore.shared.passkeyInterceptionEnabled
                ? PasskeyScriptBuilder.userScript(platformAvailable: LinoPasskeyAuthenticator.cachedPlatformAuthenticatorAvailable())
                : nil
        }

        let nextFingerprint = isChallengeResponseBypassActive ? nil : nextAdvanced?.fingerprint
        let targetURLForUserscripts = currentAdBlockURL ?? webView.url
        let nextUserscriptMatch = MainActor.assumeIsolated {
            UserscriptRuntimeBuilder.matchedFingerprint(
                for: targetURLForUserscripts,
                spaceID: spaceID,
                isPrivate: isPrivate,
                isChallengeBypassActive: isChallengeResponseBypassActive,
                store: userscriptStore
            )
        }
        let nextUserscriptFingerprint = nextUserscriptMatch?.fingerprint

        // Fast path: skip removeAllUserScripts() + XPC re-upload + userscript wrapper builds whenever
        // the effective script set is unchanged.
        if hasInstalledInitialUserScripts,
           !forceRebuildStatic,
           isChallengeResponseBypassActive == lastAppliedChallengeBypass,
           nextFingerprint == lastAppliedAdBlockFingerprint,
           nextUserscriptFingerprint == lastAppliedUserscriptFingerprint
        {
            return
        }

        let nextUserscripts: (scripts: [WKUserScript], fingerprint: String)? = if nextUserscriptMatch != nil {
            MainActor.assumeIsolated {
                UserscriptRuntimeBuilder.buildUserScripts(
                    for: targetURLForUserscripts,
                    spaceID: spaceID,
                    isPrivate: isPrivate,
                    isChallengeBypassActive: isChallengeResponseBypassActive,
                    world: Self.userscriptWorld,
                    store: userscriptStore
                )
            }
        } else {
            nil
        }

        lastAppliedChallengeBypass = isChallengeResponseBypassActive
        lastAppliedAdBlockFingerprint = nextFingerprint
        lastAppliedUserscriptFingerprint = nextUserscripts?.fingerprint
        hasInstalledInitialUserScripts = true

        contentController.removeAllUserScripts()
        let activePageScripts = isChallengeResponseBypassActive ? cachedChallengeSafePageUserScripts : cachedPageUserScripts
        for script in activePageScripts {
            contentController.addUserScript(script)
        }
        if let autofillScript = cachedAutofillUserScript {
            contentController.addUserScript(autofillScript)
        }
        if !isChallengeResponseBypassActive {
            if let passkeyScript = cachedPasskeyUserScript {
                contentController.addUserScript(passkeyScript)
            }
            if let advancedScripts = nextAdvanced?.scripts {
                for script in advancedScripts {
                    contentController.addUserScript(script)
                }
            }
            if let userScripts = nextUserscripts?.scripts {
                for script in userScripts {
                    contentController.addUserScript(script)
                }
                lastInstalledUserscriptCount = userScripts.count
                activeUserscriptIDs = nextUserscriptMatch?.matchedIDs ?? []
            } else {
                lastInstalledUserscriptCount = 0
                activeUserscriptIDs.removeAll()
            }
        } else {
            lastInstalledUserscriptCount = 0
            activeUserscriptIDs.removeAll()
        }
        if hasInstalledAgentRuntime {
            installAgentUserScripts(on: contentController)
        }
    }

    /// Hot-swaps user scripts, UA, privacy rule lists, and proxy settings on a live WKWebView.
    func applyUpdatedConfiguration(
        profile: BrowserEngineProfile,
        userScripts: [BrowserUserScript],
        environmentSettings: SpaceEnvironmentSettings,
        userAgent: String?,
        completion: (() -> Void)? = nil
    ) {
        let privacySettings = SettingsStore.shared.privacySettings(for: profile.identifier)
        let inspectable = SettingsStore.shared.webInspectorEnabled
        let newAcceptLanguage = environmentSettings.acceptLanguageHeader
        if newAcceptLanguage != acceptLanguageHeader {
            needsFreshRequestForAcceptLanguage = true
        }
        acceptLanguageHeader = newAcceptLanguage

        let effectiveUA = (userAgent?.isEmpty == false) ? userAgent : pageConfiguration.userAgent

        pageConfiguration = BrowserPageConfiguration(
            userAgent: effectiveUA,
            allowsPictureInPicture: pageConfiguration.allowsPictureInPicture,
            allowsJavaScript: pageConfiguration.allowsJavaScript,
            allowsJavaScriptWindowsAutomatically: pageConfiguration.allowsJavaScriptWindowsAutomatically,
            allowsAirPlayForMediaPlayback: pageConfiguration.allowsAirPlayForMediaPlayback,
            allowsInspectableDebugging: inspectable,
            allowsBackForwardNavigationGestures: pageConfiguration.allowsBackForwardNavigationGestures,
            mediaPlaybackRequiresUserAction: pageConfiguration.mediaPlaybackRequiresUserAction,
            scriptMessageNames: pageConfiguration.scriptMessageNames,
            userScripts: userScripts,
            privacySettings: privacySettings,
            environmentSettings: environmentSettings
        )

        // Defer live WKWebView / WKUserContentController mutations on deep-frozen tabs until resume
        // so AdBlock auto-updates or settings changes never wake compressed background processes.
        if freezeState != .active {
            pendingDeferredConfiguration = (profile, userScripts, environmentSettings, effectiveUA)
            completion?()
            return
        }
        pendingDeferredConfiguration = nil
        pendingUserscriptRebuild = false

        webView.customUserAgent = effectiveUA
        webView.isInspectable = inspectable
        webView.configuration.preferences.setValue(inspectable, forKey: "developerExtrasEnabled")
        Self.applyStorageBlockingPolicy(for: privacySettings.cookiesPolicy, to: webView.configuration.preferences)
        Self.applyNativePrivacyPolicies(
            environmentSettings: environmentSettings,
            privacySettings: privacySettings,
            to: webView.configuration.preferences,
            webpagePreferences: webView.configuration.defaultWebpagePreferences
        )

        let activeURL = currentURL ?? currentAdBlockURL
        let group = DispatchGroup()
        if ownsUserContentController {
            let contentController = webView.configuration.userContentController
            rebuildUserScripts(on: contentController, targetURL: activeURL, forceRebuildStatic: true)
            lastAppliedAdBlockBypass = !privacySettings.adBlock.enabled
                || privacySettings.adBlock.isDomainAllowed(for: activeURL)
            group.enter()
            let rulesGen = nextContentRuleListGeneration()
            BrowserPrivacyService.shared.applyContentRuleLists(
                to: contentController,
                privacySettings: privacySettings,
                url: activeURL,
                liteMode: isLiteRuleListDesired,
                shouldApply: { [weak self] in
                    self?.contentRuleListGeneration == rulesGen
                }
            ) {
                group.leave()
            }
        }

        profile.applyAcceptLanguages(acceptLanguageHeader)
        group.enter()
        profile.applyCookiePolicyIfNeeded(privacySettings.cookiesPolicy) {
            group.leave()
        }
        group.enter()
        profile.applyEnvironmentProxyAsync(
            environmentSettings,
            savedProxies: SettingsStore.shared.savedProxies
        ) {
            group.leave()
        }

        if let completion {
            group.notify(queue: .main, execute: completion)
        }
    }

    var contentView: NSView {
        webView
    }

    var window: NSWindow? {
        webView.window
    }

    var currentURL: URL? {
        webView.url
    }

    var title: String? {
        webView.title
    }

    var canGoBack: Bool {
        webView.canGoBack
    }

    var canGoForward: Bool {
        webView.canGoForward
    }

    var isLoading: Bool {
        webView.isLoading
    }

    var estimatedProgress: Double {
        webView.estimatedProgress
    }

    var pageZoom: CGFloat {
        webView.pageZoom
    }

    var allowsMagnification: Bool {
        webView.allowsMagnification
    }

    var interactionState: Any? {
        get { pendingInteractionState ?? webView.interactionState }
        set {
            guard !isTornDown else { return }
            guard isReadyForNavigation else {
                pendingInteractionState = newValue
                if newValue != nil {
                    pendingLoadRequest = nil
                    pendingReload = false
                }
                return
            }
            pendingInteractionState = nil
            webView.interactionState = newValue
        }
    }

    var nativeThemeColor: NSColor? {
        webView.themeColor
    }

    /// Returns the WebContent helper PID if launched, without sending IPC.
    var webContentProcessID: pid_t? {
        let selector = Self.webProcessIdentifierSelector
        guard let method = class_getInstanceMethod(type(of: webView), selector) else { return nil }
        typealias GetterFn = @convention(c) (AnyObject, Selector) -> pid_t
        let fn = unsafeBitCast(method_getImplementation(method), to: GetterFn.self)
        let pid = fn(webView, selector)
        return pid > 0 ? pid : nil
    }

    /// Physical memory footprint of this page's WebContent process via kernel `proc_pid_rusage`
    /// (zero IPC — never wakes a suspended or swapped-out process).
    var webContentFootprintBytes: UInt64? {
        guard let pid = webContentProcessID else { return nil }
        return Self.physicalFootprintBytes(for: pid)
    }

    static func physicalFootprintBytes(for pid: pid_t) -> UInt64? {
        var info = rusage_info_v4()
        let result = withUnsafeMutablePointer(to: &info) { ptr in
            ptr.withMemoryRebound(to: rusage_info_t?.self, capacity: 1) {
                proc_pid_rusage(pid, RUSAGE_INFO_V4, $0)
            }
        }
        return result == 0 ? info.ri_phys_footprint : nil
    }

    private static let physicalMemoryGB: UInt64 = ProcessInfo.processInfo.physicalMemory / (1024 * 1024 * 1024)
    private static let activeBFCacheTrimFootprintBytes: UInt64 = {
        if physicalMemoryGB <= 8 { return 384 * 1024 * 1024 }
        if physicalMemoryGB <= 16 { return 640 * 1024 * 1024 }
        return 1024 * 1024 * 1024
    }()
    private static let backgroundBFCacheTrimFootprintBytes: UInt64 = {
        if physicalMemoryGB <= 8 { return 180 * 1024 * 1024 }
        if physicalMemoryGB <= 16 { return 320 * 1024 * 1024 }
        return 512 * 1024 * 1024
    }()

    /// Drops historical Back-Forward Cache DOMs/JS heaps from this WebView without reloading the
    /// current document or altering `backForwardList`.
    func clearBackForwardCache() {
        let selector = NSSelectorFromString("_clearBackForwardCache")
        if webView.responds(to: selector) {
            _ = webView.perform(selector)
        }
    }

    /// Non-destructively drops BFCache (and swapped-out suspended processes held in BFCache)
    /// when this page's zero-IPC process footprint crosses the active or background threshold.
    @discardableResult
    func trimMemoryIfHeavy(isActive: Bool) -> Bool {
        let threshold = isActive ? Self.activeBFCacheTrimFootprintBytes : Self.backgroundBFCacheTrimFootprintBytes
        guard let footprint = webContentFootprintBytes, footprint >= threshold else {
            return false
        }
        clearBackForwardCache()
        return true
    }

    /// Called right before a still-awake tab is hidden/detached; trims BFCache only when its
    /// zero-IPC process footprint already exceeds the background threshold.
    func trimMemoryForBackgrounding() {
        trimMemoryIfHeavy(isActive: false)
    }

    var isFrozenOrSuspending: Bool {
        freezeState == .frozen || freezeState == .suspending
    }

    var isCapturingMedia: Bool {
        webView.cameraCaptureState != .none || webView.microphoneCaptureState != .none
    }

    /// True while WebKit's WebPageProxy has in-flight network requests (including streaming fetch/XHR),
    /// queried directly without IPC.
    var hasNetworkRequestsInProgress: Bool {
        let selector = Self.networkRequestsInProgressSelector
        guard let method = class_getInstanceMethod(type(of: webView), selector) else { return false }
        typealias GetterFn = @convention(c) (AnyObject, Selector) -> Bool
        return unsafeBitCast(method_getImplementation(method), to: GetterFn.self)(webView, selector)
    }

    /// True while this page has active page loads, in-flight fetch/XHR streams, or open
    /// WebSocket/EventSource connections that `_suspendPage:` would abort.
    var hasActiveNetworkActivity: Bool {
        webView.isLoading || hasNetworkRequestsInProgress || hasActiveRealtimeConnections
    }

    var isWebProcessResponsive: Bool {
        let selector = Self.webProcessIsResponsiveSelector
        guard let method = class_getInstanceMethod(type(of: webView), selector) else { return true }
        typealias GetterFn = @convention(c) (AnyObject, Selector) -> Bool
        let fn = unsafeBitCast(method_getImplementation(method), to: GetterFn.self)
        return fn(webView, selector)
    }

    private var isWebViewClosed: Bool {
        let selector = Self.isClosedSelector
        guard let method = class_getInstanceMethod(type(of: webView), selector) else { return false }
        typealias GetterFn = @convention(c) (AnyObject, Selector) -> Bool
        return unsafeBitCast(method_getImplementation(method), to: GetterFn.self)(webView, selector)
    }

    internal func firePendingFreezeWatchdogForTesting() {
        freezeWatchdogWorkItem?.perform()
    }

    private func cancelFreezeWatchdog() {
        freezeWatchdogWorkItem?.cancel()
        freezeWatchdogWorkItem = nil
    }

    private func applyPendingMagnificationIfNeeded() {
        guard freezeState == .active, !isTornDown else { return }
        if let allowed = pendingAllowsMagnification {
            pendingAllowsMagnification = nil
            webView.allowsMagnification = allowed
            if !allowed, webView.magnification != 1.0 {
                webView.magnification = 1.0
            }
        }
        if let deferred = pendingDeferredConfiguration {
            pendingDeferredConfiguration = nil
            pendingUserscriptRebuild = false
            applyUpdatedConfiguration(
                profile: deferred.profile,
                userScripts: deferred.userScripts,
                environmentSettings: deferred.environmentSettings,
                userAgent: deferred.userAgent
            )
        } else if pendingUserscriptRebuild {
            pendingUserscriptRebuild = false
            if ownsUserContentController {
                rebuildUserScripts(
                    on: webView.configuration.userContentController,
                    targetURL: webView.url ?? currentAdBlockURL,
                    forceRebuildStatic: false
                )
            }
        }
    }

    private func invokeResumePageOnWebView(completion: ((Bool) -> Void)? = nil) {
        let resumeSel = NSSelectorFromString("_resumePage:")
        guard let resumeMethod = class_getInstanceMethod(type(of: webView), resumeSel) else {
            completion?(false)
            return
        }
        typealias ResumeFn = @convention(c) (AnyObject, Selector, @escaping @convention(block) (Bool) -> Void) -> Void
        let resumeFn = unsafeBitCast(method_getImplementation(resumeMethod), to: ResumeFn.self)
        resumeFn(webView, resumeSel) { success in
            completion?(success)
        }
    }

    /// Transitions an idle, detached background page into WebKit's deep-frozen state (0% CPU,
    /// halted JS timers/animations, suspended media, cleared BFCache) so macOS VM compression
    /// holds it silently with zero swap thrashing until the user switches back.
    @discardableResult
    func freezePageIfEligible(
        allowActiveNetwork: Bool = false,
        completion: ((Bool) -> Void)? = nil
    ) -> Bool {
        guard Thread.isMainThread else {
            DispatchQueue.main.async { [weak self] in
                _ = self?.freezePageIfEligible(
                    allowActiveNetwork: allowActiveNetwork,
                    completion: completion
                )
            }
            return false
        }
        let blockedByNetwork = allowActiveNetwork ? webView.isLoading : hasActiveNetworkActivity
        detachFromHostIfWarm()
        guard freezeState == .active,
              !isTornDown,
              !isWebViewClosed,
              !blockedByNetwork,
              webView.window == nil,
              !isCapturingMedia
        else {
            completion?(false)
            return false
        }
        let suspendSel = NSSelectorFromString("_suspendPage:")
        let resumeSel = NSSelectorFromString("_resumePage:")
        guard let suspendMethod = class_getInstanceMethod(type(of: webView), suspendSel),
              class_getInstanceMethod(type(of: webView), resumeSel) != nil
        else {
            completion?(false)
            return false
        }

        clearBackForwardCache()
        webView.setAllMediaPlaybackSuspended(true, completionHandler: nil)
        freezeState = .suspending
        resumeRequestedDuringSuspend = false
        freezeTransitionGeneration &+= 1
        let generation = freezeTransitionGeneration
        var didComplete = false
        let finishCompletion: (Bool) -> Void = { result in
            guard !didComplete else { return }
            didComplete = true
            completion?(result)
        }

        cancelFreezeWatchdog()
        // Allow enough time for 8 GB swap-in; if suspend still hangs, unwind via `_resumePage:`
        // because WebPageProxy::suspend already set `m_isSuspended = true` synchronously.
        let watchdog = DispatchWorkItem { [weak self] in
            guard let self, self.freezeTransitionGeneration == generation, !self.isTornDown else { return }
            guard self.freezeState == .suspending else { return }
            self.freezeTransitionGeneration &+= 1
            self.freezeWatchdogWorkItem = nil
            self.resumeRequestedDuringSuspend = false
            self.freezeState = .frozen
            finishCompletion(false)
            self.resumePageIfNeeded()
        }
        freezeWatchdogWorkItem = watchdog
        DispatchQueue.main.asyncAfter(deadline: .now() + 8.0, execute: watchdog)

        typealias SuspendFn = @convention(c) (AnyObject, Selector, @escaping @convention(block) (Bool) -> Void) -> Void
        let suspendFn = unsafeBitCast(method_getImplementation(suspendMethod), to: SuspendFn.self)
        suspendFn(webView, suspendSel) { [weak self] success in
            let finish = { [weak self] in
                guard let self else {
                    finishCompletion(false)
                    return
                }
                guard self.freezeTransitionGeneration == generation else {
                    // Watchdog or termination already moved state to .active; if WebKit actually
                    // completed suspend late while we think it's active, cleanly transition back
                    // through `resumePageIfNeeded()` so WebPageProxy never hits THROW_IF_SUSPENDED.
                    if success, !self.isTornDown, !self.isWebViewClosed, self.freezeState == .active {
                        self.freezeState = .frozen
                        self.resumePageIfNeeded()
                    }
                    finishCompletion(false)
                    return
                }
                self.cancelFreezeWatchdog()
                if self.isTornDown || self.isWebViewClosed {
                    self.freezeState = .active
                    self.resumeRequestedDuringSuspend = false
                    self.flushPendingResumeActions()
                    finishCompletion(false)
                    return
                }
                if self.resumeRequestedDuringSuspend || self.webView.window != nil {
                    self.resumeRequestedDuringSuspend = false
                    // Always pass through `_resumePage:` so WebPageProxy clears `m_isSuspended`
                    // before `setAllMediaPlaybackSuspended(false)` or queued actions run.
                    self.freezeState = .frozen
                    self.resumePageIfNeeded()
                    finishCompletion(false)
                    return
                }
                if success {
                    self.freezeState = .frozen
                    finishCompletion(true)
                } else {
                    // Unwind through `_resumePage:` so `m_isSuspended` is guaranteed cleared even if
                    // WebKit rejected suspend synchronously or mid-flight.
                    self.freezeState = .frozen
                    self.resumePageIfNeeded()
                    finishCompletion(false)
                }
            }
            if Thread.isMainThread {
                finish()
            } else {
                DispatchQueue.main.async(execute: finish)
            }
        }
        return true
    }

    /// Resumes a deep-frozen (or suspending) page before any `WebPageProxy` interaction so WebKit
    /// never hits `THROW_IF_SUSPENDED` and the tab wakes instantaneously without reloading.
    func resumePageIfNeeded(completion: (() -> Void)? = nil) {
        guard Thread.isMainThread else {
            DispatchQueue.main.async { [weak self] in
                self?.resumePageIfNeeded(completion: completion)
            }
            return
        }
        guard !isTornDown else {
            completion?()
            return
        }
        restoreInteractiveSchedulingPolicy()
        switch freezeState {
        case .active:
            completion?()
        case .suspending:
            resumeRequestedDuringSuspend = true
            if let completion {
                pendingResumeActions.append(completion)
            }
        case .resuming:
            if let completion {
                pendingResumeActions.append(completion)
            }
        case .frozen:
            freezeState = .resuming
            if let completion {
                pendingResumeActions.append(completion)
            }
            let resumeSel = NSSelectorFromString("_resumePage:")
            guard class_getInstanceMethod(type(of: webView), resumeSel) != nil else {
                freezeState = .active
                if !isWebViewClosed {
                    webView.setAllMediaPlaybackSuspended(false, completionHandler: nil)
                }
                applyPendingMagnificationIfNeeded()
                flushPendingResumeActions()
                return
            }
            freezeTransitionGeneration &+= 1
            let generation = freezeTransitionGeneration

            cancelFreezeWatchdog()
            let watchdog = DispatchWorkItem { [weak self] in
                guard let self, self.freezeTransitionGeneration == generation, !self.isTornDown else { return }
                guard self.freezeState == .resuming else { return }
                self.freezeTransitionGeneration &+= 1
                self.freezeWatchdogWorkItem = nil
                self.freezeState = .active
                if !self.isWebViewClosed {
                    self.webView.setAllMediaPlaybackSuspended(false, completionHandler: nil)
                    self.applyPendingMagnificationIfNeeded()
                    if self.webView.window != nil {
                        self.invalidateWebViewDisplay()
                        if !self.isWebProcessResponsive, self.webView.url != nil {
                            self.webView.reload()
                        }
                    }
                }
                self.flushPendingResumeActions()
            }
            freezeWatchdogWorkItem = watchdog
            DispatchQueue.main.asyncAfter(deadline: .now() + 8.0, execute: watchdog)

            invokeResumePageOnWebView { [weak self] success in
                let finish = { [weak self] in
                    guard let self, self.freezeTransitionGeneration == generation else { return }
                    self.cancelFreezeWatchdog()
                    self.freezeState = .active
                    if !self.isTornDown, !self.isWebViewClosed {
                        if success || self.isWebProcessResponsive {
                            self.webView.setAllMediaPlaybackSuspended(false, completionHandler: nil)
                        }
                        self.applyPendingMagnificationIfNeeded()
                        if self.webView.window != nil {
                            self.invalidateWebViewDisplay()
                            if !success, !self.isWebProcessResponsive, self.webView.url != nil {
                                self.webView.reload()
                            }
                        }
                    }
                    self.flushPendingResumeActions()
                }
                if Thread.isMainThread {
                    finish()
                } else {
                    DispatchQueue.main.async(execute: finish)
                }
            }
        }
    }

    private func flushPendingResumeActions() {
        guard !pendingResumeActions.isEmpty else { return }
        let actions = pendingResumeActions
        pendingResumeActions.removeAll()
        for action in actions {
            action()
        }
    }

    var magnification: CGFloat {
        webView.magnification
    }

    func setPageZoom(_ zoom: CGFloat) {
        guard !isTornDown else { return }
        let clamped = Self.clampPageZoom(zoom)
        guard freezeState == .active else {
            resumePageIfNeeded { [weak self] in
                self?.setPageZoom(clamped)
            }
            return
        }
        webView.pageZoom = clamped
        if !webView.allowsMagnification, webView.magnification != 1.0 {
            webView.magnification = 1.0
        }
    }

    func setAllowsMagnification(_ allowed: Bool) {
        guard freezeState == .active else {
            // Defer without waking frozen tabs; applied automatically on resume.
            pendingAllowsMagnification = allowed
            return
        }
        pendingAllowsMagnification = nil
        webView.allowsMagnification = allowed
        if !allowed, webView.magnification != 1.0 {
            webView.magnification = 1.0
        }
    }

    static func clampPageZoom(_ zoom: CGFloat) -> CGFloat {
        let bounded = min(maximumPageZoom, max(minimumPageZoom, zoom))
        return (bounded * 100.0).rounded() / 100.0
    }

    static func nextZoomIn(from current: CGFloat) -> CGFloat {
        let clamped = clampPageZoom(current)
        return zoomSteps.first(where: { $0 > clamped + 0.005 }) ?? maximumPageZoom
    }

    static func nextZoomOut(from current: CGFloat) -> CGFloat {
        let clamped = clampPageZoom(current)
        return zoomSteps.last(where: { $0 < clamped - 0.005 }) ?? minimumPageZoom
    }

    func captureScrollStateBeforeHide() {
        guard freezeState == .active,
              !isTornDown,
              !webView.isLoading,
              !hasCapturedScrollForCurrentHide,
              webView.url != nil
        else {
            return
        }
        hasCapturedScrollForCurrentHide = true
        webView.evaluateJavaScript(
            "window.__linoScrollGuard && window.__linoScrollGuard.capture();",
            completionHandler: nil
        )
    }

    func restoreScrollStateAfterShow() {
        let shouldRestore = hasCapturedScrollForCurrentHide
        hasCapturedScrollForCurrentHide = false
        guard shouldRestore, !isTornDown, !webView.isLoading else {
            return
        }
        evaluateJavaScript(
            "window.__linoScrollGuard && window.__linoScrollGuard.restore(true);",
            completion: nil
        )
    }

    var receivesPointerEvents: Bool {
        get { (webView as? LinoWKWebView)?.receivesPointerEvents ?? true }
        set { (webView as? LinoWKWebView)?.receivesPointerEvents = newValue }
    }

    /// Detaches this page from `BrowserPageHostView`'s warm MRU stack when it is hidden in the
    /// background so idle `.suspend` demotion and Deep Freeze can reclaim its window/GPU state.
    func detachFromHostIfWarm() {
        guard webView.isHidden,
              let host = webView.superview as? BrowserPageHostView,
              host.hostedContentView !== webView
        else {
            return
        }
        captureScrollStateBeforeHide()
        host.detach(contentView: webView)
    }

    func setHidden(_ hidden: Bool) {
        receivesPointerEvents = !hidden
        if hidden, !webView.isHidden {
            if webView.superview == nil {
                captureScrollStateBeforeHide()
            }
        } else if !hidden {
            restoreInteractiveSchedulingPolicy()
        }
        if webView.isHidden != hidden {
            webView.isHidden = hidden
        }
    }

    func setBackgroundSuspensionDisabled(_ disabled: Bool) {
        isBackgroundSuspensionDisabled = disabled
        let target: WKPreferences.InactiveSchedulingPolicy = disabled ? .none : .throttle
        if webView.configuration.preferences.inactiveSchedulingPolicy != target {
            webView.configuration.preferences.inactiveSchedulingPolicy = target
        }
        if disabled {
            resumePageIfNeeded()
        }
    }

    /// Demotes a detached idle background tab from `.throttle` to `.suspend` so WebKit halts
    /// background JS timers/polling even while realtime/long-poll grace defers Deep Freeze.
    @discardableResult
    func demoteBackgroundSchedulingIfEligible() -> Bool {
        detachFromHostIfWarm()
        guard !isTornDown,
              !isBackgroundSuspensionDisabled,
              freezeState == .active,
              webView.window == nil,
              !webView.isLoading,
              !isCapturingMedia
        else {
            return false
        }
        if webView.configuration.preferences.inactiveSchedulingPolicy != .suspend {
            webView.configuration.preferences.inactiveSchedulingPolicy = .suspend
            return true
        }
        return false
    }

    func restoreInteractiveSchedulingPolicy() {
        guard !isTornDown, !isBackgroundSuspensionDisabled else { return }
        if webView.configuration.preferences.inactiveSchedulingPolicy == .suspend {
            webView.configuration.preferences.inactiveSchedulingPolicy = .throttle
        }
    }

    func openDevTools() {
        guard !isTornDown else { return }
        guard freezeState == .active else {
            resumePageIfNeeded { [weak self] in
                self?.openDevTools()
            }
            return
        }
        webView.isInspectable = true
        webView.configuration.preferences.setValue(true, forKey: "developerExtrasEnabled")
        let inspectorSelector = NSSelectorFromString("_inspector")
        guard webView.responds(to: inspectorSelector),
              let inspector = webView.perform(inspectorSelector)?.takeUnretainedValue() as? NSObject
        else {
            return
        }
        let showSelector = NSSelectorFromString("show")
        if inspector.responds(to: showSelector) {
            _ = inspector.perform(showSelector)
        }
    }

    func find(text: String, forward: Bool = true, matchCase: Bool = false, findNext: Bool = false) {
        let query = text
        guard !query.isEmpty else {
            stopFinding(clearSelection: true)
            return
        }
        guard !isTornDown else { return }
        guard freezeState == .active else {
            resumePageIfNeeded { [weak self] in
                self?.find(text: text, forward: forward, matchCase: matchCase, findNext: findNext)
            }
            return
        }

        let isNewQuery = !findNext || query != activeFindQuery
        activeFindQuery = query

        let config = WKFindConfiguration()
        config.backwards = !forward
        config.caseSensitive = matchCase
        config.wraps = true

        webView.find(query, configuration: config) { [weak self] result in
            guard let self else { return }
            if !result.matchFound {
                self.activeFindTotalMatches = 0
                self.activeFindOrdinal = 0
                self.onFindResult?(0, 0, true)
                return
            }

            if isNewQuery {
                self.countMatchesInDocument(query: query, matchCase: matchCase) { [weak self] total in
                    guard let self, self.activeFindQuery == query else { return }
                    let resolvedTotal = max(1, total)
                    self.activeFindTotalMatches = resolvedTotal
                    self.activeFindOrdinal = 1
                    self.onFindResult?(resolvedTotal, 1, true)
                }
            } else {
                let total = max(1, self.activeFindTotalMatches)
                let delta = forward ? 1 : -1
                var nextOrdinal = self.activeFindOrdinal + delta
                if nextOrdinal > total {
                    nextOrdinal = 1
                } else if nextOrdinal < 1 {
                    nextOrdinal = total
                }
                self.activeFindOrdinal = nextOrdinal
                self.onFindResult?(total, nextOrdinal, true)
            }
        }
    }

    func stopFinding(clearSelection: Bool = true) {
        activeFindQuery = ""
        activeFindTotalMatches = 0
        activeFindOrdinal = 0
        guard freezeState == .active else { return }
        if clearSelection {
            webView.evaluateJavaScript("window.getSelection && window.getSelection().removeAllRanges();", completionHandler: nil)
        }
        let config = WKFindConfiguration()
        webView.find("", configuration: config) { _ in }
    }

    private func countMatchesInDocument(query: String, matchCase: Bool, completion: @escaping (Int) -> Void) {
        guard !isTornDown, freezeState == .active else {
            completion(0)
            return
        }
        let script = """
        (function(needle, matchCase) {
            try {
                if (!needle || !document.body) return 0;
                const target = matchCase ? needle : needle.toLowerCase();
                const targetLen = target.length;
                if (!targetLen) return 0;
                const walker = document.createTreeWalker(document.body, NodeFilter.SHOW_TEXT, {
                    acceptNode: function(node) {
                        const p = node.parentElement;
                        if (!p) return NodeFilter.FILTER_REJECT;
                        const tag = p.tagName;
                        if (tag === 'SCRIPT' || tag === 'STYLE' || tag === 'NOSCRIPT' || tag === 'TEMPLATE') {
                            return NodeFilter.FILTER_REJECT;
                        }
                        return NodeFilter.FILTER_ACCEPT;
                    }
                });
                let count = 0;
                let node;
                while ((node = walker.nextNode())) {
                    const val = node.nodeValue;
                    if (!val || val.length < targetLen) continue;
                    const haystack = matchCase ? val : val.toLowerCase();
                    let pos = 0;
                    while ((pos = haystack.indexOf(target, pos)) !== -1) {
                        count++;
                        pos += targetLen;
                    }
                }
                return count;
            } catch (_) {
                return 0;
            }
        })(needle, matchCase);
        """
        webView.callAsyncJavaScript(
            script,
            arguments: ["needle": query, "matchCase": matchCase],
            in: nil,
            in: .page
        ) { result in
            switch result {
            case .success(let value):
                completion((value as? NSNumber)?.intValue ?? 0)
            case .failure:
                completion(0)
            }
        }
    }

    func load(_ request: URLRequest) {
        beginNavigationRequest()
        var effectiveRequest = request
        if let acceptLanguageHeader,
           effectiveRequest.value(forHTTPHeaderField: "Accept-Language") == nil
        {
            effectiveRequest.setValue(acceptLanguageHeader, forHTTPHeaderField: "Accept-Language")
        }

        guard !isTornDown else { return }
        isDOMReadyForCurrentNav = false
        isNavigationInFlight = true
        guard isReadyForNavigation else {
            activeNavigation = nil
            pendingLoadRequest = effectiveRequest
            pendingInteractionState = nil
            pendingReload = false
            return
        }
        guard freezeState == .active else {
            activeNavigation = nil
            resumePageIfNeeded { [weak self] in
                self?.load(effectiveRequest)
            }
            return
        }

        backForwardNavigationToken &+= 1
        pendingBackForwardToken = nil
        let nav: WKNavigation?
        if let url = effectiveRequest.url, url.isFileURL {
            nav = webView.loadFileURL(url, allowingReadAccessTo: url.deletingLastPathComponent())
        } else {
            nav = webView.load(effectiveRequest)
        }
        activeNavigation = nav
        if nav == nil {
            isNavigationInFlight = false
        }
    }

    func reapplyEnvironmentProxy(
        _ settings: SpaceEnvironmentSettings,
        savedProxies: [SavedProxyProfile],
        completion: @escaping () -> Void
    ) {
        profile.applyEnvironmentProxyAsync(settings, savedProxies: savedProxies, completion: completion)
    }

    func reload() {
        beginNavigationRequest()
        guard !isTornDown else { return }
        isDOMReadyForCurrentNav = false
        isNavigationInFlight = true
        backForwardNavigationToken &+= 1
        pendingBackForwardToken = nil
        guard isReadyForNavigation else {
            pendingInteractionState = nil
            if pendingLoadRequest == nil {
                pendingReload = true
            }
            return
        }
        guard freezeState == .active else {
            resumePageIfNeeded { [weak self] in
                self?.reload()
            }
            return
        }

        if (needsFreshRequestForAcceptLanguage || acceptLanguageHeader != nil),
           let currentURL = webView.url,
           currentURL.scheme == "http" || currentURL.scheme == "https"
        {
            needsFreshRequestForAcceptLanguage = false
            var request = URLRequest(url: currentURL, cachePolicy: .reloadIgnoringLocalCacheData)
            if let acceptLanguageHeader {
                request.setValue(acceptLanguageHeader, forHTTPHeaderField: "Accept-Language")
            }
            load(request)
            return
        }

        let nav = webView.reload()
        activeNavigation = nav
        if nav == nil {
            isNavigationInFlight = false
        }
    }

    func goBack() {
        navigateBackOrForward(isBack: true)
    }

    func goForward() {
        navigateBackOrForward(isBack: false)
    }

    private func navigateBackOrForward(isBack: Bool) {
        beginNavigationRequest()
        guard !isTornDown else { return }
        guard freezeState == .active else {
            resumePageIfNeeded { [weak self] in
                self?.navigateBackOrForward(isBack: isBack)
            }
            return
        }
        let targetItem = isBack ? webView.backForwardList.backItem : webView.backForwardList.forwardItem
        let previousURL = webView.url
        isDOMReadyForCurrentNav = false
        backForwardNavigationToken &+= 1
        let token = backForwardNavigationToken
        pendingBackForwardToken = token
        backForwardDidCommit = false

        var navigation = isBack ? webView.goBack() : webView.goForward()
        if navigation == nil, let targetItem, Self.isCrossOrigin(from: previousURL, to: targetItem.url) {
            navigation = webView.go(to: targetItem) ?? webView.load(URLRequest(url: targetItem.url))
        }
        activeNavigation = navigation
        isNavigationInFlight = (navigation != nil)

        invalidateWebViewDisplay()

        // Guard against macOS WKWebView stalls where history/URL moves back but the document stays
        // on the previous URL or restores an empty/unpainted bfcache surface.
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.25) { [weak self] in
            self?.verifyBackForwardRenderedIfNeeded(token: token)
        }
    }

    private func invalidateWebViewDisplay() {
        webView.needsLayout = true
        webView.needsDisplay = true
        webView.layer?.setNeedsDisplay()
    }

    private func verifyBackForwardRenderedIfNeeded(token: UInt64) {
        guard !isTornDown,
              freezeState == .active,
              pendingBackForwardToken == token,
              backForwardNavigationToken == token,
              !webView.isLoading,
              let currentURL = webView.url,
              let scheme = currentURL.scheme?.lowercased(),
              scheme == "http" || scheme == "https"
        else {
            return
        }

        pendingBackForwardToken = nil
        let probeJS = """
        (function(){
            var b = document.body;
            var hasContent = !!(b && (b.childElementCount > 0 || (b.innerText && b.innerText.trim().length > 0)));
            return [location.href || '', hasContent];
        })()
        """
        webView.evaluateJavaScript(probeJS) { [weak self] result, error in
            guard let self,
                  !self.isTornDown,
                  self.freezeState == .active,
                  self.backForwardNavigationToken == token,
                  !self.webView.isLoading
            else {
                return
            }

            let pair = result as? [Any]
            let documentHref = pair?.first as? String
            let hasBodyContent = (pair?.dropFirst().first as? Bool) ?? false

            if error != nil || Self.shouldReloadAfterBackForwardCheck(
                webViewURL: self.webView.url,
                documentHref: documentHref,
                hasBodyContent: hasBodyContent,
                didCommitFreshDocument: self.backForwardDidCommit
            ) {
                self.backForwardNavigationToken &+= 1
                self.webView.reload()
            } else {
                self.invalidateWebViewDisplay()
            }
        }
    }

    static func isCrossOrigin(from lhs: URL?, to rhs: URL?) -> Bool {
        guard let lhs, let rhs else { return false }
        let lhsScheme = lhs.scheme?.lowercased()
        let rhsScheme = rhs.scheme?.lowercased()
        let lhsHost = lhs.host?.lowercased()
        let rhsHost = rhs.host?.lowercased()
        return lhsScheme != rhsScheme || lhsHost != rhsHost || lhs.port != rhs.port
    }

    static func shouldReloadAfterBackForwardCheck(
        webViewURL: URL?,
        documentHref: String?,
        hasBodyContent: Bool,
        didCommitFreshDocument: Bool = false
    ) -> Bool {
        guard let webViewURL,
              let scheme = webViewURL.scheme?.lowercased(),
              scheme == "http" || scheme == "https"
        else {
            return false
        }
        guard hasBodyContent else {
            return true
        }
        guard let documentHref,
              !documentHref.isEmpty,
              let docURL = URL(string: documentHref) ?? URL(string: documentHref, encodingInvalidCharacters: true)
        else {
            return true
        }
        // When WebKit already committed a fresh document load for this back/forward navigation,
        // do not reload if user interaction or SPA routing updated query/hash/path on the same origin.
        if didCommitFreshDocument && !isCrossOrigin(from: webViewURL, to: docURL) {
            return false
        }
        return !urlsRepresentSameDocumentLocation(webViewURL, docURL)
    }

    private static func normalizedURLComponent(_ raw: String?) -> String {
        guard let raw, !raw.isEmpty else { return "" }
        return raw.removingPercentEncoding ?? raw
    }

    private static func urlsRepresentSameDocumentLocation(_ lhs: URL, _ rhs: URL) -> Bool {
        guard !isCrossOrigin(from: lhs, to: rhs) else { return false }
        let lhsPath = normalizedURLComponent(lhs.path.isEmpty ? "/" : lhs.path)
        let rhsPath = normalizedURLComponent(rhs.path.isEmpty ? "/" : rhs.path)
        guard lhsPath == rhsPath else { return false }
        let lhsQuery = normalizedURLComponent(lhs.query)
        let rhsQuery = normalizedURLComponent(rhs.query)
        guard lhsQuery == rhsQuery else { return false }
        let lhsFragment = normalizedURLComponent(lhs.fragment)
        let rhsFragment = normalizedURLComponent(rhs.fragment)
        return lhsFragment == rhsFragment
    }

    func stopLoading() {
        beginNavigationRequest()
        guard freezeState == .active else { return }
        webView.stopLoading()
    }

    func evaluateJavaScript(_ script: String, completion: ((Any?, Error?) -> Void)? = nil) {
        guard !isTornDown else {
            completion?(nil, CancellationError())
            return
        }
        guard freezeState == .active else {
            resumePageIfNeeded { [weak self] in
                guard let self, !self.isTornDown, self.freezeState == .active else {
                    completion?(nil, CancellationError())
                    return
                }
                self.webView.evaluateJavaScript(script, completionHandler: completion)
            }
            return
        }
        webView.evaluateJavaScript(script, completionHandler: completion)
    }

    func evaluateAutofillJavaScript(_ script: String, completion: ((Any?, Error?) -> Void)? = nil) {
        guard !isTornDown else {
            completion?(nil, CancellationError())
            return
        }
        guard freezeState == .active else {
            resumePageIfNeeded { [weak self] in
                guard let self, !self.isTornDown, self.freezeState == .active else {
                    completion?(nil, CancellationError())
                    return
                }
                self.evaluateAutofillJavaScript(script, completion: completion)
            }
            return
        }
        webView.evaluateJavaScript(script, in: nil, in: Self.autofillWorld) { result in
            switch result {
            case let .success(value):
                completion?(value, nil)
            case let .failure(error):
                completion?(nil, error)
            }
        }
    }

    @MainActor
    func mouseLocationInWebViewCSSCoordinates() -> CGPoint? {
        guard let window = webView.window else { return nil }
        let windowPoint = window.convertPoint(fromScreen: NSEvent.mouseLocation)
        let localPoint = webView.convert(windowPoint, from: nil)
        let yFromTop = webView.isFlipped
            ? localPoint.y
            : (webView.bounds.height - localPoint.y)
        let zoom = max(webView.pageZoom, 0.01)
        return CGPoint(x: localPoint.x / zoom, y: yFromTop / zoom)
    }

    @MainActor
    var snapshotBackingScaleFactor: CGFloat {
        max(1.0, webView.window?.backingScaleFactor ?? NSScreen.main?.backingScaleFactor ?? 1.0)
    }

    @MainActor
    func ensureOffscreenViewportIfNeeded(size: CGSize = CGSize(width: 1280, height: 800)) {
        if webView.window == nil, webView.bounds.size.width < 1 || webView.bounds.size.height < 1 {
            webView.frame = CGRect(origin: .zero, size: size)
            webView.layoutSubtreeIfNeeded()
        }
    }

    @MainActor
    @discardableResult
    func setAgentViewportSize(_ size: CGSize) -> Bool {
        guard webView.window == nil else {
            return false
        }
        let clamped = CGSize(
            width: max(320, min(size.width, 3840)),
            height: max(320, min(size.height, 2400))
        )
        webView.frame = CGRect(origin: .zero, size: clamped)
        webView.layoutSubtreeIfNeeded()
        return true
    }

    @MainActor
    func listAgentFrames() -> [AgentFrameSummary] {
        let mainURL = currentURL?.absoluteString ?? "about:blank"
        let mainOrigin: String = {
            guard let u = currentURL, let scheme = u.scheme, let host = u.host else { return "" }
            if let port = u.port { return "\(scheme)://\(host):\(port)" }
            return "\(scheme)://\(host)"
        }()
        var out: [AgentFrameSummary] = [
            AgentFrameSummary(
                frameID: "main",
                url: mainURL,
                title: webView.title ?? "",
                origin: mainOrigin,
                isMain: true
            )
        ]
        for fid in agentFrameOrder {
            if let entry = agentFrames[fid] {
                out.append(AgentFrameSummary(
                    frameID: entry.frameID,
                    url: entry.url,
                    title: entry.title,
                    origin: entry.origin,
                    isMain: false
                ))
            }
        }
        return out
    }

    @MainActor
    func hasAgentFrame(_ frameID: String) -> Bool {
        frameID == "main" || agentFrames[frameID] != nil
    }

    @MainActor
    private func resolveAgentFrameInfo(for frameID: String?) throws -> WKFrameInfo? {
        guard let frameID, !frameID.isEmpty, frameID != "main" else {
            return nil
        }
        guard let entry = agentFrames[frameID] else {
            throw AgentError(
                code: .frameNotFound,
                message: "Frame '\(frameID)' not found. Call frames to list available frames."
            )
        }
        return entry.frameInfo
    }

    @MainActor
    func callAgentJavaScript(
        _ functionBody: String,
        arguments: [String: Any] = [:],
        frameID: String? = nil
    ) async throws -> Any? {
        if freezeState != .active {
            await withCheckedContinuation { continuation in
                resumePageIfNeeded {
                    continuation.resume()
                }
            }
        }
        guard !isTornDown, freezeState == .active else { throw CancellationError() }
        let targetFrame = try resolveAgentFrameInfo(for: frameID)
        return try await webView.callAsyncJavaScript(
            functionBody,
            arguments: arguments,
            in: targetFrame,
            contentWorld: Self.agentWorld
        )
    }

    @MainActor
    func callPageJavaScript(
        _ functionBody: String,
        arguments: [String: Any] = [:],
        frameID: String? = nil
    ) async throws -> Any? {
        if freezeState != .active {
            await withCheckedContinuation { continuation in
                resumePageIfNeeded {
                    continuation.resume()
                }
            }
        }
        guard !isTornDown, freezeState == .active else { throw CancellationError() }
        let targetFrame = try resolveAgentFrameInfo(for: frameID)
        return try await webView.callAsyncJavaScript(
            functionBody,
            arguments: arguments,
            in: targetFrame,
            contentWorld: .page
        )
    }

    func enableInitialLiteMode() {
        guard !isLiteRuleListDesired else { return }
        isLiteRuleListDesired = true
        if ownsUserContentController {
            let rulesGen = nextContentRuleListGeneration()
            BrowserPrivacyService.shared.applyContentRuleLists(
                to: webView.configuration.userContentController,
                privacySettings: pageConfiguration.privacySettings,
                url: currentURL ?? currentAdBlockURL,
                liteMode: true,
                shouldApply: { [weak self] in
                    self?.contentRuleListGeneration == rulesGen
                }
            ) {}
        }
    }

    func ensureAgentRuntimeInstalled() {
        guard !isTornDown, !hasInstalledAgentRuntime else { return }
        guard freezeState == .active else {
            resumePageIfNeeded { [weak self] in
                self?.ensureAgentRuntimeInstalled()
            }
            return
        }
        hasInstalledAgentRuntime = true
        let contentController = webView.configuration.userContentController
        if ownsUserContentController {
            installAgentUserScripts(on: contentController)
        }
        if let source = AgentRuntimeScriptStore.runtimeSource() {
            webView.evaluateJavaScript(source, in: nil, in: Self.agentWorld, completionHandler: nil)
        }
    }

    @MainActor
    func setLiteResourceBlocking(_ enabled: Bool) async {
        isLiteRuleListDesired = enabled
        guard ownsUserContentController else { return }
        let rulesGen = nextContentRuleListGeneration()
        await withCheckedContinuation { continuation in
            BrowserPrivacyService.shared.applyContentRuleLists(
                to: webView.configuration.userContentController,
                privacySettings: pageConfiguration.privacySettings,
                url: currentURL ?? currentAdBlockURL,
                liteMode: enabled,
                shouldApply: { [weak self] in
                    self?.contentRuleListGeneration == rulesGen
                }
            ) {
                continuation.resume()
            }
        }
    }

    @MainActor
    func waitForNavigationReady(
        until readiness: BrowserNavigationReadiness = .interactive,
        timeoutMs: Int,
        throwOnTimeout: Bool = false
    ) async throws -> URL? {
        if readiness == .load {
            return try await waitForNavigationFinish(timeoutMs: timeoutMs, throwOnTimeout: throwOnTimeout)
        }
        if isDOMReadyForCurrentNav || (!isNavigationInFlight && !isLoading && currentURL != nil && pendingLoadRequest == nil) {
            return currentURL
        }

        let waiterID = UUID()
        return try await withCheckedThrowingContinuation { continuation in
            var resumed = false
            let finish: (Swift.Result<URL?, Error>) -> Void = { result in
                guard !resumed else { return }
                resumed = true
                self.domReadyWaiters.removeValue(forKey: waiterID)
                continuation.resume(with: result)
            }

            domReadyWaiters[waiterID] = finish

            let delay = DispatchTimeInterval.milliseconds(max(100, timeoutMs))
            DispatchQueue.main.asyncAfter(deadline: .now() + delay) { [weak self] in
                guard let self, self.domReadyWaiters[waiterID] != nil else { return }
                if throwOnTimeout {
                    finish(.failure(AgentError(code: .timeout, message: "Timed out waiting for page readiness (\(timeoutMs)ms).")))
                } else {
                    finish(.success(self.currentURL))
                }
            }
        }
    }

    @MainActor
    func waitForNavigationFinish(timeoutMs: Int, throwOnTimeout: Bool = false) async throws -> URL? {
        if !isNavigationInFlight, !isLoading, currentURL != nil, pendingLoadRequest == nil {
            return currentURL
        }

        let waiterID = UUID()
        return try await withCheckedThrowingContinuation { continuation in
            var resumed = false
            let finish: (Swift.Result<URL?, Error>) -> Void = { result in
                guard !resumed else { return }
                resumed = true
                self.navigationWaiters.removeValue(forKey: waiterID)
                continuation.resume(with: result)
            }

            navigationWaiters[waiterID] = finish

            let delay = DispatchTimeInterval.milliseconds(max(100, timeoutMs))
            DispatchQueue.main.asyncAfter(deadline: .now() + delay) { [weak self] in
                guard let self, self.navigationWaiters[waiterID] != nil else { return }
                if throwOnTimeout {
                    finish(.failure(AgentError(code: .timeout, message: "Timed out waiting for page load (\(timeoutMs)ms).")))
                } else {
                    finish(.success(self.currentURL))
                }
            }
        }
    }

    private func finishNavigationTrackingIfCurrent(_ navigation: WKNavigation?) -> Bool {
        guard pendingLoadRequest == nil, !pendingReload, freezeState == .active else {
            return false
        }
        if let active = activeNavigation, let navigation, active !== navigation {
            return false
        }
        isNavigationInFlight = false
        activeNavigation = nil
        return true
    }

    private func resolveDOMReadyWaiters(with result: Swift.Result<URL?, Error>) {
        guard !domReadyWaiters.isEmpty else { return }
        let waiters = domReadyWaiters.values
        domReadyWaiters.removeAll()
        for waiter in waiters {
            waiter(result)
        }
    }

    private func resolveNavigationWaiters(with result: Swift.Result<URL?, Error>) {
        resolveDOMReadyWaiters(with: result)
        guard !navigationWaiters.isEmpty else { return }
        let waiters = navigationWaiters.values
        navigationWaiters.removeAll()
        for waiter in waiters {
            waiter(result)
        }
    }

    func takeSnapshot(
        configuration: BrowserSnapshotConfiguration,
        completion: @escaping (NSImage?, Error?) -> Void
    ) {
        guard !isTornDown else {
            completion(nil, CancellationError())
            return
        }
        guard freezeState == .active else {
            resumePageIfNeeded { [weak self] in
                guard let self, !self.isTornDown, self.freezeState == .active else {
                    completion(nil, CancellationError())
                    return
                }
                self.takeSnapshot(configuration: configuration, completion: completion)
            }
            return
        }
        let snapshotConfiguration = WKSnapshotConfiguration()
        snapshotConfiguration.afterScreenUpdates = configuration.afterScreenUpdates
        if let rect = configuration.rect {
            snapshotConfiguration.rect = rect
        }
        if let width = configuration.snapshotWidth {
            snapshotConfiguration.snapshotWidth = width
        }
        webView.takeSnapshot(with: snapshotConfiguration, completionHandler: completion)
    }

    func closeMediaPresentations(completion: @escaping () -> Void) {
        guard freezeState == .active else {
            // Frozen/suspending pages already suspended all media playback; avoid CRASH_IF_SUSPENDED.
            completion()
            return
        }
        webView.closeAllMediaPresentations(completionHandler: completion)
    }

    func teardown() {
        guard !isTornDown else { return }
        isTornDown = true
        if #available(macOS 15.4, *), let ownerTabID {
            WebExtensionManager.shared.unregisterTab(
                tabID: ownerTabID,
                spaceID: spaceID,
                isPrivate: profile.isPrivate
            )
        }
        isNavigationInFlight = false
        activeNavigation = nil
        resolveNavigationWaiters(with: .failure(CancellationError()))
        pendingLoadRequest = nil
        pendingInteractionState = nil
        pendingDeferredConfiguration = nil
        pendingUserscriptRebuild = false
        pendingReload = false
        hasActiveRealtimeConnections = false
        isDOMReadyForCurrentNav = false
        hasInstalledAgentRuntime = false
        onFindResult = nil
        delegate = nil
        pendingBackForwardToken = nil
        backForwardDidCommit = false
        if let linoWebView = webView as? LinoWKWebView {
            linoWebView.onSwipeNavigate = nil
            linoWebView.onScrollActivityChanged = nil
            linoWebView.onPointerExited = nil
            linoWebView.cancelScrollTracking()
        }
        clearDeferredScrollUpdates()
        scrollSettledCallbacks.removeAll()
        hasCapturedScrollForCurrentHide = false
        urlObservation?.invalidate()
        titleObservation?.invalidate()
        loadingObservation?.invalidate()
        canGoBackObservation?.invalidate()
        canGoForwardObservation?.invalidate()
        urlObservation = nil
        titleObservation = nil
        loadingObservation = nil
        canGoBackObservation = nil
        canGoForwardObservation = nil
        pinchZoomPreferenceCancellable?.cancel()
        pinchZoomPreferenceCancellable = nil
        lastEmittedNavigationState = nil

        let wasActiveBeforeTeardown = (freezeState == .active)
        freezeTransitionGeneration &+= 1
        cancelFreezeWatchdog()
        freezeState = .active
        resumeRequestedDuringSuspend = false
        // Flush (rather than drop) queued resume closures after marking `isTornDown = true`
        // so awaiting `CheckedContinuation`s and completion callbacks unblock cleanly.
        flushPendingResumeActions()
        if wasActiveBeforeTeardown {
            webView.stopLoading()
        }
        webView.navigationDelegate = nil
        webView.uiDelegate = nil
        Self.setResourceLoadDelegate(nil, on: webView)
        isResourceLoadDelegateAttached = false
        staticSVGFlushTask?.cancel()
        staticSVGFlushTask = nil
        pendingStaticSVGReplacements.removeAll()
        inspectedSVGURLsForCurrentNav.removeAll()

        if ownsUserContentController {
            let controller = webView.configuration.userContentController
            controller.removeAllUserScripts()
            controller.removeAllContentRuleLists()
            for messageName in registeredMessageNames {
                controller.removeScriptMessageHandler(forName: messageName)
            }
            registeredMessageNames.removeAll()
            for messageName in registeredAutofillMessageNames {
                controller.removeScriptMessageHandler(forName: messageName, contentWorld: Self.autofillWorld)
            }
            registeredAutofillMessageNames.removeAll()
            if hasRegisteredPasskeyHandler {
                controller.removeScriptMessageHandler(
                    forName: PasskeyScriptBuilder.messageHandlerName,
                    contentWorld: .page
                )
                hasRegisteredPasskeyHandler = false
            }
            if hasRegisteredAgentReadyHandler {
                controller.removeScriptMessageHandler(
                    forName: AgentRuntimeScriptStore.readyMessageName,
                    contentWorld: Self.agentWorld
                )
                hasRegisteredAgentReadyHandler = false
            }
            if hasRegisteredUserscriptHandler {
                controller.removeScriptMessageHandler(
                    forName: UserscriptRuntimeBuilder.messageHandlerName,
                    contentWorld: Self.userscriptWorld
                )
                hasRegisteredUserscriptHandler = false
            }
        }
        removeUserscriptObservers()
        UserscriptXHRService.shared.cancelAll(forPageID: ObjectIdentifier(self))
        clearUserscriptMenuCommands()
        agentFrames.removeAll()
        agentFrameOrder.removeAll()
        nextAgentFrameCounter = 0

        // Close the underlying WebPageProxy directly instead of calling `loadHTMLString("")`,
        // which would promote a suspended/swapped-out WebContent process back to Foreground.
        // Always detach via `BrowserPageHostView.detach` so torn-down warm views are never retained in `warmMRUViews`.
        if let host = webView.superview as? BrowserPageHostView {
            host.detach(contentView: webView)
        } else {
            webView.removeFromSuperview()
        }
        closeWebViewIfNeeded()
        Self.unregisterPage(for: webView)
    }

    private func closeWebViewIfNeeded() {
        guard !isWebViewClosed else { return }
        let closeSelector = NSSelectorFromString("_close")
        if let method = class_getInstanceMethod(type(of: webView), closeSelector) {
            typealias CloseFn = @convention(c) (AnyObject, Selector) -> Void
            let close = unsafeBitCast(method_getImplementation(method), to: CloseFn.self)
            close(webView, closeSelector)
        }
    }

    func bypassSSL(for host: String) {
        sslBypassedHosts.insert(host)
    }

    static func isAttachmentResponse(_ response: URLResponse) -> Bool {
        guard let httpResponse = response as? HTTPURLResponse,
              let disposition = httpResponse.value(forHTTPHeaderField: "Content-Disposition")
        else {
            return false
        }
        let primaryDirective = disposition
            .split(separator: ";", maxSplits: 1)
            .first?
            .trimmingCharacters(in: .whitespacesAndNewlines)
            .lowercased()
        return primaryDirective == "attachment"
    }

    private func flushPendingNavigationIfNeeded() {
        if let pendingInteractionState {
            self.pendingInteractionState = nil
            isDOMReadyForCurrentNav = false
            webView.interactionState = pendingInteractionState
            return
        }

        if let pendingLoadRequest {
            self.pendingLoadRequest = nil
            isDOMReadyForCurrentNav = false
            let nav: WKNavigation?
            if let url = pendingLoadRequest.url, url.isFileURL {
                nav = webView.loadFileURL(url, allowingReadAccessTo: url.deletingLastPathComponent())
            } else {
                nav = webView.load(pendingLoadRequest)
            }
            activeNavigation = nav
            isNavigationInFlight = (nav != nil)
            return
        }

        if pendingReload {
            pendingReload = false
            reload()
        }
    }

    private func emitNavigationEvent(
        phase: BrowserNavigationPhase,
        url: URL?,
        title: String?,
        progress: Double,
        isLoading: Bool
    ) {
        if phase != .titleUpdated {
            lastEmittedNavigationState = (
                url: url,
                isLoading: isLoading,
                canGoBack: webView.canGoBack,
                canGoForward: webView.canGoForward
            )
        }
        delegate?.browserPage(
            self,
            didUpdateNavigation: BrowserNavigationEvent(
                phase: phase,
                url: url,
                title: title,
                progress: progress,
                isLoading: isLoading
            )
        )
    }

    static func isExternalAppURL(_ url: URL) -> Bool {
        guard let scheme = url.scheme?.lowercased(), !scheme.isEmpty else {
            return false
        }
        if scheme == "webkit-extension" {
            return false
        }
        return !WKWebView.handlesURLScheme(scheme)
    }

    func registerWithWebExtensionManager(tabID: UUID) {
        self.ownerTabID = tabID
        if #available(macOS 15.4, *) {
            WebExtensionManager.shared.registerWebView(
                webView,
                tabID: tabID,
                spaceID: spaceID,
                isPrivate: profile.isPrivate
            )
        }
    }

    @discardableResult
    static func openExternalURLIfHandled(
        _ url: URL,
        resolveApp: (URL) -> URL? = { NSWorkspace.shared.urlForApplication(toOpen: $0) },
        selfBundleID: String? = Bundle.main.bundleIdentifier,
        openURL: (URL) -> Bool = { NSWorkspace.shared.open($0) }
    ) -> Bool {
        guard isExternalAppURL(url), let appURL = resolveApp(url) else {
            return false
        }
        if let selfBundleID, Bundle(url: appURL)?.bundleIdentifier == selfBundleID {
            return false
        }
        return openURL(url)
    }

    static func shouldIgnoreNavigationError(_ error: Error) -> Bool {
        let nsError = error as NSError
        if nsError.domain == NSURLErrorDomain, nsError.code == NSURLErrorCancelled {
            return true
        }
        // WebKitErrorDomain non-page errors:
        // 101 CannotShowURL (unhandled custom scheme),
        // 102 FrameLoadInterruptedByPolicyChange (policy cancel, download, Universal/external handoff),
        // 204 PlugInWillHandleLoad (media/PDF handled natively).
        if nsError.domain == "WebKitErrorDomain",
           nsError.code == 101 || nsError.code == 102 || nsError.code == 204
        {
            return true
        }
        return false
    }

    private func handleCancelledNavigationError(_ error: Error) -> Bool {
        Self.shouldIgnoreNavigationError(error)
    }

    private func mapInjectionTime(_ injectionTime: BrowserUserScriptInjectionTime) -> WKUserScriptInjectionTime {
        switch injectionTime {
        case .atDocumentStart:
            return .atDocumentStart
        case .atDocumentEnd:
            return .atDocumentEnd
        }
    }

    // MARK: - Script Message Routing

    fileprivate func handleScriptMessage(_ message: WKScriptMessage) {
        if let sourceWebView = message.webView, sourceWebView !== webView {
            if let targetPage = Self.page(for: sourceWebView) {
                targetPage.deliverScriptMessage(message)
            }
            return
        }
        deliverScriptMessage(message)
    }

    private func deliverScriptMessage(_ message: WKScriptMessage) {
        if message.name == AgentRuntimeScriptStore.readyMessageName {
            if message.frameInfo.isMainFrame {
                isDOMReadyForCurrentNav = true
                resolveDOMReadyWaiters(with: .success(currentURL))
            } else {
                registerAgentSubframe(message: message)
            }
            return
        }
        if message.name == "networkActivity" {
            if let dict = message.body as? [String: Any],
               let active = dict["active"] as? Bool
            {
                hasActiveRealtimeConnections = active
            }
            return
        }
        if message.name == "listener", !webView.isLoading {
            // Document JS is live and reporting route/title state; no BFCache stall reload needed.
            pendingBackForwardToken = nil
        }
        if isActivelyScrolling {
            if message.name == "listener", !webView.isLoading {
                deferredScrollListenerBody = message.body
                return
            }
            if message.name == "linkHover", let str = message.body as? String, !str.isEmpty {
                return
            }
        }
        delegate?.browserPage(
            self,
            didReceiveScriptMessage: BrowserScriptMessage(name: message.name, body: message.body)
        )
    }

    fileprivate func handlePasskeyScriptMessage(
        _ message: WKScriptMessage,
        replyHandler: @escaping @MainActor (Any?, String?) -> Void
    ) {
        if let sourceWebView = message.webView, sourceWebView !== webView {
            if let targetPage = Self.page(for: sourceWebView) {
                targetPage.deliverPasskeyScriptMessage(message, replyHandler: replyHandler)
            } else {
                replyHandler(["error": "NotAllowedError", "message": "Unknown web view."], nil)
            }
            return
        }
        deliverPasskeyScriptMessage(message, replyHandler: replyHandler)
    }

    private func deliverPasskeyScriptMessage(
        _ message: WKScriptMessage,
        replyHandler: @escaping @MainActor (Any?, String?) -> Void
    ) {
        guard SettingsStore.shared.passkeyInterceptionEnabled else {
            replyHandler(["error": "NotSupportedError", "message": "Built-in passkeys are disabled in Settings."], nil)
            return
        }
        guard let payload = message.body as? [String: Any] else {
            replyHandler(["error": "DataError", "message": "Invalid passkey payload."], nil)
            return
        }

        let secOrigin = message.frameInfo.securityOrigin
        let frameOriginURL: URL? = {
            if !secOrigin.protocol.isEmpty, !secOrigin.host.isEmpty {
                var components = URLComponents()
                components.scheme = secOrigin.protocol
                components.host = secOrigin.host
                if secOrigin.port != 0 {
                    components.port = secOrigin.port
                }
                return components.url
            }
            return message.frameInfo.request.url ?? currentURL
        }()

        guard let (authoritativeOrigin, authoritativeHost) = LinoPasskeyAuthenticator.authoritativeSecureOrigin(from: frameOriginURL) else {
            replyHandler(["error": "SecurityError", "message": "Passkeys require a secure origin."], nil)
            return
        }

        let topOrigin = LinoPasskeyAuthenticator.authoritativeSecureOrigin(from: webView.url ?? currentURL)?.origin
        let isCrossOrigin = !message.frameInfo.isMainFrame && (topOrigin != nil && topOrigin != authoritativeOrigin)
        let hostWindow = webView.window
        let currentSpaceID = spaceID

        Task { @MainActor in
            let response = await PasskeyPromptCoordinator.shared.handleRequest(
                payload,
                authoritativeOrigin: authoritativeOrigin,
                authoritativeHost: authoritativeHost,
                isCrossOrigin: isCrossOrigin,
                spaceID: currentSpaceID,
                hostWindow: hostWindow
            )
            replyHandler(response, nil)
        }
    }

    func invokeUserscriptMenuCommand(scriptID: UUID, commandID: String) {
        guard !isPrivate, !isTornDown else { return }
        guard freezeState == .active else {
            resumePageIfNeeded { [weak self] in
                self?.invokeUserscriptMenuCommand(scriptID: scriptID, commandID: commandID)
            }
            return
        }
        guard let scriptLiteral = Self.jsonEncodedString(scriptID.uuidString),
              let cmdLiteral = Self.jsonEncodedString(commandID)
        else { return }
        let js = """
        (function() {
          var reg = window.__linoUserscriptRegistry;
          if (reg && reg[\(scriptLiteral)] && typeof reg[\(scriptLiteral)].invokeMenuCommand === 'function') {
            reg[\(scriptLiteral)].invokeMenuCommand(\(cmdLiteral));
          }
        })();
        """
        webView.evaluateJavaScript(js, in: nil, in: Self.userscriptWorld, completionHandler: nil)
    }

    private func installUserscriptObserversIfNeeded() {
        guard !isPrivate, ownsUserContentController else { return }
        userscriptsDidChangeObserver = NotificationCenter.default.addObserver(
            forName: .userscriptsDidChange,
            object: userscriptStore,
            queue: .main
        ) { [weak self] note in
            guard let self, !self.isTornDown else { return }
            if let changedSpace = note.userInfo?["spaceID"] as? UUID, changedSpace != self.spaceID {
                return
            }
            guard self.freezeState == .active else {
                self.pendingUserscriptRebuild = true
                return
            }
            self.rebuildUserScripts(
                on: self.webView.configuration.userContentController,
                targetURL: self.webView.url ?? self.currentAdBlockURL,
                forceRebuildStatic: false
            )
        }
        userscriptStorageDidChangeObserver = NotificationCenter.default.addObserver(
            forName: .userscriptStorageDidChange,
            object: userscriptStore,
            queue: .main
        ) { [weak self] note in
            guard let self, !self.isTornDown else { return }
            guard let changedSpace = note.userInfo?["spaceID"] as? UUID,
                  changedSpace == self.spaceID,
                  let scriptID = note.userInfo?["scriptID"] as? UUID,
                  self.activeUserscriptIDs.contains(scriptID),
                  let key = note.userInfo?["key"] as? String
            else { return }
            if let originID = note.userInfo?["originPageID"] as? ObjectIdentifier,
               originID == ObjectIdentifier(self)
            {
                return
            }
            let oldVal = note.userInfo?["oldValue"] as? UserscriptJSONValue
            let newVal = note.userInfo?["newValue"] as? UserscriptJSONValue
            self.pushRemoteUserscriptStorageChange(
                scriptID: scriptID,
                key: key,
                oldValue: oldVal,
                newValue: newVal
            )
        }
    }

    private func removeUserscriptObservers() {
        if let obs = userscriptsDidChangeObserver {
            NotificationCenter.default.removeObserver(obs)
            userscriptsDidChangeObserver = nil
        }
        if let obs = userscriptStorageDidChangeObserver {
            NotificationCenter.default.removeObserver(obs)
            userscriptStorageDidChangeObserver = nil
        }
    }

    private func clearUserscriptMenuCommands() {
        guard !userscriptMenuCommands.isEmpty else { return }
        userscriptMenuCommands.removeAll()
        delegate?.browserPage(self, didUpdateUserscriptMenuCommands: [])
    }

    private func pushRemoteUserscriptStorageChange(
        scriptID: UUID,
        key: String,
        oldValue: UserscriptJSONValue?,
        newValue: UserscriptJSONValue?
    ) {
        // Never wake a deep-frozen background tab just for a cross-tab storage broadcast.
        guard freezeState == .active else { return }
        guard let scriptLit = Self.jsonEncodedString(scriptID.uuidString),
              let keyLit = Self.jsonEncodedString(key)
        else { return }
        let oldLit = oldValue.flatMap(Self.jsonEncodedValue) ?? "undefined"
        let newLit = newValue.flatMap(Self.jsonEncodedValue) ?? "undefined"
        let js = """
        (function() {
          var reg = window.__linoUserscriptRegistry;
          if (reg && reg[\(scriptLit)] && typeof reg[\(scriptLit)].onStorageChange === 'function') {
            reg[\(scriptLit)].onStorageChange(\(keyLit), \(oldLit), \(newLit), true);
          }
        })();
        """
        webView.evaluateJavaScript(js, in: nil, in: Self.userscriptWorld, completionHandler: nil)
    }

    fileprivate func handleUserscriptScriptMessage(
        _ message: WKScriptMessage,
        replyHandler: @escaping @MainActor (Any?, String?) -> Void
    ) {
        if let sourceWebView = message.webView, sourceWebView !== webView {
            if let targetPage = Self.page(for: sourceWebView) {
                targetPage.deliverUserscriptScriptMessage(message, replyHandler: replyHandler)
            } else {
                replyHandler(["error": "Unknown web view"], nil)
            }
            return
        }
        deliverUserscriptScriptMessage(message, replyHandler: replyHandler)
    }

    private func deliverUserscriptScriptMessage(
        _ message: WKScriptMessage,
        replyHandler: @escaping @MainActor (Any?, String?) -> Void
    ) {
        guard !isPrivate, !isTornDown else {
            replyHandler(["error": "Userscripts disabled"], nil)
            return
        }
        if let frameURL = message.frameInfo.request.url, !UserscriptURLMatcher.isSupportedWebURL(frameURL) {
            replyHandler(["error": "Unsupported frame scheme"], nil)
            return
        }
        guard let body = message.body as? [String: Any],
              let action = body["action"] as? String,
              let scriptIDRaw = body["scriptID"] as? String,
              let scriptID = UUID(uuidString: scriptIDRaw)
        else {
            replyHandler(["error": "Invalid userscript message"], nil)
            return
        }

        let scriptName = (body["scriptName"] as? String) ?? ""
        let pageObjectID = ObjectIdentifier(self)

        MainActor.assumeIsolated {
            guard userscriptStore.record(for: scriptID)?.isEnabled(in: spaceID) == true else {
                replyHandler(["error": "Userscript is not enabled in this Space"], nil)
                return
            }

            switch action {
            case "storage.set":
                guard let key = body["key"] as? String else {
                    replyHandler(["error": "Missing key"], nil)
                    return
                }
                let val = UserscriptJSONValue.fromFoundationObject(body["value"])
                userscriptStore.setStorageValue(
                    val,
                    forKey: key,
                    spaceID: spaceID,
                    scriptID: scriptID,
                    originPageID: pageObjectID
                )
                replyHandler(["ok": true], nil)

            case "storage.delete":
                guard let key = body["key"] as? String else {
                    replyHandler(["error": "Missing key"], nil)
                    return
                }
                userscriptStore.deleteStorageValue(
                    forKey: key,
                    spaceID: spaceID,
                    scriptID: scriptID,
                    originPageID: pageObjectID
                )
                replyHandler(["ok": true], nil)

            case "menu.register":
                guard let commandID = body["commandID"] as? String,
                      let caption = body["caption"] as? String,
                      !caption.isEmpty
                else {
                    replyHandler(["ok": false], nil)
                    return
                }
                let cmd = UserscriptMenuCommand(
                    scriptID: scriptID,
                    scriptName: scriptName,
                    commandID: commandID,
                    caption: caption
                )
                if let idx = userscriptMenuCommands.firstIndex(where: { $0.id == cmd.id }) {
                    userscriptMenuCommands[idx] = cmd
                } else {
                    userscriptMenuCommands.append(cmd)
                }
                delegate?.browserPage(self, didUpdateUserscriptMenuCommands: userscriptMenuCommands)
                replyHandler(["ok": true], nil)

            case "menu.unregister":
                if let commandID = body["commandID"] as? String {
                    let targetID = "\(scriptID.uuidString):\(commandID)"
                    userscriptMenuCommands.removeAll { $0.id == targetID }
                    delegate?.browserPage(self, didUpdateUserscriptMenuCommands: userscriptMenuCommands)
                }
                replyHandler(["ok": true], nil)

            case "openInTab":
                if let rawURL = body["url"] as? String,
                   let target = URL(string: rawURL),
                   UserscriptURLMatcher.isSupportedWebURL(target)
                {
                    delegate?.browserPage(self, didRequestOpenInNewTab: target)
                    replyHandler(["ok": true], nil)
                } else {
                    replyHandler(["error": "Unsupported URL"], nil)
                }

            case "xhr.send":
                guard let requestID = body["requestID"] as? String,
                      let urlString = body["url"] as? String
                else {
                    replyHandler(["error": "Invalid XHR request", "status": 0], nil)
                    return
                }
                let method = (body["method"] as? String) ?? "GET"
                let headers = (body["headers"] as? [String: String]) ?? [:]
                let responseType = (body["responseType"] as? String) ?? ""
                let timeoutMs = (body["timeout"] as? Double) ?? 0
                let anonymous = (body["anonymous"] as? Bool) ?? false
                let bodyData: Data? = {
                    guard let raw = body["data"] as? String else { return nil }
                    if (body["dataIsBase64"] as? Bool) == true {
                        return Data(base64Encoded: raw)
                    }
                    return raw.data(using: .utf8)
                }()
                let req = UserscriptXHRRequest(
                    requestID: requestID,
                    method: method,
                    urlString: urlString,
                    headers: headers,
                    bodyData: bodyData,
                    responseType: responseType,
                    timeoutMs: timeoutMs,
                    anonymous: anonymous
                )
                UserscriptXHRService.shared.send(
                    req,
                    spaceID: spaceID,
                    pageID: pageObjectID
                ) { responsePayload in
                    replyHandler(responsePayload, nil)
                }

            case "xhr.abort":
                if let requestID = body["requestID"] as? String {
                    UserscriptXHRService.shared.abort(requestID: requestID)
                }
                replyHandler(["ok": true], nil)

            default:
                replyHandler(["error": "Unknown action"], nil)
            }
        }
    }

    private static func jsonEncodedString(_ value: String) -> String? {
        guard let data = try? JSONSerialization.data(withJSONObject: [value], options: []),
              let str = String(data: data, encoding: .utf8),
              str.count >= 2
        else { return nil }
        return String(str.dropFirst().dropLast())
    }

    private static func jsonEncodedValue(_ value: UserscriptJSONValue) -> String? {
        guard let data = try? JSONEncoder().encode(value),
              let str = String(data: data, encoding: .utf8)
        else { return nil }
        return str
    }

    fileprivate func handleAutofillScriptMessage(
        _ message: WKScriptMessage,
        replyHandler: @escaping @MainActor (Any?, String?) -> Void
    ) {
        if let sourceWebView = message.webView, sourceWebView !== webView {
            if let targetPage = Self.page(for: sourceWebView) {
                targetPage.deliverAutofillScriptMessage(message, replyHandler: replyHandler)
            } else {
                replyHandler("{}", nil)
            }
            return
        }
        deliverAutofillScriptMessage(message, replyHandler: replyHandler)
    }

    private func deliverAutofillScriptMessage(
        _ message: WKScriptMessage,
        replyHandler: @escaping @MainActor (Any?, String?) -> Void
    ) {
        guard DuckDuckGoAutofillScriptBuilder.verifySecret(in: message.body, expectedSecret: autofillSecret) else {
            replyHandler("{}", nil)
            return
        }
        if message.name == DuckDuckGoAutofillScriptBuilder.runtimeRequestMessageName {
            guard let runtimeSource = buildAutofillRuntimeSource() else {
                replyHandler("{\"loaded\":false}", nil)
                return
            }
            let targetWebView = message.webView ?? webView
            targetWebView.evaluateJavaScript(
                runtimeSource,
                in: message.frameInfo,
                in: Self.autofillWorld
            ) { result in
                switch result {
                case .success:
                    replyHandler("{\"loaded\":true}", nil)
                case .failure:
                    replyHandler("{\"loaded\":false}", nil)
                }
            }
            return
        }
        guard let delegate else {
            replyHandler("{}", nil)
            return
        }
        let frameURL = message.frameInfo.request.url ?? currentURL
        delegate.browserPage(
            self,
            didReceiveAutofillMessage: message.name,
            body: message.body,
            frameURL: frameURL,
            isMainFrame: message.frameInfo.isMainFrame,
            replyHandler: replyHandler
        )
    }

    // MARK: - WKNavigationDelegate

    func webView(
        _ webView: WKWebView,
        decidePolicyFor navigationAction: WKNavigationAction,
        preferences: WKWebpagePreferences,
        decisionHandler: @escaping (WKNavigationActionPolicy, WKWebpagePreferences) -> Void
    ) {
        Self.applyGlobalPrivacyControlPolicy(
            environmentSettings: pageConfiguration.environmentSettings,
            privacySettings: pageConfiguration.privacySettings,
            to: preferences
        )

        if navigationAction.targetFrame?.isMainFrame != false,
           let url = navigationAction.request.url,
           UserscriptAutoDetector.isUserscriptURL(url)
        {
            let isLinkOrDownload = navigationAction.shouldPerformDownload
                || navigationAction.navigationType == .linkActivated
            delegate?.browserPage(self, didDetectUserscriptURL: url, isExplicitUserAction: true)
            if isLinkOrDownload {
                isNavigationInFlight = false
                activeNavigation = nil
                resolveNavigationWaiters(with: .success(webView.url))
                decisionHandler(.cancel, preferences)
                return
            }
        }

        if navigationAction.shouldPerformDownload {
            isDownloadNavigation = true
            decisionHandler(.download, preferences)
            return
        }

        if let url = navigationAction.request.url, Self.isExternalAppURL(url) {
            if navigationAction.targetFrame?.isMainFrame != false {
                isNavigationInFlight = false
                activeNavigation = nil
                resolveNavigationWaiters(with: .success(webView.url))
            }
            decisionHandler(.cancel, preferences)
            DispatchQueue.main.async {
                _ = Self.openExternalURLIfHandled(url)
            }
            return
        }

        let action = BrowserNavigationAction(
            request: navigationAction.request,
            modifierFlags: navigationAction.modifierFlags
        )

        let policy = delegate?.browserPage(self, decidePolicyFor: action) ?? .allow
        if case .allow = policy,
           ownsUserContentController,
           navigationAction.targetFrame?.isMainFrame == true,
           let targetURL = navigationAction.request.url
        {
            // BFCache restores and non-HTTP navigations skip decidePolicyFor navigationResponse;
            // clear challenge bypass up front so Space isolation can never remain stuck off.
            let isHTTPNavigation = targetURL.scheme == "http" || targetURL.scheme == "https"
            if isChallengeResponseBypassActive && (navigationAction.navigationType == .backForward || !isHTTPNavigation) {
                isChallengeResponseBypassActive = false
                lastMainFrameResponseWasChallenge = false
            }
            // Never gate decisionHandler on AdBlock — cache miss resolves in the background.
            switch updateAdBlockContentRulesAndCheckScripts(for: targetURL) {
            case .hit(let cached):
                applyUserScripts(
                    on: webView.configuration.userContentController,
                    nextAdvanced: cached,
                    forceRebuildStatic: false
                )
            case .miss:
                let privacy = pageConfiguration.privacySettings
                AdBlockEngine.shared.resolveAdvancedUserScriptsAsync(
                    for: targetURL,
                    privacySettings: privacy
                ) { [weak self] resolved in
                    guard let self, self.currentAdBlockURL == targetURL else { return }
                    self.applyUserScripts(
                        on: self.webView.configuration.userContentController,
                        nextAdvanced: resolved,
                        forceRebuildStatic: false
                    )
                }
            }
        }

        switch policy {
        case .allow:
            let isMainFrame = navigationAction.targetFrame?.isMainFrame == true
            let isRedirect = isMainFrame && Self.isRedirectNavigation(navigationAction)
            let isFormOrPost = (navigationAction.request.httpMethod ?? "GET") != "GET"
                || navigationAction.navigationType == .formSubmitted
                || navigationAction.navigationType == .formResubmitted
            if isMainFrame {
                if isFormOrPost {
                    pendingFormOrPostRedirect = true
                } else if !isRedirect {
                    pendingFormOrPostRedirect = false
                }
            }
            // WebKit sends the system Accept-Language on link clicks/redirects; re-issue with the Space's.
            if let acceptLanguageHeader,
               isMainFrame,
               Self.needsAcceptLanguageReissue(
                   request: navigationAction.request,
                   navigationType: navigationAction.navigationType,
                   currentURL: webView.url,
                   acceptLanguage: acceptLanguageHeader,
                   isPostOrChallengeRedirect: isRedirect && pendingFormOrPostRedirect,
                   isPopup: isPopupPage,
                   isRedirect: isRedirect
               )
            {
                decisionHandler(.cancel, preferences)
                var request = navigationAction.request
                request.setValue(acceptLanguageHeader, forHTTPHeaderField: "Accept-Language")
                load(request)
                return
            }
            if isMainFrame {
                provisionalRequestURL = navigationAction.request.url
            }
            decisionHandler(.allow, preferences)
        case .cancel:
            if navigationAction.targetFrame?.isMainFrame != false {
                isNavigationInFlight = false
                activeNavigation = nil
                resolveNavigationWaiters(with: .success(webView.url))
            }
            decisionHandler(.cancel, preferences)
        case .openInNewTab:
            if let url = navigationAction.request.url {
                delegate?.browserPage(self, didRequestOpenInNewTab: url)
            }
            decisionHandler(.cancel, preferences)
        }
    }

    private func updateAdBlockContentRulesAndCheckScripts(for targetURL: URL) -> AdBlockEngine.AdvancedScriptsCacheLookup {
        currentAdBlockURL = targetURL
        let privacy = pageConfiguration.privacySettings
        let bypassed = !privacy.adBlock.enabled || privacy.adBlock.isDomainAllowed(for: targetURL)
        let contentController = webView.configuration.userContentController

        if lastAppliedAdBlockBypass != bypassed {
            lastAppliedAdBlockBypass = bypassed
            let rulesGen = nextContentRuleListGeneration()
            if !BrowserPrivacyService.shared.applyCachedContentRuleListsIfReady(
                to: contentController,
                privacySettings: privacy,
                url: targetURL,
                liteMode: isLiteRuleListDesired
            ) {
                BrowserPrivacyService.shared.applyContentRuleLists(
                    to: contentController,
                    privacySettings: privacy,
                    url: targetURL,
                    liteMode: isLiteRuleListDesired,
                    shouldApply: { [weak self] in
                        self?.contentRuleListGeneration == rulesGen
                    }
                ) {}
            }
        }

        return AdBlockEngine.shared.cachedAdvancedUserScriptsIfReady(
            for: targetURL,
            privacySettings: privacy
        )
    }

    func webView(_ webView: WKWebView, navigationAction: WKNavigationAction, didBecome download: WKDownload) {
        let downloadURL = navigationAction.request.url ?? currentURL ?? URL(string: "about:blank")!
        let task = BrowserDownloadTask(download: download, originalURL: downloadURL)
        delegate?.browserPage(self, didStartDownload: task)
        isDownloadNavigation = false
        originalURL = nil
    }

    func webView(_ webView: WKWebView, didStartProvisionalNavigation navigation: WKNavigation!) {
        // Ignore stale provisional callbacks from an earlier navigation (e.g. about:blank) once a newer load is active or queued.
        if let active = activeNavigation, active !== navigation {
            return
        }
        if pendingLoadRequest != nil || pendingReload {
            return
        }
        beginNavigationRequest()
        activeNavigation = navigation
        isNavigationInFlight = true
        isDOMReadyForCurrentNav = false
        clearDeferredScrollUpdates()
        if !isDownloadNavigation {
            originalURL = lastCommittedURL
            emitNavigationEvent(
                phase: .started,
                url: webView.url,
                title: webView.title,
                progress: 10.0,
                isLoading: true
            )
        }
    }

    private func registerAgentSubframe(message: WKScriptMessage) {
        let info = message.frameInfo
        let body = message.body as? [String: Any]
        let url = (body?["url"] as? String) ?? info.request.url?.absoluteString ?? ""
        let title = (body?["title"] as? String) ?? ""
        let origin: String = {
            if let explicit = body?["origin"] as? String, !explicit.isEmpty, explicit != "null" {
                return explicit
            }
            let sec = info.securityOrigin
            if sec.host.isEmpty { return "" }
            return sec.port > 0 ? "\(sec.protocol)://\(sec.host):\(sec.port)" : "\(sec.protocol)://\(sec.host)"
        }()

        // Update existing entry if same URL was already registered for this navigation
        if let existingID = agentFrameOrder.first(where: { agentFrames[$0]?.url == url && !url.isEmpty }) {
            agentFrames[existingID] = AgentFrameEntry(
                frameID: existingID,
                frameInfo: info,
                url: url,
                title: title,
                origin: origin
            )
            return
        }

        // Cap tracked frames per navigation to avoid unbounded growth on ad-heavy pages
        if agentFrameOrder.count >= 24 {
            let oldest = agentFrameOrder.removeFirst()
            agentFrames.removeValue(forKey: oldest)
        }
        nextAgentFrameCounter += 1
        let fid = "f\(nextAgentFrameCounter)"
        agentFrameOrder.append(fid)
        agentFrames[fid] = AgentFrameEntry(
            frameID: fid,
            frameInfo: info,
            url: url,
            title: title,
            origin: origin
        )
    }

    func webView(_ webView: WKWebView, didCommit navigation: WKNavigation!) {
        provisionalRequestURL = nil
        pendingFormOrPostRedirect = false
        backForwardDidCommit = true
        hasActiveRealtimeConnections = false
        clearDeferredScrollUpdates()
        hasCapturedScrollForCurrentHide = false
        navigationGeneration &+= 1
        staticSVGFlushTask?.cancel()
        staticSVGFlushTask = nil
        pendingStaticSVGReplacements.removeAll()
        inspectedSVGURLsForCurrentNav.removeAll()
        syncResourceLoadDelegate(for: webView.url)
        lastNavigationErrorMessage = nil
        clearUserscriptMenuCommands()
        agentFrames.removeAll()
        agentFrameOrder.removeAll()
        nextAgentFrameCounter = 0
        let wasChallenge = lastMainFrameResponseWasChallenge
        lastMainFrameResponseWasChallenge = false
        if !wasChallenge, isChallengeResponseBypassActive, ownsUserContentController {
            isChallengeResponseBypassActive = false
            rebuildUserScripts(
                on: webView.configuration.userContentController,
                targetURL: webView.url ?? currentAdBlockURL,
                forceRebuildStatic: false
            )
        }
        invalidateWebViewDisplay()
        if !isDownloadNavigation {
            lastCommittedURL = webView.url
            emitNavigationEvent(
                phase: .committed,
                url: webView.url,
                title: webView.title,
                progress: max(webView.estimatedProgress * 100.0, 20.0),
                isLoading: true
            )
        }
    }

    func webView(_ webView: WKWebView, didFinish navigation: WKNavigation!) {
        let isCurrent = finishNavigationTrackingIfCurrent(navigation)
        if !isCurrent && (activeNavigation != nil || pendingLoadRequest != nil || pendingReload) {
            return
        }
        if isCurrent {
            isDOMReadyForCurrentNav = true
        }
        invalidateWebViewDisplay()
        if !isDownloadNavigation {
            lastCommittedURL = webView.url
            emitNavigationEvent(
                phase: .finished,
                url: webView.url,
                title: webView.title,
                progress: 100.0,
                isLoading: false
            )
            originalURL = nil
        }
        if isCurrent {
            resolveNavigationWaiters(with: .success(webView.url))
        }
        if let token = pendingBackForwardToken {
            verifyBackForwardRenderedIfNeeded(token: token)
        }
        replayCachedStaticSVGReplacementsIfNeeded()
        probePageForAnimatedSVGMonitoringIfNeeded()
        trimMemoryIfHeavy(isActive: true)
    }

    func webView(_ webView: WKWebView, didFail navigation: WKNavigation!, withError error: Error) {
        let isCurrent = finishNavigationTrackingIfCurrent(navigation)
        if !isCurrent && (activeNavigation != nil || pendingLoadRequest != nil || pendingReload) {
            return
        }
        pendingFormOrPostRedirect = false
        guard !isDownloadNavigation else {
            originalURL = nil
            if isCurrent {
                resolveNavigationWaiters(with: .success(webView.url))
            }
            return
        }

        emitNavigationEvent(
            phase: .finished,
            url: webView.url,
            title: webView.title,
            progress: 100.0,
            isLoading: false
        )

        if handleCancelledNavigationError(error) {
            if isCurrent {
                resolveNavigationWaiters(with: .success(webView.url))
            }
        } else {
            lastNavigationErrorMessage = error.localizedDescription
            delegate?.browserPage(self, didFailNavigationWith: error, failingURL: webView.url)
            if isCurrent {
                resolveNavigationWaiters(with: .failure(error))
            }
        }
        originalURL = nil
    }

    func webView(_ webView: WKWebView, didFailProvisionalNavigation navigation: WKNavigation!, withError error: Error) {
        let isCurrent = finishNavigationTrackingIfCurrent(navigation)
        if !isCurrent && (activeNavigation != nil || pendingLoadRequest != nil || pendingReload) {
            return
        }
        pendingFormOrPostRedirect = false
        guard !isDownloadNavigation else {
            originalURL = nil
            if isCurrent {
                resolveNavigationWaiters(with: .success(webView.url))
            }
            return
        }

        let ignored = handleCancelledNavigationError(error)
        let restoredURL = ignored ? (webView.url ?? originalURL) : webView.url
        emitNavigationEvent(
            phase: .finished,
            url: restoredURL,
            title: webView.title,
            progress: 100.0,
            isLoading: false
        )

        if ignored {
            originalURL = nil
            if isCurrent {
                resolveNavigationWaiters(with: .success(restoredURL))
            }
            return
        }

        let nsError = error as NSError
        let failingURL = nsError.userInfo[NSURLErrorFailingURLErrorKey] as? URL
            ?? (nsError.userInfo[NSURLErrorFailingURLStringErrorKey] as? String).flatMap { URL(string: $0) }
            ?? provisionalRequestURL
            ?? webView.url
        provisionalRequestURL = nil
        lastNavigationErrorMessage = error.localizedDescription
        delegate?.browserPage(self, didFailNavigationWith: error, failingURL: failingURL)
        if isCurrent {
            resolveNavigationWaiters(with: .failure(error))
        }
        originalURL = nil
    }

    func webView(
        _ webView: WKWebView,
        didReceive challenge: URLAuthenticationChallenge,
        completionHandler: @escaping (URLSession.AuthChallengeDisposition, URLCredential?) -> Void
    ) {
        let authMethod = challenge.protectionSpace.authenticationMethod
        if authMethod == NSURLAuthenticationMethodServerTrust,
           let serverTrust = challenge.protectionSpace.serverTrust,
           sslBypassedHosts.contains(challenge.protectionSpace.host)
        {
            completionHandler(.useCredential, URLCredential(trust: serverTrust))
            return
        }

        if authMethod == NSURLAuthenticationMethodHTTPBasic
            || authMethod == NSURLAuthenticationMethodHTTPDigest
            || authMethod == NSURLAuthenticationMethodDefault
        {
            guard let delegate else {
                completionHandler(.performDefaultHandling, nil)
                return
            }
            let info = BrowserHTTPAuthenticationChallenge(
                host: challenge.protectionSpace.host,
                port: challenge.protectionSpace.port,
                realm: challenge.protectionSpace.realm,
                previousFailureCount: challenge.previousFailureCount
            )
            delegate.browserPage(self, requestHTTPAuthenticationFor: info) { creds in
                if let creds {
                    let credential = URLCredential(
                        user: creds.username,
                        password: creds.password,
                        persistence: .forSession
                    )
                    completionHandler(.useCredential, credential)
                } else {
                    completionHandler(.cancelAuthenticationChallenge, nil)
                }
            }
            return
        }

        completionHandler(.performDefaultHandling, nil)
    }

    func webViewWebContentProcessDidTerminate(_ webView: WKWebView) {
        isNavigationInFlight = false
        activeNavigation = nil
        hasActiveRealtimeConnections = false
        resolveNavigationWaiters(with: .failure(CancellationError()))
        freezeTransitionGeneration &+= 1
        cancelFreezeWatchdog()
        freezeState = .active
        resumeRequestedDuringSuspend = false
        applyPendingMagnificationIfNeeded()
        flushPendingResumeActions()
        delegate?.browserPageWebContentProcessDidTerminate(self)
    }

    func webView(
        _ webView: WKWebView,
        decidePolicyFor navigationResponse: WKNavigationResponse,
        decisionHandler: @escaping (WKNavigationResponsePolicy) -> Void
    ) {
        if navigationResponse.isForMainFrame,
           let responseURL = navigationResponse.response.url,
           UserscriptAutoDetector.isUserscriptURL(
               responseURL,
               suggestedFilename: navigationResponse.response.suggestedFilename
           )
        {
            let wouldDownload = !navigationResponse.canShowMIMEType || Self.isAttachmentResponse(navigationResponse.response)
            delegate?.browserPage(self, didDetectUserscriptURL: responseURL, isExplicitUserAction: true)
            if wouldDownload {
                isDownloadNavigation = false
                originalURL = nil
                decisionHandler(.cancel)
                return
            }
        }

        if navigationResponse.canShowMIMEType, !Self.isAttachmentResponse(navigationResponse.response) {
            if navigationResponse.isForMainFrame, ownsUserContentController {
                let shouldBypass = Self.isAntiBotChallengeResponse(navigationResponse.response)
                lastMainFrameResponseWasChallenge = shouldBypass
                if shouldBypass != isChallengeResponseBypassActive {
                    isChallengeResponseBypassActive = shouldBypass
                    let nextAdvanced: (scripts: [WKUserScript], fingerprint: String)? = {
                        guard !shouldBypass,
                              let targetURL = navigationResponse.response.url ?? currentAdBlockURL
                        else { return nil }
                        let lookup = AdBlockEngine.shared.cachedAdvancedUserScriptsIfReady(
                            for: targetURL,
                            privacySettings: pageConfiguration.privacySettings
                        )
                        if case .hit(let resolved) = lookup { return resolved }
                        return nil
                    }()
                    applyUserScripts(
                        on: webView.configuration.userContentController,
                        nextAdvanced: nextAdvanced,
                        forceRebuildStatic: false
                    )
                }
            }
            isDownloadNavigation = false
            originalURL = nil
            decisionHandler(.allow)
            return
        }

        isDownloadNavigation = true
        emitNavigationEvent(
            phase: .finished,
            url: originalURL,
            title: webView.title,
            progress: 0,
            isLoading: false
        )
        decisionHandler(.download)
    }

    func webView(_ webView: WKWebView, navigationResponse: WKNavigationResponse, didBecome download: WKDownload) {
        guard let downloadURL = navigationResponse.response.url else { return }
        let task = BrowserDownloadTask(download: download, originalURL: downloadURL)
        delegate?.browserPage(self, didStartDownload: task)
        isDownloadNavigation = false
        originalURL = nil
    }

    // MARK: - WKUIDelegate

    /// Reports the host NSWindow frame to WebKit (`WebChromeClient::windowRect`) just like Safari so
    /// `window.outerWidth`, `window.outerHeight`, `screenX`, and `screenY` stay non-zero instead of
    /// returning `0` (which bot detectors such as BrowserScan flag as "Headless browser detected").
    @objc(_webView:getWindowFrameWithCompletionHandler:)
    func _webView(
        _ webView: WKWebView,
        getWindowFrameWithCompletionHandler completionHandler: @escaping (CGRect) -> Void
    ) {
        let candidate = webView.window?.frame
            ?? NSApp.keyWindow?.frame
            ?? NSApp.mainWindow?.frame
        if let candidate, candidate.width > 0, candidate.height > 0 {
            completionHandler(candidate)
            return
        }
        completionHandler(CGRect(
            x: 0,
            y: 0,
            width: max(webView.bounds.width, 1280),
            height: max(webView.bounds.height, 800)
        ))
    }

    @objc(_webView:mouseDidMoveOverElement:withFlags:userInfo:)
    func _webView(
        _ webView: WKWebView,
        mouseDidMoveOverElement hitTestResult: NSObject?,
        withFlags flags: UInt,
        userInfo: Any?
    ) {
        guard !isTornDown, !isActivelyScrolling else { return }
        let urlString: String
        if let hitTestResult, hitTestResult.responds(to: Self.absoluteLinkURLSelector) {
            urlString = (hitTestResult.value(forKey: "absoluteLinkURL") as? URL)?.absoluteString ?? ""
        } else {
            urlString = ""
        }
        let normalized = urlString.isEmpty ? nil : urlString
        guard normalized != lastNativeHoveredURL else { return }
        lastNativeHoveredURL = normalized
        delegate?.browserPage(
            self,
            didReceiveScriptMessage: BrowserScriptMessage(name: "linkHover", body: urlString)
        )
    }

    func webView(
        _ webView: WKWebView,
        requestMediaCapturePermissionFor origin: WKSecurityOrigin,
        initiatedByFrame frame: WKFrameInfo,
        decisionHandler: @escaping (WKPermissionDecision) -> Void
    ) {
        guard let delegate else {
            decisionHandler(.deny)
            return
        }
        let pageURL = URL(string: "\(origin.protocol)://\(origin.host):\(origin.port)")
        delegate.browserPage(self, requestPermission: .mediaCapture, origin: pageURL) { decision in
            decisionHandler(decision == .grant ? .grant : .deny)
        }
    }

    func webView(
        _ webView: WKWebView,
        runOpenPanelWith parameters: WKOpenPanelParameters,
        initiatedByFrame frame: WKFrameInfo,
        completionHandler: @escaping ([URL]?) -> Void
    ) {
        guard let delegate else {
            completionHandler(nil)
            return
        }
        delegate.browserPage(
            self,
            runOpenPanelWith: BrowserOpenPanelOptions(
                allowsDirectories: parameters.allowsDirectories,
                allowsMultipleSelection: parameters.allowsMultipleSelection
            ),
            completion: completionHandler
        )
    }

    /// Applies Safari-parity timer throttling, off-main-thread AX isolation, idle scheduling, and
    /// WebKit rendering optimizations that avoid root-layer fixed-position repaints and main-thread
    /// CSS animation stalls while keeping AppKit gestures, 60fps pacing, and Safari's default
    /// (non-experimental) SVG engine intact.
    static func applyPerformancePreferences(to preferences: WKPreferences) {
        invokeBoolSetter("_setHiddenPageDOMTimerThrottlingAutoIncreases:", value: true, on: preferences)
        invokeBoolSetter("_setPageVisibilityBasedProcessSuppressionEnabled:", value: true, on: preferences)
        invokeBoolSetter("_setInvisibleMediaAutoplayNotPermitted:", value: true, on: preferences)
        invokeBoolSetter("_setAccessibilityIsolatedTreeEnabled:", value: true, on: preferences)
        setWebKitFeature("AcceleratedCompositingForFixedPositionEnabled", enabled: true, on: preferences)
        setWebKitFeature("ThreadedTimeBasedAnimationsEnabled", enabled: true, on: preferences)
        setWebKitFeature("RequestIdleCallbackEnabled", enabled: true, on: preferences)
        setWebKitFeature("EventHandlerDrivenSmoothKeyboardScrollingEnabled", enabled: true, on: preferences)
        setWebKitFeature("AsynchronousSpellCheckingEnabled", enabled: true, on: preferences)
        setWebKitFeature("MultiProcessBackForwardCacheEnabled", enabled: true, on: preferences)
    }

    static func applyStorageBlockingPolicy(for policy: CookiesPolicy, to preferences: WKPreferences) {
        let rawPolicy: Int
        switch policy {
        case .allowAll:
            rawPolicy = 0 // WKStorageBlockingPolicyAllowAll
        case .blockThirdParty:
            rawPolicy = 1 // WKStorageBlockingPolicyBlockThirdParty
        case .blockAll:
            rawPolicy = 2 // WKStorageBlockingPolicyBlockAll
        }
        let selector = NSSelectorFromString("_setStorageBlockingPolicy:")
        guard let method = class_getInstanceMethod(type(of: preferences), selector) else { return }
        typealias SetterFn = @convention(c) (AnyObject, Selector, Int) -> Void
        let fn = unsafeBitCast(method_getImplementation(method), to: SetterFn.self)
        fn(preferences, selector, rawPolicy)
    }

    private static let webKitFeaturesByKey: [String: AnyObject] = {
        let featuresSelector = NSSelectorFromString("_features")
        guard WKPreferences.responds(to: featuresSelector),
              let raw = WKPreferences.perform(featuresSelector)?.takeUnretainedValue() as? [AnyObject]
        else {
            return [:]
        }
        var map: [String: AnyObject] = [:]
        let keySelector = NSSelectorFromString("key")
        for feature in raw {
            guard feature.responds(to: keySelector),
                  let key = feature.perform(keySelector)?.takeUnretainedValue() as? String
            else { continue }
            map[key] = feature
        }
        return map
    }()

    private static func invokeBoolSetter(_ selectorName: String, value: Bool, on target: AnyObject) {
        let selector = NSSelectorFromString(selectorName)
        guard let method = class_getInstanceMethod(type(of: target), selector) else { return }
        typealias SetterFn = @convention(c) (AnyObject, Selector, Bool) -> Void
        let fn = unsafeBitCast(method_getImplementation(method), to: SetterFn.self)
        fn(target, selector, value)
    }

    private static func invokeDoubleSetter(_ selectorName: String, value: Double, on target: AnyObject) {
        let selector = NSSelectorFromString(selectorName)
        guard let method = class_getInstanceMethod(type(of: target), selector) else { return }
        typealias SetterFn = @convention(c) (AnyObject, Selector, Double) -> Void
        let fn = unsafeBitCast(method_getImplementation(method), to: SetterFn.self)
        fn(target, selector, value)
    }

    private static func setWebKitFeature(_ key: String, enabled: Bool, on preferences: WKPreferences) {
        guard let feature = webKitFeaturesByKey[key] else { return }
        let selector = NSSelectorFromString("_setEnabled:forFeature:")
        guard let method = class_getInstanceMethod(type(of: preferences), selector) else { return }
        typealias SetterFn = @convention(c) (AnyObject, Selector, Bool, AnyObject) -> Void
        let fn = unsafeBitCast(method_getImplementation(method), to: SetterFn.self)
        fn(preferences, selector, enabled, feature)
    }

    static func shouldEnableGlobalPrivacyControl(
        environmentSettings: SpaceEnvironmentSettings,
        privacySettings: SpacePrivacySettings
    ) -> Bool {
        privacySettings.blockThirdPartyTrackers || environmentSettings.isIsolationEnabled
    }

    static func applyGlobalPrivacyControlPolicy(
        environmentSettings: SpaceEnvironmentSettings,
        privacySettings: SpacePrivacySettings,
        to webpagePreferences: WKWebpagePreferences
    ) {
        let selector = globalPrivacyControlSelector
        guard let method = class_getInstanceMethod(type(of: webpagePreferences), selector) else { return }
        typealias SetterFn = @convention(c) (AnyObject, Selector, Bool) -> Void
        let fn = unsafeBitCast(method_getImplementation(method), to: SetterFn.self)
        fn(
            webpagePreferences,
            selector,
            shouldEnableGlobalPrivacyControl(
                environmentSettings: environmentSettings,
                privacySettings: privacySettings
            )
        )
    }

    /// Native WebKit font visibility: hides user-installed fonts but keeps macOS-bundled ones, like stock Safari.
    static func applyUserInstalledFontsPolicy(for settings: SpaceEnvironmentSettings, to preferences: WKPreferences) {
        let allow = !(settings.isIsolationEnabled && settings.fontIsolationEnabled)
        invokeBoolSetter("_setShouldAllowUserInstalledFonts:", value: allow, on: preferences)
    }

    /// Applies zero-JS native WebKit privacy hardening (fonts, ICE filtering, speculative DNS prefetch,
    /// Safari Link Tracking Protection, and Global Privacy Control) with runtime selector guards.
    static func applyNativePrivacyPolicies(
        environmentSettings: SpaceEnvironmentSettings,
        privacySettings: SpacePrivacySettings,
        to preferences: WKPreferences,
        webpagePreferences: WKWebpagePreferences? = nil
    ) {
        applyUserInstalledFontsPolicy(for: environmentSettings, to: preferences)

        let filterICECandidates = !environmentSettings.isIsolationEnabled || environmentSettings.preventWebRTCLeak
        invokeBoolSetter("_setICECandidateFilteringEnabled:", value: filterICECandidates, on: preferences)

        let allowDNSPrefetch = !environmentSettings.isIsolationEnabled && environmentSettings.proxyBinding == .system
        invokeBoolSetter("_setDNSPrefetchingEnabled:", value: allowDNSPrefetch, on: preferences)
        setWebKitFeature("LinkPrefetchEnabled", enabled: allowDNSPrefetch, on: preferences)
        setWebKitFeature("SpeculationRulesPrefetchEnabled", enabled: allowDNSPrefetch, on: preferences)

        let stripLinkTrackers = privacySettings.blockThirdPartyTrackers
        setWebKitFeature("FilterLinkDecorationByDefaultEnabled", enabled: stripLinkTrackers, on: preferences)
        setWebKitFeature("LinkSanitizerEnabled", enabled: stripLinkTrackers, on: preferences)

        if let webpagePreferences {
            applyGlobalPrivacyControlPolicy(
                environmentSettings: environmentSettings,
                privacySettings: privacySettings,
                to: webpagePreferences
            )
        }
    }

    func webView(
        _ webView: WKWebView,
        createWebViewWith configuration: WKWebViewConfiguration,
        for navigationAction: WKNavigationAction,
        windowFeatures: WKWindowFeatures
    ) -> WKWebView? {
        if let url = navigationAction.request.url, Self.isExternalAppURL(url) {
            DispatchQueue.main.async {
                _ = Self.openExternalURLIfHandled(url)
            }
            return nil
        }

        if let url = navigationAction.request.url, UserscriptAutoDetector.isUserscriptURL(url) {
            delegate?.browserPage(self, didDetectUserscriptURL: url, isExplicitUserAction: true)
            return nil
        }

        guard let delegate else { return nil }

        Self.applyPerformancePreferences(to: configuration.preferences)
        Self.applyStorageBlockingPolicy(
            for: pageConfiguration.privacySettings.cookiesPolicy,
            to: configuration.preferences
        )
        Self.applyNativePrivacyPolicies(
            environmentSettings: pageConfiguration.environmentSettings,
            privacySettings: pageConfiguration.privacySettings,
            to: configuration.preferences,
            webpagePreferences: configuration.defaultWebpagePreferences
        )

        // Give each popup its own WKUserContentController (preserving relatedWebView / window.opener)
        // so parent challenge bypasses or tab teardown can never strip Space isolation from popups.
        configuration.userContentController = WKUserContentController()
        // Keep short-lived OAuth/SSO popups unsuspended even if the user briefly switches tabs (e.g. for 2FA).
        configuration.preferences.inactiveSchedulingPolicy = .none
        let initialFrame = webView.bounds.isEmpty
            ? NSRect(x: 0, y: 0, width: 1024, height: 768)
            : webView.bounds
        let popupWebView = LinoWKWebView(frame: initialFrame, configuration: configuration)
        popupWebView.handlesBackForwardSwipeGestures = pageConfiguration.allowsBackForwardNavigationGestures
        popupWebView.customUserAgent = (pageConfiguration.userAgent?.isEmpty == false)
            ? pageConfiguration.userAgent
            : MacDevicePreset.defaultSafariUA
        let popupPage = BrowserPage(
            profile: profile,
            configuration: pageConfiguration,
            delegate: nil,
            existingWebView: popupWebView,
            ownsUserContentController: true,
            initialURL: navigationAction.request.url
        )
        let action = BrowserNavigationAction(
            request: navigationAction.request,
            modifierFlags: navigationAction.modifierFlags
        )
        if delegate.browserPage(self, didCreatePopupPage: popupPage, for: action) {
            return popupWebView
        }

        popupPage.teardown()
        if let url = navigationAction.request.url {
            delegate.browserPage(self, didRequestOpenInNewTab: url)
        }
        return nil
    }

    func webViewDidClose(_ webView: WKWebView) {
        delegate?.browserPageDidRequestClose(self)
    }

    func webView(
        _ webView: WKWebView,
        runJavaScriptAlertPanelWithMessage message: String,
        initiatedByFrame frame: WKFrameInfo,
        completionHandler: @escaping () -> Void
    ) {
        delegate?.browserPage(self, runJavaScriptAlert: message)
        completionHandler()
    }

    func webView(
        _ webView: WKWebView,
        runJavaScriptConfirmPanelWithMessage message: String,
        initiatedByFrame frame: WKFrameInfo,
        completionHandler: @escaping (Bool) -> Void
    ) {
        guard let delegate else {
            completionHandler(false)
            return
        }
        delegate.browserPage(self, runJavaScriptConfirm: message, completion: completionHandler)
    }

    func webView(
        _ webView: WKWebView,
        runJavaScriptTextInputPanelWithPrompt prompt: String,
        defaultText: String?,
        initiatedByFrame frame: WKFrameInfo,
        completionHandler: @escaping (String?) -> Void
    ) {
        guard let delegate else {
            completionHandler(nil)
            return
        }
        delegate.browserPage(
            self,
            runJavaScriptPrompt: prompt,
            defaultText: defaultText,
            completion: completionHandler
        )
    }

    // MARK: - Animated SVG Image Guard (_WKResourceLoadDelegate)

    private static let setResourceLoadDelegateSelector = NSSelectorFromString("_setResourceLoadDelegate:")
    private static let resourceLoadTypeSelector = NSSelectorFromString("resourceType")

    private static func setResourceLoadDelegate(_ delegate: AnyObject?, on webView: WKWebView) {
        guard let method = class_getInstanceMethod(type(of: webView), setResourceLoadDelegateSelector) else { return }
        typealias SetterFn = @convention(c) (AnyObject, Selector, AnyObject?) -> Void
        let fn = unsafeBitCast(method_getImplementation(method), to: SetterFn.self)
        fn(webView, setResourceLoadDelegateSelector, delegate)
    }

    /// Attaches `_WKResourceLoadDelegate` only for hosts known to serve `image/svg+xml` images
    /// (e.g. Discourse forums / animated SVG avatars), eliminating per-subresource NetworkProcess
    /// to UIProcess IPC across all other websites.
    private func syncResourceLoadDelegate(for url: URL?) {
        let shouldAttach = AnimatedSVGImageGuard.shared.shouldMonitorHost(url?.host)
        guard shouldAttach != isResourceLoadDelegateAttached else { return }
        isResourceLoadDelegateAttached = shouldAttach
        Self.setResourceLoadDelegate(shouldAttach ? self : nil, on: webView)
    }

    private func probePageForAnimatedSVGMonitoringIfNeeded() {
        guard !isTornDown, freezeState == .active, !isResourceLoadDelegateAttached else { return }
        guard let pageURL = webView.url,
              let scheme = pageURL.scheme?.lowercased(),
              scheme == "http" || scheme == "https",
              let host = pageURL.host, !host.isEmpty
        else { return }
        let startGen = navigationGeneration
        webView.evaluateJavaScript(AnimatedSVGImageGuard.pageProbeScript) { [weak self] result, _ in
            guard let self,
                  !self.isTornDown,
                  self.freezeState == .active,
                  self.navigationGeneration == startGen,
                  let dict = result as? [String: Any],
                  (dict["monitor"] as? Bool) == true
            else { return }
            AnimatedSVGImageGuard.shared.markHostForMonitoring(host)
            self.syncResourceLoadDelegate(for: self.webView.url)
            if let urls = dict["urls"] as? [String] {
                for raw in urls {
                    if let candidateURL = URL(string: raw) {
                        self.inspectAnimatedSVGURLIfNeeded(candidateURL)
                    }
                }
            }
        }
    }

    private static func resourceLoadType(of resourceLoad: AnyObject) -> Int? {
        guard let method = class_getInstanceMethod(type(of: resourceLoad), resourceLoadTypeSelector) else {
            return nil
        }
        typealias GetterFn = @convention(c) (AnyObject, Selector) -> Int
        let fn = unsafeBitCast(method_getImplementation(method), to: GetterFn.self)
        return fn(resourceLoad, resourceLoadTypeSelector)
    }

    @objc(webView:resourceLoad:didReceiveResponse:)
    func webView(_ webView: WKWebView, resourceLoad: AnyObject, didReceiveResponse response: URLResponse) {
        guard !isTornDown, freezeState == .active else { return }
        // Fast integer reject before String/MIME inspection so XHR/JSON/JS/CSS responses never allocate.
        guard Self.resourceLoadType(of: resourceLoad) == AnimatedSVGImageGuard.resourceTypeImage else { return }
        guard let mime = response.mimeType,
              mime.caseInsensitiveCompare("image/svg+xml") == .orderedSame
        else { return }
        guard let url = response.url,
              let scheme = url.scheme?.lowercased(),
              scheme == "http" || scheme == "https"
        else { return }
        inspectAnimatedSVGURLIfNeeded(url)
    }

    private func inspectAnimatedSVGURLIfNeeded(_ url: URL) {
        let urlString = url.absoluteString
        guard inspectedSVGURLsForCurrentNav.count < Self.maxInspectedSVGURLsPerNav else {
            if isResourceLoadDelegateAttached {
                isResourceLoadDelegateAttached = false
                Self.setResourceLoadDelegate(nil, on: webView)
            }
            return
        }
        guard inspectedSVGURLsForCurrentNav.insert(urlString).inserted else { return }
        if inspectedSVGURLsForCurrentNav.count >= Self.maxInspectedSVGURLsPerNav,
           isResourceLoadDelegateAttached
        {
            isResourceLoadDelegateAttached = false
            Self.setResourceLoadDelegate(nil, on: webView)
        }

        let proxyBinding = pageConfiguration.environmentSettings.proxyBinding
        let socks5Port: Int?
        if proxyBinding == .system {
            socks5Port = nil
        } else if proxyBinding.requiresSingBox {
            guard let port = SingBoxManager.shared.runningPortIfMatching(
                for: profile.identifier,
                binding: proxyBinding,
                customNodes: SettingsStore.shared.customProxyNodes,
                savedProxies: SettingsStore.shared.savedProxies,
                bypassLocalNetworks: SettingsStore.shared.proxyBypassLocalNetworks,
                bypassRules: SettingsStore.shared.proxyBypassRules
            ) else {
                return
            }
            socks5Port = port
        } else {
            return
        }

        let startGen = navigationGeneration
        let pageHost = webView.url?.host
        let isPrivate = profile.isPrivate
        Task { [weak self] in
            guard let dataURL = await AnimatedSVGImageGuard.shared.inspectAndRasterizeIfHeavyAnimated(
                url: url,
                pageHost: pageHost,
                isPrivate: isPrivate,
                socks5Port: socks5Port
            ) else { return }
            await MainActor.run {
                guard let self,
                      !self.isTornDown,
                      self.freezeState == .active,
                      self.navigationGeneration == startGen
                else { return }
                self.enqueueStaticSVGReplacement(originalURL: urlString, dataURL: dataURL)
            }
        }
    }

    private func replayCachedStaticSVGReplacementsIfNeeded() {
        guard !isTornDown, freezeState == .active, !profile.isPrivate else { return }
        guard let host = webView.url?.host, !host.isEmpty else { return }
        let cached = AnimatedSVGImageGuard.shared.cachedReplacements(forHost: host)
        guard !cached.isEmpty else { return }
        for (urlString, dataURL) in cached {
            pendingStaticSVGReplacements[urlString] = dataURL
        }
        flushStaticSVGReplacementsNow()
    }

    private func enqueueStaticSVGReplacement(originalURL: String, dataURL: String) {
        pendingStaticSVGReplacements[originalURL] = dataURL
        guard staticSVGFlushTask == nil else { return }
        staticSVGFlushTask = Task { @MainActor [weak self] in
            try? await Task.sleep(nanoseconds: 80_000_000)
            guard let self, !Task.isCancelled else { return }
            self.flushStaticSVGReplacementsNow()
        }
    }

    private func flushStaticSVGReplacementsNow() {
        staticSVGFlushTask?.cancel()
        staticSVGFlushTask = nil
        guard !isTornDown, freezeState == .active, !pendingStaticSVGReplacements.isEmpty else { return }
        let batch = pendingStaticSVGReplacements
        pendingStaticSVGReplacements.removeAll()
        webView.callAsyncJavaScript(
            AnimatedSVGImageGuard.applyReplacementsScript,
            arguments: ["replacements": batch],
            in: nil,
            in: .page,
            completionHandler: nil
        )
    }
}
