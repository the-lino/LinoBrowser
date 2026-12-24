import AppKit
@testable import Lino
import Testing
import WebKit

@MainActor
struct BrowserPageHostViewTests {
    @Test func attachingFirstContentViewAddsSubview() {
        let host = makeHost()
        let contentView = TrackingContentView()

        host.host(contentView: contentView)

        #expect(host.subviews.count == 1)
        #expect(host.subviews.first === contentView)
        #expect(host.hostedContentView === contentView)
        #expect(contentView.frame == host.bounds)
    }

    @Test func switchingContentViewsDetachesOldViewForWebKitSuspensionAndReattachesCleanly() {
        let host = makeHost()
        let firstContentView = TrackingContentView()
        let secondContentView = TrackingContentView()

        host.host(contentView: firstContentView)
        host.host(contentView: secondContentView)

        #expect(host.subviews.count == 1)
        #expect(host.hostedContentView === secondContentView)
        #expect(firstContentView.superview == nil)
        #expect(firstContentView.isHidden == true)
        #expect(firstContentView.removeFromSuperviewCalls == 1)
        #expect(secondContentView.superview === host)
        #expect(secondContentView.isHidden == false)

        // Switching back re-mounts the first view and detaches the second
        host.host(contentView: firstContentView)
        #expect(host.subviews.count == 1)
        #expect(host.hostedContentView === firstContentView)
        #expect(firstContentView.superview === host)
        #expect(firstContentView.isHidden == false)
        #expect(secondContentView.superview == nil)
        #expect(secondContentView.isHidden == true)
    }

    @Test func updatingWithSameContentViewIsANoOp() {
        let host = makeHost()
        let contentView = TrackingContentView()

        host.host(contentView: contentView)
        let transitionCountAfterFirstAttach = contentView.superviewTransitions

        host.host(contentView: contentView)

        #expect(host.subviews.count == 1)
        #expect(host.subviews.first === contentView)
        #expect(contentView.superviewTransitions == transitionCountAfterFirstAttach)
    }

    @Test func clearingContentViewDetachesHostedSubview() {
        let host = makeHost()
        let contentView = TrackingContentView()

        host.host(contentView: contentView)
        host.host(contentView: nil)

        #expect(host.hostedContentView == nil)
        #expect(contentView.isHidden == true)
        #expect(host.subviews.isEmpty)
        #expect(contentView.superview == nil)
    }

    @Test func attachingContentViewFromAnotherHostReparentsItCleanly() {
        let firstHost = makeHost()
        let secondHost = makeHost()
        let contentView = TrackingContentView()

        firstHost.host(contentView: contentView)
        secondHost.host(contentView: contentView)

        #expect(firstHost.subviews.isEmpty)
        #expect(firstHost.hostedContentView == nil)
        #expect(secondHost.subviews.count == 1)
        #expect(secondHost.subviews.first === contentView)
        #expect(secondHost.hostedContentView === contentView)
        #expect(contentView.superview === secondHost)
        #expect(contentView.removeFromSuperviewCalls == 1)
    }

    @Test func switchingToAStaleSubviewAlreadyAttachedToTheSameHostDoesNotReparentIt() {
        let host = makeHost()
        let firstContentView = TrackingContentView()
        let staleContentView = TrackingContentView()

        host.host(contentView: firstContentView)
        host.addSubview(staleContentView)

        let staleSuperviewTransitions = staleContentView.superviewTransitions

        host.host(contentView: staleContentView)

        #expect(host.subviews.count == 1)
        #expect(host.hostedContentView === staleContentView)
        #expect(firstContentView.superview == nil)
        #expect(firstContentView.isHidden == true)
        #expect(staleContentView.superview === host)
        #expect(staleContentView.isHidden == false)
        #expect(staleContentView.superviewTransitions == staleSuperviewTransitions)
        #expect(staleContentView.removeFromSuperviewCalls == 0)
    }

