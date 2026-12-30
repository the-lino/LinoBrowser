import AppKit
import QuartzCore

/// Lightweight AppKit drop target seated over the content area ONLY while a sidebar tab drag
/// is in progress (`SplitTabDragSession.shared.isActive`).
///
/// Visual style matches Lino's native drop-zone language (`EmptyFavTabItem` / `PinnedTabsList`):
/// an airy frosted translucent surface, delicate dashed continuous rounded border, and a minimal
/// centered directional icon + caption with zero double-boxing or loud accent colors.
@MainActor
final class SplitTabDropOverlayView: NSView {
    var onDropTabTarget: ((_ tabID: UUID, _ target: SplitDropTarget) -> Bool)?
    var canAcceptDraggedTab: ((_ tabID: UUID, _ spaceID: UUID) -> Bool)?
    var paneFramesProvider: (() -> [(tabID: UUID, frame: CGRect)])?
    var isDraggedTabInActiveGroup: ((_ tabID: UUID) -> Bool)?
    var activePaneCountProvider: (() -> Int)?
    var onDragEnteredContentArea: (() -> Void)?

    private let previewContainer = NSView()
    private let previewGlassView = NSVisualEffectView()
    private let previewTintLayer = CALayer()
    private let dashedBorderLayer = CAShapeLayer()
    private let iconView = NSImageView()
    private let titleLabel = NSTextField(labelWithString: "")

    private var currentTarget: SplitDropTarget?
    private var currentDragIsInternal: Bool = false
    private var cornerRadius: CGFloat = 13

    private static let splitGap: CGFloat = 6
    private static let draggedTypes: [NSPasteboard.PasteboardType] = [
        SplitTabDragSession.dragPasteboardType,
        .string,
        NSPasteboard.PasteboardType("public.utf8-plain-text"),
        NSPasteboard.PasteboardType("public.text"),
    ]

    override init(frame frameRect: NSRect) {
        super.init(frame: frameRect)
        wantsLayer = true
        layerContentsRedrawPolicy = .never
        layer?.backgroundColor = NSColor.clear.cgColor

        setupPreviewViews()
        registerForDraggedTypes(Self.draggedTypes)
        isHidden = true
        applyPreviewAppearance()
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) {
        fatalError("init(coder:) has not been implemented")
    }

    private func setupPreviewViews() {
        previewContainer.wantsLayer = true
        previewContainer.layerContentsRedrawPolicy = .never
        previewContainer.layer?.cornerCurve = .continuous
        previewContainer.layer?.masksToBounds = true
        previewContainer.alphaValue = 0
        previewContainer.isHidden = true

        previewGlassView.material = .popover
        previewGlassView.blendingMode = .withinWindow
        previewGlassView.state = .active
        previewGlassView.alphaValue = 0.76
        previewGlassView.wantsLayer = true

        previewTintLayer.cornerCurve = .continuous

        dashedBorderLayer.fillColor = NSColor.clear.cgColor
        dashedBorderLayer.lineWidth = 1.5
        dashedBorderLayer.lineDashPattern = [6, 5]
        dashedBorderLayer.lineCap = .round

        iconView.imageScaling = .scaleProportionallyDown
        iconView.symbolConfiguration = NSImage.SymbolConfiguration(pointSize: 20, weight: .regular)

        titleLabel.font = NSFont.systemFont(ofSize: 12.5, weight: .medium)
        titleLabel.alignment = .center
        titleLabel.lineBreakMode = .byTruncatingTail

        previewContainer.addSubview(previewGlassView)
        previewContainer.layer?.addSublayer(previewTintLayer)
        previewContainer.layer?.addSublayer(dashedBorderLayer)
        previewContainer.addSubview(iconView)
        previewContainer.addSubview(titleLabel)
        addSubview(previewContainer)
    }

