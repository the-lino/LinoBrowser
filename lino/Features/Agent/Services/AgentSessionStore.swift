import Foundation

/// Per-tab async FIFO mutex: operations targeting different tabs run in parallel,
/// while concurrent calls targeting the same tab execute strictly in FIFO order.
@MainActor
final class AgentTabSerialQueue {
    private var busyTabs: Set<UUID> = []
    private var waiters: [UUID: [CheckedContinuation<Void, Never>]] = [:]

    func withLock<T>(for tabID: UUID, operation: () async throws -> T) async rethrows -> T {
        await acquire(tabID)
        defer { release(tabID) }
        return try await operation()
    }

    private func acquire(_ tabID: UUID) async {
        if !busyTabs.contains(tabID) {
            busyTabs.insert(tabID)
            return
        }
        await withCheckedContinuation { continuation in
            waiters[tabID, default: []].append(continuation)
        }
    }

    private func release(_ tabID: UUID) {
        if var queue = waiters[tabID], !queue.isEmpty {
            let next = queue.removeFirst()
            if queue.isEmpty {
                waiters.removeValue(forKey: tabID)
            } else {
                waiters[tabID] = queue
            }
            next.resume()
        } else {
            busyTabs.remove(tabID)
        }
    }
}

final class AgentSessionState {
    let id: String
    var clientName: String
    var spaceID: UUID?
    var activeTabID: UUID?
    var activeFrameByTab: [UUID: String] = [:]
    var snapshots: [String: AgentPageSnapshot] = [:]
    var lastActivityAt: Date = Date()

    init(id: String, clientName: String = "agent") {
        self.id = id
        self.clientName = clientName
    }

    var displayLabel: String {
        AgentSessionStore.formatClientDisplayName(clientName)
    }

    func activeFrameID(for tabID: UUID) -> String {
        activeFrameByTab[tabID] ?? "main"
    }

    func setActiveFrame(_ frameID: String?, for tabID: UUID) {
        let normalized = frameID?.trimmingCharacters(in: .whitespacesAndNewlines)
        if let normalized, !normalized.isEmpty, normalized != "main" {
            activeFrameByTab[tabID] = normalized
        } else {
            activeFrameByTab.removeValue(forKey: tabID)
        }
    }

    func snapshotKey(tabID: UUID, frameID: String) -> String {
        "\(tabID.uuidString)::\(frameID)"
    }

    func snapshot(for tabID: UUID, frameID: String) -> AgentPageSnapshot? {
        snapshots[snapshotKey(tabID: tabID, frameID: frameID)]
    }

    func storeSnapshot(_ snapshot: AgentPageSnapshot, for tabID: UUID, frameID: String) {
        snapshots[snapshotKey(tabID: tabID, frameID: frameID)] = snapshot
    }

    func removeTabState(_ tabID: UUID) {
        let prefix = "\(tabID.uuidString)::"
        snapshots = snapshots.filter { !$0.key.hasPrefix(prefix) }
        activeFrameByTab.removeValue(forKey: tabID)
        if activeTabID == tabID {
            activeTabID = nil
        }
    }
}

@MainActor
final class AgentSessionStore {
    static let shared = AgentSessionStore()

    static let sessionIdleTTL: TimeInterval = 30 * 60
    let tabQueue = AgentTabSerialQueue()

    private var sessions: [String: AgentSessionState] = [:]
    private var tabOwnerByTabID: [UUID: String] = [:]
    private var ephemeralSpacesBySession: [String: Set<UUID>] = [:]
    private var lastPruneAt: Date = .distantPast
    private var recentPopupsByOpener: [UUID: [UUID]] = [:]

    private init() {
        AgentActivityTracker.shared.registerDisconnectHandler { [weak self] sessionID in
            self?.disconnectSession(sessionID)
        }
    }

