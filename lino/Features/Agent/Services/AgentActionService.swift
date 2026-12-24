import AppKit
import Foundation

@MainActor
final class AgentActionService {
    static let shared = AgentActionService()

    private init() {}

    enum StepSegment {
        case dialog([String: Any])
        case frame([String: Any])
        case upload([String: Any])
        case pageChunk([[String: Any]])
    }

    /// Partitions raw batch steps into ordered segments without reordering host-side meta steps
    /// (`dialog`, `frame`, `upload`) ahead of earlier in-page steps.
    nonisolated static func segmentSteps(_ rawSteps: [[String: Any]]) -> [StepSegment] {
        var segments: [StepSegment] = []
        var buffer: [[String: Any]] = []

        func flushBuffer() {
            if !buffer.isEmpty {
                segments.append(.pageChunk(buffer))
                buffer.removeAll(keepingCapacity: true)
            }
        }

        for step in rawSteps {
            let op = (step["op"] as? String) ?? ""
            switch op {
            case "dialog":
                flushBuffer()
                segments.append(.dialog(step))
            case "frame":
                flushBuffer()
                segments.append(.frame(step))
            case "upload":
                flushBuffer()
                segments.append(.upload(step))
            default:
                buffer.append(step)
            }
        }
        flushBuffer()
        return segments
    }

    private static func cursorStatus(forBatchStepOp op: String?) -> String {
        switch op {
        case "click", "dblclick", "click_xy": return "Clicking…"
        case "contextmenu": return "Right-clicking…"
        case "drag": return "Dragging…"
        case "hover": return "Hovering…"
        case "fill", "type": return "Typing…"
        case "select", "check": return "Selecting…"
        case "scroll": return "Scrolling…"
        case "press": return "Pressing key…"
        case "wait": return "Waiting…"
        case "dialog": return "Handling dialog…"
        case "frame": return "Switching frame…"
        case "upload": return "Uploading…"
        default: return "Working…"
        }
    }

    // MARK: - Ordered Batch Action Execution (serialized per-tab + dialog race + nav/popup detection)

