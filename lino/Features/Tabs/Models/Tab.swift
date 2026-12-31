import AppKit
import Combine
import SwiftData
import SwiftUI

enum TabType: String, Codable {
    case pinned
    case fav
    case normal
}

struct URLUpdate: Codable {
    let href: String
    let title: String
    let favicon: String?
}

final class TabNavigationState: ObservableObject {
    @Published var isLoading: Bool = false
    @Published var canGoBack: Bool = false
    @Published var canGoForward: Bool = false

    func update(isLoading: Bool, canGoBack: Bool, canGoForward: Bool) {
        if self.isLoading != isLoading { self.isLoading = isLoading }
        if self.canGoBack != canGoBack { self.canGoBack = canGoBack }
        if self.canGoForward != canGoForward { self.canGoForward = canGoForward }
    }
}

final class TabHoverState: ObservableObject {
    @Published var hoveredLinkURL: String?
}

/// Isolated from `Tab` so focusing/blurring webpage inputs never triggers `Tab.objectWillChange`
/// or rebuilds `URLBar` on the input-focus frame.
final class TabPasswordOverlayState: ObservableObject {
    @Published var passwordOverlayState: PasswordAutofillOverlayState?
    @Published var passwordTriggerOverlayState: PasswordAutofillOverlayState?
}

/// Holds truly `weak` transient references outside SwiftData's `@Model` macro expansion
/// (which strips `weak` from `@Transient weak var` stored properties).
private final class TabWeakRefs {
    weak var openerTab: Tab?
    weak var historyManager: HistoryManager?
    weak var downloadManager: DownloadManager?
    weak var tabManager: TabManager?
}

// MARK: - Tab

@Model
class Tab: ObservableObject, Identifiable {
    var id: UUID
    var url: URL
    var urlString: String
    var savedURL: URL?
    var title: String
    var favicon: URL? // Add favicon property
    var createdAt: Date
    var lastAccessedAt: Date?

    var type: TabType
    var order: Int
    var faviconLocalFile: URL?
    var backgroundColorHex: String = ""

    /// Deterministic sidebar order: higher `order` first, then newer `createdAt`, then stable `id`.
    static func sidebarSortOrder(_ lhs: Tab, _ rhs: Tab) -> Bool {
        if lhs.order != rhs.order { return lhs.order > rhs.order }
        if lhs.createdAt != rhs.createdAt { return lhs.createdAt > rhs.createdAt }
        return lhs.id.uuidString < rhs.id.uuidString
    }

