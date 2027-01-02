import AppKit
import Combine
#if DEBUG && canImport(Inject)
import Inject
#endif
import SwiftData
import SwiftUI

struct SidebarView: View {
    @Environment(\.windowServices) private var windowServices

    var body: some View {
        if let services = windowServices {
            IsolatedSidebarContentView(services: services)
        } else {
            StandaloneSidebarContentView()
        }
    }
}

/// Standalone fallback used by unit tests/previews that inject individual `@EnvironmentObject`s
/// without a `WindowServicesHost`.
private struct StandaloneSidebarContentView: View {
    @EnvironmentObject var tabManager: TabManager
    @EnvironmentObject var historyManager: HistoryManager
    @EnvironmentObject var downloadManager: DownloadManager
    @EnvironmentObject var appState: AppState
    @EnvironmentObject var privacyMode: PrivacyMode
    @EnvironmentObject var media: MediaController
    @EnvironmentObject var sidebarManager: SidebarManager
    @EnvironmentObject var toolbarManager: ToolbarManager

    var body: some View {
        SidebarBodyView(
            tabManager: tabManager,
            historyManager: historyManager,
            downloadManager: downloadManager,
            appState: appState,
            privacyMode: privacyMode,
            media: media,
            sidebarManager: sidebarManager,
            toolbarManager: toolbarManager,
            windowServices: nil,
            activeContainerID: tabManager.activeContainer?.id,
            isShowingDownloads: downloadManager.isShowingDownloadsHistory,
            rawContainers: tabManager.orderedContainers
        )
    }
}

/// Production shell sidebar: takes `WindowServicesHost` as a plain reference and subscribes ONLY
/// to `activeContainer?.id`, `orderedContainers`, and `isShowingDownloadsHistory` so unrelated
/// `AppState` (Launcher/URLBar/Find), `TabManager` (`activeTab`), `MediaController` (1Hz playback ticks),
/// `DownloadManager` progress, or SwiftData `Tab` saves never invalidate `SidebarView` or `NSPageView`.
private struct IsolatedSidebarContentView: View {
    let services: WindowServicesHost

    @State private var activeContainerID: UUID?
    @State private var isShowingDownloads: Bool
    @State private var rawContainers: [TabContainer]

    init(services: WindowServicesHost) {
        self.services = services
        _activeContainerID = State(initialValue: services.tabManager.activeContainer?.id)
        _isShowingDownloads = State(initialValue: services.downloadManager.isShowingDownloadsHistory)
        _rawContainers = State(initialValue: services.tabManager.orderedContainers)
    }

    var body: some View {
        SidebarBodyView(
            tabManager: services.tabManager,
            historyManager: services.historyManager,
            downloadManager: services.downloadManager,
            appState: services.appState,
            privacyMode: services.privacyMode,
            media: services.mediaController,
            sidebarManager: services.sidebarManager,
            toolbarManager: services.toolbarManager,
            windowServices: services,
            activeContainerID: activeContainerID,
            isShowingDownloads: isShowingDownloads,
            rawContainers: rawContainers
        )
        .onReceive(services.tabManager.$activeContainer.map(\.?.id).removeDuplicates()) { nextID in
            if activeContainerID != nextID {
                activeContainerID = nextID
            }
        }
        .onReceive(services.tabManager.$orderedContainers) { nextContainers in
            if rawContainers.count != nextContainers.count
                || zip(rawContainers, nextContainers).contains(where: { $0.id != $1.id })
            {
                rawContainers = nextContainers
            }
        }
        .onReceive(services.downloadManager.$isShowingDownloadsHistory.removeDuplicates()) { showing in
            if isShowingDownloads != showing {
                isShowingDownloads = showing
            }
        }
    }
}