    @Test func browserPageUsesSuspendPolicyPreservesDOMAcrossDetachAndClosesWithoutReload() async throws {
        let host = makeHost()
        let window = NSWindow(
            contentRect: NSRect(x: 0, y: 0, width: 800, height: 600),
            styleMask: [.titled, .closable],
            backing: .buffered,
            defer: false
        )
        window.isReleasedWhenClosed = false
        window.contentView = host
        window.orderBack(nil)
        defer { window.orderOut(nil) }

        let profile = BrowserEngineProfile(identifier: UUID(), isPrivate: true)
        let config = BrowserPageConfiguration.linoDefault(
            userScripts: [],
            privacySettings: SpacePrivacySettings()
        )
        let page = BrowserPage(profile: profile, configuration: config, delegate: nil)
        defer { page.teardown() }

        let webView = try #require(page.contentView as? WKWebView)
        #expect(webView.configuration.preferences.inactiveSchedulingPolicy == .suspend)

        host.host(page: page)
        webView.loadHTMLString("<!doctype html><html><body><script>window.__linoState = 42;</script>ok</body></html>", baseURL: URL(string: "https://example.com"))
        var ready = false
        for _ in 0..<80 {
            if let val = try? await webView.evaluateJavaScript("window.__linoState") as? Int, val == 42 {
                ready = true
                break
            }
            try await Task.sleep(nanoseconds: 50_000_000)
        }
        try #require(ready)
        #expect(page.webContentProcessID != nil)
        #expect((page.webContentFootprintBytes ?? 0) > 0)

        // Detach (switching to another tab) removes WKWebView from the window hierarchy.
        host.host(page: nil)
        #expect(webView.superview == nil)
        #expect(webView.window == nil)

        // Re-attaching restores the exact live DOM/JS state with zero reload.
        host.host(page: page)
        #expect(webView.superview === host)
        #expect(webView.window === window)
        let preserved = try? await webView.evaluateJavaScript("window.__linoState") as? Int
        #expect(preserved == 42)

        // Teardown closes the WebView directly without starting a blank navigation.
        page.teardown()
        #expect(webView.superview == nil)
        let isClosedSel = NSSelectorFromString("_isClosed")
        if let method = class_getInstanceMethod(type(of: webView), isClosedSel) {
            typealias GetterFn = @convention(c) (AnyObject, Selector) -> Bool
            let isClosed = unsafeBitCast(method_getImplementation(method), to: GetterFn.self)
            #expect(isClosed(webView, isClosedSel) == true)
        }
    }

    @Test func linkPreviewPillIsHitTestTransparentAndUpdatesVisibility() {
        let preview = LinkPreviewPillNSView(frame: NSRect(x: 0, y: 0, width: 480, height: 34))
        #expect(preview.hitTest(NSPoint(x: 16, y: 12)) == nil)
        #expect(preview.subviews.isEmpty)
        #expect(preview.isShowingPill == false)

        preview.update(text: "https://example.com/article")
        #expect(preview.hitTest(NSPoint(x: 16, y: 12)) == nil)
        #expect(preview.subviews.isEmpty)
        #expect(preview.isShowingPill == true)
        #expect(preview.pillLayer.opacity == 1.0)

        preview.update(text: nil)
        #expect(preview.isShowingPill == false)
        #expect(preview.pillLayer.opacity == 0.0)
    }

    @Test func cardShadowViewUsesDedicatedSublayerMatchingSwiftUIShadowSpec() {
        let shadowView = CardShadowNSView(frame: NSRect(x: 0, y: 0, width: 800, height: 600))
        shadowView.updateShadow(cornerRadius: 13)

        #expect(shadowView.hitTest(NSPoint(x: 400, y: 300)) == nil)
        #expect(shadowView.shadowLayer.superlayer === shadowView.layer)
        #expect(shadowView.shadowLayer.shadowOpacity == 0.15)
        #expect(shadowView.shadowLayer.shadowRadius == 13)
        #expect(shadowView.shadowLayer.shadowOffset == CGSize(width: 0, height: -2))
        #expect(shadowView.shadowLayer.shadowPath != nil)

        shadowView.updateShadow(cornerRadius: 0)
        #expect(shadowView.shadowLayer.shadowOpacity == 0)
        #expect(shadowView.shadowLayer.shadowPath == nil)
    }

    @Test func resizingHostOnlyResizesVisibleActiveViewNotHiddenSiblings() {
        let host = makeHost()
        let first = TrackingContentView()
        let second = TrackingContentView()

        host.host(contentView: first)
        host.host(contentView: second)

        let originalFirstFrame = first.frame
        host.frame = NSRect(x: 0, y: 0, width: 1200, height: 800)
        host.layoutSubtreeIfNeeded()

        #expect(second.frame == host.bounds)
        #expect(first.frame == originalFirstFrame)

        // Switching back to the hidden sibling lazily resizes it to the new host bounds
        host.host(contentView: first)
        #expect(first.frame == host.bounds)
    }

    @Test func navigationScriptAvoidsHoverRAFAndDebouncesReplaceState() {
        let navScript = LinoBrowserScripts.userScripts().first(where: { $0.name == "lino-navigation" })
        #expect(navScript != nil)
        let source = navScript?.source ?? ""
        #expect(source.contains("hoverProbeTimer"))
        #expect(!source.contains("hoverRafId"))
        #expect(source.contains("notifyChange(true, 250)"))
        #expect(source.contains("pendingReplaceStateOnly"))
        #expect(source.contains("pruneDisconnectedMedia()"))
        #expect(source.contains("scheduleRemovalCheck(true)"))
        // Capture-phase `scroll` avoids global `wheel` listeners that trigger WebKit updateEventRegions rounded-rect math.
        #expect(source.contains("addEventListener('scroll'"))
        #expect(!source.contains("addEventListener('wheel'"))
    }