    //    @Transient @Published var backgroundColor: Color = Color(.black)
    @Transient private let weakRefs = TabWeakRefs()
    @Transient var isPlayingMedia: Bool = false
    @Transient var isPopupTab: Bool = false
    @Transient var openerTab: Tab? {
        get { weakRefs.openerTab }
        set { weakRefs.openerTab = newValue }
    }
    @Transient var isLoading: Bool = false
    @Transient @Published var backgroundColor: Color = Color(nsColor: .windowBackgroundColor)
    @Transient private(set) var isDarkBackgroundColor: Bool = false
    @Transient var historyManager: HistoryManager? {
        get { weakRefs.historyManager }
        set { weakRefs.historyManager = newValue }
    }
    @Transient var downloadManager: DownloadManager? {
        get { weakRefs.downloadManager }
        set { weakRefs.downloadManager = newValue }
    }
    @Transient var tabManager: TabManager? {
        get { weakRefs.tabManager }
        set { weakRefs.tabManager = newValue }
    }
    @Transient var browserPage: BrowserPage?
    @Transient var pageDelegate: TabBrowserPageDelegate?
    @Transient var isWebViewReady: Bool {
        get { _isWebViewReady }
        set {
            if _isWebViewReady != newValue {
                _isWebViewReady = newValue
            }
        }
    }
    var isFrozen: Bool {
        browserPage?.isFrozenOrSuspending ?? false
    }
    @Transient @Published private var _isWebViewReady: Bool = false
    var webViewReadyPublisher: AnyPublisher<Bool, Never> {
        $_isWebViewReady.removeDuplicates().eraseToAnyPublisher()
    }
    @Transient var loadingProgress: Double = 10.0
    @Transient @Published var colorUpdated = false
    @Transient var maybeIsActive = false
    @Transient @Published var hasNavigationError: Bool = false
    @Transient @Published var navigationError: Error?
    @Transient @Published var failedURL: URL?
    @Transient private var pendingRetryURL: URL?
    @Transient private var activeReloadRequestGeneration: UInt64?
    @Transient let hoverState = TabHoverState()
    @Transient var hoveredLinkURL: String? {
        get { hoverState.hoveredLinkURL }
        set {
            if hoverState.hoveredLinkURL != newValue {
                hoverState.hoveredLinkURL = newValue
            }
        }
    }
    @Transient var isPrivate: Bool = false
    @Transient var isAgentControlled: Bool = false
    @Transient var isAgentLiteMode: Bool = false
    @Transient var agentViewportSize: CGSize?
    @Transient private var headerColorWorkItem: DispatchWorkItem?
    @Transient private var lastFaviconDomain: String?
    @Transient private var lastRequestedFaviconURL: URL?
    @Transient var faviconVersion: Int = 0
    @Transient var savedInteractionState: Any?
    @Transient var navigationState = TabNavigationState()
    @Transient var passwordCoordinator: PasswordAutofillCoordinator?
    @Transient let passwordOverlayModel = TabPasswordOverlayState()
    @Transient var passwordOverlayState: PasswordAutofillOverlayState? {
        get { passwordOverlayModel.passwordOverlayState }
        set {
            if passwordOverlayModel.passwordOverlayState != newValue {
                passwordOverlayModel.passwordOverlayState = newValue
            }
        }
    }
    @Transient var passwordTriggerOverlayState: PasswordAutofillOverlayState? {
        get { passwordOverlayModel.passwordTriggerOverlayState }
        set {
            if passwordOverlayModel.passwordTriggerOverlayState != newValue {
                passwordOverlayModel.passwordTriggerOverlayState = newValue
            }
        }
    }
    @Transient @Published var pendingPasswordSave: PendingPasswordSaveState?
    @Transient @Published var isPasswordSavePopoverPresented: Bool = false
    @Transient @Published var pendingUserscriptInstall: PendingUserscriptInstallState?
    @Transient @Published var isUserscriptInstallPopoverPresented: Bool = false
    @Transient @Published var pageZoom: CGFloat = 1.0
    @Transient @Published var userscriptMenuCommands: [UserscriptMenuCommand] = []
    @Transient private var lastAppliedZoomHost: String?

    @Relationship(inverse: \TabContainer.tabs) var container: TabContainer

    /// Whether this tab is considered alive (recently accessed)
    var isAlive: Bool {
        guard let lastAccessed = lastAccessedAt else { return false }
        let timeout = SettingsStore.shared.tabAliveTimeout
        return Date().timeIntervalSince(lastAccessed) < timeout
    }

    init(
        id: UUID = UUID(),
        url: URL,
        title: String,
        favicon: URL? = nil,
        container: TabContainer,
        type: TabType = .normal,
        isPlayingMedia: Bool = false,
        order: Int,
        historyManager: HistoryManager? = nil,
        downloadManager: DownloadManager? = nil,
        tabManager: TabManager? = nil,
        isPrivate: Bool
    ) {
        let nowDate = Date()
        self.id = id
        self.url = url
        self.urlString = url.absoluteString

        self.title = title
        self.favicon = favicon
        self.createdAt = nowDate
        self.lastAccessedAt = nowDate
        self.type = type
        self.isPlayingMedia = isPlayingMedia
        self.container = container
        self.order = order
        self.historyManager = historyManager
        self.downloadManager = downloadManager
        self.tabManager = tabManager
        self.isPrivate = isPrivate
        self.passwordCoordinator = PasswordAutofillCoordinator(tab: self)
        self.isWebViewReady = false
    }

    var hasCustomBackgroundColor: Bool {
        colorUpdated || !backgroundColorHex.isEmpty
    }

    private static func computeIsDarkColor(_ color: Color) -> Bool {
        let nsColor = NSColor(color)
        if let srgb = nsColor.usingColorSpace(.sRGB) {
            let luminance = 0.299 * srgb.redComponent + 0.587 * srgb.greenComponent + 0.114 * srgb.blueComponent
            return luminance < 0.5
        }
        return false
    }

    func syncBackgroundColorFromHex() {
        if backgroundColorHex.isEmpty {
            let defaultColor = Color(nsColor: .windowBackgroundColor)
            backgroundColor = defaultColor
            isDarkBackgroundColor = Self.computeIsDarkColor(defaultColor)
        } else {
            let parsed = Color(hex: backgroundColorHex)
            backgroundColor = parsed
            isDarkBackgroundColor = Self.computeIsDarkColor(parsed)
        }
    }