    func handleAct(
        session: AgentSessionState,
        params: [String: Any],
        tabManager: TabManager
    ) async throws -> [String: Any] {
        let store = AgentSessionStore.shared
        let obs = AgentObservationService.shared
        let container = try store.resolveSpace(for: session, explicitSpace: params["space"] as? String, tabManager: tabManager)
        let takeover = (params["takeover"] as? Bool) ?? false
        let tab = try store.resolveTab(
            for: session,
            container: container,
            explicitTabID: params["tab_id"] as? String,
            tabManager: tabManager,
            takeover: takeover
        )

        guard let rawSteps = params["steps"] as? [[String: Any]], !rawSteps.isEmpty else {
            throw AgentError(code: .invalidParams, message: "Missing non-empty 'steps' array.")
        }

        return try await store.tabQueue.withLock(for: tab.id) {
            guard let page = store.ensurePageReady(for: tab, tabManager: tabManager) else {
                throw AgentError(code: .executionFailed, message: "Page unavailable.")
            }

            tab.isAgentControlled = true
            AgentActivityTracker.shared.beginOperation(
                for: tab.id,
                status: Self.cursorStatus(forBatchStepOp: rawSteps.first?["op"] as? String),
                agentLabel: session.displayLabel
            )
            defer { AgentActivityTracker.shared.endOperation(for: tab.id) }
            page.ensureAgentRuntimeInstalled()
            page.ensureOffscreenViewportIfNeeded()

            let segments = Self.segmentSteps(rawSteps)
            let returnMode = (params["return"] as? String) ?? "diff"
            let snapOptions = AgentSnapshotOptions(params: params)
            var resolvedFrame = (params["frame"] as? String) ?? session.activeFrameID(for: tab.id)

            store.clearPopupTabs(for: tab.id)
            let overallStartNavGen = page.navigationGeneration
            let overallStart = Date()
            var totalExecuted = 0
            var lastRawSnap: [String: Any]?
            var didNavigateMidBatch = false

            for (segIdx, segment) in segments.enumerated() {
                let isLastSegment = (segIdx == segments.count - 1)
                let segReturnMode = isLastSegment ? returnMode : "none"

                switch segment {
                case .dialog(let step):
                    let accept = (step["accept"] as? Bool) ?? ((step["action"] as? String) != "dismiss")
                    let promptText = (step["prompt_text"] as? String) ?? (step["text"] as? String)
                    if AgentDialogBroker.shared.pendingDialog(for: tab.id) != nil {
                        await abortInterruptedBatchIfNeeded(tabID: tab.id, page: page, frameID: resolvedFrame)
                        AgentDialogBroker.shared.respond(tabID: tab.id, accept: accept, promptText: promptText)
                        try? await Task.sleep(for: .milliseconds(40))
                    } else {
                        AgentDialogBroker.shared.armNext(tabID: tab.id, accept: accept, promptText: promptText)
                    }
                    totalExecuted += 1

                case .frame(let step):
                    let targetFrame = (step["frame"] as? String) ?? (step["value"] as? String) ?? "main"
                    guard page.hasAgentFrame(targetFrame) else {
                        throw AgentError(code: .frameNotFound, message: "Frame '\(targetFrame)' not found.")
                    }
                    session.setActiveFrame(targetFrame, for: tab.id)
                    resolvedFrame = targetFrame
                    totalExecuted += 1

                case .upload(let step):
                    let rawFiles: [String] = {
                        if let arr = step["files"] as? [String] { return arr }
                        if let single = (step["file"] as? String) ?? (step["path"] as? String) ?? (step["text"] as? String) {
                            return [single]
                        }
                        return []
                    }()
                    guard !rawFiles.isEmpty else {
                        throw AgentError(code: .invalidParams, message: "Missing 'files' path(s) for upload op.")
                    }
                    let validatedURLs = try rawFiles.map { try AgentFilePathPolicy.validateUploadURL($0) }
                    AgentDialogBroker.shared.armUpload(tabID: tab.id, urls: validatedURLs)
                    defer { AgentDialogBroker.shared.clearArmedUpload(for: tab.id) }

                    var clickStep: [String: Any] = ["op": "click"]
                    if let ref = step["ref"] { clickStep["ref"] = ref }
                    if let sel = step["selector"] { clickStep["selector"] = sel }
                    if let find = step["find"] { clickStep["find"] = find }

                    var jsSnapOpts = snapOptions.toJSOptions()
                    jsSnapOpts["returnMode"] = segReturnMode
                    let outcome = await runBatchRacingDialog(
                        tabID: tab.id,
                        page: page,
                        steps: [clickStep],
                        snapOpts: jsSnapOpts,
                        frameID: resolvedFrame
                    )
                    if let early = try handleSegmentOutcome(
                        outcome,
                        tab: tab,
                        session: session,
                        page: page,
                        resolvedFrame: &resolvedFrame,
                        totalExecuted: &totalExecuted,
                        lastRawSnap: &lastRawSnap,
                        didNavigateMidBatch: &didNavigateMidBatch,
                        snapOptions: snapOptions,
                        stepOpFallback: "upload"
                    ) {
                        return early
                    }

                case .pageChunk(let pageSteps):
                    var jsSnapOpts = snapOptions.toJSOptions()
                    jsSnapOpts["returnMode"] = segReturnMode
                    let outcome = await runBatchRacingDialog(
                        tabID: tab.id,
                        page: page,
                        steps: pageSteps,
                        snapOpts: jsSnapOpts,
                        frameID: resolvedFrame
                    )
                    if let early = try handleSegmentOutcome(
                        outcome,
                        tab: tab,
                        session: session,
                        page: page,
                        resolvedFrame: &resolvedFrame,
                        totalExecuted: &totalExecuted,
                        lastRawSnap: &lastRawSnap,
                        didNavigateMidBatch: &didNavigateMidBatch,
                        snapOptions: snapOptions,
                        stepOpFallback: pageSteps.last?["op"] as? String
                    ) {
                        return early
                    }
                }
            }

            let openedPopups = store.consumePopupTabs(for: tab.id)
            let openedTabShortID = openedPopups.last.map { store.shortID(for: $0) }
            let elapsedMs = max(1, Int(Date().timeIntervalSince(overallStart) * 1000))

            if didNavigateMidBatch || page.navigationGeneration != overallStartNavGen {
                _ = try? await page.waitForNavigationReady(until: .interactive, timeoutMs: 8000, throwOnTimeout: false)
                session.setActiveFrame("main", for: tab.id)
                resolvedFrame = "main"
                lastRawSnap = nil
            }

            let prefix = didNavigateMidBatch
                ? "ok \(elapsedMs)ms (navigated, \(totalExecuted) step\(totalExecuted == 1 ? "" : "s"))"
                : "ok \(elapsedMs)ms (\(totalExecuted) step\(totalExecuted == 1 ? "" : "s"))"

            if returnMode == "none" {
                var out: [String: Any] = ["text": prefix, "elapsed_ms": elapsedMs, "frame": resolvedFrame]
                if let openedTabShortID { out["opened_tab"] = openedTabShortID }
                return out
            }

            let current: AgentPageSnapshot
            if let lastRawSnap,
               let parsed = AgentPageSnapshot(
                   tabShortID: store.shortID(for: tab.id),
                   activeFrameID: resolvedFrame,
                   dictionary: lastRawSnap,
                   frames: page.listAgentFrames(),
                   alerts: AgentDialogBroker.shared.consumeRecentAlerts(for: tab.id),
                   pendingDialog: AgentDialogBroker.shared.pendingDialog(for: tab.id)
               )
            {
                current = parsed
            } else {
                current = try await obs.captureSnapshot(tab: tab, session: session, tabManager: tabManager, options: snapOptions)
            }

            let previous = didNavigateMidBatch ? nil : session.snapshot(for: tab.id, frameID: resolvedFrame)
            session.storeSnapshot(current, for: tab.id, frameID: resolvedFrame)

            let text = returnMode == "snapshot"
                ? "\(prefix)\(openedTabShortID.map { " | opened_tab=\($0)" } ?? "")\n\(AgentSnapshotDiffer.formatFull(current, maxChars: snapOptions.maxChars))"
                : AgentSnapshotDiffer.formatDiff(
                    previous: previous,
                    current: current,
                    headerPrefix: prefix,
                    openedTabShortID: openedTabShortID,
                    maxChars: snapOptions.maxChars
                )

            var out: [String: Any] = [
                "text": text,
                "url": current.url,
                "elapsed_ms": elapsedMs,
                "frame": resolvedFrame
            ]
            if let openedTabShortID { out["opened_tab"] = openedTabShortID }
            if let pending = current.pendingDialog { out["pending_dialog"] = pending.toDictionary() }
            return out
        }
    }

