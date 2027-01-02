import AppKit
import Combine
import QuartzCore
import SwiftUI
import WebKit

/// Pure AppKit pass-through `NSHostingView` used only for sparse overlays (such as the
/// Agent cursor) so mouse events and cursor rects fall straight through to `WKWebView`.
final class NonInteractiveHostingView<Content: View>: NSHostingView<Content> {
    override func hitTest(_ point: NSPoint) -> NSView? {
        nil
    }

    override func resetCursorRects() {
        // Never register cursor rects over WKWebView.
    }
}

/// AppKit modal scrim used above `WKWebView`. Must remain a real hit target even when
/// hosted inside `PassThroughHostingView` (unlike SwiftUI `Color.black.opacity`, whose
/// backing view is indistinguishable from a clear full-bleed filler).
///
/// Presence of any scrim under a `PassThroughHostingView` switches that host into
/// modal mode: all hits are claimed so dialog / launcher buttons stay clickable
/// (SwiftUI often hit-tests the full-bleed overlay ZStack instead of the button leaf).
final class OverlayScrimNSView: NSView {
    var onTap: (() -> Void)?
    var excludedFrame: CGRect = .zero

    override var isFlipped: Bool { true }

    override init(frame frameRect: NSRect) {
        super.init(frame: frameRect)
        wantsLayer = true
        layer?.backgroundColor = NSColor.black.withAlphaComponent(0.4).cgColor
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) {
        fatalError("init(coder:) has not been implemented")
    }

    func setDimOpacity(_ opacity: CGFloat) {
        layer?.backgroundColor = NSColor.black.withAlphaComponent(opacity).cgColor
    }

    override func viewDidMoveToWindow() {
        super.viewDidMoveToWindow()
        refreshPassThroughOverlayRegions(from: self)
    }

    override func viewDidMoveToSuperview() {
        super.viewDidMoveToSuperview()
        refreshPassThroughOverlayRegions(from: self)
    }

    override func hitTest(_ point: NSPoint) -> NSView? {
        let localPoint = convert(point, from: superview)
        guard bounds.contains(localPoint), !excludedFrame.contains(localPoint) else {
            return nil
        }
        return self
    }

    override func mouseDown(with event: NSEvent) {
        onTap?()
    }

    override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }
}

struct OverlayScrimRepresentable: NSViewRepresentable {
    var opacity: CGFloat = 0.4
    var excludedFrame: CGRect = .zero
    var onTap: (() -> Void)?

    func makeNSView(context: Context) -> OverlayScrimNSView {
        let view = OverlayScrimNSView(frame: .zero)
        view.setDimOpacity(opacity)
        view.excludedFrame = excludedFrame
        view.onTap = onTap
        return view
    }

    func updateNSView(_ nsView: OverlayScrimNSView, context: Context) {
        nsView.setDimOpacity(opacity)
        nsView.excludedFrame = excludedFrame
        nsView.onTap = onTap
    }
}

/// Transparent hit-region marker for pure-SwiftUI floating overlays (such as the
/// floating media player) hosted inside `PassThroughHostingView`. Its own `hitTest`
/// returns `nil` so `NSHostingView` keeps handling SwiftUI buttons and gestures.
final class InteractiveHitRegionNSView: NSView {
    override func hitTest(_ point: NSPoint) -> NSView? {
        nil
    }

    override func viewDidMoveToWindow() {
        super.viewDidMoveToWindow()
        refreshPassThroughOverlayRegions(from: self)
    }

    override func viewDidMoveToSuperview() {
        super.viewDidMoveToSuperview()
        refreshPassThroughOverlayRegions(from: self)
    }
}

struct InteractiveHitRegion: NSViewRepresentable {
    func makeNSView(context: Context) -> InteractiveHitRegionNSView {
        InteractiveHitRegionNSView(frame: .zero)
    }

    func updateNSView(_ nsView: InteractiveHitRegionNSView, context: Context) {}
}

/// Full-window SwiftUI overlay host. Clicks on real chrome are kept; only empty
/// full-window fillers pass through to the split view / `WKWebView` underneath.
///
/// Finder → page file drops are owned by window-level `FileDropOverlayView` (registered
/// types + top Z-order) — do not reintroduce pasteboard / mouse-button hitTest bypasses
/// here; those previously made sidebar and URL-bar buttons appear dead.
final class PassThroughHostingView<Content: View>: NSHostingView<Content> {
    /// True while an `OverlayScrimNSView` is installed under this host (dialog / launcher).
    /// Modal mode claims every hit so SwiftUI dialog buttons stay clickable.
    private var hasModalScrim = false
    /// The full-page navigation error replaces the web view, so its controls must not pass through.
    var capturesFullPageHits = false
    /// Weak refs to non-modal floating chrome regions (e.g. PiP card) rendered purely by SwiftUI.
    private var interactiveRegions: [WeakHitRegion] = []
    private var needsOverlayRegionsRefresh = true

    private struct WeakHitRegion {
        weak var view: InteractiveHitRegionNSView?
    }

    override var isHidden: Bool {
        didSet {
            if oldValue, !isHidden, needsOverlayRegionsRefresh {
                refreshOverlayRegions()
            }
        }
    }

    override func didAddSubview(_ subview: NSView) {
        super.didAddSubview(subview)
        needsOverlayRegionsRefresh = true
    }

    override func willRemoveSubview(_ subview: NSView) {
        super.willRemoveSubview(subview)
        needsOverlayRegionsRefresh = true
    }

    override func viewDidMoveToWindow() {
        super.viewDidMoveToWindow()
        if !registeredDraggedTypes.isEmpty {
            unregisterDraggedTypes()
        }
        if !isHidden {
            refreshOverlayRegions()
        } else {
            needsOverlayRegionsRefresh = true
        }
    }

    override func layout() {
        super.layout()
        if !registeredDraggedTypes.isEmpty {
            unregisterDraggedTypes()
        }
        if !isHidden, needsOverlayRegionsRefresh {
            refreshOverlayRegions()
        }
    }

    override func registerForDraggedTypes(_ newTypes: [NSPasteboard.PasteboardType]) {
        // Allow non-file types (sidebar tab `.onDrop`, etc.). File drops stay with
        // FileDropOverlayView so this host never competes for Finder → page drops.
        let fileTypes: Set<NSPasteboard.PasteboardType> = [
            .fileURL,
            NSPasteboard.PasteboardType("public.file-url"),
            NSPasteboard.PasteboardType("NSFilenamesPboardType"),
            NSPasteboard.PasteboardType("com.apple.pasteboard.promised-file-url"),
            NSPasteboard.PasteboardType("com.apple.pasteboard.promised-file-content-type"),
            NSPasteboard.PasteboardType("com.apple.NSFilePromiseItemMetaData"),
            NSPasteboard.PasteboardType("com.apple.pasteboard.promised-file-name"),
        ]
        let allowed = newTypes.filter { !fileTypes.contains($0) }
        if !allowed.isEmpty {
            super.registerForDraggedTypes(allowed)
        }
    }