private struct SidebarBodyView: View {
    let tabManager: TabManager
    let historyManager: HistoryManager
    let downloadManager: DownloadManager
    let appState: AppState
    let privacyMode: PrivacyMode
    let media: MediaController
    let sidebarManager: SidebarManager
    let toolbarManager: ToolbarManager
    let windowServices: WindowServicesHost?
    let activeContainerID: UUID?
    let isShowingDownloads: Bool
    let rawContainers: [TabContainer]

    @Environment(\.openWindow) private var openWindow
    @Environment(\.theme) private var theme
    @Environment(\.window) var window: NSWindow?

    @State private var spaceOrder: [UUID] = SettingsStore.shared.spaceOrder
    @State private var sidebarWidth: CGFloat = SidebarManager.minSidebarWidth

    private var containers: [TabContainer] {
        SettingsStore.sortedContainers(rawContainers, order: spaceOrder)
    }

    #if DEBUG && canImport(Inject)
    @ObserveInjection var inject
    #endif

    /// Downloads transition state
    @State private var dragOffset: CGFloat = 0
    @State private var keepDownloadsMounted = false
    @State private var unmountDownloadsWorkItem: DispatchWorkItem?

    private var selectedContainerIndex: Binding<Int> {
        Binding(
            get: {
                guard let activeContainerID else { return 0 }
                return containers.firstIndex { $0.id == activeContainerID } ?? 0
            },
            set: { newIndex in
                guard newIndex >= 0, newIndex < containers.count else { return }
                tabManager.activateContainer(containers[newIndex])
            }
        )
    }

