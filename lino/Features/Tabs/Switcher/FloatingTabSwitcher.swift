import Combine
import SwiftUI

struct TabSnapshot {
    let image: NSImage
    let url: String
    let capturedAt: CFAbsoluteTime
}

private final class TabSwitcherSnapshotBox {
    let snapshot: TabSnapshot
    init(_ snapshot: TabSnapshot) { self.snapshot = snapshot }
}

enum TabSwitcherSnapshotCache {
    private static let shared: NSCache<NSUUID, TabSwitcherSnapshotBox> = {
        let cache = NSCache<NSUUID, TabSwitcherSnapshotBox>()
        cache.countLimit = 12
        return cache
    }()

    static let freshTTL: CFAbsoluteTime = 10.0

    static func snapshot(for tabID: UUID) -> TabSnapshot? {
        shared.object(forKey: tabID as NSUUID)?.snapshot
    }

    static func store(_ snapshot: TabSnapshot, for tabID: UUID) {
        shared.setObject(TabSwitcherSnapshotBox(snapshot), forKey: tabID as NSUUID)
    }

    static func clear() {
        shared.removeAllObjects()
    }
}

struct FloatingTabSwitcher: View {
    @EnvironmentObject var tabManager: TabManager
    @EnvironmentObject var appState: AppState
    @EnvironmentObject var keyModifierListener: KeyModifierListener
    @Environment(\.theme) var theme

    @State private var focusedTab: Tab.ID?
    @State private var displayedTabs: [Tab] = []
    @State private var tabSnapshots: [Tab: TabSnapshot] = [:]
    @State private var isLoadingSnapshots = false
    @State private var mouseHasMoved = false
    @State private var mouseMonitor: Any?
    @State private var isVisible = false

    // MARK: - Constants

    private enum Constants {
        static let previewWidth: CGFloat = 200
        static let previewHeight: CGFloat = 125
        static let maxTabsToShow = 5
        static let cornerRadius: CGFloat = 10
        static let containerCornerRadius: CGFloat = 32
    }

    var body: some View {
        ZStack {
            backgroundOverlay
            tabSwitcherContainer
                .scaleEffect(isVisible ? 1.0 : 0.96)
                .opacity(isVisible ? 1.0 : 0.0)
        }
        .onExitCommand {
            closeFloatingTabSwitch()
        }
        .onAppear {
            keyModifierListener.beginMonitoringModifiers()
            let tabs = computeRecentTabs()
            displayedTabs = tabs
            preloadSnapshots(for: tabs)
            if !tabs.isEmpty {
                let to = tabs.count == 1 ? 0 : 1
                focusedTab = tabs[to].id
            }
            startMouseMonitor()
            withAnimation(.spring(response: 0.22, dampingFraction: 0.88)) {
                isVisible = true
            }
        }
        .onDisappear {
            keyModifierListener.endMonitoringModifiers()
            stopMouseMonitor()
        }
        .onChange(of: appState.isFloatingTabSwitchVisible) { _, isVisible in
            if isVisible {
                let tabs = computeRecentTabs()
                displayedTabs = tabs
                preloadSnapshots(for: tabs)
                if !tabs.isEmpty {
                    let to = tabs.count == 1 ? 0 : 1
                    focusedTab = tabs[to].id
                }
                startMouseMonitor()
            } else {
                stopMouseMonitor()
            }
        }
        .onChange(of: keyModifierListener.modifierFlags) { _, newFlags in
            handleModifierChange(newFlags)
        }
    }

    // MARK: - View Components

    private var backgroundOverlay: some View {
        Color.black.opacity(0.3)
            .ignoresSafeArea()
            .frame(maxWidth: .infinity, maxHeight: .infinity)
            .contentShape(Rectangle())
            .opacity(isVisible ? 1.0 : 0.0)
            .onTapGesture {
                closeFloatingTabSwitch()
            }
    }

    private var tabSwitcherContainer: some View {
        let tabs = displayedTabs
        return HStack(spacing: 12) {
            if tabManager.activeContainer != nil {
                if tabs.isEmpty {
                    ZStack {
                        RoundedRectangle(cornerRadius: Constants.cornerRadius, style: .continuous)
                            .fill(Color.gray.opacity(0.1))
                            .frame(width: Constants.previewWidth, height: Constants.previewHeight)

                        Text("There are no active tabs")
                            .font(.system(size: 12))
                            .foregroundColor(.secondary)
                    }

                } else {
                    ForEach(tabs, id: \.id) { tab in
                        tabPreviewItem(for: tab)
                    }
                }
            }
        }
        .padding(.horizontal, 20)
        .padding(.vertical, 18)
        .background(BlurEffectView(material: .popover, blendingMode: .withinWindow))
        .background(theme.background.opacity(0.3))
        .cornerRadius(Constants.containerCornerRadius)
        .shadow(color: theme.primary.opacity(0.07), radius: 16, x: 0, y: 12)
        .background(keyboardHandler)
        .overlay(containerBorder)
    }