    override func hitTest(_ point: NSPoint) -> NSView? {
        if hasModalScrim || capturesFullPageHits {
            return super.hitTest(point)
        }
        guard let hit = super.hitTest(point) else {
            return nil
        }
        if hit === self {
            let localPoint = convert(point, from: superview)
            return containsInteractiveHitRegion(at: localPoint) ? self : nil
        }
        // Default: keep the hit (buttons / sidebar / toasts). Only reject clear
        // full-window empty fillers so the page underneath remains reachable.
        return isEmptyFullWindowFiller(hit) ? nil : hit
    }

    fileprivate func refreshOverlayRegions() {
        if isHidden {
            needsOverlayRegionsRefresh = true
            return
        }
        needsOverlayRegionsRefresh = false
        var foundScrim = false
        var regions: [WeakHitRegion] = []
        var stack: [NSView] = subviews
        while let view = stack.popLast() {
            if view is OverlayScrimNSView {
                foundScrim = true
            } else if let region = view as? InteractiveHitRegionNSView {
                regions.append(WeakHitRegion(view: region))
            }
            stack.append(contentsOf: view.subviews)
        }
        hasModalScrim = foundScrim
        interactiveRegions = regions
    }

    private func containsInteractiveHitRegion(at localPoint: NSPoint) -> Bool {
        for entry in interactiveRegions {
            guard let region = entry.view,
                  region.window != nil,
                  !region.isHiddenOrHasHiddenAncestor
            else {
                continue
            }
            let frameInSelf = region.convert(region.bounds, to: self)
            if frameInSelf.contains(localPoint) {
                return true
            }
        }
        return false
    }

    /// True only when the entire hit chain is an empty full-window filler.
    /// Compact chrome (floating sidebar, toast, URL controls) always returns false.
    private func isEmptyFullWindowFiller(_ hit: NSView) -> Bool {
        var current: NSView? = hit
        while let view = current, view !== self {
            if view is OverlayScrimNSView || view is NSControl || view is NSTextView {
                return false
            }
            let className = NSStringFromClass(type(of: view))
            if className.contains("ClickNSView")
                || className.contains("NSButton")
                || className.contains("TextField")
                || className.contains("ScrollView")
                || className.contains("CollectionView")
                || className.contains("TableView")
                || className.contains("ListCore")
                || className.contains("Button")
            {
                return false
            }
            if !view.gestureRecognizers.isEmpty {
                return false
            }
            if hasVisibleFill(view) {
                return false
            }
            let frame = view.convert(view.bounds, to: self)
            // Sidebar panels are often full-height but far from full-width — keep them.
            let nearlyFullWidth = frame.width >= bounds.width * 0.9
            let nearlyFullHeight = frame.height >= bounds.height * 0.9
            if !(nearlyFullWidth && nearlyFullHeight) {
                return false
            }
            current = view.superview
        }
        return true
    }

    private func hasVisibleFill(_ view: NSView) -> Bool {
        if view.alphaValue < 0.05 { return false }
        if view is NSVisualEffectView { return true }
        guard let cgColor = view.layer?.backgroundColor,
              let nsColor = NSColor(cgColor: cgColor)
        else {
            return false
        }
        return nsColor.alphaComponent >= 0.05
    }
}

/// Type-erased hook so `OverlayScrimNSView` and `InteractiveHitRegionNSView` can
/// refresh any enclosing `PassThroughHostingView`.
private protocol PassThroughHostingViewOverlayMarking: AnyObject {
    func refreshOverlayRegions()
}

extension PassThroughHostingView: PassThroughHostingViewOverlayMarking {}

private func refreshPassThroughOverlayRegions(from view: NSView) {
    var current: NSView? = view
    while let node = current {
        if let host = node as? PassThroughHostingViewOverlayMarking {
            host.refreshOverlayRegions()
            return
        }
        current = node.superview
    }
}

/// Pure AppKit browser content pane.
///
/// Hosts `WKWebView` directly inside `BrowserPaneSlot` / `BrowserPageHostView` (an `NSView`
/// hierarchy with no SwiftUI `NSHostingView` ancestor or full-screen overlay during normal web
/// browsing). In single-tab mode only Slot 0 is created (zero overhead); entering Split View
/// lazily creates Slot 1 separated by a 6pt translucent `SplitDividerNSView`.
@MainActor
final class BrowserContentPaneViewController: NSViewController {
    private let services: WindowServicesHost
    private weak var hostWindow: NSWindow?

    private var paneSlots: [BrowserPaneSlot] = []
    private var dividerViews: [SplitDividerNSView] = []
    private var homeHostingView: NSHostingView<AnyView>!

    private var primarySlot: BrowserPaneSlot {
        paneSlots[0]
    }

    var cardClipView: NSView {
        primarySlot.cardClipView
    }

    var hasSecondarySlotInstantiated: Bool {
        paneSlots.count > 1
    }

    private let cornerRadiusBox = BrowserContentCornerRadiusBox()
    private let homeVisibility = HomeOverlayVisibilityState()
    private let splitGap: CGFloat = 6
    private var cancellables: Set<AnyCancellable> = []
    private var mouseEventMonitor: Any?
    private(set) var currentCornerRadius: CGFloat = 0
    private var lastChromeLayoutState: (isFullscreen: Bool, isSidebarHidden: Bool, sidebarPosition: SidebarPosition, isToolbarHidden: Bool)?
    private var liveDragBranchRatio: (branchID: UUID, ratio: CGFloat)?
    private var lastDividerSubtreeBounds: [UUID: CGRect] = [:]

    var onCardGeometryDidChange: (() -> Void)?
    var onTransientOverlayVisibilityDidChange: (() -> Void)?
    var onActivePageDidSync: (() -> Void)?

    struct SplitLayoutGeometry: Equatable {
        let firstCardFrame: CGRect
        let secondCardFrame: CGRect
        let dividerFrame: CGRect
    }

    struct SplitPanePlacement: Equatable {
        let tabID: UUID
        let frame: CGRect
        let isTopLeadingCorner: Bool
        let isTopTrailingCorner: Bool
    }

    struct SplitDividerPlacement: Equatable {
        let branchID: UUID
        let axis: SplitViewAxis
        let frame: CGRect
        let subtreeBounds: CGRect
        let ratio: CGFloat
        let minFirstSpan: CGFloat
        let minSecondSpan: CGFloat
        let isTwoLeafBranch: Bool
    }