    var body: some View {
        let width = max(sidebarWidth, 1)
        let isDownloadsActive = isShowingDownloads || dragOffset != 0 || keepDownloadsMounted
        let progress = isDownloadsActive ? transitionProgress(for: width) : 0

        ZStack(alignment: .leading) {
            // Spaces / NSPageView — hit-testing disabled while downloads is open (see NSPageView)
            // so it stays visible for the push-back transition without stealing clicks.
            // Swipe-to-enter downloads only; do NOT put DragGesture on DownloadsHistoryView
            // (it steals the Spaces button tap on macOS SwiftUI).
            spacesContent
                .frame(maxWidth: .infinity, maxHeight: .infinity)
                .offset(x: isDownloadsActive ? width * 0.12 * progress : 0)
                .scaleEffect(isDownloadsActive ? (CGFloat(1.0) - 0.06 * progress) : 1.0, anchor: .center)
                .opacity(isDownloadsActive ? (CGFloat(1.0) - 0.5 * progress) : 1.0)
                .allowsHitTesting(progress < 0.5)
                .simultaneousGesture(downloadsNavigationGesture(width: width))

            // Downloads history - mounted on demand while preserving the exact slide transition
            if isDownloadsActive {
                DownloadsHistoryView()
                    .frame(width: width)
                    .offset(x: -width + width * progress)
                    .shadow(color: .black.opacity(0.08 * Double(progress)), radius: 8, x: 4, y: 0)
                    .allowsHitTesting(progress >= 0.5)
                    .transition(.asymmetric(insertion: .offset(x: -width), removal: .identity))
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .clipped()
        .onGeometryChange(for: CGFloat.self) { proxy in
            proxy.size.width
        } action: { _, newWidth in
            if newWidth > 0, abs(newWidth - sidebarWidth) >= 1.0 {
                sidebarWidth = newWidth
            }
        }
        .onChange(of: isShowingDownloads) { _, showing in
            syncDownloadsMountState(showing: showing, dragOffset: dragOffset)
        }
        .onChange(of: dragOffset) { _, offset in
            syncDownloadsMountState(showing: isShowingDownloads, dragOffset: offset)
        }
        .onReceive(NotificationCenter.default.publisher(for: .openSettingsWindow)) { note in
            let targetWindow = note.object as? NSWindow
            if let targetWindow, targetWindow !== window {
                return
            }
            if targetWindow == nil, window !== NSApp.keyWindow {
                return
            }
            openWindow(id: "settings")
        }
        .onReceive(SettingsStore.shared.$spaceOrder.removeDuplicates()) { nextOrder in
            if spaceOrder != nextOrder {
                spaceOrder = nextOrder
            }
        }
        .enableInjectionIfDebug()
    }

    private func syncDownloadsMountState(showing: Bool, dragOffset: CGFloat) {
        if showing || dragOffset != 0 {
            unmountDownloadsWorkItem?.cancel()
            unmountDownloadsWorkItem = nil
            if !keepDownloadsMounted {
                keepDownloadsMounted = true
            }
        } else if keepDownloadsMounted {
            unmountDownloadsWorkItem?.cancel()
            let item = DispatchWorkItem {
                keepDownloadsMounted = false
            }
            unmountDownloadsWorkItem = item
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.5, execute: item)
        }
    }

    /// Computes transition progress (0 = spaces visible, 1 = downloads visible)
    /// incorporating both the boolean state and any interactive drag offset.
    private func transitionProgress(for width: CGFloat) -> CGFloat {
        let base: CGFloat = isShowingDownloads ? 1.0 : 0.0
        // dragOffset > 0 means dragging right (toward spaces), < 0 means dragging left (toward downloads)
        let dragContribution = -dragOffset / max(width, 1)
        return min(1, max(0, base + dragContribution))
    }

    // MARK: - Gesture

    /// Handles swipe-to-dismiss (right swipe when in downloads) and
    /// swipe-to-enter (left swipe from first container).
    private func downloadsNavigationGesture(width: CGFloat) -> some Gesture {
        DragGesture(minimumDistance: 30)
            .onChanged { value in
                if isShowingDownloads {
                    // Swipe right to dismiss downloads
                    if value.translation.width > 0 {
                        dragOffset = value.translation.width
                    }
                } else if selectedContainerIndex.wrappedValue == 0 {
                    // Swipe left from first container to show downloads
                    if value.translation.width < 0 {
                        dragOffset = value.translation.width
                    }
                }
            }
            .onEnded { value in
                let threshold = width * 0.25
                if isShowingDownloads {
                    if value.translation.width > threshold
                        || value.predictedEndTranslation.width > threshold * 2
                    {
                        withAnimation(.spring(response: 0.45, dampingFraction: 0.88)) {
                            downloadManager.isShowingDownloadsHistory = false
                            dragOffset = 0
                        }
                    } else {
                        withAnimation(.spring(response: 0.35, dampingFraction: 0.9)) {
                            dragOffset = 0
                        }
                    }
                } else if selectedContainerIndex.wrappedValue == 0 {
                    if -value.translation.width > threshold
                        || -value.predictedEndTranslation.width > threshold * 2
                    {
                        withAnimation(.spring(response: 0.45, dampingFraction: 0.88)) {
                            downloadManager.isShowingDownloadsHistory = true
                            dragOffset = 0
                        }
                    } else {
                        withAnimation(.spring(response: 0.35, dampingFraction: 0.9)) {
                            dragOffset = 0
                        }
                    }
                } else {
                    dragOffset = 0
                }
            }
    }

    // MARK: - Spaces Content

    private var spacesContent: some View {
        // Keep top header and bottom Space switcher outside NSPageView so they stay
        // fixed while swiping between Spaces, with only the tab list sliding horizontally.
        // AppKit NSPageView ignores SwiftUI allowsHitTesting — disable hits while
        // DownloadsHistoryView is up or its sibling overlay buttons stay dead.
        VStack(spacing: 0) {
            SidebarTopChromeSlot(appState: appState)
                .zIndex(1)

            NSPageView(
                selection: selectedContainerIndex,
                pageObjects: containers,
                idKeyPath: \.id.uuidString,
                isHitTestingEnabled: !isShowingDownloads
            ) { container in
                ContainerView(
                    container: container,
                    selectedContainer: container.name,
                    containers: containers
                )
                .padding(.horizontal, 10)
                .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .top)
                .environment(\.windowServices, windowServices)
                .environmentObject(tabManager)
                .environmentObject(historyManager)
                .environmentObject(downloadManager)
                .environmentObject(appState)
                .environmentObject(privacyMode)
                .environmentObject(toolbarManager)
                .environmentObject(media)
                .environmentObject(sidebarManager)
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)
            .clipped()
            .zIndex(0)

            sidebarBottomChrome
                .zIndex(2)
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .background(
            Color.clear
                .contentShape(Rectangle())
                .onTapGesture(count: 2) {
                    toggleMaximizeWindow()
                }
        )
    }

    private var sidebarBottomChrome: some View {
        VStack(alignment: .leading, spacing: 0) {
            SidebarDockedMediaContainer(window: window)

            if !privacyMode.isPrivate {
                HStack(spacing: 4) {
                    DownloadsWidget()
                    ContainerSwitcher(onContainerSelected: onContainerSelected)
                    NewContainerButton()
                }
                .padding(.horizontal, 10)
                .padding(.top, 6)
            } else if containers.count > 1 {
                VStack(spacing: 6) {
                    Rectangle()
                        .fill(theme.foreground.opacity(0.06))
                        .frame(height: 1)
                        .padding(.horizontal, 10)
                    HStack(spacing: 4) {
                        ContainerSwitcher(onContainerSelected: onContainerSelected)
                    }
                    .padding(.horizontal, 10)
                }
                .padding(.top, 4)
            }
        }
        .padding(.bottom, 10)
        .frame(maxWidth: .infinity)
    }

    private func onContainerSelected(container: TabContainer) {
        // Avoid animating the Space page turn together with sidebar geometry —
        // the strip animation was collapsing the PiP dock slot to the top.
        tabManager.activateContainer(container)
    }

    private func toggleMaximizeWindow() {
        window?.toggleMaximized()
    }
}

/// Isolates top-chrome visibility (`isFullscreen`, `sidebarPosition`, `isToolbarHidden`)
/// so unrelated `AppState` flags (`showLauncher`, `isURLBarEditing`, `showFinderIn`) never
/// re-evaluate `SidebarView` or `NSPageView`.
private struct SidebarTopChromeSlot: View {
    let appState: AppState
    @EnvironmentObject private var sidebarManager: SidebarManager
    @EnvironmentObject private var toolbarManager: ToolbarManager
    @State private var isFullscreen: Bool