    private func tabPreviewItem(for tab: Tab) -> some View {
        Group {
            if tab.isWebViewReady {
                readyTabView(for: tab)
            } else {
                loadingTabView
            }
        }
        .animation(.easeOut(duration: 0.14), value: focusedTab)
    }

    private func readyTabView(for tab: Tab) -> some View {
        VStack(alignment: .leading, spacing: 12) {
            tabPreviewImage(for: tab)

            tabTitleBar(for: tab)
                .opacity(focusedTab == tab.id ? 1 : 0)
        }
        .frame(width: Constants.previewWidth, alignment: .leading)
        .padding(.horizontal, 4)
        .onHover { isHovered in
            if isHovered, mouseHasMoved {
                focusedTab = tab.id
            }
        }
        .onTapGesture {
            activateTab(tab)
        }
    }

    @ViewBuilder
    private func tabPreviewImage(for tab: Tab) -> some View {
        if let snapshot = tabSnapshots[tab] {
            Image(nsImage: snapshot.image)
                .resizable()
                .aspectRatio(contentMode: .fill)
                .frame(width: Constants.previewWidth, height: Constants.previewHeight)
                .clipped()
                .cornerRadius(Constants.cornerRadius)
                .overlay(focusBorder(for: tab))
        } else {
            RoundedRectangle(cornerRadius: Constants.cornerRadius, style: .continuous)
                .fill(Color.gray.opacity(0.3))
                .frame(width: Constants.previewWidth, height: Constants.previewHeight)
                .overlay(focusBorder(for: tab))
        }
    }

    private func focusBorder(for tab: Tab) -> some View {
        RoundedRectangle(cornerRadius: Constants.cornerRadius, style: .continuous)
            .stroke(
                focusedTab == tab.id ? theme.invertedSolidWindowBackgroundColor : Color.clear,
                lineWidth: 2
            )
    }

    private func tabTitleBar(for tab: Tab) -> some View {
        HStack(spacing: 8) {
            FavIcon(
                isWebViewReady: tab.isWebViewReady,
                favicon: tab.favicon,
                faviconLocalFile: tab.faviconLocalFile,
                textColor: theme.foreground,
                isPlayingMedia: tab.isPlayingMedia
            )
            .frame(width: 16, height: 16)

            Text(tab.title)
                .font(.system(size: 12))
                .foregroundColor(theme.foreground)
                .lineLimit(1)
                .truncationMode(.tail)
        }
    }

    private var loadingTabView: some View {
        ZStack {
            RoundedRectangle(cornerRadius: Constants.cornerRadius, style: .continuous)
                .fill(Color.gray)
                .frame(width: Constants.previewWidth, height: Constants.previewHeight)

            ProgressView()
                .frame(width: 24, height: 24)
        }
    }

    private var keyboardHandler: some View {
        KeyCaptureView(onKeyDown: { event in
            if event.modifierFlags.contains([.control, .shift]) {
                focusPreviousTab()
            } else if event.modifierFlags.contains(.control) {
                focusNextTab()
                preWarmSnapshotsIfNeeded()
            }
        })
    }

    private var containerBorder: some View {
        RoundedRectangle(cornerRadius: Constants.containerCornerRadius, style: .continuous)
            .stroke(Color(.separatorColor), lineWidth: 1.5)
    }

    // MARK: - Computed Properties

    private func computeRecentTabs() -> [Tab] {
        guard let activeContainer = tabManager.activeContainer else { return [] }
        return activeContainer.tabs
            .filter(\.isWebViewReady)
            .sorted { (lhs: Tab, rhs: Tab) in
                (lhs.lastAccessedAt ?? Date()) > (rhs.lastAccessedAt ?? Date())
            }
            .prefix(Constants.maxTabsToShow)
            .map { $0 }
    }

    // MARK: - Methods

    private func focusNextTab() {
        let tabs = displayedTabs
        guard !tabs.isEmpty else { return }
        guard let currentFocusedTab = focusedTab,
              let currentIndex = tabs.firstIndex(where: { $0.id == currentFocusedTab })
        else {
            focusedTab = tabs.first?.id
            return
        }

        let nextIndex = (currentIndex + 1) % tabs.count
        focusedTab = tabs[nextIndex].id
    }

