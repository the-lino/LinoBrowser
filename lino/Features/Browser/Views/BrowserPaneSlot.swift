import AppKit
import Combine
import QuartzCore
import SwiftUI

enum PaneToolbarDensity: Equatable {
    case regular       // full toolbar
    case compact       // tighter spacing, tuck secondary accessories & copy icon
    case ultraCompact  // essential nav + clean domain-only URL capsule + menu + close

    static func resolve(for width: CGFloat, isInSplitView: Bool = false) -> PaneToolbarDensity {
        let ultraThreshold: CGFloat = isInSplitView ? 380 : 340
        let compactThreshold: CGFloat = isInSplitView ? 540 : 460
        if width < ultraThreshold { return .ultraCompact }
        if width < compactThreshold { return .compact }
        return .regular
    }
}

/// Per-pane reactive metadata observed strictly by that pane's isolated URLBar and transient overlay
/// `NSHostingView`s, keeping `NSHostingView.rootView` stable across tab switches and split toggles.
@MainActor
final class BrowserPaneSlotState: ObservableObject {
    @Published var tab: Tab?
    @Published var isFocusedPane: Bool = true
    @Published var isInSplitView: Bool = false
    @Published var paneIndex: Int = 0
    @Published var splitAxis: SplitViewAxis = .horizontal
    @Published var isLeadingEdgePane: Bool = true
    @Published var isTrailingEdgePane: Bool = true
    @Published var isTopLeadingCornerPane: Bool = true
    @Published var isTopTrailingCornerPane: Bool = true
    @Published var toolbarDensity: PaneToolbarDensity = .regular
    @Published var isURLBarEditing: Bool = false
    @Published var isFullscreen: Bool = false
}

@MainActor
final class TransientOverlayVisibilityState: ObservableObject {
    @Published var isVisible: Bool = false
}

/// Tiny non-interactive vibrancy corner spandrel (`~21x21 pt` for r=13) using Apple's exact
/// `.continuous` squircle path so `cardClipView` can keep `masksToBounds = false` over `WKWebView`
/// (preserving WindowServer hardware overlay promotion) with zero visual difference.
///
/// Mirrors the exact 3-layer stack behind the card (`backgroundEffectView` → `backgroundTintView`
/// → `cardShadowView`) inside the outer corner triangle so there is no shadow seam at the box edge.
@MainActor
private final class CornerSpandrelNSView: NSView {
    enum Corner {
        case bottomLeft, bottomRight, topLeft, topRight
    }

    private let corner: Corner
    private let effectView = NSVisualEffectView()
    private let overlayView = NSView()
    private let shadowLayer = CALayer()
    private let maskLayer = CAShapeLayer()
    private var appliedRadius: CGFloat = -1

    init(corner: Corner) {
        self.corner = corner
        super.init(frame: .zero)
        wantsLayer = true
        layerContentsRedrawPolicy = .never
        layer?.masksToBounds = false

        effectView.material = .underWindowBackground
        effectView.blendingMode = .behindWindow
        effectView.state = .followsWindowActiveState
        effectView.wantsLayer = true
        effectView.layerContentsRedrawPolicy = .never
        addSubview(effectView)

        overlayView.wantsLayer = true
        overlayView.layerContentsRedrawPolicy = .never
        overlayView.layer?.masksToBounds = true
        overlayView.layer?.actions = ["backgroundColor": NSNull(), "bounds": NSNull(), "position": NSNull()]
        addSubview(overlayView)

        shadowLayer.backgroundColor = nil
        shadowLayer.masksToBounds = false
        shadowLayer.shadowColor = NSColor.black.cgColor
        shadowLayer.shadowOpacity = 0.15
        shadowLayer.shadowOffset = CGSize(width: 0, height: -2)
        shadowLayer.actions = [
            "bounds": NSNull(),
            "position": NSNull(),
            "shadowPath": NSNull(),
            "shadowRadius": NSNull(),
        ]
        overlayView.layer?.addSublayer(shadowLayer)

        maskLayer.fillRule = .evenOdd
        maskLayer.fillColor = NSColor.black.cgColor
        maskLayer.actions = ["path": NSNull(), "bounds": NSNull(), "position": NSNull()]
        layer?.mask = maskLayer
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) {
        fatalError("init(coder:) has not been implemented")
    }

    override func hitTest(_ point: NSPoint) -> NSView? { nil }
    override func resetCursorRects() {}

