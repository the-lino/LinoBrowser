import AppKit
import Foundation

@MainActor
final class AgentObservationService {
    static let shared = AgentObservationService()

    private init() {}

    // MARK: - Runtime Bridge

    /// Executes `body` assuming `window.__linoAgent` v5 is already pre-injected via `WKUserScript`.
    /// Falls back to on-the-fly injection for legacy tabs or late-loaded subframes.
    func callWithRuntime(
        on page: BrowserPage,
        body: String,
        arguments: [String: Any] = [:],
        frameID: String? = nil
    ) async throws -> Any? {
        page.ensureAgentRuntimeInstalled()
        let guarded = """
        if (!(window.__linoAgent && window.__linoAgent.version === 5)) {
            return { __linoNeedsInject: true };
        }
        \(body)
        """
        do {
            let first = try await page.callAgentJavaScript(guarded, arguments: arguments, frameID: frameID)
            if let dict = first as? [String: Any], (dict["__linoNeedsInject"] as? Bool) == true {
                guard let source = AgentRuntimeScriptStore.runtimeSource() else {
                    throw AgentError(code: .executionFailed, message: "agent-runtime.js missing from bundle.")
                }
                _ = try await page.callAgentJavaScript(source, frameID: frameID)
                return try await page.callAgentJavaScript(body, arguments: arguments, frameID: frameID)
            }
            return first
        } catch let agentError as AgentError {
            throw agentError
        } catch {
            if let frameID, !frameID.isEmpty, frameID != "main" {
                let desc = error.localizedDescription.lowercased()
                if desc.contains("frame") || desc.contains("invalid") || desc.contains("target") {
                    throw AgentError(
                        code: .frameNotFound,
                        message: "Frame '\(frameID)' is no longer valid (it may have navigated). Call frames to refresh."
                    )
                }
            }
            throw error
        }
    }

    // MARK: - Snapshot & Diff

    func captureSnapshot(
        tab: Tab,
        session: AgentSessionState,
        tabManager: TabManager,
        options: AgentSnapshotOptions
    ) async throws -> AgentPageSnapshot {
        guard let page = AgentSessionStore.shared.ensurePageReady(for: tab, tabManager: tabManager) else {
            throw AgentError(code: .executionFailed, message: "Page unavailable.")
        }
        tab.isAgentControlled = true
        AgentActivityTracker.shared.markTabActive(tab.id)
        page.ensureOffscreenViewportIfNeeded()

        let resolvedFrame = options.frameID ?? session.activeFrameID(for: tab.id)
        let raw = try await callWithRuntime(
            on: page,
            body: "return window.__linoAgent.snapshot(opts);",
            arguments: ["opts": options.toJSOptions()],
            frameID: resolvedFrame
        ) as? [String: Any] ?? [:]

        let frames = page.listAgentFrames()
        let alerts = AgentDialogBroker.shared.consumeRecentAlerts(for: tab.id)
        let pendingDialog = AgentDialogBroker.shared.pendingDialog(for: tab.id)

        guard let snapshot = AgentPageSnapshot(
            tabShortID: AgentSessionStore.shared.shortID(for: tab.id),
            activeFrameID: resolvedFrame,
            dictionary: raw,
            frames: frames,
            alerts: alerts,
            pendingDialog: pendingDialog
        ) else {
            throw AgentError(code: .executionFailed, message: "Failed to parse page snapshot.")
        }
        return snapshot
    }

