import AppKit
import Combine
import SwiftUI
import WebKit

/// Bridges the native AppKit `BrowserShellViewController` into SwiftUI `WindowGroup`.
struct BrowserShellRepresentable: NSViewControllerRepresentable {
    let services: WindowServicesHost

    func makeNSViewController(context: Context) -> BrowserShellViewController {
        BrowserShellViewController(services: services)
    }

    func updateNSViewController(_ nsViewController: BrowserShellViewController, context: Context) {}
}

/// Apple-native `NSSplitView` with zero drawn gap (0pt) and invisible divider;
/// drag hit-testing is provided via `effectiveRect` on `LinoSplitViewController`.
private final class LinoSplitView: NSSplitView {
    override var dividerColor: NSColor { .clear }
    override var dividerThickness: CGFloat { 0 }

    override func drawDivider(in rect: NSRect) {
        // Intentionally empty: zero visible hairline between sidebar and browser card.
    }
}

/// Preserves `NSSplitViewController` as its own `NSSplitViewDelegate` so native collapse,
/// min/max thickness, and holding priority work out of the box while notifying on resize.
private final class LinoSplitViewController: NSSplitViewController {
    var onDidResizeSubviews: (() -> Void)?

    override func splitViewDidResizeSubviews(_ notification: Notification) {
        super.splitViewDidResizeSubviews(notification)
        onDidResizeSubviews?()
    }

    override func splitView(
        _ splitView: NSSplitView,
        effectiveRect proposedEffectiveRect: NSRect,
        forDrawnRect drawnRect: NSRect,
        ofDividerAt dividerIndex: Int
    ) -> NSRect {
        NSRect(
            x: drawnRect.minX - 4,
            y: drawnRect.minY,
            width: 8,
            height: drawnRect.height
        )
    }
}

/// Native AppKit window shell built on `NSSplitViewController`.
///
/// Replaces custom SwiftUI `SplitView`/`CursorModifier` and full-window SwiftUI overlay stacks
/// so `WKWebView` lives in an independent pure AppKit pane with zero SwiftUI overlay overhead
/// during normal browsing.
@MainActor
final class BrowserShellViewController: NSViewController {
    private let services: WindowServicesHost
    private let backgroundEffectView = NSVisualEffectView()
    private let backgroundTintView = NSView()
    private let backgroundMediaHostView = BackgroundMediaHostView(frame: .zero)
    private let cardShadowView = CardShadowNSView(frame: .zero)

    private let splitViewController = LinoSplitViewController()
    private let linoSplitView = LinoSplitView()
    private let contentPaneVC: BrowserContentPaneViewController
    private var sidebarHostingController: NSHostingController<AnyView>!
    private var sidebarItem: NSSplitViewItem!
    private var contentItem: NSSplitViewItem!

    private var windowOverlayHostingView: PassThroughHostingView<AnyView>!
    /// Dedicated host for `FloatingSidebarOverlay` so collapsing the sidebar caches its
    /// `SidebarView` / `NSPageView` across edge-hover peeks (hidden when closed, destroyed when
    /// the permanent sidebar expands) instead of rebuilding the entire sidebar tree on every peek.
    private var floatingSidebarHostingView: PassThroughHostingView<AnyView>?
    /// Toasts live in their own pass-through host so a download toast never blocks
    /// sidebar / content clicks the way the modal overlay layer would.
    private var toastOverlayHostingView: PassThroughHostingView<AnyView>!
    /// Above SwiftUI hosts over the web card only (not sidebar). Claims hitTest during
    /// file pointer-drags (cmux) and forwards the drag lifecycle to WKWebView (mygo).
    private let fileDropOverlayView = FileDropOverlayView(frame: .zero)
    /// Above `windowOverlayHostingView` (where `FloatingSidebar` lives) so dragging a tab from
    /// either the docked sidebar OR the floating sidebar onto the webpage reliably triggers Split View.
    private let splitTabDropOverlayView = SplitTabDropOverlayView(frame: .zero)
    private let overlayState = WindowOverlayUIState()
    private let sidebarEdgeTriggerView = EdgeHoverTriggerNSView()
    private let urlBarEdgeTriggerView = EdgeHoverTriggerNSView()
    private var overlayHideWorkItem: DispatchWorkItem?
    private var floatingSidebarHideWorkItem: DispatchWorkItem?
    private var splitDragSessionObserverID: UUID?

    private weak var observedWindow: NSWindow?
    private var windowObservers: [NSObjectProtocol] = []
    private var cancellables: Set<AnyCancellable> = []
    private var lastAppliedFullscreen: Bool?
    private var lastStructuralSidebarState: (hidden: Bool, position: SidebarPosition)?
    private var lastToolbarHidden: Bool?
    private var shieldInjectedTabIDs: Set<UUID> = []
    private var isProgrammaticSplitUpdate = false
    private var hasAppliedInitialSplitWidth = false

    private static let removeShieldJS = "document.getElementById('lino-sb-shield')?.remove();"
    /// Clears shields restored from bfcache / SPA history so leftover DOM layers
    /// cannot keep eating dragenter after the user navigates back.
    private static let installShieldJanitorJS = """
    (function() {
        if (window.__linoShieldJanitor) return;
        window.__linoShieldJanitor = true;
        var purge = function() {
            var e = document.getElementById('lino-sb-shield');
            if (e) e.remove();
        };
        window.addEventListener('pageshow', purge);
        window.addEventListener('pagehide', purge);
        window.addEventListener('dragenter', purge, true);
        document.addEventListener('visibilitychange', function() {
            if (document.visibilityState === 'visible') purge();
        });
    })();
    """

    init(services: WindowServicesHost) {
        self.services = services
        self.contentPaneVC = BrowserContentPaneViewController(services: services)
        super.init(nibName: nil, bundle: nil)
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) {
        fatalError("init(coder:) has not been implemented")
    }

    deinit {
        for observer in windowObservers {
            NotificationCenter.default.removeObserver(observer)
        }
        if let observerID = splitDragSessionObserverID {
            Task { @MainActor in
                SplitTabDragSession.shared.removeObserver(observerID)
            }
        }
    }

    override func loadView() {
        let root = ShellRootNSView()
        root.onLayout = { [weak self] in
            self?.layoutSubviews()
        }
        root.onAppearanceChange = { [weak self] in
            self?.applyBackgroundTint()
        }
        root.onWindowChange = { [weak self] window in
            self?.handleWindowChange(window)
        }
        self.view = root
    }

    override func viewDidLoad() {
        super.viewDidLoad()
        setupHierarchy()
        bindState()
        syncAll()
    }

    override func viewDidAppear() {
        super.viewDidAppear()
        handleWindowChange(view.window)
        applyInitialSidebarWidthIfNeeded()
        DispatchQueue.main.async { [weak self] in
            self?.applySidebarWidth()
            self?.syncCardShadowFrame()
        }
        restoreInitialActiveTabIfNeeded()
    }

    override func viewDidDisappear() {
        super.viewDidDisappear()
        if view.window == nil {
            services.unregisterHandlers()
        }
    }

    // MARK: - Setup