    static func boxSide(for radius: CGFloat) -> CGFloat {
        // Apple's continuous squircle extends ~1.528*r from the corner along each edge.
        ceil(radius * 1.6)
    }

    func updateTint(_ color: NSColor) {
        overlayView.layer?.backgroundColor = color.cgColor
    }

    func update(radius: CGFloat) {
        guard radius > 0 else {
            if appliedRadius != 0 {
                appliedRadius = 0
                CATransaction.begin()
                CATransaction.setDisableActions(true)
                shadowLayer.shadowPath = nil
                maskLayer.path = nil
                CATransaction.commit()
            }
            return
        }
        let side = Self.boxSide(for: radius)
        let box = CGRect(x: 0, y: 0, width: side, height: side)
        if effectView.frame != box {
            effectView.frame = box
        }
        if overlayView.frame != box {
            overlayView.frame = box
        }
        guard appliedRadius != radius else { return }
        appliedRadius = radius

        // Keep opposite edges >= 8*radius away so the Gaussian drop-shadow blur at this corner
        // matches `CardShadowNSView`'s full-card shadow pixel-for-pixel.
        let fullSide = max(side * 4, radius * 8)
        let fullOrigin: CGPoint
        switch corner {
        case .bottomLeft:
            fullOrigin = CGPoint(x: 0, y: 0)
        case .bottomRight:
            fullOrigin = CGPoint(x: side - fullSide, y: 0)
        case .topLeft:
            fullOrigin = CGPoint(x: 0, y: side - fullSide)
        case .topRight:
            fullOrigin = CGPoint(x: side - fullSide, y: side - fullSide)
        }
        let fullRect = CGRect(origin: fullOrigin, size: CGSize(width: fullSide, height: fullSide))
        let roundedPath = RoundedRectangle(cornerRadius: radius, style: .continuous)
            .path(in: fullRect)
            .cgPath
        let spandrel = CGMutablePath()
        spandrel.addRect(box)
        spandrel.addPath(roundedPath)

        CATransaction.begin()
        CATransaction.setDisableActions(true)
        shadowLayer.frame = fullRect
        shadowLayer.shadowRadius = radius
        shadowLayer.shadowPath = CGPath(
            roundedRect: CGRect(origin: .zero, size: fullRect.size),
            cornerWidth: radius,
            cornerHeight: radius,
            transform: nil
        )
        maskLayer.frame = box
        maskLayer.path = spandrel
        CATransaction.commit()
    }

    func teardown() {
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        shadowLayer.shadowPath = nil
        maskLayer.path = nil
        layer?.mask = nil
        CATransaction.commit()
    }
}

/// Pure AppKit floating browser card hosting one `WKWebView` (`BrowserPageHostView`) alongside
/// its own isolated `URLBar`, `LinkPreviewPillNSView`, `AgentEdgeGlowNSView`, `AgentCursorOverlay`,
/// and `WebTransientOverlayView` (Find / StatusPage / Password Autofill).
///
/// Reused for both single-pane browsing (Slot 0 only) and Split View (Slot 0 + lazily created Slot 1).
@MainActor
final class BrowserPaneSlot {
    let services: WindowServicesHost
    let slotState = BrowserPaneSlotState()

    let cardClipView = NSView()
    let webViewportView = NSView()
    let pageHostView = BrowserPageHostView(frame: .zero)
    let linkPreviewView = LinkPreviewPillNSView(frame: .zero)
    let agentEdgeGlowView = AgentEdgeGlowNSView(frame: .zero)
    private let bottomLeftCornerView = CornerSpandrelNSView(corner: .bottomLeft)
    private let bottomRightCornerView = CornerSpandrelNSView(corner: .bottomRight)
    private let topLeftCornerView = CornerSpandrelNSView(corner: .topLeft)
    private let topRightCornerView = CornerSpandrelNSView(corner: .topRight)
    private let focusBorderLayer = CALayer()

    private(set) var urlBarHostingView: NSHostingView<AnyView>!
    private(set) var transientOverlayHostingView: PassThroughHostingView<AnyView>!
    private(set) var agentCursorHostingView: NonInteractiveHostingView<AnyView>!