    nonisolated static func formatClientDisplayName(_ raw: String) -> String {
        let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        let lower = trimmed.lowercased()
        if lower.isEmpty || lower == "agent" || lower == "mcp" { return "Agent" }
        if lower.contains("claude") { return "Claude" }
        if lower.contains("cursor") { return "Cursor" }
        if lower.contains("codex") { return "Codex" }
        if lower.contains("antigravity") || lower.contains("agy") { return "Antigravity" }
        if lower.contains("windsurf") { return "Windsurf" }
        if lower.contains("openclaw") { return "OpenClaw" }
        if lower == "cli" { return "CLI" }
        return trimmed.prefix(1).uppercased() + trimmed.dropFirst().prefix(15)
    }

    func getOrCreateSession(id: String, clientName: String) -> AgentSessionState {
        if let existing = sessions[id] {
            if clientName != "agent", !clientName.isEmpty {
                existing.clientName = clientName
            }
            return existing
        }
        let created = AgentSessionState(id: id, clientName: clientName)
        sessions[id] = created
        return created
    }

    func disconnectSession(_ sessionID: String) {
        sessions.removeValue(forKey: sessionID)
        releaseLeases(for: sessionID)
        reclaimEmptyEphemeralSpaces(for: sessionID)
        syncActivityTracker()
    }

    func handleConnectionClosed(sessionID: String) {
        guard sessions[sessionID] != nil else { return }
        disconnectSession(sessionID)
    }

    // MARK: - Tab Leasing & Ephemeral Space Tracking

    func claimTab(_ tabID: UUID, for session: AgentSessionState) {
        if let previousOwnerID = tabOwnerByTabID[tabID],
           previousOwnerID != session.id,
           let previousSession = sessions[previousOwnerID],
           previousSession.activeTabID == tabID
        {
            previousSession.activeTabID = nil
        }
        tabOwnerByTabID[tabID] = session.id
        session.activeTabID = tabID
    }

    func releaseTabLease(_ tabID: UUID) {
        tabOwnerByTabID.removeValue(forKey: tabID)
    }

    func releaseLeases(for sessionID: String) {
        tabOwnerByTabID = tabOwnerByTabID.filter { $0.value != sessionID }
    }

    func ownerSession(for tabID: UUID) -> AgentSessionState? {
        guard let ownerID = tabOwnerByTabID[tabID] else { return nil }
        guard let session = sessions[ownerID] else {
            tabOwnerByTabID.removeValue(forKey: tabID)
            return nil
        }
        return session
    }

    func ownedTabIDs(for sessionID: String) -> [UUID] {
        tabOwnerByTabID.compactMap { $0.value == sessionID ? $0.key : nil }
    }

    func recordCreatedEphemeralSpace(_ spaceID: UUID, for sessionID: String) {
        ephemeralSpacesBySession[sessionID, default: []].insert(spaceID)
    }

    private func reclaimEmptyEphemeralSpaces(for sessionID: String) {
        guard let spaceIDs = ephemeralSpacesBySession.removeValue(forKey: sessionID),
              let tabManager = AgentBrowserHostRegistry.shared.tabManager
        else { return }

        let containers = tabManager.fetchContainers()
        for sid in spaceIDs {
            guard let container = containers.first(where: { $0.id == sid }),
                  container.isEphemeral,
                  container.tabs.isEmpty,
                  !sessions.values.contains(where: { $0.spaceID == sid })
            else { continue }
            tabManager.deleteContainer(container)
        }
    }

    // MARK: - Popups

    func recordPopupTab(openerTabID: UUID, popupTabID: UUID) {
        var list = recentPopupsByOpener[openerTabID] ?? []
        if !list.contains(popupTabID) {
            list.append(popupTabID)
            if list.count > 8 {
                list.removeFirst(list.count - 8)
            }
            recentPopupsByOpener[openerTabID] = list
        }
        // Inherit tab lease from opener session so another agent cannot hijack the popup
        if let ownerID = tabOwnerByTabID[openerTabID] {
            tabOwnerByTabID[popupTabID] = ownerID
        }
    }