    struct SplitTreeLayoutGeometry: Equatable {
        let panes: [SplitPanePlacement]
        let dividers: [SplitDividerPlacement]
    }

    static func computeTreeLayout(
        root: SplitNode,
        containerFrame: CGRect,
        gap: CGFloat = 6,
        liveDragOverride: (branchID: UUID, ratio: CGFloat)? = nil
    ) -> SplitTreeLayoutGeometry {
        var panes: [SplitPanePlacement] = []
        var dividers: [SplitDividerPlacement] = []

        func walk(_ node: SplitNode, in rect: CGRect) {
            switch node {
            case let .leaf(tabID):
                let isTopLeading = abs(rect.minX - containerFrame.minX) <= 1.0
                    && abs(rect.maxY - containerFrame.maxY) <= 1.0
                let isTopTrailing = abs(rect.maxX - containerFrame.maxX) <= 1.0
                    && abs(rect.maxY - containerFrame.maxY) <= 1.0
                panes.append(
                    SplitPanePlacement(
                        tabID: tabID,
                        frame: rect,
                        isTopLeadingCorner: isTopLeading,
                        isTopTrailingCorner: isTopTrailing
                    )
                )
            case let .branch(id, axis, storedRatio, first, second):
                let effectiveRatio = (liveDragOverride?.branchID == id) ? (liveDragOverride?.ratio ?? storedRatio) : storedRatio
                let firstCount = max(1, first.maxSpanCount(along: axis))
                let secondCount = max(1, second.maxSpanCount(along: axis))
                let totalCount = firstCount + secondCount
                let isTwoLeaf = (first.paneCount == 1 && second.paneCount == 1)
                let baseLower = isTwoLeaf ? SplitViewGroup.minPrimaryRatio : SplitNode.minBranchRatio
                let baseUpper = isTwoLeaf ? SplitViewGroup.maxPrimaryRatio : SplitNode.maxBranchRatio
                let idealMinPerPane: CGFloat = (axis == .horizontal) ? 260 : 200

                switch axis {
                case .horizontal:
                    let usable = max(0, rect.width - gap)
                    let perPaneMin = min(idealMinPerPane, (usable / CGFloat(totalCount)) * 0.6)
                    let minFirstSpan = perPaneMin * CGFloat(firstCount)
                    let minSecondSpan = perPaneMin * CGFloat(secondCount)
                    let clampedRatio = clampBranchRatio(
                        effectiveRatio,
                        usable: usable,
                        minFirstSpan: minFirstSpan,
                        minSecondSpan: minSecondSpan,
                        baseLower: baseLower,
                        baseUpper: baseUpper,
                        fallbackRatio: CGFloat(firstCount) / CGFloat(totalCount)
                    )
                    let firstW = floor(usable * clampedRatio)
                    let secondW = max(0, usable - firstW)
                    let firstRect = CGRect(x: rect.minX, y: rect.minY, width: firstW, height: rect.height)
                    let dividerRect = CGRect(x: firstRect.maxX, y: rect.minY, width: gap, height: rect.height)
                    let secondRect = CGRect(x: dividerRect.maxX, y: rect.minY, width: secondW, height: rect.height)
                    dividers.append(
                        SplitDividerPlacement(
                            branchID: id,
                            axis: .horizontal,
                            frame: dividerRect,
                            subtreeBounds: rect,
                            ratio: clampedRatio,
                            minFirstSpan: minFirstSpan,
                            minSecondSpan: minSecondSpan,
                            isTwoLeafBranch: isTwoLeaf
                        )
                    )
                    walk(first, in: firstRect)
                    walk(second, in: secondRect)

                case .vertical:
                    let usable = max(0, rect.height - gap)
                    let perPaneMin = min(idealMinPerPane, (usable / CGFloat(totalCount)) * 0.6)
                    let minFirstSpan = perPaneMin * CGFloat(firstCount)
                    let minSecondSpan = perPaneMin * CGFloat(secondCount)
                    let clampedRatio = clampBranchRatio(
                        effectiveRatio,
                        usable: usable,
                        minFirstSpan: minFirstSpan,
                        minSecondSpan: minSecondSpan,
                        baseLower: baseLower,
                        baseUpper: baseUpper,
                        fallbackRatio: CGFloat(firstCount) / CGFloat(totalCount)
                    )
                    let firstH = floor(usable * clampedRatio)
                    let secondH = max(0, usable - firstH)
                    // Unflipped AppKit coordinates: first subtree sits at top (higher Y), second at bottom.
                    let secondRect = CGRect(x: rect.minX, y: rect.minY, width: rect.width, height: secondH)
                    let dividerRect = CGRect(x: rect.minX, y: secondRect.maxY, width: rect.width, height: gap)
                    let firstRect = CGRect(x: rect.minX, y: dividerRect.maxY, width: rect.width, height: firstH)
                    dividers.append(
                        SplitDividerPlacement(
                            branchID: id,
                            axis: .vertical,
                            frame: dividerRect,
                            subtreeBounds: rect,
                            ratio: clampedRatio,
                            minFirstSpan: minFirstSpan,
                            minSecondSpan: minSecondSpan,
                            isTwoLeafBranch: isTwoLeaf
                        )
                    )
                    walk(first, in: firstRect)
                    walk(second, in: secondRect)
                }
            }
        }

        walk(root, in: containerFrame)
        return SplitTreeLayoutGeometry(panes: panes, dividers: dividers)
    }

    private static func clampBranchRatio(
        _ raw: CGFloat,
        usable: CGFloat,
        minFirstSpan: CGFloat,
        minSecondSpan: CGFloat,
        baseLower: CGFloat,
        baseUpper: CGFloat,
        fallbackRatio: CGFloat
    ) -> CGFloat {
        let safe = raw.isFinite ? raw : fallbackRatio
        guard usable > 0 else { return min(max(safe, baseLower), baseUpper) }
        let lowerByPx = minFirstSpan / usable
        let upperByPx = 1.0 - (minSecondSpan / usable)
        if lowerByPx <= upperByPx {
            let lower = max(baseLower, min(lowerByPx, upperByPx))
            let upper = min(baseUpper, max(upperByPx, lower))
            return min(max(safe, lower), upper)
        }
        return fallbackRatio
    }