    func handleSnapshot(
        session: AgentSessionState,
        params: [String: Any],
        tabManager: TabManager,
        diff: Bool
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

        return try await store.tabQueue.withLock(for: tab.id) {
            AgentActivityTracker.shared.beginOperation(for: tab.id, status: "Inspecting…", agentLabel: session.displayLabel)
            defer { AgentActivityTracker.shared.endOperation(for: tab.id) }

            let options = AgentSnapshotOptions(params: params)
            let resolvedFrame = options.frameID ?? session.activeFrameID(for: tab.id)
            let previous = diff ? session.snapshot(for: tab.id, frameID: resolvedFrame) : nil
            let current = try await captureSnapshot(tab: tab, session: session, tabManager: tabManager, options: options)
            session.storeSnapshot(current, for: tab.id, frameID: resolvedFrame)

            let text = diff
                ? AgentSnapshotDiffer.formatDiff(previous: previous, current: current, maxChars: options.outPath != nil ? 200_000 : options.maxChars)
                : AgentSnapshotDiffer.formatFull(current, maxChars: options.outPath != nil ? 200_000 : options.maxChars)

            if let outPath = options.outPath {
                let outURL = try AgentFilePathPolicy.validateOutputURL(outPath)
                try text.write(to: outURL, atomically: true, encoding: .utf8)
                let lineCount = text.split(separator: "\n", omittingEmptySubsequences: false).count
                return [
                    "path": outURL.path,
                    "bytes": text.utf8.count,
                    "lines": lineCount,
                    "url": current.url,
                    "tab_id": tab.id.uuidString,
                    "short_id": store.shortID(for: tab.id),
                    "frame": resolvedFrame,
                    "text": "Saved snapshot (\(lineCount) lines, \(text.utf8.count) bytes) to \(outURL.path)"
                ]
            }

            var out: [String: Any] = [
                "text": text,
                "url": current.url,
                "tab_id": tab.id.uuidString,
                "short_id": store.shortID(for: tab.id),
                "frame": resolvedFrame
            ]
            if let pending = current.pendingDialog {
                out["pending_dialog"] = pending.toDictionary()
            }
            return out
        }
    }

    // MARK: - Read

    func handleRead(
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
        return try await store.tabQueue.withLock(for: tab.id) {
            AgentActivityTracker.shared.beginOperation(for: tab.id, status: "Reading…", agentLabel: session.displayLabel)
            defer { AgentActivityTracker.shared.endOperation(for: tab.id) }
            return try await performRead(tab: tab, session: session, tabManager: tabManager, params: params)
        }
    }

    func performRead(
        tab: Tab,
        session: AgentSessionState,
        tabManager: TabManager,
        params: [String: Any]
    ) async throws -> [String: Any] {
        guard let page = AgentSessionStore.shared.ensurePageReady(for: tab, tabManager: tabManager) else {
            throw AgentError(code: .executionFailed, message: "Page unavailable.")
        }
        tab.isAgentControlled = true
        AgentActivityTracker.shared.markTabActive(tab.id)
        page.ensureOffscreenViewportIfNeeded()

        let readOpts = AgentReadOptions(params: params)
        let resolvedFrame = readOpts.frameID ?? session.activeFrameID(for: tab.id)
        var jsOpts = readOpts.toJSOptions()
        if readOpts.outPath != nil {
            jsOpts["maxChars"] = 200_000
        }
        let raw = try await callWithRuntime(
            on: page,
            body: "return window.__linoAgent.read(opts);",
            arguments: ["opts": jsOpts],
            frameID: resolvedFrame
        ) as? [String: Any]

        let title = raw?["title"] as? String ?? tab.title
        let url = raw?["url"] as? String ?? tab.url.absoluteString
        let body = raw?["text"] as? String ?? ""
        let sid = AgentSessionStore.shared.shortID(for: tab.id)
        let frameNote = resolvedFrame != "main" ? " [frame=\(resolvedFrame)]" : ""
        let header = "@tab \(sid) | \(title) | \(url)\(frameNote)\n"
        let fullText = header + body

        if let outPath = readOpts.outPath {
            let outURL = try AgentFilePathPolicy.validateOutputURL(outPath)
            try fullText.write(to: outURL, atomically: true, encoding: .utf8)
            return [
                "path": outURL.path,
                "bytes": fullText.utf8.count,
                "url": url,
                "tab_id": tab.id.uuidString,
                "short_id": sid,
                "frame": resolvedFrame,
                "text": "Saved page text (\(fullText.utf8.count) bytes) to \(outURL.path)"
            ]
        }

        return [
            "text": fullText,
            "url": url,
            "tab_id": tab.id.uuidString,
            "short_id": sid,
            "frame": resolvedFrame,
            "total_chars": raw?["totalChars"] as? Int ?? body.count,
            "truncated": raw?["truncated"] as? Bool ?? false
        ]
    }