    private let transientOverlayVisibility = TransientOverlayVisibilityState()
    private let urlBarHeight: CGFloat = 38
    private var tabCancellables: Set<AnyCancellable> = []
    private weak var observedTab: Tab?
    private var lastEdgeGlowVisible = false
    private var lastAgentCursorTabID: UUID?
    private var currentCornerRadius: CGFloat = 0

    var onTransientOverlayVisibilityDidChange: (() -> Void)?
    var onNeedsRelayout: (() -> Void)?

    init(services: WindowServicesHost, hostWindow: NSWindow?, cornerRadius: CGFloat) {
        self.services = services
        self.currentCornerRadius = cornerRadius
        setupHierarchy(hostWindow: hostWindow, cornerRadius: cornerRadius)
    }

    private func setupHierarchy(hostWindow: NSWindow?, cornerRadius: CGFloat) {
        cardClipView.wantsLayer = true
        cardClipView.layerContentsRedrawPolicy = .never
        cardClipView.layer?.masksToBounds = false

        webViewportView.wantsLayer = true
        webViewportView.layerContentsRedrawPolicy = .never
        webViewportView.layer?.isOpaque = true

        agentEdgeGlowView.isHidden = true
        agentEdgeGlowView.alphaValue = 0

        urlBarHostingView = makeHostingView(
            services.wrapWithEnvironment(
                PaneURLBarContainerView(slotState: slotState),
                window: hostWindow,
                cornerRadius: cornerRadius
            )
        )

        transientOverlayHostingView = PassThroughHostingView(
            rootView: services.wrapWithEnvironment(
                PaneTransientOverlayView(
                    visibility: transientOverlayVisibility,
                    slotState: slotState
                ),
                window: hostWindow,
                cornerRadius: cornerRadius
            )
        )
        transientOverlayHostingView.safeAreaRegions = []
        transientOverlayHostingView.sizingOptions = []
        transientOverlayHostingView.wantsLayer = true
        transientOverlayHostingView.layer?.backgroundColor = NSColor.clear.cgColor

        agentCursorHostingView = NonInteractiveHostingView(
            rootView: buildAgentCursorRoot(tabID: nil, hostWindow: hostWindow)
        )
        agentCursorHostingView.safeAreaRegions = []
        agentCursorHostingView.sizingOptions = []
        agentCursorHostingView.isHidden = true

        // Keep 4 warm siblings (+1 active = 5 tabs) on 8 GB Macs and 6 on >8 GB so cycling
        // across active working tabs avoids `addSubview` / `viewDidMoveToWindow` IPC stalls.
        pageHostView.maxWarmAttachedViews = ProcessInfo.processInfo.physicalMemory <= 8 * 1024 * 1024 * 1024 ? 4 : 6
        webViewportView.addSubview(pageHostView)
        webViewportView.addSubview(linkPreviewView)
        webViewportView.addSubview(agentEdgeGlowView)
        webViewportView.addSubview(agentCursorHostingView)
        webViewportView.addSubview(transientOverlayHostingView)

        cardClipView.addSubview(webViewportView)
        cardClipView.addSubview(bottomLeftCornerView)
        cardClipView.addSubview(bottomRightCornerView)
        cardClipView.addSubview(topLeftCornerView)
        cardClipView.addSubview(topRightCornerView)
        cardClipView.addSubview(urlBarHostingView)

        focusBorderLayer.cornerCurve = .continuous
        focusBorderLayer.backgroundColor = NSColor.clear.cgColor
        focusBorderLayer.borderWidth = 0
        focusBorderLayer.zPosition = 100
        cardClipView.layer?.addSublayer(focusBorderLayer)
    }

    private func makeHostingView(_ rootView: AnyView) -> NSHostingView<AnyView> {
        let hosting = NSHostingView(rootView: rootView)
        hosting.safeAreaRegions = []
        // AppKit owns exact frames; disabling SwiftUI sizingOptions avoids window-wide
        // `_willUpdateConstraintsForSubtree` / `minSize()` storms on URL/title updates.
        hosting.sizingOptions = []
        hosting.wantsLayer = true
        hosting.layer?.backgroundColor = NSColor.clear.cgColor
        return hosting
    }

    private func buildAgentCursorRoot(tabID: UUID?, hostWindow: NSWindow?) -> AnyView {
        let content: AnyView = if let tabID {
            AnyView(AgentCursorOverlay(tabID: tabID))
        } else {
            AnyView(EmptyView())
        }
        return services.wrapWithEnvironment(
            content,
            window: hostWindow,
            cornerRadius: currentCornerRadius
        )
    }