    func updateCornerRadius(_ radius: CGFloat) {
        let resolved = max(6, radius)
        guard cornerRadius != resolved else { return }
        cornerRadius = resolved
        previewContainer.layer?.cornerRadius = resolved
        previewTintLayer.cornerRadius = resolved
        if !previewContainer.isHidden {
            updateDashedBorderPath(for: previewContainer.bounds)
        }
    }

    func syncDragSessionState() {
        let session = SplitTabDragSession.shared
        let shouldShow: Bool
        if let tabID = session.activeTabID, let spaceID = session.activeSpaceID {
            shouldShow = canAcceptDraggedTab?(tabID, spaceID) ?? false
        } else {
            shouldShow = false
        }

        if !shouldShow {
            clearPreview(animated: false)
        }
        if isHidden == shouldShow {
            isHidden = !shouldShow
        }
    }

    override func layout() {
        super.layout()
        if let target = currentTarget, !previewContainer.isHidden {
            let frames = paneFramesProvider?() ?? []
            layoutPreviewContents(in: previewFrame(for: target, paneFrames: frames))
        }
    }

    override func viewDidChangeEffectiveAppearance() {
        super.viewDidChangeEffectiveAppearance()
        applyPreviewAppearance()
    }

    override func hitTest(_ point: NSPoint) -> NSView? {
        guard !isHidden, SplitTabDragSession.shared.isActive else { return nil }
        return frame.contains(point) ? self : nil
    }

    // MARK: - Drop Zone Geometry

    /// VS Code (`editorDropTarget.ts`) / Zed / Dockview normalized-diagonal trapezoid model:
    /// - Top & bottom own generous 25% trapezoids bounded by the 45° normalized corner diagonals
    ///   (`distTop <= min(distLeft, distRight)`), so moving toward the top or bottom edge anywhere
    ///   along its length reliably selects `.top` / `.bottom`, while entering horizontally from the
    ///   sidebar stays `.leading` / `.trailing`.
    /// - The middle 50% height stays strictly `.leading` / `.trailing` with 20pt centerline hysteresis.
    static func dropZone(
        for localPoint: NSPoint,
        in bounds: CGRect,
        previousZone: SplitDropZone? = nil
    ) -> SplitDropZone? {
        guard bounds.contains(localPoint), bounds.width > 120, bounds.height > 120 else {
            return nil
        }

        let w = bounds.width
        let h = bounds.height

        // Unflipped AppKit coordinates: y = h is top, y = 0 is bottom.
        let distLeft = localPoint.x / w
        let distRight = (w - localPoint.x) / w
        let distTop = (h - localPoint.y) / h
        let distBottom = localPoint.y / h

        let baseVerticalThreshold: CGFloat = 0.25
        let stickyBonus: CGFloat = 0.035
        let horizontalHysteresis: CGFloat = 20

        let topThreshold = (previousZone == .top) ? (baseVerticalThreshold + stickyBonus) : baseVerticalThreshold
        let bottomThreshold = (previousZone == .bottom) ? (baseVerticalThreshold + stickyBonus) : baseVerticalThreshold
        let minHorizontalDist = min(distLeft, distRight)
        let cornerSlack: CGFloat = (previousZone == .top || previousZone == .bottom) ? 0.02 : 0.0

        if distTop <= topThreshold, distTop <= distBottom, distTop <= (minHorizontalDist + cornerSlack) {
            return .top
        }
        if distBottom <= bottomThreshold, distBottom < distTop, distBottom <= (minHorizontalDist + cornerSlack) {
            return .bottom
        }

        let midX = w * 0.5
        switch previousZone {
        case .leading:
            return localPoint.x > (midX + horizontalHysteresis) ? .trailing : .leading
        case .trailing:
            return localPoint.x < (midX - horizontalHysteresis) ? .leading : .trailing
        case .top, .bottom, nil:
            return localPoint.x < midX ? .leading : .trailing
        }
    }