    // MARK: - Precision Get (un-truncated element inspection)

    func handleGet(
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

        var targetSpec: [String: Any] = [:]
        if let ref = params["ref"] as? String, !ref.isEmpty { targetSpec["ref"] = ref }
        if let sel = params["selector"] as? String, !sel.isEmpty { targetSpec["selector"] = sel }
        var findDict: [String: Any] = [:]
        for key in ["role", "name", "text", "label", "placeholder", "testid"] {
            if let v = params[key] as? String, !v.isEmpty { findDict[key] = v }
        }
        if !findDict.isEmpty { targetSpec["find"] = findDict }
        guard !targetSpec.isEmpty else {
            throw AgentError(code: .invalidParams, message: "Missing target ('ref', 'selector', or locator fields) for get.")
        }

        return try await store.tabQueue.withLock(for: tab.id) {
            AgentActivityTracker.shared.beginOperation(for: tab.id, status: "Inspecting…", agentLabel: session.displayLabel)
            defer { AgentActivityTracker.shared.endOperation(for: tab.id) }
            guard let page = store.ensurePageReady(for: tab, tabManager: tabManager) else {
                throw AgentError(code: .executionFailed, message: "Page unavailable.")
            }
            tab.isAgentControlled = true
            page.ensureOffscreenViewportIfNeeded()

            let resolvedFrame = (params["frame"] as? String) ?? session.activeFrameID(for: tab.id)
            let info = try await callWithRuntime(
                on: page,
                body: "return window.__linoAgent.getInfo(target);",
                arguments: ["target": targetSpec],
                frameID: resolvedFrame
            ) as? [String: Any] ?? [:]

            let formatted: String
            if JSONSerialization.isValidJSONObject(info),
               let data = try? JSONSerialization.data(withJSONObject: info, options: [.prettyPrinted, .sortedKeys]),
               let json = String(data: data, encoding: .utf8)
            {
                formatted = json
            } else {
                formatted = String(describing: info)
            }
            return ["element": info, "text": formatted, "frame": resolvedFrame]
        }
    }

    // MARK: - Screenshot (Set-of-Marks --annotate, element --scope, --full-page)

