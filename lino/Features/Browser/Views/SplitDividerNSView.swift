import AppKit
import QuartzCore

/// Pure AppKit divider seated inside the 6pt translucent gap between Split View cards.
///
/// Rests completely transparent so the frosted window background shines through; hovering
/// reveals a subtle macOS grab capsule, dragging resizes panes smoothly at native frame rate,
/// and double-clicking resets the split ratio back to 50/50.
@MainActor
final class SplitDividerNSView: NSView {
    var branchID: UUID?
    var axis: SplitViewAxis = .horizontal {
        didSet {
            guard oldValue != axis else { return }
            updatePillLayout()
            window?.invalidateCursorRects(for: self)
        }
    }

    var minFirstSpan: CGFloat = 260
    var minSecondSpan: CGFloat = 260
    var isTwoLeafBranch: Bool = true

    /// Returns the subtree container rect (in superview coordinates) used to translate
    /// pointer positions into normalized split ratios.
    var containerFrameProvider: (() -> CGRect)?
    var currentRatioProvider: (() -> CGFloat)?
    var onRatioChange: ((_ ratio: CGFloat, _ isFinal: Bool) -> Void)?
    var onDoubleClickReset: (() -> Void)?

    private let pillLayer = CALayer()
    private var trackingArea: NSTrackingArea?
    private var isHovered = false
    private var isDragging = false
    private var didPushDragCursor = false
    private var dragContainerFrame: CGRect?
    private var latestDragRatio: CGFloat = 0.5

    override init(frame frameRect: NSRect) {
        super.init(frame: frameRect)
        wantsLayer = true
        layerContentsRedrawPolicy = .never
        layer?.backgroundColor = NSColor.clear.cgColor

        pillLayer.opacity = 0
        pillLayer.cornerCurve = .continuous
        layer?.addSublayer(pillLayer)
        applyPillAppearance()
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) {
        fatalError("init(coder:) has not been implemented")
    }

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

    override func resetCursorRects() {
        discardCursorRects()
        let cursor: NSCursor = (axis == .horizontal) ? .resizeLeftRight : .resizeUpDown
        addCursorRect(bounds, cursor: cursor)
    }

    override func layout() {
        super.layout()
        updatePillLayout()
    }

    override func viewDidChangeEffectiveAppearance() {
        super.viewDidChangeEffectiveAppearance()
        applyPillAppearance()
    }

    override func mouseEntered(with event: NSEvent) {
        isHovered = true
        updatePillOpacity(animated: true)
    }

    override func mouseExited(with event: NSEvent) {
        isHovered = false
        if !isDragging {
            updatePillOpacity(animated: true)
        }
    }

    override func viewDidMoveToWindow() {
        super.viewDidMoveToWindow()
        if window == nil {
            endDragCursorIfNeeded()
            isDragging = false
        }
    }

    override func acceptsFirstMouse(for event: NSEvent?) -> Bool {
        true
    }

    override func mouseDown(with event: NSEvent) {
        if event.clickCount == 2 {
            performHapticFeedback(pattern: .alignment)
            if let onDoubleClickReset {
                onDoubleClickReset()
            } else {
                onRatioChange?(0.5, true)
            }
            return
        }

        guard let containerFrame = containerFrameProvider?() else { return }
        isDragging = true
        dragContainerFrame = containerFrame
        latestDragRatio = currentRatioProvider?() ?? 0.5
        updatePillOpacity(animated: true)
        if !didPushDragCursor {
            let cursor: NSCursor = (axis == .horizontal) ? .resizeLeftRight : .resizeUpDown
            cursor.push()
            didPushDragCursor = true
        }
    }

    override func mouseDragged(with event: NSEvent) {
        guard isDragging, let superview else { return }
        let containerFrame = containerFrameProvider?() ?? dragContainerFrame ?? .zero
        guard containerFrame.width > 0, containerFrame.height > 0 else { return }
        let pointInSuperview = superview.convert(event.locationInWindow, from: nil)
        let ratio = clampedRatio(for: pointInSuperview, in: containerFrame)
        latestDragRatio = ratio
        onRatioChange?(ratio, false)
    }