    /// Multi-pane precision drop-target resolver:
    /// - Single pane: preserves the exact 4-zone normalized-diagonal trapezoid behavior.
    /// - Multi-pane (2–4 panes):
    ///   - 22pt outer perimeter strip (when `canAddPane`) -> `.rootEdge(zone)` for full-span rows/columns.
    ///   - Per-pane center box (36%×36%, or entire pane when `!canAddPane`) -> `.paneCenter(tabID)` (swap/replace).
    ///   - Per-pane 4 edges -> `.paneEdge(tabID, zone)` to split that specific pane.
    static func resolveDropTarget(
        for localPoint: NSPoint,
        in bounds: CGRect,
        paneFrames: [(tabID: UUID, frame: CGRect)],
        draggedTabID: UUID?,
        canAddPane: Bool,
        previousTarget: SplitDropTarget? = nil
    ) -> SplitDropTarget? {
        guard bounds.contains(localPoint), bounds.width > 120, bounds.height > 120 else {
            return nil
        }

        // Single-pane mode keeps the exact full-canvas 4-zone trapezoid feel.
        if paneFrames.count <= 1 {
            let prevZone: SplitDropZone?
            switch previousTarget {
            case let .paneEdge(_, z), let .rootEdge(z):
                prevZone = z
            default:
                prevZone = nil
            }
            guard let zone = dropZone(for: localPoint, in: bounds, previousZone: prevZone) else {
                return nil
            }
            if let onlyTabID = paneFrames.first?.tabID {
                if onlyTabID == draggedTabID { return nil }
                return .paneEdge(tabID: onlyTabID, zone: zone)
            }
            return .rootEdge(zone: zone)
        }

        // Multi-pane mode: check outer root perimeter strip first when adding/moving is allowed.
        if canAddPane {
            let baseStrip: CGFloat = 22
            let stickyBonus: CGFloat = 6
            let pxLeft = localPoint.x - bounds.minX
            let pxRight = bounds.maxX - localPoint.x
            let pxTop = bounds.maxY - localPoint.y
            let pxBottom = localPoint.y - bounds.minY

            let candidates: [(SplitDropZone, CGFloat)] = [
                (.leading, pxLeft),
                (.trailing, pxRight),
                (.top, pxTop),
                (.bottom, pxBottom),
            ]
            if let closest = candidates.min(by: { $0.1 < $1.1 }) {
                let threshold = (previousTarget == .rootEdge(zone: closest.0)) ? (baseStrip + stickyBonus) : baseStrip
                if closest.1 <= threshold {
                    return .rootEdge(zone: closest.0)
                }
            }
        }

        // Locate hovered pane (with 8pt gap tolerance so moving across 6pt dividers never flickers nil).
        let hoveredPane: (tabID: UUID, frame: CGRect)? = paneFrames.first { $0.frame.contains(localPoint) }
            ?? paneFrames.first { $0.frame.insetBy(dx: -8, dy: -8).contains(localPoint) }

        guard let pane = hoveredPane else { return nil }
        if pane.tabID == draggedTabID {
            return nil
        }

        let rect = pane.frame
        guard rect.width > 1, rect.height > 1 else { return nil }

        // At max panes (4) for an external tab, only center replacement is available.
        if !canAddPane {
            return .paneCenter(tabID: pane.tabID)
        }

        let normX = min(max((localPoint.x - rect.minX) / rect.width, 0), 1)
        let normY = min(max((localPoint.y - rect.minY) / rect.height, 0), 1)

        let centerMargin: CGFloat = (previousTarget == .paneCenter(tabID: pane.tabID)) ? 0.28 : 0.32
        if normX >= centerMargin, normX <= (1.0 - centerMargin),
           normY >= centerMargin, normY <= (1.0 - centerMargin)
        {
            return .paneCenter(tabID: pane.tabID)
        }

        // Per-pane 4 edges using normalized corner diagonals (AppKit unflipped Y: 1 is top, 0 is bottom).
        let distLeft = normX
        let distRight = 1.0 - normX
        let distTop = 1.0 - normY
        let distBottom = normY

        let stickyReduction: CGFloat = 0.03
        let prevEdgeZone: SplitDropZone? = {
            if case let .paneEdge(prevID, z) = previousTarget, prevID == pane.tabID {
                return z
            }
            return nil
        }()

        let edgeScores: [(SplitDropZone, CGFloat)] = [
            (.leading, distLeft - (prevEdgeZone == .leading ? stickyReduction : 0)),
            (.trailing, distRight - (prevEdgeZone == .trailing ? stickyReduction : 0)),
            (.top, distTop - (prevEdgeZone == .top ? stickyReduction : 0)),
            (.bottom, distBottom - (prevEdgeZone == .bottom ? stickyReduction : 0)),
        ]
        let chosenZone = edgeScores.min(by: { $0.1 < $1.1 })?.0 ?? .trailing
        return .paneEdge(tabID: pane.tabID, zone: chosenZone)
    }