    func handleScreenshot(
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

        return try await store.tabQueue.withLock(for: tab.id) {
            AgentActivityTracker.shared.beginOperation(for: tab.id, status: "Capturing…", agentLabel: session.displayLabel)
            defer { AgentActivityTracker.shared.endOperation(for: tab.id) }

            guard let page = store.ensurePageReady(for: tab, tabManager: tabManager) else {
                throw AgentError(code: .executionFailed, message: "Page unavailable.")
            }
            tab.isAgentControlled = true
            page.ensureOffscreenViewportIfNeeded()
            if tab.isAgentLiteMode {
                await upgradeTabToFullModeIfNeeded(tab: tab, waitForReload: true)
            }

            let annotate = (params["annotate"] as? Bool) ?? false
            let fullPage = (params["full_page"] as? Bool) ?? false
            let scope = (params["scope"] as? String)?.trimmingCharacters(in: .whitespacesAndNewlines)
            let maxWidth = max(320, min((params["max_width"] as? Int) ?? 1024, 2400))
            let validatedOutURL: URL? = try (params["out"] as? String).flatMap { raw in
                let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
                return trimmed.isEmpty ? nil : try AgentFilePathPolicy.validateOutputURL(trimmed)
            }
            var annotatedCount = 0

            // Resolve optional element-scoped rect (clamped to visible viewport)
            var captureRect: CGRect?
            if let scope, !scope.isEmpty {
                let rawRect = try await callWithRuntime(
                    on: page,
                    body: "return window.__linoAgent.getElementRect(scope);",
                    arguments: ["scope": scope],
                    frameID: "main"
                ) as? [String: Any]
                if let rawRect,
                   let x = (rawRect["x"] as? NSNumber)?.doubleValue,
                   let y = (rawRect["y"] as? NSNumber)?.doubleValue,
                   let w = (rawRect["width"] as? NSNumber)?.doubleValue,
                   let h = (rawRect["height"] as? NSNumber)?.doubleValue,
                   w >= 1, h >= 1
                {
                    captureRect = CGRect(x: x, y: y, width: w, height: h)
                }
            }

            if annotate {
                let res = try? await callWithRuntime(
                    on: page,
                    body: "return window.__linoAgent.annotate({});",
                    frameID: "main"
                ) as? [String: Any]
                annotatedCount = res?["annotated"] as? Int ?? 0
                try? await Task.sleep(for: .milliseconds(35))
            }

            let data: Data
            do {
                if fullPage, captureRect == nil {
                    data = try await captureFullPageStitchedJPEG(page: page, maxWidth: CGFloat(maxWidth))
                } else {
                    data = try await captureCompressedJPEG(page: page, maxWidth: CGFloat(maxWidth), rect: captureRect)
                }
            } catch {
                if annotate {
                    _ = try? await callWithRuntime(on: page, body: "return window.__linoAgent.clearAnnotations();", frameID: "main")
                }
                throw error
            }

            if annotate {
                _ = try? await callWithRuntime(on: page, body: "return window.__linoAgent.clearAnnotations();", frameID: "main")
            }

            var notes: [String] = []
            if annotate { notes.append("annotated=\(annotatedCount) refs") }
            if fullPage, captureRect == nil { notes.append("full_page") }
            if let scope, !scope.isEmpty { notes.append("scope=\(scope)") }
            let noteStr = notes.isEmpty ? "" : ", \(notes.joined(separator: ", "))"

            if let outURL = validatedOutURL {
                try data.write(to: outURL)
                return [
                    "path": outURL.path,
                    "bytes": data.count,
                    "annotated": annotatedCount,
                    "text": "Saved screenshot (\(data.count) bytes\(noteStr)) to \(outURL.path)"
                ]
            }

            return [
                "mime": "image/jpeg",
                "base64": data.base64EncodedString(),
                "bytes": data.count,
                "annotated": annotatedCount,
                "text": "Captured JPEG screenshot (\(data.count) bytes, maxWidth=\(maxWidth)\(noteStr))"
            ]
        }
    }

    // MARK: - Semantic Find

    func handleFind(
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

        var query: [String: Any] = [:]
        for key in ["role", "name", "text", "label", "placeholder", "testid"] {
            if let v = params[key] as? String, !v.isEmpty {
                query[key] = v
            }
        }
        if let limit = params["limit"] as? Int {
            query["limit"] = max(1, min(limit, 40))
        }
        guard !query.isEmpty else {
            throw AgentError(code: .invalidParams, message: "Provide at least one locator field: role, name, text, label, placeholder, or testid.")
        }

        return try await store.tabQueue.withLock(for: tab.id) {
            AgentActivityTracker.shared.beginOperation(for: tab.id, status: "Searching…", agentLabel: session.displayLabel)
            defer { AgentActivityTracker.shared.endOperation(for: tab.id) }

            guard let page = store.ensurePageReady(for: tab, tabManager: tabManager) else {
                throw AgentError(code: .executionFailed, message: "Page unavailable.")
            }
            tab.isAgentControlled = true
            page.ensureOffscreenViewportIfNeeded()

            let resolvedFrame = (params["frame"] as? String) ?? session.activeFrameID(for: tab.id)
            let raw = try await callWithRuntime(
                on: page,
                body: "return window.__linoAgent.find(query);",
                arguments: ["query": query],
                frameID: resolvedFrame
            ) as? [String: Any] ?? [:]

            let total = raw["total"] as? Int ?? 0
            let matches = raw["matches"] as? [[String: Any]] ?? []
            if matches.isEmpty {
                return ["total": 0, "matches": [], "text": "(no matching elements)"]
            }

            let lines = matches.map { m -> String in
                let ref = m["ref"] as? String ?? ""
                let role = m["role"] as? String ?? "el"
                let name = m["name"] as? String ?? ""
                let href = m["href"] as? String
                var parts = [ref, role]
                if !name.isEmpty { parts.append("\"\(name)\"") }
                if let href, !href.isEmpty { parts.append(href) }
                return parts.joined(separator: " ")
            }
            let header = "Found \(total) match\(total == 1 ? "" : "es") (showing \(matches.count)):"
            return [
                "total": total,
                "matches": matches,
                "text": ([header] + lines).joined(separator: "\n")
            ]
        }
    }