    private func handleSegmentOutcome(
        _ outcome: BatchRaceOutcome,
        tab: Tab,
        session: AgentSessionState,
        page: BrowserPage,
        resolvedFrame: inout String,
        totalExecuted: inout Int,
        lastRawSnap: inout [String: Any]?,
        didNavigateMidBatch: inout Bool,
        snapOptions: AgentSnapshotOptions,
        stepOpFallback: String?
    ) throws -> [String: Any]? {
        let store = AgentSessionStore.shared
        switch outcome {
        case .dialogPending(let dialog, let batchID):
            AgentDialogBroker.shared.recordInterruptedBatch(tabID: tab.id, batchID: batchID)
            let openedTabShortID = store.consumePopupTabs(for: tab.id).last.map { store.shortID(for: $0) }
            var payload = AgentError(
                code: .dialogPending,
                message: "A JavaScript \(dialog.kind) dialog paused execution: \"\(dialog.message)\". Call dialog accept/dismiss to continue.",
                pendingDialog: dialog
            ).toPayload()
            payload["text"] = "[DIALOG_PENDING] \(dialog.kind): \"\(dialog.message)\" — call dialog accept/dismiss"
            if let openedTabShortID { payload["opened_tab"] = openedTabShortID }
            return payload

        case .navigationInterrupted:
            didNavigateMidBatch = true
            totalExecuted += 1
            return nil

        case .failed(let error):
            throw error

        case .completed(let fused):
            let batchRes = fused["batch"] as? [String: Any] ?? [:]
            if let pointer = batchRes["lastPointer"] as? [String: Any],
               let px = (pointer["x"] as? NSNumber)?.doubleValue,
               let py = (pointer["y"] as? NSNumber)?.doubleValue
            {
                let op = (pointer["op"] as? String) ?? stepOpFallback
                AgentActivityTracker.shared.updateCursor(
                    for: tab.id,
                    status: Self.cursorStatus(forBatchStepOp: op),
                    point: CGPoint(x: px, y: py),
                    isBusy: true,
                    agentLabel: session.displayLabel
                )
            }

            let batchOK = (batchRes["ok"] as? Bool) ?? false
            let executed = (batchRes["executed"] as? Int) ?? 0
            totalExecuted += executed

            if !batchOK {
                let errMsg = (batchRes["error"] as? String) ?? "Batch failed"
                let failedStep = (batchRes["failedStep"] as? Int) ?? executed
                if errMsg.hasPrefix("REF_STALE:") {
                    if let rawSnap = fused["snap"] as? [String: Any],
                       let refreshed = AgentPageSnapshot(
                           tabShortID: store.shortID(for: tab.id),
                           activeFrameID: resolvedFrame,
                           dictionary: rawSnap,
                           frames: page.listAgentFrames(),
                           alerts: AgentDialogBroker.shared.consumeRecentAlerts(for: tab.id),
                           pendingDialog: AgentDialogBroker.shared.pendingDialog(for: tab.id)
                       )
                    {
                        session.storeSnapshot(refreshed, for: tab.id, frameID: resolvedFrame)
                        let snapText = AgentSnapshotDiffer.formatFull(refreshed, maxChars: snapOptions.maxChars)
                        return [
                            "ok": false,
                            "code": AgentErrorCode.refStale.rawValue,
                            "message": "Step \(failedStep) failed (\(errMsg)). Refreshed snapshot attached.",
                            "text": "err step \(failedStep): \(errMsg)\n\(snapText)"
                        ]
                    }
                    throw AgentError(code: .refStale, message: "Step \(failedStep) failed: \(errMsg)")
                }
                throw AgentError(code: .executionFailed, message: "Step \(failedStep) failed: \(errMsg)")
            }

            if let snap = fused["snap"] as? [String: Any] {
                lastRawSnap = snap
            }
            return nil
        }
    }

    // MARK: - Navigation & Smart Waits