    /// Aligns the landing preview to the exact target geometry.
    private func previewFrame(for target: SplitDropTarget, paneFrames: [(tabID: UUID, frame: CGRect)]) -> CGRect {
        if paneFrames.count <= 1 {
            switch target {
            case let .paneEdge(_, zone), let .rootEdge(zone):
                return singlePanePreviewFrame(for: zone)
            case .paneCenter:
                return bounds.insetBy(dx: 6, dy: 8)
            }
        }

        switch target {
        case let .paneEdge(tabID, zone):
            guard let paneRect = paneFrames.first(where: { $0.tabID == tabID })?.frame else {
                return singlePanePreviewFrame(for: zone)
            }
            let halfW = max(0, (paneRect.width - Self.splitGap) * 0.5)
            let halfH = max(0, (paneRect.height - Self.splitGap) * 0.5)
            switch zone {
            case .leading:
                return CGRect(x: paneRect.minX, y: paneRect.minY, width: halfW, height: paneRect.height)
            case .trailing:
                return CGRect(x: paneRect.maxX - halfW, y: paneRect.minY, width: halfW, height: paneRect.height)
            case .top:
                return CGRect(x: paneRect.minX, y: paneRect.maxY - halfH, width: paneRect.width, height: halfH)
            case .bottom:
                return CGRect(x: paneRect.minX, y: paneRect.minY, width: paneRect.width, height: halfH)
            }

        case let .paneCenter(tabID):
            guard let paneRect = paneFrames.first(where: { $0.tabID == tabID })?.frame else {
                return bounds.insetBy(dx: 6, dy: 8)
            }
            return paneRect.insetBy(dx: 4, dy: 4)

        case let .rootEdge(zone):
            let horizontalInset: CGFloat = 6
            let verticalInset: CGFloat = 8
            let usableW = max(0, bounds.width - horizontalInset * 2)
            let usableH = max(0, bounds.height - verticalInset * 2)
            let stripW = max(120, usableW * 0.32)
            let stripH = max(100, usableH * 0.32)
            switch zone {
            case .leading:
                return CGRect(x: horizontalInset, y: verticalInset, width: stripW, height: usableH)
            case .trailing:
                return CGRect(x: bounds.width - horizontalInset - stripW, y: verticalInset, width: stripW, height: usableH)
            case .top:
                return CGRect(x: horizontalInset, y: bounds.height - verticalInset - stripH, width: usableW, height: stripH)
            case .bottom:
                return CGRect(x: horizontalInset, y: verticalInset, width: usableW, height: stripH)
            }
        }
    }