    // MARK: - Binding & Sync

    func bind(
        tab: Tab?,
        isFocusedPane: Bool,
        isInSplitView: Bool,
        paneIndex: Int,
        splitAxis: SplitViewAxis,
        isLeadingEdgePane: Bool,
        isTrailingEdgePane: Bool,
        isTopLeadingCornerPane: Bool? = nil,
        isTopTrailingCornerPane: Bool? = nil,
        hostWindow: NSWindow?
    ) {
        let resolvedTopLeading = isTopLeadingCornerPane ?? (splitAxis == .vertical ? paneIndex == 0 : isLeadingEdgePane)
        let resolvedTopTrailing = isTopTrailingCornerPane ?? (splitAxis == .vertical ? paneIndex == 0 : isTrailingEdgePane)
        if slotState.tab !== tab { slotState.tab = tab }
        if slotState.isFocusedPane != isFocusedPane { slotState.isFocusedPane = isFocusedPane }
        if slotState.isInSplitView != isInSplitView { slotState.isInSplitView = isInSplitView }
        if slotState.paneIndex != paneIndex { slotState.paneIndex = paneIndex }
        if slotState.splitAxis != splitAxis { slotState.splitAxis = splitAxis }
        if slotState.isLeadingEdgePane != isLeadingEdgePane { slotState.isLeadingEdgePane = isLeadingEdgePane }
        if slotState.isTrailingEdgePane != isTrailingEdgePane { slotState.isTrailingEdgePane = isTrailingEdgePane }
        if slotState.isTopLeadingCornerPane != resolvedTopLeading { slotState.isTopLeadingCornerPane = resolvedTopLeading }
        if slotState.isTopTrailingCornerPane != resolvedTopTrailing { slotState.isTopTrailingCornerPane = resolvedTopTrailing }

        if observedTab !== tab {
            observedTab = tab
            tabCancellables.removeAll()

            if let tab {
                if !tab.isWebViewReady {
                    tab.restoreTransientState(
                        historyManager: services.historyManager,
                        downloadManager: services.downloadManager,
                        tabManager: services.tabManager,
                        isPrivate: services.privacyMode.isPrivate
                    )
                }

                Publishers.CombineLatest(
                    tab.webViewReadyPublisher,
                    tab.$hasNavigationError.removeDuplicates()
                )
                .dropFirst()
                .receive(on: DispatchQueue.main)
                .sink { [weak self] _, _ in
                    self?.syncPageAndOverlays(hostWindow: hostWindow)
                }
                .store(in: &tabCancellables)

                Publishers.CombineLatest(
                    tab.passwordOverlayModel.$passwordOverlayState.map { $0 != nil }.removeDuplicates(),
                    tab.passwordOverlayModel.$passwordTriggerOverlayState.map { $0 != nil }.removeDuplicates()
                )
                .dropFirst()
                .receive(on: DispatchQueue.main)
                .sink { [weak self] _, _ in
                    self?.syncTransientOverlayVisibility()
                }
                .store(in: &tabCancellables)

                tab.hoverState.$hoveredLinkURL
                    .removeDuplicates()
                    .receive(on: DispatchQueue.main)
                    .sink { [weak self] url in
                        self?.updateLinkPreview(text: url)
                    }
                    .store(in: &tabCancellables)

                updateLinkPreview(text: tab.hoverState.hoveredLinkURL)
            } else {
                updateLinkPreview(text: nil)
            }
        }

        syncPageAndOverlays(hostWindow: hostWindow)
        updateFocusBorderAppearance()
    }

    func syncPageAndOverlays(hostWindow: NSWindow?) {
        let tab = slotState.tab
        let hasTab = tab != nil

        webViewportView.isHidden = !hasTab
        if let tab, tab.isWebViewReady, !tab.hasNavigationError, let page = tab.browserPage {
            pageHostView.host(page: page)
            pageHostView.isHidden = false
        } else {
            pageHostView.host(page: nil)
            pageHostView.isHidden = true
        }

        let wasURLBarHidden = urlBarHostingView.isHidden
        syncTransientOverlayVisibility()
        syncURLBarVisibility()
        syncAgentVisualOverlays(hostWindow: hostWindow)

        if wasURLBarHidden != urlBarHostingView.isHidden || (hasTab && webViewportView.frame.isEmpty) {
            onNeedsRelayout?()
        }
    }