    private func setupHierarchy() {
        backgroundEffectView.material = .underWindowBackground
        backgroundEffectView.blendingMode = .behindWindow
        backgroundEffectView.state = .followsWindowActiveState

        backgroundTintView.wantsLayer = true
        backgroundTintView.layerContentsRedrawPolicy = .never

        sidebarHostingController = NSHostingController(rootView: buildSidebarRoot())
        sidebarHostingController.safeAreaRegions = []
        // SplitViewItem owns min/max thickness; avoid SwiftUI intrinsic-size constraint invalidations on tab title/URL changes.
        sidebarHostingController.sizingOptions = []
        sidebarHostingController.view.wantsLayer = true
        sidebarHostingController.view.layer?.backgroundColor = NSColor.clear.cgColor

        linoSplitView.isVertical = true
        linoSplitView.dividerStyle = .thin
        splitViewController.splitView = linoSplitView
        splitViewController.onDidResizeSubviews = { [weak self] in
            self?.handleSplitViewDidResize()
        }

        sidebarItem = NSSplitViewItem(viewController: sidebarHostingController)
        sidebarItem.minimumThickness = SidebarManager.minSidebarWidth
        sidebarItem.maximumThickness = SidebarManager.maxSidebarWidth
        sidebarItem.holdingPriority = .defaultHigh
        sidebarItem.canCollapse = true
        sidebarItem.isCollapsed = services.sidebarManager.isSidebarHidden

        contentItem = NSSplitViewItem(viewController: contentPaneVC)
        contentItem.minimumThickness = 360
        contentItem.holdingPriority = .defaultLow
        contentPaneVC.onCardGeometryDidChange = { [weak self] in
            self?.syncCardShadowFrame()
        }
        contentPaneVC.onTransientOverlayVisibilityDidChange = { [weak self] in
            self?.ensureFileDropOverlayReady()
        }
        contentPaneVC.onActivePageDidSync = { [weak self] in
            self?.syncBackgroundMediaViews()
        }

        configureSplitOrder(for: services.sidebarManager.sidebarPosition)

        addChild(splitViewController)

        windowOverlayHostingView = PassThroughHostingView(rootView: buildWindowOverlayRoot())
        windowOverlayHostingView.safeAreaRegions = []
        windowOverlayHostingView.sizingOptions = []
        windowOverlayHostingView.wantsLayer = true
        windowOverlayHostingView.layer?.backgroundColor = NSColor.clear.cgColor
        windowOverlayHostingView.isHidden = true

        toastOverlayHostingView = PassThroughHostingView(rootView: buildToastOverlayRoot())
        toastOverlayHostingView.safeAreaRegions = []
        toastOverlayHostingView.sizingOptions = []
        toastOverlayHostingView.wantsLayer = true
        toastOverlayHostingView.layer?.backgroundColor = NSColor.clear.cgColor
        toastOverlayHostingView.isHidden = true

        sidebarEdgeTriggerView.isHidden = true
        sidebarEdgeTriggerView.onHoverEntered = { [weak self] in
            guard let self, self.services.sidebarManager.isSidebarHidden else { return }
            self.overlayState.isMouseOverSidebar = true
            let wasCreatedNow = (self.floatingSidebarHostingView == nil)
            let host = self.ensureFloatingSidebarHostingView()
            if host.frame != self.view.bounds {
                host.frame = self.view.bounds
            }
            if self.overlayState.overlaySize != self.view.bounds.size {
                self.overlayState.overlaySize = self.view.bounds.size
            }
            self.floatingSidebarHideWorkItem?.cancel()
            self.floatingSidebarHideWorkItem = nil
            host.isHidden = false
            if wasCreatedNow {
                // Mount host one tick before flipping `showFloatingSidebar` so the first peek runs its slide-in smoothly.
                DispatchQueue.main.async { [weak self] in
                    guard let self else { return }
                    guard self.services.sidebarManager.isSidebarHidden, self.overlayState.isMouseOverSidebar else {
                        self.syncWindowOverlayVisibility()
                        return
                    }
                    self.overlayState.showFloatingSidebar = true
                    self.syncWindowOverlayVisibility()
                }
            } else {
                self.overlayState.showFloatingSidebar = true
                self.syncWindowOverlayVisibility()
            }
        }

        urlBarEdgeTriggerView.isHidden = true
        urlBarEdgeTriggerView.onHoverEntered = { [weak self] in
            guard let self,
                  self.services.toolbarManager.isToolbarHidden,
                  self.services.sidebarManager.sidebarPosition != .primary
            else { return }
            self.overlayState.isMouseOverURLBar = true
            if !self.overlayState.isOverlayMounted {
                self.overlayState.isOverlayMounted = true
                if self.windowOverlayHostingView.frame != self.view.bounds {
                    self.windowOverlayHostingView.frame = self.view.bounds
                }
                self.windowOverlayHostingView.isHidden = false
                DispatchQueue.main.async { [weak self] in
                    guard let self else { return }
                    guard self.services.toolbarManager.isToolbarHidden,
                          self.services.sidebarManager.sidebarPosition != .primary,
                          self.overlayState.isMouseOverURLBar
                    else {
                        self.syncWindowOverlayVisibility()
                        return
                    }
                    self.overlayState.showFloatingURLBar = true
                    self.syncWindowOverlayVisibility()
                }
            } else {
                self.overlayState.showFloatingURLBar = true
                self.syncWindowOverlayVisibility()
            }
        }

        view.addSubview(backgroundEffectView)
        view.addSubview(backgroundTintView)
        view.addSubview(backgroundMediaHostView)
        view.addSubview(cardShadowView)
        view.addSubview(splitViewController.view)
        view.addSubview(sidebarEdgeTriggerView)
        view.addSubview(urlBarEdgeTriggerView)
        view.addSubview(windowOverlayHostingView)
        view.addSubview(toastOverlayHostingView)

        splitTabDropOverlayView.canAcceptDraggedTab = { [weak self] draggedTabID, draggedSpaceID in
            guard let self,
                  let activeTab = self.services.tabManager.activeTab,
                  activeTab.container.id == draggedSpaceID
            else {
                return false
            }
            if activeTab.id != draggedTabID {
                return true
            }
            return self.services.tabManager.activeSplitGroup != nil
        }
        splitTabDropOverlayView.onDragEnteredContentArea = { [weak self] in
            guard let self else { return }
            if self.services.sidebarManager.isSidebarHidden, self.overlayState.showFloatingSidebar {
                self.overlayState.isMouseOverSidebar = false
                self.overlayState.showFloatingSidebar = false
                self.layoutSplitTabDropOverlay()
            }
        }
        splitTabDropOverlayView.paneFramesProvider = { [weak self] in
            guard let self else { return [] }
            return self.contentPaneVC.visiblePaneFramesInSelf().map { entry in
                let converted = self.splitTabDropOverlayView.convert(entry.frame, from: self.contentPaneVC.view)
                return (tabID: entry.tabID, frame: converted)
            }
        }
        splitTabDropOverlayView.isDraggedTabInActiveGroup = { [weak self] draggedTabID in
            self?.services.tabManager.activeSplitGroup?.contains(draggedTabID) ?? false
        }
        splitTabDropOverlayView.activePaneCountProvider = { [weak self] in
            self?.services.tabManager.visibleTabs.count ?? 1
        }
        splitTabDropOverlayView.onDropTabTarget = { [weak self] draggedTabID, target in
            guard let self,
                  let activeTab = self.services.tabManager.activeTab,
                  let draggedTab = activeTab.container.tabs.first(where: { $0.id == draggedTabID })
            else {
                return false
            }
            return self.services.tabManager.applySplitDrop(
                draggedTab: draggedTab,
                target: target
            ) != nil
        }
        view.addSubview(splitTabDropOverlayView)

        // File drops are handled natively on `LinoWKWebView` so no permanent transparent overlay
        // CALayer sits above `WKWebView` during scrolling or hit-testing. Keep `fileDropOverlayView`
        // hidden unless explicitly needed.
        fileDropOverlayView.isHidden = true
        fileDropOverlayView.activeWebViewProvider = { [weak self] in
            guard let self else { return nil }
            let hasModal = (self.services.appState.showLauncher && self.services.tabManager.activeTab != nil)
                || self.services.appState.isFloatingTabSwitchVisible
                || !self.services.dialogManager.dialogs.isEmpty
            guard !hasModal else { return nil }
            return self.services.tabManager.activeTab?.browserPage?.contentView as? WKWebView
        }
        fileDropOverlayView.visibleWebViewsProvider = { [weak self] in
            guard let self else { return [] }
            let hasModal = (self.services.appState.showLauncher && self.services.tabManager.activeTab != nil)
                || self.services.appState.isFloatingTabSwitchVisible
                || !self.services.dialogManager.dialogs.isEmpty
            guard !hasModal else { return [] }
            return self.contentPaneVC.visibleWebViews()
        }
        view.addSubview(fileDropOverlayView)

        applyBackgroundTint()
        ensureFileDropOverlayReady()
    }