    private func singlePanePreviewFrame(for zone: SplitDropZone) -> CGRect {
        let horizontalInset: CGFloat = 6
        let verticalInset: CGFloat = 8
        let usableW = max(0, bounds.width - horizontalInset * 2)
        let usableH = max(0, bounds.height - verticalInset * 2)
        let halfW = max(0, (usableW - Self.splitGap) * 0.5)
        let halfH = max(0, (usableH - Self.splitGap) * 0.5)

        switch zone {
        case .leading:
            return CGRect(x: horizontalInset, y: verticalInset, width: halfW, height: usableH)
        case .trailing:
            return CGRect(x: bounds.width - horizontalInset - halfW, y: verticalInset, width: halfW, height: usableH)
        case .top:
            return CGRect(x: horizontalInset, y: bounds.height - verticalInset - halfH, width: usableW, height: halfH)
        case .bottom:
            return CGRect(x: horizontalInset, y: verticalInset, width: usableW, height: halfH)
        }
    }

    private func setPreviewTarget(_ target: SplitDropTarget?, isInternalDrag: Bool, paneFrames: [(tabID: UUID, frame: CGRect)]) {
        guard currentTarget != target || currentDragIsInternal != isInternalDrag else { return }
        let wasHidden = (currentTarget == nil)
        currentTarget = target
        currentDragIsInternal = isInternalDrag

        guard let target else {
            clearPreview(animated: true)
            return
        }

        performHapticFeedback(pattern: .alignment)
        updateLabelContent(for: target, isInternalDrag: isInternalDrag)
        let targetFrame = previewFrame(for: target, paneFrames: paneFrames)

        if wasHidden {
            let initialFrame = targetFrame.insetBy(dx: 8, dy: 8)
            previewContainer.isHidden = false
            previewContainer.alphaValue = 0
            layoutPreviewContents(in: initialFrame)

            NSAnimationContext.runAnimationGroup { ctx in
                ctx.duration = 0.16
                ctx.timingFunction = CAMediaTimingFunction(controlPoints: 0.22, 1.0, 0.36, 1.0)
                ctx.allowsImplicitAnimation = true
                previewContainer.animator().frame = targetFrame
                previewContainer.animator().alphaValue = 1
                previewGlassView.animator().frame = CGRect(origin: .zero, size: targetFrame.size)
                layoutCenteredCaption(in: targetFrame.size, animated: true)
            }
            syncVectorLayers(for: CGRect(origin: .zero, size: targetFrame.size))
        } else {
            NSAnimationContext.runAnimationGroup { ctx in
                ctx.duration = 0.18
                ctx.timingFunction = CAMediaTimingFunction(controlPoints: 0.22, 1.0, 0.36, 1.0)
                ctx.allowsImplicitAnimation = true
                previewContainer.animator().frame = targetFrame
                previewContainer.animator().alphaValue = 1
                previewGlassView.animator().frame = CGRect(origin: .zero, size: targetFrame.size)
                layoutCenteredCaption(in: targetFrame.size, animated: true)
            }
            syncVectorLayers(for: CGRect(origin: .zero, size: targetFrame.size))
        }
    }

    private func layoutPreviewContents(in targetFrame: CGRect) {
        let localBounds = CGRect(origin: .zero, size: targetFrame.size)
        previewContainer.frame = targetFrame
        previewContainer.layer?.cornerRadius = cornerRadius
        previewGlassView.frame = localBounds
        syncVectorLayers(for: localBounds)
        layoutCenteredCaption(in: targetFrame.size, animated: false)
    }

    private func syncVectorLayers(for localBounds: CGRect) {
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        previewTintLayer.frame = localBounds
        previewTintLayer.cornerRadius = cornerRadius
        updateDashedBorderPath(for: localBounds)
        CATransaction.commit()
    }

    private func updateDashedBorderPath(for localBounds: CGRect) {
        let insetBounds = localBounds.insetBy(dx: 1.0, dy: 1.0)
        dashedBorderLayer.frame = localBounds
        guard insetBounds.width > 0, insetBounds.height > 0 else {
            dashedBorderLayer.path = nil
            return
        }
        let radius = max(4, cornerRadius - 1.0)
        dashedBorderLayer.path = CGPath(
            roundedRect: insetBounds,
            cornerWidth: radius,
            cornerHeight: radius,
            transform: nil
        )
    }