    @Test func browserPageAppliesSafariParityAndRenderingPerformancePreferences() {
        let profile = BrowserEngineProfile(identifier: UUID(), isPrivate: true)
        let config = BrowserPageConfiguration.linoDefault(
            userScripts: [],
            privacySettings: SpacePrivacySettings()
        )
        let page = BrowserPage(profile: profile, configuration: config, delegate: nil)
        defer { page.teardown() }

        let webView = page.contentView as? WKWebView
        let prefs = webView?.configuration.preferences
        #expect(prefs != nil)
        if let prefs {
            let getter = NSSelectorFromString("_hiddenPageDOMTimerThrottlingAutoIncreases")
            if let method = class_getInstanceMethod(type(of: prefs), getter) {
                typealias BoolGetter = @convention(c) (AnyObject, Selector) -> Bool
                let fn = unsafeBitCast(method_getImplementation(method), to: BoolGetter.self)
                #expect(fn(prefs, getter) == true)
            }
            let featuresSel = NSSelectorFromString("_features")
            let isEnabledSel = NSSelectorFromString("_isEnabledForFeature:")
            if WKPreferences.responds(to: featuresSel),
               let features = WKPreferences.perform(featuresSel)?.takeUnretainedValue() as? [AnyObject],
               let method = class_getInstanceMethod(type(of: prefs), isEnabledSel)
            {
                typealias FeatureGetter = @convention(c) (AnyObject, Selector, AnyObject) -> Bool
                let isEnabled = unsafeBitCast(method_getImplementation(method), to: FeatureGetter.self)
                let keySel = NSSelectorFromString("key")
                var states: [String: Bool] = [:]
                for feature in features {
                    if feature.responds(to: keySel),
                       let key = feature.perform(keySel)?.takeUnretainedValue() as? String
                    {
                        states[key] = isEnabled(prefs, isEnabledSel, feature)
                    }
                }
                // Keep experimental LayerBasedSVGEngineEnabled off (Safari default) to avoid animated SVG layer/blur storms.
                #expect(states["LayerBasedSVGEngineEnabled"] == false)
                #expect(states["AcceleratedCompositingForFixedPositionEnabled"] == true)
                #expect(states["ThreadedTimeBasedAnimationsEnabled"] == true)
            }
        }
    }

    @Test func browserEngineProcessPoolEnablesPSONAndDisablesProcessCache() {
        let pool = BrowserEngine.shared.processPool(isPrivate: true)
        let configSel = NSSelectorFromString("_configuration")
        guard pool.responds(to: configSel),
              let cfg = pool.perform(configSel)?.takeUnretainedValue() as? NSObject
        else {
            return
        }
        #expect((cfg.value(forKey: "suspendsWebProcessesAggressivelyOnMemoryPressure") as? Bool) == true)
        #expect((cfg.value(forKey: "processSwapsOnNavigation") as? Bool) == true)
        #expect((cfg.value(forKey: "usesWebProcessCache") as? Bool) == false)
    }