    private func buildSidebarRoot() -> AnyView {
        services.wrapWithEnvironment(
            SidebarView(),
            window: observedWindow
        )
    }

    private func buildWindowOverlayRoot() -> AnyView {
        services.wrapWithEnvironment(
            WindowOverlaysSwiftUIView(
                overlayState: overlayState,
                mediaLayoutState: services.mediaController.layoutState
            ),
            window: observedWindow
        )
    }

    private func ensureFloatingSidebarHostingView() -> PassThroughHostingView<AnyView> {
        if let existing = floatingSidebarHostingView {
            return existing
        }
        let host = PassThroughHostingView(
            rootView: services.wrapWithEnvironment(
                FloatingSidebarHostView(overlayState: overlayState),
                window: observedWindow
            )
        )
        host.safeAreaRegions = []
        host.sizingOptions = []
        host.wantsLayer = true
        host.layer?.backgroundColor = NSColor.clear.cgColor
        host.isHidden = true
        host.frame = view.bounds
        view.addSubview(host, positioned: .below, relativeTo: windowOverlayHostingView)
        floatingSidebarHostingView = host
        return host
    }

    private func teardownFloatingSidebarHostingView() {
        floatingSidebarHideWorkItem?.cancel()
        floatingSidebarHideWorkItem = nil
        guard let host = floatingSidebarHostingView else { return }
        host.removeFromSuperview()
        floatingSidebarHostingView = nil
    }

    private func buildToastOverlayRoot() -> AnyView {
        services.wrapWithEnvironment(
            ToastOverlaySwiftUIView(),
            window: observedWindow
        )
    }

    private func configureSplitOrder(for position: SidebarPosition) {
        isProgrammaticSplitUpdate = true
        defer { isProgrammaticSplitUpdate = false }

        let desiredItems = position == .primary
            ? [sidebarItem!, contentItem!]
            : [contentItem!, sidebarItem!]
        if splitViewController.splitViewItems != desiredItems {
            for item in splitViewController.splitViewItems {
                splitViewController.removeSplitViewItem(item)
            }
            for item in desiredItems {
                splitViewController.addSplitViewItem(item)
            }
        }
    }

    // MARK: - Bindings

    private func bindState() {
        lastStructuralSidebarState = (services.sidebarManager.isSidebarHidden, services.sidebarManager.sidebarPosition)

        services.sidebarManager.objectWillChange
            .sink { [weak self] _ in
                DispatchQueue.main.async {
                    guard let self else { return }
                    let current = (self.services.sidebarManager.isSidebarHidden, self.services.sidebarManager.sidebarPosition)
                    guard self.lastStructuralSidebarState.map({ $0 != current }) ?? true else { return }
                    self.lastStructuralSidebarState = current
                    self.syncSidebarState(animated: true)
                    self.syncWindowOverlayVisibility()
                }
            }
            .store(in: &cancellables)

        lastToolbarHidden = services.toolbarManager.isToolbarHidden
        services.toolbarManager.objectWillChange
            .sink { [weak self] _ in
                DispatchQueue.main.async {
                    guard let self else { return }
                    let hidden = self.services.toolbarManager.isToolbarHidden
                    guard self.lastToolbarHidden != hidden else { return }
                    self.lastToolbarHidden = hidden
                    self.syncWindowOverlayVisibility()
                }
            }
            .store(in: &cancellables)

        services.appState.$isFullscreen
            .removeDuplicates()
            .receive(on: DispatchQueue.main)
            .sink { [weak self] _ in self?.syncBackdropOcclusion() }
            .store(in: &cancellables)

        services.appState.$showLauncher
            .removeDuplicates()
            .receive(on: DispatchQueue.main)
            .sink { [weak self] _ in self?.syncWindowOverlayVisibility() }
            .store(in: &cancellables)

        services.appState.$isFloatingTabSwitchVisible
            .removeDuplicates()
            .receive(on: DispatchQueue.main)
            .sink { [weak self] _ in self?.syncWindowOverlayVisibility() }
            .store(in: &cancellables)

        services.dialogManager.$dialogs
            .receive(on: DispatchQueue.main)
            .sink { [weak self] _ in self?.syncWindowOverlayVisibility() }
            .store(in: &cancellables)

        ToastManager.shared.$toasts
            .receive(on: DispatchQueue.main)
            .sink { [weak self] _ in self?.syncToastOverlayVisibility() }
            .store(in: &cancellables)

        AppearanceManager.shared.$lightTheme
            .dropFirst()
            .receive(on: DispatchQueue.main)
            .sink { [weak self] _ in self?.applyBackgroundTint() }
            .store(in: &cancellables)

        Publishers.CombineLatest3(
            services.mediaController.$sessions.removeDuplicates(),
            services.mediaController.$isVisible.removeDuplicates(),
            services.mediaController.layoutState.$isFloating.removeDuplicates()
        )
        .receive(on: DispatchQueue.main)
        .sink { [weak self] _ in
            self?.syncBackgroundMediaViews()
            self?.syncWindowOverlayVisibility()
        }
        .store(in: &cancellables)

        services.downloadManager.$isShowingDownloadsHistory
            .removeDuplicates()
            .receive(on: DispatchQueue.main)
            .sink { [weak self] isOpen in
                guard let self, self.services.sidebarManager.isSidebarHidden else { return }
                if isOpen {
                    self.overlayState.showFloatingSidebar = true
                } else if !self.overlayState.isMouseOverSidebar {
                    self.overlayState.showFloatingSidebar = false
                }
            }
            .store(in: &cancellables)

        overlayState.$showFloatingSidebar
            .removeDuplicates()
            .receive(on: DispatchQueue.main)
            .sink { [weak self] visible in
                self?.injectSidebarMouseShield(visible: visible)
                self?.layoutSplitTabDropOverlay()
                self?.syncWindowOverlayVisibility()
            }
            .store(in: &cancellables)

        overlayState.$isResizingFloatingSidebar
            .removeDuplicates()
            .receive(on: DispatchQueue.main)
            .sink { [weak self] _ in
                self?.syncWindowOverlayVisibility()
            }
            .store(in: &cancellables)

        overlayState.$showFloatingURLBar
            .removeDuplicates()
            .receive(on: DispatchQueue.main)
            .sink { [weak self] _ in
                self?.syncWindowOverlayVisibility()
            }
            .store(in: &cancellables)

        NotificationCenter.default.publisher(for: .tabDidFinishNavigation)
            .receive(on: DispatchQueue.main)
            .sink { [weak self] note in
                self?.resyncSidebarMouseShieldAfterNavigation(for: note.object as? Tab)
            }
            .store(in: &cancellables)

        services.tabManager.$popupTabChangeVersion
            .receive(on: DispatchQueue.main)
            .sink { [weak self] _ in
                self?.syncBackgroundMediaViews()
            }
            .store(in: &cancellables)

        services.tabManager.$splitLayoutVersion
            .dropFirst()
            .receive(on: DispatchQueue.main)
            .sink { [weak self] _ in
                self?.syncCardShadowFrame()
                self?.syncBackgroundMediaViews()
                self?.syncWindowOverlayVisibility()
            }
            .store(in: &cancellables)

        splitDragSessionObserverID = SplitTabDragSession.shared.addObserver { [weak self] in
            guard let self else { return }
            self.splitTabDropOverlayView.updateCornerRadius(self.contentPaneVC.currentCornerRadius)
            self.layoutSplitTabDropOverlay()
            self.splitTabDropOverlayView.syncDragSessionState()
            if !SplitTabDragSession.shared.isActive {
                self.syncWindowOverlayVisibility()
            }
        }

        services.tabManager.$activeTab
            .receive(on: DispatchQueue.main)
            .sink { [weak self] newTab in
                guard let self else { return }
                // Tab switches are a common "come back from another page" path.
                // Clear chrome that expands over WKWebView so the next Finder drop
                // is not sunk into a stale full-card host / find overlay / shield.
                if self.services.appState.isURLBarEditing {
                    self.services.appState.isURLBarEditing = false
                }
                self.services.appState.showFinderIn = nil
                self.injectSidebarMouseShield(visible: self.overlayState.showFloatingSidebar)
                self.fileDropOverlayView.recoverIfIdle()
                self.forceHideWindowOverlayIfIdle()
                if let tab = newTab, !tab.isWebViewReady {
                    DispatchQueue.main.async { [weak self] in
                        guard let self else { return }
                        tab.restoreTransientState(
                            historyManager: self.services.historyManager,
                            downloadManager: self.services.downloadManager,
                            tabManager: self.services.tabManager,
                            isPrivate: self.services.privacyMode.isPrivate
                        )
                    }
                }
                self.syncBackgroundMediaViews()
                self.syncWindowOverlayVisibility()
            }
            .store(in: &cancellables)

        NotificationCenter.default.publisher(for: NSApplication.didBecomeActiveNotification)
            .receive(on: DispatchQueue.main)
            .sink { [weak self] _ in
                // Cmd-Tab / Stage Manager return: drop any bfcache shield that
                // visibilitychange may have missed.
                guard let self else { return }
                self.injectSidebarMouseShield(visible: self.overlayState.showFloatingSidebar)
                self.recoverFileDropIfIdle()
            }
            .store(in: &cancellables)

        let toggleSidebarObs = NotificationCenter.default.addObserver(
            forName: .toggleSidebar,
            object: nil,
            queue: .main
        ) { [weak self] note in
            MainActor.assumeIsolated {
                guard let self else { return }
                if let sender = note.object as? NSWindow, let win = self.observedWindow, sender !== win {
                    return
                }
                self.services.sidebarManager.toggleSidebar()
            }
        }

        let togglePositionObs = NotificationCenter.default.addObserver(
            forName: .toggleSidebarPosition,
            object: nil,
            queue: .main
        ) { [weak self] note in
            MainActor.assumeIsolated {
                guard let self else { return }
                if let sender = note.object as? NSWindow, let win = self.observedWindow, sender !== win {
                    return
                }
                self.services.sidebarManager.toggleSidebarPosition()
            }
        }

        windowObservers.append(contentsOf: [toggleSidebarObs, togglePositionObs])
    }