    func consumePopupTabs(for openerTabID: UUID) -> [UUID] {
        recentPopupsByOpener.removeValue(forKey: openerTabID) ?? []
    }

    func clearPopupTabs(for openerTabID: UUID) {
        recentPopupsByOpener.removeValue(forKey: openerTabID)
    }

    func pruneStaleStateIfNeeded() {
        let now = Date()
        guard now.timeIntervalSince(lastPruneAt) >= 60 else { return }
        lastPruneAt = now

        let expiredSessions = sessions
            .filter { now.timeIntervalSince($0.value.lastActivityAt) > Self.sessionIdleTTL }
            .map(\.key)
        for key in expiredSessions {
            sessions.removeValue(forKey: key)
            releaseLeases(for: key)
            reclaimEmptyEphemeralSpaces(for: key)
        }

        if let tabManager = AgentBrowserHostRegistry.shared.tabManager {
            let liveTabIDs = Set(tabManager.containersForRead.flatMap { $0.tabs.map(\.id) })
            tabOwnerByTabID = tabOwnerByTabID.filter { liveTabIDs.contains($0.key) && sessions[$0.value] != nil }
            for session in sessions.values {
                session.snapshots = session.snapshots.filter { key, _ in
                    guard let tabUUIDStr = key.components(separatedBy: "::").first,
                          let uuid = UUID(uuidString: tabUUIDStr)
                    else { return false }
                    return liveTabIDs.contains(uuid)
                }
                session.activeFrameByTab = session.activeFrameByTab.filter { liveTabIDs.contains($0.key) }
                if let active = session.activeTabID, !liveTabIDs.contains(active) {
                    session.activeTabID = nil
                }
            }
            recentPopupsByOpener = recentPopupsByOpener.filter { liveTabIDs.contains($0.key) }
        }
    }

    func syncActivityTracker() {
        let tabManager = AgentBrowserHostRegistry.shared.tabManager
        let containers = tabManager?.containersForRead ?? []
        let snapshots = sessions.values.map { session in
            let container = session.spaceID.flatMap { id in containers.first(where: { $0.id == id }) }
            let tab = session.activeTabID.flatMap { tid in container?.tabs.first(where: { $0.id == tid }) }
            let ownedCount = ownedTabIDs(for: session.id).count
            return AgentSessionSnapshot(
                id: session.id,
                clientName: session.displayLabel,
                spaceID: session.spaceID,
                spaceName: container.map { "\($0.emoji) \($0.name)" },
                activeTabID: session.activeTabID,
                activeURL: tab?.url.absoluteString,
                ownedTabCount: ownedCount,
                lastActivityAt: session.lastActivityAt
            )
        }
        AgentActivityTracker.shared.updateSessions(snapshots)
    }

    // MARK: - Space & Tab Resolution

    static func resolveDefaultSpaceID(
        mode: AgentDefaultSpaceMode,
        availableIDs: [UUID],
        activeSpaceID: UUID?
    ) -> UUID? {
        switch mode {
        case .specific(let id):
            return availableIDs.contains(id) ? id : nil
        case .active:
            if let activeSpaceID, availableIDs.contains(activeSpaceID) {
                return activeSpaceID
            }
            return availableIDs.first
        case .ask:
            return availableIDs.count == 1 ? availableIDs.first : nil
        }
    }

    func listSpaces(tabManager: TabManager) -> [AgentSpaceSummary] {
        let activeID = tabManager.activeContainer?.id
        return tabManager.containersForRead.map { summarize($0, activeID: activeID) }
    }

    func summarize(_ container: TabContainer, activeID: UUID?) -> AgentSpaceSummary {
        AgentSpaceSummary(
            id: container.id.uuidString,
            name: container.name,
            emoji: container.emoji,
            tabCount: container.tabs.count,
            isActive: container.id == activeID,
            isEphemeral: container.isEphemeral
        )
    }