    @Test func mainWindowEnablesMouseMovedWithoutRootHostingWrapperAndRoutesClicks() async throws {
        NSApp.setActivationPolicy(.regular)
        NSApp.activate(ignoringOtherApps: true)
        let services = WindowServicesHost(isPrivate: true)
        let shell = BrowserShellViewController(services: services)
        let window = WindowFactory.makeMainWindow(
            contentViewController: shell,
            size: CGSize(width: 1200, height: 800),
            minSize: NSSize(width: 500, height: 360)
        )
        defer { window.close() }
        try await Task.sleep(nanoseconds: 250_000_000)

        #expect(window.acceptsMouseMovedEvents)
        #expect(window.contentViewController === shell)
        #expect(window.minSize == NSSize(width: 500, height: 360))
        // Window root must not be wrapped in SwiftUI NSHostingView (which adds FocusTapGestureRecognizer).
        #expect(window.contentView?.gestureRecognizers.isEmpty == true)

        let tab = try #require(services.tabManager.openTab(
            url: URL(string: "data:text/html,ok")!,
            historyManager: services.historyManager,
            downloadManager: services.downloadManager,
            focusAfterOpening: true,
            isPrivate: true
        ))
        try await Task.sleep(nanoseconds: 250_000_000)
        window.contentView?.layoutSubtreeIfNeeded()

        let pageView = try #require(tab.browserPage?.contentView as? WKWebView)
        let cv = try #require(window.contentView)
        for point in [NSPoint(x: 360, y: 120), NSPoint(x: 600, y: 400), NSPoint(x: 950, y: 650)] {
            let hit = cv.hitTest(point)
            #expect(hit === pageView || hit?.isDescendant(of: pageView) == true)
        }

        // Verify mouseMoved, 120ms trackpad click with 2px micro-jitter, and hover reach WKWebView directly.
        let html = """
        <!doctype html><html><body style="margin:0;height:100vh">
        <style>.tile:hover{background:#888}</style>
        <div id="grid" style="display:grid;grid-template-columns:repeat(4,1fr);height:100%"></div>
        <script>
        window.__moves = 0; window.__clicks = 0; window.__maxDt = 0;
        const grid = document.getElementById('grid');
        for (let i = 0; i < 8; i++) {
            const d = document.createElement('div');
            d.className = 'tile';
            let downAt = 0;
            d.addEventListener('pointerdown', () => { downAt = performance.now(); });
            d.addEventListener('pointerup', () => { window.__maxDt = Math.max(window.__maxDt, performance.now() - downAt); });
            d.addEventListener('click', () => window.__clicks++);
            grid.appendChild(d);
        }
        document.addEventListener('pointermove', () => window.__moves++);
        </script></body></html>
        """
        pageView.loadHTMLString(html, baseURL: URL(string: "https://example.com"))
        var ready = false
        for _ in 0..<160 {
            if let ok = try? await pageView.evaluateJavaScript("typeof window.__moves === 'number'") as? Bool, ok {
                ready = true
                break
            }
            try await Task.sleep(nanoseconds: 50_000_000)
        }
        try #require(ready)
        window.makeKeyAndOrderFront(nil)
        NSApp.activate(ignoringOtherApps: true)
        for i in 0..<6 {
            let pt = NSPoint(x: 340 + CGFloat((i % 3) * 220), y: 150 + CGFloat((i / 3) * 240))
            if let ev = NSEvent.mouseEvent(with: .mouseMoved, location: pt, modifierFlags: [], timestamp: ProcessInfo.processInfo.systemUptime, windowNumber: window.windowNumber, context: nil, eventNumber: i + 1, clickCount: 0, pressure: 0) {
                NSApp.sendEvent(ev)
            }
            try await Task.sleep(nanoseconds: 8_000_000)
            if let down = NSEvent.mouseEvent(with: .leftMouseDown, location: pt, modifierFlags: [], timestamp: ProcessInfo.processInfo.systemUptime, windowNumber: window.windowNumber, context: nil, eventNumber: 100 + i * 3, clickCount: 1, pressure: 1) {
                NSApp.sendEvent(down)
            }
            try await Task.sleep(nanoseconds: i == 0 ? 60_000_000 : 8_000_000)
            if i == 0, let drag = NSEvent.mouseEvent(with: .leftMouseDragged, location: NSPoint(x: pt.x + 2, y: pt.y + 1), modifierFlags: [], timestamp: ProcessInfo.processInfo.systemUptime, windowNumber: window.windowNumber, context: nil, eventNumber: 100 + i * 3 + 1, clickCount: 1, pressure: 1) {
                NSApp.sendEvent(drag)
                try await Task.sleep(nanoseconds: 60_000_000)
            }
            if let up = NSEvent.mouseEvent(with: .leftMouseUp, location: i == 0 ? NSPoint(x: pt.x + 2, y: pt.y + 1) : pt, modifierFlags: [], timestamp: ProcessInfo.processInfo.systemUptime, windowNumber: window.windowNumber, context: nil, eventNumber: 100 + i * 3 + 2, clickCount: 1, pressure: 0) {
                NSApp.sendEvent(up)
            }
            try await Task.sleep(nanoseconds: 8_000_000)
        }
        try await Task.sleep(nanoseconds: 100_000_000)
        let moves = (try? await pageView.evaluateJavaScript("window.__moves") as? Int) ?? 0
        let clicks = (try? await pageView.evaluateJavaScript("window.__clicks") as? Int) ?? 0
        let hovered = (try? await pageView.evaluateJavaScript("document.querySelectorAll('.tile:hover').length") as? Int) ?? 0
        let maxDt = (try? await pageView.evaluateJavaScript("window.__maxDt") as? Double) ?? 9999
        #expect(moves >= 4)
        #expect(clicks == 6)
        #expect(hovered == 1)
        #expect(maxDt < 300)
    }

    private func makeHost() -> BrowserPageHostView {
        BrowserPageHostView(frame: NSRect(x: 0, y: 0, width: 800, height: 600))
    }
}

private final class TrackingContentView: NSView {
    var superviewTransitions = 0
    var removeFromSuperviewCalls = 0

    override func removeFromSuperview() {
        removeFromSuperviewCalls += 1
        super.removeFromSuperview()
    }

    override func viewWillMove(toSuperview newSuperview: NSView?) {
        superviewTransitions += 1
        super.viewWillMove(toSuperview: newSuperview)
    }
}