    /// Call this whenever the color is set
    func updateBackgroundColor(_ color: Color) {
        let nextHex = color.toHex() ?? ""
        if colorUpdated && nextHex == backgroundColorHex {
            return
        }
        backgroundColor = color
        isDarkBackgroundColor = Self.computeIsDarkColor(color)
        if backgroundColorHex != nextHex {
            backgroundColorHex = nextHex
        }
    }

    func updateURL(_ newURL: URL) {
        let nextString = newURL.absoluteString
        if url == newURL && urlString == nextString {
            return
        }
        let oldKey = FaviconService.cacheKey(for: url)
        let newKey = FaviconService.cacheKey(for: newURL)
        if url != newURL {
            url = newURL
        }
        if urlString != nextString {
            urlString = nextString
        }
        if oldKey != newKey {
            lastRequestedFaviconURL = nil
            lastFaviconDomain = nil
            if isPrivate || container.isEphemeral {
                faviconLocalFile = nil
            } else {
                faviconLocalFile = FaviconService.shared.cachedFaviconFileURL(for: newURL)
            }
            if let currentFavicon = favicon, FaviconService.isLikelyDirectIconURL(currentFavicon) {
                favicon = newURL.host.flatMap { FaviconService.shared.faviconURL(for: $0) }
            }
        }
    }

    func setFavicon(preferredURL: URL? = nil, allowNetworkFetch: Bool = true) {
        guard let host = self.url.host,
              let cacheKey = FaviconService.cacheKey(for: self.url)
        else { return }

        let domain = FaviconService.normalizedDomain(from: host)
        let domainChanged = lastFaviconDomain != cacheKey
        // `favicon` becomes the post-redirect URL after a fetch, so also compare against what we last requested;
        // otherwise every title/URL update re-downloads a redirecting icon.
        let hasNewPreferredIcon = preferredURL != nil && preferredURL != self.favicon
            && preferredURL != lastRequestedFaviconURL

        // Fast path: same host with a known fresh local icon — skip SettingsStore & FileManager entirely.
        var knownLocalFileStale: Bool?
        if !domainChanged, !hasNewPreferredIcon, let localFile = faviconLocalFile {
            let stale = FaviconService.shared.isSavedFaviconStale(at: localFile)
            if !stale {
                return
            }
            knownLocalFileStale = true
        }

        let effectivePrivate = isPrivate || container.isEphemeral
            || SettingsStore.shared.environmentSettings(for: container.id).isEphemeral

        let faviconDir = FileManager.default.faviconDirectory
        let saveURL = FaviconService.faviconSaveURL(forDomain: cacheKey, in: faviconDir)
        let filename = saveURL.lastPathComponent
        let isKnownOnDisk = !effectivePrivate
            && FaviconService.shared.isSavedFaviconKnownOnDisk(filename: filename, in: faviconDir)
        let isStaleOnDisk: Bool
        if isKnownOnDisk {
            if let knownLocalFileStale, saveURL == faviconLocalFile {
                isStaleOnDisk = knownLocalFileStale
            } else {
                isStaleOnDisk = FaviconService.shared.isSavedFaviconStale(at: saveURL)
            }
        } else {
            isStaleOnDisk = false
        }

        if !domainChanged, faviconLocalFile != nil, !hasNewPreferredIcon, !isStaleOnDisk {
            return
        }
        lastFaviconDomain = cacheKey

        // Preserve an already-known direct icon URL for the same host/port while a fetch is still in flight.
        let existingDirectIcon: URL? = (!domainChanged && self.favicon.map(FaviconService.isLikelyDirectIconURL) == true)
            ? self.favicon
            : nil
        guard let faviconURL = preferredURL ?? existingDirectIcon ?? FaviconService.shared.faviconURL(for: domain) else {
            return
        }
        if self.favicon != faviconURL {
            self.favicon = faviconURL
        }

        // Never persist favicons from Private or Ephemeral spaces to the shared disk cache
        if effectivePrivate {
            if self.faviconLocalFile != nil {
                self.faviconLocalFile = nil
            }
            return
        }

        if isKnownOnDisk {
            if self.faviconLocalFile != saveURL {
                LocalFavIconCache.clearMissing(saveURL)
                self.faviconLocalFile = saveURL
            }
            if !hasNewPreferredIcon, !isStaleOnDisk {
                return
            }
        } else if domainChanged, self.faviconLocalFile != nil {
            // Immediately drop the previous host's cached icon so we never display a stale icon from another site.
            self.faviconLocalFile = nil
        }

        guard allowNetworkFetch else { return }

        lastRequestedFaviconURL = faviconURL
        let pageURL = self.url
        let envSettings = SettingsStore.shared.environmentSettings(for: container.id)
        let proxyPort: Int? = envSettings.proxyBinding.requiresSingBox
            ? SingBoxManager.shared.runningPortIfMatching(for: container.id, binding: envSettings.proxyBinding)
            : nil

        FaviconService.shared
            .downloadAndSaveFavicon(
                for: domain,
                pageURL: pageURL,
                faviconURL: faviconURL,
                to: saveURL,
                isPrivate: false,
                socks5Port: proxyPort,
                forceRefresh: isStaleOnDisk
            ) { [weak self] sourceURL, success in
                if success {
                    DispatchQueue.main.async { [weak self] in
                        LocalFavIconCache.notifyUpdated(saveURL)
                        guard let self,
                              FaviconService.cacheKey(for: self.url) == cacheKey
                        else { return }
                        if self.faviconLocalFile != saveURL {
                            self.faviconLocalFile = saveURL
                        }
                        if let sourceURL, self.favicon != sourceURL {
                            self.favicon = sourceURL
                        }
                        self.faviconVersion &+= 1
                    }
                }
            }
    }