    func summarizeTab(_ tab: Tab, activeTabID: UUID?) -> AgentTabSummary {
        AgentTabSummary(
            id: tab.id.uuidString,
            shortID: shortID(for: tab.id),
            title: tab.title,
            url: tab.url.absoluteString,
            spaceID: tab.container.id.uuidString,
            isActive: tab.id == activeTabID,
            isLoading: tab.isLoading,
            isLite: tab.isAgentLiteMode,
            isAgentControlled: tab.isAgentControlled
        )
    }

    func resolveSpace(
        for session: AgentSessionState,
        explicitSpace: String?,
        tabManager: TabManager
    ) throws -> TabContainer {
        if let explicitSpace, !explicitSpace.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
            let container = try findContainer(matching: explicitSpace, in: tabManager)
            session.spaceID = container.id
            return container
        }

        let containers = tabManager.containersForRead
        if let boundID = session.spaceID,
           let container = containers.first(where: { $0.id == boundID })
        {
            return container
        }

        if let resolvedID = Self.resolveDefaultSpaceID(
            mode: SettingsStore.shared.agentDefaultSpaceMode,
            availableIDs: containers.map(\.id),
            activeSpaceID: tabManager.activeContainer?.id
        ),
           let container = containers.first(where: { $0.id == resolvedID })
        {
            session.spaceID = container.id
            return container
        }

