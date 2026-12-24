import AppKit
import Foundation

@MainActor
final class AgentBrowserHostRegistry {
    static let shared = AgentBrowserHostRegistry()

    private(set) weak var tabManager: TabManager?
    private(set) weak var historyManager: HistoryManager?
    private(set) weak var downloadManager: DownloadManager?
    private var waiters: [UUID: CheckedContinuation<TabManager, Error>] = [:]

    private init() {}

    func register(
        tabManager: TabManager,
        historyManager: HistoryManager,
        downloadManager: DownloadManager
    ) {
        self.tabManager = tabManager
        self.historyManager = historyManager
        self.downloadManager = downloadManager

        let pending = Array(waiters.values)
        waiters.removeAll()
        for waiter in pending {
            waiter.resume(returning: tabManager)
        }
    }

    func requireTabManager(timeoutMs: Int = 5000) async throws -> TabManager {
        if let tabManager {
            return tabManager
        }
        let waiterID = UUID()
        return try await withCheckedThrowingContinuation { continuation in
            waiters[waiterID] = continuation
            let delay = DispatchTimeInterval.milliseconds(max(100, timeoutMs))
            DispatchQueue.main.asyncAfter(deadline: .now() + delay) { [weak self] in
                guard let self, let waiter = self.waiters.removeValue(forKey: waiterID) else {
                    return
                }
                if let tabManager = self.tabManager {
                    waiter.resume(returning: tabManager)
                } else {
                    waiter.resume(throwing: AgentError(
                        code: .hostUnavailable,
                        message: "Lino browser window is not ready yet."
                    ))
                }
            }
        }
    }
}

@MainActor
final class AgentBrowserCoordinator {
    static let shared = AgentBrowserCoordinator()

    private init() {}

    func disconnectSession(_ sessionID: String) {
        AgentSessionStore.shared.disconnectSession(sessionID)
    }

    static func resolveDefaultSpaceID(
        mode: AgentDefaultSpaceMode,
        availableIDs: [UUID],
        activeSpaceID: UUID?
    ) -> UUID? {
        AgentSessionStore.resolveDefaultSpaceID(mode: mode, availableIDs: availableIDs, activeSpaceID: activeSpaceID)
    }

    static func resolveInitialLiteMode(params: [String: Any], focus: Bool) -> Bool {
        if focus { return false }
        if (params["full"] as? Bool) == true { return false }
        if let explicitLite = params["lite"] as? Bool { return explicitLite }
        return false
    }

    func handleRPC(
        method: String,
        params: [String: Any],
        enforceClientVersion: Bool = false
    ) async -> [String: Any] {
        if enforceClientVersion {
            let clientProtocol = (params["protocol_version"] as? Int) ?? 0
            if clientProtocol < AgentCLIContract.protocolVersion {
                return AgentError.cliOutdated().toPayload()
            }
        }

        if method == "health" {
            return [
                "ok": true,
                "status": "ready",
                "version": "3.2",
                "cli_version": AgentCLIContract.cliVersion,
                "protocol_version": AgentCLIContract.protocolVersion
            ]
        }

        let store = AgentSessionStore.shared
        let rawSessionID = (params["session_id"] as? String)?.trimmingCharacters(in: .whitespacesAndNewlines)
        let resolvedSessionID = (rawSessionID?.isEmpty == false) ? rawSessionID! : "default"
        let clientName = (params["client"] as? String) ?? "agent"
        let session = store.getOrCreateSession(id: resolvedSessionID, clientName: clientName)
        session.lastActivityAt = Date()

        do {
            let result = try await dispatch(method: method, params: params, session: session)
            session.lastActivityAt = Date()
            store.pruneStaleStateIfNeeded()
            store.syncActivityTracker()
            var response: [String: Any] = ["ok": true, "session_id": session.id]
            for (key, value) in result {
                response[key] = value
            }
            return response
        } catch let agentError as AgentError {
            session.lastActivityAt = Date()
            store.pruneStaleStateIfNeeded()
            store.syncActivityTracker()
            var payload = agentError.toPayload()
            payload["session_id"] = session.id
            return payload
        } catch {
            session.lastActivityAt = Date()
            store.pruneStaleStateIfNeeded()
            store.syncActivityTracker()
            return AgentError(code: .executionFailed, message: error.localizedDescription).toPayload()
        }
    }

    // MARK: - Thin RPC Router