    func handleNav(
        action: String,
        session: AgentSessionState,
        params: [String: Any],
        tabManager: TabManager
    ) async throws -> [String: Any] {
        let store = AgentSessionStore.shared
        let obs = AgentObservationService.shared
        let container = try store.resolveSpace(for: session, explicitSpace: params["space"] as? String, tabManager: tabManager)
        let takeover = (params["takeover"] as? Bool) ?? false

        switch action {
        case "goto":
            let urlStr = (params["url"] as? String) ?? ""
            guard let url = Self.normalizeURL(urlStr) else {
                throw AgentError(code: .invalidParams, message: "Invalid URL: \(urlStr)")
            }
            let explicitTabID = params["tab_id"] as? String
            let tab: Tab
            let createdFreshTab: Bool
            if let explicitTabID, !explicitTabID.isEmpty {
                tab = try store.resolveTab(
                    for: session,
                    container: container,
                    explicitTabID: explicitTabID,
                    tabManager: tabManager,
                    allowUnownedFallback: false,
                    takeover: takeover
                )
                createdFreshTab = false
            } else if let existing = try? store.resolveTab(
                for: session,
                container: container,
                explicitTabID: nil,
                tabManager: tabManager,
                allowUnownedFallback: false,
                takeover: false
            ) {
                tab = existing
                createdFreshTab = false
            } else {
                let lite = AgentBrowserCoordinator.resolveInitialLiteMode(params: params, focus: false)
                tab = tabManager.openTabInContainer(
                    container,
                    url: url,
                    historyManager: AgentBrowserHostRegistry.shared.historyManager,
                    downloadManager: AgentBrowserHostRegistry.shared.downloadManager,
                    focusAfterOpening: false,
                    loadSilently: true,
                    isAgentControlled: true,
                    initialLiteMode: lite
                )
                store.claimTab(tab.id, for: session)
                createdFreshTab = true
            }

            return try await store.tabQueue.withLock(for: tab.id) {
                tab.isAgentControlled = true
                store.claimTab(tab.id, for: session)
                session.setActiveFrame("main", for: tab.id)
                AgentActivityTracker.shared.beginOperation(for: tab.id, status: "Navigating…", agentLabel: session.displayLabel)
                defer { AgentActivityTracker.shared.endOperation(for: tab.id) }
                tabManager.enforceLiveWebViewBudget()

                guard let page = store.ensurePageReady(for: tab, tabManager: tabManager) else {
                    throw AgentError(code: .executionFailed, message: "Failed to initialize page.")
                }
                page.ensureAgentRuntimeInstalled()
                page.ensureOffscreenViewportIfNeeded()

                if !createdFreshTab {
                    if (params["lite"] as? Bool) == false, tab.isAgentLiteMode {
                        tab.isAgentLiteMode = false
                        await page.setLiteResourceBlocking(false)
                    }
                    page.load(URLRequest(url: url))
                }

                let timeoutMs = (params["timeout_ms"] as? Int) ?? 15_000
                let until = (params["until"] as? String) ?? "ready"
                try await waitForPageReadiness(page: page, until: until, timeoutMs: timeoutMs)

                let observeMode = (params["observe"] as? String) ?? "snapshot"
                return try await buildObserveAfterNav(tab: tab, session: session, tabManager: tabManager, mode: observeMode, params: params)
            }

        case "back", "forward", "reload":
            let tab = try store.resolveTab(
                for: session,
                container: container,
                explicitTabID: params["tab_id"] as? String,
                tabManager: tabManager,
                takeover: takeover
            )
            return try await store.tabQueue.withLock(for: tab.id) {
                session.setActiveFrame("main", for: tab.id)
                AgentActivityTracker.shared.beginOperation(for: tab.id, status: "Navigating…", agentLabel: session.displayLabel)
                defer { AgentActivityTracker.shared.endOperation(for: tab.id) }
                guard let page = store.ensurePageReady(for: tab, tabManager: tabManager) else {
                    throw AgentError(code: .executionFailed, message: "Page unavailable.")
                }
                page.ensureAgentRuntimeInstalled()
                page.ensureOffscreenViewportIfNeeded()
                if action == "back" { page.goBack() }
                else if action == "forward" { page.goForward() }
                else { page.reload() }
                let timeoutMs = (params["timeout_ms"] as? Int) ?? 12_000
                let until = (params["until"] as? String) ?? "ready"
                try await waitForPageReadiness(page: page, until: until, timeoutMs: timeoutMs)
                let observeMode = (params["observe"] as? String) ?? "snapshot"
                return try await buildObserveAfterNav(tab: tab, session: session, tabManager: tabManager, mode: observeMode, params: params)
            }

        case "wait":
            let tab = try store.resolveTab(
                for: session,
                container: container,
                explicitTabID: params["tab_id"] as? String,
                tabManager: tabManager,
                takeover: takeover
            )
            return try await store.tabQueue.withLock(for: tab.id) {
                AgentActivityTracker.shared.beginOperation(for: tab.id, status: "Waiting…", agentLabel: session.displayLabel)
                defer { AgentActivityTracker.shared.endOperation(for: tab.id) }
                guard let page = store.ensurePageReady(for: tab, tabManager: tabManager) else {
                    throw AgentError(code: .executionFailed, message: "Page unavailable.")
                }
                page.ensureAgentRuntimeInstalled()
                page.ensureOffscreenViewportIfNeeded()

                let rawUntil = (params["until"] as? String) ?? "ready"
                let timeoutMs = (params["timeout_ms"] as? Int) ?? 10_000
                let resolvedFrame = (params["frame"] as? String) ?? session.activeFrameID(for: tab.id)

                if rawUntil == "ms" || Int(rawUntil) != nil {
                    let ms = max(0, min((params["ms"] as? Int) ?? Int(rawUntil) ?? 250, 30_000))
                    try? await Task.sleep(for: .milliseconds(ms))
                    return ["text": "wait(\(ms)ms) completed | url=\(page.currentURL?.absoluteString ?? tab.url.absoluteString)"]
                }

                if rawUntil == "ready" || rawUntil == "load" {
                    try await waitForPageReadiness(page: page, until: rawUntil, timeoutMs: timeoutMs)
                } else if rawUntil == "network_idle" {
                    try await waitForNetworkIdle(page: page, frameID: resolvedFrame, timeoutMs: timeoutMs)
                } else if rawUntil == "fn" {
                    guard let expr = (params["expression"] as? String) ?? (params["text"] as? String),
                          !expr.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
                    else {
                        throw AgentError(code: .invalidParams, message: "Missing 'expression' for wait(fn).")
                    }
                    try await waitForJSPredicate(page: page, expression: expr, frameID: resolvedFrame, timeoutMs: timeoutMs)
                } else {
                    var step: [String: Any] = ["op": "wait", "until": rawUntil, "timeout_ms": timeoutMs]
                    if rawUntil == "selector" || rawUntil == "hidden" {
                        guard let sel = params["selector"] as? String, !sel.isEmpty else {
                            throw AgentError(code: .invalidParams, message: "Missing 'selector' for wait(\(rawUntil)).")
                        }
                        step["selector"] = sel
                    } else if rawUntil == "text" || rawUntil == "text_gone" {
                        guard let txt = params["text"] as? String, !txt.isEmpty else {
                            throw AgentError(code: .invalidParams, message: "Missing 'text' for wait(\(rawUntil)).")
                        }
                        step["text"] = txt
                    } else if rawUntil == "url" {
                        guard let urlPat = (params["url"] as? String) ?? (params["text"] as? String), !urlPat.isEmpty else {
                            throw AgentError(code: .invalidParams, message: "Missing 'url' pattern for wait(url).")
                        }
                        step["url"] = urlPat
                    }
                    let res = try await obs.callWithRuntime(
                        on: page,
                        body: "return await window.__linoAgent.execBatch([step]);",
                        arguments: ["step": step],
                        frameID: resolvedFrame
                    ) as? [String: Any]
                    if (res?["ok"] as? Bool) != true {
                        let err = (res?["error"] as? String) ?? "WAIT_TIMEOUT"
                        throw AgentError(code: .timeout, message: "wait(\(rawUntil)) timed out: \(err)")
                    }
                }
                return ["text": "wait(\(rawUntil)) completed | url=\(page.currentURL?.absoluteString ?? tab.url.absoluteString)"]
            }

        default:
            throw AgentError(code: .invalidParams, message: "Unknown nav action: \(action)")
        }
    }