    private func updateLabelContent(for target: SplitDropTarget, isInternalDrag: Bool) {
        let symbolName: String
        let title: String
        switch target {
        case let .paneEdge(_, zone):
            switch zone {
            case .leading:
                symbolName = "rectangle.lefthalf.filled"
                title = L10n.string("Split Left")
            case .trailing:
                symbolName = "rectangle.righthalf.filled"
                title = L10n.string("Split Right")
            case .top:
                symbolName = "rectangle.tophalf.filled"
                title = L10n.string("Split Top")
            case .bottom:
                symbolName = "rectangle.bottomhalf.filled"
                title = L10n.string("Split Bottom")
            }
        case .paneCenter:
            if isInternalDrag {
                symbolName = "arrow.left.arrow.right"
                title = L10n.string("Swap Pane")
            } else {
                symbolName = "arrow.triangle.2.circlepath"
                title = L10n.string("Replace Pane")
            }
        case let .rootEdge(zone):
            switch zone {
            case .leading:
                symbolName = "rectangle.lefthalf.filled"
                title = L10n.string("Add Left")
            case .trailing:
                symbolName = "rectangle.righthalf.filled"
                title = L10n.string("Add Right")
            case .top:
                symbolName = "rectangle.tophalf.filled"
                title = L10n.string("Add Top")
            case .bottom:
                symbolName = "rectangle.bottomhalf.filled"
                title = L10n.string("Add Bottom")
            }
        }
        iconView.image = NSImage(systemSymbolName: symbolName, accessibilityDescription: title)
        titleLabel.stringValue = title
        titleLabel.sizeToFit()
    }

    private func layoutCenteredCaption(in containerSize: CGSize, animated: Bool) {
        let iconSize: CGFloat = 24
        let spacing: CGFloat = 8
        let labelHeight = ceil(titleLabel.frame.height)
        let labelWidth = min(ceil(titleLabel.frame.width) + 8, max(80, containerSize.width - 32))
        let totalHeight = iconSize + spacing + labelHeight
        let bottomY = floor((containerSize.height - totalHeight) * 0.5)

        // Unflipped AppKit coordinates: title sits below icon.
        let labelFrame = CGRect(
            x: floor((containerSize.width - labelWidth) * 0.5),
            y: bottomY,
            width: labelWidth,
            height: labelHeight
        )
        let iconFrame = CGRect(
            x: floor((containerSize.width - iconSize) * 0.5),
            y: labelFrame.maxY + spacing,
            width: iconSize,
            height: iconSize
        )

        if animated {
            iconView.animator().frame = iconFrame
            titleLabel.animator().frame = labelFrame
        } else {
            iconView.frame = iconFrame
            titleLabel.frame = labelFrame
        }
    }

    private func clearPreview(animated: Bool) {
        currentTarget = nil
        guard !previewContainer.isHidden else { return }
        if animated {
            NSAnimationContext.runAnimationGroup({ ctx in
                ctx.duration = 0.12
                previewContainer.animator().alphaValue = 0
            }, completionHandler: { [weak self] in
                guard let self, self.currentTarget == nil else { return }
                self.previewContainer.isHidden = true
            })
        } else {
            previewContainer.alphaValue = 0
            previewContainer.isHidden = true
        }
    }

