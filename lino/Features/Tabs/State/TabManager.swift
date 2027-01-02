import Darwin
import SwiftData
import SwiftUI

// MARK: - Tab Manager

private struct ClosedTabSnapshot {
    let id: UUID
    let containerID: UUID
    let url: URL
    let savedURL: URL?
    let title: String
    let favicon: URL?
    let faviconLocalFile: URL?
    let createdAt: Date
    let lastAccessedAt: Date?
    let type: TabType
    let order: Int
    let backgroundColorHex: String
    let isPrivate: Bool

    init(tab: Tab) {
        id = tab.id
        containerID = tab.container.id
        url = tab.url
        savedURL = tab.savedURL
        title = tab.title
        favicon = tab.favicon
        faviconLocalFile = tab.faviconLocalFile
        createdAt = tab.createdAt
        lastAccessedAt = tab.lastAccessedAt
        type = tab.type
        order = tab.order
        backgroundColorHex = tab.backgroundColorHex
        isPrivate = tab.isPrivate
    }
}

struct TabMemoryPolicy: Equatable {
    let normalFreezeIdleSeconds: TimeInterval
    let pinnedFreezeIdleSeconds: TimeInterval
    let maxLiveNormalWebViews: Int
    let maxLivePinnedOrFavWebViews: Int
    let pinnedFavIdleTimeout: TimeInterval
    let backgroundSoftBudgetBytes: UInt64
    let backgroundHardCeilingBytes: UInt64
    let softBudgetMinIdleSeconds: TimeInterval
    let hardCeilingMinIdleSeconds: TimeInterval
    let runawayTabFootprintBytes: UInt64
    let runawayMinIdleSeconds: TimeInterval
    let vmAvailableSoftFloorBytes: UInt64
    let vmAvailableCriticalFloorBytes: UInt64
    let swapSoftCeilingBytes: UInt64
    let swapCriticalCeilingBytes: UInt64

    static func resolve(physicalMemoryGB: UInt64, mode: TabMemoryMode) -> TabMemoryPolicy {
        let mib: UInt64 = 1024 * 1024
        let gib: UInt64 = 1024 * mib
        let is8GB = physicalMemoryGB <= 8
        let is16GB = physicalMemoryGB <= 16
        let is32GB = physicalMemoryGB <= 32

        switch mode {
        case .balanced:
            return TabMemoryPolicy(
                normalFreezeIdleSeconds: 3 * 60,
                pinnedFreezeIdleSeconds: is8GB ? 8 * 60 : 15 * 60,
                maxLiveNormalWebViews: is8GB ? 24 : (is16GB ? 48 : (is32GB ? 80 : 120)),
                maxLivePinnedOrFavWebViews: is8GB ? 16 : (is16GB ? 24 : 36),
                pinnedFavIdleTimeout: is8GB ? 45 * 60 : (is16GB ? 90 * 60 : 180 * 60),
                backgroundSoftBudgetBytes: is8GB ? 900 * mib : (is16GB ? 3 * gib : (is32GB ? 6 * gib : 10 * gib)),
                backgroundHardCeilingBytes: is8GB ? 1400 * mib : (is16GB ? 4500 * mib : (is32GB ? 8500 * mib : 14 * gib)),
                softBudgetMinIdleSeconds: is8GB ? 3 * 60 : 15 * 60,
                hardCeilingMinIdleSeconds: is8GB ? 10 * 60 : 20 * 60,
                runawayTabFootprintBytes: is8GB ? 600 * mib : (is16GB ? 1200 * mib : 1800 * mib),
                runawayMinIdleSeconds: is8GB ? 3 * 60 : 15 * 60,
                vmAvailableSoftFloorBytes: is8GB ? 900 * mib : (is16GB ? 1500 * mib : 2500 * mib),
                vmAvailableCriticalFloorBytes: is8GB ? 350 * mib : (is16GB ? 600 * mib : 1000 * mib),
                swapSoftCeilingBytes: is8GB ? 2500 * mib : 4 * gib,
                swapCriticalCeilingBytes: is8GB ? 4000 * mib : (is16GB ? 8 * gib : 12 * gib)
            )
        case .maxTabs:
            return TabMemoryPolicy(
                normalFreezeIdleSeconds: 5 * 60,
                pinnedFreezeIdleSeconds: is8GB ? 25 * 60 : 30 * 60,
                maxLiveNormalWebViews: is8GB ? 40 : (is16GB ? 80 : (is32GB ? 120 : 160)),
                maxLivePinnedOrFavWebViews: is8GB ? 24 : (is16GB ? 36 : 48),
                pinnedFavIdleTimeout: is8GB ? 90 * 60 : (is16GB ? 180 * 60 : 240 * 60),
                backgroundSoftBudgetBytes: is8GB ? 1800 * mib : (is16GB ? 4500 * mib : (is32GB ? 8 * gib : 12 * gib)),
                backgroundHardCeilingBytes: is8GB ? 2800 * mib : (is16GB ? 6 * gib : (is32GB ? 10 * gib : 16 * gib)),
                softBudgetMinIdleSeconds: is8GB ? 20 * 60 : 30 * 60,
                hardCeilingMinIdleSeconds: 30 * 60,
                runawayTabFootprintBytes: is8GB ? 1000 * mib : (is16GB ? 1800 * mib : 2400 * mib),
                runawayMinIdleSeconds: is8GB ? 20 * 60 : 30 * 60,
                vmAvailableSoftFloorBytes: is8GB ? 650 * mib : (is16GB ? 1100 * mib : 1800 * mib),
                vmAvailableCriticalFloorBytes: is8GB ? 250 * mib : (is16GB ? 450 * mib : 800 * mib),
                swapSoftCeilingBytes: is8GB ? 4 * gib : 6 * gib,
                swapCriticalCeilingBytes: is8GB ? 5500 * mib : 10 * gib
            )
        case .lowMemory:
            return TabMemoryPolicy(
                normalFreezeIdleSeconds: 2 * 60,
                pinnedFreezeIdleSeconds: is8GB ? 5 * 60 : 10 * 60,
                maxLiveNormalWebViews: is8GB ? 14 : (is16GB ? 28 : (is32GB ? 48 : 72)),
                maxLivePinnedOrFavWebViews: is8GB ? 10 : (is16GB ? 16 : 24),
                pinnedFavIdleTimeout: is8GB ? 30 * 60 : (is16GB ? 60 * 60 : 120 * 60),
                backgroundSoftBudgetBytes: is8GB ? 650 * mib : (is16GB ? 2 * gib : (is32GB ? 4 * gib : 6 * gib)),
                backgroundHardCeilingBytes: is8GB ? 1000 * mib : (is16GB ? 2800 * mib : (is32GB ? 5500 * mib : 8 * gib)),
                softBudgetMinIdleSeconds: is8GB ? 2 * 60 : 8 * 60,
                hardCeilingMinIdleSeconds: is8GB ? 6 * 60 : 10 * 60,
                runawayTabFootprintBytes: is8GB ? 450 * mib : (is16GB ? 900 * mib : 1400 * mib),
                runawayMinIdleSeconds: is8GB ? 2 * 60 : 10 * 60,
                vmAvailableSoftFloorBytes: is8GB ? 1300 * mib : (is16GB ? 2200 * mib : 3500 * mib),
                vmAvailableCriticalFloorBytes: is8GB ? 500 * mib : (is16GB ? 900 * mib : 1400 * mib),
                swapSoftCeilingBytes: is8GB ? 1200 * mib : 2500 * mib,
                swapCriticalCeilingBytes: is8GB ? 2800 * mib : 6 * gib
            )
        }
    }
}

enum SystemMemoryPressureState: Equatable {
    case abundant
    case tight
    case critical
}

struct SystemMemorySnapshot: Equatable {
    let kernelPressure: TabManager.MemoryPressureLevel?
    let availableBytes: UInt64?
    let compressorBytes: UInt64?
    let swapUsedBytes: UInt64?

    func pressureState(for policy: TabMemoryPolicy) -> SystemMemoryPressureState {
        if kernelPressure == .critical {
            return .critical
        }
        if let availableBytes, availableBytes < policy.vmAvailableCriticalFloorBytes {
            return .critical
        }
        if let swapUsedBytes, swapUsedBytes >= policy.swapCriticalCeilingBytes {
            if kernelPressure == .warning || (availableBytes ?? 0) < policy.vmAvailableSoftFloorBytes {
                return .critical
            }
        }
        if kernelPressure == .warning {
            return .tight
        }
        if let availableBytes, availableBytes < policy.vmAvailableSoftFloorBytes {
            return .tight
        }
        if let swapUsedBytes, swapUsedBytes >= policy.swapSoftCeilingBytes {
            return .tight
        }
        return .abundant
    }
}

@MainActor
// swiftlint:disable:next type_body_length
class TabManager: ObservableObject {
    @Published var activeContainer: TabContainer?
    @Published var activeTab: Tab? {
        didSet {
            if let id = activeTab?.id {
                mediaController.clearDismissal(for: id)
            }
        }
    }
    @Published private(set) var popupTabChangeVersion: UInt64 = 0
    @Published private(set) var splitLayoutVersion: UInt64 = 0
    /// Containers ordered by `createdAt` ascending. Updated strictly on container CRUD/rename/sync
    /// so `SidebarView` and `ContainerSwitcher` avoid SwiftData `@Query` invalidations on every
    /// `Tab.lastAccessedAt` mutation or deferred `modelContext.save()`.
    @Published private(set) var orderedContainers: [TabContainer] = []
    private var containersChangedObserver: NSObjectProtocol?
    let splitViewStore: SplitViewStore
    let modelContainer: ModelContainer
    let modelContext: ModelContext
    let mediaController: MediaController
    let isPrivateWindow: Bool
    private let persistentModelContainerProvider: () -> ModelContainer?

    var recentTabs: [Tab] {
        guard let container = activeContainer else { return [] }
        let limit = max(0, SettingsStore.shared.maxRecentTabs)
        guard limit > 0 else { return [] }
        let tabs = container.tabs
        if tabs.count <= limit {
            return tabs.sorted { ($0.lastAccessedAt ?? .distantPast) > ($1.lastAccessedAt ?? .distantPast) }
        }
        // O(N * K) partial top-K selection avoids O(N log N) full sort on 100+ tab Spaces.
        var top: [Tab] = []
        top.reserveCapacity(limit)
        for tab in tabs {
            let date = tab.lastAccessedAt ?? .distantPast
            if top.count < limit {
                var insertIdx = top.count
                while insertIdx > 0, (top[insertIdx - 1].lastAccessedAt ?? .distantPast) < date {
                    insertIdx -= 1
                }
                top.insert(tab, at: insertIdx)
            } else if let lastDate = top.last?.lastAccessedAt ?? .distantPast as Date?, date > lastDate {
                var insertIdx = limit - 1
                while insertIdx > 0, (top[insertIdx - 1].lastAccessedAt ?? .distantPast) < date {
                    insertIdx -= 1
                }
                top.insert(tab, at: insertIdx)
                top.removeLast()
            }
        }
        return top
    }

    /// Note: Could be made injectable via init parameter if preferred
    let tabSearchingService: TabSearchingProviding
    weak var defaultHistoryManager: HistoryManager?
    weak var defaultDownloadManager: DownloadManager?
    /// Set true only for in-memory preview sandboxes so activating tabs never spawns WKWebViews.
    var suppressesWebViewCreation: Bool = false

    private var cleanupTimer: Timer?
    private var memoryPressureSource: DispatchSourceMemoryPressure?
    private var lastWarningMemoryPressureAt: Date?
    private var lastCriticalMemoryPressureAt: Date?
    private var deferredSaveWorkItem: DispatchWorkItem?
    private var postSwitchMaintenanceWorkItem: DispatchWorkItem?
    private var cachedContainers: [TabContainer]?

    /// Fast read-only access to the cached Space list, avoiding redundant main-actor SQLite fetches.
    var containersForRead: [TabContainer] {
        cachedContainers ?? fetchContainers()
    }
    private var recentlyClosedTabs: [ClosedTabSnapshot] = []
    private let maxRecentlyClosedTabs = 5
    nonisolated static let physicalMemoryGB: UInt64 = ProcessInfo.processInfo.physicalMemory / (1024 * 1024 * 1024)
    private nonisolated static let balancedPolicy: TabMemoryPolicy = TabMemoryPolicy.resolve(
        physicalMemoryGB: physicalMemoryGB,
        mode: .balanced
    )
    /// Deep-frozen detached WKWebViews sit at 0% CPU and compress cleanly in macOS VM,
    /// allowing generous RAM-scaled live caps while reserving hard eviction for genuine pressure.
    nonisolated static let defaultMaxLiveWebViews: Int = balancedPolicy.maxLiveNormalWebViews
    nonisolated static let defaultMaxLivePinnedOrFavWebViews: Int = balancedPolicy.maxLivePinnedOrFavWebViews
    nonisolated static let defaultPinnedFavIdleTimeout: TimeInterval = balancedPolicy.pinnedFavIdleTimeout
    nonisolated static let runawayTabFootprintBytes: UInt64 = balancedPolicy.runawayTabFootprintBytes
    /// RAM-scaled soft background physical footprint budget enforced when OS memory tightens.
    nonisolated static let backgroundMemoryBudgetBytes: UInt64 = balancedPolicy.backgroundSoftBudgetBytes

    var currentMemoryPolicy: TabMemoryPolicy {
        TabMemoryPolicy.resolve(
            physicalMemoryGB: Self.physicalMemoryGB,
            mode: SettingsStore.shared.tabMemoryMode
        )
    }

    enum MemoryPressureLevel {
        case warning
        case critical
    }

    init(
        modelContainer: ModelContainer,
        modelContext: ModelContext,
        mediaController: MediaController,
        tabSearchingService: TabSearchingProviding = TabSearchingService(),
        startBackgroundMaintenance: Bool = true,
        isPrivateWindow: Bool = false,
        splitViewStore: SplitViewStore? = nil,
        persistentModelContainerProvider: @escaping () -> ModelContainer? = { nil }
    ) {
        self.modelContainer = modelContainer
        self.modelContext = modelContext
        self.mediaController = mediaController
        self.tabSearchingService = tabSearchingService
        self.isPrivateWindow = isPrivateWindow
        let isInMemoryStore = modelContainer.configurations.allSatisfy(\.isStoredInMemoryOnly)
        self.splitViewStore = splitViewStore ?? ((isPrivateWindow || isInMemoryStore) ? SplitViewStore.ephemeral() : SplitViewStore.shared)
        self.persistentModelContainerProvider = persistentModelContainerProvider

        initializeActiveContainerAndTab()

        if !isPrivateWindow {
            containersChangedObserver = NotificationCenter.default.addObserver(
                forName: .tabContainersDidChange,
                object: nil,
                queue: .main
            ) { [weak self] note in
                guard let self, note.object as AnyObject? !== self else { return }
                MainActor.assumeIsolated {
                    self.cachedContainers = nil
                    self.refreshOrderedContainers(broadcast: false)
                }
            }
        }

        if startBackgroundMaintenance {
            // Start automatic cleanup timer (every minute) and memory pressure monitor
            startCleanupTimer()
            startMemoryPressureMonitoring()
            scheduleOrphanedSettingsPruneIfNeeded()
        }
    }

    // MARK: - Public API's

    func search(_ text: String) -> [Tab] {
        tabSearchingService.search(
            text,
            activeContainer: activeContainer,
            modelContext: modelContext
        )
    }

    func bookmarksInActiveContainer() -> [Tab] {
        tabSearchingService.bookmarks(in: activeContainer)
    }