    func switchSections(from: Tab, to: Tab) {
        from.type = to.type
        switch to.type {
        case .pinned, .fav:
            from.savedURL = from.url
        case .normal:
            from.savedURL = nil
        }
    }

    func updateHeaderColor(delay: TimeInterval = 0.25) {
        if isAgentControlled, !maybeIsActive {
            return
        }
        headerColorWorkItem?.cancel()
        let workItem = DispatchWorkItem { [weak self] in
            guard let self, let page = self.browserPage else { return }
            self.pageDelegate?.takeSnapshotAfterLoad(page)
        }
        headerColorWorkItem = workItem
        DispatchQueue.main.asyncAfter(deadline: .now() + delay, execute: workItem)
    }

    func updateHistory() {
        let effectivePrivate = isPrivate || container.isEphemeral
            || SettingsStore.shared.environmentSettings(for: container.id).isEphemeral
        guard !effectivePrivate else { return }
        if let historyManager = self.historyManager {
            DispatchQueue.main.async { [weak self] in
                guard let self else { return }
                historyManager.record(
                    title: self.title,
                    url: self.url,
                    faviconURL: self.favicon,
                    faviconLocalFile: self.faviconLocalFile,
                    container: self.container
                )
            }
        }
    }

    func maintainSnapShots() {
        if !self.colorUpdated, self.maybeIsActive, self.browserPage?.isLoading == false {
            self.updateHeaderColor(delay: 0.25)
        }
    }

    func setupBrowserPageDelegate(for page: BrowserPage) {
        let delegate = TabBrowserPageDelegate()
        delegate.tab = self
        delegate.mediaController = tabManager?.mediaController
        delegate.passwordCoordinator = passwordCoordinator
        page.delegate = delegate
        pageDelegate = delegate
    }

    func goForward() {
        lastAccessedAt = Date()
        pendingRetryURL = nil
        activeReloadRequestGeneration = nil
        if hasNavigationError {
            clearNavigationError()
        }
        browserPage?.goForward()
        updateHeaderColor()
    }

    func goBack() {
        lastAccessedAt = Date()
        pendingRetryURL = nil
        activeReloadRequestGeneration = nil
        if canDismissErrorToPreviousPage, let committedURL = browserPage?.currentURL {
            clearNavigationError()
            updateURL(committedURL)
            updateHeaderColor()
            return
        }
        if hasNavigationError {
            clearNavigationError()
        }
        browserPage?.goBack()
        updateHeaderColor()
    }