    // MARK: - Frames

    func handleFrameList(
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
        let active = session.activeFrameID(for: tab.id)
        let frames = page.listAgentFrames()
        let lines = frames.map { f in
            let mark = f.frameID == active ? "*" : " "
            let titlePart = f.title.isEmpty ? "" : " | \(f.title)"
            return "\(mark)\(f.frameID)\(titlePart) | \(f.url)"
        }
        return [
            "active_frame": active,
            "frames": frames.map { $0.toDictionary() },
            "text": lines.joined(separator: "\n")
        ]
    }

    // MARK: - Upgraded Console & Network Diagnostics

    func handleLogs(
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
        return try await store.tabQueue.withLock(for: tab.id) {
            guard let page = store.ensurePageReady(for: tab, tabManager: tabManager) else {
                throw AgentError(code: .executionFailed, message: "Page unavailable.")
            }
            let logOpts = AgentLogOptions(params: params)
            let resolvedFrame = logOpts.frameID ?? session.activeFrameID(for: tab.id)

            if let enable = logOpts.enable {
                if enable {
                    try await installPageLogger(on: page, frameID: resolvedFrame)
                    return ["text": "Diagnostics logging enabled for tab \(store.shortID(for: tab.id)) [frame=\(resolvedFrame)]."]
                } else {
                    _ = try? await page.callPageJavaScript("window.__linoAgentLogEnabled = false; return true;", frameID: resolvedFrame)
                    return ["text": "Diagnostics logging disabled for tab \(store.shortID(for: tab.id)) [frame=\(resolvedFrame)]."]
                }
            }

            try await installPageLogger(on: page, frameID: resolvedFrame)
            let queryScript = """
            const all = (window.__linoAgentLogs || []).slice();
            if (clear) window.__linoAgentLogs = [];
            return all.filter(entry => {
                if (level && level !== 'all' && entry.level !== level) return false;
                if (kind && kind !== 'all') {
                    if (kind === 'error' && entry.level !== 'error') return false;
                    if (kind !== 'error' && entry.kind !== kind) return false;
                }
                if (filter && !entry.text.toLowerCase().includes(filter.toLowerCase())) return false;
                return true;
            });
            """
            let rawEntries = (try? await page.callPageJavaScript(
                queryScript,
                arguments: [
                    "clear": logOpts.clear,
                    "level": logOpts.level ?? "all",
                    "kind": logOpts.kind ?? "all",
                    "filter": logOpts.filter ?? ""
                ],
                frameID: resolvedFrame
            ) as? [[String: Any]]) ?? []

            let lines = rawEntries.map { e -> String in
                let kind = e["kind"] as? String ?? "log"
                let level = e["level"] as? String ?? "info"
                let text = e["text"] as? String ?? ""
                return "[\(kind):\(level)] \(text)"
            }
            return [
                "logs": rawEntries,
                "count": rawEntries.count,
                "text": lines.isEmpty ? "(no captured console/network entries)" : lines.joined(separator: "\n")
            ]
        }
    }

    // MARK: - Lightweight Network In-Flight Tracker (for wait(network_idle))

    func ensureNetworkTrackerInstalled(on page: BrowserPage, frameID: String?) async {
        let script = """
        if (window.__linoNetTrackerInstalled) return true;
        window.__linoNetTrackerInstalled = true;
        window.__linoNetInFlight = 0;
        const origFetch = window.fetch;
        if (origFetch) {
            window.fetch = async function() {
                window.__linoNetInFlight = (window.__linoNetInFlight || 0) + 1;
                try { return await origFetch.apply(this, arguments); }
                finally { window.__linoNetInFlight = Math.max(0, (window.__linoNetInFlight || 1) - 1); }
            };
        }
        if (window.XMLHttpRequest && XMLHttpRequest.prototype) {
            const origSend = XMLHttpRequest.prototype.send;
            XMLHttpRequest.prototype.send = function() {
                window.__linoNetInFlight = (window.__linoNetInFlight || 0) + 1;
                let done = false;
                const dec = () => {
                    if (done) return;
                    done = true;
                    window.__linoNetInFlight = Math.max(0, (window.__linoNetInFlight || 1) - 1);
                };
                this.addEventListener('loadend', dec, { once: true });
                this.addEventListener('error', dec, { once: true });
                this.addEventListener('abort', dec, { once: true });
                return origSend.apply(this, arguments);
            };
        }
        return true;
        """
        _ = try? await page.callPageJavaScript(script, frameID: frameID)
    }

