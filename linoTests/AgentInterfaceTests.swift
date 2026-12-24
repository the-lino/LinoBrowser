import AppKit
import Foundation
@testable import Lino
import Testing

struct AgentInterfaceTests {
    @Test func snapshotDifferFormatsHybridSemanticTreeAndLineSafeTruncation() {
        let snap = AgentPageSnapshot(
            tabShortID: "t_1a2b3c",
            url: "https://shop.example/cart",
            title: "Shopping Cart",
            width: 1280,
            height: 800,
            scrollY: 0,
            scrollHeight: 1600,
            belowFoldCount: 4,
            hasActiveModal: false,
            nodes: [
                AgentSnapshotNode(role: "main", depth: 0),
                AgentSnapshotNode(role: "hdg", name: "Your Cart", depth: 1, level: 1),
                AgentSnapshotNode(role: "group", depth: 1),
                AgentSnapshotNode(role: "txt", name: "MacBook Air · $1,299 · In Stock", depth: 2),
                AgentSnapshotNode(ref: "e1", role: "inp", name: "Quantity", depth: 2, type: "number", value: "1"),
                AgentSnapshotNode(ref: "e2", role: "btn", name: "Remove", depth: 2),
                AgentSnapshotNode(ref: "e3", role: "btn", name: "Checkout", depth: 1),
                AgentSnapshotNode(role: "iframe", name: "Stripe", depth: 1, frameID: "f1", origin: "https://js.stripe.com")
            ],
            collapsedRegions: [
                AgentCollapsedRegion(region: "nav", summary: "18 links", scopeHint: "nav")
            ],
            frames: [
                AgentFrameSummary(frameID: "main", url: "https://shop.example/cart", title: "Shopping Cart", origin: "https://shop.example", isMain: true),
                AgentFrameSummary(frameID: "f1", url: "https://js.stripe.com/pay", title: "Stripe", origin: "https://js.stripe.com", isMain: false)
            ]
        )

        let fullText = AgentSnapshotDiffer.formatFull(snap)
        #expect(fullText.contains("@tab t_1a2b3c | Shopping Cart | https://shop.example/cart"))
        #expect(fullText.contains("nav [collapsed: 18 links — scope=\"nav\" to expand]"))
        #expect(fullText.contains("  h1 \"Your Cart\""))
        #expect(fullText.contains("    txt \"MacBook Air · $1,299 · In Stock\""))
        #expect(fullText.contains("    e1 inp[number] \"Quantity\" =\"1\""))
        #expect(fullText.contains("  iframe[f1] \"Stripe\" (https://js.stripe.com)"))
        #expect(fullText.contains("+4 below fold"))
        #expect(fullText.contains("frames: f1"))

        // Line-safe truncation must never slice inside a node line
        let tight = AgentSnapshotDiffer.formatFull(snap, maxChars: 270)
        #expect(tight.contains("...[budget reached:"))
        for line in tight.split(separator: "\n") {
            let quoteCount = line.filter { $0 == "\"" }.count
            #expect(quoteCount % 2 == 0)
        }
    }

    @Test func snapshotDifferHandlesIncrementalDiffQueryHashAndPathChanges() {
        let prev = AgentPageSnapshot(
            tabShortID: "t_1a2b3c",
            url: "https://example.com/login?step=1",
            title: "Login",
            width: 1280,
            height: 800,
            scrollY: 0,
            scrollHeight: 800,
            nodes: [
                AgentSnapshotNode(ref: "e1", role: "inp", name: "Email", type: "email", value: ""),
                AgentSnapshotNode(ref: "e2", role: "inp", name: "Password", type: "password", value: ""),
                AgentSnapshotNode(ref: "e3", role: "btn", name: "Sign in"),
                AgentSnapshotNode(ref: "e4", role: "chk", name: "Remember", checked: false),
                AgentSnapshotNode(ref: "e5", role: "lnk", name: "Help", href: "/help")
            ]
        )

        // Same origin+path (query changed) + small DOM update -> stays incremental diff!
        let curr = AgentPageSnapshot(
            tabShortID: "t_1a2b3c",
            url: "https://example.com/login?step=2",
            title: "Login",
            width: 1280,
            height: 800,
            scrollY: 0,
            scrollHeight: 800,
            nodes: [
                AgentSnapshotNode(ref: "e1", role: "inp", name: "Email", type: "email", value: "a@b.com"),
                AgentSnapshotNode(ref: "e2", role: "inp", name: "Password", type: "password", value: ""),
                AgentSnapshotNode(ref: "e3", role: "btn", name: "Sign in"),
                AgentSnapshotNode(ref: "e4", role: "chk", name: "Remember", checked: true),
                AgentSnapshotNode(ref: "e5", role: "lnk", name: "Help", href: "/help"),
                AgentSnapshotNode(role: "alrt", name: "Check email")
            ]
        )

        let diffText = AgentSnapshotDiffer.formatDiff(
            previous: prev,
            current: curr,
            headerPrefix: "ok 12ms (1 step)",
            openedTabShortID: "t_998877"
        )
        #expect(diffText.contains("ok 12ms (1 step) | opened_tab=t_998877"))
        #expect(diffText.contains("~e1 =\"a@b.com\""))
        #expect(diffText.contains("~e4 checked"))
        #expect(diffText.contains("+alrt \"Check email\""))
        #expect(!diffText.contains("e2 inp"))
        #expect(!diffText.contains("e3 btn"))

        // Different path -> falls back to full compact snapshot
        let nextPage = AgentPageSnapshot(
            tabShortID: "t_1a2b3c",
            url: "https://example.com/dashboard",
            title: "Dashboard",
            width: 1280,
            height: 800,
            scrollY: 0,
            scrollHeight: 800,
            nodes: [AgentSnapshotNode(role: "hdg", name: "Welcome", level: 1)]
        )
        let navDiff = AgentSnapshotDiffer.formatDiff(previous: curr, current: nextPage, headerPrefix: "ok 10ms (1 step)")
        #expect(navDiff.contains("url changed"))
        #expect(navDiff.contains("@tab t_1a2b3c | Dashboard | https://example.com/dashboard"))
        #expect(navDiff.contains("h1 \"Welcome\""))
    }