    func restoreTransientState(
        historyManager: HistoryManager,
        downloadManager: DownloadManager,
        tabManager: TabManager,
        isPrivate: Bool,
        initialLiteMode: Bool = false,
        deferInitialLoad: Bool = false
    ) {
        // Avoid double initialization
        if browserPage != nil { return }

        if passwordCoordinator == nil {
            passwordCoordinator = PasswordAutofillCoordinator(tab: self)
        }

        let engine = BrowserEngine.shared
        let envSettings = SettingsStore.shared.environmentSettings(for: container.id)
        let effectivePrivate = isPrivate || container.isEphemeral || envSettings.isEphemeral
        self.isPrivate = effectivePrivate
        let profile = engine.makeProfile(
            identifier: container.id,
            isPrivate: effectivePrivate
        )
        let privacySettings = SettingsStore.shared.privacySettings(for: container.id)
        let privacyScripts = envSettings.isIsolationEnabled
            ? []
            : BrowserPrivacyService.privacyScripts(for: privacySettings)
        let nativeTZ = engine.hasNativeTimeZoneOverride(for: envSettings.effectiveTimezone)
        let userScripts = LinoBrowserScripts.userScripts()
            + privacyScripts
            + BrowserEnvironmentScriptBuilder.userScripts(
                for: envSettings,
                fingerprintSeed: profile.fingerprintSeed,
                nativeTimeZoneApplied: nativeTZ
            )
        let restoredState = (!deferInitialLoad && type == .normal) ? savedInteractionState : nil
        savedInteractionState = nil
        let targetURL: URL? = (deferInitialLoad || restoredState != nil)
            ? nil
            : ((self.type != .normal ? self.savedURL : nil) ?? self.url)
        let page = engine.makePage(
            profile: profile,
            configuration: BrowserPageConfiguration.linoDefault(
                userScripts: userScripts,
                privacySettings: privacySettings,
                environmentSettings: envSettings
            ),
            delegate: nil,
            initialURL: targetURL,
            initialLiteMode: initialLiteMode
        )
        page.registerWithWebExtensionManager(tabID: id)
        isAgentLiteMode = initialLiteMode
        if isAgentControlled {
            page.ensureAgentRuntimeInstalled()
        }
        browserPage = page

        self.historyManager = historyManager
        self.downloadManager = downloadManager
        self.tabManager = tabManager
        self.isWebViewReady = false
        self.setupBrowserPageDelegate(for: page)
        if let restoredState {
            page.interactionState = restoredState
        }
        self.applySavedZoomForCurrentURL(force: true)
        self.syncBackgroundColorFromHex()
        self.isWebViewReady = true
    }

    func attachExistingBrowserPage(
        _ page: BrowserPage,
        historyManager: HistoryManager,
        downloadManager: DownloadManager,
        tabManager: TabManager,
        isPrivate: Bool
    ) {
        if browserPage != nil { return }

        if passwordCoordinator == nil {
            passwordCoordinator = PasswordAutofillCoordinator(tab: self)
        }

        self.isPrivate = isPrivate
        self.browserPage = page
        self.historyManager = historyManager
        self.downloadManager = downloadManager
        self.tabManager = tabManager
        self.setupBrowserPageDelegate(for: page)
        self.applySavedZoomForCurrentURL(force: true)
        self.syncBackgroundColorFromHex()
        self.isWebViewReady = true
    }

    // MARK: - Page Zoom

    func setPageZoom(_ zoom: CGFloat, persistForHost: Bool = true) {
        let clamped = BrowserPage.clampPageZoom(zoom)
        if abs(pageZoom - clamped) > 0.001 {
            pageZoom = clamped
        }
        browserPage?.setPageZoom(clamped)
        if persistForHost, !isPrivate {
            SettingsStore.shared.setSiteZoomLevel(clamped, for: browserPage?.currentURL ?? url)
        }
    }

    func zoomIn() {
        let current = browserPage?.pageZoom ?? pageZoom
        setPageZoom(BrowserPage.nextZoomIn(from: current))
    }

    func zoomOut() {
        let current = browserPage?.pageZoom ?? pageZoom
        setPageZoom(BrowserPage.nextZoomOut(from: current))
    }

    func resetPageZoom() {
        setPageZoom(1.0)
    }

    func applySavedZoomForCurrentURL(force: Bool = false) {
        let activeURL = browserPage?.currentURL ?? url
        let host = PasswordManagerService.normalizedHost(from: activeURL)
        guard force || host != lastAppliedZoomHost else { return }
        lastAppliedZoomHost = host

        let savedZoom: CGFloat = isPrivate ? 1.0 : SettingsStore.shared.siteZoomLevel(for: activeURL)
        if abs(pageZoom - savedZoom) > 0.001 {
            pageZoom = savedZoom
        }
        browserPage?.setPageZoom(savedZoom)
    }

    func stopMedia(completed: @escaping () -> Void) {
        guard let page = browserPage else {
            completed()
            return
        }

        var didFinish = false
        let finalize: () -> Void = { [weak self] in
            guard !didFinish else { return }
            didFinish = true
            let view = page.contentView
            if let host = view.superview as? BrowserPageHostView {
                host.detach(contentView: view)
            }
            page.teardown()
            if self?.browserPage === page {
                self?.browserPage = nil
                self?.pageDelegate = nil
            }
            completed()
        }

        // Skip CDP/JS roundtrip on tabs not playing media (avoids attaching DevTools to closing
        // OAuth popups and eliminates up to 300ms teardown stalls).
        guard isPlayingMedia else {
            finalize()
            return
        }

        // Guarantee teardown even if the WebContent process is hung or unresponsive
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.3, execute: finalize)