    // MARK: - Window Lifecycle & Traffic Lights

    private func handleWindowChange(_ window: NSWindow?) {
        guard observedWindow !== window else { return }
        for observer in windowObservers.dropFirst(2) {
            NotificationCenter.default.removeObserver(observer)
        }
        if windowObservers.count > 2 {
            windowObservers = Array(windowObservers.prefix(2))
        }

        observedWindow = window
        services.window = window
        contentPaneVC.updateHostWindow(window)

        guard let window else { return }
        if !window.acceptsMouseMovedEvents {
            window.acceptsMouseMovedEvents = true
        }

        services.downloadManager.toastManager = ToastManager.shared
        if !services.privacyMode.isPrivate {
            AgentBrowserHostRegistry.shared.register(
                tabManager: services.tabManager,
                historyManager: services.historyManager,
                downloadManager: services.downloadManager
            )
            if let activeSpaceID = services.tabManager.activeContainer?.id {
                // Shift-left prewarm: warm Launcher history & Han pinyin caches off main actor
                // shortly after first paint so the first Cmd+T / Cmd+L keystroke is instant.
                let historyManager = services.historyManager
                DispatchQueue.main.asyncAfter(deadline: .now() + 0.6) { [weak historyManager] in
                    historyManager?.prewarmCache(for: activeSpaceID)
                }
            }
        }
        if services.tabManager.activeTab == nil {
            BrowserEngine.shared.prewarmIfNeeded(spaceID: services.tabManager.activeContainer?.id)
        }

        services.registerHandlers()
        (AppDelegate.shared ?? (NSApp.delegate as? AppDelegate))?.registerBrowserWindow(window)
        if SettingsStore.shared.autoUpdateEnabled {
            DispatchQueue.main.asyncAfter(deadline: .now() + 2) { [weak updateService = services.updateService] in
                updateService?.checkForUpdatesOnLaunchIfNeeded()
            }
        }

        let initialFullscreen = window.styleMask.contains(.fullScreen)
        if services.appState.isFullscreen != initialFullscreen {
            services.appState.isFullscreen = initialFullscreen
        }
        lastAppliedFullscreen = nil
        updateTrafficLightsIfNeeded(for: window, isFullscreen: initialFullscreen)

        let enterObs = NotificationCenter.default.addObserver(
            forName: NSWindow.willEnterFullScreenNotification,
            object: window,
            queue: .main
        ) { [weak self] notification in
            MainActor.assumeIsolated {
                guard let self, let win = notification.object as? NSWindow else { return }
                if !self.services.appState.isFullscreen {
                    self.services.appState.isFullscreen = true
                }
                self.updateTrafficLightsIfNeeded(for: win, isFullscreen: true)
            }
        }
        let exitObs = NotificationCenter.default.addObserver(
            forName: NSWindow.willExitFullScreenNotification,
            object: window,
            queue: .main
        ) { [weak self] notification in
            MainActor.assumeIsolated {
                guard let self, let win = notification.object as? NSWindow else { return }
                if self.services.appState.isFullscreen {
                    self.services.appState.isFullscreen = false
                }
                self.updateTrafficLightsIfNeeded(for: win, isFullscreen: false)
            }
        }
        let didEnterObs = NotificationCenter.default.addObserver(
            forName: NSWindow.didEnterFullScreenNotification,
            object: window,
            queue: .main
        ) { [weak self] _ in
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.15) { [weak self] in
                self?.recoverFileDropIfIdle()
            }
        }
        let didExitObs = NotificationCenter.default.addObserver(
            forName: NSWindow.didExitFullScreenNotification,
            object: window,
            queue: .main
        ) { [weak self] _ in
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.15) { [weak self] in
                self?.recoverFileDropIfIdle()
            }
        }
        let closeObs = NotificationCenter.default.addObserver(
            forName: NSWindow.willCloseNotification,
            object: window,
            queue: .main
        ) { [weak self, weak window] _ in
            MainActor.assumeIsolated {
                self?.teardownOnWindowClose(window)
            }
        }
        windowObservers.append(contentsOf: [enterObs, exitObs, didEnterObs, didExitObs, closeObs])
    }

    private func teardownOnWindowClose(_ closingWindow: NSWindow?) {
        overlayHideWorkItem?.cancel()
        overlayHideWorkItem = nil
        floatingSidebarHideWorkItem?.cancel()
        floatingSidebarHideWorkItem = nil
        services.unregisterHandlers()
        cancellables.removeAll()
        for observer in windowObservers {
            NotificationCenter.default.removeObserver(observer)
        }
        windowObservers.removeAll()
        if let observerID = splitDragSessionObserverID {
            SplitTabDragSession.shared.removeObserver(observerID)
            splitDragSessionObserverID = nil
        }
        floatingSidebarHostingView?.removeFromSuperview()
        floatingSidebarHostingView = nil
        shieldInjectedTabIDs.removeAll()
        services.window = nil
        contentPaneVC.teardownOnWindowClose()
        sidebarHostingController?.rootView = AnyView(EmptyView())
        sidebarHostingController?.view.layoutSubtreeIfNeeded()
        windowOverlayHostingView?.rootView = AnyView(EmptyView())
        windowOverlayHostingView?.layoutSubtreeIfNeeded()
        toastOverlayHostingView?.rootView = AnyView(EmptyView())
        toastOverlayHostingView?.layoutSubtreeIfNeeded()

        // `WindowFactory.makeMainWindow` sets `isReleasedWhenClosed = false`; detach the
        // contentViewController on the next runloop turn after AppKit finishes closing the window
        // so closed browser windows never retain their SwiftUI/AppKit trees or `WindowServicesHost`.
        if let closingWindow {
            DispatchQueue.main.async {
                autoreleasepool {
                    guard !closingWindow.isVisible else { return }
                    closingWindow.contentViewController = nil
                }
            }
        }
    }

    private func updateTrafficLightsIfNeeded(for window: NSWindow, isFullscreen: Bool) {
        guard lastAppliedFullscreen != isFullscreen else { return }
        lastAppliedFullscreen = isFullscreen
        let shouldHide = !isFullscreen
        for type in [NSWindow.ButtonType.closeButton, .miniaturizeButton, .zoomButton] {
            guard let button = window.standardWindowButton(type) else { continue }
            if button.isHidden != shouldHide {
                button.animator().isHidden = shouldHide
            }
        }
    }

    // MARK: - SplitView Synchronization

    private func syncAll() {
        syncSidebarState(animated: false)
        syncBackdropOcclusion()
        syncBackgroundMediaViews()
        syncWindowOverlayVisibility()
        syncToastOverlayVisibility()
    }

    /// Hides the full-window behind-window `NSVisualEffectView` when complete fullscreen occludes it 100%.
    private func syncBackdropOcclusion() {
        let completelyOccluded = services.appState.isFullscreen && services.sidebarManager.isSidebarHidden
        if backgroundEffectView.isHidden != completelyOccluded {
            backgroundEffectView.isHidden = completelyOccluded
        }
        if backgroundTintView.isHidden != completelyOccluded {
            backgroundTintView.isHidden = completelyOccluded
        }
    }

    private func syncSidebarState(animated: Bool) {
        let manager = services.sidebarManager
        configureSplitOrder(for: manager.sidebarPosition)

        if !manager.isSidebarHidden {
            if overlayState.showFloatingSidebar || overlayState.isMouseOverSidebar {
                overlayState.showFloatingSidebar = false
                overlayState.isMouseOverSidebar = false
                injectSidebarMouseShield(visible: false)
            }
            teardownFloatingSidebarHostingView()
        }

        if sidebarItem.isCollapsed != manager.isSidebarHidden {
            isProgrammaticSplitUpdate = true
            if animated {
                NSAnimationContext.runAnimationGroup({ ctx in
                    ctx.duration = 0.22
                    ctx.timingFunction = CAMediaTimingFunction(name: .easeInEaseOut)
                    sidebarItem.animator().isCollapsed = manager.isSidebarHidden
                }, completionHandler: { [weak self] in
                    DispatchQueue.main.async { [weak self] in
                        self?.isProgrammaticSplitUpdate = false
                    }
                })
            } else {
                sidebarItem.isCollapsed = manager.isSidebarHidden
                isProgrammaticSplitUpdate = false
            }
        }

        if !manager.isSidebarHidden {
            applySidebarWidth()
        }
        syncBackdropOcclusion()
    }

    private func applyInitialSidebarWidthIfNeeded() {
        guard !hasAppliedInitialSplitWidth, view.bounds.width > 0 else { return }
        hasAppliedInitialSplitWidth = true
        applySidebarWidth()
    }

    private func applySidebarWidth() {
        let totalWidth = linoSplitView.bounds.width
        guard totalWidth > SidebarManager.minSidebarWidth + 100, !sidebarItem.isCollapsed else { return }
        let targetWidth = services.sidebarManager.clampedSidebarWidth(for: totalWidth)
        let dividerPos = services.sidebarManager.sidebarPosition == .primary
            ? targetWidth
            : max(360, totalWidth - targetWidth)
        isProgrammaticSplitUpdate = true
        linoSplitView.setPosition(dividerPos, ofDividerAt: 0)
        isProgrammaticSplitUpdate = false
    }

    private func handleSplitViewDidResize() {
        syncCardShadowFrame()
        guard !isProgrammaticSplitUpdate, !sidebarItem.isCollapsed else { return }
        let currentWidth = sidebarHostingController.view.frame.width
        guard currentWidth >= SidebarManager.minSidebarWidth - 1 else { return }
        let maxAllowed = max(
            SidebarManager.minSidebarWidth,
            min(SidebarManager.maxSidebarWidth, linoSplitView.bounds.width * 0.35)
        )
        let persisted = min(max(SidebarManager.minSidebarWidth, currentWidth), maxAllowed)
        if abs(services.sidebarManager.sidebarWidth - Double(persisted)) > 0.5 {
            services.sidebarManager.sidebarWidth = Double(persisted)
        }
    }

    private func syncCardShadowFrame() {
        let paneView = contentPaneVC.view
        guard paneView.window != nil || paneView.superview != nil else { return }
        if cardShadowView.frame != view.bounds {
            cardShadowView.frame = view.bounds
        }
        let convertedFrames = contentPaneVC.visibleCardFramesInSelf().compactMap { localRect -> CGRect? in
            let inShell = view.convert(localRect, from: paneView)
            guard inShell.width > 0, inShell.height > 0 else { return nil }
            return inShell
        }
        if !convertedFrames.isEmpty {
            cardShadowView.updateShadows(
                frames: convertedFrames,
                cornerRadius: contentPaneVC.currentCornerRadius
            )
        }
    }

    // MARK: - Overlays, Media & Shield

    private func syncBackgroundMediaViews() {
        let visibleIDs = services.tabManager.visibleTabIDs
        var seen: Set<ObjectIdentifier> = []
        var views: [NSView] = []
        for session in services.mediaController.visibleSessions {
            // Only keep actively playing background video tabs attached for cross-tab PiP;
            // paused video tabs stay detached so WebKit can suspend them cleanly.
            guard session.hasVideo, session.isPlaying, !visibleIDs.contains(session.tabID),
                  let view = services.mediaController.contentView(for: session.tabID)
            else { continue }
            if seen.insert(ObjectIdentifier(view)).inserted {
                views.append(view)
            }
        }
        // Keep opener tabs attached while a live popup (e.g. Google OAuth) is open so WebKit
        // never suspends the opener before window.opener.postMessage / popup.closed completes.
        for view in services.tabManager.activeOpenerContentViews(excluding: visibleIDs) {
            if seen.insert(ObjectIdentifier(view)).inserted {
                views.append(view)
            }
        }
        if !views.isEmpty, backgroundMediaHostView.frame != view.bounds {
            backgroundMediaHostView.frame = view.bounds
        }
        backgroundMediaHostView.sync(contentViews: views)
    }

    private func syncToastOverlayVisibility() {
        let shouldHide = ToastManager.shared.toasts.isEmpty
        if !shouldHide, toastOverlayHostingView.frame != view.bounds {
            toastOverlayHostingView.frame = view.bounds
        }
        if toastOverlayHostingView.isHidden != shouldHide {
            toastOverlayHostingView.isHidden = shouldHide
        }
    }

    /// Keep `fileDropOverlayView` hidden while idle (`LinoWKWebView` handles Finder file drops
    /// natively with WebKit's async `.none`/`false` rewrite), avoiding a permanent transparent
    /// overlay CALayer above `WKWebView` during scrolling.
    private func ensureFileDropOverlayReady() {
        if fileDropOverlayView.isDragging, NSEvent.pressedMouseButtons == 0 {
            fileDropOverlayView.recoverIfIdle()
        }
        if !fileDropOverlayView.isHidden {
            fileDropOverlayView.isHidden = true
        }
    }

    private func recoverFileDropIfIdle() {
        guard NSEvent.pressedMouseButtons == 0 else { return }
        fileDropOverlayView.recoverIfIdle()
        layoutSubviews()
        forceHideWindowOverlayIfIdle()
        syncToastOverlayVisibility()
        ensureFileDropOverlayReady()
    }

    private func syncWindowOverlayVisibility() {
        let hasActiveModal = services.appState.showLauncher && services.tabManager.activeTab != nil
        let hasTabSwitcher = services.appState.isFloatingTabSwitchVisible
        let hasDialogs = !services.dialogManager.dialogs.isEmpty
        let sidebarCollapsed = services.sidebarManager.isSidebarHidden
        let floatingURLBarEnabled = services.toolbarManager.isToolbarHidden && services.sidebarManager.sidebarPosition != .primary
        let hasFloatingSidebarOpen = sidebarCollapsed && (overlayState.showFloatingSidebar || overlayState.isResizingFloatingSidebar)
        let hasFloatingURLBarOpen = floatingURLBarEnabled && overlayState.showFloatingURLBar

        let visibleIDs = services.tabManager.visibleTabIDs
        let hasOtherMedia = services.mediaController.visibleSessions.contains { session in
            !visibleIDs.contains(session.tabID)
        }
        let hasMediaOverlay = services.mediaController.isVisible && hasOtherMedia

        let keepFloatingSidebarVisible = sidebarCollapsed && (hasFloatingSidebarOpen || SplitTabDragSession.shared.isActive)
        let needsOverlay = hasActiveModal
            || hasTabSwitcher
            || hasDialogs
            || hasFloatingURLBarOpen
            || hasMediaOverlay

        // Keep tiny native edge triggers active when collapsed so full-window SwiftUI overlays stay hidden over WKWebView.
        let hideSidebarTrigger = !sidebarCollapsed || hasFloatingSidebarOpen
        if sidebarEdgeTriggerView.isHidden != hideSidebarTrigger {
            sidebarEdgeTriggerView.isHidden = hideSidebarTrigger
        }
        let hideURLBarTrigger = !floatingURLBarEnabled || hasFloatingURLBarOpen
        if urlBarEdgeTriggerView.isHidden != hideURLBarTrigger {
            urlBarEdgeTriggerView.isHidden = hideURLBarTrigger
        }
        if !hideSidebarTrigger || !hideURLBarTrigger {
            layoutEdgeTriggers()
        }

        // Dedicated floating sidebar host: stay mounted while collapsed (hidden when closed) so
        // repeated edge peeks animate instantaneously without rebuilding NSPageView + ContainerView.
        floatingSidebarHideWorkItem?.cancel()
        floatingSidebarHideWorkItem = nil
        if keepFloatingSidebarVisible {
            let host = ensureFloatingSidebarHostingView()
            if host.frame != view.bounds {
                host.frame = view.bounds
            }
            if overlayState.overlaySize != view.bounds.size {
                overlayState.overlaySize = view.bounds.size
            }
            if host.isHidden {
                host.isHidden = false
            }
        } else if !sidebarCollapsed {
            teardownFloatingSidebarHostingView()
        } else if let host = floatingSidebarHostingView, !host.isHidden {
            let workItem = DispatchWorkItem { [weak self] in
                guard let self else { return }
                let stillClosed = !self.overlayState.showFloatingSidebar
                    && !self.overlayState.isResizingFloatingSidebar
                    && !SplitTabDragSession.shared.isActive
                if stillClosed {
                    self.floatingSidebarHostingView?.isHidden = true
                }
            }
            floatingSidebarHideWorkItem = workItem
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.28, execute: workItem)
        }

        overlayHideWorkItem?.cancel()
        overlayHideWorkItem = nil
        if needsOverlay {
            if overlayState.overlaySize != view.bounds.size {
                overlayState.overlaySize = view.bounds.size
            }
            if !overlayState.isOverlayMounted {
                overlayState.isOverlayMounted = true
            }
            if windowOverlayHostingView.frame != view.bounds {
                windowOverlayHostingView.frame = view.bounds
            }
            if windowOverlayHostingView.isHidden {
                windowOverlayHostingView.isHidden = false
            }
        } else if !windowOverlayHostingView.isHidden || overlayState.isOverlayMounted {
            let workItem = DispatchWorkItem { [weak self] in
                guard let self else { return }
                self.windowOverlayHostingView.isHidden = true
                if self.overlayState.isOverlayMounted {
                    self.overlayState.isOverlayMounted = false
                }
            }
            overlayHideWorkItem = workItem
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.3, execute: workItem)
        }
    }

    private func layoutEdgeTriggers() {
        let bounds = view.bounds
        guard bounds.width > 0, bounds.height > 0 else { return }
        let stripWidth: CGFloat = 10
        let sidebarFrame = services.sidebarManager.sidebarPosition == .primary
            ? NSRect(x: 0, y: 0, width: stripWidth, height: bounds.height)
            : NSRect(x: max(0, bounds.width - stripWidth), y: 0, width: stripWidth, height: bounds.height)
        if sidebarEdgeTriggerView.frame != sidebarFrame {
            sidebarEdgeTriggerView.frame = sidebarFrame
        }
        let urlBarStripHeight: CGFloat = 14
        let urlBarFrame = NSRect(x: 0, y: max(0, bounds.height - urlBarStripHeight), width: bounds.width, height: urlBarStripHeight)
        if urlBarEdgeTriggerView.frame != urlBarFrame {
            urlBarEdgeTriggerView.frame = urlBarFrame
        }
    }

    private func restoreInitialActiveTabIfNeeded() {
        if let tab = services.tabManager.activeTab, !tab.isWebViewReady {
            tab.restoreTransientState(
                historyManager: services.historyManager,
                downloadManager: services.downloadManager,
                tabManager: services.tabManager,
                isPrivate: services.privacyMode.isPrivate
            )
        }
    }

    private func injectSidebarMouseShield(visible: Bool) {
        guard let activeTab = services.tabManager.activeTab else { return }
        let tabID = activeTab.id
        if visible {
            if shieldInjectedTabIDs.count >= 64 {
                shieldInjectedTabIDs.removeAll(keepingCapacity: true)
            }
            shieldInjectedTabIDs.insert(tabID)
            activeTab.evaluateJavaScript(Self.installShieldJanitorJS)
            let side = services.sidebarManager.sidebarPosition == .primary ? "left" : "right"
            let widthPX = Int(services.sidebarManager.clampedSidebarWidth(for: max(view.bounds.width, 800)))
            activeTab.evaluateJavaScript(
                """
                var e = document.getElementById('lino-sb-shield');
                if (e) e.remove();
                var d = document.createElement('div');
                d.id = 'lino-sb-shield';
                d.style.position = 'fixed';
                d.style.top = '0';
                d.style.\(side) = '0';
                d.style.width = '\(widthPX)px';
                d.style.height = '100vh';
                d.style.zIndex = '2147483647';
                d.style.pointerEvents = 'auto';
                d.style.cursor = 'default';
                document.documentElement.appendChild(d);
                """
            )
        } else if shieldInjectedTabIDs.remove(tabID) != nil {
            activeTab.evaluateJavaScript(Self.removeShieldJS)
        }
    }

    /// After back/forward / SPA navigations, force shield DOM to match overlay state.
    private func resyncSidebarMouseShieldAfterNavigation(for tab: Tab?) {
        guard let tab, services.tabManager.activeTab?.id == tab.id else { return }
        injectSidebarMouseShield(visible: overlayState.showFloatingSidebar)
        // URL-bar inline launcher expands a full-card hosting view; leave it up after
        // history navigation and it sinks Finder → page file drops into the overlay.
        if services.appState.isURLBarEditing {
            services.appState.isURLBarEditing = false
        }
        if services.appState.showFinderIn == tab.id {
            services.appState.showFinderIn = nil
        }
        syncWindowOverlayVisibility()
        forceHideWindowOverlayIfIdle()
    }

    /// Hide modal overlay immediately (skip the 0.3s hide animation) so a stale
    /// floating chrome layer cannot keep eating clicks after navigation.
    private func forceHideWindowOverlayIfIdle() {
        overlayHideWorkItem?.cancel()
        overlayHideWorkItem = nil
        let sidebarCollapsed = services.sidebarManager.isSidebarHidden
        let keepFloatingSidebar = sidebarCollapsed && (
            overlayState.showFloatingSidebar
                || overlayState.isResizingFloatingSidebar
                || SplitTabDragSession.shared.isActive
        )
        if !keepFloatingSidebar {
            floatingSidebarHideWorkItem?.cancel()
            floatingSidebarHideWorkItem = nil
            floatingSidebarHostingView?.isHidden = true
        }
        let needsOverlay = (services.appState.showLauncher && services.tabManager.activeTab != nil)
            || services.appState.isFloatingTabSwitchVisible
            || !services.dialogManager.dialogs.isEmpty
            || (services.toolbarManager.isToolbarHidden
                && services.sidebarManager.sidebarPosition != .primary
                && overlayState.showFloatingURLBar)
            || {
                let visibleIDs = services.tabManager.visibleTabIDs
                let hasOtherMedia = services.mediaController.visibleSessions.contains { session in
                    !visibleIDs.contains(session.tabID)
                }
                return services.mediaController.isVisible && hasOtherMedia
            }()
        if !needsOverlay {
            windowOverlayHostingView.isHidden = true
            if overlayState.isOverlayMounted {
                overlayState.isOverlayMounted = false
            }
        }
    }

    // MARK: - Layout & Appearance

    private func applyBackgroundTint() {
        let isDark = view.effectiveAppearance.bestMatch(from: [.darkAqua, .aqua]) == .darkAqua
        let tint = AppearanceManager.shared.theme(for: isDark ? .dark : .light).windowTintNSColor
        backgroundTintView.layer?.backgroundColor = tint.cgColor
        contentPaneVC.applyCornerTint(tint)
    }

    private func layoutSubviews() {
        let bounds = view.bounds
        if backgroundEffectView.frame != bounds {
            backgroundEffectView.frame = bounds
        }
        if backgroundTintView.frame != bounds {
            backgroundTintView.frame = bounds
        }
        if !backgroundMediaHostView.isHidden, backgroundMediaHostView.frame != bounds {
            backgroundMediaHostView.frame = bounds
        }
        if splitViewController.view.frame != bounds {
            splitViewController.view.frame = bounds
        }
        if !windowOverlayHostingView.isHidden {
            if windowOverlayHostingView.frame != bounds {
                windowOverlayHostingView.frame = bounds
            }
            if overlayState.overlaySize != bounds.size {
                overlayState.overlaySize = bounds.size
            }
        }
        if let floatingHost = floatingSidebarHostingView, !floatingHost.isHidden {
            if floatingHost.frame != bounds {
                floatingHost.frame = bounds
            }
            if overlayState.overlaySize != bounds.size {
                overlayState.overlaySize = bounds.size
            }
        }
        if !toastOverlayHostingView.isHidden, toastOverlayHostingView.frame != bounds {
            toastOverlayHostingView.frame = bounds
        }
        // Cover the web cards container only — never the sidebar — so chrome clicks cannot be eaten.
        let cardFrame = view.convert(contentPaneVC.contentCardsContainerFrameInSelf(), from: contentPaneVC.view)
        if !fileDropOverlayView.isHidden, fileDropOverlayView.frame != cardFrame {
            fileDropOverlayView.frame = cardFrame
        }
        layoutSplitTabDropOverlay(cardFrame: cardFrame)
        // DnD Z-order: keep split-tab overlay above every SwiftUI host (incl. FloatingSidebar).
        if view.subviews.last !== fileDropOverlayView {
            view.addSubview(splitTabDropOverlayView, positioned: .above, relativeTo: toastOverlayHostingView)
            view.addSubview(fileDropOverlayView, positioned: .above, relativeTo: nil)
        }
        layoutEdgeTriggers()
        applyInitialSidebarWidthIfNeeded()
        syncCardShadowFrame()
    }

    private func layoutSplitTabDropOverlay(cardFrame: CGRect? = nil) {
        let baseFrame = cardFrame ?? view.convert(contentPaneVC.contentCardsContainerFrameInSelf(), from: contentPaneVC.view)
        // Span full vertical window height so dragging all the way to the top/bottom window border
        // never drops out of bounds and loses `.top` / `.bottom` detection.
        var targetFrame = CGRect(
            x: baseFrame.minX,
            y: 0,
            width: baseFrame.width,
            height: view.bounds.height
        )
        // When the floating sidebar is open over the card, exclude its strip so dragging to
        // reorder tabs inside the floating sidebar keeps working; crossing out of the sidebar
        // immediately hits `splitTabDropOverlayView` above `windowOverlayHostingView`.
        if services.sidebarManager.isSidebarHidden, overlayState.showFloatingSidebar {
            let floatingWidth = services.sidebarManager.clampedSidebarWidth(for: view.bounds.width)
            if services.sidebarManager.sidebarPosition == .primary {
                let inset = max(0, floatingWidth - targetFrame.minX)
                targetFrame = CGRect(
                    x: targetFrame.minX + inset,
                    y: targetFrame.minY,
                    width: max(0, targetFrame.width - inset),
                    height: targetFrame.height
                )
            } else {
                let trailingInset = max(0, floatingWidth - (view.bounds.maxX - targetFrame.maxX))
                targetFrame = CGRect(
                    x: targetFrame.minX,
                    y: targetFrame.minY,
                    width: max(0, targetFrame.width - trailingInset),
                    height: targetFrame.height
                )
            }
        }
        if splitTabDropOverlayView.frame != targetFrame {
            splitTabDropOverlayView.frame = targetFrame
        }
        splitTabDropOverlayView.updateCornerRadius(contentPaneVC.currentCornerRadius)
    }
}

