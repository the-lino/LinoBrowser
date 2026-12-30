import AppKit
import WebKit

/// Transparent window overlay that captures Finder → page file drops.
///
/// Follows cmux `FileDropOverlayView` + mygo surface drag forwarding:
/// - `hitTest` claims only during a pointer-drag whose `.drag` pasteboard has file URLs
///   (cmux). Clicks otherwise pass through.
/// - Mouse events that still land here (stale pasteboard / tracking retarget) are forwarded
///   to the view under the cursor (cmux hide-hitTest-unhide), so chrome stays clickable.
/// - Forward the AppKit drag lifecycle to the `WKWebView` under the cursor.
/// - Rewrite WebKit's hover/`prepare` answers (mygo): WebKit returns `.none` / `false` while
///   the page handles the drop asynchronously; returning those to AppKit aborts the drop.
@MainActor
final class FileDropOverlayView: NSView {
    private weak var activeWebView: WKWebView?
    private weak var preparedWebView: WKWebView?
    private var isForwardingMouseEvent = false
    private weak var forwardedMouseDragTarget: NSView?
    private(set) var isDragging = false
    /// Optional fallback when a non-modal overlay sits above the active WKWebView.
    var activeWebViewProvider: (() -> WKWebView?)?
    /// Multi-pane fallback checking all currently visible Split View WKWebViews.
    var visibleWebViewsProvider: (() -> [WKWebView])?

    private static let fileTypes: [NSPasteboard.PasteboardType] = [
        .fileURL,
        NSPasteboard.PasteboardType("public.file-url"),
        NSPasteboard.PasteboardType("NSFilenamesPboardType"),
        NSPasteboard.PasteboardType("com.apple.pasteboard.promised-file-url"),
        NSPasteboard.PasteboardType("com.apple.pasteboard.promised-file-content-type"),
        NSPasteboard.PasteboardType("com.apple.NSFilePromiseItemMetaData"),
        NSPasteboard.PasteboardType("com.apple.pasteboard.promised-file-name"),
    ]

    override init(frame frameRect: NSRect) {
        super.init(frame: frameRect)
        autoresizingMask = [.width, .height]
        wantsLayer = true
        layerContentsRedrawPolicy = .never
        layer?.backgroundColor = NSColor.clear.cgColor
        registerForDraggedTypes(Self.fileTypes)
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) {
        fatalError("init(coder:) has not been implemented")
    }

    override var acceptsFirstResponder: Bool { false }

    /// Self-heal stale drag state or missing registration when no mouse button is held.
    func recoverIfIdle() {
        guard NSEvent.pressedMouseButtons == 0 else { return }
        if isDragging || activeWebView != nil || preparedWebView != nil {
            exitActiveWebView(nil)
            preparedWebView = nil
            isDragging = false
        }
        forwardedMouseDragTarget = nil
        if !registeredDraggedTypes.contains(.fileURL) {
            registerForDraggedTypes(Self.fileTypes)
        }
    }

    // MARK: - Hit testing (cmux)

    private static let fileTypeSet: Set<NSPasteboard.PasteboardType> = Set(fileTypes)

    /// Pure policy for tests / callers: claim only on pointer-drag + file pasteboard.
    /// Evaluates `pasteboardTypes` lazily so scrollWheel/mouseMoved hit-tests never hit `pboard` IPC.
    static func shouldClaimHitTest(
        eventType: NSEvent.EventType?,
        pasteboardTypes: @autoclosure () -> [NSPasteboard.PasteboardType]?
    ) -> Bool {
        switch eventType {
        case .leftMouseDragged, .rightMouseDragged, .otherMouseDragged:
            break
        default:
            return false
        }
        return hasFileURL(pasteboardTypes())
    }

    static func hasFileURL(_ pasteboardTypes: [NSPasteboard.PasteboardType]?) -> Bool {
        guard let pasteboardTypes else { return false }
        return pasteboardTypes.contains { fileTypeSet.contains($0) }
    }

    /// mygo: WebKit answers `.none` while the page handles the drag asynchronously.
    static func operationForPageForward(
        webKitAnswer: NSDragOperation,
        sourceMask: NSDragOperation
    ) -> NSDragOperation {
        webKitAnswer.isEmpty ? sourceMask : webKitAnswer
    }