        let js = """
        document.querySelectorAll('video, audio').forEach(el => {
            try {
                el.pause();
                el.src = '';
                el.load();
            } catch (e) {}
        });
        """
        page.evaluateJavaScript(js) { _, _ in
            page.closeMediaPresentations {
                DispatchQueue.main.async(execute: finalize)
            }
        }
    }

    func loadURL(_ urlString: String) {
        lastAccessedAt = Date()
        pendingRetryURL = nil
        activeReloadRequestGeneration = nil
        let input = urlString.trimmingCharacters(in: .whitespacesAndNewlines)

        // 1) Try to construct a direct URL (has scheme or valid domain+TLD/IP)
        if let directURL = constructURL(from: input) {
            browserPage?.load(URLRequest(url: directURL))
            return
        }

        // 1b) Hand off explicit external app URL schemes (e.g. googlegemini://, vscode://, slack://)
        if let candidateURL = URL(string: input),
           BrowserPage.isExternalAppURL(candidateURL),
           BrowserPage.openExternalURLIfHandled(candidateURL)
        {
            return
        }

        // 2) Otherwise, treat as a search query using the selected search engine
        let searchEngineService = SearchEngineService.shared
        if let engine = searchEngineService.getDefaultSearchEngine(for: self.container.id),
           let searchURL = searchEngineService.createSearchURL(for: engine, query: input)
        {
            browserPage?.load(URLRequest(url: searchURL))
            return
        }

        // 3) Fallback to Google if for some reason engine lookup fails
        if let fallbackURL = URL(string: "https://www.google.com/search?ie=UTF-8&oe=UTF-8&q="
            + (input.addingPercentEncoding(withAllowedCharacters: .urlQueryAllowed) ?? "")
        ) {
            browserPage?.load(URLRequest(url: fallbackURL))
        }
    }

    static let maxSavedInteractionStateBytes = 2 * 1024 * 1024

    /// Drops oversized serialized WebKit interactionState blobs so UI-process RAM stays bounded.
    static func boundedInteractionState(_ state: Any?, maxBytes: Int = maxSavedInteractionStateBytes) -> Any? {
        guard let state else { return nil }
        if let data = state as? Data, data.count > maxBytes {
            return nil
        }
        if let nsData = state as? NSData, nsData.length > maxBytes {
            return nil
        }
        return state
    }

    func destroyWebView(preserveInteractionState: Bool = true) {
        headerColorWorkItem?.cancel()
        headerColorWorkItem = nil
        // Only normal tabs restore `savedInteractionState`; skip pinning unused blobs on fav/pinned tabs.
        savedInteractionState = (preserveInteractionState && type == .normal)
            ? Self.boundedInteractionState(browserPage?.interactionState)
            : nil
        if let view = browserPage?.contentView, let host = view.superview as? BrowserPageHostView {
            host.detach(contentView: view)
        }
        browserPage?.teardown()
        browserPage = nil
        pageDelegate = nil
        pendingRetryURL = nil
        activeReloadRequestGeneration = nil
        isWebViewReady = false
        isLoading = false
        navigationState.update(isLoading: false, canGoBack: false, canGoForward: false)
        hoveredLinkURL = nil
        let tabID = id
        DispatchQueue.main.async {
            AgentActivityTracker.shared.handleTabWebViewDestroyed(tabID: tabID)
        }
    }

    func setNavigationError(_ error: Error, for url: URL?) {
        DispatchQueue.main.async {
            self.hasNavigationError = true
            self.navigationError = error
            self.failedURL = url
            self.navigationState.update(
                isLoading: self.isLoading,
                canGoBack: self.canGoBack,
                canGoForward: self.canGoForward
            )
        }
    }

    func clearNavigationError() {
        let clear = {
            guard self.hasNavigationError || self.navigationError != nil || self.failedURL != nil || self.pendingRetryURL != nil else {
                return
            }
            self.hasNavigationError = false
            self.navigationError = nil
            self.failedURL = nil
            self.pendingRetryURL = nil
            self.navigationState.update(
                isLoading: self.isLoading,
                canGoBack: self.canGoBack,
                canGoForward: self.canGoForward
            )
        }
        if Thread.isMainThread {
            clear()
        } else {
            DispatchQueue.main.async(execute: clear)
        }
    }

    func retryNavigation() {
        guard hasNavigationError else { return }
        reload()
    }

    func continueToInsecureSite() {
        let url = failedURL ?? self.url
        guard let host = url.host else { return }
        pendingRetryURL = nil
        activeReloadRequestGeneration = nil
        browserPage?.bypassSSL(for: host)
        clearNavigationError()
        browserPage?.load(URLRequest(url: url))
    }

    var canDismissErrorToPreviousPage: Bool {
        guard hasNavigationError, let current = browserPage?.currentURL else {
            return false
        }
        return current != failedURL
    }

    var canGoBack: Bool {
        canDismissErrorToPreviousPage || (browserPage?.canGoBack ?? false)
    }

    var canGoForward: Bool {
        browserPage?.canGoForward ?? false
    }

    var currentPageURL: URL? {
        browserPage?.currentURL
    }

    var pageWindow: NSWindow? {
        browserPage?.window
    }

    func reload() {
        reload { page, isRetry, completion in
            let envSettings = SettingsStore.shared.environmentSettings(for: self.container.id)
            let savedProxies = SettingsStore.shared.savedProxies
            if envSettings.proxyBinding.requiresSingBox,
               isRetry || SingBoxManager.shared.runningPortIfMatching(
                   for: self.container.id,
                   binding: envSettings.proxyBinding,
                   savedProxies: savedProxies
               ) == nil
            {
                page.reapplyEnvironmentProxy(envSettings, savedProxies: savedProxies) {
                    DispatchQueue.main.async(execute: completion)
                }
            } else {
                completion()
            }
        }
    }

    /// Separates asynchronous proxy setup from the navigation it permits.
    func reload(prepareProxy: (BrowserPage, Bool, @escaping () -> Void) -> Void) {
        lastAccessedAt = Date()
        savedInteractionState = nil
        if browserPage == nil, let tabManager, let historyManager, let downloadManager {
            restoreTransientState(
                historyManager: historyManager,
                downloadManager: downloadManager,
                tabManager: tabManager,
                isPrivate: isPrivate
            )
            return
        }
        guard let page = browserPage else { return }
        let retryTarget: URL? = if hasNavigationError {
            failedURL ?? url
        } else if let pendingRetryURL {
            pendingRetryURL
        } else if page.currentURL == nil {
            url
        } else {
            nil
        }
        if hasNavigationError {
            clearNavigationError()
        }
        pendingRetryURL = retryTarget
        isLoading = true
        loadingProgress = 10.0
        navigationState.update(isLoading: true, canGoBack: canGoBack, canGoForward: canGoForward)

        let navigationGeneration = page.navigationGeneration
        let requestGeneration = page.beginNavigationRequest()
        activeReloadRequestGeneration = requestGeneration
        let performReload: () -> Void = { [weak self, weak page] in
            guard let self, let page, self.browserPage === page else { return }
            guard page.navigationGeneration == navigationGeneration,
                  page.navigationRequestGeneration == requestGeneration
            else {
                if self.activeReloadRequestGeneration == requestGeneration {
                    self.activeReloadRequestGeneration = nil
                    self.pendingRetryURL = nil
                    if !page.isLoading, self.isLoading {
                        self.isLoading = false
                        self.navigationState.update(
                            isLoading: false,
                            canGoBack: self.canGoBack,
                            canGoForward: self.canGoForward
                        )
                    }
                }
                return
            }
            self.activeReloadRequestGeneration = nil
            self.pendingRetryURL = nil
            if let retryTarget {
                page.load(URLRequest(url: retryTarget, cachePolicy: .reloadIgnoringLocalCacheData))
            } else {
                page.reload()
            }
        }

        prepareProxy(page, retryTarget != nil, performReload)
    }

    func refreshBrowserPageForPrivacySettings(reloadAfterApplying: Bool = false) {
        guard isWebViewReady,
              let page = browserPage,
              let historyManager,
              let downloadManager,
              let tabManager
        else {
            return
        }

        let envSettings = SettingsStore.shared.environmentSettings(for: container.id)
        let privacySettings = SettingsStore.shared.privacySettings(for: container.id)
        let effectivePrivate = isPrivate || container.isEphemeral || envSettings.isEphemeral

        // Recreate WebView whenever ephemeral/private storage mode changes, or when an explicit
        // reload-triggering settings update changes the native process-pool timezone override.
        // Passive background GeoIP / AdBlock refreshes (`reloadAfterApplying == false`) must never
        // destroy a live WebView and wipe out in-progress page interactions.
        let desiredTimeZoneOverride = BrowserEngine.normalizedTimeZoneOverride(envSettings.effectiveTimezone)
        if effectivePrivate != page.isPrivate || (reloadAfterApplying && desiredTimeZoneOverride != page.processTimeZoneOverride) {
            self.isPrivate = effectivePrivate
            destroyWebView()
            restoreTransientState(
                historyManager: historyManager,
                downloadManager: downloadManager,
                tabManager: tabManager,
                isPrivate: effectivePrivate
            )
            return
        }

        let profile = BrowserEngine.shared.makeProfile(
            identifier: container.id,
            isPrivate: effectivePrivate
        )
        let privacyScripts = envSettings.isIsolationEnabled
            ? []
            : BrowserPrivacyService.privacyScripts(for: privacySettings)
        let nativeTZ = desiredTimeZoneOverride == page.processTimeZoneOverride
            && BrowserEngine.shared.hasNativeTimeZoneOverride(for: envSettings.effectiveTimezone)
        let userScripts = LinoBrowserScripts.userScripts()
            + privacyScripts
            + BrowserEnvironmentScriptBuilder.userScripts(
                for: envSettings,
                fingerprintSeed: profile.fingerprintSeed,
                nativeTimeZoneApplied: nativeTZ
            )
        let effectiveUA = envSettings.effectivePreset?.userAgent ?? MacDevicePreset.defaultSafariUA

        page.applyUpdatedConfiguration(
            profile: profile,
            userScripts: userScripts,
            environmentSettings: envSettings,
            userAgent: effectiveUA
        ) { [weak self] in
            guard reloadAfterApplying, let self else { return }
            self.reload()
        }
    }

    func evaluateJavaScript(_ script: String, completion: ((Any?, Error?) -> Void)? = nil) {
        browserPage?.evaluateJavaScript(script, completion: completion)
    }

    func takeSnapshot(
        configuration: BrowserSnapshotConfiguration,
        completion: @escaping (NSImage?, Error?) -> Void
    ) {
        browserPage?.takeSnapshot(configuration: configuration, completion: completion)
    }

    func invokeUserscriptMenuCommand(_ command: UserscriptMenuCommand) {
        browserPage?.invokeUserscriptMenuCommand(scriptID: command.scriptID, commandID: command.commandID)
    }
}