    private func focusPreviousTab() {
        let tabs = displayedTabs
        guard !tabs.isEmpty else { return }
        guard let currentFocusedTab = focusedTab,
              let currentIndex = tabs.firstIndex(where: { $0.id == currentFocusedTab })
        else {
            focusedTab = tabs.first?.id
            return
        }

        let previousIndex = (currentIndex - 1 + tabs.count) % tabs.count
        focusedTab = tabs[previousIndex].id
    }

    private func activateTab(_ tab: Tab) {
        tabManager.activateTab(tab)
        closeFloatingTabSwitch()
    }

    private func handleModifierChange(_ newFlags: NSEvent.ModifierFlags) {
        guard !newFlags.contains(.control) else { return }

        if let focusedTabId = focusedTab,
           let tab = displayedTabs.first(where: { $0.id == focusedTabId })
        {
            tabManager.activateTab(tab)
        }
        closeFloatingTabSwitch()
    }

    private func preWarmSnapshotsIfNeeded() {
        let tabs = displayedTabs
        if !isLoadingSnapshots, tabSnapshots.count < tabs.count {
            preloadSnapshots(for: tabs)
        }
    }

    private func preloadSnapshots(for tabs: [Tab]? = nil) {
        let targetTabs = tabs ?? displayedTabs
        let now = CFAbsoluteTimeGetCurrent()
        var seeded: [Tab: TabSnapshot] = [:]
        var staleTabs: [(Tab, String)] = []

        for tab in targetTabs where tab.isWebViewReady {
            let currentURL = tab.currentPageURL?.absoluteString ?? ""
            if let existing = tabSnapshots[tab] ?? TabSwitcherSnapshotCache.snapshot(for: tab.id) {
                seeded[tab] = existing
                if !tab.isFrozen, existing.url != currentURL || (now - existing.capturedAt) > TabSwitcherSnapshotCache.freshTTL {
                    staleTabs.append((tab, currentURL))
                }
            } else if !tab.isFrozen {
                staleTabs.append((tab, currentURL))
            }
        }
        tabSnapshots = seeded

        guard !staleTabs.isEmpty, !isLoadingSnapshots else { return }
        isLoadingSnapshots = true

        // Defer live WebKit snapshot IPC past the initial reveal spring so opening Ctrl+Tab never hitches.
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.12) {
            guard appState.isFloatingTabSwitchVisible else {
                self.isLoadingSnapshots = false
                return
            }
            let snapshotGroup = DispatchGroup()
            for (tab, currentURL) in staleTabs {
                snapshotGroup.enter()
                self.takeSnapshot(for: tab, url: currentURL, group: snapshotGroup)
            }
            snapshotGroup.notify(queue: .main) {
                self.isLoadingSnapshots = false
            }
        }
    }

    private func takeSnapshot(for tab: Tab, url: String, group: DispatchGroup) {
        guard tab.browserPage != nil else {
            group.leave()
            return
        }
        let config = createSnapshotConfiguration(for: tab)
        tab.takeSnapshot(configuration: config) { image, _ in
            guard let image else {
                group.leave()
                return
            }
            let snap = TabSnapshot(image: image, url: url, capturedAt: CFAbsoluteTimeGetCurrent())
            TabSwitcherSnapshotCache.store(snap, for: tab.id)
            DispatchQueue.main.async {
                self.tabSnapshots[tab] = snap
                group.leave()
            }
        }
    }

    private func createSnapshotConfiguration(for tab: Tab) -> BrowserSnapshotConfiguration {
        BrowserSnapshotConfiguration(rect: nil, afterScreenUpdates: false, snapshotWidth: 480)
    }

    private func startMouseMonitor() {
        stopMouseMonitor()
        mouseHasMoved = false
        mouseMonitor = NSEvent.addLocalMonitorForEvents(matching: .mouseMoved) { event in
            mouseHasMoved = true
            if let monitor = mouseMonitor {
                NSEvent.removeMonitor(monitor)
                mouseMonitor = nil
            }
            return event
        }
    }

    private func stopMouseMonitor() {
        if let monitor = mouseMonitor {
            NSEvent.removeMonitor(monitor)
            mouseMonitor = nil
        }
    }

    private func closeFloatingTabSwitch() {
        appState.isFloatingTabSwitchVisible = false
    }
}