    @Test @MainActor func defaultSpaceModeResolvesAskActiveAndSpecific() {
        let s1 = UUID()
        let s2 = UUID()

        #expect(AgentBrowserCoordinator.resolveDefaultSpaceID(mode: .ask, availableIDs: [s1], activeSpaceID: s1) == s1)
        #expect(AgentBrowserCoordinator.resolveDefaultSpaceID(mode: .ask, availableIDs: [s1, s2], activeSpaceID: s2) == nil)
        #expect(AgentBrowserCoordinator.resolveDefaultSpaceID(mode: .active, availableIDs: [s1, s2], activeSpaceID: s2) == s2)
        #expect(AgentBrowserCoordinator.resolveDefaultSpaceID(mode: .specific(s1), availableIDs: [s1, s2], activeSpaceID: s2) == s1)

        #expect(AgentDefaultSpaceMode(rawStorageValue: AgentDefaultSpaceMode.ask.rawStorageValue) == .ask)
        #expect(AgentDefaultSpaceMode(rawStorageValue: AgentDefaultSpaceMode.active.rawStorageValue) == .active)
        #expect(AgentDefaultSpaceMode(rawStorageValue: AgentDefaultSpaceMode.specific(s1).rawStorageValue) == .specific(s1))
    }

    @Test @MainActor func dialogBrokerHandlesAlertsConfirmAndArmNonBlockingly() async {
        let broker = AgentDialogBroker.shared
        let tabID = UUID()
        defer { broker.cancelPending(for: tabID) }

        // Alert is auto-accepted and recorded
        broker.handleAlert(tabID: tabID, message: "Saved successfully")
        let alerts = broker.consumeRecentAlerts(for: tabID)
        #expect(alerts.count == 1)
        #expect(alerts[0].contains("Saved successfully"))

        // Confirm suspends cleanly and resolves via respond()
        var confirmResult: Bool?
        broker.handleConfirm(tabID: tabID, message: "Delete item?", timeoutSeconds: 5) { accepted in
            confirmResult = accepted
        }
        let pending = broker.pendingDialog(for: tabID)
        #expect(pending?.kind == "confirm")
        #expect(pending?.message == "Delete item?")

        let resolved = broker.respond(tabID: tabID, accept: true)
        #expect(resolved?.id == pending?.id)
        #expect(confirmResult == true)
        #expect(broker.pendingDialog(for: tabID) == nil)

        // Armed rule handles prompt immediately
        broker.armNext(tabID: tabID, accept: true, promptText: "Alice")
        var promptResult: String?
        broker.handlePrompt(tabID: tabID, prompt: "Your name?", defaultText: "Guest", timeoutSeconds: 5) { val in
            promptResult = val
        }
        #expect(promptResult == "Alice")
        #expect(broker.pendingDialog(for: tabID) == nil)
    }