    // MARK: - Human-in-the-Loop Handoff

    func handleHandoff(
        session: AgentSessionState,
        params: [String: Any],
        tabManager: TabManager
    ) async throws -> [String: Any] {
        let store = AgentSessionStore.shared
        let obs = AgentObservationService.shared
        let container = try store.resolveSpace(for: session, explicitSpace: params["space"] as? String, tabManager: tabManager)
        let takeover = (params["takeover"] as? Bool) ?? false
        let tab = try store.resolveTab(
            for: session,
            container: container,
            explicitTabID: params["tab_id"] as? String,
            tabManager: tabManager,
            takeover: takeover
        )

        let rawReason = (params["reason"] as? String)?.trimmingCharacters(in: .whitespacesAndNewlines)
        let reason = (rawReason?.isEmpty == false) ? rawReason! : "Manual action required (e.g. login, 2FA, or CAPTCHA)"

        if tab.isAgentLiteMode {
            await obs.upgradeTabToFullModeIfNeeded(tab: tab, waitForReload: false)
        }
        tabManager.activateContainer(container, activateLastAccessedTab: false)
        tabManager.activateTab(tab)
        NSApp.activate(ignoringOtherApps: true)

        AgentActivityTracker.shared.updateCursor(
            for: tab.id,
            status: "Needs you",
            point: nil,
            isBusy: false,
            agentLabel: session.displayLabel
        )
        ToastManager.shared.show(
            "\(session.displayLabel): \(reason)",
            icon: .system("hand.raised"),
            duration: 5.0
        )

        let sid = store.shortID(for: tab.id)
        return [
            "handoff": true,
            "tab_id": tab.id.uuidString,
            "short_id": sid,
            "url": tab.url.absoluteString,
            "text": "Handed off tab \(sid) to user (\(reason)). Wait for user confirmation before resuming."
        ]
    }

