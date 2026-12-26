import AppKit
import SwiftUI

final class BrowserPageHostView: NSView {
    private(set) weak var hostedContentView: NSView?
    private weak var hostedPage: BrowserPage?
    private var mountedPagesByViewID: [ObjectIdentifier: WeakBrowserPage] = [:]
    private var appliedCornerRadius: CGFloat = 0
    private var appliedMaskedCorners: CACornerMask = [
        .layerMinXMinYCorner, .layerMaxXMinYCorner, .layerMinXMaxYCorner, .layerMaxXMaxYCorner
    ]
    private var currentIsDarkAppearance: Bool?

    private final class WeakBrowserPage {
        weak var value: BrowserPage?
        init(_ value: BrowserPage) { self.value = value }
    }

    override init(frame frameRect: NSRect) {
        super.init(frame: frameRect)
        wantsLayer = true
        layerContentsRedrawPolicy = .never
        layer?.isOpaque = true
        // Disable automatic subview resizing so window/sidebar resizes only relayout the active visible WKWebView.
        autoresizesSubviews = false
    }

    func updateAppearance(isDark: Bool) {
        currentIsDarkAppearance = isDark
        let bgColor = isDark
            ? NSColor(srgbRed: 15.0 / 255.0, green: 14.0 / 255.0, blue: 14.0 / 255.0, alpha: 1.0)
            : NSColor(srgbRed: 1.0, green: 1.0, blue: 1.0, alpha: 1.0)
        layer?.backgroundColor = bgColor.cgColor
        for weakPage in mountedPagesByViewID.values {
            weakPage.value?.applyUnderPageBackgroundColor(isDark: isDark)
        }
    }

    func updateCornerMask(radius: CGFloat, roundTopCorners: Bool) {
        let corners: CACornerMask = roundTopCorners
            ? [.layerMinXMinYCorner, .layerMaxXMinYCorner, .layerMinXMaxYCorner, .layerMaxXMaxYCorner]
            : [.layerMinXMinYCorner, .layerMaxXMinYCorner]
        guard appliedCornerRadius != radius || appliedMaskedCorners != corners else { return }
        appliedCornerRadius = radius
        appliedMaskedCorners = corners
        guard let layer else { return }
        layer.cornerRadius = radius
        layer.cornerCurve = .continuous
        layer.maskedCorners = corners
        layer.masksToBounds = radius > 0
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) {
        fatalError("init(coder:) has not been implemented")
    }

    func host(page newPage: BrowserPage?, keepPreviousCompositing: Bool = false) {
        if let newPage {
            newPage.resumePageIfNeeded()
            mountedPagesByViewID[ObjectIdentifier(newPage.contentView)] = WeakBrowserPage(newPage)
            if let currentIsDarkAppearance {
                newPage.applyUnderPageBackgroundColor(isDark: currentIsDarkAppearance)
            }
        }
        let previousPage = hostedPage
        host(contentView: newPage?.contentView, keepPreviousCompositing: keepPreviousCompositing)
        if let previousPage, previousPage !== newPage, !keepPreviousCompositing {
            previousPage.setHidden(true)
            mountedPagesByViewID.removeValue(forKey: ObjectIdentifier(previousPage.contentView))
        }
        if let newPage {
            newPage.setHidden(false)
        }
        hostedPage = newPage
        pruneDeadPages()
    }

    func host(contentView newContentView: NSView?, keepPreviousCompositing: Bool = false) {
        let previousContentView = hostedContentView
        let isSameContentView = previousContentView === newContentView

        if isSameContentView, newContentView?.superview === self, newContentView?.isHidden == false {
            return
        }

        let shouldRestoreFirstResponder = shouldTransferFirstResponder(from: previousContentView)

        if let previousContentView, previousContentView !== newContentView {
            previousContentView.isHidden = true
            if !keepPreviousCompositing {
                // Detach inactive WKWebViews from the NSWindow hierarchy so WebKit's
                // `inactiveSchedulingPolicy = .suspend` can freeze JS/layout, mark GPU layers
                // volatile, and avoid broadcasting window activity-state IPC to hidden tabs.
                if previousContentView.superview === self {
                    previousContentView.removeFromSuperview()
                }
                mountedPagesByViewID.removeValue(forKey: ObjectIdentifier(previousContentView))
            }
        }

        guard let newContentView else {
            if !keepPreviousCompositing {
                for subview in subviews {
                    subview.isHidden = true
                    subview.removeFromSuperview()
                }
                mountedPagesByViewID.removeAll()
            }
            hostedContentView = nil
            hostedPage = nil
            refreshHostingLayout()
            return
        }

        configure(contentView: newContentView)

        if let previousHost = newContentView.superview as? BrowserPageHostView,
           previousHost !== self
        {
            previousHost.releaseHostedContentView(newContentView)
        }

        if newContentView.superview !== self {
            if newContentView.superview != nil {
                newContentView.removeFromSuperview()
            }
            addSubview(newContentView)
        }

        if !keepPreviousCompositing {
            for subview in subviews where subview !== newContentView {
                subview.isHidden = true
                subview.removeFromSuperview()
                mountedPagesByViewID.removeValue(forKey: ObjectIdentifier(subview))
            }
        }

        var frameChanged = false
        if bounds.width > 0, bounds.height > 0, newContentView.frame != bounds {
            newContentView.frame = bounds
            frameChanged = true
        }
        newContentView.isHidden = false
        hostedContentView = newContentView

        if frameChanged {
            needsLayout = true
            newContentView.needsLayout = true
        }

        if shouldRestoreFirstResponder {
            window?.makeFirstResponder(newContentView)
        }
    }