    private func dispatch(
        method: String,
        params: [String: Any],
        session: AgentSessionState
    ) async throws -> [String: Any] {
        let tabManager = try await AgentBrowserHostRegistry.shared.requireTabManager()
        let store = AgentSessionStore.shared
        let obs = AgentObservationService.shared
        let act = AgentActionService.shared
        let takeover = (params["takeover"] as? Bool) ?? false

        switch method {
        // Space management
        case "space.list":
            let spaces = store.listSpaces(tabManager: tabManager)
            return [
                "spaces": spaces.map { store.spaceDict($0) },
                "bound_space_id": session.spaceID?.uuidString ?? "",
                "default_space_mode": SettingsStore.shared.agentDefaultSpaceMode.rawStorageValue,
                "text": store.formatSpacesText(spaces, boundID: session.spaceID)
            ]

        case "space.bind":
            guard let query = (params["space"] as? String) ?? (params["space_id"] as? String) ?? (params["name"] as? String),
                  !query.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
            else {
                throw AgentError(code: .invalidParams, message: "Missing 'space' parameter.")
            }
            let container = try store.findContainer(matching: query, in: tabManager)
            session.spaceID = container.id
            // Keep own tab if already in this Space; never silently hijack another agent's tab
            if let currentTab = session.activeTabID.flatMap({ store.findTab(id: $0, in: container) }) {
                session.activeTabID = currentTab.id
            } else {
                session.activeTabID = container.tabs.first(where: { store.ownerSession(for: $0.id)?.id == session.id })?.id
            }
            return [
                "space": store.spaceDict(store.summarize(container, activeID: tabManager.activeContainer?.id)),
                "text": "Bound to Space \(container.emoji) \(container.name)"
            ]

        case "space.create":
            let name = (params["name"] as? String)?.trimmingCharacters(in: .whitespacesAndNewlines)
            let resolvedName = (name?.isEmpty == false) ? name! : "Agent Space"
            let emoji = (params["emoji"] as? String) ?? "🤖"
            let isEphemeral = (params["ephemeral"] as? Bool) ?? true
            let previousContainer = tabManager.activeContainer
            let previousTab = tabManager.activeTab
            let created = tabManager.createContainer(name: resolvedName, emoji: emoji, isEphemeral: isEphemeral)
            if let previousContainer {
                tabManager.activateContainer(previousContainer, activateLastAccessedTab: false)
                if let previousTab {
                    tabManager.activateTab(previousTab)
                }
            }
            session.spaceID = created.id
            session.activeTabID = nil
            if isEphemeral {
                store.recordCreatedEphemeralSpace(created.id, for: session.id)
            }
            return [
                "space": store.spaceDict(store.summarize(created, activeID: tabManager.activeContainer?.id)),
                "text": "Created and bound Space \(created.emoji) \(created.name) (ephemeral=\(isEphemeral))"
            ]

        case "space.close":
            let container = try store.resolveSpace(for: session, explicitSpace: params["space"] as? String, tabManager: tabManager)
            guard container.isEphemeral else {
                throw AgentError(
                    code: .invalidParams,
                    message: "Refusing to close persistent Space '\(container.name)'. Only ephemeral Agent Spaces can be closed."
                )
            }
            for tab in container.tabs {
                store.releaseTabLease(tab.id)
                AgentDialogBroker.shared.cancelPending(for: tab.id)
                AgentActivityTracker.shared.handleTabWebViewDestroyed(tabID: tab.id)
                session.removeTabState(tab.id)
            }
            if session.spaceID == container.id {
                session.spaceID = nil
            }
            let closedName = "\(container.emoji) \(container.name)"
            tabManager.deleteContainer(container)
            return ["text": "Closed ephemeral Space \(closedName)"]

        // Tab management
        case "tab.list":
            let container = try store.resolveSpace(for: session, explicitSpace: params["space"] as? String, tabManager: tabManager)
            let sortedTabs = container.tabs.sorted(by: { $0.order < $1.order })
            let lines = sortedTabs.map { tab -> String in
                let t = store.summarizeTab(tab, activeTabID: session.activeTabID)
                let mark = t.isActive ? "*" : " "
                let lite = t.isLite ? " [lite]" : ""
                let ownerNote: String = {
                    guard let owner = store.ownerSession(for: tab.id) else { return "" }
                    return owner.id == session.id ? " [yours]" : " [leased:\(owner.displayLabel)]"
                }()
                return "\(mark)\(t.shortID)\(lite)\(ownerNote) | \(t.title) | \(t.url)"
            }
            let tabDicts = sortedTabs.map { tab in
                store.tabDict(store.summarizeTab(tab, activeTabID: session.activeTabID), owner: store.ownerSession(for: tab.id))
            }
            return [
                "space_id": container.id.uuidString,
                "tabs": tabDicts,
                "text": lines.isEmpty ? "(no tabs in space \(container.name))" : lines.joined(separator: "\n")
            ]

        case "tab.open":
            let container = try store.resolveSpace(for: session, explicitSpace: params["space"] as? String, tabManager: tabManager)
            let urlStr = (params["url"] as? String) ?? "about:blank"
            guard let url = AgentActionService.normalizeURL(urlStr) else {
                throw AgentError(code: .invalidParams, message: "Invalid URL: \(urlStr)")
            }
            let focus = (params["focus"] as? Bool) ?? false
            let lite = Self.resolveInitialLiteMode(params: params, focus: focus)
            let tab = tabManager.openTabInContainer(
                container,
                url: url,
                historyManager: AgentBrowserHostRegistry.shared.historyManager,
                downloadManager: AgentBrowserHostRegistry.shared.downloadManager,
                focusAfterOpening: focus,
                loadSilently: true,
                isAgentControlled: true,
                initialLiteMode: lite
            )
            store.claimTab(tab.id, for: session)
            session.setActiveFrame("main", for: tab.id)
            return try await store.tabQueue.withLock(for: tab.id) {
                AgentActivityTracker.shared.beginOperation(for: tab.id, status: "Navigating…", agentLabel: session.displayLabel)
                defer { AgentActivityTracker.shared.endOperation(for: tab.id) }
                tabManager.enforceLiveWebViewBudget()

                if let page = tab.browserPage {
                    page.ensureAgentRuntimeInstalled()
                    if !focus {
                        page.ensureOffscreenViewportIfNeeded()
                    }
                    if urlStr != "about:blank" {
                        let timeoutMs = (params["timeout_ms"] as? Int) ?? 15_000
                        let until = (params["until"] as? String) ?? "ready"
                        try await act.waitForPageReadiness(page: page, until: until, timeoutMs: timeoutMs)
                    }
                }
                let observeMode = (params["observe"] as? String) ?? "snapshot"
                return try await act.buildObserveAfterNav(tab: tab, session: session, tabManager: tabManager, mode: observeMode, params: params)
            }

        case "tab.close":
            let container = try store.resolveSpace(for: session, explicitSpace: params["space"] as? String, tabManager: tabManager)
            let tab = try store.resolveTab(
                for: session,
                container: container,
                explicitTabID: params["tab_id"] as? String,
                tabManager: tabManager,
                takeover: takeover
            )
            session.removeTabState(tab.id)
            store.releaseTabLease(tab.id)
            AgentDialogBroker.shared.cancelPending(for: tab.id)
            AgentActivityTracker.shared.handleTabWebViewDestroyed(tabID: tab.id)
            tabManager.closeTab(tab: tab)
            return ["text": "Closed tab \(store.shortID(for: tab.id))"]

        case "tab.switch":
            let container = try store.resolveSpace(for: session, explicitSpace: params["space"] as? String, tabManager: tabManager)
            let tab = try store.resolveTab(
                for: session,
                container: container,
                explicitTabID: params["tab_id"] as? String,
                tabManager: tabManager,
                takeover: takeover
            )
            store.claimTab(tab.id, for: session)
            AgentActivityTracker.shared.markTabActive(tab.id)
            return ["text": "Switched agent tab to \(store.shortID(for: tab.id)) (\(tab.url.absoluteString))"]

        case "tab.focus":
            let container = try store.resolveSpace(for: session, explicitSpace: params["space"] as? String, tabManager: tabManager)
            let tab = try store.resolveTab(
                for: session,
                container: container,
                explicitTabID: params["tab_id"] as? String,
                tabManager: tabManager,
                takeover: takeover
            )
            let wasLite = tab.isAgentLiteMode
            tabManager.activateContainer(container, activateLastAccessedTab: false)
            tabManager.activateTab(tab)
            if wasLite && tab.isAgentLiteMode {
                await obs.upgradeTabToFullModeIfNeeded(tab: tab, waitForReload: false)
            }
            store.claimTab(tab.id, for: session)
            return ["text": "Focused tab \(store.shortID(for: tab.id)) in Lino window"]

        case "tab.lite":
            let container = try store.resolveSpace(for: session, explicitSpace: params["space"] as? String, tabManager: tabManager)
            let tab = try store.resolveTab(
                for: session,
                container: container,
                explicitTabID: params["tab_id"] as? String,
                tabManager: tabManager,
                takeover: takeover
            )
            let enabled = (params["enabled"] as? Bool) ?? true
            tab.isAgentLiteMode = enabled
            if let page = store.ensurePageReady(for: tab, tabManager: tabManager) {
                await page.setLiteResourceBlocking(enabled)
            }
            return ["text": "Tab \(store.shortID(for: tab.id)) lite mode = \(enabled)"]

        case "tab.handoff":
            return try await act.handleHandoff(session: session, params: params, tabManager: tabManager)

        case "tab.viewport":
            let container = try store.resolveSpace(for: session, explicitSpace: params["space"] as? String, tabManager: tabManager)
            let tab = try store.resolveTab(
                for: session,
                container: container,
                explicitTabID: params["tab_id"] as? String,
                tabManager: tabManager,
                takeover: takeover
            )
            let preset = (params["preset"] as? String)?.lowercased()
            let (w, h): (CGFloat, CGFloat) = {
                switch preset {
                case "mobile", "iphone": return (390, 844)
                case "tablet", "ipad": return (768, 1024)
                case "desktop": return (1280, 800)
                default:
                    let pw = (params["width"] as? Int) ?? 1280
                    let ph = (params["height"] as? Int) ?? 800
                    return (CGFloat(pw), CGFloat(ph))
                }
            }()
            guard let page = store.ensurePageReady(for: tab, tabManager: tabManager) else {
                throw AgentError(code: .executionFailed, message: "Page unavailable.")
            }
            let resized = page.setAgentViewportSize(CGSize(width: w, height: h))
            if !resized {
                return [
                    "resized": false,
                    "text": "Tab \(store.shortID(for: tab.id)) is currently attached to a live Lino window; viewport follows window size. Open a background tab to emulate \(Int(w))x\(Int(h))."
                ]
            }
            return [
                "resized": true,
                "width": Int(w),
                "height": Int(h),
                "text": "Set offscreen viewport of tab \(store.shortID(for: tab.id)) to \(Int(w))x\(Int(h))"
            ]

        // Navigation
        case "nav.goto":
            return try await act.handleNav(action: "goto", session: session, params: params, tabManager: tabManager)
        case "nav.back":
            return try await act.handleNav(action: "back", session: session, params: params, tabManager: tabManager)
        case "nav.forward":
            return try await act.handleNav(action: "forward", session: session, params: params, tabManager: tabManager)
        case "nav.reload":
            return try await act.handleNav(action: "reload", session: session, params: params, tabManager: tabManager)
        case "nav.wait":
            return try await act.handleNav(action: "wait", session: session, params: params, tabManager: tabManager)

        // Observation & Inspection
        case "snapshot.capture":
            return try await obs.handleSnapshot(session: session, params: params, tabManager: tabManager, diff: false)
        case "snapshot.diff":
            return try await obs.handleSnapshot(session: session, params: params, tabManager: tabManager, diff: true)
        case "inspect.read":
            return try await obs.handleRead(session: session, params: params, tabManager: tabManager)
        case "inspect.get":
            return try await obs.handleGet(session: session, params: params, tabManager: tabManager)
        case "inspect.screenshot":
            return try await obs.handleScreenshot(session: session, params: params, tabManager: tabManager)
        case "inspect.find":
            return try await obs.handleFind(session: session, params: params, tabManager: tabManager)
        case "inspect.logs":
            return try await obs.handleLogs(session: session, params: params, tabManager: tabManager)
        case "inspect.downloads":
            return try obs.handleDownloads(params: params)
        case "frame.list":
            return try await obs.handleFrameList(session: session, params: params, tabManager: tabManager)
        case "frame.use":
            return try await act.handleFrameUse(session: session, params: params, tabManager: tabManager)
        case "dialog.handle":
            return try await act.handleDialog(session: session, params: params, tabManager: tabManager)

        // Actions & Eval
        case "act.run":
            return try await act.handleAct(session: session, params: params, tabManager: tabManager)
        case "eval":
            return try await act.handleEval(session: session, params: params, tabManager: tabManager)

        // Session info & cleanup
        case "session.info":
            let owned = store.ownedTabIDs(for: session.id).map { store.shortID(for: $0) }
            let spaceName = session.spaceID.flatMap { id in tabManager.fetchContainers().first(where: { $0.id == id })?.name } ?? "(unbound)"
            return [
                "client": session.displayLabel,
                "space_id": session.spaceID?.uuidString ?? "",
                "owned_tabs": owned,
                "text": "session=\(session.id) | client=\(session.displayLabel) | space=\(spaceName) | tabs=\(owned.isEmpty ? "none" : owned.joined(separator: ","))"
            ]

        case "session.disconnect", "session.close":
            store.disconnectSession(session.id)
            return ["text": "Closed session \(session.id) and released tab leases"]

        default:
            if method.hasPrefix("observe.") || method == "act.batch" {
                throw AgentError.cliOutdated()
            }
            throw AgentError(code: .invalidParams, message: "Unknown method: \(method)")
        }
    }
}
