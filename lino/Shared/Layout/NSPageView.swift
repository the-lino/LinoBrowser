import SwiftUI

#if canImport(AppKit) && !targetEnvironment(macCatalyst)
    import AppKit
    import os.log

    private let logger = Logger(
        subsystem: "com.linobrowser.app", category: "NSPageView"
    )

    /// A ``NSViewControllerRepresentable`` for showing ``NSPageController``.
    /// Use ``init(selection:pageObjects:idKeyPath:contentView:)`` to initialize a view and add it to a SwiftUI view
    /// hierarchy.
    public struct NSPageView<T: Equatable, V: View>: NSViewControllerRepresentable {
        let selection: Binding<Int>
        let pageObjects: [T]
        let idKeyPath: KeyPath<T, String>
        /// SwiftUI `allowsHitTesting(false)` does not stop this AppKit page view from
        /// eating clicks meant for sibling overlays (e.g. DownloadsHistoryView).
        let isHitTestingEnabled: Bool

        let onContentPrepared: ((T) -> Void)?
        let contentView: (T) -> V

        /// Construct a ``NSPageView``.
        /// - parameter selection: a binding to the selected index, which should in range of ``pageObjects``
        /// - parameter pageObjects: provides data source
        /// - parameter idKeyPath: key path to access the id of ``T``
        /// - parameter isHitTestingEnabled: when false, hitTest returns nil so SwiftUI siblings receive clicks without hiding the view during transitions
        /// - parameter contentView: given a ``T`` from ``pageObjects``, return a view to be displayed
        public init(
            selection: Binding<Int>,
            pageObjects: [T],
            idKeyPath: KeyPath<T, String>,
            isHitTestingEnabled: Bool = true,
            onContentPrepared: ((T) -> Void)? = nil,
            @ViewBuilder contentView: @escaping (T) -> V
        ) {
            self.selection = selection
            self.pageObjects = pageObjects
            self.idKeyPath = idKeyPath
            self.isHitTestingEnabled = isHitTestingEnabled
            self.onContentPrepared = onContentPrepared
            self.contentView = contentView
        }

        public func makeNSViewController(context: Context) -> some NSViewController {
            let controller = NSPageViewContainerController<T, V>()
            controller.pageObjects = pageObjects
            controller.idFromObject = { object in
                return object[keyPath: idKeyPath]
            }
            controller.objectToView = { object in
                return contentView(object)
            }
            controller.idToObject = { [weak controller] id in
                guard let controller else {
                    return nil
                }
                return controller.pageObjects.first { page in
                    let pageId = page[keyPath: idKeyPath]
                    return pageId == id
                }
            }
            controller.onContentPrepared = onContentPrepared
            controller.onSelectedIndexChanged = { index in
                withTransaction(selection.transaction) {
                    selection.wrappedValue = index
                }
            }
            controller.transitionStyle = .horizontalStrip
            controller.setHitTestingEnabled(isHitTestingEnabled)
            return controller
        }

        public func updateNSViewController(_ nsViewController: some NSViewController, context: Context) {
            guard let controller = nsViewController as? NSPageViewContainerController<T, V> else {
                return
            }

            controller.setHitTestingEnabled(isHitTestingEnabled)
            controller.objectToView = { object in
                return contentView(object)
            }
            controller.onSelectedIndexChanged = { index in
                withTransaction(selection.transaction) {
                    selection.wrappedValue = index
                }
            }

            let objectsChanged = controller.pageObjects != pageObjects
            let targetIndex = selection.wrappedValue
            let selectionAnimation = selection.transaction.animation
            let contextAnimation = context.transaction.animation
            let animated = selectionAnimation != nil || contextAnimation != nil

            // Never call completeTransition() or mutate arrangedObjects / selectedIndex mid-swipe;
            // AppKit's elastic scrollWheel tracking block holds transition view references until
            // pageControllerDidEndLiveTransition(_:) finishes.
            if controller.isLiveTransitioning {
                if objectsChanged {
                    controller.pageObjects = pageObjects
                    controller.pendingObjectsUpdate = true
                }
                // Only treat `targetIndex` as a programmatic jump if SwiftUI's selection actually changed
                // from the last synced value — an unrelated sidebar re-render mid-swipe still holds the old index.
                if targetIndex >= 0, targetIndex < pageObjects.count,
                   targetIndex != controller.lastSwiftUISelection,
                   controller.selectedIndex != targetIndex
                {
                    controller.lastSwiftUISelection = targetIndex
                    controller.queuePendingSelectedIndex(targetIndex)
                }
                return
            }

            let needsDataSourceReload = objectsChanged || controller.pendingObjectsUpdate
            if needsDataSourceReload {
                controller.pageObjects = pageObjects
                controller.pendingObjectsUpdate = false
                controller.invalidateControllerCache()
                controller.updateDataSource()
            }

            guard targetIndex >= 0, targetIndex < pageObjects.count else { return }
            controller.lastSwiftUISelection = targetIndex

            let visibleObject = (controller.selectedViewController as? NSPageViewContentController<T, V>)?.object
            let expectedObject = pageObjects[targetIndex]
            let selectionChanged = controller.selectedIndex != targetIndex || visibleObject != expectedObject

            if selectionChanged || needsDataSourceReload {
                controller.updateSelectedIndex(targetIndex, animated: animated && !needsDataSourceReload)
            }
        }

        public static func dismantleNSViewController(_ nsViewController: some NSViewController, coordinator: ()) {
            guard let controller = nsViewController as? NSPageViewContainerController<T, V> else {
                return
            }
            controller.delegate = nil
            controller.invalidateControllerCache()
            controller.pageObjects.removeAll()
            controller.arrangedObjects = []
            controller.idFromObject = nil
            controller.idToObject = nil
            controller.objectToView = nil
            controller.onSelectedIndexChanged = nil
            controller.onContentPrepared = nil
        }
    }

    /// A NSView to exposure the ``onStartLiveResize`` and ``onEndLiveResize`` event.
    public class ResizeAwareNSView: NSView {
        public var onEndLiveResize: (() -> Void)?
        public var onStartLiveResize: (() -> Void)?
        public var isHitTestingEnabled = true

        override public func viewDidEndLiveResize() {
            super.viewDidEndLiveResize()
            onEndLiveResize?()
        }

        override public func viewWillStartLiveResize() {
            super.viewWillStartLiveResize()
            onStartLiveResize?()
        }

        override public func hitTest(_ point: NSPoint) -> NSView? {
            guard isHitTestingEnabled else { return nil }
            // AppKit passes `point` in the superview's coordinate space, so check `frame` (not `bounds`).
            guard frame.contains(point) else { return nil }
            return super.hitTest(point)
        }
    }

    class NSPageViewContainerController<T, V: View>: NSPageController, NSPageControllerDelegate {
        var pageObjects: [T] = []

        var idFromObject: ((T) -> String)?
        var idToObject: ((String) -> T?)?
        var objectToView: ((T) -> V)?

        var onSelectedIndexChanged: ((Int) -> Void)?
        var onContentPrepared: ((T) -> Void)?
        private var previousBoundsSize: CGSize = .zero
        private(set) var isLiveTransitioning = false
        var lastSwiftUISelection: Int?
        var pendingSelectedIndex: Int?
        var pendingObjectsUpdate = false
        private var transitionGeneration: UInt64 = 0
        private var cachedControllers: [NSPageController.ObjectIdentifier: NSPageViewContentController<T, V>] = [:]

        func queuePendingSelectedIndex(_ index: Int) {
            pendingSelectedIndex = index
            transitionGeneration &+= 1
        }

        override func loadView() {
            let view = ResizeAwareNSView()
            view.onStartLiveResize = { [weak self] in
                self?.completeTransition()
            }
            view.onEndLiveResize = { [weak self] in
                self?.completeTransition()
            }
            self.view = view
        }

        func setHitTestingEnabled(_ enabled: Bool) {
            // Keep the view visible so SwiftUI slide/fade transitions stay smooth;
            // hitTest-nil stops this AppKit host from stealing clicks from sibling overlays.
            (view as? ResizeAwareNSView)?.isHitTestingEnabled = enabled
        }

        override func viewDidLoad() {
            super.viewDidLoad()
            self.delegate = self
            self.updateDataSource()
            self.view.wantsLayer = true
        }

        override func viewDidLayout() {
            super.viewDidLayout()
            for view in self.view.subviews {
                view.frame = self.view.bounds
            }

            let currentSize = self.view.bounds.size
            if currentSize != previousBoundsSize {
                previousBoundsSize = currentSize
            }
        }

        func invalidateControllerCache() {
            cachedControllers.removeAll()
        }

        func updateDataSource() {
            self.arrangedObjects = pageObjects
            logger.log("NSPageView updateDataSource \(self.arrangedObjects.count)")
        }

        func updateSelectedIndex(_ index: Int, animated: Bool) {
            logger.log("NSPageView updateSelectedIndex \(index), animated \(animated)")
            guard index >= 0, index < arrangedObjects.count else { return }

            if isLiveTransitioning {
                queuePendingSelectedIndex(index)
                return
            }

            if animated {
                NSAnimationContext.runAnimationGroup { _ in
                    self.animator().selectedIndex = index
                } completionHandler: {
                    self.completeTransition()
                }
            } else {
                self.selectedIndex = index
                self.completeTransition()
            }
        }

        func pageController(
            _ pageController: NSPageController,
            identifierFor object: Any
        ) -> NSPageController.ObjectIdentifier {
            guard let typedObject = object as? T else {
                logger.log("NSPageView identifierFor: unexpected object type")
                return ""
            }
            return idFromObject?(typedObject) ?? ""
        }

        func pageController(
            _ pageController: NSPageController,
            viewControllerForIdentifier identifier: NSPageController.ObjectIdentifier
        ) -> NSViewController {
            if let existing = cachedControllers[identifier] {
                return existing
            }
            let controller = NSPageViewContentController<T, V>()
            controller.content = objectToView
            controller.object = idToObject?(identifier)
            if let object = controller.object {
                onContentPrepared?(object)
            }
            cachedControllers[identifier] = controller
            return controller
        }

        func pageControllerWillStartLiveTransition(_ pageController: NSPageController) {
            isLiveTransitioning = true
        }

        func pageControllerDidEndLiveTransition(_ pageController: NSPageController) {
            isLiveTransitioning = false
            // AppKit requires completeTransition() here to swap selectedViewController to the new page.
            pageController.completeTransition()

            if pendingObjectsUpdate || pendingSelectedIndex != nil {
                DispatchQueue.main.async { [weak self] in
                    guard let self, !self.isLiveTransitioning, !self.pageObjects.isEmpty else { return }
                    let needsReload = self.pendingObjectsUpdate
                    let pending = self.pendingSelectedIndex
                    self.pendingObjectsUpdate = false
                    self.pendingSelectedIndex = nil
                    if needsReload {
                        self.invalidateControllerCache()
                        self.updateDataSource()
                    }
                    let target = pending ?? self.selectedIndex
                    let clamped = min(max(0, target), self.pageObjects.count - 1)
                    if needsReload || self.selectedIndex != clamped {
                        self.updateSelectedIndex(clamped, animated: false)
                    }
                }
            }
        }

        func pageController(_ pageController: NSPageController, didTransitionTo object: Any) {
            // Do not overwrite a newer programmatic click queued during the swipe.
            guard pendingSelectedIndex == nil else { return }
            let resolvedIndex = self.selectedIndex
            let gen = self.transitionGeneration
            DispatchQueue.main.async { [weak self] in
                guard let self, self.transitionGeneration == gen, self.pendingSelectedIndex == nil else { return }
                self.lastSwiftUISelection = resolvedIndex
                self.onSelectedIndexChanged?(resolvedIndex)
            }
        }
    }

    class NSPageViewContentController<T, V: View>: NSViewController {
        var content: ((T) -> V)?
        var object: T?

        private var hostingView: NSHostingView<AnyView>?

        override func loadView() {
            self.view = NSView()
        }

        override func viewDidLoad() {
            super.viewDidLoad()

            guard let object, let content else {
                return
            }
            let view = content(object)
            let wrappedView = AnyView(view.ignoresSafeArea())
            let hostingView = NSHostingView(rootView: wrappedView)
            hostingView.translatesAutoresizingMaskIntoConstraints = false
            self.view.addSubview(hostingView)
            NSLayoutConstraint.activate([
                hostingView.leadingAnchor.constraint(equalTo: self.view.leadingAnchor),
                hostingView.trailingAnchor.constraint(equalTo: self.view.trailingAnchor),
                hostingView.topAnchor.constraint(equalTo: self.view.topAnchor),
                hostingView.bottomAnchor.constraint(equalTo: self.view.bottomAnchor)
            ])
            self.hostingView = hostingView
        }
    }
#endif