    init(appState: AppState) {
        self.appState = appState
        _isFullscreen = State(initialValue: appState.isFullscreen)
    }

    private var showsSidebarHeader: Bool {
        if sidebarManager.sidebarPosition == .secondary, !toolbarManager.isToolbarHidden {
            return false
        }
        if isFullscreen, !toolbarManager.isToolbarHidden {
            return false
        }
        return true
    }

    var body: some View {
        Group {
            if showsSidebarHeader {
                SidebarHeader(isFullscreen: isFullscreen)
            } else {
                Spacer().frame(height: 8)
            }
        }
        .padding(.top, showsSidebarHeader ? 4 : 0)
        .frame(maxWidth: .infinity)
        .onReceive(appState.$isFullscreen.removeDuplicates()) { next in
            if isFullscreen != next {
                isFullscreen = next
            }
        }
    }
}

/// Isolates media session observation inside the bottom sidebar slot so 1Hz video/audio
/// ticks never re-evaluate `SidebarView` or `NSPageView`, and tab switches never evaluate
/// when no media is active.
private struct SidebarDockedMediaContainer: View {
    @EnvironmentObject private var media: MediaController
    let window: NSWindow?

    var body: some View {
        if media.isVisible {
            SidebarDockedMediaActiveContainer(media: media, window: window)
        }
    }
}

private struct SidebarDockedMediaActiveContainer: View {
    @ObservedObject var media: MediaController
    @EnvironmentObject private var tabManager: TabManager
    let window: NSWindow?