    // MARK: - Dialog & Frame Controls

    func handleDialog(
        session: AgentSessionState,
        params: [String: Any],
        tabManager: TabManager
    ) async throws -> [String: Any] {
        let store = AgentSessionStore.shared
        let container = try store.resolveSpace(for: session, explicitSpace: params["space"] as? String, tabManager: tabManager)
        let takeover = (params["takeover"] as? Bool) ?? false
        let tab = try store.resolveTab(
            for: session,
            container: container,
            explicitTabID: params["tab_id"] as? String,
            tabManager: tabManager,
            takeover: takeover
        )
        let action = ((params["action"] as? String) ?? "status").lowercased()
        let promptText = (params["prompt_text"] as? String) ?? (params["text"] as? String)

        switch action {
        case "accept", "dismiss":
            let accept = action == "accept"
            if let page = tab.browserPage {
                await abortInterruptedBatchIfNeeded(tabID: tab.id, page: page, frameID: session.activeFrameID(for: tab.id))
            }
            if let resolved = AgentDialogBroker.shared.respond(tabID: tab.id, accept: accept, promptText: promptText) {
                return [
                    "handled": true,
                    "dialog": resolved.toDictionary(),
                    "text": "\(accept ? "Accepted" : "Dismissed") \(resolved.kind) dialog: \"\(resolved.message)\""
                ]
            }
            if (params["arm"] as? Bool) == true {
                AgentDialogBroker.shared.armNext(tabID: tab.id, accept: accept, promptText: promptText)
                return ["armed": true, "text": "Armed next dialog rule: \(action)"]
            }
            return ["handled": false, "text": "(no pending JS dialog on tab \(store.shortID(for: tab.id)))"]

        case "arm":
            let accept = (params["accept"] as? Bool) ?? true
            AgentDialogBroker.shared.armNext(tabID: tab.id, accept: accept, promptText: promptText)
            return ["armed": true, "text": "Armed next dialog rule: \(accept ? "accept" : "dismiss")"]

        default:
            let pending = AgentDialogBroker.shared.pendingDialog(for: tab.id)
            let alerts = AgentDialogBroker.shared.peekRecentAlerts(for: tab.id)
            var lines: [String] = []
            if let pending {
                lines.append("pending \(pending.kind): \"\(pending.message)\"")
            } else {
                lines.append("pending: none")
            }
            if !alerts.isEmpty {
                lines.append("recent: \(alerts.joined(separator: " | "))")
            }
            var out: [String: Any] = ["alerts": alerts, "text": lines.joined(separator: "\n")]
            if let pending { out["pending_dialog"] = pending.toDictionary() }
            return out
        }
    }

    func handleFrameUse(
        session: AgentSessionState,
        params: [String: Any],
        tabManager: TabManager
    ) async throws -> [String: Any] {
        let store = AgentSessionStore.shared
        let container = try store.resolveSpace(for: session, explicitSpace: params["space"] as? String, tabManager: tabManager)
        let takeover = (params["takeover"] as? Bool) ?? false
        let tab = try store.resolveTab(
            for: session,
            container: container,
            explicitTabID: params["tab_id"] as? String,
            tabManager: tabManager,
            takeover: takeover
        )
        guard let page = store.ensurePageReady(for: tab, tabManager: tabManager) else {
            throw AgentError(code: .executionFailed, message: "Page unavailable.")
        }
        page.ensureAgentRuntimeInstalled()
        let frameID = ((params["frame"] as? String) ?? "main").trimmingCharacters(in: .whitespacesAndNewlines)
        guard page.hasAgentFrame(frameID) else {
            throw AgentError(code: .frameNotFound, message: "Frame '\(frameID)' not found. Call frames to list available frames.")
        }
        session.setActiveFrame(frameID, for: tab.id)
        return ["frame": frameID, "text": "Switched active frame to \(frameID)"]
    }

    // MARK: - CSP-Safe Eval (native WebKit compilation, no `new Function`)

    func evaluatePageScript(
        on page: BrowserPage,
        expression: String,
        frameID: String?
    ) async throws -> Any? {
        let asExpr = "return await (async () => { return (\(expression)); })();"
        do {
            return try await page.callPageJavaScript(asExpr, frameID: frameID)
        } catch {
            if Self.isJavaScriptSyntaxError(error) {
                let asBlock = "return await (async () => {\n\(expression)\n})();"
                return try await page.callPageJavaScript(asBlock, frameID: frameID)
            }
            throw error
        }
    }