    func syncTransientOverlayVisibility() {
        let tab = slotState.tab
        transientOverlayHostingView.capturesFullPageHits = tab?.hasNavigationError == true
        guard let tab else {
            if transientOverlayVisibility.isVisible {
                transientOverlayVisibility.isVisible = false
            }
            transientOverlayHostingView.isHidden = true
            return
        }
        let needsOverlay = !tab.isWebViewReady
            || tab.hasNavigationError
            || tab.browserPage == nil
            || tab.passwordTriggerOverlayState != nil
            || tab.passwordOverlayState != nil
            || services.appState.showFinderIn == tab.id

        if transientOverlayVisibility.isVisible != needsOverlay {
            transientOverlayVisibility.isVisible = needsOverlay
        }
        let nextHidden = !needsOverlay
        if !nextHidden, transientOverlayHostingView.frame != webViewportView.bounds {
            transientOverlayHostingView.frame = webViewportView.bounds
        }
        if transientOverlayHostingView.isHidden != nextHidden {
            transientOverlayHostingView.isHidden = nextHidden
            onTransientOverlayVisibilityDidChange?()
        }
    }

    func syncURLBarVisibility() {
        let shouldShow = slotState.tab != nil && !services.toolbarManager.isToolbarHidden
        urlBarHostingView.isHidden = !shouldShow
    }

    func syncAgentVisualOverlays(hostWindow: NSWindow?) {
        let tabID = slotState.tab?.id
        let settings = SettingsStore.shared
        let isAgentActive = tabID.map { AgentActivityTracker.shared.isTabActive($0) } ?? false

        let showGlow = settings.agentInterfaceEnabled && settings.agentEdgeGlowEnabled && isAgentActive
        if showGlow != lastEdgeGlowVisible {
            lastEdgeGlowVisible = showGlow
            if showGlow {
                if agentEdgeGlowView.frame != webViewportView.bounds {
                    agentEdgeGlowView.frame = webViewportView.bounds
                }
                agentEdgeGlowView.isHidden = false
                NSAnimationContext.runAnimationGroup { ctx in
                    ctx.duration = 0.25
                    agentEdgeGlowView.animator().alphaValue = 1
                }
            } else {
                NSAnimationContext.runAnimationGroup({ ctx in
                    ctx.duration = 0.25
                    agentEdgeGlowView.animator().alphaValue = 0
                }, completionHandler: { [weak self] in
                    guard let self, !self.lastEdgeGlowVisible else { return }
                    self.agentEdgeGlowView.isHidden = true
                })
            }
        }

        let showCursor = settings.agentInterfaceEnabled && isAgentActive
        if showCursor {
            if agentCursorHostingView.frame != webViewportView.bounds {
                agentCursorHostingView.frame = webViewportView.bounds
            }
            if lastAgentCursorTabID != tabID {
                lastAgentCursorTabID = tabID
                agentCursorHostingView.rootView = buildAgentCursorRoot(tabID: tabID, hostWindow: hostWindow)
            }
            agentCursorHostingView.isHidden = false
        } else {
            agentCursorHostingView.isHidden = true
            if lastAgentCursorTabID != nil {
                lastAgentCursorTabID = nil
                agentCursorHostingView.rootView = AnyView(EmptyView())
            }
        }
    }

    func teardownOnWindowClose() {
        tabCancellables.removeAll()
        observedTab = nil
        slotState.tab = nil
        pageHostView.detachAllWarmBackgroundViews()
        pageHostView.host(page: nil)
        bottomLeftCornerView.teardown()
        bottomRightCornerView.teardown()
        topLeftCornerView.teardown()
        topRightCornerView.teardown()
        urlBarHostingView?.rootView = AnyView(EmptyView())
        urlBarHostingView?.layoutSubtreeIfNeeded()
        transientOverlayHostingView?.rootView = AnyView(EmptyView())
        transientOverlayHostingView?.layoutSubtreeIfNeeded()
        agentCursorHostingView?.rootView = AnyView(EmptyView())
        agentCursorHostingView?.layoutSubtreeIfNeeded()
        cardClipView.removeFromSuperview()
    }

    // MARK: - Appearance, Corners & Layout