    /// mygo: WebKit answers false from prepare even when the page will take the drop.
    static func acceptPrepareForPageForward(hasWebView: Bool) -> Bool {
        hasWebView
    }

    override func hitTest(_ point: NSPoint) -> NSView? {
        // `point` is in superview coordinates. Shell sizes this view to the content card only.
        guard frame.contains(point),
              Self.shouldClaimHitTest(
                  eventType: NSApp.currentEvent?.type,
                  pasteboardTypes: NSPasteboard(name: .drag).types
              )
        else {
            return nil
        }
        return self
    }

    override func resetCursorRects() {}

    // MARK: - Mouse forwarding (cmux)

    /// Safety net when we become the mouse target (file-drag claim or stale pasteboard).
    private func forwardEvent(_ event: NSEvent) {
        guard !isForwardingMouseEvent else { return }
        guard let window, let contentView = window.contentView else { return }

        isForwardingMouseEvent = true
        isHidden = true
        defer {
            isHidden = false
            isForwardingMouseEvent = false
        }

        let target: NSView?
        switch event.type {
        case .leftMouseDragged, .rightMouseDragged, .otherMouseDragged,
             .leftMouseUp, .rightMouseUp, .otherMouseUp:
            if let activeTarget = forwardedMouseDragTarget, activeTarget.window != nil {
                target = activeTarget
            } else {
                let point = contentView.convert(event.locationInWindow, from: nil)
                target = contentView.hitTest(point)
            }
        default:
            let point = contentView.convert(event.locationInWindow, from: nil)
            target = contentView.hitTest(point)
        }

        guard let target, target !== self else {
            if event.type == .leftMouseUp || event.type == .rightMouseUp || event.type == .otherMouseUp {
                forwardedMouseDragTarget = nil
            }
            return
        }

        switch event.type {
        case .leftMouseDown, .rightMouseDown, .otherMouseDown:
            forwardedMouseDragTarget = target
        case .leftMouseUp, .rightMouseUp, .otherMouseUp:
            forwardedMouseDragTarget = nil
        default:
            break
        }

        switch event.type {
        case .leftMouseDown: target.mouseDown(with: event)
        case .leftMouseUp: target.mouseUp(with: event)
        case .leftMouseDragged: target.mouseDragged(with: event)
        case .rightMouseDown: target.rightMouseDown(with: event)
        case .rightMouseUp: target.rightMouseUp(with: event)
        case .rightMouseDragged: target.rightMouseDragged(with: event)
        case .otherMouseDown: target.otherMouseDown(with: event)
        case .otherMouseUp: target.otherMouseUp(with: event)
        case .otherMouseDragged: target.otherMouseDragged(with: event)
        case .scrollWheel: target.scrollWheel(with: event)
        default: break
        }
    }

    override func mouseDown(with event: NSEvent) { forwardEvent(event) }
    override func mouseUp(with event: NSEvent) { forwardEvent(event) }
    override func mouseDragged(with event: NSEvent) { forwardEvent(event) }
    override func rightMouseDown(with event: NSEvent) { forwardEvent(event) }
    override func rightMouseUp(with event: NSEvent) { forwardEvent(event) }
    override func rightMouseDragged(with event: NSEvent) { forwardEvent(event) }
    override func otherMouseDown(with event: NSEvent) { forwardEvent(event) }
    override func otherMouseUp(with event: NSEvent) { forwardEvent(event) }
    override func otherMouseDragged(with event: NSEvent) { forwardEvent(event) }
    override func scrollWheel(with event: NSEvent) { forwardEvent(event) }

    // MARK: - NSDraggingDestination

    override func draggingEntered(_ sender: any NSDraggingInfo) -> NSDragOperation {
        isDragging = true
        return updateDragTarget(sender)
    }

    override func draggingUpdated(_ sender: any NSDraggingInfo) -> NSDragOperation {
        updateDragTarget(sender)
    }

    override func draggingExited(_ sender: (any NSDraggingInfo)?) {
        // After a delivered drop AppKit may still send exited; the page must not hear leave.
        if preparedWebView == nil {
            exitActiveWebView(sender)
        }
        preparedWebView = nil
        finishDragSession()
    }