private final class EdgeHoverTriggerNSView: NSView {
    var onHoverEntered: (() -> Void)?
    private var trackingArea: NSTrackingArea?

    override init(frame frameRect: NSRect) {
        super.init(frame: frameRect)
        layerContentsRedrawPolicy = .never
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) {
        fatalError("init(coder:) has not been implemented")
    }

    override func hitTest(_ point: NSPoint) -> NSView? {
        nil
    }

    override func resetCursorRects() {}

    override func updateTrackingAreas() {
        super.updateTrackingAreas()
        if let trackingArea {
            removeTrackingArea(trackingArea)
        }
        let area = NSTrackingArea(
            rect: bounds,
            options: [.mouseEnteredAndExited, .activeInKeyWindow, .inVisibleRect],
            owner: self,
            userInfo: nil
        )
        addTrackingArea(area)
        trackingArea = area
    }

    override func mouseEntered(with event: NSEvent) {
        super.mouseEntered(with: event)
        onHoverEntered?()
    }
}

// MARK: - Supporting Views & Overlay State

private final class ShellRootNSView: NSView {
    var onLayout: (() -> Void)?
    var onAppearanceChange: (() -> Void)?
    var onWindowChange: ((NSWindow?) -> Void)?

    override func layout() {
        super.layout()
        onLayout?()
    }

