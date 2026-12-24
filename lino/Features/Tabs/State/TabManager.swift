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
    let modelContainer: ModelContainer
    let modelContext: ModelContext
    let mediaController: MediaController
    let isPrivateWindow: Bool

    var recentTabs: [Tab] {
        guard let container = activeContainer else { return [] }
        return Array(container.tabs
            .sorted { ($0.lastAccessedAt ?? Date.distantPast) > ($1.lastAccessedAt ?? Date.distantPast) }
            .prefix(SettingsStore.shared.maxRecentTabs)
        )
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
    private var cachedContainers: [TabContainer]?
    private var recentlyClosedTabs: [ClosedTabSnapshot] = []
    private let maxRecentlyClosedTabs = 5
    private nonisolated static let physicalMemoryGB: UInt64 = ProcessInfo.processInfo.physicalMemory / (1024 * 1024 * 1024)
    /// Detached inactive WKWebViews suspend at ~0% CPU with volatile GPU layers,
    /// while RAM-scaled caps keep 8-16 GB Macs out of swap thrashing.
    nonisolated static let defaultMaxLiveWebViews: Int = {
        if physicalMemoryGB <= 8 { return 8 }
        if physicalMemoryGB <= 16 { return 16 }
        if physicalMemoryGB <= 32 { return 32 }
        return 48
    }()
    nonisolated static let defaultMaxLivePinnedOrFavWebViews: Int = {
        if physicalMemoryGB <= 8 { return 6 }
        if physicalMemoryGB <= 16 { return 10 }
        if physicalMemoryGB <= 32 { return 16 }
        return 24
    }()
    nonisolated static let defaultPinnedFavIdleTimeout: TimeInterval = {
        if physicalMemoryGB <= 8 { return 30 * 60 }
        if physicalMemoryGB <= 16 { return 60 * 60 }
        return 120 * 60
    }()
    nonisolated static let runawayTabFootprintBytes: UInt64 = {
        if physicalMemoryGB <= 8 { return 320 * 1024 * 1024 }
        if physicalMemoryGB <= 16 { return 512 * 1024 * 1024 }
        return 768 * 1024 * 1024
    }()
    /// Aggregate physical footprint cap across all live background WebContent processes
    /// (Chromium Memory Saver / Firefox TabUnloader style RAM-scaled budget).
    nonisolated static let backgroundMemoryBudgetBytes: UInt64 = {
        if physicalMemoryGB <= 8 { return 400 * 1024 * 1024 }
        if physicalMemoryGB <= 16 { return 1024 * 1024 * 1024 }
        if physicalMemoryGB <= 32 { return 2048 * 1024 * 1024 }
        return 3584 * 1024 * 1024
    }()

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
        isPrivateWindow: Bool = false
    ) {
        self.modelContainer = modelContainer
        self.modelContext = modelContext
        self.mediaController = mediaController
        self.tabSearchingService = tabSearchingService
        self.isPrivateWindow = isPrivateWindow

        initializeActiveContainerAndTab()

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
        if let url = SearchEngineService().getSearchURLForEngine(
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

    func togglePinTab(_ tab: Tab) {
        if tab.type == .pinned {
            tab.type = .normal
            tab.savedURL = nil
        } else {
            tab.type = .pinned
            tab.savedURL = tab.url
        }

        try? modelContext.save()
    }

    func toggleFavTab(_ tab: Tab) {
        if tab.type == .fav {
            tab.type = .normal
            tab.savedURL = nil
        } else {
            tab.type = .fav
            tab.savedURL = tab.url
        }

        try? modelContext.save()
    }

    // MARK: - Container Public API's

    func moveTabToContainer(_ tab: Tab, toContainer: TabContainer) {
        tab.container = toContainer
        try? modelContext.save()
    }

    private func initializeActiveContainerAndTab() {
        if isPrivateWindow {
            syncPrivateSpacesFromPersistentStore()
        }

        // Ensure containers are fetched
        let containers = fetchContainers()

        // Get the last accessed container, but land on the initial Home/Search view (`activeTab = nil`)
        // on fresh app launch instead of auto-opening the previous session's last tab.
        if let lastAccessedContainer = containers.first {
            activeContainer = lastAccessedContainer
            activeTab = nil
        } else {
            let newContainer = createContainer()
            activeContainer = newContainer
        }
    }

    /// Mirrors persistent Spaces that have `showInPrivateMode` enabled into this Private window's
    /// in-memory `ModelContext` (preserving Space & bookmark IDs for folders/extensions, while keeping
    /// all tabs, cookies, and history isolated and ephemeral).
    func syncPrivateSpacesFromPersistentStore(persistentContainer: ModelContainer? = nil) {
        guard isPrivateWindow else { return }
        guard let sourceContainer = persistentContainer ?? (try? ModelConfiguration.createLinoContainer(isPrivate: false)) else {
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

        // Remove containers that are no longer enabled in Private mode (or empty fallback Default when real spaces exist).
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
                modelContext.delete(container)
                existingByID.removeValue(forKey: container.id)
            }
        }

        // Insert mirrors for newly enabled persistent Spaces.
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
            objectWillChange.send()

            // Website-data wipe can be slow; keep it after the Space is gone from UI/DB.
            await PrivacyService.clearAllWebsiteData(for: containerId)
        }
    }

    func activateContainer(_ container: TabContainer, activateLastAccessedTab: Bool = true) {
        if activeContainer?.id == container.id {
            return
        }

        let now = Date()
        let previousTab = activeTab
        previousTab?.lastAccessedAt = now
        activeContainer = container
        container.lastAccessedAt = now

        // Set the most recently accessed tab in the container
        if activateLastAccessedTab,
           let lastAccessedTab = container.tabs.max(by: {
               ($0.lastAccessedAt ?? .distantPast) < ($1.lastAccessedAt ?? .distantPast)
           }),
           lastAccessedTab.isWebViewReady
        {
            if previousTab?.id != lastAccessedTab.id, previousTab?.isPlayingMedia == false {
                previousTab?.browserPage?.setHidden(true)
            }
            activeTab?.maybeIsActive = false
            activeTab = lastAccessedTab
            activeTab?.maybeIsActive = true
            lastAccessedTab.browserPage?.setHidden(false)
            lastAccessedTab.lastAccessedAt = now
        } else {
            if previousTab?.isPlayingMedia == false {
                previousTab?.browserPage?.setHidden(true)
            }
            activeTab?.maybeIsActive = false
            activeTab = nil
        }

        scheduleDeferredSave()
    }

    private func scheduleDeferredSave() {
        deferredSaveWorkItem?.cancel()
        let workItem = DispatchWorkItem { [weak self] in
            try? self?.modelContext.save()
        }
        deferredSaveWorkItem = workItem
        DispatchQueue.main.asyncAfter(deadline: .now() + 1.5, execute: workItem)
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
            order: container.tabs.count + 1,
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
                order: container.tabs.count + 1,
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
            order: container.tabs.count + 1,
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
            order: container.tabs.count + 1,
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
        modelContext.insert(newTab)
        container.tabs.append(newTab)

        newTab.attachExistingBrowserPage(
            page,
            historyManager: resolvedHistory,
            downloadManager: resolvedDownload,
            tabManager: self,
            isPrivate: isPrivate
        )

        if focusAfterOpening {
            activateTab(newTab)
        } else {
            enforceLiveWebViewBudget()
            scheduleDeferredSave()
        }

        container.lastAccessedAt = Date()
        return newTab
    }

    func reorderTabs(from: Tab, toTab: Tab) {
        from.container.reorderTabs(from: from, to: toTab)
        try? modelContext.save()
    }

    func switchSections(from: Tab, toTab: Tab) {
        from.switchSections(from: from, to: toTab)
        try? modelContext.save()
    }

    func closeTab(tab: Tab, shouldTrackForRestore: Bool = true) {
        // If the closed tab was active, select another tab
        if self.activeTab?.id == tab.id {
            if let opener = tab.openerTab,
               opener.id != tab.id,
               tab.container.tabs.contains(where: { $0.id == opener.id }),
               opener.isWebViewReady
            {
                self.activateTab(opener)
            } else if let nextTab = tab.container.tabs
                .filter({ $0.id != tab.id && $0.isWebViewReady })
                .sorted(by: { $0.lastAccessedAt ?? Date.distantPast > $1.lastAccessedAt ?? Date.distantPast })
                .first
            {
                self.activateTab(nextTab)

                //            } else if let nextContainer = containers.first(where: { $0.id != tab.container.id }) {
                //                self.activateContainer(nextContainer)
                //
            } else {
                self.activeTab = nil
            }
        } else {
            self.activeTab = activeTab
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
        if isNormalTab {
            modelContext.delete(tab)
            try? modelContext.save()
        } else {
            tab.isWebViewReady = false
        }
        mediaController.removeSession(for: tabID)
        let teardownPopupGraceDelay: TimeInterval = (tab.isPopupTab && !tab.isPlayingMedia) ? 0.15 : 0
        let runTeardown = { [weak self] in
            tab.stopMedia { [weak self] in
                DispatchQueue.main.async {
                    tab.destroyWebView()
                    if !isNormalTab, let self {
                        try? self.modelContext.save()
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
        let container = fetchContainers()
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
        try? modelContext.save()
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

        let previousTab = activeTab
        if let previousTab, !previousTab.isPlayingMedia {
            previousTab.browserPage?.trimMemoryForBackgrounding()
            previousTab.browserPage?.setHidden(true)
        }

        let now = Date()
        previousTab?.lastAccessedAt = now
        // Activate the tab
        activeTab?.maybeIsActive = false
        activeTab = tab
        activeTab?.maybeIsActive = true
        if #available(macOS 15.4, *) {
            WebExtensionManager.shared.activateTab(
                tabID: tab.id,
                spaceID: tab.container.id,
                isPrivate: tab.isPrivate
            )
        }
        tab.lastAccessedAt = now
        if activeContainer?.id != tab.container.id {
            activeContainer = tab.container
            tab.container.lastAccessedAt = now
        }

        // Lazy load WebView if not ready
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
                // Auto-upgrade smart lite Agent tab to full rendering when the user views it
                tab.isAgentLiteMode = false
                if let page = tab.browserPage {
                    Task { @MainActor in
                        await page.setLiteResourceBlocking(false)
                        page.reload()
                    }
                }
            }
            tab.browserPage?.setHidden(false)
            if !tab.colorUpdated {
                tab.updateHeaderColor()
            }
            enforceLiveWebViewBudget()
        }
        scheduleDeferredSave()
    }

    func teardownAllLiveWebViews() {
        deferredSaveWorkItem?.cancel()
        deferredSaveWorkItem = nil
        try? modelContext.save()
        if let historyManager = defaultHistoryManager {
            Task { await historyManager.flushPendingSaves() }
        }
        for container in fetchContainers() {
            for tab in container.tabs where tab.browserPage != nil {
                mediaController.removeSession(for: tab.id)
                tab.destroyWebView()
            }
        }
    }

    private func resolvedHistoryManager() -> HistoryManager {
        if let defaultHistoryManager { return defaultHistoryManager }
        return HistoryManager(modelContainer: modelContainer, modelContext: modelContext)
    }

    private func resolvedDownloadManager() -> DownloadManager {
        if let defaultDownloadManager { return defaultDownloadManager }
        return DownloadManager(modelContainer: modelContainer, modelContext: modelContext)
    }

    /// Evicts least-recently-accessed background WebViews using a tiered budget while honoring
    /// `tabAliveTimeout` ("Never" skips routine eviction) and protecting recently used tabs.
    func enforceLiveWebViewBudget(
        maxLiveCount: Int = TabManager.defaultMaxLiveWebViews,
        maxLivePinnedOrFavCount: Int = TabManager.defaultMaxLivePinnedOrFavWebViews,
        pinnedFavIdleTimeout: TimeInterval = TabManager.defaultPinnedFavIdleTimeout,
        respectAliveTimeout: Bool = true,
        allowEvictingRecentTabs: Bool = false,
        containers: [TabContainer]? = nil
    ) {
        let configuredTimeout = SettingsStore.shared.tabAliveTimeout
        let isNeverTimeout = configuredTimeout >= 365 * 24 * 60 * 60
        let allContainers = containers ?? cachedContainers ?? fetchContainers()
        let now = Date()
        var liveNormalTabs: [Tab] = []
        var livePinnedFavTabs: [Tab] = []
        var liveProtectedAgentTabs: [Tab] = []
        var activeCount = 0

        for container in allContainers {
            for tab in container.tabs where tab.isWebViewReady {
                if tab.id == activeTab?.id {
                    activeCount += 1
                    continue
                }
                guard !tab.isPlayingMedia else {
                    continue
                }
                if AgentActivityTracker.shared.isTabProtectedFromEviction(tab.id, now: now) {
                    liveProtectedAgentTabs.append(tab)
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

        let allowedNormalBackground = max(0, maxLiveCount - activeCount)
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
            ? max(pinnedFavIdleTimeout, min(configuredTimeout, 120 * 60))
            : pinnedFavIdleTimeout
        if livePinnedFavTabs.count > maxLivePinnedOrFavCount {
            let idleCandidates = livePinnedFavTabs
                .filter { tab in
                    guard effectivePinnedIdleTimeout > 0 else { return true }
                    let idle = now.timeIntervalSince(tab.lastAccessedAt ?? .distantPast)
                    return idle >= effectivePinnedIdleTimeout
                }
                .sorted {
                    ($0.lastAccessedAt ?? .distantPast) < ($1.lastAccessedAt ?? .distantPast)
                }
            let excess = livePinnedFavTabs.count - maxLivePinnedOrFavCount
            for tab in idleCandidates.prefix(excess) {
                tab.destroyWebView()
            }
        }
    }

    /// Clean up old tabs that haven't been accessed recently to preserve memory
    func cleanupOldTabs(containers: [TabContainer]? = nil) {
        let timeout = SettingsStore.shared.tabAliveTimeout
        // Skip cleanup if set to "Never" (365 days)
        guard timeout < 365 * 24 * 60 * 60 else { return }

        let allContainers = containers ?? fetchContainers()
        for container in allContainers {
            for tab in container.tabs {
                if !tab.isAlive,
                   tab.isWebViewReady,
                   tab.id != activeTab?.id,
                   !tab.isPlayingMedia,
                   tab.type == .normal,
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

        for container in allContainers {
            let tabsToClose = container.tabs.filter { tab in
                guard let lastAccessed = tab.lastAccessedAt else { return false }
                return lastAccessed < cutoffDate
                    && tab.id != activeTab?.id
                    && !tab.isPlayingMedia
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

        for container in allContainers {
            let policy = settings.autoClearTabsAfter(for: container.id)
            guard let timeout = policy.seconds else { continue }

            let cutoffDate = Date().addingTimeInterval(-timeout)
            let tabsToClose = container.tabs.filter { tab in
                guard let lastAccessed = tab.lastAccessedAt else { return false }
                return lastAccessed < cutoffDate
                    && tab.id != activeTab?.id
                    && !tab.isPlayingMedia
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

    private func runPeriodicCleanup() {
        let signpost = PerformanceSignposts.signposter.beginInterval("PeriodicCleanup")
        defer { PerformanceSignposts.signposter.endInterval("PeriodicCleanup", signpost) }
        let allContainers = cachedContainers ?? fetchContainers()
        cleanupOldTabs(containers: allContainers)
        removeOldTabs(containers: allContainers)
        autoClearContainerTabs(containers: allContainers)
        enforceLiveWebViewBudget(containers: allContainers)

        // Non-destructively trim BFCache on heavy live tabs (including long-lived active SPAs)
        // so swapped-out processes and historical DOMs don't accumulate across sessions.
        let activeID = activeTab?.id
        for container in allContainers {
            for tab in container.tabs where tab.isWebViewReady {
                tab.browserPage?.trimMemoryIfHeavy(isActive: tab.id == activeID)
            }
        }

        if let sustainedPressure = Self.currentSystemMemoryPressureLevel() {
            handleMemoryPressure(level: sustainedPressure, containers: allContainers)
        }

        let evictedRunaway = evictRunawayIdleWebViewIfNeeded(containers: allContainers)
        let evictedForBudget = enforceBackgroundMemoryBudget(containers: allContainers)
        if evictedRunaway || evictedForBudget > 0 {
            BrowserEngine.shared.clearWebProcessCaches()
        }
    }

    /// Proactively evicts at most one runaway idle background tab (>= threshold, idle >= minIdleSeconds)
    /// using zero-IPC kernel `proc_pid_rusage` so a single leaking WebContent process never drags the app into swap.
    @discardableResult
    func evictRunawayIdleWebViewIfNeeded(
        now: Date = Date(),
        minIdleSeconds: TimeInterval = 5 * 60,
        thresholdBytes: UInt64 = TabManager.runawayTabFootprintBytes,
        containers: [TabContainer]? = nil,
        footprintProvider: ((Tab) -> UInt64?)? = nil
    ) -> Bool {
        let configuredTimeout = SettingsStore.shared.tabAliveTimeout
        let isNeverTimeout = configuredTimeout >= 365 * 24 * 60 * 60
        let effectiveThreshold = isNeverTimeout ? thresholdBytes.multipliedReportingOverflow(by: 2).partialValue : thresholdBytes
        let pinnedThreshold = effectiveThreshold + (effectiveThreshold / 2)
        let pinnedMinIdle = max(minIdleSeconds, 15 * 60)
        let allContainers = containers ?? cachedContainers ?? fetchContainers()
        let measureFootprint = footprintProvider ?? { $0.browserPage?.webContentFootprintBytes }

        var heaviestNormal: (tab: Tab, footprint: UInt64, idle: TimeInterval)?
        var heaviestPinned: (tab: Tab, footprint: UInt64, idle: TimeInterval)?
        for container in allContainers {
            for tab in container.tabs where tab.isWebViewReady {
                if tab.id == activeTab?.id || tab.isPlayingMedia { continue }
                if AgentActivityTracker.shared.isTabProtectedFromEviction(tab.id, now: now) { continue }
                let idle = max(0, now.timeIntervalSince(tab.lastAccessedAt ?? .distantPast))
                guard let footprint = measureFootprint(tab) else { continue }
                if tab.type == .normal {
                    guard idle >= minIdleSeconds, footprint >= effectiveThreshold else { continue }
                    if let current = heaviestNormal {
                        if footprint > current.footprint || (footprint == current.footprint && idle > current.idle) {
                            heaviestNormal = (tab, footprint, idle)
                        }
                    } else {
                        heaviestNormal = (tab, footprint, idle)
                    }
                } else {
                    guard idle >= pinnedMinIdle, footprint >= pinnedThreshold else { continue }
                    if let current = heaviestPinned {
                        if footprint > current.footprint || (footprint == current.footprint && idle > current.idle) {
                            heaviestPinned = (tab, footprint, idle)
                        }
                    } else {
                        heaviestPinned = (tab, footprint, idle)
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

    /// Enforces a RAM-scaled aggregate physical footprint budget across all live background WebContent
    /// processes (Chromium Memory Saver / Firefox TabUnloader pattern) via zero-IPC `proc_pid_rusage`.
    /// Deduplicates shared PIDs, protects the active tab's process, and falls back to aged pinned/fav
    /// tabs only when normal candidates are insufficient to stay within budget.
    @discardableResult
    func enforceBackgroundMemoryBudget(
        now: Date = Date(),
        minIdleSeconds: TimeInterval = 3 * 60,
        pinnedMinIdleSeconds: TimeInterval = 15 * 60,
        budgetBytes: UInt64 = TabManager.backgroundMemoryBudgetBytes,
        maxEvictions: Int = 2,
        containers: [TabContainer]? = nil,
        footprintProvider: ((Tab) -> UInt64?)? = nil,
        pidProvider: ((Tab) -> pid_t?)? = nil
    ) -> Int {
        guard maxEvictions > 0 else { return 0 }
        let configuredTimeout = SettingsStore.shared.tabAliveTimeout
        let isNeverTimeout = configuredTimeout >= 365 * 24 * 60 * 60
        let effectiveBudget = isNeverTimeout ? budgetBytes.multipliedReportingOverflow(by: 2).partialValue : budgetBytes
        let allContainers = containers ?? cachedContainers ?? fetchContainers()
        let measureFootprint = footprintProvider ?? { $0.browserPage?.webContentFootprintBytes }
        let measurePID = pidProvider ?? { $0.browserPage?.webContentProcessID }
        let activePID: pid_t? = activeTab.flatMap(measurePID).flatMap { $0 > 0 ? $0 : nil }

        var footprintByProcess: [ProcessIdentity: UInt64] = [:]
        var liveTabsPerProcess: [ProcessIdentity: Int] = [:]
        var evictableNormals: [(tab: Tab, process: ProcessIdentity, footprint: UInt64, idle: TimeInterval)] = []
        var evictablePinnedFavs: [(tab: Tab, process: ProcessIdentity, footprint: UInt64, idle: TimeInterval)] = []

        for container in allContainers {
            for tab in container.tabs where tab.isWebViewReady {
                if tab.id == activeTab?.id { continue }
                let pid = measurePID(tab)
                // Skip tabs sharing the active tab's WebContent process — evicting them frees 0 bytes.
                if let activePID, let pid, pid == activePID { continue }

                let process = Self.processIdentity(for: tab, pid: pid)
                let footprint = measureFootprint(tab) ?? 0
                if footprint > (footprintByProcess[process] ?? 0) {
                    footprintByProcess[process] = footprint
                }
                liveTabsPerProcess[process, default: 0] += 1

                guard !tab.isPlayingMedia,
                      !AgentActivityTracker.shared.isTabProtectedFromEviction(tab.id, now: now)
                else {
                    continue
                }
                let idle = max(0, now.timeIntervalSince(tab.lastAccessedAt ?? .distantPast))
                guard footprint > 0 else { continue }
                if tab.type == .normal {
                    guard idle >= minIdleSeconds else { continue }
                    evictableNormals.append((tab, process, footprint, idle))
                } else {
                    guard idle >= pinnedMinIdleSeconds else { continue }
                    evictablePinnedFavs.append((tab, process, footprint, idle))
                }
            }
        }

        var totalBackgroundBytes = footprintByProcess.values.reduce(UInt64(0), &+)
        guard totalBackgroundBytes > effectiveBudget,
              (!evictableNormals.isEmpty || !evictablePinnedFavs.isEmpty)
        else {
            return 0
        }

        let rankHeaviestOldest: (
            (tab: Tab, process: ProcessIdentity, footprint: UInt64, idle: TimeInterval),
            (tab: Tab, process: ProcessIdentity, footprint: UInt64, idle: TimeInterval)
        ) -> Bool = { lhs, rhs in
            lhs.footprint != rhs.footprint ? lhs.footprint > rhs.footprint : lhs.idle > rhs.idle
        }
        evictableNormals.sort(by: rankHeaviestOldest)
        evictablePinnedFavs.sort(by: rankHeaviestOldest)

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
        // Clear BFCache across every live tab (active + surviving background) to release hidden DOMs
        // and swapped-out PSON processes without reloading any tab.
        for container in allContainers {
            for tab in container.tabs where tab.isWebViewReady {
                tab.browserPage?.clearBackForwardCache()
            }
        }
        LocalFavIconCache.clearMemoryCaches()
        FaviconService.shared.clearMemoryCaches()
        AdBlockEngine.shared.clearAdvancedScriptCache()
        URLCache.shared.removeAllCachedResponses()

        guard aggressive else { return }
        // Drop stale serialized WebKit interactionState blobs on long-unloaded tabs so UI-process
        // memory stays bounded across multi-day sessions.
        for container in allContainers {
            for tab in container.tabs where !tab.isWebViewReady && tab.id != activeTab?.id && tab.savedInteractionState != nil {
                let idle = now.timeIntervalSince(tab.lastAccessedAt ?? .distantPast)
                if idle >= 2 * 60 * 60 {
                    tab.savedInteractionState = nil
                }
            }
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
        var liveProtectedAgentTabs: [Tab] = []
        for container in allContainers {
            for tab in container.tabs where tab.isWebViewReady {
                if tab.id == activeTab?.id || tab.isPlayingMedia { continue }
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

    /// Incrementally evicts the heaviest runaway or oldest idle background tabs under OS memory
    /// pressure instead of panic-killing nearly all open tabs.
    func handleMemoryPressure(
        level: MemoryPressureLevel,
        now: Date = Date(),
        containers: [TabContainer]? = nil,
        footprintProvider: ((Tab) -> UInt64?)? = nil,
        pidProvider: ((Tab) -> pid_t?)? = nil
    ) {
        let allContainers = containers ?? cachedContainers ?? fetchContainers()
        let measureFootprint = footprintProvider ?? { $0.browserPage?.webContentFootprintBytes }
        let measurePID = pidProvider ?? { $0.browserPage?.webContentProcessID }
        let activePID: pid_t? = activeTab.flatMap(measurePID).flatMap { $0 > 0 ? $0 : nil }

        enforceAgentWebViewCap(in: allContainers, now: now)

        var footprintByProcess: [ProcessIdentity: UInt64] = [:]
        var liveTabsPerProcess: [ProcessIdentity: Int] = [:]
        var normalCandidates: [(tab: Tab, process: ProcessIdentity, idle: TimeInterval, footprint: UInt64)] = []
        var pinnedFavCandidates: [(tab: Tab, process: ProcessIdentity, idle: TimeInterval, footprint: UInt64)] = []
        for container in allContainers {
            for tab in container.tabs where tab.isWebViewReady {
                if tab.id == activeTab?.id || tab.isPlayingMedia { continue }
                let pid = measurePID(tab)
                if let activePID, let pid, pid == activePID { continue }
                let process = Self.processIdentity(for: tab, pid: pid)
                let footprint = measureFootprint(tab) ?? 0
                if footprint > (footprintByProcess[process] ?? 0) {
                    footprintByProcess[process] = footprint
                }
                liveTabsPerProcess[process, default: 0] += 1
                if AgentActivityTracker.shared.isTabProtectedFromEviction(tab.id, now: now) { continue }
                let idle = max(0, now.timeIntervalSince(tab.lastAccessedAt ?? .distantPast))
                if tab.type == .normal {
                    normalCandidates.append((tab, process, idle, footprint))
                } else {
                    pinnedFavCandidates.append((tab, process, idle, footprint))
                }
            }
        }

        let runawayThreshold = Self.runawayTabFootprintBytes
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

            // 1) Target at most 1 runaway heavy idle tab (>= threshold, idle >= 2m);
            //    leave lightweight suspended tabs intact when within aggregate budget.
            let runaway = normalCandidates
                .filter { $0.footprint >= runawayThreshold && $0.idle >= 120 }
                .sorted { lhs, rhs in
                    lhs.footprint != rhs.footprint ? lhs.footprint > rhs.footprint : lhs.idle > rhs.idle
                }
            if let heaviest = runaway.first {
                heaviest.tab.destroyWebView(preserveInteractionState: true)
                return
            }
            // 2) Aggregate background memory budget: if several moderate background tabs push total
            //    background RAM above budget, evict up to 2 heaviest idle tabs immediately (normal
            //    first, then aged pinned/fav >= 15m).
            let budget = Self.backgroundMemoryBudgetBytes
            if totalBackgroundBytes > budget {
                var remainingBytes = totalBackgroundBytes
                let heavyNormals = normalCandidates
                    .filter { $0.idle >= 90 && $0.footprint > 0 }
                    .sorted { lhs, rhs in
                        lhs.footprint != rhs.footprint ? lhs.footprint > rhs.footprint : lhs.idle > rhs.idle
                    }
                let heavyPinned = pinnedFavCandidates
                    .filter { $0.idle >= 15 * 60 && $0.footprint > 0 }
                    .sorted { lhs, rhs in
                        lhs.footprint != rhs.footprint ? lhs.footprint > rhs.footprint : lhs.idle > rhs.idle
                    }
                var evicted = 0
                for item in heavyNormals + heavyPinned where evicted < 2 && remainingBytes > budget {
                    item.tab.destroyWebView(preserveInteractionState: true)
                    let remainingInProcess = (liveTabsPerProcess[item.process] ?? 1) - 1
                    liveTabsPerProcess[item.process] = remainingInProcess
                    if remainingInProcess <= 0, let processBytes = footprintByProcess[item.process] {
                        remainingBytes = remainingBytes > processBytes ? (remainingBytes - processBytes) : 0
                    }
                    evicted += 1
                }
                if evicted > 0 {
                    return
                }
            }
            let maxBackground = max(1, Self.defaultMaxLiveWebViews - 1)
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

            // Incrementally evict at most 3 tabs per critical pulse (heaviest runaway tabs first,
            // then oldest idle tabs), preserving a floor of lightweight suspended tabs.
            let maxEvictionsPerPulse = 3
            var evicted = 0

            let sortedNormals = normalCandidates.sorted { lhs, rhs in
                let lhsRunaway = lhs.footprint >= runawayThreshold
                let rhsRunaway = rhs.footprint >= runawayThreshold
                if lhsRunaway != rhsRunaway { return lhsRunaway }
                if lhsRunaway && rhsRunaway && lhs.footprint != rhs.footprint {
                    return lhs.footprint > rhs.footprint
                }
                return lhs.idle > rhs.idle
            }

            let minSurvivingNormalBackground = 4
            var remainingNormals = normalCandidates.count
            for candidate in sortedNormals where evicted < maxEvictionsPerPulse {
                let isRunaway = candidate.footprint >= runawayThreshold
                guard isRunaway || remainingNormals > minSurvivingNormalBackground else { break }
                guard isRunaway || candidate.idle >= 15 else { continue }
                candidate.tab.destroyWebView(preserveInteractionState: true)
                evicted += 1
                remainingNormals -= 1
            }

            if evicted == 0 {
                let sortedPinned = pinnedFavCandidates.sorted { lhs, rhs in
                    let lhsRunaway = lhs.footprint >= runawayThreshold
                    let rhsRunaway = rhs.footprint >= runawayThreshold
                    if lhsRunaway != rhsRunaway { return lhsRunaway }
                    if lhsRunaway && rhsRunaway && lhs.footprint != rhs.footprint {
                        return lhs.footprint > rhs.footprint
                    }
                    return lhs.idle > rhs.idle
                }
                let minSurvivingPinned = 4
                var remainingPinned = pinnedFavCandidates.count
                for candidate in sortedPinned where evicted < 2 {
                    let isRunaway = candidate.footprint >= runawayThreshold
                    guard isRunaway || remainingPinned > minSurvivingPinned else { break }
                    guard isRunaway || candidate.idle >= 60 else { continue }
                    candidate.tab.destroyWebView(preserveInteractionState: true)
                    evicted += 1
                    remainingPinned -= 1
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
                self.handleMemoryPressure(level: .critical, containers: allContainers)
            } else if event.contains(.warning) {
                self.handleMemoryPressure(level: .warning, containers: allContainers)
            }
        }
        source.resume()
        memoryPressureSource = source
    }

    deinit {
        cleanupTimer?.invalidate()
        memoryPressureSource?.cancel()
    }

    /// Activate a tab by its persistent id. If the tab is in a
    /// different container, also activate that container.
    func activateTab(id: UUID) {
        let allContainers = fetchContainers()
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
            .sorted(by: { $0.order > $1.order })

        let pinnedTabs = container.tabs
            .filter { $0.type == .pinned }
            .sorted(by: { $0.order > $1.order })

        let normalTabs = container.tabs
            .filter { $0.type == .normal }
            .sorted(by: { $0.order > $1.order })

        // Combine all tabs in the same order as the sidebar
        let allTabs = favoriteTabs + pinnedTabs + normalTabs

        // Handle special case: Command+9 selects the last tab
        let targetIndex = (index == 9) ? allTabs.count - 1 : index - 1

        // Validate index is within bounds
        guard targetIndex >= 0, targetIndex < allTabs.count else { return }

        let targetTab = allTabs[targetIndex]
        activateTab(targetTab)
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

    func refreshUserscripts(for spaceID: UUID) {
        guard let container = fetchContainer(id: spaceID) else { return }
        for tab in container.tabs where tab.isWebViewReady {
            tab.browserPage?.refreshUserscripts()
        }
    }

    func triggerUserscriptMenuCommand(spaceID: UUID, tabID: UUID, scriptID: UUID, commandID: String) {
        guard let container = fetchContainer(id: spaceID),
              let tab = container.tabs.first(where: { $0.id == tabID })
        else { return }
        tab.browserPage?.triggerUserscriptMenuCommand(scriptID: scriptID, commandID: commandID)
    }

    func refreshAllPrivacySettings(reloadTabs: Bool = false) {
        guard let allContainers = try? modelContext.fetch(FetchDescriptor<TabContainer>()) else { return }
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