    // MARK: - Downloads Awareness

    func handleDownloads(params: [String: Any]) throws -> [String: Any] {
        guard let dm = AgentBrowserHostRegistry.shared.downloadManager else {
            return ["downloads": [], "text": "(download manager unavailable)"]
        }
        let limit = max(1, min((params["limit"] as? Int) ?? 15, 50))
        var seen: Set<UUID> = []
        var combined: [Download] = []
        for dl in dm.activeDownloads + dm.recentDownloads where seen.insert(dl.id).inserted {
            combined.append(dl)
            if combined.count >= limit { break }
        }

        let items: [[String: Any]] = combined.map { dl in
            var dict: [String: Any] = [
                "id": dl.id.uuidString,
                "file_name": dl.fileName,
                "status": dl.status.rawValue,
                "progress": Int((dl.progress * 100).rounded()),
                "bytes": dl.downloadedBytes,
                "total_bytes": dl.fileSize,
                "url": dl.originalURLString
            ]
            if let path = dl.destinationURL?.path { dict["path"] = path }
            if let err = dl.error { dict["error"] = err }
            return dict
        }

        let lines = combined.map { dl -> String in
            let pct = Int((dl.progress * 100).rounded())
            let pathPart = dl.destinationURL.map { " -> \($0.path)" } ?? ""
            let errPart = dl.error.map { " (\($0))" } ?? ""
            return "[\(dl.status.rawValue) \(pct)%] \(dl.fileName)\(pathPart)\(errPart)"
        }
        return [
            "downloads": items,
            "count": items.count,
            "text": lines.isEmpty ? "(no active or recent downloads)" : lines.joined(separator: "\n")
        ]
    }

    // MARK: - Helpers

    func upgradeTabToFullModeIfNeeded(tab: Tab, waitForReload: Bool) async {
        guard tab.isAgentLiteMode else { return }
        tab.isAgentLiteMode = false
        guard let page = tab.browserPage else { return }
        await page.setLiteResourceBlocking(false)
        page.reload()
        if waitForReload {
            _ = try? await page.waitForNavigationFinish(timeoutMs: 10_000)
        }
    }