    override func viewDidChangeEffectiveAppearance() {
        super.viewDidChangeEffectiveAppearance()
        onAppearanceChange?()
    }

    override func viewDidMoveToWindow() {
        super.viewDidMoveToWindow()
        onWindowChange?(window)
    }
}

@MainActor
private final class WindowOverlayUIState: ObservableObject {
    @Published var isOverlayMounted = false
    @Published var showFloatingSidebar = false
    @Published var isMouseOverSidebar = false
    @Published var isResizingFloatingSidebar = false
    @Published var showFloatingURLBar = false
    @Published var isMouseOverURLBar = false
    @Published var overlaySize: CGSize = .zero
}

/// Hosts `FloatingSidebarOverlay` inside its own `PassThroughHostingView` so peeking at a
/// collapsed sidebar reuses its mounted `SidebarView` / `NSPageView` without rebuilding on every hover.
private struct FloatingSidebarHostView: View {
    @ObservedObject var overlayState: WindowOverlayUIState

    var body: some View {
        FloatingSidebarOverlay(
            containerWidth: overlayState.overlaySize.width,
            showFloatingSidebar: $overlayState.showFloatingSidebar,
            isMouseOverSidebar: $overlayState.isMouseOverSidebar,
            isResizing: $overlayState.isResizingFloatingSidebar
        )
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .ignoresSafeArea(.all)
    }
}