    static func computeSplitLayout(
        containerFrame: CGRect,
        axis: SplitViewAxis,
        primaryRatio: CGFloat,
        gap: CGFloat = 6
    ) -> SplitLayoutGeometry {
        let firstID = UUID()
        let secondID = UUID()
        let root: SplitNode = .branch(
            id: UUID(),
            axis: axis,
            ratio: SplitNode.clampRatio(primaryRatio, isTwoLeafBranch: true),
            first: .leaf(tabID: firstID),
            second: .leaf(tabID: secondID)
        )
        let tree = computeTreeLayout(root: root, containerFrame: containerFrame, gap: gap)
        let firstFrame = tree.panes.first(where: { $0.tabID == firstID })?.frame ?? .zero
        let secondFrame = tree.panes.first(where: { $0.tabID == secondID })?.frame ?? .zero
        let dividerFrame = tree.dividers.first?.frame ?? .zero
        return SplitLayoutGeometry(
            firstCardFrame: firstFrame,
            secondCardFrame: secondFrame,
            dividerFrame: dividerFrame
        )
    }

    init(services: WindowServicesHost) {
        self.services = services
        super.init(nibName: nil, bundle: nil)
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) {
        fatalError("init(coder:) has not been implemented")
    }

    deinit {
        if let monitor = mouseEventMonitor {
            NSEvent.removeMonitor(monitor)
        }
    }

    override func loadView() {
        let root = ContentPaneRootView()
        root.onLayout = { [weak self] in
            self?.layoutSubviews()
        }
        root.onAppearanceChange = { [weak self] in
            self?.applyAppearanceColors()
        }
        self.view = root
    }

    override func viewDidLoad() {
        super.viewDidLoad()
        setupHierarchy()
        bindState()
        startMouseEventMonitoring()
        syncAll()
    }

    func updateHostWindow(_ window: NSWindow?) {
        guard hostWindow !== window else { return }
        hostWindow = window
        // `WindowHostBox` propagates window attachment into all hosted SwiftUI views in place,
        // avoiding tearing down and rebuilding NSHostingView graphs on every window launch.
    }

    func teardownOnWindowClose() {
        cancellables.removeAll()
        if let monitor = mouseEventMonitor {
            NSEvent.removeMonitor(monitor)
            mouseEventMonitor = nil
        }
        hostWindow = nil
        homeVisibility.isVisible = false
        homeHostingView?.rootView = AnyView(EmptyView())
        homeHostingView?.layoutSubtreeIfNeeded()
        homeHostingView?.removeFromSuperview()
        for slot in paneSlots {
            slot.teardownOnWindowClose()
        }
        paneSlots.removeAll()
        for divider in dividerViews {
            divider.removeFromSuperview()
        }
        dividerViews.removeAll()
    }

    func contentCardsContainerFrameInSelf() -> CGRect {
        computeFullCardFrame(in: view.bounds)
    }

    func visibleCardFramesInSelf() -> [CGRect] {
        guard services.tabManager.activeTab != nil else {
            return [computeFullCardFrame(in: view.bounds)]
        }
        var frames: [CGRect] = []
        for slot in paneSlots where !slot.cardClipView.isHidden {
            let f = slot.cardClipView.frame
            if f.width > 0, f.height > 0 {
                frames.append(f)
            }
        }
        return frames.isEmpty ? [computeFullCardFrame(in: view.bounds)] : frames
    }

    func visiblePaneFramesInSelf() -> [(tabID: UUID, frame: CGRect)] {
        guard services.tabManager.activeTab != nil else { return [] }
        var result: [(tabID: UUID, frame: CGRect)] = []
        for slot in paneSlots where !slot.cardClipView.isHidden {
            let f = slot.cardClipView.frame
            if let tabID = slot.slotState.tab?.id, f.width > 0, f.height > 0 {
                result.append((tabID: tabID, frame: f))
            }
        }
        return result
    }

    func visibleWebViews() -> [WKWebView] {
        var result: [WKWebView] = []
        for slot in activeSlots {
            if !slot.cardClipView.isHidden,
               let webView = slot.slotState.tab?.browserPage?.contentView as? WKWebView
            {
                result.append(webView)
            }
        }
        return result
    }

    private var activeSlots: [BrowserPaneSlot] {
        paneSlots
    }

    private func ensureSlot(at index: Int) -> BrowserPaneSlot {
        while paneSlots.count <= index {
            let slot = makePaneSlot()
            let isDark = view.effectiveAppearance.bestMatch(from: [.darkAqua, .aqua]) == .darkAqua
            slot.applyAppearanceColors(isDark: isDark)
            slot.updateCorners(
                radius: currentCornerRadius,
                roundTopCorners: services.toolbarManager.isToolbarHidden
            )
            slot.slotState.isFullscreen = services.appState.isFullscreen
            if let firstDivider = dividerViews.first {
                view.addSubview(slot.cardClipView, positioned: .below, relativeTo: firstDivider)
            } else {
                view.addSubview(slot.cardClipView)
            }
            paneSlots.append(slot)
        }
        return paneSlots[index]
    }

    private func ensureDividerView(at index: Int) -> SplitDividerNSView {
        while dividerViews.count <= index {
            let divider = SplitDividerNSView(frame: .zero)
            divider.isHidden = true
            view.addSubview(divider)
            dividerViews.append(divider)
        }
        return dividerViews[index]
    }

    private func makePaneSlot() -> BrowserPaneSlot {
        let slot = BrowserPaneSlot(
            services: services,
            hostWindow: hostWindow,
            cornerRadius: currentCornerRadius
        )
        if let currentCornerTint {
            slot.applyCornerTint(currentCornerTint)
        }
        slot.onTransientOverlayVisibilityDidChange = { [weak self] in
            self?.onTransientOverlayVisibilityDidChange?()
        }
        slot.onNeedsRelayout = { [weak self] in
            self?.layoutSubviews()
        }
        return slot
    }

    // MARK: - View Hierarchy

    private func setupHierarchy() {
        let initialSlot = makePaneSlot()
        paneSlots = [initialSlot]

        homeHostingView = NSHostingView(rootView: buildHomeRoot())
        homeHostingView.safeAreaRegions = []
        homeHostingView.sizingOptions = []
        homeHostingView.wantsLayer = true
        homeHostingView.layer?.backgroundColor = NSColor.clear.cgColor

        view.addSubview(homeHostingView)
        view.addSubview(initialSlot.cardClipView)

        applyAppearanceColors()
    }

    private func buildHomeRoot() -> AnyView {
        services.wrapWithEnvironment(
            GatedHomeOverlayView(
                visibility: homeVisibility,
                cornerRadiusBox: cornerRadiusBox
            ),
            window: hostWindow,
            cornerRadius: currentCornerRadius
        )
    }

    // MARK: - Combine Bindings