    func applyAppearanceColors(isDark: Bool) {
        let bgColor = isDark
            ? NSColor(srgbRed: 15.0 / 255.0, green: 14.0 / 255.0, blue: 14.0 / 255.0, alpha: 1.0)
            : NSColor(srgbRed: 1.0, green: 1.0, blue: 1.0, alpha: 1.0)
        // Keep cardClipView transparent so its unclipped corners never poke out behind urlBarHostingView's rounded top corners.
        cardClipView.layer?.backgroundColor = nil
        webViewportView.layer?.backgroundColor = bgColor.cgColor
        pageHostView.updateAppearance(isDark: isDark)
        let tint = AppearanceManager.shared.theme(for: isDark ? .dark : .light).windowTintNSColor
        applyCornerTint(tint)
        updateFocusBorderAppearance()
    }

    func applyCornerTint(_ tint: NSColor) {
        bottomLeftCornerView.updateTint(tint)
        bottomRightCornerView.updateTint(tint)
        topLeftCornerView.updateTint(tint)
        topRightCornerView.updateTint(tint)
    }

    func updateCorners(radius: CGFloat, roundTopCorners: Bool) {
        currentCornerRadius = radius
        pageHostView.updateCornerMask(radius: 0, roundTopCorners: roundTopCorners)
        agentEdgeGlowView.updateCornerMask(radius: radius, roundTopCorners: roundTopCorners)

        // Keep `cardClipView.layer.masksToBounds = false` so CoreAnimation/WindowServer never forces
        // an offscreen clip pass over `WKWebView` during scrolling. Four tiny corner spandrels
        // (only bottom 2 when URLBar is visible) preserve the exact 13pt continuous rounded corners.
        if let clipLayer = cardClipView.layer {
            if clipLayer.cornerRadius != 0 || clipLayer.masksToBounds != false || focusBorderLayer.cornerRadius != radius {
                CATransaction.begin()
                CATransaction.setDisableActions(true)
                clipLayer.cornerRadius = 0
                clipLayer.masksToBounds = false
                focusBorderLayer.cornerRadius = radius
                CATransaction.commit()
            }
        }
        syncCornerSpandrelsAndURLBarMask(cardBounds: cardClipView.bounds)
    }

    private func syncCornerSpandrelsAndURLBarMask(cardBounds: NSRect) {
        let radius = currentCornerRadius
        let showToolbar = !urlBarHostingView.isHidden
        let isEditingBar = showToolbar && urlBarHostingView.frame.height > urlBarHeight + 1

        if let urlLayer = urlBarHostingView.layer {
            let shouldMaskBar = radius > 0
            let topCorners: CACornerMask = urlLayer.isGeometryFlipped
                ? [.layerMinXMinYCorner, .layerMaxXMinYCorner]
                : [.layerMinXMaxYCorner, .layerMaxXMaxYCorner]
            let allCorners: CACornerMask = [
                .layerMinXMinYCorner, .layerMaxXMinYCorner, .layerMinXMaxYCorner, .layerMaxXMaxYCorner
            ]
            let targetCorners = isEditingBar ? allCorners : topCorners
            if urlLayer.cornerRadius != radius
                || urlLayer.masksToBounds != shouldMaskBar
                || urlLayer.maskedCorners != targetCorners
            {
                CATransaction.begin()
                CATransaction.setDisableActions(true)
                urlLayer.cornerCurve = .continuous
                urlLayer.cornerRadius = radius
                urlLayer.maskedCorners = targetCorners
                urlLayer.masksToBounds = shouldMaskBar
                CATransaction.commit()
            }
        }

        let showBottom = slotState.tab != nil && radius > 0 && cardBounds.width > 0 && cardBounds.height > 0
        let showTop = showBottom && !showToolbar
        bottomLeftCornerView.isHidden = !showBottom
        bottomRightCornerView.isHidden = !showBottom
        topLeftCornerView.isHidden = !showTop
        topRightCornerView.isHidden = !showTop
        guard showBottom else { return }

        let side = CornerSpandrelNSView.boxSide(for: radius)
        let blFrame = NSRect(x: 0, y: 0, width: side, height: side)
        let brFrame = NSRect(x: max(0, cardBounds.width - side), y: 0, width: side, height: side)
        if bottomLeftCornerView.frame != blFrame { bottomLeftCornerView.frame = blFrame }
        if bottomRightCornerView.frame != brFrame { bottomRightCornerView.frame = brFrame }
        bottomLeftCornerView.update(radius: radius)
        bottomRightCornerView.update(radius: radius)

        if showTop {
            let tlFrame = NSRect(x: 0, y: max(0, cardBounds.height - side), width: side, height: side)
            let trFrame = NSRect(
                x: max(0, cardBounds.width - side),
                y: max(0, cardBounds.height - side),
                width: side,
                height: side
            )
            if topLeftCornerView.frame != tlFrame { topLeftCornerView.frame = tlFrame }
            if topRightCornerView.frame != trFrame { topRightCornerView.frame = trFrame }
            topLeftCornerView.update(radius: radius)
            topRightCornerView.update(radius: radius)
        }
    }