/// Toast-only overlay. Kept separate from modal chrome so download / status toasts
/// never force the full window overlay up over the sidebar.
private struct ToastOverlaySwiftUIView: View {
    @EnvironmentObject private var toastManager: ToastManager

    var body: some View {
        Color.clear
            .allowsHitTesting(false)
            .frame(maxWidth: .infinity, maxHeight: .infinity)
            .toast(manager: toastManager)
            .ignoresSafeArea(.all)
    }
}

/// Consolidated SwiftUI overlay layer for modal / floating / dialog / PiP chrome.
/// Hidden (`isHidden = true`) and unmounted (`isOverlayMounted == false`) whenever idle so
/// routine tab switches, media updates, and window resizes never invalidate an invisible overlay tree.
private struct WindowOverlaysSwiftUIView: View {
    @ObservedObject var overlayState: WindowOverlayUIState
    let mediaLayoutState: MediaPiPLayoutState

    var body: some View {
        if overlayState.isOverlayMounted {
            WindowOverlaysMountedContentView(
                overlayState: overlayState,
                mediaLayoutState: mediaLayoutState
            )
        }
    }
}

private struct WindowOverlaysMountedContentView: View {
    @ObservedObject var overlayState: WindowOverlayUIState
    let mediaLayoutState: MediaPiPLayoutState
    @EnvironmentObject private var appState: AppState
    @EnvironmentObject private var tabManager: TabManager
    @EnvironmentObject private var sidebarManager: SidebarManager
    @EnvironmentObject private var toolbarManager: ToolbarManager
    @EnvironmentObject private var dialogManager: DialogManager