    private func applyPreviewAppearance() {
        let isDark = effectiveAppearance.bestMatch(from: [.darkAqua, .aqua]) == .darkAqua
        let theme = AppearanceManager.shared.theme(for: isDark ? .dark : .light)
        let invertedNS = NSColor(theme.invertedSolidWindowBackgroundColor)
        let mutedFG = NSColor(theme.mutedForeground)
        let primaryFG = NSColor(theme.foreground)

        CATransaction.begin()
        CATransaction.setDisableActions(true)
        previewTintLayer.backgroundColor = invertedNS.withAlphaComponent(isDark ? 0.06 : 0.05).cgColor
        dashedBorderLayer.strokeColor = invertedNS.withAlphaComponent(isDark ? 0.30 : 0.25).cgColor
        iconView.contentTintColor = primaryFG.withAlphaComponent(isDark ? 0.80 : 0.72)
        titleLabel.textColor = mutedFG.withAlphaComponent(isDark ? 0.92 : 0.88)
        CATransaction.commit()
    }

    private func resolveDraggedTabID(from sender: any NSDraggingInfo) -> UUID? {
        if let activeID = SplitTabDragSession.shared.activeTabID {
            return activeID
        }
        let pb = sender.draggingPasteboard
        if let data = pb.data(forType: SplitTabDragSession.dragPasteboardType),
           let raw = String(data: data, encoding: .utf8),
           let uuid = UUID(uuidString: raw.trimmingCharacters(in: .whitespacesAndNewlines))
        {
            return uuid
        }
        if let raw = pb.string(forType: .string),
           let uuid = UUID(uuidString: raw.trimmingCharacters(in: .whitespacesAndNewlines))
        {
            return uuid
        }
        return nil
    }

    // MARK: - NSDraggingDestination

    override func wantsPeriodicDraggingUpdates() -> Bool {
        true
    }

    override func draggingEntered(_ sender: any NSDraggingInfo) -> NSDragOperation {
        if let tabID = resolveDraggedTabID(from: sender) {
            let canAccept: Bool
            if let spaceID = SplitTabDragSession.shared.activeSpaceID {
                canAccept = canAcceptDraggedTab?(tabID, spaceID) ?? false
            } else {
                canAccept = true
            }
            if canAccept {
                onDragEnteredContentArea?()
            }
        }
        return draggingUpdated(sender)
    }

    override func draggingUpdated(_ sender: any NSDraggingInfo) -> NSDragOperation {
        guard let tabID = resolveDraggedTabID(from: sender) else {
            clearPreview(animated: true)
            return []
        }
        if let spaceID = SplitTabDragSession.shared.activeSpaceID,
           !(canAcceptDraggedTab?(tabID, spaceID) ?? false)
        {
            clearPreview(animated: true)
            return []
        }

        let localPoint = convert(sender.draggingLocation, from: nil)
        let paneFrames = paneFramesProvider?() ?? []
        let isInternal = isDraggedTabInActiveGroup?(tabID) ?? false
        let activeCount = activePaneCountProvider?() ?? max(1, paneFrames.count)
        let canAddPane = isInternal || activeCount < SplitViewGroup.maxPanes

        let target = Self.resolveDropTarget(
            for: localPoint,
            in: bounds,
            paneFrames: paneFrames,
            draggedTabID: tabID,
            canAddPane: canAddPane,
            previousTarget: currentTarget
        )
        setPreviewTarget(target, isInternalDrag: isInternal, paneFrames: paneFrames)
        return target != nil ? .move : []
    }

    override func draggingExited(_ sender: (any NSDraggingInfo)?) {
        clearPreview(animated: true)
    }

    override func prepareForDragOperation(_ sender: any NSDraggingInfo) -> Bool {
        currentTarget != nil && resolveDraggedTabID(from: sender) != nil
    }

    override func performDragOperation(_ sender: any NSDraggingInfo) -> Bool {
        defer {
            clearPreview(animated: false)
            SplitTabDragSession.shared.end()
            isHidden = true
        }
        guard let target = currentTarget,
              let tabID = resolveDraggedTabID(from: sender)
        else {
            return false
        }
        return onDropTabTarget?(tabID, target) ?? false
    }

    override func draggingEnded(_ sender: any NSDraggingInfo) {
        clearPreview(animated: false)
        SplitTabDragSession.shared.end()
        isHidden = true
    }
}