    private var shouldShowMediaWidget: Bool {
        let activeId = tabManager.activeTab?.id
        let others = media.visibleSessions.filter { session in
            guard let activeId else { return true }
            return session.tabID != activeId
        }
        return !others.isEmpty
    }

    var body: some View {
        if shouldShowMediaWidget {
            DockedMediaSlotView(layoutState: media.layoutState, window: window)
                .padding(.horizontal, 10)
        }
    }
}

private struct DockedMediaSlotView: View {
    @ObservedObject var layoutState: MediaPiPLayoutState
    let window: NSWindow?

    var body: some View {
        let windowSize = window?.contentView?.bounds.size ?? .zero
        Group {
            if layoutState.isFloating {
                Color.clear
                    .frame(height: 0)
            } else {
                GlobalMediaPlayer(layoutState: layoutState, containerSize: windowSize)
                    .frame(maxWidth: .infinity)
            }
        }
        .background(
            DockedMediaWindowFrameReporter { frame in
                updateDockedFrame(frame)
            }
        )
    }

    private func updateDockedFrame(_ frame: CGRect) {
        // During NSPageView container transitions the tab strip can briefly collapse
        // and report the media slot near the sidebar header — ignore those glitches.
        if let windowHeight = window?.contentView?.bounds.height, windowHeight > 100 {
            let isTransientTopJump = frame.minY < windowHeight * 0.40 && frame.height < windowHeight * 0.45
            if isTransientTopJump, layoutState.dockedFrameInWindow.width > 10 {
                return
            }
        }

        if layoutState.isFloating {
            let expectedHeight = max(1, layoutState.measuredDockedHeight)
            layoutState.dockedFrameInWindow = CGRect(
                x: frame.minX,
                y: frame.maxY - expectedHeight,
                width: frame.width,
                height: expectedHeight
            )
        } else {
            layoutState.dockedFrameInWindow = frame
        }
    }
}

/// Reports this view's frame in top-left `window.contentView` coordinates even when
/// `SidebarView` is hosted inside its own AppKit `NSHostingController`.
private struct DockedMediaWindowFrameReporter: NSViewRepresentable {
    let onFrameChange: (CGRect) -> Void

    func makeNSView(context: Context) -> FrameReportingNSView {
        let view = FrameReportingNSView()
        view.onFrameChange = onFrameChange
        return view
    }

    func updateNSView(_ nsView: FrameReportingNSView, context: Context) {
        nsView.onFrameChange = onFrameChange
        nsView.reportIfNeeded()
    }

    final class FrameReportingNSView: NSView {
        var onFrameChange: ((CGRect) -> Void)?
        private var lastReportedFrame: CGRect = .zero

        override func viewDidMoveToWindow() {
            super.viewDidMoveToWindow()
            reportIfNeeded()
        }

        override func layout() {
            super.layout()
            reportIfNeeded()
        }

        override func setFrameSize(_ newSize: NSSize) {
            super.setFrameSize(newSize)
            reportIfNeeded()
        }

        func reportIfNeeded() {
            guard let contentView = window?.contentView else { return }
            let rectInTarget = convert(bounds, to: contentView)
            // NSHostingView contentViews are often flipped; only invert for bottom-left spaces.
            let topLeftY = contentView.isFlipped
                ? rectInTarget.minY
                : contentView.bounds.height - rectInTarget.maxY
            let topLeftFrame = CGRect(
                x: rectInTarget.minX,
                y: topLeftY,
                width: rectInTarget.width,
                height: rectInTarget.height
            )
            guard topLeftFrame.width > 0, topLeftFrame != lastReportedFrame else { return }
            lastReportedFrame = topLeftFrame
            DispatchQueue.main.async { [weak self] in
                self?.onFrameChange?(topLeftFrame)
            }
        }
    }
}