    func handleEval(
        session: AgentSessionState,
        params: [String: Any],
        tabManager: TabManager
    ) async throws -> [String: Any] {
        let store = AgentSessionStore.shared
        let container = try store.resolveSpace(for: session, explicitSpace: params["space"] as? String, tabManager: tabManager)
        let takeover = (params["takeover"] as? Bool) ?? false
        let tab = try store.resolveTab(
            for: session,
            container: container,
            explicitTabID: params["tab_id"] as? String,
            tabManager: tabManager,
            takeover: takeover
        )
        guard let expression = params["expression"] as? String,
              !expression.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
        else {
            throw AgentError(code: .invalidParams, message: "Missing 'expression'.")
        }

        return try await store.tabQueue.withLock(for: tab.id) {
            AgentActivityTracker.shared.beginOperation(for: tab.id, status: "Running script…", agentLabel: session.displayLabel)
            defer { AgentActivityTracker.shared.endOperation(for: tab.id) }

            guard let page = store.ensurePageReady(for: tab, tabManager: tabManager) else {
                throw AgentError(code: .executionFailed, message: "Page unavailable.")
            }
            page.ensureOffscreenViewportIfNeeded()

            let resolvedFrame = (params["frame"] as? String) ?? session.activeFrameID(for: tab.id)
            let raw = try await evaluatePageScript(on: page, expression: expression, frameID: resolvedFrame)
            let maxChars = max(64, min((params["max_chars"] as? Int) ?? 5000, 32_000))
            return ["text": formatEvalResult(raw, maxChars: maxChars), "frame": resolvedFrame]
        }
    }

    // MARK: - Wait Helpers

    func waitForPageReadiness(page: BrowserPage, until: String, timeoutMs: Int) async throws {
        do {
            switch until {
            case "load":
                _ = try await page.waitForNavigationReady(until: .load, timeoutMs: timeoutMs, throwOnTimeout: true)
            case "network_idle":
                _ = try await page.waitForNavigationReady(until: .interactive, timeoutMs: timeoutMs, throwOnTimeout: true)
                try await waitForNetworkIdle(page: page, frameID: "main", timeoutMs: min(timeoutMs, 5000))
            case "idle":
                _ = try await page.waitForNavigationReady(until: .interactive, timeoutMs: timeoutMs, throwOnTimeout: true)
                _ = try? await AgentObservationService.shared.callWithRuntime(
                    on: page,
                    body: "return await window.__linoAgent.execBatch([{op:'wait',until:'idle',timeout_ms:ms}]);",
                    arguments: ["ms": min(timeoutMs, 2500)]
                )
            default:
                _ = try await page.waitForNavigationReady(until: .interactive, timeoutMs: timeoutMs, throwOnTimeout: true)
            }
        } catch let agentError as AgentError {
            throw agentError
        } catch {
            throw AgentError(code: .navigationFailed, message: "Navigation failed: \(error.localizedDescription)")
        }
    }

    private func waitForNetworkIdle(page: BrowserPage, frameID: String?, timeoutMs: Int) async throws {
        let obs = AgentObservationService.shared
        await obs.ensureNetworkTrackerInstalled(on: page, frameID: frameID)
        let deadline = Date().addingTimeInterval(Double(max(200, timeoutMs)) / 1000.0)
        var quietStart: Date?

        while Date() < deadline {
            let inFlight = (try? await page.callPageJavaScript("return Number(window.__linoNetInFlight || 0);", frameID: frameID) as? Int) ?? 0
            if inFlight == 0 && !page.isLoading {
                if let qs = quietStart {
                    if Date().timeIntervalSince(qs) >= 0.25 {
                        _ = try? await obs.callWithRuntime(
                            on: page,
                            body: "return await window.__linoAgent.execBatch([{op:'wait',until:'idle',timeout_ms:400}]);",
                            frameID: frameID
                        )
                        return
                    }
                } else {
                    quietStart = Date()
                }
            } else {
                quietStart = nil
            }
            try? await Task.sleep(for: .milliseconds(50))
        }
        throw AgentError(code: .timeout, message: "wait(network_idle) timed out after \(timeoutMs)ms.")
    }

    private func waitForJSPredicate(page: BrowserPage, expression: String, frameID: String?, timeoutMs: Int) async throws {
        let deadline = Date().addingTimeInterval(Double(max(100, timeoutMs)) / 1000.0)
        let checkScript = "return Boolean(await (async () => { return (\(expression)); })());"
        while Date() < deadline {
            do {
                if let ok = try await page.callPageJavaScript(checkScript, frameID: frameID) as? Bool, ok {
                    return
                }
            } catch {
                if Self.isJavaScriptSyntaxError(error) {
                    throw AgentError(code: .invalidParams, message: "Invalid JS expression in wait(fn): \(error.localizedDescription)")
                }
            }
            try? await Task.sleep(for: .milliseconds(50))
        }
        throw AgentError(code: .timeout, message: "wait(fn) timed out after \(timeoutMs)ms.")
    }