    override func mouseUp(with event: NSEvent) {
        guard isDragging else { return }
        let finalRatio: CGFloat
        if let superview, let containerFrame = containerFrameProvider?() ?? dragContainerFrame,
           containerFrame.width > 0, containerFrame.height > 0
        {
            let pointInSuperview = superview.convert(event.locationInWindow, from: nil)
            finalRatio = clampedRatio(for: pointInSuperview, in: containerFrame)
        } else {
            finalRatio = latestDragRatio
        }
        isDragging = false
        dragContainerFrame = nil
        endDragCursorIfNeeded()
        updatePillOpacity(animated: true)
        onRatioChange?(finalRatio, true)
    }

    private func endDragCursorIfNeeded() {
        guard didPushDragCursor else { return }
        NSCursor.pop()
        didPushDragCursor = false
    }

    func clampedRatio(for pointInSuperview: NSPoint, in containerFrame: CGRect) -> CGFloat {
        let baseLower = isTwoLeafBranch ? SplitViewGroup.minPrimaryRatio : SplitNode.minBranchRatio
        let baseUpper = isTwoLeafBranch ? SplitViewGroup.maxPrimaryRatio : SplitNode.maxBranchRatio

        switch axis {
        case .horizontal:
            let total = max(1, containerFrame.width)
            let raw = (pointInSuperview.x - containerFrame.minX) / total
            let lowerByPx = minFirstSpan / total
            let upperByPx = 1.0 - (minSecondSpan / total)
            let lower: CGFloat
            let upper: CGFloat
            if lowerByPx <= upperByPx {
                lower = max(baseLower, min(lowerByPx, upperByPx))
                upper = min(baseUpper, max(upperByPx, lower))
            } else {
                lower = 0.5
                upper = 0.5
            }
            return min(max(raw, lower), upper)
        case .vertical:
            // Unflipped AppKit coordinates: first subtree sits at top (high Y), second at bottom (low Y).
            let total = max(1, containerFrame.height)
            let distanceFromTop = containerFrame.maxY - pointInSuperview.y
            let raw = distanceFromTop / total
            let lowerByPx = minFirstSpan / total
            let upperByPx = 1.0 - (minSecondSpan / total)
            let lower: CGFloat
            let upper: CGFloat
            if lowerByPx <= upperByPx {
                lower = max(baseLower, min(lowerByPx, upperByPx))
                upper = min(baseUpper, max(upperByPx, lower))
            } else {
                lower = 0.5
                upper = 0.5
            }
            return min(max(raw, lower), upper)
        }
    }

    private func updatePillLayout() {
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        let pillSize: CGSize = (axis == .horizontal)
            ? CGSize(width: 3, height: min(36, max(18, bounds.height * 0.08)))
            : CGSize(width: min(36, max(18, bounds.width * 0.08)), height: 3)
        pillLayer.frame = CGRect(
            x: (bounds.width - pillSize.width) * 0.5,
            y: (bounds.height - pillSize.height) * 0.5,
            width: pillSize.width,
            height: pillSize.height
        )
        pillLayer.cornerRadius = min(pillSize.width, pillSize.height) * 0.5
        CATransaction.commit()
    }

    private func applyPillAppearance() {
        let isDark = effectiveAppearance.bestMatch(from: [.darkAqua, .aqua]) == .darkAqua
        let color = isDark
            ? NSColor.white.withAlphaComponent(0.5)
            : NSColor.black.withAlphaComponent(0.38)
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        pillLayer.backgroundColor = color.cgColor
        CATransaction.commit()
    }

    private func updatePillOpacity(animated: Bool) {
        let target: Float = isDragging ? 0.95 : (isHovered ? 0.65 : 0.0)
        guard pillLayer.opacity != target else { return }
        CATransaction.begin()
        CATransaction.setAnimationDuration(animated ? 0.14 : 0.0)
        pillLayer.opacity = target
        CATransaction.commit()
    }
}