    private func bindState() {
        services.tabManager.$activeTab
            .receive(on: DispatchQueue.main)
            .sink { [weak self] _ in
                self?.syncVisiblePanes()
            }
            .store(in: &cancellables)

        services.tabManager.$splitLayoutVersion
            .dropFirst()
            .receive(on: DispatchQueue.main)
            .sink { [weak self] _ in
                self?.syncVisiblePanes()
            }
            .store(in: &cancellables)

        services.appState.$isURLBarEditing
            .removeDuplicates()
            .receive(on: DispatchQueue.main)
            .sink { [weak self] _ in
                self?.syncSlotEditingStates()
                self?.layoutSubviews()
            }
            .store(in: &cancellables)

        services.appState.$editingURLBarTabID
            .removeDuplicates()
            .receive(on: DispatchQueue.main)
            .sink { [weak self] _ in
                self?.syncSlotEditingStates()
                self?.layoutSubviews()
            }
            .store(in: &cancellables)

        services.appState.$showLauncher
            .removeDuplicates()
            .receive(on: DispatchQueue.main)
            .sink { [weak self] showing in
                guard let self, showing, self.services.appState.isURLBarEditing else { return }
                self.services.appState.editingURLBarTabID = nil
                self.services.appState.isURLBarEditing = false
            }
            .store(in: &cancellables)

        services.appState.$showFinderIn
            .removeDuplicates()
            .receive(on: DispatchQueue.main)
            .sink { [weak self] _ in
                guard let self else { return }
                for slot in self.activeSlots {
                    slot.syncTransientOverlayVisibility()
                }
            }
            .store(in: &cancellables)

        services.appState.$isFullscreen
            .removeDuplicates()
            .receive(on: DispatchQueue.main)
            .sink { [weak self] _ in
                self?.syncChromeLayoutAndCorners()
            }
            .store(in: &cancellables)

        services.toolbarManager.objectWillChange
            .receive(on: DispatchQueue.main)
            .sink { [weak self] _ in
                self?.syncChromeLayoutAndCorners()
            }
            .store(in: &cancellables)

        services.sidebarManager.objectWillChange
            .receive(on: DispatchQueue.main)
            .sink { [weak self] _ in
                self?.syncChromeLayoutAndCorners()
            }
            .store(in: &cancellables)

        AgentActivityTracker.shared.$activeTabIDs
            .receive(on: DispatchQueue.main)
            .sink { [weak self] _ in
                guard let self else { return }
                for slot in self.activeSlots {
                    slot.syncAgentVisualOverlays(hostWindow: self.hostWindow)
                }
            }
            .store(in: &cancellables)

        Publishers.CombineLatest(
            SettingsStore.shared.$agentInterfaceEnabled.removeDuplicates(),
            SettingsStore.shared.$agentEdgeGlowEnabled.removeDuplicates()
        )
        .receive(on: DispatchQueue.main)
        .sink { [weak self] _, _ in
            guard let self else { return }
            for slot in self.activeSlots {
                slot.syncAgentVisualOverlays(hostWindow: self.hostWindow)
            }
        }
        .store(in: &cancellables)
    }

    // MARK: - Synchronization

    private func syncAll() {
        syncVisiblePanes()
        syncChromeLayoutAndCorners()
    }

    private func syncVisiblePanes() {
        let activeTab = services.tabManager.activeTab
        let hasActiveTab = activeTab != nil
        let shouldShowHome = !hasActiveTab

        if homeVisibility.isVisible != shouldShowHome {
            homeVisibility.isVisible = shouldShowHome
        }
        let fullCardFrame = computeFullCardFrame(in: view.bounds)
        if shouldShowHome, homeHostingView.frame != fullCardFrame {
            homeHostingView.frame = fullCardFrame
        }
        homeHostingView.isHidden = hasActiveTab

        guard let activeTab else {
            for (idx, slot) in paneSlots.enumerated() {
                slot.cardClipView.isHidden = true
                slot.bind(
                    tab: nil,
                    isFocusedPane: idx == 0,
                    isInSplitView: false,
                    paneIndex: idx,
                    splitAxis: .horizontal,
                    isLeadingEdgePane: idx == 0,
                    isTrailingEdgePane: idx == 0,
                    isTopLeadingCornerPane: idx == 0,
                    isTopTrailingCornerPane: idx == 0,
                    hostWindow: hostWindow
                )
            }
            for divider in dividerViews {
                divider.isHidden = true
            }
            liveDragBranchRatio = nil
            lastDividerSubtreeBounds.removeAll(keepingCapacity: true)
            onCardGeometryDidChange?()
            onActivePageDidSync?()
            return
        }

        let visibleTabs = services.tabManager.visibleTabs
        let splitGroup = services.tabManager.activeSplitGroup
        let isSplit = (splitGroup != nil && visibleTabs.count >= 2)

        if isSplit, let splitGroup {
            if let live = liveDragBranchRatio, !splitGroup.root.containsBranch(live.branchID) {
                liveDragBranchRatio = nil
            }
            let treeGeometry = Self.computeTreeLayout(
                root: splitGroup.root,
                containerFrame: fullCardFrame.width > 0 ? fullCardFrame : CGRect(x: 0, y: 0, width: 1000, height: 700),
                gap: splitGap,
                liveDragOverride: liveDragBranchRatio
            )
            let placementByTabID = Dictionary(uniqueKeysWithValues: treeGeometry.panes.map { ($0.tabID, $0) })

            for (idx, tab) in visibleTabs.enumerated() {
                let slot = ensureSlot(at: idx)
                let placement = placementByTabID[tab.id]
                let isTopLeading = placement?.isTopLeadingCorner ?? (idx == 0)
                let isTopTrailing = placement?.isTopTrailingCorner ?? (idx == visibleTabs.count - 1)
                slot.cardClipView.isHidden = false
                slot.bind(
                    tab: tab,
                    isFocusedPane: tab.id == activeTab.id,
                    isInSplitView: true,
                    paneIndex: idx,
                    splitAxis: splitGroup.axis,
                    isLeadingEdgePane: isTopLeading,
                    isTrailingEdgePane: isTopTrailing,
                    isTopLeadingCornerPane: isTopLeading,
                    isTopTrailingCornerPane: isTopTrailing,
                    hostWindow: hostWindow
                )
            }

            if paneSlots.count > visibleTabs.count {
                for idx in visibleTabs.count..<paneSlots.count {
                    let unusedSlot = paneSlots[idx]
                    unusedSlot.cardClipView.isHidden = true
                    unusedSlot.bind(
                        tab: nil,
                        isFocusedPane: false,
                        isInSplitView: false,
                        paneIndex: idx,
                        splitAxis: .horizontal,
                        isLeadingEdgePane: false,
                        isTrailingEdgePane: false,
                        isTopLeadingCornerPane: false,
                        isTopTrailingCornerPane: false,
                        hostWindow: hostWindow
                    )
                }
            }
        } else {
            primarySlot.cardClipView.isHidden = false
            primarySlot.bind(
                tab: activeTab,
                isFocusedPane: true,
                isInSplitView: false,
                paneIndex: 0,
                splitAxis: .horizontal,
                isLeadingEdgePane: true,
                isTrailingEdgePane: true,
                isTopLeadingCornerPane: true,
                isTopTrailingCornerPane: true,
                hostWindow: hostWindow
            )

            if paneSlots.count > 1 {
                for idx in 1..<paneSlots.count {
                    let unusedSlot = paneSlots[idx]
                    unusedSlot.cardClipView.isHidden = true
                    unusedSlot.bind(
                        tab: nil,
                        isFocusedPane: false,
                        isInSplitView: false,
                        paneIndex: idx,
                        splitAxis: .horizontal,
                        isLeadingEdgePane: false,
                        isTrailingEdgePane: false,
                        isTopLeadingCornerPane: false,
                        isTopTrailingCornerPane: false,
                        hostWindow: hostWindow
                    )
                }
            }
            for divider in dividerViews {
                divider.isHidden = true
            }
            liveDragBranchRatio = nil
            lastDividerSubtreeBounds.removeAll(keepingCapacity: true)
        }

        syncSlotEditingStates()
        layoutSubviews()
        onCardGeometryDidChange?()
        onActivePageDidSync?()
    }