    func openFromEngine(
        engineName: SearchEngineID,
        query: String,
        historyManager: HistoryManager,
        isPrivate: Bool
    ) {
        if let url = SearchEngineService.shared.getSearchURLForEngine(
            engineName: engineName,
            query: query
        ) {
            openTab(url: url, historyManager: historyManager, isPrivate: isPrivate)
        }
    }

    func isActive(_ tab: Tab) -> Bool {
        if let activeTab = self.activeTab {
            return activeTab.id == tab.id
        }
        return false
    }

    // MARK: - Split View API

    /// Active split group containing the focused `activeTab` (only when >= 2 live tabs resolve in the same Space).
    var activeSplitGroup: SplitViewGroup? {
        guard let activeTab else { return nil }
        return resolvedSplitGroup(containing: activeTab)?.group
    }

    /// All currently visible tabs in pane reading order (1 tab normally, 2–4 tabs when in Split View).
    var visibleTabs: [Tab] {
        guard let activeTab else { return [] }
        if let resolved = resolvedSplitGroup(containing: activeTab) {
            return resolved.tabs
        }
        return [activeTab]
    }

    var visibleTabIDs: Set<UUID> {
        Set(visibleTabs.map(\.id))
    }

    func splitGroup(containing tab: Tab) -> SplitViewGroup? {
        resolvedSplitGroup(containing: tab)?.group
    }

    func isTabInSplitView(_ tab: Tab) -> Bool {
        splitGroup(containing: tab) != nil
    }

    private func resolvedSplitGroup(containing tab: Tab) -> (group: SplitViewGroup, tabs: [Tab])? {
        let spaceID = tab.container.id
        guard var group = splitViewStore.group(containing: tab.id, in: spaceID) else {
            return nil
        }
        let tabsByID = Dictionary(uniqueKeysWithValues: tab.container.tabs.map { ($0.id, $0) })
        var cleanedRoot: SplitNode? = group.root
        for leafID in group.tabIDs where tabsByID[leafID] == nil {
            cleanedRoot = cleanedRoot?.removing(leafID)
        }
        guard let validRoot = cleanedRoot, validRoot.paneCount >= 2 else { return nil }
        group.root = validRoot
        let resolved = validRoot.leafTabIDs.compactMap { tabsByID[$0] }
        guard resolved.count >= 2 else { return nil }
        return (group, resolved)
    }

    private func visibleWebContentProcessIDs(using pidProvider: (Tab) -> pid_t? = { $0.browserPage?.webContentProcessID }) -> Set<pid_t> {
        var pids: Set<pid_t> = []
        for tab in visibleTabs {
            if let pid = pidProvider(tab), pid > 0 {
                pids.insert(pid)
            }
        }
        return pids
    }

    private func ensureVisibleSplitPanesReady(for tabs: [Tab], now: Date) {
        for tab in tabs {
            tab.lastAccessedAt = now
            if !suppressesWebViewCreation {
                if !tab.isWebViewReady {
                    tab.isAgentLiteMode = false
                    tab.restoreTransientState(
                        historyManager: tab.historyManager ?? resolvedHistoryManager(),
                        downloadManager: tab.downloadManager ?? resolvedDownloadManager(),
                        tabManager: self,
                        isPrivate: tab.isPrivate
                    )
                } else if tab.isAgentLiteMode {
                    tab.isAgentLiteMode = false
                    if let page = tab.browserPage {
                        page.resumePageIfNeeded()
                        Task { @MainActor in
                            await page.setLiteResourceBlocking(false)
                            page.reload()
                        }
                    }
                } else {
                    tab.browserPage?.resumePageIfNeeded()
                }
                tab.browserPage?.setHidden(false)
                if !tab.colorUpdated {
                    tab.updateHeaderColor()
                }
            }
        }
    }

    /// Pairs two tabs in the exact same Space into a Split View group.
    @discardableResult
    func splitTab(
        _ primaryTab: Tab,
        with secondaryTab: Tab,
        axis: SplitViewAxis = .horizontal,
        insertFirst: Bool = false,
        focusSecondary: Bool = true
    ) -> SplitViewGroup? {
        guard primaryTab.id != secondaryTab.id else { return nil }
        guard primaryTab.container.id == secondaryTab.container.id else { return nil }

        let previousVisible = visibleTabs
        let spaceID = primaryTab.container.id
        let targetFocusTab = focusSecondary ? secondaryTab : primaryTab

        guard let result = splitViewStore.createOrUpdateSplit(
            anchorTabID: primaryTab.id,
            newTabID: secondaryTab.id,
            in: spaceID,
            axis: axis,
            insertFirst: insertFirst,
            focusedTabID: targetFocusTab.id
        ) else {
            return nil
        }

        let now = Date()
        let tabsByID = Dictionary(uniqueKeysWithValues: primaryTab.container.tabs.map { ($0.id, $0) })
        let nextVisible = result.group.tabIDs.compactMap { tabsByID[$0] }
        let nextVisibleIDs = Set(nextVisible.map(\.id))

        for prev in previousVisible where !nextVisibleIDs.contains(prev.id) {
            if !prev.isPlayingMedia, !hasActivePopupTab(for: prev.id) {
                prev.browserPage?.setHidden(true)
            }
            prev.lastAccessedAt = now
        }

        if activeContainer?.id != primaryTab.container.id {
            activeContainer = primaryTab.container
            primaryTab.container.lastAccessedAt = now
        }

        if activeTab?.id != targetFocusTab.id {
            activeTab?.maybeIsActive = false
            activeTab = targetFocusTab
            activeTab?.maybeIsActive = true
        } else {
            activeTab?.maybeIsActive = true
        }

        ensureVisibleSplitPanesReady(for: nextVisible, now: now)
        splitLayoutVersion &+= 1
        scheduleDeferredSave()
        return result.group
    }

    /// Tiles 2–4 tabs in the exact same Space using `preset` (used by sidebar multi-select tiling).
    @discardableResult
    func tileTabs(
        _ tabs: [Tab],
        preset: SplitLayoutPreset = .horizontal
    ) -> SplitViewGroup? {
        guard let first = tabs.first else { return nil }
        let container = first.container
        var uniqueTabs: [Tab] = []
        var seen = Set<UUID>()
        for tab in tabs where tab.container.id == container.id && seen.insert(tab.id).inserted {
            uniqueTabs.append(tab)
            if uniqueTabs.count == SplitViewGroup.maxPanes { break }
        }
        guard uniqueTabs.count >= 2 else { return nil }

        let previousVisible = visibleTabs
        let targetFocusTab = activeTab.flatMap { current in
            uniqueTabs.first(where: { $0.id == current.id })
        } ?? uniqueTabs[0]

        guard let group = splitViewStore.createSplit(
            tabIDs: uniqueTabs.map(\.id),
            in: container.id,
            preset: preset,
            focusedTabID: targetFocusTab.id
        ) else {
            return nil
        }

        let now = Date()
        let nextVisibleIDs = Set(uniqueTabs.map(\.id))
        for prev in previousVisible where !nextVisibleIDs.contains(prev.id) {
            if !prev.isPlayingMedia, !hasActivePopupTab(for: prev.id) {
                prev.browserPage?.setHidden(true)
            }
            prev.lastAccessedAt = now
        }

        if activeContainer?.id != container.id {
            activeContainer = container
            container.lastAccessedAt = now
        }

        if activeTab?.id != targetFocusTab.id {
            activeTab?.maybeIsActive = false
            activeTab = targetFocusTab
            activeTab?.maybeIsActive = true
        } else {
            activeTab?.maybeIsActive = true
        }

        ensureVisibleSplitPanesReady(for: uniqueTabs, now: now)
        splitLayoutVersion &+= 1
        scheduleDeferredSave()
        if !suppressesWebViewCreation {
            enforceLiveWebViewBudget()
        }
        return group
    }

    /// Applies a precision drag-and-drop target (pane edge split, pane center swap/replace, or outer root edge).
    @discardableResult
    func applySplitDrop(
        draggedTab: Tab,
        target: SplitDropTarget
    ) -> SplitViewGroup? {
        guard let activeTab,
              draggedTab.container.id == activeTab.container.id
        else { return nil }

        let container = activeTab.container
        let previousVisible = visibleTabs
        let activeGroupID = activeSplitGroup?.id

        guard let result = splitViewStore.applyDrop(
            draggedTabID: draggedTab.id,
            target: target,
            activeGroupID: activeGroupID,
            activeTabID: activeTab.id,
            in: container.id
        ) else {
            return nil
        }

        let now = Date()
        let tabsByID = Dictionary(uniqueKeysWithValues: container.tabs.map { ($0.id, $0) })
        let nextVisible = result.group.tabIDs.compactMap { tabsByID[$0] }
        let nextVisibleIDs = Set(nextVisible.map(\.id))

        for prev in previousVisible where !nextVisibleIDs.contains(prev.id) {
            if !prev.isPlayingMedia, !hasActivePopupTab(for: prev.id) {
                prev.browserPage?.setHidden(true)
            }
            prev.lastAccessedAt = now
        }

        if activeContainer?.id != container.id {
            activeContainer = container
            container.lastAccessedAt = now
        }

        if self.activeTab?.id != draggedTab.id {
            self.activeTab?.maybeIsActive = false
            self.activeTab = draggedTab
            self.activeTab?.maybeIsActive = true
        } else {
            self.activeTab?.maybeIsActive = true
        }

        ensureVisibleSplitPanesReady(for: nextVisible, now: now)
        splitLayoutVersion &+= 1
        scheduleDeferredSave()
        if !suppressesWebViewCreation {
            enforceLiveWebViewBudget()
        }
        return result.group
    }

    /// Opens a new tab for `url` in `anchorTab`'s Space and pairs it in Split View.
    @discardableResult
    func openURLInSplitView(
        _ url: URL,
        alongside anchorTab: Tab,
        axis: SplitViewAxis = .horizontal,
        insertFirst: Bool = false,
        historyManager: HistoryManager? = nil,
        downloadManager: DownloadManager? = nil,
        focusNewPane: Bool = true
    ) -> Tab? {
        let container = anchorTab.container
        let resolvedHistory = historyManager ?? anchorTab.historyManager ?? resolvedHistoryManager()
        let resolvedDownload = downloadManager ?? anchorTab.downloadManager ?? resolvedDownloadManager()
        let envSettings = SettingsStore.shared.environmentSettings(for: container.id)
        let effectivePrivate = isPrivateWindow || anchorTab.isPrivate || container.isEphemeral || envSettings.isEphemeral

        let host = url.host
        let faviconURL = host.flatMap { FaviconService.shared.faviconURL(for: $0) }
        let cleanTitle: String = {
            if let host, !host.isEmpty {
                return host.hasPrefix("www.") ? String(host.dropFirst(4)) : host
            }
            if url.isFileURL {
                return url.lastPathComponent.isEmpty ? url.absoluteString : url.lastPathComponent
            }
            return url.absoluteString
        }()

        let newTab = Tab(
            url: url,
            title: cleanTitle,
            favicon: faviconURL,
            container: container,
            type: .normal,
            isPlayingMedia: false,
            order: nextTabOrder(in: container),
            historyManager: resolvedHistory,
            downloadManager: resolvedDownload,
            tabManager: self,
            isPrivate: effectivePrivate
        )
        if !effectivePrivate {
            newTab.faviconLocalFile = FaviconService.shared.cachedFaviconFileURL(for: url)
        }
        modelContext.insert(newTab)
        container.tabs.append(newTab)
        container.lastAccessedAt = Date()

        _ = splitTab(
            anchorTab,
            with: newTab,
            axis: axis,
            insertFirst: insertFirst,
            focusSecondary: focusNewPane
        )
        if !suppressesWebViewCreation {
            enforceLiveWebViewBudget()
        }
        return newTab
    }

    func focusAdjacentSplitPane() {
        guard let activeTab,
              let resolved = resolvedSplitGroup(containing: activeTab),
              let nextID = resolved.group.adjacentTabID(from: activeTab.id),
              let nextTab = resolved.tabs.first(where: { $0.id == nextID })
        else { return }
        activateTab(nextTab)
    }

    func swapActiveSplitPanes() {
        guard let activeTab, let group = activeSplitGroup else { return }
        guard splitViewStore.swapPanes(in: group.id, spaceID: activeTab.container.id) != nil else { return }
        splitLayoutVersion &+= 1
    }

    func swapSplitPanes(containing tab: Tab) {
        guard let group = splitGroup(containing: tab) else { return }
        guard splitViewStore.swapPanes(in: group.id, spaceID: tab.container.id) != nil else { return }
        if activeTab.map({ group.contains($0.id) }) == true {
            splitLayoutVersion &+= 1
        }
    }

    func toggleActiveSplitAxis() {
        cycleActiveSplitLayout()
    }

    func cycleActiveSplitLayout() {
        guard let activeTab, let group = activeSplitGroup else { return }
        guard splitViewStore.cycleLayoutPreset(in: group.id, spaceID: activeTab.container.id) != nil else { return }
        splitLayoutVersion &+= 1
    }

    func toggleSplitAxis(containing tab: Tab) {
        guard let group = splitGroup(containing: tab) else { return }
        guard splitViewStore.cycleLayoutPreset(in: group.id, spaceID: tab.container.id) != nil else { return }
        if activeTab.map({ group.contains($0.id) }) == true {
            splitLayoutVersion &+= 1
        }
    }

    func applySplitPreset(_ preset: SplitLayoutPreset, containing tab: Tab) {
        guard let group = splitGroup(containing: tab) else { return }
        guard splitViewStore.applyPreset(preset, in: group.id, spaceID: tab.container.id) != nil else { return }
        if activeTab.map({ group.contains($0.id) }) == true {
            splitLayoutVersion &+= 1
        }
    }

    func updateActiveSplitRatio(_ primaryRatio: CGFloat, persist: Bool) {
        guard let activeTab, let group = activeSplitGroup else { return }
        splitViewStore.updateRatios(
            [primaryRatio, 1.0 - primaryRatio],
            for: group.id,
            spaceID: activeTab.container.id,
            persist: persist
        )
    }

    func updateActiveSplitBranchRatio(_ ratio: CGFloat, branchID: UUID, persist: Bool) {
        guard let activeTab, let group = activeSplitGroup else { return }
        splitViewStore.updateBranchRatio(
            ratio,
            branchID: branchID,
            for: group.id,
            spaceID: activeTab.container.id,
            persist: persist
        )
    }

    func equalizeActiveSplitBranch(_ branchID: UUID) {
        guard let activeTab, let group = activeSplitGroup else { return }
        guard splitViewStore.equalizeBranch(branchID, in: group.id, spaceID: activeTab.container.id) != nil else { return }
        splitLayoutVersion &+= 1
    }

    func equalizeSplitGroup(containing tab: Tab) {
        guard let group = splitGroup(containing: tab) else { return }
        guard splitViewStore.equalizeAllBranches(in: group.id, spaceID: tab.container.id) != nil else { return }
        if activeTab.map({ group.contains($0.id) }) == true {
            splitLayoutVersion &+= 1
        }
    }

    func unsplitActiveTab() {
        guard let activeTab else { return }
        unsplitTab(activeTab)
    }