    func buildObserveAfterNav(
        tab: Tab,
        session: AgentSessionState,
        tabManager: TabManager,
        mode: String,
        params: [String: Any]
    ) async throws -> [String: Any] {
        let store = AgentSessionStore.shared
        let obs = AgentObservationService.shared
        let sid = store.shortID(for: tab.id)
        switch mode {
        case "snapshot", "snap":
            let options = AgentSnapshotOptions(params: params)
            let snap = try await obs.captureSnapshot(tab: tab, session: session, tabManager: tabManager, options: options)
            session.storeSnapshot(snap, for: tab.id, frameID: snap.activeFrameID)
            return [
                "tab_id": tab.id.uuidString,
                "short_id": sid,
                "url": snap.url,
                "text": AgentSnapshotDiffer.formatFull(snap, maxChars: options.maxChars)
            ]
        case "read":
            return try await obs.performRead(tab: tab, session: session, tabManager: tabManager, params: params)
        default:
            return [
                "tab_id": tab.id.uuidString,
                "short_id": sid,
                "url": tab.url.absoluteString,
                "text": "@tab \(sid) | \(tab.title) | \(tab.url.absoluteString)"
            ]
        }
    }

    static func normalizeURL(_ input: String) -> URL? {
        let trimmed = input.trimmingCharacters(in: .whitespacesAndNewlines)
        if trimmed == "about:blank" {
            return URL(string: "about:blank")
        }
        if let direct = URL(string: trimmed), direct.scheme != nil {
            return direct
        }
        return URL(string: "https://\(trimmed)")
    }

    private static func isJavaScriptSyntaxError(_ error: Error) -> Bool {
        let nsError = error as NSError
        let msg = (nsError.userInfo["WKJavaScriptExceptionMessage"] as? String ?? error.localizedDescription).lowercased()
        return msg.contains("syntaxerror") || msg.contains("unexpected token") || msg.contains("unexpected keyword") || msg.contains("unexpected identifier") || msg.contains("expected ')'")
    }

    private func abortInterruptedBatchIfNeeded(tabID: UUID, page: BrowserPage, frameID: String?) async {
        guard let batchID = AgentDialogBroker.shared.consumeInterruptedBatch(for: tabID) else { return }
        _ = try? await page.callAgentJavaScript(
            "window.__linoAgentAbortedBatch = bid; return true;",
            arguments: ["bid": batchID],
            frameID: frameID
        )
    }

    // MARK: - Private Batch vs Dialog Race

    private enum BatchRaceOutcome {
        case completed([String: Any])
        case dialogPending(AgentPendingDialog, batchID: String)
        case navigationInterrupted
        case failed(Error)
    }

    private func runBatchRacingDialog(
        tabID: UUID,
        page: BrowserPage,
        steps: [[String: Any]],
        snapOpts: [String: Any],
        frameID: String
    ) async -> BatchRaceOutcome {
        let startNavGen = page.navigationGeneration
        let waiterID = UUID()
        let batchID = UUID().uuidString
        var optsWithBatch = snapOpts
        optsWithBatch["batchId"] = batchID

        return await withCheckedContinuation { outer in
            var finished = false
            let resolveOnce: (BatchRaceOutcome) -> Void = { outcome in
                guard !finished else { return }
                finished = true
                AgentDialogBroker.shared.cancelDialogWaiter(for: tabID, waiterID: waiterID)
                outer.resume(returning: outcome)
            }

            Task { @MainActor in
                let dialog = await withCheckedContinuation { (cont: CheckedContinuation<AgentPendingDialog?, Never>) in
                    AgentDialogBroker.shared.registerDialogWaiter(for: tabID, waiterID: waiterID, continuation: cont)
                }
                if let dialog {
                    resolveOnce(.dialogPending(dialog, batchID: batchID))
                }
            }

            Task { @MainActor in
                do {
                    let raw = try await AgentObservationService.shared.callWithRuntime(
                        on: page,
                        body: "return await window.__linoAgent.execAndSnap(steps, snapOpts);",
                        arguments: ["steps": steps, "snapOpts": optsWithBatch],
                        frameID: frameID
                    ) as? [String: Any] ?? [:]
                    resolveOnce(.completed(raw))
                } catch {
                    if page.navigationGeneration != startNavGen || page.isLoading {
                        resolveOnce(.navigationInterrupted)
                    } else {
                        resolveOnce(.failed(error))
                    }
                }
            }
        }
    }

    private func formatEvalResult(_ raw: Any?, maxChars: Int) -> String {
        guard let raw else { return "null" }
        let text: String
        if let str = raw as? String {
            text = str
        } else if JSONSerialization.isValidJSONObject(raw),
                  let data = try? JSONSerialization.data(withJSONObject: raw, options: [.sortedKeys]),
                  let json = String(data: data, encoding: .utf8)
        {
            text = json
        } else {
            text = String(describing: raw)
        }
        if text.count > maxChars, maxChars > 32 {
            return String(text.prefix(maxChars - 16)) + "\n...[truncated]"
        }
        return text
    }
}