    private func syncSlotEditingStates() {
        let isEditing = services.appState.isURLBarEditing
        let editingTabID = services.appState.editingURLBarTabID
        for slot in activeSlots {
            let paneEditing: Bool
            if !isEditing || slot.slotState.tab == nil {
                paneEditing = false
            } else if let editingTabID {
                paneEditing = (editingTabID == slot.slotState.tab?.id)
            } else {
                paneEditing = slot.slotState.isFocusedPane
            }
            if slot.slotState.isURLBarEditing != paneEditing {
                slot.slotState.isURLBarEditing = paneEditing
            }
        }
    }

    private func syncChromeLayoutAndCorners() {
        let state = (
            isFullscreen: services.appState.isFullscreen,
            isSidebarHidden: services.sidebarManager.isSidebarHidden,
            sidebarPosition: services.sidebarManager.sidebarPosition,
            isToolbarHidden: services.toolbarManager.isToolbarHidden
        )
        if let last = lastChromeLayoutState, last == state {
            return
        }
        lastChromeLayoutState = state

        let isCompleteFullscreen = state.isFullscreen && state.isSidebarHidden
        let baseCornerRadius: CGFloat = if #available(macOS 26, *) { 13 } else { 6 }
        let radius: CGFloat = isCompleteFullscreen ? 0 : baseCornerRadius

        if currentCornerRadius != radius {
            currentCornerRadius = radius
            cornerRadiusBox.radius = radius
        }

        let roundTopCorners = state.isToolbarHidden
        for slot in activeSlots {
            if slot.slotState.isFullscreen != state.isFullscreen {
                slot.slotState.isFullscreen = state.isFullscreen
            }
            slot.updateCorners(radius: radius, roundTopCorners: roundTopCorners)
            slot.syncURLBarVisibility()
        }

        if let homeLayer = homeHostingView.layer {
            let shouldMask = radius > 0
            if homeLayer.cornerRadius != radius || homeLayer.masksToBounds != shouldMask {
                CATransaction.begin()
                CATransaction.setDisableActions(true)
                homeLayer.cornerRadius = radius
                homeLayer.cornerCurve = .continuous
                homeLayer.masksToBounds = shouldMask
                CATransaction.commit()
            }
        }

        layoutSubviews()
        onCardGeometryDidChange?()
    }

    // MARK: - Layout & Appearance

    private func applyAppearanceColors() {
        let isDark = view.effectiveAppearance.bestMatch(from: [.darkAqua, .aqua]) == .darkAqua
        for slot in activeSlots {
            slot.applyAppearanceColors(isDark: isDark)
        }
    }

    private var currentCornerTint: NSColor?

    func applyCornerTint(_ tint: NSColor) {
        currentCornerTint = tint
        for slot in activeSlots {
            slot.applyCornerTint(tint)
        }
    }

    private func computeFullCardFrame(in bounds: CGRect) -> CGRect {
        let isCompleteFullscreen = services.appState.isFullscreen && services.sidebarManager.isSidebarHidden
        let sidebar = services.sidebarManager
        let topPad: CGFloat = isCompleteFullscreen ? 0 : 6
        let bottomPad: CGFloat = isCompleteFullscreen ? 0 : 6
        let leadingPad: CGFloat = isCompleteFullscreen
            ? 0
            : ((sidebar.sidebarPosition != .primary || sidebar.isSidebarHidden) ? 6 : 0)
        let trailingPad: CGFloat = isCompleteFullscreen
            ? 0
            : ((sidebar.sidebarPosition != .secondary || sidebar.isSidebarHidden) ? 6 : 0)

        return NSRect(
            x: leadingPad,
            y: bottomPad,
            width: max(0, bounds.width - leadingPad - trailingPad),
            height: max(0, bounds.height - topPad - bottomPad)
        )
    }