    func unsplitTab(_ tab: Tab) {
        let spaceID = tab.container.id
        let previousVisible = visibleTabs
        guard let result = splitViewStore.unsplitDetailed(tabID: tab.id, in: spaceID) else { return }

        let wasAffectingActive = activeTab.map { result.previousGroup.contains($0.id) } ?? false
        guard wasAffectingActive else { return }

        if let remainingGroup = result.remainingGroup {
            // 3–4 pane split: pop `tab` out and keep focus inside the surviving 2–3 pane split.
            if !tab.isPlayingMedia, !hasActivePopupTab(for: tab.id) {
                tab.browserPage?.setHidden(true)
            }
            if activeTab?.id == tab.id {
                let targetID = result.nearestSiblingID ?? remainingGroup.root.firstLeafID
                if let sibling = tab.container.tabs.first(where: { $0.id == targetID }) {
                    activeTab?.maybeIsActive = false
                    activeTab = sibling
                    activeTab?.maybeIsActive = true
                    splitViewStore.setLastFocusedTab(sibling.id, in: remainingGroup.id, spaceID: spaceID)
                }
            }
            splitLayoutVersion &+= 1
        } else {
            // 2-pane split dissolved: keep the active tab solo and hide the other pane.
            let activeID = activeTab?.id
            for prev in previousVisible where prev.id != activeID {
                if !prev.isPlayingMedia, !hasActivePopupTab(for: prev.id) {
                    prev.browserPage?.setHidden(true)
                }
            }
            splitLayoutVersion &+= 1
        }
    }

    func unsplitAllActive() {
        guard let activeTab else { return }
        unsplitAll(containing: activeTab)
    }

    func unsplitAll(containing tab: Tab) {
        let spaceID = tab.container.id
        let previousVisible = visibleTabs
        guard let group = splitViewStore.group(containing: tab.id, in: spaceID),
              splitViewStore.unsplitGroup(group.id, in: spaceID) != nil
        else { return }

        let wasAffectingActive = activeTab.map { group.contains($0.id) } ?? false
        if wasAffectingActive {
            let activeID = activeTab?.id
            for prev in previousVisible where prev.id != activeID {
                if !prev.isPlayingMedia, !hasActivePopupTab(for: prev.id) {
                    prev.browserPage?.setHidden(true)
                }
            }
            splitLayoutVersion &+= 1
        }
    }

    private func nextTabOrder(in container: TabContainer) -> Int {
        (container.tabs.map(\.order).max() ?? 0) + 1
    }

    func togglePinTab(_ tab: Tab) {
        let targetSection: TabSection = tab.type == .pinned ? .normal : .pinned
        if !isPrivateWindow, tab.type == .pinned {
            PinnedFolderStore.shared.moveTab(tab.id, to: nil, in: tab.container.id)
        }
        tab.container.moveTabToSection(tab, section: targetSection, atStart: true)
        scheduleDeferredSave()
    }

    func toggleFavTab(_ tab: Tab) {
        let targetSection: TabSection = tab.type == .fav ? .normal : .fav
        if !isPrivateWindow, tab.type == .pinned {
            PinnedFolderStore.shared.moveTab(tab.id, to: nil, in: tab.container.id)
        }
        tab.container.moveTabToSection(tab, section: targetSection, atStart: true)
        scheduleDeferredSave()
    }

    // MARK: - Container Public API's

    func moveTabToContainer(_ tab: Tab, toContainer: TabContainer) {
        let oldContainerID = tab.container.id
        if oldContainerID != toContainer.id {
            if let removed = splitViewStore.removeTab(tab.id, in: oldContainerID),
               activeTab.map({ removed.contains($0.id) }) == true
            {
                splitLayoutVersion &+= 1
            }
        }
        if !isPrivateWindow, tab.type == .pinned, oldContainerID != toContainer.id {
            PinnedFolderStore.shared.moveTab(tab.id, to: nil, in: oldContainerID)
        }
        tab.order = nextTabOrder(in: toContainer)
        tab.container = toContainer
        scheduleDeferredSave()
    }

    private func initializeActiveContainerAndTab() {
        if isPrivateWindow {
            syncPrivateSpacesFromPersistentStore()
        }

        // Ensure containers are fetched
        let containers = fetchContainers()
        if !isPrivateWindow {
            UserscriptStore.shared.migrateLegacySpaceEnablementIfNeeded(
                knownSpaceIDs: Set(containers.map(\.id))
            )
            for container in containers {
                splitViewStore.pruneMissingTabs(
                    validTabIDs: Set(container.tabs.map(\.id)),
                    in: container.id
                )
            }
        }

        // Get the last accessed container
        if let lastAccessedContainer = containers.first {
            activeContainer = lastAccessedContainer
            if isPrivateWindow {
                activeTab = nil
            } else if let lastAccessedTab = lastAccessedContainer.tabs.max(by: {
                ($0.lastAccessedAt ?? Date.distantPast) < ($1.lastAccessedAt ?? Date.distantPast)
            }) {
                // Get the last accessed tab from the active container in O(N) without sorting.
                activeTab = lastAccessedTab
                activeTab?.maybeIsActive = true
            }
        } else {
            let newContainer = createContainer()
            activeContainer = newContainer
        }
        refreshOrderedContainers(broadcast: false)
    }

    /// Mirrors persistent Spaces that have `showInPrivateMode` enabled into this Private window's
    /// in-memory `ModelContext` (preserving Space & bookmark IDs for folders/extensions, while keeping
    /// all tabs, cookies, and history isolated and ephemeral).
    func syncPrivateSpacesFromPersistentStore(persistentContainer: ModelContainer? = nil) {
        guard isPrivateWindow else { return }
        guard let sourceContainer = persistentContainer ?? persistentModelContainerProvider() else {
            return
        }

        let sourceContext = ModelContext(sourceContainer)
        let sourceDescriptor = FetchDescriptor<TabContainer>(
            sortBy: [SortDescriptor(\.lastAccessedAt, order: .reverse)]
        )
        let persistentSpaces = (try? sourceContext.fetch(sourceDescriptor)) ?? []
        let enabledSpaces = persistentSpaces.filter { SettingsStore.shared.showInPrivateMode(for: $0.id) }
        let enabledIDs = Set(enabledSpaces.map(\.id))

        let existing = fetchContainers()
        var existingByID: [UUID: TabContainer] = Dictionary(uniqueKeysWithValues: existing.map { ($0.id, $0) })

        for container in existing {
            let isFallbackPlaceholder = !enabledIDs.contains(container.id)
                && container.name == "Default"
                && container.tabs.isEmpty
            let wasMirroredNowDisabled = !enabledIDs.contains(container.id)
                && persistentSpaces.contains(where: { $0.id == container.id })

            if (isFallbackPlaceholder && !enabledSpaces.isEmpty) || wasMirroredNowDisabled {
                if activeTab?.container.id == container.id {
                    activeTab = nil
                }
                if activeContainer?.id == container.id {
                    activeContainer = nil
                }
                for tab in Array(container.tabs) {
                    if tab.isWebViewReady {
                        tab.destroyWebView()
                    }
                    mediaController.removeSession(for: tab.id)
                    modelContext.delete(tab)
                }
                BrowserEngine.shared.releasePrivateProfile(identifier: container.id)
                if #available(macOS 15.4, *) {
                    WebExtensionManager.shared.releasePrivateController(for: container.id)
                }
                modelContext.delete(container)
                existingByID.removeValue(forKey: container.id)
            }
        }

        for source in enabledSpaces where existingByID[source.id] == nil {
            let mirror = TabContainer(
                id: source.id,
                name: source.name,
                emoji: source.emoji,
                isEphemeral: source.isEphemeral
            )
            mirror.createdAt = source.createdAt
            mirror.lastAccessedAt = source.lastAccessedAt
            modelContext.insert(mirror)

            let bookmarkTabs = source.tabs
                .filter { $0.type == .fav || $0.type == .pinned }
                .sorted { $0.order > $1.order }

            for sourceTab in bookmarkTabs {
                let targetURL = sourceTab.savedURL ?? sourceTab.url
                let mirrorTab = Tab(
                    id: sourceTab.id,
                    url: targetURL,
                    title: sourceTab.title,
                    favicon: sourceTab.favicon,
                    container: mirror,
                    type: sourceTab.type,
                    order: sourceTab.order,
                    historyManager: defaultHistoryManager,
                    downloadManager: defaultDownloadManager,
                    tabManager: self,
                    isPrivate: true
                )
                mirrorTab.savedURL = sourceTab.savedURL ?? targetURL
                mirrorTab.faviconLocalFile = sourceTab.faviconLocalFile
                mirrorTab.backgroundColorHex = sourceTab.backgroundColorHex
                mirrorTab.createdAt = sourceTab.createdAt
                mirrorTab.lastAccessedAt = sourceTab.lastAccessedAt
                modelContext.insert(mirrorTab)
            }

            existingByID[mirror.id] = mirror
        }

        try? modelContext.save()
        cachedContainers = nil