    override func prepareForDragOperation(_ sender: any NSDraggingInfo) -> Bool {
        let webView = activeWebView ?? webViewUnderPoint(sender.draggingLocation)
        guard let webView else {
            preparedWebView = nil
            exitActiveWebView(sender)
            return false
        }
        if activeWebView !== webView {
            exitActiveWebView(sender)
            activeWebView = webView
        }
        // Still notify WebKit, then accept on the page's behalf so perform arrives.
        _ = webView.prepareForDragOperation(sender)
        preparedWebView = webView
        return Self.acceptPrepareForPageForward(hasWebView: true)
    }

    override func performDragOperation(_ sender: any NSDraggingInfo) -> Bool {
        let webView = preparedWebView ?? activeWebView ?? webViewUnderPoint(sender.draggingLocation)
        guard let webView else {
            preparedWebView = nil
            exitActiveWebView(sender)
            return false
        }
        preparedWebView = webView
        let handled = webView.performDragOperation(sender)
        if !handled {
            preparedWebView = nil
            activeWebView = nil
        }
        return handled
    }

    override func concludeDragOperation(_ sender: (any NSDraggingInfo)?) {
        defer {
            preparedWebView = nil
            activeWebView = nil
            finishDragSession()
        }
        if let webView = preparedWebView ?? activeWebView {
            webView.concludeDragOperation(sender)
        }
    }

    override func draggingEnded(_ sender: any NSDraggingInfo) {
        preparedWebView = nil
        activeWebView = nil
        finishDragSession()
    }

    private func finishDragSession() {
        guard isDragging else { return }
        isDragging = false
    }

    // MARK: - Routing

    private func updateDragTarget(_ sender: any NSDraggingInfo) -> NSDragOperation {
        let webView = webViewUnderPoint(sender.draggingLocation)
        if let previous = activeWebView, previous !== webView {
            previous.draggingExited(sender)
            activeWebView = nil
        }
        guard let webView else { return [] }
        let op: NSDragOperation
        if activeWebView !== webView {
            activeWebView = webView
            op = webView.draggingEntered(sender)
        } else {
            op = webView.draggingUpdated(sender)
        }
        return Self.operationForPageForward(
            webKitAnswer: op,
            sourceMask: sender.draggingSourceOperationMask
        )
    }

    private func exitActiveWebView(_ sender: (any NSDraggingInfo)?) {
        if let previous = activeWebView {
            previous.draggingExited(sender)
            activeWebView = nil
        }
    }

    /// Resolve the page web view under a window-space drag location.
    func webViewUnderPoint(_ windowPoint: NSPoint) -> WKWebView? {
        guard let window, let contentView = window.contentView else { return nil }

        // hitTest(_:) expects a point in the receiver's superview coordinates (unflipped NSThemeFrame),
        // not contentView's own coordinates (SwiftUI's root NSHostingView is flipped).
        let pointInSuperview = contentView.superview?.convert(windowPoint, from: nil) ?? windowPoint
        // Temporarily hide so we don't hit ourselves when claiming during a file drag.
        let wasHidden = isHidden
        isHidden = true
        let hit = contentView.hitTest(pointInSuperview)
        isHidden = wasHidden

        var current: NSView? = hit
        while let view = current {
            if let webView = view as? WKWebView, !webView.isHiddenOrHasHiddenAncestor, webView.window != nil {
                return webView
            }
            current = view.superview
        }

        if let visibleWebViews = visibleWebViewsProvider?() {
            for candidate in visibleWebViews
                where !candidate.isHiddenOrHasHiddenAncestor && candidate.window === window
            {
                let rectInWindow = candidate.convert(candidate.bounds, to: nil)
                if rectInWindow.contains(windowPoint) {
                    return candidate
                }
            }
        }

        if let active = activeWebViewProvider?(),
           !active.isHiddenOrHasHiddenAncestor,
           active.window === window
        {
            let rectInWindow = active.convert(active.bounds, to: nil)
            if rectInWindow.contains(windowPoint) {
                return active
            }
        }
        return nil
    }
}
