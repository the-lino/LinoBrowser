import AppKit
import SwiftData
import SwiftUI

enum OnboardingLaunchMode {
    case firstLaunch
    case revisit
}

@MainActor
final class OnboardingWindowController: NSObject, ObservableObject, NSWindowDelegate {
    static let shared = OnboardingWindowController()

    private var window: NSWindow?
    private weak var currentViewModel: OnboardingViewModel?
    private var launchMode: OnboardingLaunchMode = .firstLaunch
    private var didFinishCallback = false
    private var completionHandler: ((UUID?) -> Void)?
    private var windowGuardObserver: NSObjectProtocol?

    @Published private(set) var isFirstLaunchActive: Bool = false

    var isVisible: Bool {
        window?.isVisible == true
    }

    var hasWindow: Bool {
        window != nil
    }

    var activeWindow: NSWindow? {
        window
    }

    func isOnboardingWindow(_ candidate: NSWindow) -> Bool {
        window != nil && candidate === window
    }

    func show(mode: OnboardingLaunchMode, onFinish: ((UUID?) -> Void)? = nil) {
        if window != nil {
            bringToFront()
            return
        }

        // Never downgrade an incomplete first-launch session into a closable revisit window.
        let effectiveMode: OnboardingLaunchMode =
            (mode == .revisit && OnboardingManager.shared.shouldShowOnFirstLaunch()) ? .firstLaunch : mode

        launchMode = effectiveMode
        didFinishCallback = false
        completionHandler = onFinish

        if effectiveMode == .firstLaunch {
            // Persist `false` so partial imports or quits before completion never trigger the
            // existing-user upgrade skip heuristic on next launch.
            OnboardingManager.shared.reset()
        }

        let viewModel = OnboardingViewModel { [weak self] preferredContainerID in
            self?.finishAndClose(preferredContainerID: preferredContainerID)
        }
        currentViewModel = viewModel

        let rootView = LocalizedEnvironmentWrapper {
            OnboardingRootView(viewModel: viewModel)
        }
        .environmentObject(AppearanceManager.shared)
        .environmentObject(DefaultBrowserManager.shared)
        .environmentObject(ToastManager.shared)
        .withTheme()

        let size = NSSize(width: 920, height: 620)
        let containerView = NSView(frame: NSRect(origin: .zero, size: size))
        containerView.wantsLayer = true

        let hostingView = NSHostingView(rootView: rootView)
        hostingView.safeAreaRegions = []
        hostingView.sizingOptions = []
        hostingView.frame = containerView.bounds
        hostingView.autoresizingMask = [.width, .height]
        containerView.addSubview(hostingView)

        let styleMask: NSWindow.StyleMask = effectiveMode == .firstLaunch
            ? [.titled, .fullSizeContentView]
            : [.titled, .closable, .fullSizeContentView]

        let window = NSWindow(
            contentRect: NSRect(origin: .zero, size: size),
            styleMask: styleMask,
            backing: .buffered,
            defer: false
        )
        window.title = L10n.string("Welcome")
        window.titleVisibility = .hidden
        window.titlebarAppearsTransparent = true
        window.isMovableByWindowBackground = true
        window.isReleasedWhenClosed = false
        window.isRestorable = false
        if effectiveMode == .firstLaunch {
            window.standardWindowButton(.closeButton)?.isHidden = true
            window.standardWindowButton(.closeButton)?.isEnabled = false
        }
        window.standardWindowButton(.miniaturizeButton)?.isHidden = true
        window.standardWindowButton(.zoomButton)?.isHidden = true
        window.contentView = containerView
        window.contentMinSize = size
        window.contentMaxSize = size
        window.setContentSize(size)
        window.center()
        window.delegate = self

        self.window = window
        isFirstLaunchActive = (effectiveMode == .firstLaunch)
        installWindowGuardIfNeeded()

        window.makeKeyAndOrderFront(nil)
        NSApp.activate(ignoringOtherApps: true)
    }

    func bringToFront() {
        guard let window else { return }
        if window.isMiniaturized {
            window.deminiaturize(nil)
        }
        window.makeKeyAndOrderFront(nil)
        NSApp.activate(ignoringOtherApps: true)
    }

    private func installWindowGuardIfNeeded() {
        removeWindowGuard()
        guard isFirstLaunchActive else { return }
        windowGuardObserver = NotificationCenter.default.addObserver(
            forName: NSWindow.didBecomeKeyNotification,
            object: nil,
            queue: .main
        ) { [weak self] notification in
            MainActor.assumeIsolated {
                guard let self, let keyWindow = notification.object as? NSWindow else { return }
                self.enforceFirstLaunchFocusIfNeeded(keyWindow: keyWindow)
            }
        }
    }

    private func removeWindowGuard() {
        if let observer = windowGuardObserver {
            NotificationCenter.default.removeObserver(observer)
            windowGuardObserver = nil
        }
    }

    private func enforceFirstLaunchFocusIfNeeded(keyWindow: NSWindow) {
        guard isFirstLaunchActive, let onboardingWindow = window else { return }
        guard keyWindow !== onboardingWindow else { return }
        // Allow system panels and sheets (e.g. NSOpenPanel for Safari bookmark access, NSAlert).
        if keyWindow is NSPanel || keyWindow.sheetParent != nil {
            return
        }

        let isSettings = keyWindow.identifier?.rawValue.contains("settings") == true
            || keyWindow.title == "Settings"
            || keyWindow.title == L10n.string("Settings")
        let appDelegate = AppDelegate.shared ?? (NSApp.delegate as? AppDelegate)
        let isBrowser = appDelegate?.isBrowserWindow(keyWindow) == true
        guard isSettings || isBrowser else { return }

        keyWindow.orderOut(nil)
        DispatchQueue.main.async { [weak self, weak keyWindow] in
            guard let self, self.isFirstLaunchActive else { return }
            keyWindow?.close()
            self.bringToFront()
        }
    }

    private func finishAndClose(preferredContainerID: UUID?) {
        guard !didFinishCallback else { return }
        didFinishCallback = true
        isFirstLaunchActive = false
        removeWindowGuard()

        let callback = completionHandler
        completionHandler = nil
        currentViewModel = nil
        let targetWindow = window
        window = nil
        targetWindow?.delegate = nil
        targetWindow?.close()

        callback?(preferredContainerID)
    }

    func windowShouldClose(_ sender: NSWindow) -> Bool {
        if launchMode == .firstLaunch, !didFinishCallback {
            return false
        }
        return true
    }

    func windowWillClose(_ notification: Notification) {
        guard !didFinishCallback else { return }
        didFinishCallback = true

        currentViewModel?.cancelBootstrap()
        currentViewModel = nil

        let closedMode = launchMode
        isFirstLaunchActive = false
        removeWindowGuard()

        let callback = completionHandler
        completionHandler = nil
        window = nil

        // Never mark onboarding completed or open a browser window if first-launch
        // onboarding closes unexpectedly (e.g. Cmd+Q termination before completion).
        guard closedMode != .firstLaunch else { return }
        callback?(nil)
    }
}