        let updated = fetchContainers()
        refreshOrderedContainers(broadcast: false)
        if updated.isEmpty {
            let fallback = createContainer()
            activeContainer = fallback
            activeTab = nil
        } else if let current = activeContainer,
                  let refreshed = updated.first(where: { $0.id == current.id })
        {
            activeContainer = refreshed
        } else {
            activeContainer = updated.first
            activeTab = nil
        }
    }

    @discardableResult
    func createContainer(name: String = "Default", emoji: String = "•", isEphemeral: Bool = false) -> TabContainer {
        let newContainer = TabContainer(name: name, emoji: emoji, isEphemeral: isEphemeral)
        modelContext.insert(newContainer)
        var env = SpaceEnvironmentSettings.defaultSettings(for: newContainer.id)
        env.isEphemeral = isEphemeral
        SettingsStore.shared.setEnvironmentSettings(env, for: newContainer.id)
        activeContainer = newContainer
        self.activeTab = nil
        cachedContainers = nil
        try? modelContext.save()
        refreshOrderedContainers(broadcast: !isPrivateWindow)
        return newContainer
    }

    @discardableResult
    func duplicateContainer(_ source: TabContainer) -> TabContainer {
        let copy = TabContainer(
            name: "\(source.name) Copy",
            emoji: source.emoji,
            isEphemeral: source.isEphemeral
        )
        modelContext.insert(copy)

        let sourcePrivacy = SettingsStore.shared.privacySettings(for: source.id)
        SettingsStore.shared.setPrivacySettings(sourcePrivacy, for: copy.id)

        let sourceEnv = SettingsStore.shared.environmentSettings(for: source.id)
        SettingsStore.shared.setEnvironmentSettings(sourceEnv, for: copy.id)

        activeContainer = copy
        self.activeTab = nil
        cachedContainers = nil
        try? modelContext.save()
        refreshOrderedContainers(broadcast: !isPrivateWindow)
        return copy
    }

    func openStartupTabsIfNeeded(
        for container: TabContainer,
        historyManager: HistoryManager,
        downloadManager: DownloadManager
    ) {
        let env = SettingsStore.shared.environmentSettings(for: container.id)
        let enabledURLs = env.startupURLs.filter(\.isEnabled).compactMap { URL(string: $0.urlString) }
        guard !enabledURLs.isEmpty, container.tabs.isEmpty else { return }

        for (index, url) in enabledURLs.enumerated() {
            openTab(
                url: url,
                historyManager: historyManager,
                downloadManager: downloadManager,
                focusAfterOpening: index == 0,
                isPrivate: env.isEphemeral
            )
        }
    }

    func renameContainer(_ container: TabContainer, name: String, emoji: String) {
        container.name = name
        container.emoji = emoji
        try? modelContext.save()
        refreshOrderedContainers(broadcast: !isPrivateWindow, forcePublish: true)
    }

    func deleteContainer(_ container: TabContainer) {
        let containerId = container.id
        let wasActiveContainer = activeContainer?.id == containerId
        let tabsSnapshot = Array(container.tabs)

        SingBoxManager.shared.stopInstance(for: containerId)

        // Detach from UI first so deleting a Space with large history stays responsive.
        prepareForContainerDeletion(isActiveContainer: wasActiveContainer)
        if let cached = cachedContainers {
            cachedContainers = cached.filter { $0.id != containerId }
        } else {
            cachedContainers = nil
        }
        orderedContainers.removeAll { $0.id == containerId }
        objectWillChange.send()
        activateFallbackContainerIfNeeded(afterDeletingActiveContainer: wasActiveContainer)

        Task { @MainActor in
            try? PasswordManagerService.shared.deleteEntries(for: containerId)
            LinoPasskeyAuthenticator.shared.deletePasskeys(for: containerId)

            for (index, tab) in tabsSnapshot.enumerated() {
                if tab.isWebViewReady {
                    tab.destroyWebView()
                }
                mediaController.removeSession(for: tab.id)
                if index % 6 == 5 {
                    await Task.yield()
                }
            }

            await deleteHistoryInBatches(for: containerId)

            if let persistedContainer = fetchContainer(id: containerId) {
                for (index, tab) in Array(persistedContainer.tabs).enumerated() {
                    modelContext.delete(tab)
                    if index % 40 == 39 {
                        await Task.yield()
                    }
                }
                for folder in Array(persistedContainer.folders) {
                    modelContext.delete(folder)
                }

                // Save child deletions before deleting the container.
                // SwiftData can fail when parent and children are removed in one pass
                // while non-optional inverse relationships still exist.
                try? modelContext.save()
                await Task.yield()

                if let containerToDelete = fetchContainer(id: containerId) {
                    modelContext.delete(containerToDelete)
                    try? modelContext.save()
                }
            }

            cachedContainers = nil
            SettingsStore.shared.removeContainerSettings(for: containerId)
            UserscriptStore.shared.purgeSpace(containerId)
            PinnedFolderStore.shared.removeSpaceData(for: containerId)
            splitViewStore.removeSpace(containerId)
            WebExtensionStore.shared.purgeSpace(containerId)
            if #available(macOS 15.4, *) {
                WebExtensionManager.shared.purgeSpace(containerId)
            }
            self.refreshOrderedContainers(broadcast: !self.isPrivateWindow)
            objectWillChange.send()

            // Website-data wipe & store removal can be slow; keep it after the Space is gone from UI/DB.
            await PrivacyService.purgeDeletedSpaceWebsiteData(for: containerId)
        }
    }

    func activateContainer(_ container: TabContainer, activateLastAccessedTab: Bool = true) {
        if activeContainer?.id == container.id {
            return
        }

        let now = Date()
        let previousVisibleTabs = visibleTabs
        for prev in previousVisibleTabs {
            prev.lastAccessedAt = now
        }
        activeContainer = container
        container.lastAccessedAt = now

        // Set the most recently accessed tab in the container
        if activateLastAccessedTab,
           let lastAccessedTab = container.tabs.max(by: {
               ($0.lastAccessedAt ?? .distantPast) < ($1.lastAccessedAt ?? .distantPast)
           }),
           lastAccessedTab.isWebViewReady
        {
            for prev in previousVisibleTabs where prev.id != lastAccessedTab.id && !prev.isPlayingMedia {
                prev.browserPage?.setHidden(true)
            }
            activeTab?.maybeIsActive = false
            activeTab = lastAccessedTab
            activeTab?.maybeIsActive = true
            ensureVisibleSplitPanesReady(for: visibleTabs, now: now)
        } else {
            for prev in previousVisibleTabs where !prev.isPlayingMedia {
                prev.browserPage?.setHidden(true)
            }
            activeTab?.maybeIsActive = false
            activeTab = nil
        }

        scheduleDeferredSave()
        defaultHistoryManager?.prewarmCache(for: container.id)
    }

    private func scheduleDeferredSave() {
        deferredSaveWorkItem?.cancel()
        let workItem = DispatchWorkItem { [weak self] in
            guard let self else { return }
            self.deferredSaveWorkItem = nil
            try? self.modelContext.save()
        }
        deferredSaveWorkItem = workItem
        // Coalesce routine tab mutations past active UI bursts; resign-active and termination flush immediately.
        DispatchQueue.main.asyncAfter(deadline: .now() + 4.0, execute: workItem)
    }

    func flushDeferredSaveIfNeeded() {
        guard let workItem = deferredSaveWorkItem else { return }
        workItem.cancel()
        deferredSaveWorkItem = nil
        try? modelContext.save()
    }

    private func scheduleOrphanedSettingsPruneIfNeeded() {
        guard ProcessInfo.processInfo.environment["XCTestConfigurationFilePath"] == nil else { return }
        guard !modelContainer.configurations.allSatisfy(\.isStoredInMemoryOnly) else { return }
        DispatchQueue.main.asyncAfter(deadline: .now() + 8.0) { [weak self] in
            guard let self else { return }
            let containers = self.cachedContainers ?? self.fetchContainers()
            let validIDs = Set(containers.map(\.id))
            guard !validIDs.isEmpty else { return }
            DispatchQueue.global(qos: .utility).async {
                _ = SettingsStore.shared.pruneOrphanedContainerSettings(keeping: validIDs)
            }
        }
    }

    // MARK: - Tab Public API's

    func addTab(
        title: String = "Untitled",
        // Will Always Work
        url: URL = URL(string: "about:blank")!,
        container: TabContainer,
        favicon: URL? = nil,
        historyManager: HistoryManager? = nil,
        downloadManager: DownloadManager? = nil,
        isPrivate: Bool
    ) -> Tab {
        let cleanHost: String? = {
            guard let host = url.host else { return nil }
            return host.hasPrefix("www.") ? String(host.dropFirst(4)) : host
        }()
        let newTab = Tab(
            url: url,
            title: cleanHost ?? "New Tab",
            favicon: favicon,
            container: container,
            type: .normal,
            isPlayingMedia: false,
            order: nextTabOrder(in: container),
            historyManager: historyManager,
            downloadManager: downloadManager,
            tabManager: self,
            isPrivate: isPrivate
        )
        modelContext.insert(newTab)
        container.tabs.append(newTab)
        activeTab?.maybeIsActive  = false
        activeTab = newTab
        activeTab?.maybeIsActive  = true
        newTab.lastAccessedAt = Date()
        container.lastAccessedAt = Date()

        // Initialize the WebView for the new active tab
        newTab.restoreTransientState(
            historyManager: historyManager ?? resolvedHistoryManager(),
            downloadManager: downloadManager ?? resolvedDownloadManager(),
            tabManager: self,
            isPrivate: isPrivate
        )

        enforceLiveWebViewBudget()
        scheduleDeferredSave()
        return newTab
    }

    @discardableResult
    func openTab(
        url: URL,
        historyManager: HistoryManager,
        downloadManager: DownloadManager? = nil,
        focusAfterOpening: Bool = true,
        isPrivate: Bool,
        loadSilently: Bool = false
    ) -> Tab? {
        if let container = activeContainer {
            let effectivePrivate = isPrivate || container.isEphemeral
                || SettingsStore.shared.environmentSettings(for: container.id).isEphemeral
            let host = url.host
            let faviconURL = host.flatMap { FaviconService.shared.faviconURL(for: $0) }
            let cleanTitle: String = {
                if let host, !host.isEmpty {
                    return host.hasPrefix("www.") ? String(host.dropFirst(4)) : host
                }
                if url.isFileURL {
                    return url.lastPathComponent.isEmpty ? url.absoluteString : url.lastPathComponent
                }
                return url.absoluteString
            }()

            let newTab = Tab(
                url: url,
                title: cleanTitle,
                favicon: faviconURL,
                container: container,
                type: .normal,
                isPlayingMedia: false,
                order: nextTabOrder(in: container),
                historyManager: historyManager,
                downloadManager: downloadManager,
                tabManager: self,
                isPrivate: effectivePrivate
            )
            if !effectivePrivate {
                newTab.faviconLocalFile = FaviconService.shared.cachedFaviconFileURL(for: url)
            }
            modelContext.insert(newTab)
            container.tabs.append(newTab)

            if focusAfterOpening {
                activateTab(newTab)
            }
            if focusAfterOpening || loadSilently {
                // Initialize the WebView for the new active tab
                newTab.restoreTransientState(
                    historyManager: historyManager,
                    downloadManager: downloadManager ?? resolvedDownloadManager(),
                    tabManager: self,
                    isPrivate: effectivePrivate
                )
            }

            container.lastAccessedAt = Date()
            if focusAfterOpening || loadSilently {
                enforceLiveWebViewBudget()
            }
            scheduleDeferredSave()
            return newTab
        }
        return nil
    }

    @discardableResult
    func openTabInContainer(
        _ container: TabContainer,
        url: URL,
        historyManager: HistoryManager? = nil,
        downloadManager: DownloadManager? = nil,
        focusAfterOpening: Bool = false,
        isPrivate: Bool? = nil,
        loadSilently: Bool = true,
        isAgentControlled: Bool = false,
        initialLiteMode: Bool = false,
        deferInitialLoad: Bool = false
    ) -> Tab {
        let envSettings = SettingsStore.shared.environmentSettings(for: container.id)
        let effectivePrivate = isPrivate ?? (container.isEphemeral || envSettings.isEphemeral)
        let host = url.host ?? url.absoluteString
        let cleanHost = host.hasPrefix("www.") ? String(host.dropFirst(4)) : host
        let faviconURL = url.host.flatMap { FaviconService.shared.faviconURL(for: $0) }
        let resolvedHistory = historyManager ?? resolvedHistoryManager()
        let resolvedDownload = downloadManager ?? resolvedDownloadManager()

        let newTab = Tab(
            url: url,
            title: cleanHost,
            favicon: faviconURL,
            container: container,
            type: .normal,
            isPlayingMedia: false,
            order: nextTabOrder(in: container),
            historyManager: resolvedHistory,
            downloadManager: resolvedDownload,
            tabManager: self,
            isPrivate: effectivePrivate
        )
        if !effectivePrivate {
            newTab.faviconLocalFile = FaviconService.shared.cachedFaviconFileURL(for: url)
        }
        newTab.isAgentControlled = isAgentControlled
        newTab.isAgentLiteMode = initialLiteMode
        modelContext.insert(newTab)
        container.tabs.append(newTab)

        if focusAfterOpening {
            activateTab(newTab)
        }
        if focusAfterOpening || loadSilently {
            newTab.restoreTransientState(
                historyManager: resolvedHistory,
                downloadManager: resolvedDownload,
                tabManager: self,
                isPrivate: effectivePrivate,
                initialLiteMode: initialLiteMode && !focusAfterOpening,
                deferInitialLoad: deferInitialLoad
            )
            if !focusAfterOpening {
                newTab.browserPage?.ensureOffscreenViewportIfNeeded()
            }
        }

        container.lastAccessedAt = Date()
        if focusAfterOpening || loadSilently {
            enforceLiveWebViewBudget()
        }
        scheduleDeferredSave()
        return newTab
    }

    @discardableResult
    func openPopupTab(
        in container: TabContainer,
        url: URL?,
        page: BrowserPage,
        openerTab: Tab? = nil,
        historyManager: HistoryManager? = nil,
        downloadManager: DownloadManager? = nil,
        focusAfterOpening: Bool = true,
        isPrivate: Bool
    ) -> Tab {
        let resolvedURL = url ?? URL(string: "about:blank")!
        let cleanHost: String? = {
            guard let host = resolvedURL.host, !host.isEmpty else { return nil }
            return host.hasPrefix("www.") ? String(host.dropFirst(4)) : host
        }()
        let faviconURL = resolvedURL.host.flatMap { FaviconService.shared.faviconURL(for: $0) }
        let resolvedHistory = historyManager ?? resolvedHistoryManager()
        let resolvedDownload = downloadManager ?? resolvedDownloadManager()

        let newTab = Tab(
            url: resolvedURL,
            title: cleanHost ?? "New Tab",
            favicon: faviconURL,
            container: container,
            type: .normal,
            isPlayingMedia: false,
            order: nextTabOrder(in: container),
            historyManager: resolvedHistory,
            downloadManager: resolvedDownload,
            tabManager: self,
            isPrivate: isPrivate
        )
        if !isPrivate {
            newTab.faviconLocalFile = FaviconService.shared.cachedFaviconFileURL(for: resolvedURL)
        }
        newTab.isPopupTab = true
        newTab.openerTab = openerTab
        openerTab?.browserPage?.setBackgroundSuspensionDisabled(true)
        modelContext.insert(newTab)
        container.tabs.append(newTab)

        newTab.attachExistingBrowserPage(
            page,
            historyManager: resolvedHistory,
            downloadManager: resolvedDownload,
            tabManager: self,
            isPrivate: isPrivate
        )

        popupTabChangeVersion &+= 1
        if focusAfterOpening {
            activateTab(newTab)
        } else {
            enforceLiveWebViewBudget()
            scheduleDeferredSave()
        }

        container.lastAccessedAt = Date()
        return newTab
    }

    private func activeOpenerTabIDs(in containers: [TabContainer], excluding excludedTabID: UUID? = nil) -> Set<UUID> {
        var ids: Set<UUID> = []
        for container in containers {
            for tab in container.tabs where tab.isPopupTab && tab.isWebViewReady && tab.id != excludedTabID {
                if let openerID = tab.openerTab?.id {
                    ids.insert(openerID)
                }
            }
        }
        return ids
    }

    private func hasActivePopupTab(for tabID: UUID, excluding excludedTabID: UUID? = nil) -> Bool {
        let allContainers = cachedContainers ?? fetchContainers()
        return activeOpenerTabIDs(in: allContainers, excluding: excludedTabID).contains(tabID)
    }

    /// Background opener WebViews that must stay attached in-window so OAuth/SSO popups
    /// can finish `window.opener.postMessage` / `popup.closed` handshakes without suspension.
    func activeOpenerContentViews(excluding excludedTabIDs: Set<UUID>) -> [NSView] {
        let allContainers = cachedContainers ?? fetchContainers()
        let openerIDs = activeOpenerTabIDs(in: allContainers)
        guard !openerIDs.isEmpty else { return [] }
        var views: [NSView] = []
        for container in allContainers {
            for tab in container.tabs where openerIDs.contains(tab.id) && !excludedTabIDs.contains(tab.id) && tab.isWebViewReady {
                if let view = tab.browserPage?.contentView {
                    views.append(view)
                }
            }
        }
        return views
    }

    func activeOpenerContentViews(excluding activeTabID: UUID?) -> [NSView] {
        activeOpenerContentViews(excluding: activeTabID.map { [$0] } ?? [])
    }

    func reorderTabs(from: Tab, toTab: Tab) {
        from.container.reorderTabs(from: from, to: toTab)
        scheduleDeferredSave()
    }

    func switchSections(from: Tab, toTab: Tab) {
        if !isPrivateWindow, from.type == .pinned, toTab.type != .pinned {
            PinnedFolderStore.shared.moveTab(from.id, to: nil, in: from.container.id)
        }
        from.switchSections(from: from, to: toTab)
        scheduleDeferredSave()
    }

    func closeTab(tab: Tab, shouldTrackForRestore: Bool = true) {
        let priorSplitGroup = splitViewStore.group(containing: tab.id, in: tab.container.id)
        let splitSiblingTab: Tab? = priorSplitGroup
            .flatMap { $0.otherTabID(from: tab.id) }
            .flatMap { siblingID in tab.container.tabs.first(where: { $0.id == siblingID }) }
        let affectedActiveSplit = priorSplitGroup.map { group in
            activeTab.map { group.contains($0.id) } ?? false
        } ?? false

        if priorSplitGroup != nil {
            splitViewStore.removeTab(tab.id, in: tab.container.id)
        }

        // If the closed tab was active, prefer its remaining split sibling before falling back.
        if self.activeTab?.id == tab.id {
            if let splitSiblingTab {
                self.activateTab(splitSiblingTab)
            } else if let opener = tab.openerTab,
                      opener.id != tab.id,
                      tab.container.tabs.contains(where: { $0.id == opener.id }),
                      opener.isWebViewReady
            {
                self.activateTab(opener)
            } else {
                var bestNext: Tab?
                var bestDate = Date.distantPast
                for candidate in tab.container.tabs where candidate.id != tab.id && candidate.isWebViewReady {
                    let candidateDate = candidate.lastAccessedAt ?? Date.distantPast
                    if bestNext == nil || candidateDate > bestDate {
                        bestNext = candidate
                        bestDate = candidateDate
                    }
                }
                if let nextTab = bestNext {
                    self.activateTab(nextTab)
                } else {
                    self.activeTab = nil
                }
            }
        } else if affectedActiveSplit {
            // Closing the unfocused visible sibling in the active Split View collapses back to single pane.
            splitLayoutVersion &+= 1
        }
        if let nextActive = activeTab, !nextActive.isWebViewReady,
           let historyManager = tab.historyManager ?? defaultHistoryManager,
           let downloadManager = tab.downloadManager ?? defaultDownloadManager
        {
            nextActive.restoreTransientState(
                historyManager: historyManager,
                downloadManager: downloadManager,
                tabManager: self,
                isPrivate: nextActive.isPrivate
            )
        }
        if shouldTrackForRestore, tab.type == .normal, !tab.isPopupTab {
            trackRecentlyClosedTab(tab)
        }
        let tabID = tab.id
        let isNormalTab = tab.type == .normal
        let closingPopupOpener = tab.isPopupTab ? tab.openerTab : nil
        let wasPopupTab = tab.isPopupTab
        if isNormalTab {
            tab.container.tabs.removeAll { $0.id == tabID }
            modelContext.delete(tab)
            scheduleDeferredSave()
        } else {
            tab.isWebViewReady = false
        }
        if wasPopupTab {
            if let opener = closingPopupOpener, !hasActivePopupTab(for: opener.id, excluding: tabID) {
                opener.browserPage?.setBackgroundSuspensionDisabled(false)
            }
            popupTabChangeVersion &+= 1
        }
        mediaController.removeSession(for: tabID)
        let teardownPopupGraceDelay: TimeInterval = (tab.isPopupTab && !tab.isPlayingMedia) ? 0.35 : 0
        let runTeardown = { [weak self] in
            tab.stopMedia { [weak self] in
                DispatchQueue.main.async {
                    tab.destroyWebView()
                    if !isNormalTab, let self {
                        self.scheduleDeferredSave()
                    }
                }
            }
        }
        if teardownPopupGraceDelay > 0 {
            // Keep closing verification/OAuth popups alive briefly so window.opener.postMessage,
            // Set-Cookie commits, and sendBeacon flush after window.close() returns to the opener.
            DispatchQueue.main.asyncAfter(deadline: .now() + teardownPopupGraceDelay, execute: runTeardown)
        } else {
            runTeardown()
        }
        self.activeTab?.maybeIsActive = true
    }

    func closeActiveTab() {
        if let tab = activeTab {
            closeTab(tab: tab)
        } else {
            NSApp.keyWindow?.close()
        }
    }

    func restoreLastTab() {
        guard let snapshot = recentlyClosedTabs.popLast() else { return }
        let container = (cachedContainers ?? fetchContainers())
            .first(where: { $0.id == snapshot.containerID }) ?? activeContainer ?? createContainer()

        shiftRestoredTabOrders(in: container, restoring: snapshot)

        let restoredTab = Tab(
            id: snapshot.id,
            url: snapshot.url,
            title: snapshot.title,
            favicon: snapshot.favicon,
            container: container,
            type: snapshot.type,
            order: snapshot.order,
            tabManager: self,
            isPrivate: snapshot.isPrivate
        )
        restoredTab.savedURL = snapshot.savedURL
        restoredTab.faviconLocalFile = snapshot.faviconLocalFile
        restoredTab.createdAt = snapshot.createdAt
        restoredTab.lastAccessedAt = snapshot.lastAccessedAt
        restoredTab.backgroundColorHex = snapshot.backgroundColorHex

        modelContext.insert(restoredTab)
        container.tabs.append(restoredTab)
        activateTab(restoredTab)
        scheduleDeferredSave()
    }

    func activateTab(_ tab: Tab) {
        if activeTab?.id == tab.id {
            return
        }
        if isPrivateWindow {
            tab.isPrivate = true
        }
        let signpost = PerformanceSignposts.signposter.beginInterval("TabSwitch")
        defer { PerformanceSignposts.signposter.endInterval("TabSwitch", signpost) }

        let previousVisibleTabs = visibleTabs
        let targetResolvedGroup = resolvedSplitGroup(containing: tab)
        let nextVisibleTabs = targetResolvedGroup?.tabs ?? [tab]
        let nextVisibleIDs = Set(nextVisibleTabs.map(\.id))

        for previousTab in previousVisibleTabs where !nextVisibleIDs.contains(previousTab.id) {
            if !previousTab.isPlayingMedia,
               tab.openerTab?.id != previousTab.id,
               !hasActivePopupTab(for: previousTab.id),
               !(previousTab.browserPage?.contentView.superview is BrowserPageHostView)
            {
                // When hosted in a `BrowserPageHostView`, let `host(page:)` hide the old view
                // after transferring first responder so AppKit doesn't trigger a premature
                // nil-responder IME deactivate roundtrip on every tab switch.
                previousTab.browserPage?.setHidden(true)
            }
        }

        let now = Date()
        for previousTab in previousVisibleTabs where !nextVisibleIDs.contains(previousTab.id) {
            previousTab.lastAccessedAt = now
        }
        // Activate the tab
        activeTab?.maybeIsActive = false
        activeTab = tab
        activeTab?.maybeIsActive = true
        if let group = targetResolvedGroup?.group {
            splitViewStore.setLastFocusedTab(tab.id, in: group.id, spaceID: tab.container.id)
        }
        if #available(macOS 15.4, *) {
            WebExtensionManager.shared.activateTab(
                tabID: tab.id,
                spaceID: tab.container.id,
                isPrivate: tab.isPrivate
            )
        }
        if activeContainer?.id != tab.container.id {
            activeContainer = tab.container
            tab.container.lastAccessedAt = now
        }

        ensureVisibleSplitPanesReady(for: nextVisibleTabs, now: now)
        if !suppressesWebViewCreation {
            let backgroundedTabs = previousVisibleTabs.filter { !nextVisibleIDs.contains($0.id) }
            schedulePostSwitchMaintenance(backgroundedTabs: backgroundedTabs)
        }
        scheduleDeferredSave()
    }

    /// Defers non-urgent BFCache trimming and live-tab budget checks off the click-to-paint frame
    /// so rapid tab switching stays instantaneous.
    private func schedulePostSwitchMaintenance(backgroundedTabs: [Tab]) {
        postSwitchMaintenanceWorkItem?.cancel()
        let workItem = DispatchWorkItem { [weak self] in
            guard let self else { return }
            let currentlyVisibleIDs = self.visibleTabIDs
            for previousTab in backgroundedTabs {
                if !currentlyVisibleIDs.contains(previousTab.id),
                   !previousTab.isPlayingMedia,
                   previousTab.isWebViewReady,
                   !previousTab.isFrozen,
                   !self.hasActivePopupTab(for: previousTab.id)
                {
                    previousTab.browserPage?.trimMemoryForBackgrounding()
                }
            }
            self.enforceLiveWebViewBudget()
        }
        postSwitchMaintenanceWorkItem = workItem
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.15, execute: workItem)
    }

    /// True when the Space has enabled page-interacting extensions but at least one live tab
    /// was created before any extension was active (so its WKWebView has no attached controller).
    func hasTabsNeedingExtensionAttachment(in spaceID: UUID) -> Bool {
        guard #available(macOS 15.4, *),
              WebExtensionStore.shared.hasPageInteractingExtensions(for: spaceID, isPrivate: isPrivateWindow)
        else {
            return false
        }
        guard let container = containersForRead.first(where: { $0.id == spaceID }) else {
            return false
        }
        return container.tabs.contains { tab in
            guard let page = tab.browserPage else { return false }
            return !page.hasAttachedWebExtensionController
        }
    }

    /// Rebuilds live tabs in `spaceID` whose `WKWebView` lacks an attached `WKWebExtensionController`,
    /// preserving history via `interactionState` and restoring only visible tabs immediately.
    @discardableResult
    func reattachWebExtensions(in spaceID: UUID) -> Int {
        guard #available(macOS 15.4, *),
              WebExtensionStore.shared.hasPageInteractingExtensions(for: spaceID, isPrivate: isPrivateWindow),
              let container = containersForRead.first(where: { $0.id == spaceID })
        else {
            return 0
        }
        let visibleIDs = visibleTabIDs
        var rebuiltCount = 0
        for tab in container.tabs {
            guard let page = tab.browserPage, !page.hasAttachedWebExtensionController else {
                continue
            }
            tab.destroyWebView(preserveInteractionState: true)
            if visibleIDs.contains(tab.id),
               let historyManager = tab.historyManager ?? defaultHistoryManager
            {
                tab.restoreTransientState(
                    historyManager: historyManager,
                    downloadManager: tab.downloadManager ?? resolvedDownloadManager(),
                    tabManager: self,
                    isPrivate: tab.isPrivate
                )
            }
            rebuiltCount += 1
        }
        return rebuiltCount
    }

    func teardownAllLiveWebViews() {
        deferredSaveWorkItem?.cancel()
        deferredSaveWorkItem = nil
        postSwitchMaintenanceWorkItem?.cancel()
        postSwitchMaintenanceWorkItem = nil
        splitViewStore.flushToDisk()
        try? modelContext.save()
        if let historyManager = defaultHistoryManager {
            Task { await historyManager.flushPendingSaves() }
        }
        for container in cachedContainers ?? fetchContainers() {
            for tab in container.tabs where tab.browserPage != nil {
                mediaController.removeSession(for: tab.id)
                tab.destroyWebView()
            }
        }
    }

    /// Full window-close teardown: stops timers, memory-pressure sources, observers, live WebViews,
    /// and breaks container/tab references so closed windows never leak `TabManager` on `RunLoop.main`.
    func shutdown() {
        cleanupTimer?.invalidate()
        cleanupTimer = nil
        deferredCleanupWorkItem?.cancel()
        deferredCleanupWorkItem = nil
        deferredWarningPressureWorkItem?.cancel()
        deferredWarningPressureWorkItem = nil
        memoryPressureSource?.cancel()
        memoryPressureSource = nil
        if let containersChangedObserver {
            NotificationCenter.default.removeObserver(containersChangedObserver)
            self.containersChangedObserver = nil
        }
        teardownAllLiveWebViews()
        for container in cachedContainers ?? fetchContainers() {
            for tab in container.tabs {
                tab.historyManager = nil
                tab.downloadManager = nil
                tab.tabManager = nil
                tab.openerTab = nil
            }
        }
        activeTab = nil
        activeContainer = nil
        cachedContainers = nil
        defaultHistoryManager = nil
        defaultDownloadManager = nil
    }

    private func resolvedHistoryManager() -> HistoryManager {
        if let defaultHistoryManager { return defaultHistoryManager }
        let created = HistoryManager(modelContainer: modelContainer, modelContext: modelContext)
        defaultHistoryManager = created
        return created
    }

    private func resolvedDownloadManager() -> DownloadManager {
        if let defaultDownloadManager { return defaultDownloadManager }
        let created = DownloadManager(modelContainer: modelContainer, modelContext: modelContext)
        defaultDownloadManager = created
        return created
    }

    /// Active network requests, WebSockets, or SSE streams protect background tabs during uploads,
    /// downloads, or streaming AI responses, but must not grant permanent immunity to long-idle
    /// presence sockets or HTTP long-pollers (e.g. Discourse MessageBus, Gmail).
    nonisolated static let normalNetworkActivityGraceSeconds: TimeInterval = 5 * 60
    nonisolated static let pinnedNetworkActivityGraceSeconds: TimeInterval = 10 * 60
    nonisolated static let pressureFreezeNetworkGraceNormalSeconds: TimeInterval = 60
    nonisolated static let pressureFreezeNetworkGracePinnedSeconds: TimeInterval = 120
    nonisolated static let pressureEvictNetworkGraceNormalSeconds: TimeInterval = 2 * 60
    nonisolated static let pressureEvictNetworkGracePinnedSeconds: TimeInterval = 5 * 60
    nonisolated static let backgroundSuspendDemoteIdleSeconds: TimeInterval = 90
    private static let popupUnthrottledGraceSeconds: TimeInterval = 5 * 60
    nonisolated static let periodicInteractionStateMaxAgeSeconds: TimeInterval = 6 * 60 * 60
    nonisolated static let periodicInteractionStateBudgetBytes: Int = 32 * 1024 * 1024

    func isProtectedByActiveNetwork(
        _ tab: Tab,
        idle: TimeInterval,
        includeRealtime: Bool,
        underPressure: Bool = false
    ) -> Bool {
        guard let page = tab.browserPage else { return false }
        let hasActivity = includeRealtime ? page.hasActiveNetworkActivity : page.hasNetworkRequestsInProgress
        guard hasActivity else { return false }
        let grace: TimeInterval
        if underPressure {
            if includeRealtime {
                grace = (tab.type == .normal)
                    ? Self.pressureFreezeNetworkGraceNormalSeconds
                    : Self.pressureFreezeNetworkGracePinnedSeconds
            } else {
                grace = (tab.type == .normal)
                    ? Self.pressureEvictNetworkGraceNormalSeconds
                    : Self.pressureEvictNetworkGracePinnedSeconds
            }
        } else {
            grace = (tab.type == .normal)
                ? Self.normalNetworkActivityGraceSeconds
                : Self.pinnedNetworkActivityGraceSeconds
        }
        return idle < grace
    }

    /// Evicts least-recently-accessed background WebViews using a tiered budget while honoring
    /// `tabAliveTimeout` ("Never" skips routine eviction), `alwaysActiveDomains`, and recently used tabs.
    func enforceLiveWebViewBudget(
        maxLiveCount: Int? = nil,
        maxLivePinnedOrFavCount: Int? = nil,
        pinnedFavIdleTimeout: TimeInterval? = nil,
        respectAliveTimeout: Bool = true,
        allowEvictingRecentTabs: Bool = false,
        containers: [TabContainer]? = nil
    ) {
        let policy = currentMemoryPolicy
        let resolvedMaxLive = maxLiveCount ?? policy.maxLiveNormalWebViews
        let resolvedMaxPinned = maxLivePinnedOrFavCount ?? policy.maxLivePinnedOrFavWebViews
        let resolvedPinnedIdle = pinnedFavIdleTimeout ?? policy.pinnedFavIdleTimeout
        let settings = SettingsStore.shared
        let configuredTimeout = settings.tabAliveTimeout
        let isNeverTimeout = configuredTimeout >= 365 * 24 * 60 * 60
        let allContainers = containers ?? cachedContainers ?? fetchContainers()
        let activeOpenerIDs = activeOpenerTabIDs(in: allContainers)
        let visibleIDs = visibleTabIDs
        let now = Date()
        var liveNormalTabs: [Tab] = []
        var livePinnedFavTabs: [Tab] = []
        var liveProtectedAgentTabs: [Tab] = []
        var activeCount = 0

        for container in allContainers {
            for tab in container.tabs where tab.isWebViewReady {
                if visibleIDs.contains(tab.id) {
                    activeCount += 1
                    continue
                }
                let idle = max(0, now.timeIntervalSince(tab.lastAccessedAt ?? .distantPast))
                guard !tab.isPlayingMedia,
                      !tab.isLoading,
                      !isProtectedByActiveNetwork(tab, idle: idle, includeRealtime: false),
                      !(tab.browserPage?.isCapturingMedia ?? false),
                      !activeOpenerIDs.contains(tab.id)
                else {
                    continue
                }
                if AgentActivityTracker.shared.isTabProtectedFromEviction(tab.id, now: now) {
                    liveProtectedAgentTabs.append(tab)
                    continue
                }
                if settings.isAlwaysActiveDomain(for: tab.url) {
                    continue
                }
                if tab.type == .normal {
                    liveNormalTabs.append(tab)
                } else {
                    livePinnedFavTabs.append(tab)
                }
            }
        }

        // Cap concurrent live background Agent WebViews at maxLiveAgentWebViews (LRU eviction)
        if liveProtectedAgentTabs.count > AgentActivityTracker.maxLiveAgentWebViews {
            let excess = liveProtectedAgentTabs.count - AgentActivityTracker.maxLiveAgentWebViews
            let evictable = liveProtectedAgentTabs
                .filter { AgentActivityTracker.shared.isTabEvictable($0.id) }
                .sorted {
                    AgentActivityTracker.shared.lastTouchedDate(for: $0.id) < AgentActivityTracker.shared.lastTouchedDate(for: $1.id)
                }
            for tab in evictable.prefix(excess) {
                tab.destroyWebView()
            }
        }

        if respectAliveTimeout && isNeverTimeout {
            return
        }

        let allowedNormalBackground = max(0, resolvedMaxLive - activeCount)
        if liveNormalTabs.count > allowedNormalBackground {
            let excess = liveNormalTabs.count - allowedNormalBackground
            let graceWindow = min(configuredTimeout, 15 * 60)
            let eligibleNormalTabs = allowEvictingRecentTabs
                ? liveNormalTabs
                : liveNormalTabs.filter { tab in
                    now.timeIntervalSince(tab.lastAccessedAt ?? .distantPast) >= graceWindow
                }
            let oldestFirst = eligibleNormalTabs.sorted {
                ($0.lastAccessedAt ?? .distantPast) < ($1.lastAccessedAt ?? .distantPast)
            }
            for tab in oldestFirst.prefix(excess) {
                tab.destroyWebView()
            }
        }

        let effectivePinnedIdleTimeout = respectAliveTimeout
            ? max(resolvedPinnedIdle, min(configuredTimeout, 120 * 60))
            : resolvedPinnedIdle
        if livePinnedFavTabs.count > resolvedMaxPinned {
            let idleCandidates = livePinnedFavTabs
                .filter { tab in
                    guard effectivePinnedIdleTimeout > 0 else { return true }
                    let idle = now.timeIntervalSince(tab.lastAccessedAt ?? .distantPast)
                    return idle >= effectivePinnedIdleTimeout
                }
                .sorted {
                    ($0.lastAccessedAt ?? .distantPast) < ($1.lastAccessedAt ?? .distantPast)
                }
            let excess = livePinnedFavTabs.count - resolvedMaxPinned
            for tab in idleCandidates.prefix(excess) {
                tab.destroyWebView()
            }
        }
    }

    /// Clean up old tabs that haven't been accessed recently to preserve memory
    func cleanupOldTabs(containers: [TabContainer]? = nil) {
        let settings = SettingsStore.shared
        let timeout = settings.tabAliveTimeout
        // Skip cleanup if set to "Never" (365 days)
        guard timeout < 365 * 24 * 60 * 60 else { return }

        let allContainers = containers ?? fetchContainers()
        let activeOpenerIDs = activeOpenerTabIDs(in: allContainers)
        let visibleIDs = visibleTabIDs
        let now = Date()
        for container in allContainers {
            for tab in container.tabs {
                let idle = max(0, now.timeIntervalSince(tab.lastAccessedAt ?? .distantPast))
                if !tab.isAlive,
                   tab.isWebViewReady,
                   !visibleIDs.contains(tab.id),
                   !tab.isLoading,
                   !isProtectedByActiveNetwork(tab, idle: idle, includeRealtime: false),
                   !tab.isPlayingMedia,
                   !(tab.browserPage?.isCapturingMedia ?? false),
                   !activeOpenerIDs.contains(tab.id),
                   tab.type == .normal,
                   !settings.isAlwaysActiveDomain(for: tab.url),
                   !AgentActivityTracker.shared.isTabProtectedFromEviction(tab.id)
                {
                    tab.destroyWebView()
                }
            }
        }
    }

    /// Completely remove old normal tabs that haven't been accessed for a long time
    func removeOldTabs(containers: [TabContainer]? = nil) {
        let cutoffDate = Date().addingTimeInterval(-SettingsStore.shared.tabRemovalTimeout)
        let allContainers = containers ?? fetchContainers()
        let activeOpenerIDs = activeOpenerTabIDs(in: allContainers)
        let visibleIDs = visibleTabIDs

        for container in allContainers {
            let tabsToClose = container.tabs.filter { tab in
                guard let lastAccessed = tab.lastAccessedAt else { return false }
                return lastAccessed < cutoffDate
                    && !visibleIDs.contains(tab.id)
                    && !tab.isPlayingMedia
                    && !activeOpenerIDs.contains(tab.id)
                    && tab.type == .normal
            }
            for tab in tabsToClose {
                closeTab(tab: tab, shouldTrackForRestore: false)
            }
        }
    }

    /// Remove tabs in containers that have a per-space autoClearTabsAfter setting
    func autoClearContainerTabs(containers: [TabContainer]? = nil) {
        let settings = SettingsStore.shared
        let allContainers = containers ?? fetchContainers()
        let activeOpenerIDs = activeOpenerTabIDs(in: allContainers)
        let visibleIDs = visibleTabIDs

        for container in allContainers {
            let policy = settings.autoClearTabsAfter(for: container.id)
            guard let timeout = policy.seconds else { continue }

            let cutoffDate = Date().addingTimeInterval(-timeout)
            let tabsToClose = container.tabs.filter { tab in
                guard let lastAccessed = tab.lastAccessedAt else { return false }
                return lastAccessed < cutoffDate
                    && !visibleIDs.contains(tab.id)
                    && !tab.isPlayingMedia
                    && !activeOpenerIDs.contains(tab.id)
                    && tab.type == .normal
            }
            for tab in tabsToClose {
                closeTab(tab: tab)
            }
        }
    }

    /// Reads macOS kernel VM memory pressure directly (Firefox `AvailableMemoryWatcherMac` pattern)
    /// so sustained WARN/CRITICAL states are detected even after edge-triggered dispatch events fire once.
    nonisolated static func currentSystemMemoryPressureLevel() -> MemoryPressureLevel? {
        var level: Int32 = 0
        var size = MemoryLayout<Int32>.size
        guard sysctlbyname("kern.memorystatus_vm_pressure_level", &level, &size, nil, 0) == 0 else {
            return nil
        }
        if level >= 4 { return .critical }
        if level >= 2 { return .warning }
        return nil
    }

    /// Reads real macOS VM availability, compressor footprint, swap usage, and kernel pressure
    /// without sending any IPC to WebContent processes.
    nonisolated static func currentSystemMemorySnapshot() -> SystemMemorySnapshot {
        let kernelPressure = currentSystemMemoryPressureLevel()

        var pageSize: vm_size_t = 0
        host_page_size(mach_host_self(), &pageSize)
        let resolvedPageSize = UInt64(pageSize > 0 ? pageSize : 4096)

        var vmStats = vm_statistics64()
        var count = mach_msg_type_number_t(MemoryLayout<vm_statistics64_data_t>.stride / MemoryLayout<integer_t>.stride)
        let vmResult = withUnsafeMutablePointer(to: &vmStats) { ptr in
            ptr.withMemoryRebound(to: integer_t.self, capacity: Int(count)) {
                host_statistics64(mach_host_self(), HOST_VM_INFO64, $0, &count)
            }
        }
        let availableBytes: UInt64?
        let compressorBytes: UInt64?
        if vmResult == KERN_SUCCESS {
            let reclaimablePages = UInt64(vmStats.free_count)
                &+ UInt64(vmStats.inactive_count)
                &+ UInt64(vmStats.purgeable_count)
            availableBytes = reclaimablePages &* resolvedPageSize
            compressorBytes = UInt64(vmStats.compressor_page_count) &* resolvedPageSize
        } else {
            availableBytes = nil
            compressorBytes = nil
        }

        var swap = xsw_usage()
        var swapSize = MemoryLayout<xsw_usage>.size
        let swapUsedBytes: UInt64? = sysctlbyname("vm.swapusage", &swap, &swapSize, nil, 0) == 0
            ? swap.xsu_used
            : nil

        return SystemMemorySnapshot(
            kernelPressure: kernelPressure,
            availableBytes: availableBytes,
            compressorBytes: compressorBytes,
            swapUsedBytes: swapUsedBytes
        )
    }

    /// Composite eviction score (Chrome Memory Saver / Firefox TabUnloader pattern):
    /// favors discarding heavy tabs that have also been idle longer rather than recently visited tabs.
    nonisolated static func evictionScore(footprintBytes: UInt64, idleSeconds: TimeInterval) -> Double {
        let footprintMB = Double(footprintBytes) / (1024.0 * 1024.0)
        let idleMinutes = max(1.0, idleSeconds / 60.0)
        return footprintMB * log2(1.0 + idleMinutes)
    }

    /// Graduates idle warm background tabs into WebKit's deep-frozen state (0% CPU, zero wakeups,
    /// instant resume without reload) while sparing active, loading, media, capture, Agent, and
    /// user-whitelisted domains.
    @discardableResult
    func freezeIdleBackgroundTabs(
        now: Date = Date(),
        normalMinIdleSeconds: TimeInterval? = nil,
        pinnedMinIdleSeconds: TimeInterval? = nil,
        containers: [TabContainer]? = nil,
        policy: TabMemoryPolicy? = nil,
        underPressure: Bool = false,
        freezeAction: ((Tab) -> Bool)? = nil
    ) -> Int {
        let resolvedPolicy = policy ?? currentMemoryPolicy
        let normalGrace = normalMinIdleSeconds ?? resolvedPolicy.normalFreezeIdleSeconds
        let pinnedGrace = pinnedMinIdleSeconds ?? resolvedPolicy.pinnedFreezeIdleSeconds
        let settings = SettingsStore.shared
        let allContainers = containers ?? cachedContainers ?? fetchContainers()
        let activeOpenerIDs = activeOpenerTabIDs(in: allContainers)
        let visibleIDs = visibleTabIDs
        let visiblePIDs = visibleWebContentProcessIDs()

        var frozenCount = 0
        for container in allContainers {
            for tab in container.tabs where tab.isWebViewReady {
                if visibleIDs.contains(tab.id) { continue }
                if tab.isLoading || tab.isPlayingMedia || tab.isFrozen { continue }
                if let pid = tab.browserPage?.webContentProcessID, visiblePIDs.contains(pid) { continue }
                if tab.browserPage?.isCapturingMedia == true { continue }
                if activeOpenerIDs.contains(tab.id) { continue }
                if AgentActivityTracker.shared.isTabProtectedFromEviction(tab.id, now: now) { continue }
                if settings.isAlwaysActiveDomain(for: tab.url) { continue }

                let idle = max(0, now.timeIntervalSince(tab.lastAccessedAt ?? .distantPast))
                if isProtectedByActiveNetwork(tab, idle: idle, includeRealtime: true, underPressure: underPressure) { continue }
                let requiredIdle = (tab.type == .normal) ? normalGrace : pinnedGrace
                guard idle >= requiredIdle else { continue }
                let allowActiveNetwork = tab.browserPage?.hasActiveNetworkActivity == true
                let didFreeze: Bool
                if let freezeAction {
                    didFreeze = freezeAction(tab)
                } else {
                    didFreeze = tab.browserPage?.freezePageIfEligible(allowActiveNetwork: allowActiveNetwork) ?? false
                }
                if didFreeze {
                    frozenCount += 1
                }
            }
        }
        return frozenCount
    }

    /// Demotes detached idle background tabs from `.throttle` to `.suspend` so idle WebSocket /
    /// long-poll SPAs drop to 0% background CPU even while awaiting Deep Freeze.
    @discardableResult
    func demoteIdleBackgroundScheduling(
        now: Date = Date(),
        minIdleSeconds: TimeInterval = TabManager.backgroundSuspendDemoteIdleSeconds,
        containers: [TabContainer]? = nil
    ) -> Int {
        let settings = SettingsStore.shared
        let allContainers = containers ?? cachedContainers ?? fetchContainers()
        let activeOpenerIDs = activeOpenerTabIDs(in: allContainers)
        let visibleIDs = visibleTabIDs
        var demotedCount = 0

        for container in allContainers {
            for tab in container.tabs where tab.isWebViewReady {
                if visibleIDs.contains(tab.id) { continue }
                if tab.isLoading || tab.isPlayingMedia || tab.isFrozen { continue }
                if tab.browserPage?.isCapturingMedia == true { continue }
                if activeOpenerIDs.contains(tab.id) { continue }
                if AgentActivityTracker.shared.isTabProtectedFromEviction(tab.id, now: now) { continue }
                if settings.isAlwaysActiveDomain(for: tab.url) { continue }
                let idle = max(0, now.timeIntervalSince(tab.lastAccessedAt ?? .distantPast))
                guard idle >= minIdleSeconds else { continue }
                if tab.browserPage?.demoteBackgroundSchedulingIfEligible() == true {
                    demotedCount += 1
                }
            }
        }
        return demotedCount
    }

    private var deferredCleanupWorkItem: DispatchWorkItem?
    private var deferredWarningPressureWorkItem: DispatchWorkItem?
    private var consecutiveCleanupScrollDeferrals = 0

    /// True while any currently visible tab is in an active scroll gesture or momentum tail.
    private var isAnyVisibleTabScrolling: Bool {
        visibleTabs.contains { $0.browserPage?.isActivelyScrolling == true }
    }

    private func runPeriodicCleanup() {
        deferredCleanupWorkItem?.cancel()
        deferredCleanupWorkItem = nil
        if isAnyVisibleTabScrolling && consecutiveCleanupScrollDeferrals < 2 {
            consecutiveCleanupScrollDeferrals += 1
            let workItem = DispatchWorkItem { [weak self] in
                self?.runPeriodicCleanup()
            }
            deferredCleanupWorkItem = workItem
            DispatchQueue.main.asyncAfter(deadline: .now() + 1.5, execute: workItem)
            return
        }
        consecutiveCleanupScrollDeferrals = 0
        let signpost = PerformanceSignposts.signposter.beginInterval("PeriodicCleanup")
        defer { PerformanceSignposts.signposter.endInterval("PeriodicCleanup", signpost) }
        let allContainers = cachedContainers ?? fetchContainers()
        let policy = currentMemoryPolicy
        let memorySnapshot = Self.currentSystemMemorySnapshot()
        let memoryState = memorySnapshot.pressureState(for: policy)
        let is8GB = Self.physicalMemoryGB <= 8

        // 0) Restore throttling on long-idle background popup tabs (created with `.none` for short OAuth/2FA flows)
        //    and bound stale serialized interactionState blobs on unloaded tabs during multi-day sessions.
        let now = Date()
        let visibleIDs = visibleTabIDs
        for container in allContainers {
            for tab in container.tabs where tab.isWebViewReady && tab.isPopupTab {
                guard !visibleIDs.contains(tab.id),
                      !tab.isLoading,
                      !tab.isPlayingMedia,
                      !tab.isFrozen
                else { continue }
                let idle = max(0, now.timeIntervalSince(tab.lastAccessedAt ?? .distantPast))
                if idle >= Self.popupUnthrottledGraceSeconds {
                    tab.browserPage?.setBackgroundSuspensionDisabled(false)
                }
            }
        }
        pruneStaleInteractionStates(in: allContainers, now: now)

        // 1) Demote detached idle background tabs from `.throttle` -> `.suspend` (0% CPU even during
        //    realtime/long-poll grace) and graduate eligible tabs to Deep Freeze (instant resume, no reload).
        _ = demoteIdleBackgroundScheduling(
            now: now,
            minIdleSeconds: memoryState == .abundant ? Self.backgroundSuspendDemoteIdleSeconds : 30,
            containers: allContainers
        )
        _ = freezeIdleBackgroundTabs(
            now: now,
            containers: allContainers,
            policy: policy,
            underPressure: memoryState != .abundant
        )

        // 2) Honor explicit user timeouts and soft live-tab caps.
        cleanupOldTabs(containers: allContainers)
        removeOldTabs(containers: allContainers)
        autoClearContainerTabs(containers: allContainers)
        enforceLiveWebViewBudget(containers: allContainers)

        // 3) Non-destructively trim BFCache on active & still-warm heavy tabs (never wake frozen tabs).
        for container in allContainers {
            for tab in container.tabs where tab.isWebViewReady {
                let isActive = visibleIDs.contains(tab.id)
                if !isActive && tab.isFrozen { continue }
                tab.browserPage?.trimMemoryIfHeavy(isActive: isActive)
            }
        }

        if let sustainedPressure = memorySnapshot.kernelPressure {
            handleMemoryPressure(level: sustainedPressure, containers: allContainers)
        } else if memoryState == .critical {
            handleMemoryPressure(level: .critical, containers: allContainers)
        }

        let evictedRunaway = evictRunawayIdleWebViewIfNeeded(containers: allContainers, policy: policy)
        let evictedForBudget = enforceBackgroundMemoryBudget(
            pinnedMinIdleSeconds: is8GB ? 10 * 60 : 20 * 60,
            maxEvictions: is8GB ? 3 : 2,
            containers: allContainers,
            memoryState: memoryState,
            policy: policy
        )
        if evictedRunaway || evictedForBudget > 0 {
            BrowserEngine.shared.clearWebProcessCaches()
        }
    }

    /// Proactively evicts at most one extreme runaway idle background tab (>= threshold, idle >= minIdleSeconds)
    /// using zero-IPC kernel `proc_pid_rusage` so a single leaking WebContent process never drags the app into swap.
    @discardableResult
    func evictRunawayIdleWebViewIfNeeded(
        now: Date = Date(),
        minIdleSeconds: TimeInterval? = nil,
        thresholdBytes: UInt64? = nil,
        containers: [TabContainer]? = nil,
        policy: TabMemoryPolicy? = nil,
        footprintProvider: ((Tab) -> UInt64?)? = nil
    ) -> Bool {
        let resolvedPolicy = policy ?? currentMemoryPolicy
        let settings = SettingsStore.shared
        let configuredTimeout = settings.tabAliveTimeout
        let isNeverTimeout = configuredTimeout >= 365 * 24 * 60 * 60
        let baseThreshold = thresholdBytes ?? resolvedPolicy.runawayTabFootprintBytes
        let effectiveThreshold = isNeverTimeout ? baseThreshold.multipliedReportingOverflow(by: 2).partialValue : baseThreshold
        let pinnedThreshold = effectiveThreshold + (effectiveThreshold / 2)
        let normalMinIdle = minIdleSeconds ?? resolvedPolicy.runawayMinIdleSeconds
        let pinnedMinIdle = max(normalMinIdle, 20 * 60)
        let allContainers = containers ?? cachedContainers ?? fetchContainers()
        let activeOpenerIDs = activeOpenerTabIDs(in: allContainers)
        let visibleIDs = visibleTabIDs
        let measureFootprint = footprintProvider ?? { $0.browserPage?.webContentFootprintBytes }

        var heaviestNormal: (tab: Tab, footprint: UInt64, idle: TimeInterval, score: Double)?
        var heaviestPinned: (tab: Tab, footprint: UInt64, idle: TimeInterval, score: Double)?
        for container in allContainers {
            for tab in container.tabs where tab.isWebViewReady {
                let idle = max(0, now.timeIntervalSince(tab.lastAccessedAt ?? .distantPast))
                if visibleIDs.contains(tab.id) || tab.isLoading || tab.isPlayingMedia || isProtectedByActiveNetwork(tab, idle: idle, includeRealtime: false) || tab.browserPage?.isCapturingMedia == true { continue }
                if activeOpenerIDs.contains(tab.id) { continue }
                if AgentActivityTracker.shared.isTabProtectedFromEviction(tab.id, now: now) { continue }
                if settings.isAlwaysActiveDomain(for: tab.url) { continue }
                guard let footprint = measureFootprint(tab) else { continue }
                let score = Self.evictionScore(footprintBytes: footprint, idleSeconds: idle)
                if tab.type == .normal {
                    guard idle >= normalMinIdle, footprint >= effectiveThreshold else { continue }
                    if let current = heaviestNormal {
                        if score > current.score {
                            heaviestNormal = (tab, footprint, idle, score)
                        }
                    } else {
                        heaviestNormal = (tab, footprint, idle, score)
                    }
                } else {
                    guard idle >= pinnedMinIdle, footprint >= pinnedThreshold else { continue }
                    if let current = heaviestPinned {
                        if score > current.score {
                            heaviestPinned = (tab, footprint, idle, score)
                        }
                    } else {
                        heaviestPinned = (tab, footprint, idle, score)
                    }
                }
            }
        }

        guard let target = heaviestNormal ?? heaviestPinned else { return false }
        target.tab.destroyWebView(preserveInteractionState: true)
        return true
    }

    private enum ProcessIdentity: Hashable {
        case pid(pid_t)
        case tab(UUID)
    }

    private static func processIdentity(for tab: Tab, pid: pid_t?) -> ProcessIdentity {
        if let pid, pid > 0 {
            return .pid(pid)
        }
        return .tab(tab.id)
    }

    /// Enforces a RAM- and VM-headroom-aware aggregate footprint budget across background WebContent
    /// processes via zero-IPC `proc_pid_rusage`. When macOS has abundant memory, frozen tabs stay live
    /// up to the generous hard safety ceiling; when VM headroom tightens, the soft budget kicks in.
    @discardableResult
    func enforceBackgroundMemoryBudget(
        now: Date = Date(),
        minIdleSeconds: TimeInterval? = nil,
        pinnedMinIdleSeconds: TimeInterval = 20 * 60,
        budgetBytes: UInt64? = nil,
        maxEvictions: Int = 2,
        containers: [TabContainer]? = nil,
        memoryState: SystemMemoryPressureState? = nil,
        policy: TabMemoryPolicy? = nil,
        footprintProvider: ((Tab) -> UInt64?)? = nil,
        pidProvider: ((Tab) -> pid_t?)? = nil
    ) -> Int {
        guard maxEvictions > 0 else { return 0 }
        let resolvedPolicy = policy ?? currentMemoryPolicy
        let resolvedMemoryState = memoryState ?? Self.currentSystemMemorySnapshot().pressureState(for: resolvedPolicy)
        let settings = SettingsStore.shared
        let configuredTimeout = settings.tabAliveTimeout
        let isNeverTimeout = configuredTimeout >= 365 * 24 * 60 * 60

        let baseBudget: UInt64
        let defaultNormalMinIdle: TimeInterval
        if let explicitBudget = budgetBytes {
            baseBudget = explicitBudget
            defaultNormalMinIdle = resolvedPolicy.softBudgetMinIdleSeconds
        } else if resolvedMemoryState == .abundant {
            baseBudget = resolvedPolicy.backgroundHardCeilingBytes
            defaultNormalMinIdle = resolvedPolicy.hardCeilingMinIdleSeconds
        } else {
            baseBudget = resolvedPolicy.backgroundSoftBudgetBytes
            defaultNormalMinIdle = resolvedPolicy.softBudgetMinIdleSeconds
        }
        let effectiveNormalMinIdle = minIdleSeconds ?? defaultNormalMinIdle
        let effectiveBudget = isNeverTimeout ? baseBudget.multipliedReportingOverflow(by: 2).partialValue : baseBudget
        let allContainers = containers ?? cachedContainers ?? fetchContainers()
        let activeOpenerIDs = activeOpenerTabIDs(in: allContainers)
        let visibleIDs = visibleTabIDs
        let measureFootprint = footprintProvider ?? { $0.browserPage?.webContentFootprintBytes }
        let measurePID = pidProvider ?? { $0.browserPage?.webContentProcessID }
        let visiblePIDs = visibleWebContentProcessIDs(using: measurePID)

        var footprintByProcess: [ProcessIdentity: UInt64] = [:]
        var liveTabsPerProcess: [ProcessIdentity: Int] = [:]
        var evictableNormals: [(tab: Tab, process: ProcessIdentity, footprint: UInt64, idle: TimeInterval, score: Double)] = []
        var evictablePinnedFavs: [(tab: Tab, process: ProcessIdentity, footprint: UInt64, idle: TimeInterval, score: Double)] = []

        for container in allContainers {
            for tab in container.tabs where tab.isWebViewReady {
                if visibleIDs.contains(tab.id) { continue }
                let pid = measurePID(tab)
                // Skip tabs sharing any visible split/active tab's WebContent process — evicting them frees 0 bytes.
                if let pid, visiblePIDs.contains(pid) { continue }

                let process = Self.processIdentity(for: tab, pid: pid)
                let footprint = measureFootprint(tab) ?? 0
                if footprint > (footprintByProcess[process] ?? 0) {
                    footprintByProcess[process] = footprint
                }
                liveTabsPerProcess[process, default: 0] += 1

                let idle = max(0, now.timeIntervalSince(tab.lastAccessedAt ?? .distantPast))
                guard !tab.isPlayingMedia,
                      !tab.isLoading,
                      !isProtectedByActiveNetwork(tab, idle: idle, includeRealtime: false),
                      !(tab.browserPage?.isCapturingMedia ?? false),
                      !activeOpenerIDs.contains(tab.id),
                      !AgentActivityTracker.shared.isTabProtectedFromEviction(tab.id, now: now),
                      !settings.isAlwaysActiveDomain(for: tab.url)
                else {
                    continue
                }
                guard footprint > 0 else { continue }
                let score = Self.evictionScore(footprintBytes: footprint, idleSeconds: idle)
                if tab.type == .normal {
                    guard idle >= effectiveNormalMinIdle else { continue }
                    evictableNormals.append((tab, process, footprint, idle, score))
                } else {
                    guard idle >= pinnedMinIdleSeconds else { continue }
                    evictablePinnedFavs.append((tab, process, footprint, idle, score))
                }
            }
        }

        var totalBackgroundBytes = footprintByProcess.values.reduce(UInt64(0), &+)
        guard totalBackgroundBytes > effectiveBudget,
              (!evictableNormals.isEmpty || !evictablePinnedFavs.isEmpty)
        else {
            return 0
        }

        let rankByScore: (
            (tab: Tab, process: ProcessIdentity, footprint: UInt64, idle: TimeInterval, score: Double),
            (tab: Tab, process: ProcessIdentity, footprint: UInt64, idle: TimeInterval, score: Double)
        ) -> Bool = { lhs, rhs in
            if lhs.score != rhs.score { return lhs.score > rhs.score }
            return lhs.footprint != rhs.footprint ? lhs.footprint > rhs.footprint : lhs.idle > rhs.idle
        }
        evictableNormals.sort(by: rankByScore)
        evictablePinnedFavs.sort(by: rankByScore)

        var evictedCount = 0
        for candidate in evictableNormals + evictablePinnedFavs where evictedCount < maxEvictions && totalBackgroundBytes > effectiveBudget {
            candidate.tab.destroyWebView(preserveInteractionState: true)
            let remainingInProcess = (liveTabsPerProcess[candidate.process] ?? 1) - 1
            liveTabsPerProcess[candidate.process] = remainingInProcess
            if remainingInProcess <= 0, let processBytes = footprintByProcess[candidate.process] {
                totalBackgroundBytes = totalBackgroundBytes > processBytes ? (totalBackgroundBytes - processBytes) : 0
            }
            evictedCount += 1
        }
        return evictedCount
    }

    private func purgeInMemoryCaches(in allContainers: [TabContainer], now: Date, aggressive: Bool) {
        BrowserEngine.shared.clearWebProcessCaches()
        // Clear BFCache across warm/active live tabs (frozen tabs already cleared BFCache on freeze)
        // and detach hidden warm-attached views from BrowserPageHostView so WindowServer/WebKit.GPU
        // can immediately release hidden IOSurface layers under memory pressure.
        let visibleIDs = visibleTabIDs
        for container in allContainers {
            for tab in container.tabs where tab.isWebViewReady && !tab.isFrozen {
                if !visibleIDs.contains(tab.id) {
                    tab.browserPage?.detachFromHostIfWarm()
                }
                tab.browserPage?.clearBackForwardCache()
            }
        }
        LocalFavIconCache.clearMemoryCaches()
        FaviconService.shared.clearMemoryCaches()
        AdBlockEngine.shared.clearAdvancedScriptCache()
        TabSwitcherSnapshotCache.clear()
        mediaController.clearIdleVideoFrames()
        DispatchQueue.global(qos: .utility).async {
            URLCache.shared.removeAllCachedResponses()
        }

        guard aggressive else { return }
        // Drop stale serialized WebKit interactionState blobs on long-unloaded tabs so UI-process
        // memory stays bounded across multi-day sessions.
        pruneStaleInteractionStates(in: allContainers, now: now, maxAge: 2 * 60 * 60, maxTotalBytes: 8 * 1024 * 1024)
    }

    func pruneStaleInteractionStates(
        in allContainers: [TabContainer],
        now: Date = Date(),
        maxAge: TimeInterval = TabManager.periodicInteractionStateMaxAgeSeconds,
        maxTotalBytes: Int = TabManager.periodicInteractionStateBudgetBytes
    ) {
        let visibleIDs = visibleTabIDs
        var surviving: [(tab: Tab, idle: TimeInterval, bytes: Int)] = []
        var totalBytes = 0
        for container in allContainers {
            for tab in container.tabs where !tab.isWebViewReady && !visibleIDs.contains(tab.id) {
                guard let blob = tab.savedInteractionState else { continue }
                let idle = max(0, now.timeIntervalSince(tab.lastAccessedAt ?? .distantPast))
                if idle >= maxAge {
                    tab.savedInteractionState = nil
                } else {
                    let size = (blob as? Data)?.count ?? 64 * 1024
                    totalBytes += size
                    surviving.append((tab, idle, size))
                }
            }
        }
        guard totalBytes > maxTotalBytes else { return }
        surviving.sort { $0.idle > $1.idle }
        for item in surviving where totalBytes > maxTotalBytes {
            item.tab.savedInteractionState = nil
            totalBytes -= item.bytes
        }
    }

    /// Start the automatic cleanup timer
    private func startCleanupTimer() {
        let timer = Timer.scheduledTimer(withTimeInterval: 60.0, repeats: true) { [weak self] _ in
            DispatchQueue.main.async {
                self?.runPeriodicCleanup()
            }
        }
        timer.tolerance = 10.0
        cleanupTimer = timer
    }

    private func enforceAgentWebViewCap(in allContainers: [TabContainer], now: Date) {
        let visibleIDs = visibleTabIDs
        var liveProtectedAgentTabs: [Tab] = []
        for container in allContainers {
            for tab in container.tabs where tab.isWebViewReady {
                if visibleIDs.contains(tab.id) || tab.isPlayingMedia { continue }
                if AgentActivityTracker.shared.isTabProtectedFromEviction(tab.id, now: now) {
                    liveProtectedAgentTabs.append(tab)
                }
            }
        }
        if liveProtectedAgentTabs.count > AgentActivityTracker.maxLiveAgentWebViews {
            let excess = liveProtectedAgentTabs.count - AgentActivityTracker.maxLiveAgentWebViews
            let evictable = liveProtectedAgentTabs
                .filter { AgentActivityTracker.shared.isTabEvictable($0.id) }
                .sorted {
                    AgentActivityTracker.shared.lastTouchedDate(for: $0.id) < AgentActivityTracker.shared.lastTouchedDate(for: $1.id)
                }
            for tab in evictable.prefix(excess) {
                tab.destroyWebView()
            }
        }
    }

    /// Incrementally freezes warm tabs and evicts the highest-score runaway or oldest idle
    /// background tabs under OS memory pressure instead of panic-killing nearly all open tabs.
    func handleMemoryPressure(
        level: MemoryPressureLevel,
        now: Date = Date(),
        containers: [TabContainer]? = nil,
        policy: TabMemoryPolicy? = nil,
        footprintProvider: ((Tab) -> UInt64?)? = nil,
        pidProvider: ((Tab) -> pid_t?)? = nil
    ) {
        let resolvedPolicy = policy ?? currentMemoryPolicy
        let settings = SettingsStore.shared
        let allContainers = containers ?? cachedContainers ?? fetchContainers()
        let activeOpenerIDs = activeOpenerTabIDs(in: allContainers)
        let visibleIDs = visibleTabIDs
        let measureFootprint = footprintProvider ?? { $0.browserPage?.webContentFootprintBytes }
        let measurePID = pidProvider ?? { $0.browserPage?.webContentProcessID }
        let visiblePIDs = visibleWebContentProcessIDs(using: measurePID)

        enforceAgentWebViewCap(in: allContainers, now: now)

        var footprintByProcess: [ProcessIdentity: UInt64] = [:]
        var liveTabsPerProcess: [ProcessIdentity: Int] = [:]
        var normalCandidates: [(tab: Tab, process: ProcessIdentity, idle: TimeInterval, footprint: UInt64, score: Double)] = []
        var pinnedFavCandidates: [(tab: Tab, process: ProcessIdentity, idle: TimeInterval, footprint: UInt64, score: Double)] = []
        var whitelistedEmergencyCandidates: [(tab: Tab, process: ProcessIdentity, idle: TimeInterval, footprint: UInt64, score: Double)] = []
        for container in allContainers {
            for tab in container.tabs where tab.isWebViewReady {
                if visibleIDs.contains(tab.id) || tab.isPlayingMedia || tab.browserPage?.isCapturingMedia == true { continue }
                if activeOpenerIDs.contains(tab.id) { continue }
                let pid = measurePID(tab)
                if let pid, visiblePIDs.contains(pid) { continue }
                let process = Self.processIdentity(for: tab, pid: pid)
                let footprint = measureFootprint(tab) ?? 0
                if footprint > (footprintByProcess[process] ?? 0) {
                    footprintByProcess[process] = footprint
                }
                liveTabsPerProcess[process, default: 0] += 1
                if AgentActivityTracker.shared.isTabProtectedFromEviction(tab.id, now: now) { continue }
                let idle = max(0, now.timeIntervalSince(tab.lastAccessedAt ?? .distantPast))
                let score = Self.evictionScore(footprintBytes: footprint, idleSeconds: idle)
                if settings.isAlwaysActiveDomain(for: tab.url) {
                    whitelistedEmergencyCandidates.append((tab, process, idle, footprint, score))
                    continue
                }
                if tab.type == .normal {
                    normalCandidates.append((tab, process, idle, footprint, score))
                } else {
                    pinnedFavCandidates.append((tab, process, idle, footprint, score))
                }
            }
        }

        let runawayThreshold = resolvedPolicy.runawayTabFootprintBytes
        let is8GB = Self.physicalMemoryGB <= 8
        let totalBackgroundBytes = footprintByProcess.values.reduce(UInt64(0), &+)
        switch level {
        case .warning:
            if let lastWarning = lastWarningMemoryPressureAt,
               now.timeIntervalSince(lastWarning) < 30
            {
                return
            }
            lastWarningMemoryPressureAt = now
            purgeInMemoryCaches(in: allContainers, now: now, aggressive: false)
            _ = demoteIdleBackgroundScheduling(now: now, minIdleSeconds: 30, containers: allContainers)
            _ = freezeIdleBackgroundTabs(
                now: now,
                normalMinIdleSeconds: 30,
                pinnedMinIdleSeconds: 60,
                containers: allContainers,
                policy: resolvedPolicy,
                underPressure: true
            )

            let budget = resolvedPolicy.backgroundSoftBudgetBytes
            let maxWarningEvictions = is8GB ? 4 : 2
            var remainingBytes = totalBackgroundBytes
            var evicted = 0
            var evictedTabIDs: Set<UUID> = []

            func recordEviction(_ item: (tab: Tab, process: ProcessIdentity, idle: TimeInterval, footprint: UInt64, score: Double)) {
                item.tab.destroyWebView(preserveInteractionState: true)
                evictedTabIDs.insert(item.tab.id)
                let remainingInProcess = (liveTabsPerProcess[item.process] ?? 1) - 1
                liveTabsPerProcess[item.process] = remainingInProcess
                if remainingInProcess <= 0, let processBytes = footprintByProcess[item.process] {
                    remainingBytes = remainingBytes > processBytes ? (remainingBytes - processBytes) : 0
                }
                evicted += 1
            }

            // 1) Target heaviest runaway idle tab first (>= threshold, idle >= 2m); continue to
            //    aggregate budget enforcement if background footprint is still over soft budget.
            let runaway = normalCandidates
                .filter { !$0.tab.isLoading && !self.isProtectedByActiveNetwork($0.tab, idle: $0.idle, includeRealtime: false, underPressure: true) && $0.footprint >= runawayThreshold && $0.idle >= 120 }
                .sorted { $0.score > $1.score }
            if let heaviest = runaway.first {
                recordEviction(heaviest)
            }

            // 2) Aggregate background soft memory budget: if background RAM still exceeds soft budget,
            //    evict highest-score idle tabs (normal first, then aged pinned/fav) until under budget.
            if remainingBytes > budget, evicted < maxWarningEvictions {
                let pinnedMinIdle: TimeInterval = is8GB ? 10 * 60 : 15 * 60
                let heavyNormals = normalCandidates
                    .filter { !evictedTabIDs.contains($0.tab.id) && !$0.tab.isLoading && !self.isProtectedByActiveNetwork($0.tab, idle: $0.idle, includeRealtime: false, underPressure: true) && $0.idle >= 90 && $0.footprint > 0 }
                    .sorted { $0.score > $1.score }
                let heavyPinned = pinnedFavCandidates
                    .filter { !evictedTabIDs.contains($0.tab.id) && !$0.tab.isLoading && !self.isProtectedByActiveNetwork($0.tab, idle: $0.idle, includeRealtime: false, underPressure: true) && $0.idle >= pinnedMinIdle && $0.footprint > 0 }
                    .sorted { $0.score > $1.score }
                for item in heavyNormals + heavyPinned where evicted < maxWarningEvictions && remainingBytes > budget {
                    recordEviction(item)
                }
            }
            if evicted > 0 {
                return
            }
            let maxBackground = max(1, resolvedPolicy.maxLiveNormalWebViews - 1)
            if normalCandidates.count > maxBackground {
                let aged = normalCandidates
                    .filter { $0.idle >= 5 * 60 }
                    .sorted { $0.idle > $1.idle }
                for item in aged.prefix(min(2, normalCandidates.count - maxBackground)) {
                    item.tab.destroyWebView(preserveInteractionState: true)
                }
            }

        case .critical:
            if let lastCritical = lastCriticalMemoryPressureAt,
               now.timeIntervalSince(lastCritical) < 30
            {
                return
            }
            lastCriticalMemoryPressureAt = now
            purgeInMemoryCaches(in: allContainers, now: now, aggressive: true)
            _ = demoteIdleBackgroundScheduling(now: now, minIdleSeconds: 15, containers: allContainers)
            _ = freezeIdleBackgroundTabs(
                now: now,
                normalMinIdleSeconds: 15,
                pinnedMinIdleSeconds: 30,
                containers: allContainers,
                policy: resolvedPolicy,
                underPressure: true
            )

            // Incrementally evict heaviest tabs first, then oldest idle tabs;
            // keep a floor of 4 lightweight frozen tabs, while reclaiming heavy tabs (>= 250 MiB on 8 GB)
            // even below the floor so 500–700 MB idle tabs never survive critical OS pressure.
            let criticalHeavyThreshold: UInt64 = is8GB ? min(runawayThreshold, 250 * 1024 * 1024) : runawayThreshold
            let maxEvictionsPerPulse = is8GB ? 5 : 3
            var evicted = 0
            var lightweightEvicted = 0

            let sortedNormals = normalCandidates.sorted { lhs, rhs in
                let lhsHeavy = lhs.footprint >= criticalHeavyThreshold
                let rhsHeavy = rhs.footprint >= criticalHeavyThreshold
                if lhsHeavy != rhsHeavy { return lhsHeavy }
                if lhsHeavy && rhsHeavy && lhs.score != rhs.score {
                    return lhs.score > rhs.score
                }
                return lhs.idle > rhs.idle
            }

            let minSurvivingLightweightNormal = 4
            var remainingNormals = normalCandidates.count
            for candidate in sortedNormals where evicted < maxEvictionsPerPulse {
                let isHeavy = candidate.footprint >= criticalHeavyThreshold
                if !isHeavy {
                    guard lightweightEvicted < 3, remainingNormals > minSurvivingLightweightNormal else { break }
                }
                guard isHeavy || candidate.idle >= 15 else { continue }
                candidate.tab.destroyWebView(preserveInteractionState: true)
                evicted += 1
                if !isHeavy { lightweightEvicted += 1 }
                remainingNormals -= 1
            }

            if evicted == 0 {
                let sortedPinned = pinnedFavCandidates.sorted { lhs, rhs in
                    let lhsHeavy = lhs.footprint >= criticalHeavyThreshold
                    let rhsHeavy = rhs.footprint >= criticalHeavyThreshold
                    if lhsHeavy != rhsHeavy { return lhsHeavy }
                    if lhsHeavy && rhsHeavy && lhs.score != rhs.score {
                        return lhs.score > rhs.score
                    }
                    return lhs.idle > rhs.idle
                }
                let minSurvivingLightweightPinned = 4
                var remainingPinned = pinnedFavCandidates.count
                for candidate in sortedPinned where evicted < (is8GB ? 3 : 2) {
                    let isHeavy = candidate.footprint >= criticalHeavyThreshold
                    guard isHeavy || remainingPinned > minSurvivingLightweightPinned else { break }
                    guard isHeavy || candidate.idle >= 60 else { continue }
                    candidate.tab.destroyWebView(preserveInteractionState: true)
                    evicted += 1
                    remainingPinned -= 1
                }
            }

            // Absolute last resort under critical OS pressure: if zero normal/pinned tabs were
            // eligible and an extreme runaway whitelisted tab exists, reclaim at most 1.
            if evicted == 0 {
                let emergency = whitelistedEmergencyCandidates
                    .filter { $0.footprint >= runawayThreshold && $0.idle >= 120 }
                    .sorted { $0.score > $1.score }
                if let target = emergency.first {
                    target.tab.destroyWebView(preserveInteractionState: true)
                }
            }
        }
    }

    private func startMemoryPressureMonitoring() {
        let source = DispatchSource.makeMemoryPressureSource(
            eventMask: [.warning, .critical],
            queue: .main
        )
        source.setEventHandler { [weak self] in
            guard let self else { return }
            let event = source.data
            let allContainers = self.fetchContainers()
            if event.contains(.critical) {
                self.deferredWarningPressureWorkItem?.cancel()
                self.deferredWarningPressureWorkItem = nil
                self.handleMemoryPressure(level: .critical, containers: allContainers)
            } else if event.contains(.warning) {
                if self.isAnyVisibleTabScrolling {
                    if self.deferredWarningPressureWorkItem == nil {
                        let workItem = DispatchWorkItem { [weak self] in
                            guard let self else { return }
                            self.deferredWarningPressureWorkItem = nil
                            self.handleMemoryPressure(level: .warning, containers: self.fetchContainers())
                        }
                        self.deferredWarningPressureWorkItem = workItem
                        DispatchQueue.main.asyncAfter(deadline: .now() + 1.5, execute: workItem)
                    }
                } else {
                    self.handleMemoryPressure(level: .warning, containers: allContainers)
                }
            }
        }
        source.resume()
        memoryPressureSource = source
    }

    deinit {
        cleanupTimer?.invalidate()
        deferredCleanupWorkItem?.cancel()
        deferredWarningPressureWorkItem?.cancel()
        postSwitchMaintenanceWorkItem?.cancel()
        memoryPressureSource?.cancel()
        if let containersChangedObserver {
            NotificationCenter.default.removeObserver(containersChangedObserver)
        }
    }

    /// Activate a tab by its persistent id. If the tab is in a
    /// different container, also activate that container.
    func activateTab(id: UUID) {
        let allContainers = cachedContainers ?? fetchContainers()
        for container in allContainers {
            if let tab = container.tabs.first(where: { $0.id == id }) {
                activateContainer(container)
                activateTab(tab)
                return
            }
        }
    }

    func selectTabAtIndex(_ index: Int) {
        guard let container = activeContainer else { return }

        // Match the sidebar ordering: favorites, then pinned, then normal tabs
        // All sorted by order in descending order
        let favoriteTabs = container.tabs
            .filter { $0.type == .fav }
            .sorted(by: Tab.sidebarSortOrder)

        let pinnedTabs = container.tabs
            .filter { $0.type == .pinned }
            .sorted(by: Tab.sidebarSortOrder)

        let normalTabs = container.tabs
            .filter { $0.type == .normal }
            .sorted(by: Tab.sidebarSortOrder)

        // Combine all tabs in the same order as the sidebar
        let allTabs = favoriteTabs + pinnedTabs + normalTabs

        // Handle special case: Command+9 selects the last tab
        let targetIndex = (index == 9) ? allTabs.count - 1 : index - 1

        // Validate index is within bounds
        guard targetIndex >= 0, targetIndex < allTabs.count else { return }

        let targetTab = allTabs[targetIndex]
        activateTab(targetTab)
    }

    func refreshOrderedContainers(broadcast: Bool = false, forcePublish: Bool = false) {
        let source = cachedContainers ?? fetchContainers()
        let sorted = source.sorted { $0.createdAt < $1.createdAt }
        let changed = forcePublish
            || sorted.count != orderedContainers.count
            || zip(sorted, orderedContainers).contains { $0.id != $1.id || $0.name != $1.name || $0.emoji != $1.emoji }
        if changed {
            orderedContainers = sorted
        }
        if broadcast {
            NotificationCenter.default.post(name: .tabContainersDidChange, object: self)
        }
    }

    func fetchContainers() -> [TabContainer] {
        do {
            let descriptor = FetchDescriptor<TabContainer>(sortBy: [SortDescriptor(\.lastAccessedAt, order: .reverse)])
            let fetched = try modelContext.fetch(descriptor)
            cachedContainers = fetched
            return fetched
        } catch {
            // Failed to fetch containers
        }
        return []
    }

    func reloadImportedContainers(selecting preferredContainerId: UUID? = nil) {
        cachedContainers = nil
        let containers = fetchContainers()
        refreshOrderedContainers(broadcast: !isPrivateWindow)
        if let preferredContainerId,
           let target = containers.first(where: { $0.id == preferredContainerId })
        {
            activateContainer(target)
        } else if let current = activeContainer,
                  let refreshed = containers.first(where: { $0.id == current.id })
        {
            activeContainer = refreshed
        }
        objectWillChange.send()
    }

    func updateInspectableDebuggingOnLiveTabs(_ enabled: Bool) {
        for container in cachedContainers ?? fetchContainers() {
            for tab in container.tabs where tab.isWebViewReady {
                tab.refreshBrowserPageForPrivacySettings()
            }
        }
    }

    func duplicateTab(_ tab: Tab) {
        // Create a new tab using the existing openTab method
        guard let historyManager = tab.historyManager else { return }
        guard let newTab = openTab(
            url: tab.url,
            historyManager: historyManager,
            downloadManager: tab.downloadManager,
            focusAfterOpening: false,
            isPrivate: tab.isPrivate,
            loadSilently: true
        ) else { return }
        self.reorderTabs(from: tab, toTab: newTab)
    }

    func refreshPrivacySettings(for containerId: UUID, reloadTabs: Bool = false) {
        guard let container = fetchContainer(id: containerId) else { return }

        let loadedTabs = container.tabs.filter(\.isWebViewReady)
        guard !loadedTabs.isEmpty else { return }

        for tab in loadedTabs {
            tab.refreshBrowserPageForPrivacySettings(reloadAfterApplying: reloadTabs)
        }
    }

    func refreshAllPrivacySettings(reloadTabs: Bool = false) {
        let allContainers = cachedContainers ?? fetchContainers()
        let loadedTabs = allContainers.flatMap { $0.tabs.filter(\.isWebViewReady) }
        guard !loadedTabs.isEmpty else { return }
        if loadedTabs.count == 1 {
            loadedTabs[0].refreshBrowserPageForPrivacySettings(reloadAfterApplying: reloadTabs)
            return
        }
        Task { @MainActor in
            for tab in loadedTabs {
                guard tab.isWebViewReady else { continue }
                tab.refreshBrowserPageForPrivacySettings(reloadAfterApplying: reloadTabs)
                await Task.yield()
            }
        }
    }

    private func trackRecentlyClosedTab(_ tab: Tab) {
        recentlyClosedTabs.append(ClosedTabSnapshot(tab: tab))
        if recentlyClosedTabs.count > maxRecentlyClosedTabs {
            recentlyClosedTabs.removeFirst(recentlyClosedTabs.count - maxRecentlyClosedTabs)
        }
    }

    private func shiftRestoredTabOrders(in container: TabContainer, restoring snapshot: ClosedTabSnapshot) {
        for tab in container.tabs where tab.type == snapshot.type && tab.order >= snapshot.order {
            tab.order += 1
        }
    }
}