    func layout(cardFrame: NSRect) {
        if cardClipView.frame != cardFrame {
            cardClipView.frame = cardFrame
        }
        if cardFrame.width > 0 {
            let nextDensity = PaneToolbarDensity.resolve(
                for: cardFrame.width,
                isInSplitView: slotState.isInSplitView
            )
            if slotState.toolbarDensity != nextDensity {
                slotState.toolbarDensity = nextDensity
                // Flush the discrete breakpoint transition immediately without causing per-pixel SwiftUI work.
                urlBarHostingView.needsLayout = true
            }
        }
        let cardBounds = cardClipView.bounds
        let showToolbar = !urlBarHostingView.isHidden
        let effectiveBarHeight: CGFloat = showToolbar ? urlBarHeight : 0

        if showToolbar {
            let isThisPaneEditing: Bool = {
                guard services.appState.isURLBarEditing else { return false }
                if let editingID = services.appState.editingURLBarTabID {
                    return editingID == slotState.tab?.id
                }
                return slotState.isFocusedPane
            }()
            let targetBarFrame = isThisPaneEditing
                ? cardBounds
                : NSRect(
                    x: 0,
                    y: max(0, cardBounds.height - effectiveBarHeight),
                    width: cardBounds.width,
                    height: effectiveBarHeight
                )
            if urlBarHostingView.frame != targetBarFrame {
                urlBarHostingView.frame = targetBarFrame
            }
        }

        let webFrame = NSRect(
            x: 0,
            y: 0,
            width: cardBounds.width,
            height: max(0, cardBounds.height - effectiveBarHeight)
        )
        if webViewportView.frame != webFrame {
            webViewportView.frame = webFrame
        }
        let webBounds = webViewportView.bounds

        if pageHostView.frame != webBounds {
            pageHostView.frame = webBounds
        }
        if !agentEdgeGlowView.isHidden, agentEdgeGlowView.frame != webBounds {
            agentEdgeGlowView.frame = webBounds
        }
        if !agentCursorHostingView.isHidden, agentCursorHostingView.frame != webBounds {
            agentCursorHostingView.frame = webBounds
        }
        if !transientOverlayHostingView.isHidden, transientOverlayHostingView.frame != webBounds {
            transientOverlayHostingView.frame = webBounds
        }

        if !linkPreviewView.isHidden {
            let previewWidth = min(480, max(120, webBounds.width - 16))
            let previewFrame = NSRect(x: 8, y: 8, width: previewWidth, height: 34)
            if linkPreviewView.frame != previewFrame {
                linkPreviewView.frame = previewFrame
            }
        }

        syncCornerSpandrelsAndURLBarMask(cardBounds: cardBounds)

        if focusBorderLayer.frame != cardBounds {
            CATransaction.begin()
            CATransaction.setDisableActions(true)
            focusBorderLayer.frame = cardBounds
            CATransaction.commit()
        }
    }

    private func updateFocusBorderAppearance() {
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        if slotState.isInSplitView, slotState.tab != nil {
            let isDark = cardClipView.effectiveAppearance.bestMatch(from: [.darkAqua, .aqua]) == .darkAqua
            focusBorderLayer.borderWidth = slotState.isFocusedPane ? 1.5 : 0.75
            if slotState.isFocusedPane {
                let borderColor = isDark
                    ? NSColor.white.withAlphaComponent(0.22)
                    : NSColor.black.withAlphaComponent(0.16)
                focusBorderLayer.borderColor = borderColor.cgColor
            } else {
                let borderColor = isDark
                    ? NSColor.white.withAlphaComponent(0.08)
                    : NSColor.black.withAlphaComponent(0.07)
                focusBorderLayer.borderColor = borderColor.cgColor
            }
            focusBorderLayer.cornerRadius = currentCornerRadius
        } else {
            focusBorderLayer.borderWidth = 0
            focusBorderLayer.borderColor = nil
        }
        CATransaction.commit()
    }