    @Test @MainActor func mcpHandlerExposesSevenCleanV2ToolsWithoutDrift() async throws {
        var identified: String?
        let initResp = await AgentMCPHandler.shared.handleJSONRPC([
            "jsonrpc": "2.0",
            "id": 1,
            "method": "initialize",
            "params": ["clientInfo": ["name": "claude-code"]]
        ], defaultSessionID: "mcp_test_1", onClientIdentify: { identified = $0 })
        let initResult = initResp?["result"] as? [String: Any]
        let serverInfo = initResult?["serverInfo"] as? [String: Any]
        #expect(initResult?["protocolVersion"] as? String == "2025-03-26")
        #expect(serverInfo?["version"] as? String == "2.2.0")
        #expect(identified == "claude-code")

        let listResp = await AgentMCPHandler.shared.handleJSONRPC([
            "jsonrpc": "2.0",
            "id": 2,
            "method": "tools/list"
        ])
        let result = listResp?["result"] as? [String: Any]
        let tools = result?["tools"] as? [[String: Any]] ?? []
        let names = Set(tools.compactMap { $0["name"] as? String })

        #expect(tools.count == 7)
        #expect(names == [
            "browser_space", "browser_tab", "browser_nav",
            "browser_snapshot", "browser_act", "browser_inspect", "browser_eval"
        ])

        // browser_snapshot uses `detail` (no `mode` collision)
        let snapTool = try #require(tools.first(where: { ($0["name"] as? String) == "browser_snapshot" }))
        let snapProps = (snapTool["inputSchema"] as? [String: Any])?["properties"] as? [String: Any]
        #expect(snapProps?["detail"] != nil)
        #expect(snapProps?["mode"] == nil)
        #expect(snapProps?["frame"] != nil)

        // browser_inspect exposes annotate, find locators, logs filters, dialog controls
        let inspectTool = try #require(tools.first(where: { ($0["name"] as? String) == "browser_inspect" }))
        let inspectProps = (inspectTool["inputSchema"] as? [String: Any])?["properties"] as? [String: Any]
        #expect(inspectProps?["annotate"] != nil)
        #expect(inspectProps?["role"] != nil)
        #expect(inspectProps?["kind"] != nil)
        #expect(inspectProps?["action"] != nil)
    }

    @Test @MainActor func agentRuntimeV3SemanticTreeClickablesMultiArticleReadActionsAndSoM() async throws {
        BrowserEngine.shared.initializeIfNeeded()
        let profile = BrowserEngineProfile(identifier: UUID(), isPrivate: true)
        let config = BrowserPageConfiguration.linoDefault(
            userScripts: [],
            privacySettings: SpacePrivacySettings()
        )
        let page = BrowserPage(profile: profile, configuration: config, delegate: nil)
        defer { page.teardown() }

        let navLinks = (1...14).map { "<a href=\"/n\($0)\">Nav \($0)</a>" }.joined()
        let html = """
        <!doctype html>
        <html>
          <head>
            <title>Agent V3 Test</title>
            <style>
              body { margin: 0; overflow: hidden; height: 800px; }
              #scroller { height: 220px; overflow-y: auto; border: 1px solid #ccc; }
              .custom-btn { cursor: pointer; display: inline-block; padding: 6px; }
              .card { cursor: pointer; padding: 8px; }
            </style>
          </head>
          <body>
            <nav id="top-nav">\(navLinks)</nav>
            <main id="root">
              <h1>Storefront</h1>
              <div class="card">
                <span>Pro Laptop</span>
                <span>$1,499</span>
                <button id="buy-btn">Buy Now</button>
              </div>
              <div id="custom-div" class="custom-btn">Quick Add</div>
              <label for="user">Username</label>
              <input id="user" type="text" placeholder="Enter handle" />
              <div id="editor" contenteditable="true" role="textbox" aria-label="Bio"></div>
              <div id="status" role="alert"></div>
              <div id="scroller">
                <article><header><h2>Post One</h2></header><p>First feed entry content.</p></article>
                <article><header><h2>Post Two</h2></header><p>Second feed entry content.</p></article>
                <article><header><h2>Post Three</h2></header><p>Third feed entry content.</p></article>
                <table><tr><th>Item</th><th>Price</th></tr><tr><td>Cable</td><td>$19</td></tr></table>
                <div style="height: 600px;">Spacer</div>
              </div>
              <div id="shadow-host"></div>
            </main>
            <script>
              window.__events = [];
              document.getElementById('custom-div').addEventListener('pointerdown', () => window.__events.push('pointerdown'));
              document.getElementById('custom-div').addEventListener('mousedown', () => window.__events.push('mousedown'));
              document.getElementById('custom-div').addEventListener('click', () => {
                window.__events.push('click');
                document.getElementById('status').textContent = 'Added via custom div';
              });
              document.getElementById('user').addEventListener('keydown', e => {
                if (e.metaKey && e.key.toLowerCase() === 'a') window.__events.push('meta-a:' + e.code);
              });
              const sh = document.getElementById('shadow-host').attachShadow({ mode: 'open' });
              sh.innerHTML = '<p>Shadow Secret Note</p><button>Shadow Action</button>';
            </script>
          </body>
        </html>
        """
        let encoded = html.addingPercentEncoding(withAllowedCharacters: .urlQueryAllowed) ?? ""
        let dataURL = try #require(URL(string: "data:text/html;charset=utf-8,\(encoded)"))
        page.ensureOffscreenViewportIfNeeded(size: CGSize(width: 1280, height: 800))
        page.load(URLRequest(url: dataURL))
        _ = try await page.waitForNavigationFinish(timeoutMs: 5000)

        let runtimeURL = Bundle.main.url(forResource: "agent-runtime", withExtension: "js")
        #expect(runtimeURL != nil)
        let runtimeSource = try String(contentsOf: runtimeURL!, encoding: .utf8)
        _ = try await page.callAgentJavaScript(runtimeSource)

        // 1. Hybrid compact semantic tree: folds large nav, keeps prices/text, promotes cursor:pointer leaf, pierces Shadow DOM, avoids promoting inherited cursor:pointer spans inside cards
        let snap1Raw = try await page.callAgentJavaScript(
            "return window.__linoAgent.snapshot({ detail: 'compact', viewport: true });"
        ) as? [String: Any]
        let snap1 = try #require(AgentPageSnapshot(tabShortID: "t_test01", dictionary: snap1Raw ?? [:]))
        #expect(snap1.collapsedRegions.contains { $0.region == "nav" })
        #expect(snap1.nodes.contains { $0.role == "txt" && $0.name.contains("$1,499") })
        #expect(snap1.nodes.contains { $0.role == "btn" && $0.name == "Quick Add" && $0.ref != nil })
        #expect(!snap1.nodes.contains { $0.role == "btn" && $0.name == "$1,499" })
        #expect(snap1.nodes.contains { $0.role == "btn" && $0.name == "Shadow Action" && $0.ref != nil })

        // 2. Stable refs across DOM prepend
        let buyRef = try #require(snap1.nodes.first(where: { $0.name == "Buy Now" })?.ref)
        let customRef = try #require(snap1.nodes.first(where: { $0.name == "Quick Add" })?.ref)
        let editorRef = try #require(snap1.nodes.first(where: { $0.name == "Bio" })?.ref)
        let userRef = try #require(snap1.nodes.first(where: { $0.name == "Username" })?.ref)

        _ = try await page.callPageJavaScript(
            "const b=document.createElement('button'); b.textContent='Banner'; document.getElementById('root').prepend(b); return true;"
        )
        let snap2Raw = try await page.callAgentJavaScript(
            "return window.__linoAgent.snapshot({ detail: 'compact', viewport: true });"
        ) as? [String: Any]
        let snap2 = try #require(AgentPageSnapshot(tabShortID: "t_test01", dictionary: snap2Raw ?? [:]))
        #expect(snap2.nodes.first(where: { $0.name == "Buy Now" })?.ref == buyRef)

        // 3. Pointer click chain + contentEditable fill/type + Meta+a press + inner container scroll
        let fusedRaw = try await page.callAgentJavaScript(
            "return await window.__linoAgent.execAndSnap(steps, { detail: 'compact', viewport: true });",
            arguments: [
                "steps": [
                    ["op": "click", "ref": "@\(customRef)"],
                    ["op": "fill", "ref": editorRef, "text": "Hello"],
                    ["op": "type", "ref": editorRef, "text": " World"],
                    ["op": "fill", "ref": userRef, "text": "alice"],
                    ["op": "press", "ref": userRef, "key": "Meta+a"],
                    ["op": "scroll", "direction": "down", "dy": 120]
                ]
            ]
        ) as? [String: Any]
        let batch = fusedRaw?["batch"] as? [String: Any]
        #expect(batch?["ok"] as? Bool == true)
        #expect(batch?["executed"] as? Int == 6)

        let events = (try await page.callPageJavaScript("return window.__events;")) as? [String] ?? []
        #expect(events.contains("pointerdown"))
        #expect(events.contains("mousedown"))
        #expect(events.contains("click"))
        #expect(events.contains("meta-a:KeyA"))

        let editorVal = (try await page.callPageJavaScript("return document.getElementById('editor').textContent;")) as? String
        #expect(editorVal == "Hello World")

        let innerScrollTop = (try await page.callPageJavaScript("return document.getElementById('scroller').scrollTop;")) as? Int ?? 0
        #expect(innerScrollTop > 0)

        // 4. Semantic find (including Shadow DOM) + inline step.find
        let findRes = try await page.callAgentJavaScript(
            "return window.__linoAgent.find({ role: 'button', name: 'Shadow Action' });"
        ) as? [String: Any]
        #expect((findRes?["total"] as? Int ?? 0) >= 1)

        // 5. Multi-article read + article header + Markdown table + Shadow DOM text
        let readRaw = try await page.callAgentJavaScript(
            "return window.__linoAgent.read({ maxChars: 4000, includeLinks: false });"
        ) as? [String: Any]
        let readText = readRaw?["text"] as? String ?? ""
        #expect(readText.contains("Post One"))
        #expect(readText.contains("Post Two"))
        #expect(readText.contains("Post Three"))
        #expect(readText.contains("| Cable | $19 |"))
        #expect(readText.contains("Shadow Secret Note"))

        // 6. Set-of-Marks annotate mounts overlay and clearAnnotations removes it cleanly
        let somRes = try await page.callAgentJavaScript("return window.__linoAgent.annotate({});") as? [String: Any]
        #expect((somRes?["annotated"] as? Int ?? 0) >= 3)
        let hasOverlayBefore = (try await page.callPageJavaScript("return Boolean(document.getElementById('__lino_agent_som_overlay'));")) as? Bool
        #expect(hasOverlayBefore == true)

        _ = try await page.callAgentJavaScript("return window.__linoAgent.clearAnnotations();")
        let hasOverlayAfter = (try await page.callPageJavaScript("return Boolean(document.getElementById('__lino_agent_som_overlay'));")) as? Bool
        #expect(hasOverlayAfter == false)
    }

    @Test @MainActor func activityTrackerEnforcesShortProtectionTTLAndWebViewCap() {
        #expect(AgentActivityTracker.protectionDuration == 120)
        #expect(AgentActivityTracker.maxLiveAgentWebViews >= 4)
        #expect(AgentActivityTracker.maxLiveAgentWebViews <= 8)

        let tracker = AgentActivityTracker.shared
        let tabID = UUID()
        let t0 = Date()
        tracker.markTabActive(tabID, now: t0)
        #expect(tracker.isTabProtectedFromEviction(tabID, now: t0.addingTimeInterval(60)) == true)
        #expect(tracker.isTabProtectedFromEviction(tabID, now: t0.addingTimeInterval(121)) == false)
        #expect(tracker.isTabEvictable(tabID) == true)

        tracker.beginOperation(for: tabID, status: "Clicking…", agentLabel: "Claude")
        #expect(tracker.isTabEvictable(tabID) == false)
        tracker.endOperation(for: tabID)
        tracker.handleTabWebViewDestroyed(tabID: tabID)
    }

    @Test @MainActor func tabSerialQueueSerializesSameTabAndParallelizesDistinctTabs() async {
        let queue = AgentTabSerialQueue()
        let tabA = UUID()
        let tabB = UUID()

        var sameTabOrder: [String] = []
        async let a1: Void = queue.withLock(for: tabA) {
            sameTabOrder.append("a1-start")
            try? await Task.sleep(for: .milliseconds(45))
            sameTabOrder.append("a1-end")
        }
        async let a2: Void = {
            try? await Task.sleep(for: .milliseconds(10))
            await queue.withLock(for: tabA) {
                sameTabOrder.append("a2-start")
                sameTabOrder.append("a2-end")
            }
        }()
        _ = await (a1, a2)
        #expect(sameTabOrder == ["a1-start", "a1-end", "a2-start", "a2-end"])

        // Distinct tabs overlap concurrently
        var concurrentOverlap = false
        var tabAInside = false
        async let pA: Void = queue.withLock(for: tabA) {
            tabAInside = true
            try? await Task.sleep(for: .milliseconds(60))
            tabAInside = false
        }
        async let pB: Void = {
            try? await Task.sleep(for: .milliseconds(15))
            await queue.withLock(for: tabB) {
                if tabAInside { concurrentOverlap = true }
            }
        }()
        _ = await (pA, pB)
        #expect(concurrentOverlap == true)
    }

    @Test @MainActor func sessionStoreEnforcesTabLeasesAndReleasesOnDisconnect() {
        let store = AgentSessionStore.shared
        let s1 = store.getOrCreateSession(id: "parallel-test-1", clientName: "claude-code")
        let s2 = store.getOrCreateSession(id: "parallel-test-2", clientName: "cursor")
        defer {
            store.disconnectSession(s1.id)
            store.disconnectSession(s2.id)
        }

        #expect(s1.displayLabel == "Claude")
        #expect(s2.displayLabel == "Cursor")

        let tabID = UUID()
        store.claimTab(tabID, for: s1)
        #expect(store.ownerSession(for: tabID)?.id == s1.id)
        #expect(store.ownedTabIDs(for: s1.id).contains(tabID))

        // Popup inherits opener's lease
        let popupID = UUID()
        store.recordPopupTab(openerTabID: tabID, popupTabID: popupID)
        #expect(store.ownerSession(for: popupID)?.id == s1.id)

        // Disconnect releases all leases immediately
        store.handleConnectionClosed(sessionID: s1.id)
        #expect(store.ownerSession(for: tabID) == nil)
        #expect(store.ownerSession(for: popupID) == nil)
    }

    @Test @MainActor func agentRuntimeV4SupportsSmartWaitsComplexActionsAndGetInfo() async throws {
        BrowserEngine.shared.initializeIfNeeded()
        let profile = BrowserEngineProfile(identifier: UUID(), isPrivate: true)
        let config = BrowserPageConfiguration.linoDefault(
            userScripts: [],
            privacySettings: SpacePrivacySettings()
        )
        let page = BrowserPage(profile: profile, configuration: config, delegate: nil)
        defer { page.teardown() }

        let html = """
        <!doctype html>
        <html>
          <head><title>V4 Adversarial Test</title></head>
          <body>
            <div id="spinner">Loading…</div>
            <input id="combo" type="text" placeholder="City" />
            <input id="secret" type="password" value="top-secret-123" />
            <a id="long-link" href="https://example.com/very/long/path/with/query?alpha=1&beta=2">Very Long Link Label</a>
            <div id="drag-src" style="width:60px;height:30px;background:#ccc">Drag Me</div>
            <div id="drag-dst" style="width:60px;height:30px;background:#eee;margin-top:10px">Drop Here</div>
            <button id="ctx-btn">Menu Target</button>
            <canvas id="board" width="100" height="60" style="display:block;border:1px solid #000"></canvas>
            <script>
              window.__v4 = [];
              setTimeout(() => { const s = document.getElementById('spinner'); if (s) s.remove(); }, 60);
              document.getElementById('combo').addEventListener('keydown', e => window.__v4.push('kd:' + e.key));
              document.getElementById('ctx-btn').addEventListener('contextmenu', e => { e.preventDefault(); window.__v4.push('ctx'); });
              document.getElementById('drag-dst').addEventListener('drop', () => window.__v4.push('drop'));
              document.getElementById('drag-dst').addEventListener('mouseup', () => window.__v4.push('drag-up'));
              document.getElementById('board').addEventListener('click', () => window.__v4.push('canvas-click'));
            </script>
          </body>
        </html>
        """
        let encoded = html.addingPercentEncoding(withAllowedCharacters: .urlQueryAllowed) ?? ""
        let dataURL = try #require(URL(string: "data:text/html;charset=utf-8,\(encoded)"))
        page.ensureOffscreenViewportIfNeeded(size: CGSize(width: 1280, height: 800))
        page.load(URLRequest(url: dataURL))
        _ = try await page.waitForNavigationFinish(timeoutMs: 5000)

        let runtimeURL = Bundle.main.url(forResource: "agent-runtime", withExtension: "js")
        let runtimeSource = try String(contentsOf: try #require(runtimeURL), encoding: .utf8)
        _ = try await page.callAgentJavaScript(runtimeSource)

        // Query canvas center for click_xy
        let canvasRect = try #require(try await page.callAgentJavaScript(
            "return window.__linoAgent.getElementRect('#board');"
        ) as? [String: Any])
        let cx = ((canvasRect["x"] as? NSNumber)?.doubleValue ?? 20) + 20
        let cy = ((canvasRect["y"] as? NSNumber)?.doubleValue ?? 20) + 20

        let batchRaw = try await page.callAgentJavaScript(
            "return await window.__linoAgent.execBatch(steps);",
            arguments: [
                "steps": [
                    ["op": "wait", "until": "hidden", "selector": "#spinner", "timeout_ms": 2000],
                    ["op": "wait", "until": "text_gone", "text": "Loading…", "timeout_ms": 2000],
                    ["op": "type", "selector": "#combo", "text": "NYC", "delay_ms": 5],
                    ["op": "contextmenu", "selector": "#ctx-btn"],
                    ["op": "drag", "selector": "#drag-src", "to_selector": "#drag-dst"],
                    ["op": "click_xy", "x": cx, "y": cy]
                ]
            ]
        ) as? [String: Any]
        #expect(batchRaw?["ok"] as? Bool == true)
        #expect(batchRaw?["executed"] as? Int == 6)

        let events = (try await page.callPageJavaScript("return window.__v4;")) as? [String] ?? []
        #expect(events.contains("kd:N"))
        #expect(events.contains("kd:Y"))
        #expect(events.contains("kd:C"))
        #expect(events.contains("ctx"))
        #expect(events.contains("drag-up"))
        #expect(events.contains("canvas-click"))

        // getInfo returns un-truncated href & masks password values
        let linkInfo = try #require(try await page.callAgentJavaScript(
            "return window.__linoAgent.getInfo({ selector: '#long-link' });"
        ) as? [String: Any])
        #expect(linkInfo["href"] as? String == "https://example.com/very/long/path/with/query?alpha=1&beta=2")

        let secretInfo = try #require(try await page.callAgentJavaScript(
            "return window.__linoAgent.getInfo({ selector: '#secret' });"
        ) as? [String: Any])
        #expect(secretInfo["value"] as? String == "***")
    }

    @Test func filePathPolicyEnforcesStrictAllowListAndBlocksSymlinkEscape() throws {
        let fm = FileManager.default
        let unique = UUID().uuidString

        // Allowed output path in /tmp
        let okOut = try AgentFilePathPolicy.validateOutputURL("/tmp/lino-agent-test-\(unique)/snap.txt")
        #expect(okOut.path.contains("/tmp/"))
        defer { try? fm.removeItem(atPath: "/tmp/lino-agent-test-\(unique)") }

        // Allowed upload path in /tmp
        try "hello".write(to: okOut, atomically: true, encoding: .utf8)
        let okUpload = try AgentFilePathPolicy.validateUploadURL(okOut.path)
        #expect(okUpload.path == okOut.path)

        // Disallowed sensitive & traversal paths
        for blocked in ["~/.ssh/id_rsa", "~/.zshrc", "/etc/hosts", "/tmp/../etc/hosts"] {
            do {
                _ = try AgentFilePathPolicy.validateOutputURL(blocked)
                Issue.record("Expected unauthorized for \(blocked)")
            } catch let err as AgentError {
                #expect(err.code == .unauthorized)
            }
        }

        // Symlink inside /tmp pointing outside allowed roots MUST be blocked
        let evilLink = URL(fileURLWithPath: "/tmp/lino-agent-evil-\(unique)")
        try fm.createSymbolicLink(atPath: evilLink.path, withDestinationPath: "/etc/hosts")
        defer { try? fm.removeItem(at: evilLink) }
        do {
            _ = try AgentFilePathPolicy.validateUploadURL(evilLink.path)
            Issue.record("Expected symlink escape to be blocked")
        } catch let err as AgentError {
            #expect(err.code == .unauthorized)
        }
    }

    @Test func actionServiceSegmentsMixedMetaStepsInExactOrder() {
        let steps: [[String: Any]] = [
            ["op": "click", "ref": "e1"],
            ["op": "fill", "ref": "e2", "text": "hi"],
            ["op": "frame", "frame": "f1"],
            ["op": "click", "ref": "e3"],
            ["op": "dialog", "accept": true],
            ["op": "upload", "ref": "e4", "files": ["/tmp/a.txt"]],
            ["op": "click", "ref": "e5"]
        ]
        let segments = AgentActionService.segmentSteps(steps)
        #expect(segments.count == 6)
        if case .pageChunk(let first) = segments[0] { #expect(first.count == 2) } else { Issue.record("Expected pageChunk at 0") }
        if case .frame = segments[1] {} else { Issue.record("Expected frame at 1") }
        if case .pageChunk(let mid) = segments[2] { #expect(mid.count == 1) } else { Issue.record("Expected pageChunk at 2") }
        if case .dialog = segments[3] {} else { Issue.record("Expected dialog at 3") }
        if case .upload = segments[4] {} else { Issue.record("Expected upload at 4") }
        if case .pageChunk(let last) = segments[5] { #expect(last.count == 1) } else { Issue.record("Expected pageChunk at 5") }
    }

    @Test @MainActor func dialogBrokerArmsUploadOnceAndRecordsNonBlockingNotices() {
        let broker = AgentDialogBroker.shared
        let tabID = UUID()
        defer { broker.cancelPending(for: tabID) }

        let u = URL(fileURLWithPath: "/tmp/sample.pdf")
        broker.armUpload(tabID: tabID, urls: [u])
        #expect(broker.consumeArmedUpload(for: tabID) == [u])
        #expect(broker.consumeArmedUpload(for: tabID) == nil)

        broker.recordNotice(tabID: tabID, message: "http_auth required for example.com")
        let notices = broker.consumeRecentAlerts(for: tabID)
        #expect(notices.count == 1)
        #expect(notices[0].contains("http_auth"))
    }

    @Test @MainActor func cspSafeEvalBatchAbortOffscreenViewportAndFullPageStitch() async throws {
        BrowserEngine.shared.initializeIfNeeded()
        let profile = BrowserEngineProfile(identifier: UUID(), isPrivate: true)
        let config = BrowserPageConfiguration.linoDefault(
            userScripts: [],
            privacySettings: SpacePrivacySettings()
        )
        let page = BrowserPage(profile: profile, configuration: config, delegate: nil)
        defer { page.teardown() }

        let html = """
        <!doctype html>
        <html>
          <head>
            <meta http-equiv="Content-Security-Policy" content="script-src 'none'">
            <title>Strict CSP & Tall Page</title>
          </head>
          <body style="margin:0;">
            <div style="height:1800px;background:linear-gradient(#eee,#333);">Tall Content</div>
            <button id="b1">Btn 1</button>
          </body>
        </html>
        """
        let encoded = html.addingPercentEncoding(withAllowedCharacters: .urlQueryAllowed) ?? ""
        let dataURL = try #require(URL(string: "data:text/html;charset=utf-8,\(encoded)"))
        page.ensureOffscreenViewportIfNeeded(size: CGSize(width: 1280, height: 800))
        page.load(URLRequest(url: dataURL))
        _ = try await page.waitForNavigationFinish(timeoutMs: 5000)

        // 1. Strict CSP-safe eval: both single expression and multi-statement block succeed without `new Function`
        let exprVal = try await AgentActionService.shared.evaluatePageScript(on: page, expression: "21 * 2", frameID: nil) as? Int
        #expect(exprVal == 42)
        let blockVal = try await AgentActionService.shared.evaluatePageScript(
            on: page,
            expression: "const x = 7; const y = 6; return x * y;",
            frameID: nil
        ) as? Int
        #expect(blockVal == 42)

        // 2. Runtime v5 batch abort check
        let runtimeURL = Bundle.main.url(forResource: "agent-runtime", withExtension: "js")
        let runtimeSource = try String(contentsOf: try #require(runtimeURL), encoding: .utf8)
        _ = try await page.callAgentJavaScript(runtimeSource)
        _ = try await page.callAgentJavaScript("window.__linoAgentAbortedBatch = 'b-99'; return true;")
        let aborted = try #require(try await page.callAgentJavaScript(
            "return await window.__linoAgent.execBatch([{op:'wait',until:'ms',ms:10}], 'b-99');"
        ) as? [String: Any])
        #expect(aborted["aborted"] as? Bool == true)
        #expect(aborted["executed"] as? Int == 0)

        // 3. Offscreen viewport resize (mobile preset)
        let resized = page.setAgentViewportSize(CGSize(width: 390, height: 844))
        #expect(resized == true)
        let innerW = try await page.callPageJavaScript("return window.innerWidth;") as? Int
        #expect(innerW == 390)

        // 4. True scroll-and-stitch full-page screenshot captures height > single viewport
        _ = page.setAgentViewportSize(CGSize(width: 800, height: 600))
        let jpeg = try await AgentObservationService.shared.captureFullPageStitchedJPEG(page: page, maxWidth: 800)
        let stitchedImg = try #require(NSImage(data: jpeg))
        #expect(stitchedImg.size.height > 700)
    }

    @Test @MainActor func edgeGlowViewIsHitTestTransparentAndConfiguresCornerMask() throws {
        let view = AgentEdgeGlowNSView(frame: NSRect(x: 0, y: 0, width: 400, height: 300))
        view.updateCornerMask(radius: 13, roundTopCorners: false)

        #expect(view.hitTest(NSPoint(x: 10, y: 10)) == nil)
        let rootLayer = try #require(view.layer)
        #expect(rootLayer.sublayers?.count == 2)
        #expect(rootLayer.cornerRadius == 13)
        #expect(rootLayer.masksToBounds == true)
        #expect(rootLayer.maskedCorners == [.layerMinXMinYCorner, .layerMaxXMinYCorner])

        view.updateCornerMask(radius: 6, roundTopCorners: true)
        #expect(rootLayer.cornerRadius == 6)
        #expect(rootLayer.maskedCorners == [
            .layerMinXMinYCorner, .layerMaxXMinYCorner,
            .layerMinXMaxYCorner, .layerMaxXMaxYCorner
        ])
    }

    @Test @MainActor func activityTrackerUpdatesAndPreservesCursorCoordinates() {
        let tracker = AgentActivityTracker.shared
        let tabID = UUID()

        tracker.markTabActive(tabID)
        tracker.updateCursor(for: tabID, status: "Clicking…", point: CGPoint(x: 180, y: 240), isBusy: true)

        let first = tracker.cursorState(for: tabID)
        #expect(first?.status == "Clicking…")
        #expect(first?.point == CGPoint(x: 180, y: 240))
        #expect(first?.isBusy == true)

        tracker.updateCursor(for: tabID, status: "Reading…", point: nil, isBusy: true)
        let second = tracker.cursorState(for: tabID)
        #expect(second?.status == "Reading…")
        #expect(second?.point == CGPoint(x: 180, y: 240))

        tracker.handleTabWebViewDestroyed(tabID: tabID)
        #expect(tracker.cursorState(for: tabID) == nil)
    }

    @Test func cursorLayoutAnchorsTipAndFlipsTagNearViewportEdges() {
        let viewport = CGSize(width: 1200, height: 800)

        let center = AgentCursorLayout.resolve(target: CGPoint(x: 400, y: 300), in: viewport)
        #expect(center.tipPoint == CGPoint(x: 400, y: 300))
        #expect(center.flipsTagHorizontally == false)
        #expect(center.flipsTagVertically == false)

        let nearRightEdge = AgentCursorLayout.resolve(target: CGPoint(x: 1180, y: 300), in: viewport)
        #expect(nearRightEdge.tipPoint == CGPoint(x: 1180, y: 300))
        #expect(nearRightEdge.flipsTagHorizontally == true)
        #expect(nearRightEdge.flipsTagVertically == false)

        let nearBottomRight = AgentCursorLayout.resolve(target: CGPoint(x: 1250, y: 820), in: viewport)
        #expect(nearBottomRight.tipPoint == CGPoint(x: 1194, y: 794))
        #expect(nearBottomRight.flipsTagHorizontally == true)
        #expect(nearBottomRight.flipsTagVertically == true)
    }

    @Test func cursorDisplayLabelFormatsIdleAndBusyStates() {
        #expect(AgentCursorLayout.displayLabel(status: "Active", isBusy: false, reduceMotion: false) == "Agent")
        #expect(AgentCursorLayout.displayLabel(status: "Clicking…", isBusy: true, reduceMotion: false) == "Clicking")
        #expect(AgentCursorLayout.displayLabel(status: "Clicking…", isBusy: true, reduceMotion: true) == "Clicking…")
        #expect(AgentCursorLayout.displayLabel(status: "Reading...", isBusy: true, reduceMotion: false) == "Reading")
        #expect(AgentCursorLayout.displayLabel(status: "Active", isBusy: false, reduceMotion: false, agentLabel: "Claude") == "Claude")
        #expect(AgentCursorLayout.displayLabel(status: "Clicking…", isBusy: true, reduceMotion: false, agentLabel: "Claude") == "Claude · Clicking")
    }

    @Test @MainActor func disconnectTabInvokesMatchingSessionsAndClearsActiveState() {
        let tracker = AgentActivityTracker.shared
        let tabID = UUID()
        var disconnectedIDs: [String] = []
        tracker.registerDisconnectHandler { sessionID in
            disconnectedIDs.append(sessionID)
        }

        let snapshot = AgentSessionSnapshot(
            id: "session-guard-test",
            clientName: "claude",
            spaceID: UUID(),
            spaceName: "Work",
            activeTabID: tabID,
            activeURL: "https://example.com",
            lastActivityAt: Date()
        )
        tracker.updateSessions([snapshot])
        #expect(tracker.isTabActive(tabID) == true)
        #expect(tracker.cursorState(for: tabID) != nil)

        tracker.disconnectTab(tabID)
        #expect(disconnectedIDs == ["session-guard-test"])
        #expect(tracker.isTabActive(tabID) == false)
        #expect(tracker.cursorState(for: tabID) == nil)
        tracker.updateSessions([])
    }

    @Test @MainActor func activityTrackerReportsTabAndSpaceBusyState() {
        let tracker = AgentActivityTracker.shared
        let spaceID = UUID()
        let tabID = UUID()

        let snapshot = AgentSessionSnapshot(
            id: "session-busy-test",
            clientName: "codex",
            spaceID: spaceID,
            spaceName: "Research",
            activeTabID: tabID,
            activeURL: "https://example.com",
            lastActivityAt: Date()
        )
        tracker.updateSessions([snapshot])
        #expect(tracker.isSpaceActive(spaceID) == true)
        #expect(tracker.isSpaceBusy(spaceID) == false)
        #expect(tracker.isTabBusy(tabID) == false)

        tracker.updateCursor(for: tabID, status: "Clicking…", point: CGPoint(x: 50, y: 80), isBusy: true)
        #expect(tracker.isTabBusy(tabID) == true)
        #expect(tracker.isSpaceBusy(spaceID) == true)

        tracker.updateCursor(for: tabID, status: "Active", point: nil, isBusy: false)
        #expect(tracker.isTabBusy(tabID) == false)
        #expect(tracker.isSpaceBusy(spaceID) == false)

        tracker.updateSessions([])
    }

    @Test @MainActor func rainbowShimmerViewIsHitTestTransparentAndConfiguresCornerRadius() {
        let shimmer = TabAgentRainbowShimmerNSView(frame: NSRect(x: 0, y: 0, width: 220, height: 34))
        shimmer.configure(cornerRadius: 10, surfaceOpacity: 0.18, borderOpacity: 0.72)
        shimmer.layoutSubtreeIfNeeded()

        #expect(shimmer.hitTest(NSPoint(x: 40, y: 17)) == nil)
        #expect(shimmer.layer?.cornerRadius == 10)
        #expect(shimmer.layer?.masksToBounds == true)
    }

    @Test @MainActor func initialLiteModeDefaultsOffUnlessExplicitlyRequested() {
        #expect(AgentBrowserCoordinator.resolveInitialLiteMode(params: [:], focus: false) == false)
        #expect(AgentBrowserCoordinator.resolveInitialLiteMode(params: ["lite": true], focus: false) == true)
        #expect(AgentBrowserCoordinator.resolveInitialLiteMode(params: ["lite": true], focus: true) == false)
        #expect(AgentBrowserCoordinator.resolveInitialLiteMode(params: ["lite": true, "full": true], focus: false) == false)
    }

    @Test @MainActor func activityTrackerAutoDismissesVisualEffectsAfterIdleAndOnUserClick() async throws {
        let tracker = AgentActivityTracker.shared
        let tabID = UUID()
        let spaceID = UUID()

        tracker.beginOperation(for: tabID, status: "Clicking…", point: CGPoint(x: 120, y: 160))
        #expect(tracker.isTabActive(tabID) == true)
        #expect(tracker.isTabBusy(tabID) == true)

        tracker.dismissIdleVisualState(for: tabID)
        #expect(tracker.isTabActive(tabID) == true)

        tracker.endOperation(for: tabID, idleTimeout: 0.12)
        #expect(tracker.isTabActive(tabID) == true)

        try await Task.sleep(for: .milliseconds(240))
        #expect(tracker.isTabActive(tabID) == false)
        #expect(tracker.cursorState(for: tabID) == nil)

        let snapshot = AgentSessionSnapshot(
            id: "session-dismiss-test",
            clientName: "cli",
            spaceID: spaceID,
            spaceName: "Default",
            activeTabID: tabID,
            activeURL: "https://example.com",
            lastActivityAt: Date()
        )
        tracker.updateSessions([snapshot])
        #expect(tracker.isTabActive(tabID) == true)
        #expect(tracker.isSpaceActive(spaceID) == true)

        tracker.dismissIdleVisualState(for: tabID)
        #expect(tracker.isTabActive(tabID) == false)
        #expect(tracker.cursorState(for: tabID) == nil)
        #expect(tracker.isSpaceActive(spaceID) == false)

        let stale = AgentSessionSnapshot(
            id: "session-stale-test",
            clientName: "cli",
            spaceID: spaceID,
            spaceName: "Default",
            activeTabID: tabID,
            activeURL: "https://example.com",
            lastActivityAt: Date().addingTimeInterval(-(AgentActivityTracker.visualControlIdleTimeout + 5))
        )
        tracker.updateSessions([stale])
        #expect(tracker.isTabActive(tabID) == false)
        #expect(tracker.cursorState(for: tabID) == nil)
        #expect(tracker.isSpaceActive(spaceID) == false)

        tracker.updateSessions([])
    }

    @Test @MainActor func outdatedCLIIsRejectedWithUpgradeInstructionsOnRPCAndHealth() async {
        // Legacy CLI without protocol_version calling a normal command (e.g. space.list or observe.snap)
        let oldCmdResp = await AgentBrowserCoordinator.shared.handleRPC(
            method: "space.list",
            params: ["session_id": "old-cli-1", "client": "cli"],
            enforceClientVersion: true
        )
        #expect(oldCmdResp["ok"] as? Bool == false)
        #expect(oldCmdResp["code"] as? String == "CLI_OUTDATED")
        #expect((oldCmdResp["message"] as? String)?.contains("setup") == true)
        #expect((oldCmdResp["update_command"] as? String)?.contains("Contents/Helpers/lino-agent\" setup") == true)

        // Legacy CLI running old `setup` (calls `health` without protocol_version)
        let oldSetupResp = await AgentBrowserCoordinator.shared.handleRPC(
            method: "health",
            params: ["client": "setup"],
            enforceClientVersion: true
        )
        #expect(oldSetupResp["ok"] as? Bool == false)
        #expect(oldSetupResp["code"] as? String == "CLI_OUTDATED")

        // Protocol v1 explicitly rejected too
        let v1Resp = await AgentBrowserCoordinator.shared.handleRPC(
            method: "health",
            params: ["client": "cli", "protocol_version": 1],
            enforceClientVersion: true
        )
        #expect(v1Resp["ok"] as? Bool == false)
        #expect(v1Resp["code"] as? String == "CLI_OUTDATED")

        // Current v2.2 CLI passes health cleanly
        let okResp = await AgentBrowserCoordinator.shared.handleRPC(
            method: "health",
            params: [
                "client": "setup",
                "cli_version": AgentCLIContract.cliVersion,
                "protocol_version": AgentCLIContract.protocolVersion
            ],
            enforceClientVersion: true
        )
        #expect(okResp["ok"] as? Bool == true)
        #expect(okResp["cli_version"] as? String == AgentCLIContract.cliVersion)
        #expect(okResp["protocol_version"] as? Int == AgentCLIContract.protocolVersion)

        // Legacy MCP v1 tool name returns clear upgrade guidance
        let legacyMCP = await AgentMCPHandler.shared.handleJSONRPC([
            "jsonrpc": "2.0",
            "id": 99,
            "method": "tools/call",
            "params": ["name": "lino_observe", "arguments": [:]]
        ])
        let legacyResult = legacyMCP?["result"] as? [String: Any]
        let legacyContent = (legacyResult?["content"] as? [[String: Any]])?.first?["text"] as? String ?? ""
        #expect(legacyResult?["isError"] as? Bool == true)
        #expect(legacyContent.contains("CLI_OUTDATED"))
        #expect(legacyContent.contains("browser_snapshot"))
        #expect(legacyContent.contains("setup"))
    }

    @Test func cliContractInstallsSyncsSkillsAndCleansLegacySkillDirs() throws {
        let fm = FileManager.default
        let tempHome = fm.temporaryDirectory.appendingPathComponent("lino-skill-test-\(UUID().uuidString)", isDirectory: true)
        try fm.createDirectory(at: tempHome, withIntermediateDirectories: true)
        defer { try? fm.removeItem(at: tempHome) }

        // Seed existing stale v1 skill in .cursor + legacy llino-browser/vellum-browser dirs + .claude dir
        let cursorRoot = tempHome.appendingPathComponent(".cursor/skills", isDirectory: true)
        let staleSkill = cursorRoot.appendingPathComponent("lino-browser/SKILL.md")
        let legacyLlino = cursorRoot.appendingPathComponent("llino-browser/SKILL.md")
        let legacyVellum = cursorRoot.appendingPathComponent("vellum-browser/SKILL.md")
        for url in [staleSkill, legacyLlino, legacyVellum] {
            try fm.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
            try "---\nname: lino-browser\n---\nold v1\n".write(to: url, atomically: true, encoding: .utf8)
        }
        try fm.createDirectory(at: tempHome.appendingPathComponent(".claude", isDirectory: true), withIntermediateDirectories: true)

        // 1. Startup sync only updates existing lino-browser/SKILL.md without creating unused ones
        let synced = AgentCLIContract.syncExistingSkillsIfNeeded(home: tempHome)
        #expect(synced.contains("~/.cursor/skills/lino-browser/SKILL.md"))
        #expect(!fm.fileExists(atPath: tempHome.appendingPathComponent(".claude/skills/lino-browser/SKILL.md").path))
        let updatedCursor = try String(contentsOf: staleSkill, encoding: .utf8)
        #expect(updatedCursor.contains("lino-agent` v\(AgentCLIContract.cliVersion)"))

        // 2. Setup installs into .agents + detected .claude + .cursor AND cleans legacy llino-browser/vellum-browser
        let res = AgentCLIContract.installOrUpdateSkills(home: tempHome)
        #expect(res.installed.contains("~/.agents/skills/lino-browser/SKILL.md"))
        #expect(res.installed.contains("~/.claude/skills/lino-browser/SKILL.md"))
        #expect(res.installed.contains("~/.cursor/skills/lino-browser/SKILL.md"))
        #expect(!fm.fileExists(atPath: cursorRoot.appendingPathComponent("llino-browser").path))
        #expect(!fm.fileExists(atPath: cursorRoot.appendingPathComponent("vellum-browser").path))
    }
}