private extension TabManager {
    func fetchContainer(id: UUID) -> TabContainer? {
        if let cached = cachedContainers?.first(where: { $0.id == id }) {
            return cached
        }
        let descriptor = FetchDescriptor<TabContainer>(
            predicate: #Predicate { $0.id == id }
        )

        do {
            return try modelContext.fetch(descriptor).first
        } catch {
            return nil
        }
    }

    func prepareForContainerDeletion(isActiveContainer: Bool) {
        guard isActiveContainer else { return }

        activeTab?.maybeIsActive = false
        activeTab = nil
        activeContainer = nil
    }

    func deleteContainerContents(_ container: TabContainer, containerId: UUID) {
        for tab in Array(container.tabs) {
            if tab.isWebViewReady {
                tab.destroyWebView()
            }
            mediaController.removeSession(for: tab.id)
            modelContext.delete(tab)
        }

        for folder in Array(container.folders) {
            modelContext.delete(folder)
        }

        for history in fetchHistory(for: containerId) {
            modelContext.delete(history)
        }
    }

    /// Deletes history off-main-actor in chunks so huge Spaces don't freeze the UI.
    private func deleteHistoryInBatches(for containerId: UUID, batchSize: Int = 400) async {
        _ = await HistoryManager.clearHistory(
            for: containerId,
            modelContainer: modelContainer,
            batchSize: batchSize
        )
    }

    func activateFallbackContainerIfNeeded(afterDeletingActiveContainer wasActiveContainer: Bool) {
        guard wasActiveContainer else { return }

        if let nextContainer = fetchContainers().first {
            activateContainer(nextContainer)
        } else {
            _ = createContainer()
        }
    }

    func fetchHistory(for containerId: UUID) -> [History] {
        let targetID: UUID? = containerId
        let descriptor = FetchDescriptor<History>(
            predicate: #Predicate { $0.containerID == targetID || $0.container?.id == containerId }
        )

        do {
            return try modelContext.fetch(descriptor)
        } catch {
            return []
        }
    }
}