    private func updateLinkPreview(text url: String?) {
        if let url, !url.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
            let webBounds = webViewportView.bounds
            let previewWidth = min(480, max(120, webBounds.width - 16))
            let previewFrame = NSRect(x: 8, y: 8, width: previewWidth, height: 34)
            if linkPreviewView.frame != previewFrame {
                linkPreviewView.frame = previewFrame
            }
        }
        linkPreviewView.update(text: url)
    }
}

// MARK: - Isolated Per-Pane SwiftUI Containers

private struct PaneURLBarContainerView: View {
    @ObservedObject var slotState: BrowserPaneSlotState

    var body: some View {
        if let tab = slotState.tab {
            ActivePaneURLBarContainer(tab: tab, slotState: slotState)
        }
    }
}

/// Observes `tab` and `slotState` strictly inside this pane's isolated URLBar `NSHostingView` so
/// unrelated `AppState` toggles (Launcher, Find, TabSwitcher) never invalidate `URLBar`.
private struct ActivePaneURLBarContainer: View {
    @Environment(\.windowServices) private var windowServices
    @ObservedObject var tab: Tab
    @ObservedObject var slotState: BrowserPaneSlotState

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            URLBar(
                paneState: slotState,
                onSidebarToggle: {
                    NotificationCenter.default.post(
                        name: .toggleSidebar,
                        object: nil
                    )
                }
            )
            .zIndex(1)

            if slotState.isURLBarEditing {
                Color.black.opacity(0.15)
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
                    .contentShape(Rectangle())
                    .onTapGesture {
                        DispatchQueue.main.async {
                            windowServices?.appState.editingURLBarTabID = nil
                            windowServices?.appState.isURLBarEditing = false
                        }
                    }
                    .transition(.opacity)
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
        .animation(.easeOut(duration: 0.18), value: slotState.isURLBarEditing)
    }
}

/// Unmounts `ActivePaneTransientOverlay` while hidden so routine `Tab` title/URL/color mutations
/// never re-evaluate an invisible SwiftUI tree.
private struct PaneTransientOverlayView: View {
    @ObservedObject var visibility: TransientOverlayVisibilityState
    @ObservedObject var slotState: BrowserPaneSlotState

    var body: some View {
        if visibility.isVisible, let tab = slotState.tab {
            ActivePaneTransientOverlay(tab: tab, passwordOverlayModel: tab.passwordOverlayModel)
        }
    }
}

private struct ActivePaneTransientOverlay: View {
    @Environment(\.theme) private var theme
    @EnvironmentObject private var appState: AppState
    @ObservedObject var tab: Tab
    @ObservedObject var passwordOverlayModel: TabPasswordOverlayState

    var body: some View {
        ZStack {
            if !tab.isWebViewReady || tab.browserPage == nil {
                ZStack {
                    Rectangle().fill(theme.background)
                    ProgressView().frame(width: 32, height: 32)
                }
                .frame(maxWidth: .infinity, maxHeight: .infinity)
            } else if tab.hasNavigationError, let error = tab.navigationError {
                StatusPageView(
                    error: error,
                    failedURL: tab.failedURL,
                    onRetry: { tab.retryNavigation() },
                    onGoBack: tab.canGoBack
                        ? {
                            tab.goBack()
                        } : nil,
                    onContinueAnyway: {
                        tab.continueToInsecureSite()
                    }
                )
                .id(tab.id)
            } else if let page = tab.browserPage {
                Color.clear
                    .allowsHitTesting(false)
                    .overlay(alignment: .topLeading) {
                        if let triggerState = passwordOverlayModel.passwordTriggerOverlayState {
                            PasswordAutofillTriggerView(overlay: triggerState, tab: tab)
                        }
                    }
                    .overlay(alignment: .topLeading) {
                        if let passwordOverlayState = passwordOverlayModel.passwordOverlayState {
                            PasswordAutofillOverlayView(overlay: passwordOverlayState, tab: tab)
                        }
                    }
                    .overlay(alignment: .topTrailing) {
                        if appState.showFinderIn == tab.id {
                            FindView(page: page)
                                .padding(.top, 16)
                                .padding(.trailing, 16)
                        }
                    }
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
    }
}