    /// True full-page screenshot via scroll-and-stitch (works cleanly for both offscreen and onscreen WKWebViews
    /// without resizing live user windows). Clamped to max 6000px height / 8 tiles, restoring scrollY afterwards.
    func captureFullPageStitchedJPEG(page: BrowserPage, maxWidth: CGFloat) async throws -> Data {
        let metrics = (try? await callWithRuntime(
            on: page,
            body: "return window.__linoAgent.getScrollMetrics();",
            frameID: "main"
        ) as? [String: Any]) ?? [:]
        let origY = (metrics["scrollY"] as? NSNumber)?.intValue ?? 0
        let vh = max(200, (metrics["vh"] as? NSNumber)?.intValue ?? 800)
        let scrollHeight = max(vh, min((metrics["scrollHeight"] as? NSNumber)?.intValue ?? vh, 6000))

        if scrollHeight <= vh + 4 {
            return try await captureCompressedJPEG(page: page, maxWidth: maxWidth, rect: nil)
        }

        var tiles: [(image: NSImage, cropTopPx: CGFloat, drawHeightPx: CGFloat)] = []
        var offsetY = 0
        let maxTiles = 8
        var tileCount = 0

        defer {
            Task { @MainActor in
                _ = try? await self.callWithRuntime(
                    on: page,
                    body: "return window.__linoAgent.setScrollY(y);",
                    arguments: ["y": origY],
                    frameID: "main"
                )
            }
        }

        while offsetY < scrollHeight && tileCount < maxTiles {
            let actualY = (try? await callWithRuntime(
                on: page,
                body: "return window.__linoAgent.setScrollY(y);",
                arguments: ["y": offsetY],
                frameID: "main"
            ) as? NSNumber)?.intValue ?? offsetY
            try? await Task.sleep(for: .milliseconds(30))

            let tileImg = try await captureRawNSImage(page: page, maxWidth: maxWidth, rect: nil)
            let scaleY = tileImg.size.height / CGFloat(vh)
            let overlapDoc = max(0, offsetY - actualY)
            let remainingDoc = min(vh - overlapDoc, scrollHeight - offsetY)
            if remainingDoc <= 0 { break }
            tiles.append((
                image: tileImg,
                cropTopPx: CGFloat(overlapDoc) * scaleY,
                drawHeightPx: CGFloat(remainingDoc) * scaleY
            ))
            offsetY += remainingDoc
            tileCount += 1
        }

        guard let first = tiles.first else {
            return try await captureCompressedJPEG(page: page, maxWidth: maxWidth, rect: nil)
        }

        let totalWidth = first.image.size.width
        let totalHeight = tiles.reduce(CGFloat(0)) { $0 + $1.drawHeightPx }
        guard totalWidth >= 1, totalHeight >= 1,
              let rep = NSBitmapImageRep(
                  bitmapDataPlanes: nil,
                  pixelsWide: Int(totalWidth.rounded()),
                  pixelsHigh: Int(totalHeight.rounded()),
                  bitsPerSample: 8,
                  samplesPerPixel: 4,
                  hasAlpha: true,
                  isPlanar: false,
                  colorSpaceName: .deviceRGB,
                  bytesPerRow: 0,
                  bitsPerPixel: 0
              )
        else {
            return try await captureCompressedJPEG(page: page, maxWidth: maxWidth, rect: nil)
        }

        NSGraphicsContext.saveGraphicsState()
        if let ctx = NSGraphicsContext(bitmapImageRep: rep) {
            NSGraphicsContext.current = ctx
            // AppKit bitmap coordinates have y=0 at bottom; place tile 0 at top
            var cursorTop = totalHeight
            for tile in tiles {
                let drawH = tile.drawHeightPx
                cursorTop -= drawH
                let imgH = tile.image.size.height
                let srcY = max(0, imgH - tile.cropTopPx - drawH)
                let srcRect = NSRect(x: 0, y: srcY, width: tile.image.size.width, height: drawH)
                let dstRect = NSRect(x: 0, y: cursorTop, width: totalWidth, height: drawH)
                tile.image.draw(in: dstRect, from: srcRect, operation: .copy, fraction: 1.0)
            }
            ctx.flushGraphics()
        }
        NSGraphicsContext.restoreGraphicsState()

        guard let jpeg = rep.representation(using: .jpeg, properties: [.compressionFactor: 0.68]) else {
            throw AgentError(code: .executionFailed, message: "Full-page screenshot encoding failed.")
        }
        return jpeg
    }

    private func captureRawNSImage(page: BrowserPage, maxWidth: CGFloat, rect: CGRect? = nil) async throws -> NSImage {
        try await withCheckedThrowingContinuation { continuation in
            let config = BrowserSnapshotConfiguration(
                rect: rect,
                afterScreenUpdates: true,
                snapshotWidth: NSNumber(value: Double(maxWidth))
            )
            page.takeSnapshot(configuration: config) { image, error in
                if let error {
                    continuation.resume(throwing: error)
                    return
                }
                guard let image else {
                    continuation.resume(throwing: AgentError(code: .executionFailed, message: "Screenshot returned empty image."))
                    return
                }
                continuation.resume(returning: image)
            }
        }
    }

    private func captureCompressedJPEG(page: BrowserPage, maxWidth: CGFloat, rect: CGRect? = nil) async throws -> Data {
        let image = try await captureRawNSImage(page: page, maxWidth: maxWidth, rect: rect)
        guard let tiff = image.tiffRepresentation,
              let bitmap = NSBitmapImageRep(data: tiff),
              let jpeg = bitmap.representation(using: .jpeg, properties: [.compressionFactor: 0.68])
        else {
            throw AgentError(code: .executionFailed, message: "Screenshot encoding failed.")
        }
        return jpeg
    }