extension FileManager {
    private static let cachedFaviconDirectory: URL = {
        let dir = FileManager.default.urls(for: .cachesDirectory, in: .userDomainMask).first!
            .appendingPathComponent("Favicons")
        if !FileManager.default.fileExists(atPath: dir.path) {
            try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        }
        return dir
    }()

    var faviconDirectory: URL {
        Self.cachedFaviconDirectory
    }
}

extension NSColor {
    convenience init?(hex: String) {
        let hex = hex.trimmingCharacters(in: CharacterSet.alphanumerics.inverted)
        var int: UInt64 = 0
        Scanner(string: hex).scanHexInt64(&int)

        // swiftlint:disable:next identifier_name
        let r, g, b, a: Double
        switch hex.count {
        case 6:
            r = Double((int >> 16) & 0xFF) / 255
            g = Double((int >> 8) & 0xFF) / 255
            b = Double(int & 0xFF) / 255
            a = 1.0
        case 8:
            r = Double((int >> 24) & 0xFF) / 255
            g = Double((int >> 16) & 0xFF) / 255
            b = Double((int >> 8) & 0xFF) / 255
            a = Double(int & 0xFF) / 255
        default:
            return nil
        }

        self.init(calibratedRed: CGFloat(r), green: CGFloat(g), blue: CGFloat(b), alpha: CGFloat(a))
    }

    func toHex() -> String? {
        guard let color = usingColorSpace(.deviceRGB) else { return nil }
        // swiftlint:disable:next identifier_name
        let r = Int(color.redComponent * 255)
        // swiftlint:disable:next identifier_name
        let g = Int(color.greenComponent * 255)
        // swiftlint:disable:next identifier_name
        let b = Int(color.blueComponent * 255)
        // swiftlint:disable:next identifier_name
        let a = Int(color.alphaComponent * 255)

        return a < 255
            ? String(format: "#%02X%02X%02X%02X", r, g, b, a)
            : String(format: "#%02X%02X%02X", r, g, b)
    }
}