        throw AgentError(
            code: .spaceRequired,
            message: "No Space bound for this session. Ask the user which Lino Space to use, then call space.bind (or space.create).",
            spaces: listSpaces(tabManager: tabManager)
        )
    }

    func findContainer(matching query: String, in tabManager: TabManager) throws -> TabContainer {
        let trimmed = query.trimmingCharacters(in: .whitespacesAndNewlines)
        let containers = tabManager.containersForRead
        if let uuid = UUID(uuidString: trimmed),
           let match = containers.first(where: { $0.id == uuid })
        {
            return match
        }
        if let exact = containers.first(where: { $0.name.caseInsensitiveCompare(trimmed) == .orderedSame }) {
            return exact
        }
        if let prefix = containers.first(where: { $0.name.lowercased().hasPrefix(trimmed.lowercased()) }) {
            return prefix
        }
        throw AgentError(
            code: .spaceNotFound,
            message: "Space '\(trimmed)' not found.",
            spaces: listSpaces(tabManager: tabManager)
        )
    }

    func resolveTab(
        for session: AgentSessionState,
        container: TabContainer,
        explicitTabID: String?,
        tabManager: TabManager,
        allowUnownedFallback: Bool = true,
        takeover: Bool = false
    ) throws -> Tab {
        if let explicitTabID, !explicitTabID.isEmpty {
            let needle = explicitTabID.lowercased()
            let stripped = needle.hasPrefix("t_") ? String(needle.dropFirst(2)) : needle
            let matched: Tab?
            if let uuid = UUID(uuidString: explicitTabID) {
                matched = container.tabs.first(where: { $0.id == uuid })
            } else {
                matched = container.tabs.first(where: {
                    let sid = shortID(for: $0.id).lowercased()
                    let raw = $0.id.uuidString.lowercased()
                    return sid == needle || sid.hasPrefix(needle) || raw.hasPrefix(stripped)
                })
            }
            guard let matched else {
                throw AgentError(code: .tabNotFound, message: "Tab '\(explicitTabID)' not found in Space '\(container.name)'.")
            }
            try enforceLease(on: matched, for: session, takeover: takeover)
            claimTab(matched.id, for: session)
            return matched
        }

        // 1. Session's own active tab (only if still owned by self or unowned)
        if let activeID = session.activeTabID,
           let active = container.tabs.first(where: { $0.id == activeID })
        {
            if let owner = ownerSession(for: active.id), owner.id != session.id {
                if takeover {
                    claimTab(active.id, for: session)
                    return active
                }
            } else {
                claimTab(active.id, for: session)
                return active
            }
        }

        // 2. Any other tab already leased by this session in this Space
        if let owned = container.tabs
            .filter({ tabOwnerByTabID[$0.id] == session.id })
            .sorted(by: { ($0.lastAccessedAt ?? .distantPast) > ($1.lastAccessedAt ?? .distantPast) })
            .first
        {
            session.activeTabID = owned.id
            return owned
        }

        // 3. Unowned tab fallback (never steals a tab leased by another active session!)
        if allowUnownedFallback,
           let unowned = container.tabs
            .filter({ ownerSession(for: $0.id) == nil })
            .sorted(by: { ($0.lastAccessedAt ?? .distantPast) > ($1.lastAccessedAt ?? .distantPast) })
            .first
        {
            claimTab(unowned.id, for: session)
            return unowned
        }

        throw AgentError(
            code: .tabNotFound,
            message: "No available tab owned by this session in Space '\(container.name)'. Call tab.open or nav.goto to open a dedicated tab."
        )
    }

    func enforceLease(on tab: Tab, for session: AgentSessionState, takeover: Bool) throws {
        guard let owner = ownerSession(for: tab.id), owner.id != session.id else { return }
        guard !takeover else { return }
        throw AgentError(
            code: .tabLocked,
            message: "Tab \(shortID(for: tab.id)) is currently controlled by \(owner.displayLabel) (session \(owner.id)). Open a new tab or pass takeover=true."
        )
    }

    func findTab(id: UUID, in container: TabContainer) -> Tab? {
        container.tabs.first(where: { $0.id == id })
    }

    func ensurePageReady(for tab: Tab, tabManager: TabManager) -> BrowserPage? {
        if let page = tab.browserPage {
            return page
        }
        tab.restoreTransientState(
            historyManager: tab.historyManager ?? AgentBrowserHostRegistry.shared.historyManager ?? HistoryManager(
                modelContainer: tabManager.modelContainer,
                modelContext: tabManager.modelContext
            ),
            downloadManager: tab.downloadManager ?? AgentBrowserHostRegistry.shared.downloadManager ?? DownloadManager(
                modelContainer: tabManager.modelContainer,
                modelContext: tabManager.modelContext
            ),
            tabManager: tabManager,
            isPrivate: tab.isPrivate,
            initialLiteMode: tab.isAgentLiteMode
        )
        tab.browserPage?.ensureAgentRuntimeInstalled()
        tab.browserPage?.ensureOffscreenViewportIfNeeded(size: tab.agentViewportSize ?? CGSize(width: 1280, height: 800))
        return tab.browserPage
    }

    func shortID(for uuid: UUID) -> String {
        "t_" + String(uuid.uuidString.prefix(6)).lowercased()
    }

    func spaceDict(_ s: AgentSpaceSummary) -> [String: Any] {
        [
            "id": s.id,
            "name": s.name,
            "emoji": s.emoji,
            "tabs": s.tabCount,
            "active": s.isActive,
            "ephemeral": s.isEphemeral
        ]
    }

    func tabDict(_ t: AgentTabSummary, owner: AgentSessionState? = nil) -> [String: Any] {
        var dict: [String: Any] = [
            "id": t.id,
            "short_id": t.shortID,
            "title": t.title,
            "url": t.url,
            "space_id": t.spaceID,
            "active": t.isActive,
            "loading": t.isLoading,
            "lite": t.isLite,
            "agent": t.isAgentControlled
        ]
        if let owner {
            dict["owner_session"] = owner.id
            dict["owner_client"] = owner.displayLabel
        }
        return dict
    }

    func formatSpacesText(_ spaces: [AgentSpaceSummary], boundID: UUID?) -> String {
        spaces.map { s in
            let bound = (s.id == boundID?.uuidString) ? " [bound]" : ""
            let eph = s.isEphemeral ? " [ephemeral]" : ""
            return "\(s.emoji) \(s.name) (id=\(s.id), tabs=\(s.tabCount))\(bound)\(eph)"
        }.joined(separator: "\n")
    }
}