    private func layoutSubviews() {
        let bounds = view.bounds
        guard bounds.width > 0, bounds.height > 0 else { return }

        let fullCardFrame = computeFullCardFrame(in: bounds)
        var cardGeometryChanged = false

        if !homeHostingView.isHidden, homeHostingView.frame != fullCardFrame {
            homeHostingView.frame = fullCardFrame
            cardGeometryChanged = true
        }

        if let splitGroup = services.tabManager.activeSplitGroup,
           services.tabManager.visibleTabs.count >= 2
        {
            let treeGeometry = Self.computeTreeLayout(
                root: splitGroup.root,
                containerFrame: fullCardFrame,
                gap: splitGap,
                liveDragOverride: liveDragBranchRatio
            )
            let placementByTabID = Dictionary(uniqueKeysWithValues: treeGeometry.panes.map { ($0.tabID, $0) })

            for slot in paneSlots where !slot.cardClipView.isHidden {
                guard let tabID = slot.slotState.tab?.id,
                      let placement = placementByTabID[tabID]
                else { continue }
                if slot.cardClipView.frame != placement.frame {
                    cardGeometryChanged = true
                }
                if slot.slotState.isTopLeadingCornerPane != placement.isTopLeadingCorner {
                    slot.slotState.isTopLeadingCornerPane = placement.isTopLeadingCorner
                    slot.slotState.isLeadingEdgePane = placement.isTopLeadingCorner
                }
                if slot.slotState.isTopTrailingCornerPane != placement.isTopTrailingCorner {
                    slot.slotState.isTopTrailingCornerPane = placement.isTopTrailingCorner
                    slot.slotState.isTrailingEdgePane = placement.isTopTrailingCorner
                }
                slot.layout(cardFrame: placement.frame)
            }

            lastDividerSubtreeBounds.removeAll(keepingCapacity: true)
            for (idx, dividerPlacement) in treeGeometry.dividers.enumerated() {
                let divider = ensureDividerView(at: idx)
                let branchID = dividerPlacement.branchID
                lastDividerSubtreeBounds[branchID] = dividerPlacement.subtreeBounds

                divider.branchID = branchID
                divider.axis = dividerPlacement.axis
                divider.minFirstSpan = dividerPlacement.minFirstSpan
                divider.minSecondSpan = dividerPlacement.minSecondSpan
                divider.isTwoLeafBranch = dividerPlacement.isTwoLeafBranch
                divider.containerFrameProvider = { [weak self] in
                    guard let self else { return .zero }
                    return self.lastDividerSubtreeBounds[branchID] ?? self.computeFullCardFrame(in: self.view.bounds)
                }
                divider.currentRatioProvider = { [weak self] in
                    guard let self else { return 0.5 }
                    if self.liveDragBranchRatio?.branchID == branchID {
                        return self.liveDragBranchRatio?.ratio ?? 0.5
                    }
                    return self.services.tabManager.activeSplitGroup?.root.branchRatio(for: branchID) ?? 0.5
                }
                divider.onRatioChange = { [weak self] ratio, isFinal in
                    guard let self else { return }
                    self.liveDragBranchRatio = isFinal ? nil : (branchID, ratio)
                    self.services.tabManager.updateActiveSplitBranchRatio(ratio, branchID: branchID, persist: isFinal)
                    self.layoutSubviews()
                    self.onCardGeometryDidChange?()
                }
                divider.onDoubleClickReset = { [weak self] in
                    guard let self else { return }
                    self.liveDragBranchRatio = nil
                    self.services.tabManager.equalizeActiveSplitBranch(branchID)
                }
                if divider.frame != dividerPlacement.frame {
                    divider.frame = dividerPlacement.frame
                }
                if divider.isHidden {
                    divider.isHidden = false
                }
            }

            if dividerViews.count > treeGeometry.dividers.count {
                for idx in treeGeometry.dividers.count..<dividerViews.count {
                    dividerViews[idx].isHidden = true
                }
            }
        } else {
            if primarySlot.cardClipView.frame != fullCardFrame {
                cardGeometryChanged = true
            }
            primarySlot.layout(cardFrame: fullCardFrame)
            for divider in dividerViews where !divider.isHidden {
                divider.isHidden = true
            }
        }

        if cardGeometryChanged {
            onCardGeometryDidChange?()
        }
    }

    // MARK: - Mouse Event Monitoring (Pane Focus, Middle-Click, Back/Forward, Agent Idle Dismiss)

    private func startMouseEventMonitoring() {
        mouseEventMonitor = NSEvent.addLocalMonitorForEvents(matching: [.otherMouseDown, .leftMouseDown]) { [weak self] event in
            guard let self else { return event }
            return MainActor.assumeIsolated {
                self.handleMouseEvent(event)
            }
        }
    }

    private func handleMouseEvent(_ event: NSEvent) -> NSEvent? {
        if event.type == .leftMouseDown {
            // Clicking inside an unfocused split pane immediately focuses it without swallowing the click.
            if let hitSlot = visiblePaneSlot(containingWindowEvent: event),
               let slotTab = hitSlot.slotState.tab
            {
                if services.tabManager.activeTab?.id != slotTab.id {
                    services.tabManager.activateTab(slotTab)
                }
                if AgentActivityTracker.shared.hasAnyActiveVisualTab,
                   let page = slotTab.browserPage,
                   isEventInContentView(event, contentView: page.contentView)
                {
                    AgentActivityTracker.shared.dismissIdleVisualState(for: slotTab.id)
                }
            }
            return event
        }

        // Middle-click / back-forward thumb buttons target whichever visible pane contains the cursor.
        guard let target = visibleContentViewTarget(for: event) else {
            return event
        }
        let targetTab = target.tab
        let page = target.page
        let contentView = page.contentView

        switch event.buttonNumber {
        case 2:
            handleMiddleClick(at: event.locationInWindow, contentView: contentView, page: page)
            return nil
        case 3:
            if targetTab.canGoBack {
                DispatchQueue.main.async { targetTab.goBack() }
            }
            return nil
        case 4:
            if targetTab.canGoForward {
                DispatchQueue.main.async { targetTab.goForward() }
            }
            return nil
        default:
            return event
        }
    }

    private func visiblePaneSlot(containingWindowEvent event: NSEvent) -> BrowserPaneSlot? {
        guard let eventWindow = event.window else { return nil }
        for slot in activeSlots {
            let card = slot.cardClipView
            guard !card.isHidden, card.window === eventWindow else { continue }
            let local = card.convert(event.locationInWindow, from: nil)
            if card.bounds.contains(local) {
                return slot
            }
        }
        return nil
    }

    private func visibleContentViewTarget(for event: NSEvent) -> (tab: Tab, page: BrowserPage)? {
        for slot in activeSlots {
            guard !slot.cardClipView.isHidden,
                  let tab = slot.slotState.tab,
                  let page = tab.browserPage,
                  isEventInContentView(event, contentView: page.contentView)
            else {
                continue
            }
            return (tab, page)
        }
        return nil
    }

    private func handleMiddleClick(at location: NSPoint, contentView: NSView, page: BrowserPage) {
        let locationInContentView = contentView.convert(location, from: nil)
        guard locationInContentView.x.isFinite,
              locationInContentView.y.isFinite,
              locationInContentView.x >= 0,
              locationInContentView.y >= 0
        else {
            return
        }

        let yFromTop = contentView.isFlipped
            ? locationInContentView.y
            : (contentView.bounds.height - locationInContentView.y)
        let zoom = max(page.pageZoom, 0.01)
        let cssX = locationInContentView.x / zoom
        let cssY = yFromTop / zoom

        let script = """
        (function() {
            var element = document.elementFromPoint(\(cssX), \(cssY));
            while (element && element.tagName !== 'A') {
                element = element.parentElement;
            }
            return element ? element.href : null;
        })();
        """

        page.evaluateJavaScript(script) { [weak self, weak page] result, error in
            guard error == nil,
                  page != nil,
                  let urlString = result as? String,
                  let url = URL(string: urlString),
                  ["http", "https"].contains(url.scheme?.lowercased() ?? "")
            else {
                return
            }

            DispatchQueue.main.async {
                guard let self else { return }
                _ = self.services.tabManager.openTab(
                    url: url,
                    historyManager: self.services.historyManager,
                    focusAfterOpening: false,
                    isPrivate: self.services.privacyMode.isPrivate
                )
            }
        }
    }