    func detach(contentView: NSView) {
        let id = ObjectIdentifier(contentView)
        mountedPagesByViewID.removeValue(forKey: id)
        if hostedContentView === contentView {
            hostedContentView = nil
            hostedPage = nil
        }
        if contentView.superview === self {
            contentView.removeFromSuperview()
        }
    }

    override func layout() {
        super.layout()
        guard bounds.width > 0, bounds.height > 0 else { return }
        // Only resize the visible active view immediately; hidden sibling views resize when activated
        if let active = hostedContentView, active.frame != bounds {
            active.frame = bounds
        }
    }

    private func pruneDeadPages() {
        mountedPagesByViewID = mountedPagesByViewID.filter { _, weakPage in
            weakPage.value != nil
        }
    }

    private func configure(contentView: NSView) {
        contentView.wantsLayer = true
        contentView.autoresizingMask = []
        contentView.layer?.isOpaque = true
    }

    private func releaseHostedContentView(_ contentView: NSView) {
        let id = ObjectIdentifier(contentView)
        mountedPagesByViewID.removeValue(forKey: id)
        if contentView.superview === self {
            contentView.removeFromSuperview()
        }
        if hostedContentView === contentView {
            hostedContentView = nil
            hostedPage = nil
            refreshHostingLayout()
        }
    }

    private func refreshHostingLayout() {
        needsLayout = true
        needsDisplay = true
    }

    private func shouldTransferFirstResponder(from previousContentView: NSView?) -> Bool {
        guard let previousContentView,
              let firstResponder = window?.firstResponder as? NSView
        else {
            return false
        }

        return firstResponder === previousContentView || firstResponder.isDescendant(of: previousContentView)
    }
}

/// Keeps background video-playing WebViews attached to the window hierarchy so WebKit
/// continues compositing video frames for cross-tab PiP without intercepting input or layout.
final class BackgroundMediaHostView: NSView {
    override init(frame frameRect: NSRect) {
        super.init(frame: frameRect)
        wantsLayer = true
        layerContentsRedrawPolicy = .never
        autoresizesSubviews = false
        alphaValue = 0.001
        isHidden = true
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) {
        fatalError("init(coder:) has not been implemented")
    }

    override func hitTest(_ point: NSPoint) -> NSView? {
        nil
    }

    override func resetCursorRects() {}

    func sync(contentViews: [NSView]) {
        isHidden = contentViews.isEmpty
        let desired = Set(contentViews.map { ObjectIdentifier($0) })

        for subview in subviews where !desired.contains(ObjectIdentifier(subview)) {
            subview.removeFromSuperview()
        }

        for contentView in contentViews {
            // Never steal a view currently hosted by an active BrowserPageHostView
            if contentView.superview is BrowserPageHostView {
                continue
            }
            contentView.wantsLayer = true
            contentView.autoresizingMask = []
            contentView.isHidden = false
            if contentView.superview !== self {
                if contentView.superview != nil {
                    contentView.removeFromSuperview()
                }
                addSubview(contentView)
            }
            if contentView.frame.width < 160 || contentView.frame.height < 90 {
                let targetWidth = max(320, min(640, bounds.width))
                let targetHeight = max(180, min(360, bounds.height))
                contentView.frame = NSRect(x: 0, y: 0, width: targetWidth, height: targetHeight)
            }
        }
    }

    override func layout() {
        super.layout()
    }
}