    private func installPageLogger(on page: BrowserPage, frameID: String?) async throws {
        let script = """
        window.__linoAgentLogEnabled = true;
        if (window.__linoAgentLoggerInstalledV2) return true;
        window.__linoAgentLoggerInstalledV2 = true;
        window.__linoAgentLogs = window.__linoAgentLogs || [];

        function formatArg(a) {
            if (a === null) return 'null';
            if (a === undefined) return 'undefined';
            if (typeof a === 'string') return a;
            if (a instanceof Error) return a.message || String(a);
            try { return JSON.stringify(a); } catch (_) { return String(a); }
        }

        function sanitizeURL(raw) {
            try {
                const u = new URL(String(raw), location.href);
                ['token','access_token','api_key','apikey','key','secret','password','auth'].forEach(k => {
                    if (u.searchParams.has(k)) u.searchParams.set(k, '***');
                });
                return u.pathname + u.search;
            } catch (_) {
                return String(raw || '').slice(0, 180);
            }
        }

        function pushLog(kind, level, msg) {
            if (!window.__linoAgentLogEnabled) return;
            window.__linoAgentLogs.push({
                ts: Date.now(),
                kind,
                level,
                text: String(msg).slice(0, 320)
            });
            if (window.__linoAgentLogs.length > 200) {
                window.__linoAgentLogs.shift();
            }
        }

        const origErr = console.error;
        console.error = function(...args) {
            pushLog('console', 'error', args.map(formatArg).join(' '));
            return origErr.apply(this, args);
        };
        const origWarn = console.warn;
        console.warn = function(...args) {
            pushLog('console', 'warn', args.map(formatArg).join(' '));
            return origWarn.apply(this, args);
        };
        const origLog = console.log;
        console.log = function(...args) {
            pushLog('console', 'info', args.map(formatArg).join(' '));
            return origLog.apply(this, args);
        };

        window.addEventListener('error', e => pushLog('console', 'error', 'uncaught: ' + (e.message || e.type)));
        window.addEventListener('unhandledrejection', e => pushLog('console', 'error', 'rejection: ' + formatArg(e.reason)));

        const origFetch = window.fetch;
        if (origFetch) {
            window.fetch = async function(input, init) {
                const start = performance.now();
                const url = sanitizeURL(typeof input === 'string' ? input : (input && input.url ? input.url : input));
                const method = String((init && init.method) || (input && input.method) || 'GET').toUpperCase();
                try {
                    const res = await origFetch.apply(this, arguments);
                    const ms = Math.round(performance.now() - start);
                    const lvl = res.status >= 400 ? 'error' : 'info';
                    pushLog('network', lvl, method + ' ' + res.status + ' ' + url + ' (' + ms + 'ms)');
                    return res;
                } catch (err) {
                    const ms = Math.round(performance.now() - start);
                    pushLog('network', 'error', method + ' ERR ' + url + ' (' + ms + 'ms): ' + formatArg(err));
                    throw err;
                }
            };
        }

        if (window.XMLHttpRequest && XMLHttpRequest.prototype) {
            const origOpen = XMLHttpRequest.prototype.open;
            const origSend = XMLHttpRequest.prototype.send;
            XMLHttpRequest.prototype.open = function(method, url) {
                this.__linoNet = { method: String(method || 'GET').toUpperCase(), url: sanitizeURL(url) };
                return origOpen.apply(this, arguments);
            };
            XMLHttpRequest.prototype.send = function() {
                const meta = this.__linoNet;
                const start = performance.now();
                if (meta) {
                    this.addEventListener('loadend', () => {
                        const ms = Math.round(performance.now() - start);
                        const status = this.status || 0;
                        const lvl = (status === 0 || status >= 400) ? 'error' : 'info';
                        pushLog('network', lvl, meta.method + ' ' + status + ' ' + meta.url + ' (' + ms + 'ms)');
                    }, { once: true });
                }
                return origSend.apply(this, arguments);
            };
        }
        return true;
        """
        _ = try await page.callPageJavaScript(script, frameID: frameID)
    }
}