    private func isEventInContentView(_ event: NSEvent, contentView: NSView) -> Bool {
        guard let contentWindow = contentView.window,
              event.window === contentWindow,
              !contentView.isHiddenOrHasHiddenAncestor
        else {
            return false
        }
        let locationInContentView = contentView.convert(event.locationInWindow, from: nil)
        return contentView.bounds.contains(locationInContentView)
    }
}

// MARK: - Supporting AppKit Views

private final class ContentPaneRootView: NSView {
    var onLayout: (() -> Void)?
    var onAppearanceChange: (() -> Void)?

    override func layout() {
        super.layout()
        onLayout?()
    }

    override func viewDidChangeEffectiveAppearance() {
        super.viewDidChangeEffectiveAppearance()
        onAppearanceChange?()
    }

}

/// Pure CoreAnimation rounded shadow card with explicit `shadowPath` hosted outside
/// `NSSplitView` so its soft drop shadow never gets clipped at the sidebar divider boundary
/// and never forces an offscreen alpha-mask shadow pass on scroll frames.
///
/// The shadow is drawn on a dedicated child `CALayer` (`shadowLayer`) because AppKit owns
/// a layer-backed `NSView`'s backing `layer.shadow*` properties and resets `shadowOpacity`
/// to `0` whenever `NSView.shadow` is `nil`.
final class CardShadowNSView: NSView {
    let shadowLayer = CALayer()
    private var extraShadowLayers: [CALayer] = []
    private var appliedRadius: CGFloat = -1
    private var appliedFrames: [CGRect] = []
    private var usesExplicitCardFrames = false

    override init(frame frameRect: NSRect) {
        super.init(frame: frameRect)
        wantsLayer = true
        layerContentsRedrawPolicy = .never
        clipsToBounds = false
        layer?.masksToBounds = false
        layer?.backgroundColor = NSColor.clear.cgColor

        shadowLayer.masksToBounds = false
        shadowLayer.cornerCurve = .continuous
        layer?.addSublayer(shadowLayer)
        applyFillColor()
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) {
        fatalError("init(coder:) has not been implemented")
    }

    override func hitTest(_ point: NSPoint) -> NSView? {
        nil
    }

    override func resetCursorRects() {}

    override func viewDidChangeEffectiveAppearance() {
        super.viewDidChangeEffectiveAppearance()
        applyFillColor()
    }

    func updateShadow(cornerRadius: CGFloat) {
        usesExplicitCardFrames = false
        let targetFrames = [bounds]
        guard appliedRadius != cornerRadius || appliedFrames != targetFrames else { return }
        appliedRadius = cornerRadius
        appliedFrames = targetFrames
        applyShadowPaths()
    }

    func updateShadows(frames: [CGRect], cornerRadius: CGFloat) {
        usesExplicitCardFrames = true
        guard appliedRadius != cornerRadius || appliedFrames != frames else { return }
        appliedRadius = cornerRadius
        appliedFrames = frames
        applyShadowPaths()
    }

    override func layout() {
        super.layout()
        if !usesExplicitCardFrames, appliedFrames != [bounds] {
            appliedFrames = [bounds]
            applyShadowPaths()
        }
    }

    private func allShadowLayers() -> [CALayer] {
        [shadowLayer] + extraShadowLayers
    }

    private func applyFillColor() {
        let isDark = effectiveAppearance.bestMatch(from: [.darkAqua, .aqua]) == .darkAqua
        let fill = isDark
            ? NSColor(srgbRed: 15.0 / 255.0, green: 14.0 / 255.0, blue: 14.0 / 255.0, alpha: 1.0)
            : NSColor(srgbRed: 1.0, green: 1.0, blue: 1.0, alpha: 1.0)
        for shadow in allShadowLayers() {
            shadow.backgroundColor = fill.cgColor
        }
    }

    private func ensureShadowLayerCount(_ count: Int) {
        let extraNeeded = max(0, count - 1)
        while extraShadowLayers.count < extraNeeded {
            let extra = CALayer()
            extra.masksToBounds = false
            extra.cornerCurve = .continuous
            extra.backgroundColor = shadowLayer.backgroundColor
            layer?.addSublayer(extra)
            extraShadowLayers.append(extra)
        }
    }

    private func applyShadowPaths() {
        ensureShadowLayerCount(appliedFrames.count)
        CATransaction.begin()
        CATransaction.setDisableActions(true)

        let layers = allShadowLayers()
        for (index, sublayer) in layers.enumerated() {
            if index < appliedFrames.count {
                let rect = appliedFrames[index]
                sublayer.isHidden = false
                sublayer.frame = rect
                sublayer.cornerRadius = appliedRadius
                if appliedRadius > 0, rect.width > 0, rect.height > 0 {
                    let localBounds = CGRect(origin: .zero, size: rect.size)
                    sublayer.shadowColor = NSColor.black.cgColor
                    sublayer.shadowOpacity = 0.15
                    // Verified pixel-for-pixel against SwiftUI `.shadow(color: .black.opacity(0.15), radius: r, x: 0, y: 2)`.
                    sublayer.shadowRadius = appliedRadius
                    sublayer.shadowOffset = CGSize(width: 0, height: -2)
                    sublayer.shadowPath = CGPath(
                        roundedRect: localBounds,
                        cornerWidth: appliedRadius,
                        cornerHeight: appliedRadius,
                        transform: nil
                    )
                } else {
                    sublayer.shadowOpacity = 0
                    sublayer.shadowPath = nil
                }
            } else {
                sublayer.isHidden = true
                sublayer.shadowOpacity = 0
                sublayer.shadowPath = nil
            }
        }
        CATransaction.commit()
    }
}

// MARK: - Isolated Home Overlay

@MainActor
private final class HomeOverlayVisibilityState: ObservableObject {
    @Published var isVisible: Bool = false
}

/// Unmounts `HomeView` (and its embedded `LauncherView` + `BlurEffectView`) whenever an active
/// tab is visible so browsing/tab-switches/history updates never invalidate a hidden home tree.
private struct GatedHomeOverlayView: View {
    @ObservedObject var visibility: HomeOverlayVisibilityState
    let cornerRadiusBox: BrowserContentCornerRadiusBox

    var body: some View {
        if visibility.isVisible {
            HomeView(cornerRadiusBox: cornerRadiusBox)
        }
    }
}