    var body: some View {
        let rootSize = overlayState.overlaySize
        ZStack(alignment: .top) {
            // Explicit non-hit-testable base so empty overlay regions fall through.
            Color.clear
                .frame(maxWidth: .infinity, maxHeight: .infinity)
                .allowsHitTesting(false)

            if appState.showLauncher, tabManager.activeTab != nil {
                LauncherView()
            }
            if appState.isFloatingTabSwitchVisible {
                FloatingTabSwitcher()
            }

            if toolbarManager.isToolbarHidden, sidebarManager.sidebarPosition != .primary {
                FloatingURLBar(
                    showFloatingURLBar: $overlayState.showFloatingURLBar,
                    isMouseOverURLBar: $overlayState.isMouseOverURLBar
                )
            }

            ShellMediaOverlayContainer(
                layoutState: mediaLayoutState,
                rootSize: rootSize,
                showFloatingSidebar: overlayState.showFloatingSidebar
            )
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .dialogs(manager: dialogManager)
        .ignoresSafeArea(.all)
        .coordinateSpace(name: "linoBrowserRoot")
    }
}

private struct ShellMediaOverlayContainer: View {
    @EnvironmentObject private var media: MediaController
    @ObservedObject var layoutState: MediaPiPLayoutState
    @EnvironmentObject private var tabManager: TabManager
    @EnvironmentObject private var sidebarManager: SidebarManager
    let rootSize: CGSize
    var showFloatingSidebar: Bool = false

    private var shouldShowMediaOverlay: Bool {
        let visibleIDs = tabManager.visibleTabIDs
        let hasOtherSession = media.visibleSessions.contains { session in
            !visibleIDs.contains(session.tabID)
        }
        guard media.isVisible, hasOtherSession else { return false }
        // Docked PiP is inline in SidebarView (including FloatingSidebar).
        // Never cover an open floating sidebar with a second media overlay —
        // that blocked Space-switcher / bottom-chrome clicks.
        if layoutState.isFloating { return true }
        if sidebarManager.isSidebarHidden, !showFloatingSidebar { return true }
        return false
    }

    var body: some View {
        if shouldShowMediaOverlay, rootSize.width > 32, rootSize.height > 32 {
            let cardWidth = layoutState.isFloating
                ? max(240, layoutState.floatingWidth)
                : max(240, layoutState.dockedFrameInWindow.width > 10 ? layoutState.dockedFrameInWindow.width : layoutState.floatingWidth)
            let cardHeight = max(68, layoutState.measuredCardHeight)
            let bottomLeading = CGPoint(
                x: 16,
                y: max(8, rootSize.height - cardHeight - 16)
            )
            let bottomTrailing = CGPoint(
                x: max(8, rootSize.width - cardWidth - 16),
                y: max(8, rootSize.height - cardHeight - 16)
            )
            let rawOrigin: CGPoint = if layoutState.isFloating {
                layoutState.floatingOrigin ?? bottomTrailing
            } else {
                bottomLeading
            }
            let clampedOrigin = layoutState.isInteracting
                ? rawOrigin
                : clampMediaOrigin(rawOrigin, cardWidth: cardWidth, cardHeight: cardHeight, in: rootSize)

            ZStack(alignment: .topLeading) {
                Color.clear
                    .allowsHitTesting(false)
                GlobalMediaPlayer(layoutState: layoutState, containerSize: rootSize)
                    .frame(width: cardWidth)
                    .offset(x: clampedOrigin.x, y: clampedOrigin.y)
                    .transaction { transaction in
                        if layoutState.isInteracting {
                            transaction.animation = nil
                        }
                    }
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
            .ignoresSafeArea(.all)
            .onAppear {
                repairFloatingOriginIfNeeded(cardWidth: cardWidth, cardHeight: cardHeight)
            }
            .onChange(of: rootSize) { _, _ in
                repairFloatingOriginIfNeeded(cardWidth: cardWidth, cardHeight: cardHeight)
            }
            .onChange(of: tabManager.activeContainer?.id) { _, _ in
                repairFloatingOriginIfNeeded(cardWidth: cardWidth, cardHeight: cardHeight)
            }
        }
    }

    /// Avoid clamping oversized/unknown layouts to y=8 (window top), which made PiP
    /// appear stuck under the traffic lights and hard to recover.
    private func clampMediaOrigin(
        _ origin: CGPoint,
        cardWidth: CGFloat,
        cardHeight: CGFloat,
        in size: CGSize
    ) -> CGPoint {
        let maxX = max(8, size.width - cardWidth - 8)
        let maxY = size.height - cardHeight - 8
        let clampedY: CGFloat = if maxY >= 8 {
            min(max(8, origin.y), maxY)
        } else {
            // Card taller than the window — pin to bottom, not top.
            max(8, maxY)
        }
        return CGPoint(
            x: min(max(8, origin.x), maxX),
            y: clampedY
        )
    }

    private func repairFloatingOriginIfNeeded(cardWidth: CGFloat, cardHeight: CGFloat) {
        guard layoutState.isFloating, !layoutState.isInteracting, rootSize.height > 32 else { return }
        let origin = layoutState.floatingOrigin ?? .zero
        let maxY = rootSize.height - cardHeight - 8
        // Recover origins stuck in the upper band after a Space switch / zero-size clamp.
        if origin.y < rootSize.height * 0.35, maxY > 64 {
            layoutState.floatingOrigin = CGPoint(
                x: min(max(8, origin.x), max(8, rootSize.width - cardWidth - 8)),
                y: max(8, maxY)
            )
        }
    }
}
