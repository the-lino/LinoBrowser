import AppKit
@testable import Lino
import Network
import SwiftData
import SwiftUI
import Testing
import WebKit

@Suite(.serialized)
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
        #expect(webView.configuration.preferences.inactiveSchedulingPolicy == .throttle)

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
        #expect(preview.isHidden == true)

        preview.update(text: "https://example.com/article")
        #expect(preview.hitTest(NSPoint(x: 16, y: 12)) == nil)
        #expect(preview.subviews.isEmpty)
        #expect(preview.isShowingPill == true)
        #expect(preview.isHidden == false)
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
        // Link hover is handled natively by WebKit `_webView:mouseDidMoveOverElement:withFlags:userInfo:`;
        // keep JS completely free of global mouseover/mouseout/wheel listeners and attach scroll lazily.
        #expect(!source.contains("hoverRafId"))
        #expect(!source.contains("addEventListener('mouseover'"))
        #expect(!source.contains("addEventListener('mouseout'"))
        #expect(!source.contains("addEventListener('wheel'"))
        #expect(!source.contains("addEventListener('scroll'"))
        #expect(source.contains("scheduleFaviconRefresh"))
        #expect(source.contains("lastDataFaviconSentAt"))
        #expect(source.contains("notifyChange(true, 250)") || source.contains("notifyChange(false, delay)"))
        #expect(source.contains("pendingReplaceStateOnly"))
        #expect(source.contains("pruneDisconnectedMedia()"))
        #expect(source.contains("scheduleRemovalCheck(true)"))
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
            let checkBoolPref: (String) -> Bool? = { name in
                let sel = NSSelectorFromString(name)
                guard let method = class_getInstanceMethod(type(of: prefs), sel) else { return nil }
                typealias BoolGetter = @convention(c) (AnyObject, Selector) -> Bool
                let fn = unsafeBitCast(method_getImplementation(method), to: BoolGetter.self)
                return fn(prefs, sel)
            }
            if let value = checkBoolPref("_hiddenPageDOMTimerThrottlingAutoIncreases") {
                #expect(value == true)
            }
            if let value = checkBoolPref("_pageVisibilityBasedProcessSuppressionEnabled") {
                #expect(value == true)
            }
            if let value = checkBoolPref("_invisibleMediaAutoplayNotPermitted") {
                #expect(value == true)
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
                #expect(states["RequestIdleCallbackEnabled"] == true)
                #expect(states["EventHandlerDrivenSmoothKeyboardScrollingEnabled"] == true)
                #expect(states["IsAccessibilityIsolatedTreeEnabled"] == true)
                #expect(states["AsynchronousSpellCheckingEnabled"] == true)
                #expect(states["MultiProcessBackForwardCacheEnabled"] == true)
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
        #expect((cfg.value(forKey: "prewarmsProcessesAutomatically") as? Bool) == true)
    }

    @Test func detachingWebViewMidScrollClearsActiveScrollAndFlushesDeferredCallbacks() async throws {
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
        host.host(page: page)

        // Start a scroll gesture (.began) without sending .ended, then detach (simulating tab switch mid-scroll).
        if let cg = CGEvent(scrollWheelEvent2Source: nil, units: .pixel, wheelCount: 1, wheel1: -20, wheel2: 0, wheel3: 0) {
            cg.setIntegerValueField(.scrollWheelEventIsContinuous, value: 1)
            cg.setIntegerValueField(.scrollWheelEventScrollPhase, value: 1)
            if let nsEv = NSEvent(cgEvent: cg) {
                webView.scrollWheel(with: nsEv)
            }
        }
        #expect(page.isActivelyScrolling == true)

        var flushedCallback = false
        page.performWhenNotScrolling {
            flushedCallback = true
        }
        #expect(flushedCallback == false)

        // Detaching from the window must clear active-scrolling immediately and flush deferred callbacks.
        host.host(page: nil)
        #expect(page.isActivelyScrolling == false)
        #expect(flushedCallback == true)
    }

    @Test func autofillLoaderSkipsSearchboxAndPatchedRuntimeHandlesHeavySPAMutationsWithoutLeaks() async throws {
        let secret = "stress-secret-\(UUID().uuidString)"
        let loader = DuckDuckGoAutofillScriptBuilder.buildLoaderScript(secret: secret)
        let runtime = try #require(
            DuckDuckGoAutofillScriptBuilder.buildScript(
                secret: secret,
                languageCode: "en",
                isEnabled: true,
                isAutofillEnabled: true,
                isSaveEnabled: true
            )
        )
        #expect(loader.contains("searchbox") && loader.contains(#"[role="search"]"#))
        #expect(runtime.contains("bufferSize: 250"))
        #expect(runtime.contains("runDeferredScan"))
        #expect(runtime.contains("this._mutObs?.disconnect()"))
        #expect(runtime.contains("this._sizePerfObs?.disconnect()"))
        #expect(runtime.contains("element.childElementCount > 40"))

        // Verify patched 804 KB runtime executes cleanly in WKWebView under a 500-node SPA mutation + click storm.
        let cfg = WKWebViewConfiguration()
        let wv = WKWebView(frame: NSRect(x: 0, y: 0, width: 600, height: 400), configuration: cfg)
        wv.loadHTMLString(
            """
            <!doctype html><html><body>
            <form id="f"><input type="text" name="username" /><input type="password" name="password" /></form>
            <div id="feed"></div>
            </body></html>
            """,
            baseURL: URL(string: "https://example.com/app")!
        )
        try await Task.sleep(nanoseconds: 250_000_000)

        let evalErr: Error? = await withCheckedContinuation { cont in
            wv.evaluateJavaScript(runtime, in: nil, in: BrowserPage.autofillWorld) { result in
                switch result {
                case .success: cont.resume(returning: nil)
                case .failure(let err): cont.resume(returning: err)
                }
            }
        }
        #expect(evalErr == nil)

        // Mutate 300 nodes + remove 300 nodes + dispatch 20 clicks and verify fast main-thread completion.
        let stormMs = try await wv.callAsyncJavaScript("""
            const feed = document.getElementById('feed');
            const t0 = performance.now();
            for (let round = 0; round < 5; round++) {
                const frag = document.createDocumentFragment();
                for (let i = 0; i < 100; i++) {
                    const div = document.createElement('div');
                    div.textContent = 'Row ' + round + '-' + i;
                    frag.appendChild(div);
                }
                feed.appendChild(frag);
                while (feed.childElementCount > 100) {
                    feed.removeChild(feed.firstChild);
                }
            }
            for (let c = 0; c < 20; c++) {
                feed.dispatchEvent(new PointerEvent('pointerdown', { bubbles: true }));
            }
            await new Promise(r => setTimeout(r, 30));
            return performance.now() - t0;
        """, arguments: [:], in: nil, contentWorld: .page) as? Double
        #expect((stormMs ?? 9999) < 1500)
    }

    @Test func browserPageDeepFreezesResumesWithoutReloadAndTearsDownSafely() async throws {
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
        host.host(page: page)
        webView.loadHTMLString(
            "<!doctype html><html><body><script>window.__linoFrozenCheck = 123;</script>ok</body></html>",
            baseURL: URL(string: "https://example.com")
        )
        var ready = false
        for _ in 0..<80 {
            if let val = try? await webView.evaluateJavaScript("window.__linoFrozenCheck") as? Int, val == 123 {
                ready = true
                break
            }
            try await Task.sleep(nanoseconds: 50_000_000)
        }
        try #require(ready)

        // While attached to window, freezing is declined.
        #expect(page.freezePageIfEligible() == false)
        #expect(page.freezeState == .active)

        // Detach from window and deep-freeze.
        host.host(page: nil)
        #expect(webView.window == nil)

        let freezeResult: Bool = await withCheckedContinuation { continuation in
            let started = page.freezePageIfEligible { success in
                continuation.resume(returning: success)
            }
            if !started {
                continuation.resume(returning: false)
            }
        }
        #expect(freezeResult == true)
        #expect(page.freezeState == .frozen)

        // Calling evaluateJavaScript on a frozen page resumes cleanly without CRASH_IF_SUSPENDED
        // and preserves live JS/DOM state with zero reload.
        let preserved: Int? = await withCheckedContinuation { continuation in
            page.evaluateJavaScript("window.__linoFrozenCheck") { value, _ in
                continuation.resume(returning: value as? Int)
            }
        }
        #expect(preserved == 123)
        #expect(page.freezeState == .active)

        // Freeze a second time and verify direct teardown from .frozen closes cleanly without crashing.
        let frozenAgain: Bool = await withCheckedContinuation { continuation in
            let started = page.freezePageIfEligible { success in
                continuation.resume(returning: success)
            }
            if !started {
                continuation.resume(returning: false)
            }
        }
        #expect(frozenAgain == true)
        #expect(page.freezeState == .frozen)

        page.teardown()
        #expect(page.freezeState == .active)
        let isClosedSel = NSSelectorFromString("_isClosed")
        if let method = class_getInstanceMethod(type(of: webView), isClosedSel) {
            typealias GetterFn = @convention(c) (AnyObject, Selector) -> Bool
            let isClosed = unsafeBitCast(method_getImplementation(method), to: GetterFn.self)
            #expect(isClosed(webView, isClosedSel) == true)
        }
        // Freezing an already-closed page is a safe no-op.
        #expect(page.freezePageIfEligible() == false)
    }

    @Test func suspendWatchdogUnwindsViaResumeWithoutThrowingOnSuspendedWebView() async throws {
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
        host.host(page: page)
        webView.loadHTMLString(
            "<!doctype html><html><body><script>window.__linoWatchdogCheck = 456;</script>ok</body></html>",
            baseURL: URL(string: "https://example.com")
        )
        var ready = false
        for _ in 0..<80 {
            if let val = try? await webView.evaluateJavaScript("window.__linoWatchdogCheck") as? Int, val == 456 {
                ready = true
                break
            }
            try await Task.sleep(nanoseconds: 50_000_000)
        }
        try #require(ready)

        host.host(page: nil)
        #expect(webView.window == nil)

        // Trigger the suspend watchdog immediately while freezeState == .suspending and
        // WebPageProxy::suspend has already set m_isSuspended synchronously; unwinding must go
        // through _resumePage: instead of calling setAllMediaPlaybackSuspended(false) directly
        // (which triggers WebKit's THROW_IF_SUSPENDED NSInternalInconsistencyException).
        let started = page.freezePageIfEligible()
        #expect(started == true)
        #expect(page.freezeState == .suspending)
        page.firePendingFreezeWatchdogForTesting()

        // Wait for watchdog -> resumePageIfNeeded() -> .active to settle without throwing.
        for _ in 0..<80 {
            if page.freezeState == .active {
                break
            }
            try await Task.sleep(nanoseconds: 25_000_000)
        }
        #expect(page.freezeState == .active)

        let preserved: Int? = await withCheckedContinuation { continuation in
            page.evaluateJavaScript("window.__linoWatchdogCheck") { value, _ in
                continuation.resume(returning: value as? Int)
            }
        }
        #expect(preserved == 456)
    }

    /// Runs before `mainWindowEnablesMouseMovedWithoutRootHostingWrapperAndRoutesClicks` switches
    /// the XCTest host to `.regular` NSApp activation policy (whose outer XCTest autorelease pool
    /// does not drain between `Task.sleep` turns the way `NSApp.run()` does in production).
    @Test func closingWindowReleasesTabManagerAndBreaksTabRetainCycle() async throws {
        final class WeakRefs {
            weak var shell: BrowserShellViewController?
            weak var services: WindowServicesHost?
            weak var tabManager: TabManager?
            weak var downloadManager: DownloadManager?
            weak var historyManager: HistoryManager?
        }
        let refs = WeakRefs()

        // Create the window in a synchronous helper so Swift Debug (-Onone) async frames
        // do not keep temporary strong references across `await Task.sleep`.
        func makeTestWindow() -> NSWindow {
            let services = WindowServicesHost(isPrivate: true)
            let shell = BrowserShellViewController(services: services)
            refs.shell = shell
            refs.services = services
            refs.tabManager = services.tabManager
            refs.downloadManager = services.downloadManager
            refs.historyManager = services.historyManager

            let win = WindowFactory.makeMainWindow(
                contentViewController: shell,
                size: CGSize(width: 800, height: 600),
                minSize: NSSize(width: 500, height: 360)
            )
            _ = services.tabManager.openTab(
                url: URL(string: "about:blank")!,
                historyManager: services.historyManager,
                downloadManager: services.downloadManager,
                focusAfterOpening: true,
                isPrivate: true
            )
            return win
        }

        var window: NSWindow? = autoreleasepool { makeTestWindow() }
        try await Task.sleep(nanoseconds: 120_000_000)
        autoreleasepool { window?.close() }
        // Wait for next runloop turn where `teardownOnWindowClose` detaches `contentViewController`.
        try await Task.sleep(nanoseconds: 200_000_000)
        #expect(autoreleasepool { window?.contentViewController == nil })
        autoreleasepool { window = nil }
        for _ in 0..<20 {
            if refs.shell == nil && refs.services == nil && refs.tabManager == nil && refs.downloadManager == nil && refs.historyManager == nil {
                break
            }
            try await Task.sleep(nanoseconds: 50_000_000)
        }

        #expect(refs.shell == nil)
        #expect(refs.services == nil)
        #expect(refs.tabManager == nil)
        #expect(refs.downloadManager == nil)
        #expect(refs.historyManager == nil)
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
        try await Task.sleep(nanoseconds: 80_000_000)
        for i in 0..<6 {
            let pt = NSPoint(x: 340 + CGFloat((i % 3) * 220), y: 150 + CGFloat((i / 3) * 240))
            if let ev = NSEvent.mouseEvent(with: .mouseMoved, location: pt, modifierFlags: [], timestamp: ProcessInfo.processInfo.systemUptime, windowNumber: window.windowNumber, context: nil, eventNumber: i + 1, clickCount: 0, pressure: 0) {
                NSApp.sendEvent(ev)
            }
            try await Task.sleep(nanoseconds: 16_000_000)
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

    @Test func measureGlobalBrowserSmoothnessBaseline() async throws {
        // 1. Static script payload weight (every iframe vs main frame)
        let passkeyBytes = PasskeyScriptBuilder.buildScriptSource(platformAvailable: true).utf8.count
        let autofillLoaderBytes = DuckDuckGoAutofillScriptBuilder.buildLoaderScript(secret: "bench-secret").utf8.count
        let navScripts = LinoBrowserScripts.userScripts()
        let mainFrameScriptsBytes = navScripts.reduce(0) { $0 + $1.source.utf8.count }

        // 2. Live BrowserPage with full default Lino configuration (same as real browsing tab)
        let spaceID = UUID()
        let profile = BrowserEngineProfile(identifier: spaceID, isPrivate: false)
        let config = BrowserPageConfiguration.linoDefault(
            userScripts: navScripts,
            privacySettings: SpacePrivacySettings(),
            environmentSettings: SpaceEnvironmentSettings()
        )
        let page = BrowserPage(profile: profile, configuration: config, delegate: nil)
        defer { page.teardown() }
        let webView = try #require(page.contentView as? WKWebView)

        // Check WebKit capabilities on live BrowserPage
        let prefs = webView.configuration.preferences
        let featuresSel = NSSelectorFromString("_features")
        let isEnabledSel = NSSelectorFromString("_isEnabledForFeature:")
        var featureMap: [String: Bool] = [:]
        if WKPreferences.responds(to: featuresSel),
           let features = WKPreferences.perform(featuresSel)?.takeUnretainedValue() as? [AnyObject],
           let method = class_getInstanceMethod(type(of: prefs), isEnabledSel)
        {
            typealias FeatureGetter = @convention(c) (AnyObject, Selector, AnyObject) -> Bool
            let isEnabled = unsafeBitCast(method_getImplementation(method), to: FeatureGetter.self)
            let keySel = NSSelectorFromString("key")
            for feature in features {
                if feature.responds(to: keySel),
                   let key = feature.perform(keySel)?.takeUnretainedValue() as? String
                {
                    featureMap[key] = isEnabled(prefs, isEnabledSel, feature)
                }
            }
        }
        let incTimeoutSel = NSSelectorFromString("_incrementalRenderingSuppressionTimeout")
        var incTimeout: Double = -1
        if let method = class_getInstanceMethod(type(of: webView.configuration), incTimeoutSel) {
            typealias DoubleGetter = @convention(c) (AnyObject, Selector) -> Double
            incTimeout = unsafeBitCast(method_getImplementation(method), to: DoubleGetter.self)(webView.configuration, incTimeoutSel)
        }

        // Load rich page and measure:
        // (a) native requestIdleCallback availability
        // (b) Function.prototype.toString native integrity (unpatched check via .name & prototype)
        // (c) 20-iframe creation + document_start/end time (mirrors Speedometer 3.1)
        // (d) DOM + querySelectorAll + style-recalc + mouseover/mouseout sweep
        // (e) SPA title/replaceState favicon DOM scan count
        let html = """
        <!doctype html><html><head>
        <meta name="theme-color" content="#1e293b">
        <link rel="icon" href="https://example.com/favicon.png" sizes="32x32">
        <title>Bench Page</title>
        </head><body>
        <div id="root"></div>
        <script>
        (function() {
            // Instrument querySelectorAll to count favicon/media/input scans during SPA updates
            window.__qsaCount = 0;
            window.__faviconQsaCount = 0;
            const origQSA = Document.prototype.querySelectorAll;
            Document.prototype.querySelectorAll = function(sel) {
                window.__qsaCount++;
                if (typeof sel === 'string' && sel.indexOf('icon') !== -1) window.__faviconQsaCount++;
                return origQSA.apply(this, arguments);
            };
            const root = document.getElementById('root');
            const frag = document.createDocumentFragment();
            for (let i = 0; i < 600; i++) {
                const row = document.createElement('div');
                row.className = 'row-' + (i % 10);
                const a = document.createElement('a');
                a.href = 'https://example.com/item/' + i;
                a.textContent = 'Item ' + i;
                row.appendChild(a);
                frag.appendChild(row);
            }
            root.appendChild(frag);
            window.__benchReady = true;
        })();
        </script></body></html>
        """
        webView.loadHTMLString(html, baseURL: URL(string: "https://example.com/bench")!)
        var ready = false
        for _ in 0..<100 {
            if let ok = try? await webView.evaluateJavaScript("window.__benchReady === true") as? Bool, ok {
                ready = true
                break
            }
            try await Task.sleep(nanoseconds: 30_000_000)
        }
        try #require(ready)
        // Wait for atDocumentEnd scripts to settle
        try await Task.sleep(nanoseconds: 150_000_000)

        let metrics = try await webView.callAsyncJavaScript("""
            const hasRIC = typeof window.requestIdleCallback === 'function';
            // Check whether Function.prototype.toString was monkey-patched (a native builtin has no own prototype & native call speed)
            const t0ToString = performance.now();
            let toStringLen = 0;
            const sampleFn = Array.prototype.map;
            for (let i = 0; i < 20000; i++) {
                toStringLen += Function.prototype.toString.call(sampleFn).length;
            }
            const toString20kMs = performance.now() - t0ToString;

            // Measure 20-iframe creation & load (same-origin https)
            const t0Iframes = performance.now();
            await Promise.all(Array.from({ length: 20 }, (_, i) => new Promise((resolve) => {
                const f = document.createElement('iframe');
                f.style.display = 'none';
                f.srcdoc = '<!doctype html><html><body><div>frame ' + i + '</div></body></html>';
                f.onload = () => resolve();
                document.body.appendChild(f);
            })));
            const iframes20Ms = performance.now() - t0Iframes;

            // Measure 1000 mouseover + mouseout element transitions (simulating cursor sweep across dense UI)
            const rows = document.querySelectorAll('#root > div');
            const t0Mouse = performance.now();
            for (let i = 0; i < 500; i++) {
                const a = rows[i % rows.length];
                const b = rows[(i + 1) % rows.length];
                a.dispatchEvent(new MouseEvent('mouseout', { bubbles: true, relatedTarget: b }));
                b.dispatchEvent(new MouseEvent('mouseover', { bubbles: true, relatedTarget: a }));
            }
            const mouseSweepMs = performance.now() - t0Mouse;

            // Measure SPA title + replaceState storm (20 updates) favicon QSA count
            const qsaBefore = window.__faviconQsaCount;
            for (let i = 0; i < 20; i++) {
                document.title = 'Bench Page ' + i;
                history.replaceState(null, '', '/bench/' + i);
            }
            await new Promise((r) => setTimeout(r, 350));
            const faviconQsaAfterStorm = window.__faviconQsaCount - qsaBefore;

            return {
                hasRIC,
                toString20kMs,
                toStringLen,
                iframes20Ms,
                mouseSweepMs,
                faviconQsaAfterStorm
            };
        """, arguments: [:], in: nil, contentWorld: .page) as? [String: Any]

        // 3. Measure Space Isolation script overhead (iframe.contentWindow x 5000 + fetch headers)
        var isoSettings = SpaceEnvironmentSettings.defaultSettings(for: UUID())
        isoSettings.isIsolationEnabled = true
        isoSettings.languageMode = .custom(["en-US", "en"])
        isoSettings.timezoneMode = .custom("America/New_York")
        let isoSource = BrowserEnvironmentScriptBuilder.buildScriptSource(for: isoSettings, fingerprintSeed: 0x12345678, nativeTimeZoneApplied: true)
        let isoCfg = WKWebViewConfiguration()
        isoCfg.userContentController.addUserScript(WKUserScript(source: isoSource, injectionTime: .atDocumentStart, forMainFrameOnly: false, in: .page))
        let isoWV = WKWebView(frame: NSRect(x: 0, y: 0, width: 400, height: 300), configuration: isoCfg)
        isoWV.loadHTMLString("<!doctype html><html><body><iframe id='f'></iframe></body></html>", baseURL: URL(string: "https://example.com/")!)
        try await Task.sleep(nanoseconds: 250_000_000)
        let isoMetrics = try await isoWV.callAsyncJavaScript("""
            const f = document.getElementById('f');
            const t0 = performance.now();
            let acc = 0;
            for (let i = 0; i < 3000; i++) {
                if (f.contentWindow) acc++;
            }
            const contentWindow3kMs = performance.now() - t0;
            return { contentWindow3kMs, acc };
        """, arguments: [:], in: nil, contentWorld: .page) as? [String: Any]

        // 4. Measure Userscript navigation hot-path (200 navigations with 3 enabled userscripts)
        let tmpUSDir = FileManager.default.temporaryDirectory.appendingPathComponent("lino-bench-us-\(UUID().uuidString)")
        defer { try? FileManager.default.removeItem(at: tmpUSDir) }
        let usStore = UserscriptStore(baseDirectory: tmpUSDir)
        let usSpaceID = UUID()
        for i in 0..<3 {
            let src = """
            // ==UserScript==
            // @name Bench Script \(i)
            // @match https://example.com/*
            // @grant GM_getValue
            // @grant GM_setValue
            // ==/UserScript==
            console.log('bench \(i)');
            """ + String(repeating: "// padding line to simulate realistic userscript size\n", count: 200)
            let draft = await usStore.prepareInstall(source: src, fetchRequires: false)
            _ = try usStore.commitInstall(draft)
        }
        let usTargetURL = URL(string: "https://example.com/article/1")!
        let t0US = CFAbsoluteTimeGetCurrent()
        for _ in 0..<200 {
            _ = UserscriptRuntimeBuilder.buildUserScripts(
                for: usTargetURL,
                spaceID: usSpaceID,
                isPrivate: false,
                isChallengeBypassActive: false,
                world: BrowserPage.userscriptWorld,
                store: usStore
            )
        }
        let userscript200NavMs = (CFAbsoluteTimeGetCurrent() - t0US) * 1000.0

        // 5. Measure FaviconService.isSavedFaviconStale x 500 calls
        let tmpFavFile = FileManager.default.temporaryDirectory.appendingPathComponent("lino-bench-fav-\(UUID().uuidString).png")
        try Data([0x89, 0x50, 0x4E, 0x47]).write(to: tmpFavFile)
        defer { try? FileManager.default.removeItem(at: tmpFavFile) }
        let t0Fav = CFAbsoluteTimeGetCurrent()
        for _ in 0..<500 {
            _ = FaviconService.shared.isSavedFaviconStale(at: tmpFavFile)
        }
        let faviconStale500Ms = (CFAbsoluteTimeGetCurrent() - t0Fav) * 1000.0

        // 6. Measure BrowserPage creation (5 tabs)
        let t0Create = CFAbsoluteTimeGetCurrent()
        var createdPages: [BrowserPage] = []
        for _ in 0..<5 {
            let p = BrowserPage(profile: profile, configuration: config, delegate: nil)
            createdPages.append(p)
        }
        let create5PagesMs = (CFAbsoluteTimeGetCurrent() - t0Create) * 1000.0
        for p in createdPages { p.teardown() }

        print("""
        === LINO GLOBAL PERF BENCHMARK ===
        passkey_bytes=\(passkeyBytes)
        autofill_loader_bytes=\(autofillLoaderBytes)
        main_frame_scripts_bytes=\(mainFrameScriptsBytes)
        feature_RequestIdleCallback=\(featureMap["RequestIdleCallbackEnabled"] ?? false)
        feature_IsAccessibilityIsolatedTree=\(featureMap["IsAccessibilityIsolatedTreeEnabled"] ?? false)
        feature_ScrollAnimator=\(featureMap["ScrollAnimatorEnabled"] ?? false)
        feature_LinkPrefetch=\(featureMap["LinkPrefetchEnabled"] ?? false)
        feature_SpeculationRulesPrefetch=\(featureMap["SpeculationRulesPrefetchEnabled"] ?? false)
        feature_LayerBasedSVG=\(featureMap["LayerBasedSVGEngineEnabled"] ?? false)
        incremental_render_timeout=\(incTimeout)
        live_has_requestIdleCallback=\(metrics?["hasRIC"] ?? false)
        live_webView_themeColor_nonNil=\(webView.themeColor != nil)
        toString_20k_ms=\(String(format: "%.2f", (metrics?["toString20kMs"] as? Double) ?? -1))
        iframes_20_ms=\(String(format: "%.2f", (metrics?["iframes20Ms"] as? Double) ?? -1))
        mouse_sweep_500_ms=\(String(format: "%.2f", (metrics?["mouseSweepMs"] as? Double) ?? -1))
        favicon_qsa_after_spa_storm=\(metrics?["faviconQsaAfterStorm"] ?? -1)
        iso_contentWindow_3k_ms=\(String(format: "%.2f", (isoMetrics?["contentWindow3kMs"] as? Double) ?? -1))
        userscript_200_nav_ms=\(String(format: "%.2f", userscript200NavMs))
        favicon_stale_500_ms=\(String(format: "%.2f", faviconStale500Ms))
        create_5_pages_ms=\(String(format: "%.2f", create5PagesMs))
        ==================================
        """)

        #expect(metrics != nil)
        #expect(featureMap["RequestIdleCallbackEnabled"] == true)
        #expect(featureMap["IsAccessibilityIsolatedTreeEnabled"] == true)
        #expect(featureMap["LinkPrefetchEnabled"] == true)
        #expect(featureMap["SpeculationRulesPrefetchEnabled"] == true)
        #expect(featureMap["LayerBasedSVGEngineEnabled"] == false)
        #expect(incTimeout == 1.0)
        #expect((metrics?["hasRIC"] as? Bool) == true)
        #expect(webView.themeColor != nil)
        #expect((metrics?["faviconQsaAfterStorm"] as? Int) == 0)
        #expect(passkeyBytes < 10_000)
        #expect(!PasskeyScriptBuilder.buildScriptSource(platformAvailable: true).contains("Function.prototype"))
    }

    @Test func measureGlobalAppSmoothnessBenchmarks() async throws {
        // 1. L10n.string x 5,000 (cold-included + steady-state warm UI render hot path)
        let l10nKeys = [
            "Close Tab", "Pin Tab", "Unpin Tab", "Keep Site Active",
            "Allow Site to Sleep", "Search the web or enter url...",
            "Duplicate Tab", "Copy URL", "Go Back", "Go Forward"
        ]
        let t0L10n = CFAbsoluteTimeGetCurrent()
        var l10nLen = 0
        for i in 0..<5_000 {
            l10nLen &+= L10n.string(l10nKeys[i % l10nKeys.count]).count
        }
        let l10n5000Ms = (CFAbsoluteTimeGetCurrent() - t0L10n) * 1000.0
        let t0L10nWarm = CFAbsoluteTimeGetCurrent()
        for i in 0..<5_000 {
            l10nLen &+= L10n.string(l10nKeys[i % l10nKeys.count]).count
        }
        let l10nWarm5000Ms = (CFAbsoluteTimeGetCurrent() - t0L10nWarm) * 1000.0

        // 2. Theme color accesses x 10,000
        let t0Theme = CFAbsoluteTimeGetCurrent()
        var themeHash = 0
        for i in 0..<10_000 {
            let th = Theme(colorScheme: (i & 1) == 0 ? .dark : .light)
            _ = th.background
            _ = th.activeTabBackground
            _ = th.mutedBackground
            _ = th.invertedSolidWindowBackgroundColor
            _ = th.popoverBackground
            _ = th.launcherMainBackground
            _ = th.accent
            themeHash &+= 1
        }
        let theme10000Ms = (CFAbsoluteTimeGetCurrent() - t0Theme) * 1000.0

        // 3. Color(hex:) parsing x 5,000
        let hexSamples = ["#0F0E0E", "#141414", "#f3e5d6", "#4A6FA5", "#FF6969", "#1E293B", "#fff", "#80123456"]
        let t0Hex = CFAbsoluteTimeGetCurrent()
        var hexColorsCount = 0
        for i in 0..<5_000 {
            _ = Color(hex: hexSamples[i % hexSamples.count])
            hexColorsCount &+= 1
        }
        let colorHex5000Ms = (CFAbsoluteTimeGetCurrent() - t0Hex) * 1000.0

        // 4. isValidURL x 5,000 (Launcher / URLBar per-keystroke check)
        let urlInputs = [
            "g", "gi", "git", "github.com", "https://linux.do/t/123",
            "how to optimize swiftui browser", "localhost:3000", "192.168.1.1",
            "chatgpt.com/c/abc", "swift performance tips"
        ]
        let t0ValidURL = CFAbsoluteTimeGetCurrent()
        var validCount = 0
        for i in 0..<5_000 {
            if isValidURL(urlInputs[i % urlInputs.count]) { validCount &+= 1 }
        }
        let isValidURL5000Ms = (CFAbsoluteTimeGetCurrent() - t0ValidURL) * 1000.0

        // 5. LauncherSuggestionRanker canonicalURLKey + displayURL x 2,000
        let sampleURLs = [
            URL(string: "https://www.github.com/apple/swift/pulls")!,
            URL(string: "https://linux.do/t/topic/123456?utm_source=feed&page=2")!,
            URL(string: "https://chatgpt.com/c/67890-abcdef")!,
            URL(string: "https://docs.swift.org/swift-book/documentation/the-swift-programming-language/")!,
            URL(string: "https://www.zhihu.com/question/12345678?utm_medium=social&id=99")!
        ]
        let t0Canon = CFAbsoluteTimeGetCurrent()
        var canonLen = 0
        for i in 0..<2_000 {
            let u = sampleURLs[i % sampleURLs.count]
            canonLen &+= LauncherSuggestionRanker.canonicalURLKey(for: u).count
            canonLen &+= LauncherSuggestionRanker.displayURL(for: u).count
        }
        let canonical2000Ms = (CFAbsoluteTimeGetCurrent() - t0Canon) * 1000.0

        // 6. History search & rank across 5,000 mixed English/Chinese items (5 queries)
        let now = Date()
        var historyItems: [HistoryMatch] = []
        historyItems.reserveCapacity(5_000)
        let cnTitles = ["知乎 - 有问题就会有答案", "哔哩哔哩弹幕视频网", "掘金技术社区", "微信公众平台", "小红书生活方式"]
        let enTitles = ["GitHub Repositories", "Linux.do Community Topic", "OpenAI ChatGPT Workspace", "Swift Evolution Proposal", "Apple Developer Documentation"]
        for i in 0..<5_000 {
            let isCN = (i % 3 == 0)
            let title = isCN ? "\(cnTitles[i % cnTitles.count]) 第\(i)篇" : "\(enTitles[i % enTitles.count]) #\(i)"
            let host = isCN ? "site\(i % 40).zhihu.com" : "site\(i % 40).github.com"
            let url = URL(string: "https://\(host)/path/\(i)")!
            historyItems.append(HistoryMatch(
                id: UUID(),
                url: url,
                title: title,
                faviconURL: url,
                faviconLocalFile: nil,
                lastAccessedAt: now.addingTimeInterval(Double(-i * 60)),
                visitCount: (i % 20) + 1
            ))
        }
        // Warm pinyin cache once to compare steady-state keystroke search
        for item in historyItems { _ = PinyinSearchIndex.keys(for: item.title) }
        let queries = ["git", "zhihu", "zh", "swift", "bili"]
        let t0Hist = CFAbsoluteTimeGetCurrent()
        var totalHits = 0
        for q in queries {
            let matched = LauncherSuggestionRanker.matchHistory(historyItems, query: q)
            let ranked = LauncherSuggestionRanker.rankAndDeduplicateHistory(matched, query: q, limit: 12, now: now)
            totalHits &+= ranked.count
        }
        let historySearch5000Ms = (CFAbsoluteTimeGetCurrent() - t0Hist) * 1000.0

        // 7. Rapid tab switching (100 switches) & background tab close broadcast count
        let memSchema = Schema([TabContainer.self, Lino.Tab.self, Folder.self, History.self, Download.self])
        let memConfig = ModelConfiguration(schema: memSchema, isStoredInMemoryOnly: true)
        let memContainer = try ModelContainer(for: memSchema, configurations: [memConfig])
        let memContext = ModelContext(memContainer)
        let media = MediaController()
        let tabManager = TabManager(
            modelContainer: memContainer,
            modelContext: memContext,
            mediaController: media,
            startBackgroundMaintenance: false
        )
        tabManager.suppressesWebViewCreation = true
        let space = try #require(tabManager.activeContainer)
        var benchTabs: [Lino.Tab] = []
        for i in 0..<40 {
            let t = Lino.Tab(
                url: URL(string: "https://bench\(i).example.com/page/\(i)")!,
                title: "Benchmark Tab \(i)",
                container: space,
                type: .normal,
                order: i + 1,
                tabManager: tabManager,
                isPrivate: false
            )
            memContext.insert(t)
            space.tabs.append(t)
            benchTabs.append(t)
        }
        tabManager.activateTab(benchTabs[0])

        let t0Switch = CFAbsoluteTimeGetCurrent()
        for i in 1...100 {
            tabManager.activateTab(benchTabs[i % 20])
        }
        let tabSwitch100Ms = (CFAbsoluteTimeGetCurrent() - t0Switch) * 1000.0

        var bgCloseBroadcasts = 0
        let cancellable = tabManager.objectWillChange.sink { _ in
            bgCloseBroadcasts += 1
        }
        tabManager.closeTab(tab: benchTabs[39], shouldTrackForRestore: false)
        cancellable.cancel()

        // 8. Rapid Cmd+W burst closing 40 normal tabs on a real on-disk SQLite store
        let tmpSQLiteDir = FileManager.default.temporaryDirectory.appendingPathComponent("lino-bench-db-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: tmpSQLiteDir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: tmpSQLiteDir) }
        let diskConfig = ModelConfiguration(schema: memSchema, url: tmpSQLiteDir.appendingPathComponent("bench.sqlite"))
        let diskContainer = try ModelContainer(for: memSchema, configurations: [diskConfig])
        let diskContext = ModelContext(diskContainer)
        let diskTabManager = TabManager(
            modelContainer: diskContainer,
            modelContext: diskContext,
            mediaController: MediaController(),
            startBackgroundMaintenance: false
        )
        diskTabManager.suppressesWebViewCreation = true
        let diskSpace = try #require(diskTabManager.activeContainer)
        var diskTabs: [Lino.Tab] = []
        for i in 0..<40 {
            let t = Lino.Tab(
                url: URL(string: "https://close\(i).example.com")!,
                title: "Close Tab \(i)",
                container: diskSpace,
                type: .normal,
                order: i + 1,
                tabManager: diskTabManager,
                isPrivate: false
            )
            diskContext.insert(t)
            diskSpace.tabs.append(t)
            diskTabs.append(t)
        }
        try diskContext.save()
        let t0Close = CFAbsoluteTimeGetCurrent()
        for t in diskTabs {
            diskTabManager.closeTab(tab: t, shouldTrackForRestore: false)
        }
        let close40DiskTabsMs = (CFAbsoluteTimeGetCurrent() - t0Close) * 1000.0

        // 9. AppSupportMigrator x 1,000
        let t0Migrator = CFAbsoluteTimeGetCurrent()
        for _ in 0..<1_000 {
            _ = AppSupportMigrator.migrateIfNeeded()
        }
        let migrator1000Ms = (CFAbsoluteTimeGetCurrent() - t0Migrator) * 1000.0

        // 10. SearchEngineService lookup x 500
        let t0SearchSvc = CFAbsoluteTimeGetCurrent()
        var engineHits = 0
        for i in 0..<500 {
            let svc = SearchEngineService()
            if svc.getDefaultSearchEngine(for: space.id) != nil { engineHits &+= 1 }
            if svc.findSearchEngine(for: (i & 1) == 0 ? "yt" : "gpt") != nil { engineHits &+= 1 }
        }
        let searchEngine500Ms = (CFAbsoluteTimeGetCurrent() - t0SearchSvc) * 1000.0

        // 11. Favicon decode (50 x 512x512 PNG files)
        let tmpIconDir = FileManager.default.temporaryDirectory.appendingPathComponent("lino-bench-icons-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: tmpIconDir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: tmpIconDir) }
        let rep = NSBitmapImageRep(
            bitmapDataPlanes: nil,
            pixelsWide: 512,
            pixelsHigh: 512,
            bitsPerSample: 8,
            samplesPerPixel: 4,
            hasAlpha: true,
            isPlanar: false,
            colorSpaceName: .deviceRGB,
            bytesPerRow: 0,
            bitsPerPixel: 0
        )!
        let pngData = rep.representation(using: .png, properties: [:])!
        var iconURLs: [URL] = []
        for i in 0..<50 {
            let u = tmpIconDir.appendingPathComponent("icon\(i).png")
            try pngData.write(to: u)
            iconURLs.append(u)
        }
        let t0Icon = CFAbsoluteTimeGetCurrent()
        var totalDecodedBytes = 0
        for u in iconURLs {
            if let decoded = LocalFavIconCache.decodeThumbnail(at: u) {
                totalDecodedBytes &+= decoded.costBytes
            }
        }
        let faviconDecode50Ms = (CFAbsoluteTimeGetCurrent() - t0Icon) * 1000.0
        let faviconDecodedKB = totalDecodedBytes / 1024

        // 12. Shift-left prewarmed first-keystroke HistoryManager search (1,500 rows on disk SQLite)
        let histMgr = HistoryManager(modelContainer: diskContainer, modelContext: diskContext)
        for i in 0..<1_500 {
            let h = History(
                url: URL(string: "https://hist\(i % 60).example.com/article/\(i)")!,
                title: (i % 2 == 0) ? "SwiftUI Performance Article \(i)" : "浏览器性能优化指南 \(i)",
                faviconURL: URL(string: "https://hist\(i % 60).example.com/favicon.ico")!,
                faviconLocalFile: nil,
                createdAt: now.addingTimeInterval(Double(-i * 30)),
                lastAccessedAt: now.addingTimeInterval(Double(-i * 30)),
                visitCount: (i % 10) + 1,
                containerID: diskSpace.id,
                container: nil
            )
            diskContext.insert(h)
        }
        try diskContext.save()
        await histMgr.prewarmCacheAndWait(for: diskSpace.id)
        let t0PrewarmedHist = CFAbsoluteTimeGetCurrent()
        let prewarmedRes = await histMgr.searchMatches("swiftui", activeContainerId: diskSpace.id, limit: 12)
        let prewarmedFirstHistorySearchMs = (CFAbsoluteTimeGetCurrent() - t0PrewarmedHist) * 1000.0

        print("""
        === LINO APP-WIDE SMOOTHNESS BENCHMARK ===
        l10n_5000_ms=\(String(format: "%.2f", l10n5000Ms)) (len=\(l10nLen))
        l10n_warm_5000_ms=\(String(format: "%.2f", l10nWarm5000Ms))
        theme_10000_ms=\(String(format: "%.2f", theme10000Ms)) (n=\(themeHash))
        color_hex_5000_ms=\(String(format: "%.2f", colorHex5000Ms)) (n=\(hexColorsCount))
        is_valid_url_5000_ms=\(String(format: "%.2f", isValidURL5000Ms)) (valid=\(validCount))
        canonical_display_url_2000_ms=\(String(format: "%.2f", canonical2000Ms)) (len=\(canonLen))
        history_search_5000_ms=\(String(format: "%.2f", historySearch5000Ms)) (hits=\(totalHits))
        tab_switch_100_ms=\(String(format: "%.2f", tabSwitch100Ms))
        bg_tab_close_broadcasts=\(bgCloseBroadcasts)
        close_40_disk_tabs_ms=\(String(format: "%.2f", close40DiskTabsMs))
        migrator_1000_ms=\(String(format: "%.2f", migrator1000Ms))
        search_engine_500_ms=\(String(format: "%.2f", searchEngine500Ms)) (hits=\(engineHits))
        favicon_decode_50_ms=\(String(format: "%.2f", faviconDecode50Ms))
        favicon_50_decoded_kb=\(faviconDecodedKB)
        prewarmed_first_history_search_ms=\(String(format: "%.2f", prewarmedFirstHistorySearchMs)) (hits=\(prewarmedRes.count))
        ==========================================
        """)

        #expect(l10nLen > 0)
        #expect(totalHits > 0)
        #expect(!prewarmedRes.isEmpty)
        #expect(bgCloseBroadcasts == 0)
        #expect(faviconDecodedKB < 1_024)
        #expect(validCount == 2500)
        #expect(isValidURL("github.com") == true)
        #expect(isValidURL("localhost:3000") == true)
        #expect(isValidURL("192.168.1.1") == true)
        #expect(isValidURL("how to optimize") == false)
        #expect(isValidURL("git") == false)
        #expect(Color(hex: "#FF0000").toHex() == "#FF0000")
        #expect(Color(hex: "#0F0").toHex() == "#00FF00")
        #expect(Color(hex: "#FF123456").toHex(includeAlpha: true) == "#123456FF")
    }

    @Test func measureLiveScrollSmoothnessAndCompositingBaseline() async throws {
        NSApp.setActivationPolicy(.regular)
        NSApp.activate(ignoringOtherApps: true)
        let services = WindowServicesHost(isPrivate: true)
        let shell = BrowserShellViewController(services: services)
        let window = WindowFactory.makeMainWindow(
            contentViewController: shell,
            size: CGSize(width: 1280, height: 820),
            minSize: NSSize(width: 500, height: 360)
        )
        defer { window.close() }
        try await Task.sleep(nanoseconds: 250_000_000)

        let tab = try #require(services.tabManager.openTab(
            url: URL(string: "https://example.com/feed/0")!,
            historyManager: services.historyManager,
            downloadManager: services.downloadManager,
            focusAfterOpening: true,
            isPrivate: true
        ))
        try await Task.sleep(nanoseconds: 250_000_000)
        window.contentView?.layoutSubtreeIfNeeded()

        let page = try #require(tab.browserPage)
        let webView = try #require(page.contentView as? WKWebView)

        // Load a heavy realistic SPA feed (sticky header, fixed badge, 500 rich cards with links/SVGs/shadows,
        // nested overflow scroller, and Discourse/X-style history.replaceState on scroll).
        let html = """
        <!doctype html><html><head><style>
        * { box-sizing: border-box; }
        body { margin: 0; font-family: -apple-system, system-ui, sans-serif; background: #f8fafc; color: #0f172a; }
        header { position: sticky; top: 0; height: 52px; background: rgba(255,255,255,0.92); backdrop-filter: blur(12px); border-bottom: 1px solid #e2e8f0; display: flex; align-items: center; padding: 0 20px; z-index: 20; }
        .fab { position: fixed; right: 24px; bottom: 24px; width: 48px; height: 48px; border-radius: 24px; background: #2563eb; color: #fff; display: flex; align-items: center; justify-content: center; box-shadow: 0 6px 18px rgba(37,99,235,0.35); z-index: 30; }
        .feed { max-width: 820px; margin: 0 auto; padding: 12px 16px; }
        .card { background: #fff; border: 1px solid #e2e8f0; border-radius: 12px; padding: 16px; margin-bottom: 12px; box-shadow: 0 1px 3px rgba(15,23,42,0.06); }
        .card a { color: #1d4ed8; font-weight: 600; text-decoration: none; display: block; font-size: 16px; margin-bottom: 6px; }
        .card a:hover { text-decoration: underline; }
        .meta { display: flex; gap: 10px; align-items: center; font-size: 12px; color: #64748b; }
        .nested { height: 140px; overflow-y: auto; border: 1px solid #e2e8f0; border-radius: 8px; padding: 8px; margin: 12px 0; background: #f1f5f9; }
        </style></head><body>
        <header><a id="hdrLink" href="https://example.com/home">Feed Header Link</a></header>
        <div class="fab">+</div>
        <div class="feed" id="feed"></div>
        <script>
        const feed = document.getElementById('feed');
        const frag = document.createDocumentFragment();
        for (let i = 0; i < 500; i++) {
            const card = document.createElement('article');
            card.className = 'card';
            card.innerHTML = '<div class="meta"><svg width="20" height="20" viewBox="0 0 20 20"><circle cx="10" cy="10" r="9" fill="#3b82f6"/></svg><span>Author ' + i + '</span><span>• ' + i + 'm ago</span></div>'
                + '<a href="https://example.com/post/' + i + '">Post Title Number ' + i + ' — Realistic Infinite Scroll Card With Multiple Elements</a>'
                + '<p>Lorem ipsum dolor sit amet, consectetur adipiscing elit. Sed do eiusmod tempor incididunt ut labore et dolore magna aliqua. Card index ' + i + '.</p>';
            if (i === 2) {
                const nested = document.createElement('div');
                nested.className = 'nested';
                nested.innerHTML = Array.from({length: 30}, (_, j) => '<div>Nested row ' + j + '</div>').join('');
                card.appendChild(nested);
            }
            frag.appendChild(card);
        }
        feed.appendChild(frag);

        // Simulate Discourse / ChatGPT / X scroll-driven replaceState updates
        let lastPostIdx = -1;
        window.addEventListener('scroll', () => {
            const idx = Math.floor(window.scrollY / 140);
            if (idx !== lastPostIdx) {
                lastPostIdx = idx;
                history.replaceState(null, '', '/feed/' + idx);
            }
        }, { passive: true });

        // Instrument rAF frame intervals during scroll
        window.__startScrollMeasure = () => {
            window.__rafDeltas = [];
            window.__measuring = true;
            let last = performance.now();
            function tick(now) {
                if (!window.__measuring) return;
                window.__rafDeltas.push(now - last);
                last = now;
                requestAnimationFrame(tick);
            }
            requestAnimationFrame(tick);
        };
        window.__stopScrollMeasure = () => {
            window.__measuring = false;
            const d = window.__rafDeltas.slice(2); // skip warmup
            d.sort((a, b) => a - b);
            const pct = (p) => d.length ? d[Math.min(d.length - 1, Math.floor(d.length * p))] : 0;
            const jank20 = d.filter(x => x > 20).length;
            const drop33 = d.filter(x => x > 33.4).length;
            return {
                frames: d.length,
                p50: pct(0.5),
                p95: pct(0.95),
                p99: pct(0.99),
                max: d.length ? d[d.length - 1] : 0,
                jank20,
                drop33,
                scrollY: window.scrollY
            };
        };
        window.__feedReady = true;
        </script></body></html>
        """
        webView.stopLoading()
        webView.loadHTMLString(html, baseURL: URL(string: "https://example.com/feed/0")!)
        var ready = false
        for _ in 0..<120 {
            if let ok = try? await webView.evaluateJavaScript("window.__feedReady === true") as? Bool, ok {
                ready = true
                break
            }
            try await Task.sleep(nanoseconds: 30_000_000)
        }
        try #require(ready)
        try await Task.sleep(nanoseconds: 250_000_000)

        // Dump WebKit scrolling tree
        let scrollingTree = (webView.perform(NSSelectorFromString("_scrollingTreeAsText"))?.takeUnretainedValue() as? String) ?? "<unavailable>"
        let hasMainThreadReason = scrollingTree.lowercased().contains("main thread scrolling")

        // Count Tab.hoverState updates and Tab.url changes during scroll!
        var hoverChangeCount = 0
        var urlChangeCount = 0
        let hoverSub = tab.hoverState.$hoveredLinkURL.dropFirst().sink { _ in hoverChangeCount += 1 }
        defer { hoverSub.cancel() }

        // Position mouse over the feed links
        let midPt = NSPoint(x: 560, y: 420)
        if let moveEv = NSEvent.mouseEvent(with: .mouseMoved, location: midPt, modifierFlags: [], timestamp: ProcessInfo.processInfo.systemUptime, windowNumber: window.windowNumber, context: nil, eventNumber: 1, clickCount: 0, pressure: 0) {
            NSApp.sendEvent(moveEv)
        }
        try await Task.sleep(nanoseconds: 120_000_000)

        let startURL = tab.url
        _ = try? await webView.evaluateJavaScript("window.__startScrollMeasure()")

        // Drive 90 continuous precise trackpad scroll events (~1.5s at 60Hz) directly into webView
        var uiTickDeltasMs: [Double] = []
        var lastTick = CFAbsoluteTimeGetCurrent()
        let winFrame = window.frame
        let screenHeight = NSScreen.screens.first?.frame.height ?? 900
        let cgPt = CGPoint(x: winFrame.midX + 60, y: screenHeight - winFrame.midY)
        var lastObservedURL = startURL

        for i in 0..<90 {
            if let cg = CGEvent(scrollWheelEvent2Source: nil, units: .pixel, wheelCount: 1, wheel1: -55, wheel2: 0, wheel3: 0) {
                cg.location = cgPt
                cg.setIntegerValueField(.scrollWheelEventIsContinuous, value: 1)
                if i < 60 {
                    cg.setIntegerValueField(.scrollWheelEventScrollPhase, value: i == 0 ? 1 : (i == 59 ? 4 : 2))
                } else {
                    cg.setIntegerValueField(.scrollWheelEventScrollPhase, value: 0)
                    cg.setIntegerValueField(.scrollWheelEventMomentumPhase, value: i == 60 ? 1 : (i == 89 ? 3 : 2))
                }
                if let nsEv = NSEvent(cgEvent: cg) {
                    webView.scrollWheel(with: nsEv)
                }
            }
            if tab.url != lastObservedURL {
                lastObservedURL = tab.url
                urlChangeCount += 1
            }
            try await Task.sleep(nanoseconds: 16_000_000)
            let now = CFAbsoluteTimeGetCurrent()
            uiTickDeltasMs.append((now - lastTick) * 1000.0)
            lastTick = now
        }

        let scrollStats = try await webView.evaluateJavaScript("window.__stopScrollMeasure()") as? [String: Any]
        let midScrollHoverUpdates = hoverChangeCount
        let postScrollTree = (webView.perform(NSSelectorFromString("_scrollingTreeAsText"))?.takeUnretainedValue() as? String) ?? "<unavailable>"
        let footprintMB = Double(page.webContentFootprintBytes ?? 0) / (1024 * 1024)

        // Verify native WKUIDelegatePrivate `_webView:mouseDidMoveOverElement:withFlags:userInfo:`
        // fires on a real link (`#hdrLink` at top of viewport) and clears on blank space.
        let hdrRect = try await webView.evaluateJavaScript("""
            (function(){
                const r = document.getElementById('hdrLink').getBoundingClientRect();
                return { x: r.left + r.width * 0.5, y: r.top + r.height * 0.5 };
            })()
        """) as? [String: Double]
        let hdrX = hdrRect?["x"] ?? 80
        let hdrY = hdrRect?["y"] ?? 26
        let linkPtInWin = webView.convert(NSPoint(x: hdrX, y: hdrY), to: nil)
        let blankPtInWin = webView.convert(NSPoint(x: webView.bounds.width - 20, y: hdrY), to: nil)

        // Wait for scroll settle flush and verify deferred SPA URL updated cleanly after scrolling stopped.
        try await Task.sleep(nanoseconds: 380_000_000)
        let settledURL = tab.url.absoluteString

        // Verify live BrowserPage native hover updates tab.hoveredLinkURL and clears on blank space.
        #expect(page.responds(to: NSSelectorFromString("_webView:mouseDidMoveOverElement:withFlags:userInfo:")))
        window.makeKeyAndOrderFront(nil)
        NSApp.activate(ignoringOtherApps: true)
        try await Task.sleep(nanoseconds: 80_000_000)
        var hoveredOnLink: String?
        for attempt in 0..<4 {
            let pt = NSPoint(x: linkPtInWin.x + CGFloat(attempt), y: linkPtInWin.y)
            if let ev = NSEvent.mouseEvent(with: .mouseMoved, location: pt, modifierFlags: [], timestamp: ProcessInfo.processInfo.systemUptime, windowNumber: window.windowNumber, context: nil, eventNumber: 190 + attempt, clickCount: 0, pressure: 0) {
                NSApp.sendEvent(ev)
            }
            try await Task.sleep(nanoseconds: 80_000_000)
            if let current = tab.hoveredLinkURL {
                hoveredOnLink = current
                break
            }
        }
        if let ev = NSEvent.mouseEvent(with: .mouseMoved, location: blankPtInWin, modifierFlags: [], timestamp: ProcessInfo.processInfo.systemUptime, windowNumber: window.windowNumber, context: nil, eventNumber: 199, clickCount: 0, pressure: 0) {
            NSApp.sendEvent(ev)
        }
        try await Task.sleep(nanoseconds: 120_000_000)
        let hoveredOnBlank = tab.hoveredLinkURL

        let sortedUI = uiTickDeltasMs.sorted()
        let uiP95 = sortedUI.isEmpty ? 0 : sortedUI[min(sortedUI.count - 1, Int(Double(sortedUI.count) * 0.95))]
        let uiMax = sortedUI.last ?? 0

        print("""
        === LINO LIVE SCROLL & COMPOSITING DIAGNOSTIC ===
        scrolling_tree_has_main_thread_reason=\(hasMainThreadReason || postScrollTree.lowercased().contains("main thread scrolling"))
        post_scroll_tree=\(postScrollTree.replacingOccurrences(of: "\n", with: " | ").prefix(600))
        raf_frames=\(scrollStats?["frames"] ?? -1)
        raf_p50_ms=\(String(format: "%.2f", (scrollStats?["p50"] as? Double) ?? -1))
        raf_p95_ms=\(String(format: "%.2f", (scrollStats?["p95"] as? Double) ?? -1))
        raf_p99_ms=\(String(format: "%.2f", (scrollStats?["p99"] as? Double) ?? -1))
        raf_max_ms=\(String(format: "%.2f", (scrollStats?["max"] as? Double) ?? -1))
        raf_jank_gt20ms=\(scrollStats?["jank20"] ?? -1)
        raf_drop_gt33ms=\(scrollStats?["drop33"] ?? -1)
        final_scroll_y=\(String(format: "%.0f", (scrollStats?["scrollY"] as? Double) ?? -1))
        mid_scroll_url_updates=\(urlChangeCount)
        mid_scroll_hover_updates=\(midScrollHoverUpdates)
        settled_url=\(settledURL)
        native_hover_on_link=\(hoveredOnLink ?? "nil")
        native_hover_on_blank=\(hoveredOnBlank ?? "nil")
        ui_tick_p95_ms=\(String(format: "%.2f", uiP95))
        ui_tick_max_ms=\(String(format: "%.2f", uiMax))
        webcontent_footprint_mb=\(String(format: "%.1f", footprintMB))
        =================================================
        """)

        #expect((scrollStats?["scrollY"] as? Double ?? 0) > 1000)
        #expect(hasMainThreadReason == false)
        #expect(urlChangeCount == 0)
        #expect(settledURL.contains("/feed/") && settledURL != "https://example.com/feed/0")
        #expect(hoveredOnLink == "https://example.com/home")
        #expect(hoveredOnBlank == nil)
    }

    @Test func adversarialAnimationInputScrollAndResizeSmoothness() async throws {
        // 1. Shift-Left script payload & TouchID XPC cache checks
        let navSource = LinoBrowserScripts.userScripts().map(\.source).joined(separator: "\n")
        #expect(!navSource.contains("__linoExtractThemeColor"))
        #expect(LinoBrowserScripts.themeColorFallbackScript.contains("themeColor"))

        _ = LinoPasskeyAuthenticator.cachedPlatformAuthenticatorAvailable()
        let t0TouchID = CFAbsoluteTimeGetCurrent()
        for _ in 0..<50 {
            _ = LinoPasskeyAuthenticator.cachedPlatformAuthenticatorAvailable()
        }
        let touchID50Ms = (CFAbsoluteTimeGetCurrent() - t0TouchID) * 1000.0
        #expect(touchID50Ms < 2.0)

        // 2. Full live shell + window under concurrent animations, scroll, DOM churn, typing, tab switch, and resize
        let services = WindowServicesHost(isPrivate: true)
        let shell = BrowserShellViewController(services: services)
        let window = WindowFactory.makeMainWindow(
            contentViewController: shell,
            size: CGSize(width: 1200, height: 780),
            minSize: NSSize(width: 500, height: 360)
        )
        defer { window.close() }
        try await Task.sleep(nanoseconds: 200_000_000)

        let tab1 = try #require(services.tabManager.openTab(
            url: URL(string: "https://example.com/anim/0")!,
            historyManager: services.historyManager,
            downloadManager: services.downloadManager,
            focusAfterOpening: true,
            isPrivate: true
        ))
        let tab2 = try #require(services.tabManager.openTab(
            url: URL(string: "https://example.com/tab2")!,
            historyManager: services.historyManager,
            downloadManager: services.downloadManager,
            focusAfterOpening: false,
            isPrivate: true
        ))
        let tab3 = try #require(services.tabManager.openTab(
            url: URL(string: "https://example.com/tab3")!,
            historyManager: services.historyManager,
            downloadManager: services.downloadManager,
            focusAfterOpening: false,
            isPrivate: true
        ))
        services.tabManager.activateTab(tab1)
        try await Task.sleep(nanoseconds: 200_000_000)

        // Verify focusing/updating password overlays fires ZERO Tab.objectWillChange (keeps URLBar isolated).
        var tabBroadcasts = 0
        let tabSub = tab1.objectWillChange.sink { _ in tabBroadcasts += 1 }
        defer { tabSub.cancel() }
        let sampleOverlay = PasswordAutofillOverlayState(
            focus: PasswordBridgeFocusPayload(
                fieldID: "u1",
                hostname: "example.com",
                action: .login,
                fieldKind: .username,
                usernameFieldID: "u1",
                passwordFieldIDs: ["p1"],
                rect: PasswordBridgeRect(originX: 40, originY: 120, width: 220, height: 32)
            ),
            savedPasswordEntries: [],
            emailSuggestions: [],
            generatedPassword: nil,
            selectedSuggestionIndex: 0
        )
        tab1.passwordTriggerOverlayState = sampleOverlay
        tab1.passwordOverlayState = sampleOverlay
        tab1.passwordOverlayState = nil
        tab1.passwordTriggerOverlayState = nil
        tabSub.cancel()
        #expect(tabBroadcasts == 0)

        let page1 = try #require(tab1.browserPage)
        let webView1 = try #require(page1.contentView as? WKWebView)

        // Adversarial page: 80 GPU-animated CSS cards + live Canvas 2D rAF loop + sticky backdrop-blur header
        // + fixed badge + 500 rich cards + scroll-driven replaceState + DOM churn + textarea input.
        let adversarialHTML = """
        <!doctype html><html><head><style>
        * { box-sizing: border-box; }
        body { margin: 0; font-family: -apple-system, sans-serif; background: #0f172a; color: #e2e8f0; }
        header { position: sticky; top: 0; height: 52px; background: rgba(15,23,42,0.85); backdrop-filter: blur(12px); display: flex; align-items: center; gap: 12px; padding: 0 16px; z-index: 20; }
        .fab { position: fixed; right: 20px; bottom: 20px; width: 44px; height: 44px; border-radius: 22px; background: #3b82f6; z-index: 30; }
        .anim-grid { display: grid; grid-template-columns: repeat(8, 1fr); gap: 8px; padding: 12px; }
        .pulse-card { height: 42px; border-radius: 8px; background: linear-gradient(135deg, #2563eb, #0ea5e9); animation: floatCard 1.4s ease-in-out infinite alternate; will-change: transform, opacity; }
        @keyframes floatCard { from { transform: translate3d(0, 0, 0) scale(1); opacity: 0.72; } to { transform: translate3d(0, -6px, 0) scale(1.04); opacity: 1; } }
        .feed { max-width: 860px; margin: 0 auto; padding: 12px; }
        .row { background: #1e293b; border-radius: 10px; padding: 12px; margin-bottom: 10px; }
        </style></head><body>
        <header>
            <a href="https://example.com/top" style="color:#93c5fd">Adversarial Header</a>
            <textarea id="composer" rows="1" style="width:240px"></textarea>
            <canvas id="c" width="180" height="36"></canvas>
        </header>
        <div class="fab"></div>
        <div class="anim-grid" id="grid"></div>
        <div class="feed" id="feed"></div>
        <script>
        const grid = document.getElementById('grid');
        for (let i = 0; i < 80; i++) {
            const d = document.createElement('div');
            d.className = 'pulse-card';
            d.style.animationDelay = (i * 15) + 'ms';
            grid.appendChild(d);
        }
        const feed = document.getElementById('feed');
        const frag = document.createDocumentFragment();
        for (let i = 0; i < 500; i++) {
            const row = document.createElement('div');
            row.className = 'row';
            row.innerHTML = '<a href="https://example.com/item/' + i + '" style="color:#60a5fa">Item ' + i + '</a><p>Adversarial animated feed content block ' + i + '.</p>';
            frag.appendChild(row);
        }
        feed.appendChild(frag);

        const ctx = document.getElementById('c').getContext('2d');
        let tick = 0;
        let lastFrame = 0;
        window.__deltas = [];
        window.__measuring = false;
        function drawLoop(ts) {
            tick++;
            ctx.clearRect(0, 0, 180, 36);
            for (let p = 0; p < 24; p++) {
                ctx.fillStyle = p % 2 ? '#38bdf8' : '#818cf8';
                ctx.fillRect((tick * 3 + p * 7) % 176, 6 + Math.sin(tick * 0.12 + p) * 8 + 8, 4, 10);
            }
            if (window.__measuring) {
                if (lastFrame > 0) window.__deltas.push(ts - lastFrame);
                lastFrame = ts;
            }
            requestAnimationFrame(drawLoop);
        }
        requestAnimationFrame(drawLoop);

        let lastIdx = -1;
        window.addEventListener('scroll', () => {
            const idx = Math.floor(window.scrollY / 160);
            if (idx !== lastIdx) {
                lastIdx = idx;
                history.replaceState(null, '', '/anim/' + idx);
                document.title = 'Anim Feed ' + idx;
            }
        }, { passive: true });

        window.__startMeasure = () => { window.__deltas = []; lastFrame = 0; window.__measuring = true; };
        window.__stopMeasure = () => {
            window.__measuring = false;
            const s = window.__deltas.slice().sort((a, b) => a - b);
            const pct = (p) => s.length ? s[Math.min(s.length - 1, Math.floor(s.length * p))] : -1;
            return {
                frames: s.length,
                p50: pct(0.50),
                p95: pct(0.95),
                max: s.length ? s[s.length - 1] : -1,
                drop33: s.filter(d => d > 33.3).length,
                slowFrames: window.__deltas.map((d, idx) => d > 22 ? (idx + ':' + d.toFixed(1)) : null).filter(Boolean).join(','),
                scrollY: window.scrollY
            };
        };
        window.__advReady = true;
        </script></body></html>
        """
        webView1.stopLoading()
        webView1.loadHTMLString(adversarialHTML, baseURL: URL(string: "https://example.com/anim/0")!)
        var advReady = false
        for _ in 0..<120 {
            if let ok = try? await webView1.evaluateJavaScript("window.__advReady === true") as? Bool, ok {
                advReady = true
                break
            }
            try await Task.sleep(nanoseconds: 30_000_000)
        }
        try #require(advReady)
        try await Task.sleep(nanoseconds: 250_000_000)

        // Verify on-demand theme color fallback probe works on a page without <meta name="theme-color">.
        _ = try? await webView1.evaluateJavaScript(LinoBrowserScripts.themeColorFallbackScript)
        try await Task.sleep(nanoseconds: 80_000_000)
        #expect(tab1.colorUpdated == true)

        // Check compositor scrolling tree stays off-main-thread with sticky backdrop blur + 80 animations.
        let scrollingTree = (webView1.perform(NSSelectorFromString("_scrollingTreeAsText"))?.takeUnretainedValue() as? String) ?? ""
        let hasMainThreadReason = scrollingTree.lowercased().contains("main thread scrolling")
        #expect(hasMainThreadReason == false)

        // Drive adversarial scroll (60 continuous trackpad frames + 15 discrete mouse wheel notches) during live animations.
        var midScrollURLChanges = 0
        var lastObservedURL = tab1.url
        var uiTicksMs: [Double] = []
        var lastTick = CFAbsoluteTimeGetCurrent()
        _ = try? await webView1.evaluateJavaScript("window.__startMeasure()")

        for i in 0..<75 {
            if i < 60 {
                if let cg = CGEvent(scrollWheelEvent2Source: nil, units: .pixel, wheelCount: 1, wheel1: -48, wheel2: 0, wheel3: 0) {
                    cg.setIntegerValueField(.scrollWheelEventIsContinuous, value: 1)
                    cg.setIntegerValueField(.scrollWheelEventScrollPhase, value: i == 0 ? 1 : (i == 59 ? 4 : 2))
                    if let ev = NSEvent(cgEvent: cg) { webView1.scrollWheel(with: ev) }
                }
            } else {
                if let cg = CGEvent(scrollWheelEvent2Source: nil, units: .line, wheelCount: 1, wheel1: -3, wheel2: 0, wheel3: 0) {
                    cg.setIntegerValueField(.scrollWheelEventIsContinuous, value: 0)
                    if let ev = NSEvent(cgEvent: cg) { webView1.scrollWheel(with: ev) }
                }
            }
            if tab1.url != lastObservedURL {
                lastObservedURL = tab1.url
                midScrollURLChanges += 1
            }
            try await Task.sleep(nanoseconds: 16_000_000)
            let now = CFAbsoluteTimeGetCurrent()
            uiTicksMs.append((now - lastTick) * 1000.0)
            lastTick = now
        }
        let advStats = try await webView1.evaluateJavaScript("window.__stopMeasure()") as? [String: Any]
        let rafP50 = (advStats?["p50"] as? Double) ?? 999
        let rafP95 = (advStats?["p95"] as? Double) ?? 999
        let rafDrop33 = (advStats?["drop33"] as? Int) ?? 999
        let sortedUITicks = uiTicksMs.sorted()
        let uiTickP95 = sortedUITicks[min(sortedUITicks.count - 1, Int(Double(sortedUITicks.count) * 0.95))]

        // Wait for discrete wheel settle and verify deferred URL flushed cleanly.
        try await Task.sleep(nanoseconds: 350_000_000)
        #expect(page1.isActivelyScrolling == false)
        #expect(midScrollURLChanges == 0)

        // Attack 2: Rapid typing latency inside animated page's <textarea>
        let typingMaxMs = try await webView1.callAsyncJavaScript("""
            const ta = document.getElementById('composer');
            ta.focus();
            let maxKeyMs = 0;
            for (let i = 0; i < 30; i++) {
                const t0 = performance.now();
                ta.value += String.fromCharCode(65 + (i % 26));
                ta.dispatchEvent(new InputEvent('input', { bubbles: true, inputType: 'insertText', data: 'A' }));
                const dt = performance.now() - t0;
                if (dt > maxKeyMs) maxKeyMs = dt;
            }
            return maxKeyMs;
        """, arguments: [:], in: nil, contentWorld: .page) as? Double ?? 999

        // Attack 3: Rapid multi-tab switching across 3 live tabs (18 switches)
        let tabs = [tab1, tab2, tab3]
        for t in tabs {
            services.tabManager.activateTab(t)
            try await Task.sleep(nanoseconds: 50_000_000)
        }
        var switchTimesMs: [Double] = []
        var switchActivateMs: [Double] = []
        var switchLayoutMs: [Double] = []
        for i in 0..<18 {
            let target = tabs[i % tabs.count]
            let t0 = CFAbsoluteTimeGetCurrent()
            services.tabManager.activateTab(target)
            let t1 = CFAbsoluteTimeGetCurrent()
            window.contentView?.layoutSubtreeIfNeeded()
            let t2 = CFAbsoluteTimeGetCurrent()
            switchActivateMs.append((t1 - t0) * 1000.0)
            switchLayoutMs.append((t2 - t1) * 1000.0)
            switchTimesMs.append((t2 - t0) * 1000.0)
        }
        let sortedSwitches = switchTimesMs.sorted()
        let switchP95 = sortedSwitches[min(sortedSwitches.count - 1, Int(Double(sortedSwitches.count) * 0.95))]

        // Attack 4: Live window resize storm (20 steps) on active animated tab
        services.tabManager.activateTab(tab1)
        var resizeTimesMs: [Double] = []
        var resizeSetSizeMs: [Double] = []
        var resizeLayoutMs: [Double] = []
        for i in 0..<20 {
            let w = 1080 + CGFloat(i * 14)
            let h = 720 + CGFloat(i * 8)
            let t0 = CFAbsoluteTimeGetCurrent()
            window.setContentSize(NSSize(width: w, height: h))
            let t1 = CFAbsoluteTimeGetCurrent()
            window.contentView?.layoutSubtreeIfNeeded()
            let t2 = CFAbsoluteTimeGetCurrent()
            resizeSetSizeMs.append((t1 - t0) * 1000.0)
            resizeLayoutMs.append((t2 - t1) * 1000.0)
            resizeTimesMs.append((t2 - t0) * 1000.0)
        }
        let sortedResize = resizeTimesMs.sorted()
        let resizeP95 = sortedResize[min(sortedResize.count - 1, Int(Double(sortedResize.count) * 0.95))]

        // Attack 5: 60-step rapid SPA route/title mutation storm (stays under WebKit's 100/10s replaceState spec cap)
        let spaStormMs = try await webView1.callAsyncJavaScript("""
            const t0 = performance.now();
            for (let i = 0; i < 60; i++) {
                history.replaceState(null, '', '/anim/storm/' + i);
                document.title = 'Storm ' + i;
            }
            return performance.now() - t0;
        """, arguments: [:], in: nil, contentWorld: .page) as? Double ?? 999

        // Attack 6: Deep-freeze a background tab, then switch back and verify fast wake + intact DOM
        services.tabManager.activateTab(tab2)
        try await Task.sleep(nanoseconds: 80_000_000)
        page1.freezePageIfEligible()
        try await Task.sleep(nanoseconds: 250_000_000)
        let t0Wake = CFAbsoluteTimeGetCurrent()
        services.tabManager.activateTab(tab1)
        let wakeSwitchMs = (CFAbsoluteTimeGetCurrent() - t0Wake) * 1000.0
        try await Task.sleep(nanoseconds: 200_000_000)
        let postWakeReady = (try? await webView1.evaluateJavaScript("window.__advReady === true") as? Bool) ?? false
        #expect(postWakeReady == true)

        let slowFrames = (advStats?["slowFrames"] as? String) ?? ""
        let swActMax = switchActivateMs.max() ?? 0
        let swLayMax = switchLayoutMs.max() ?? 0
        let rzSetMax = resizeSetSizeMs.max() ?? 0
        let rzLayMax = resizeLayoutMs.max() ?? 0

        print("""
        === LINO ADVERSARIAL SMOOTHNESS REPORT ===
        touchid_cached_50_ms=\(String(format: "%.3f", touchID50Ms))
        password_overlay_tab_broadcasts=\(tabBroadcasts)
        scrolling_tree_has_main_thread_reason=\(hasMainThreadReason)
        adv_raf_p50_ms=\(String(format: "%.2f", rafP50))
        adv_raf_p95_ms=\(String(format: "%.2f", rafP95))
        adv_raf_drop_gt33ms=\(rafDrop33) slow=[\(slowFrames)]
        adv_mid_scroll_url_changes=\(midScrollURLChanges)
        adv_ui_tick_p95_ms=\(String(format: "%.2f", uiTickP95))
        adv_typing_max_ms=\(String(format: "%.2f", typingMaxMs))
        adv_spa_100_storm_ms=\(String(format: "%.2f", spaStormMs))
        adv_frozen_wake_switch_ms=\(String(format: "%.2f", wakeSwitchMs))
        adv_live_tab_switch_p95_ms=\(String(format: "%.2f", switchP95)) (activate_max=\(String(format: "%.2f", swActMax)) layout_max=\(String(format: "%.2f", swLayMax)))
        adv_live_window_resize_p95_ms=\(String(format: "%.2f", resizeP95)) (setSize_max=\(String(format: "%.2f", rzSetMax)) layout_max=\(String(format: "%.2f", rzLayMax)))
        ==========================================
        """)

        #expect(rafP50 <= 20.0)
        #expect(rafP95 <= 28.0)
        #expect(rafDrop33 <= 1)
        #expect(uiTickP95 <= 28.0)
        #expect(typingMaxMs < 16.0)
        #expect(spaStormMs < 50.0)
        #expect(wakeSwitchMs < 25.0)
        #expect(switchP95 < 25.0)
        #expect(resizeP95 < 40.0)
    }

    @Test func tabMemoryPolicy8GBIsMonotonicAndKeyModifierClearsOnStop() {
        let low = TabMemoryPolicy.resolve(physicalMemoryGB: 8, mode: .lowMemory)
        let balanced = TabMemoryPolicy.resolve(physicalMemoryGB: 8, mode: .balanced)
        let maxTabs = TabMemoryPolicy.resolve(physicalMemoryGB: 8, mode: .maxTabs)

        #expect(low.softBudgetMinIdleSeconds <= balanced.softBudgetMinIdleSeconds)
        #expect(balanced.softBudgetMinIdleSeconds <= maxTabs.softBudgetMinIdleSeconds)
        #expect(low.runawayMinIdleSeconds <= balanced.runawayMinIdleSeconds)
        #expect(balanced.runawayMinIdleSeconds <= maxTabs.runawayMinIdleSeconds)

        let listener = KeyModifierListener()
        defer { listener.stop() }
        listener.primeModifierFlags([.control])
        #expect(listener.modifierFlags.contains(.control))
        listener.beginMonitoringModifiers()
        listener.endMonitoringModifiers()
        #expect(listener.modifierFlags.isEmpty)
    }

    @Test func scrollGuardRestoresCollapsedInnerAndShadowContainersAcrossTabDetachAndClearsOnPushState() async throws {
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
            userScripts: LinoBrowserScripts.userScripts(),
            privacySettings: SpacePrivacySettings()
        )
        let page = BrowserPage(profile: profile, configuration: config, delegate: nil)
        defer { page.teardown() }

        let webView = try #require(page.contentView as? WKWebView)
        host.host(page: page)

        let html = """
        <!doctype html>
        <html>
        <head><style>
          html, body { margin: 0; padding: 0; height: 100%; overflow: hidden; }
          .wrap { display: flex; height: 100vh; }
          #chat { flex: 1; overflow-y: auto; scroll-behavior: smooth; }
          #auto { width: 200px; overflow-y: auto; }
          #rev { width: 200px; overflow-y: auto; display: flex; flex-direction: column-reverse; }
          #shadow-host { width: 200px; height: 100vh; }
          .row { height: 150px; flex-shrink: 0; }
        </style></head>
        <body>
          <div class="wrap">
            <div id="chat"></div>
            <div id="auto"></div>
            <div id="rev"></div>
            <div id="shadow-host"></div>
          </div>
          <script>
            const chat = document.getElementById('chat');
            const autoEl = document.getElementById('auto');
            const rev = document.getElementById('rev');
            for (let i = 0; i < 40; i++) {
              const c = document.createElement('div'); c.className = 'row'; c.textContent = 'C' + i; chat.appendChild(c);
              const a = document.createElement('div'); a.className = 'row'; a.textContent = 'A' + i; autoEl.appendChild(a);
              const r = document.createElement('div'); r.className = 'row'; r.textContent = 'R' + i; rev.appendChild(r);
            }
            const sr = document.getElementById('shadow-host').attachShadow({ mode: 'open' });
            sr.innerHTML = '<style>#sc{height:100vh;overflow-y:auto;}.m{height:150px;}</style><div id="sc"></div>';
            const sc = sr.getElementById('sc');
            for (let i = 0; i < 40; i++) {
              const m = document.createElement('div'); m.className = 'm'; m.textContent = 'S' + i; sc.appendChild(m);
            }
            window.__ready = true;
          </script>
        </body>
        </html>
        """
        webView.loadHTMLString(html, baseURL: URL(string: "https://chat.example.com/c/1"))

        var ready = false
        for _ in 0..<80 {
            let ok = (try? await webView.evaluateJavaScript("window.__ready === true && !!window.__linoScrollGuard") as? Bool) ?? false
            if ok {
                ready = true
                break
            }
            try await Task.sleep(nanoseconds: 50_000_000)
        }
        try #require(ready)

        _ = try await webView.evaluateJavaScript("""
            document.getElementById('chat').scrollTo({ top: 2400, behavior: 'instant' });
            document.getElementById('auto').scrollTo({ top: 1500, behavior: 'instant' });
            document.getElementById('rev').scrollTo({ top: -1200, behavior: 'instant' });
            document.getElementById('shadow-host').shadowRoot.getElementById('sc').scrollTo({ top: 1800, behavior: 'instant' });
        """)
        try await Task.sleep(nanoseconds: 50_000_000)

        // Detach tab (captures current scrolled containers before hiding/removing from superview).
        host.host(page: nil)
        try await Task.sleep(nanoseconds: 80_000_000)

        // Simulate WebKit/SPA collapsing #chat, #rev, and Shadow DOM #sc to 0 while #auto moved to a new non-zero position (e.g. auto-scroll to bottom).
        _ = try await webView.evaluateJavaScript("""
            document.getElementById('chat').scrollTo({ top: 0, behavior: 'instant' });
            document.getElementById('rev').scrollTo({ top: 0, behavior: 'instant' });
            document.getElementById('shadow-host').shadowRoot.getElementById('sc').scrollTo({ top: 0, behavior: 'instant' });
            document.getElementById('auto').scrollTo({ top: 3200, behavior: 'instant' });
        """)

        // Re-attach tab: collapsed containers must restore instantaneously; non-zero #auto must be untouched.
        host.host(page: page)
        try await Task.sleep(nanoseconds: 180_000_000)

        let restored = try #require(
            try await webView.evaluateJavaScript("""
                [
                    Math.round(document.getElementById('chat').scrollTop),
                    Math.round(document.getElementById('auto').scrollTop),
                    Math.round(document.getElementById('rev').scrollTop),
                    Math.round(document.getElementById('shadow-host').shadowRoot.getElementById('sc').scrollTop)
                ]
            """) as? [Int]
        )
        #expect(restored.count == 4)
        #expect(abs(restored[0] - 2400) <= 5)
        #expect(abs(restored[1] - 3200) <= 5)
        #expect(abs(restored[2] - (-1200)) <= 5)
        #expect(abs(restored[3] - 1800) <= 5)

        // Wait past restore window, then verify SPA pushState clears any captured snapshot.
        try await Task.sleep(nanoseconds: 200_000_000)
        host.host(page: nil)
        try await Task.sleep(nanoseconds: 80_000_000)
        _ = try await webView.evaluateJavaScript("""
            history.pushState({}, '', '/c/2');
            document.getElementById('chat').scrollTo({ top: 0, behavior: 'instant' });
        """)
        host.host(page: page)
        try await Task.sleep(nanoseconds: 180_000_000)

        let afterNav = (try? await webView.evaluateJavaScript("Math.round(document.getElementById('chat').scrollTop)") as? Int) ?? -1
        #expect(afterNav == 0)
    }

    @Test func animatedSVGImageGuardClassificationSkipsStaticAndTinySpinners() {
        let manyPaths = String(repeating: "<path d=\"M0 0 L10 10\"/>", count: 600)
        let largeStaticSVG = Data("<svg xmlns=\"http://www.w3.org/2000/svg\" viewBox=\"0 0 100 100\">\(manyPaths)</svg>".utf8)
        #expect(AnimatedSVGImageGuard.isHeavyAnimatedSVG(largeStaticSVG) == false)

        let tinySpinnerSVG = Data("""
        <svg xmlns="http://www.w3.org/2000/svg" viewBox="0 0 24 24">
          <style>@keyframes spin{to{transform:rotate(360deg)}}circle{animation:spin 1s linear infinite}</style>
          <circle cx="12" cy="12" r="10"/>
        </svg>
        """.utf8)
        #expect(AnimatedSVGImageGuard.isHeavyAnimatedSVG(tinySpinnerSVG) == false)

        let multiKeyframeSVG = Data("""
        <svg xmlns="http://www.w3.org/2000/svg" viewBox="0 0 200 200">
          <style>
            @keyframes k0{0%{opacity:1}100%{opacity:0}}
            @keyframes k1{0%{opacity:0}100%{opacity:1}}
            @keyframes k2{0%{opacity:1}100%{opacity:0}}
            @keyframes k3{0%{opacity:0}100%{opacity:1}}
          </style>
          <rect width="100" height="100"/>
        </svg>
        """.utf8)
        #expect(AnimatedSVGImageGuard.isHeavyAnimatedSVG(multiKeyframeSVG) == true)

        let manyUses = String(repeating: "<use href=\"#a\"/>", count: 35)
        let complexUseAnimatedSVG = Data("""
        <svg xmlns="http://www.w3.org/2000/svg" viewBox="0 0 200 200">
          <style>@keyframes halo{from{transform:rotate(0)}to{transform:rotate(360deg)}}</style>
          \(manyUses)
        </svg>
        """.utf8)
        #expect(AnimatedSVGImageGuard.isHeavyAnimatedSVG(complexUseAnimatedSVG) == true)

        let padded = String(repeating: " ", count: 17_000)
        let largeSMILSVG = Data("<svg xmlns=\"http://www.w3.org/2000/svg\"><circle r=\"5\"><animate attributeName=\"r\" values=\"5;10\"/></circle><!--\(padded)--></svg>".utf8)
        #expect(AnimatedSVGImageGuard.isHeavyAnimatedSVG(largeSMILSVG) == true)

        let pngHeader = Data([0x89, 0x50, 0x4E, 0x47, 0x0D, 0x0A, 0x1A, 0x0A])
        #expect(AnimatedSVGImageGuard.isHeavyAnimatedSVG(pngHeader) == false)
    }

    @Test func animatedSVGImageGuardRasterizesAndSwapsMatchingImagesIncludingDynamicRows() async throws {
        let svg = Data("""
        <svg xmlns="http://www.w3.org/2000/svg" width="200" height="100" viewBox="0 0 200 100">
          <style>@keyframes k0{0%{opacity:1}100%{opacity:1}}@keyframes k1{0%{opacity:0}100%{opacity:0}}@keyframes k2{0%{opacity:0}100%{opacity:0}}@keyframes k3{0%{opacity:0}100%{opacity:0}}</style>
          <rect width="200" height="100" fill="#ff5500"/>
        </svg>
        """.utf8)
        let dataURL = try #require(await AnimatedSVGRasterizer.shared.rasterize(svgData: svg, maxDimension: 128))
        #expect(dataURL.hasPrefix("data:image/png;base64,"))
        let pngBytes = try #require(Data(base64Encoded: String(dataURL.dropFirst("data:image/png;base64,".count))))
        #expect(pngBytes.starts(with: [0x89, 0x50, 0x4E, 0x47]))

        let profile = BrowserEngineProfile(identifier: UUID(), isPrivate: true)
        let config = BrowserPageConfiguration.linoDefault(
            userScripts: LinoBrowserScripts.userScripts(),
            privacySettings: SpacePrivacySettings()
        )
        let page = BrowserPage(profile: profile, configuration: config, delegate: nil)
        defer { page.teardown() }
        let webView = try #require(page.contentView as? WKWebView)

        let targetURL = "https://cdn.example.com/user_avatar/animated_avatar.png"
        let keepURL = "https://cdn.example.com/user_avatar/normal_avatar.png"
        let html = """
        <!doctype html><html><body>
          <picture id="pic">
            <source id="src1" srcset="\(targetURL) 2x">
            <img id="hit" src="\(targetURL)" srcset="\(targetURL) 2x">
          </picture>
          <img id="keep" src="\(keepURL)">
          <div id="feed"></div>
        </body></html>
        """
        webView.loadHTMLString(html, baseURL: URL(string: "https://example.com/")!)
        try await Task.sleep(nanoseconds: 250_000_000)

        let replacedCount = try await webView.callAsyncJavaScript(
            AnimatedSVGImageGuard.applyReplacementsScript,
            arguments: ["replacements": [targetURL: dataURL]],
            in: nil,
            contentWorld: .page
        ) as? Int
        #expect(replacedCount == 1)

        // Append a dynamic infinite-scroll row reusing the same offending URL.
        _ = try await webView.evaluateJavaScript("""
            const img = document.createElement('img');
            img.id = 'dyn';
            img.src = '\(targetURL)';
            document.getElementById('feed').appendChild(img);
            true;
        """)
        try await Task.sleep(nanoseconds: 150_000_000)

        let states = try #require(
            try await webView.evaluateJavaScript("""
                [
                    document.getElementById('hit').src.startsWith('data:image/png;base64,'),
                    document.getElementById('hit').hasAttribute('srcset'),
                    document.getElementById('src1').hasAttribute('srcset'),
                    document.getElementById('keep').src === '\(keepURL)',
                    document.getElementById('dyn').src.startsWith('data:image/png;base64,')
                ]
            """) as? [Bool]
        )
        #expect(states == [true, false, false, true, true])
    }

    @Test func browserPageResourceLoadDelegateAutomaticallyRasterizesDisguisedAnimatedSVG() async throws {
        let manyUses = String(repeating: "<use href=\"#box\"/>", count: 35)
        let heavySVG = Data("""
        <svg xmlns="http://www.w3.org/2000/svg" width="200" height="200" viewBox="0 0 200 200">
          <defs><rect id="box" width="200" height="200" fill="#2563eb"/></defs>
          <style>@keyframes halo{from{transform:rotate(0deg)}to{transform:rotate(360deg)}}g{animation:halo 1s linear infinite}</style>
          <g>\(manyUses)</g>
        </svg>
        """.utf8)
        let staticSVG = Data("""
        <svg xmlns="http://www.w3.org/2000/svg" width="48" height="48" viewBox="0 0 48 48">
          <rect width="48" height="48" fill="#10b981"/>
        </svg>
        """.utf8)

        let listener = try NWListener(using: .tcp, on: .any)
        let queue = DispatchQueue(label: "lino.test.svg-guard-http")
        listener.newConnectionHandler = { conn in
            conn.start(queue: queue)
            conn.receive(minimumIncompleteLength: 1, maximumLength: 8192) { data, _, _, _ in
                let req = data.flatMap { String(data: $0, encoding: .utf8) } ?? ""
                let body: Data
                let contentType: String
                if req.contains("GET /heavy_avatar.png") {
                    body = heavySVG
                    contentType = "image/svg+xml"
                } else if req.contains("GET /static_logo.svg") {
                    body = staticSVG
                    contentType = "image/svg+xml"
                } else {
                    body = Data("""
                    <!doctype html><html><body>
                      <img id="heavy" src="/heavy_avatar.png" width="24" height="24">
                      <img id="logo" src="/static_logo.svg" width="24" height="24">
                    </body></html>
                    """.utf8)
                    contentType = "text/html; charset=utf-8"
                }
                let header = "HTTP/1.1 200 OK\r\nContent-Type: \(contentType)\r\nContent-Length: \(body.count)\r\nConnection: close\r\n\r\n"
                var payload = Data(header.utf8)
                payload.append(body)
                conn.send(content: payload, completion: .contentProcessed { _ in
                    conn.cancel()
                })
            }
        }
        listener.start(queue: queue)
        defer { listener.cancel() }

        var port: UInt16 = 0
        for _ in 0..<40 {
            if let p = listener.port?.rawValue, p > 0 {
                port = p
                break
            }
            try await Task.sleep(nanoseconds: 25_000_000)
        }
        try #require(port > 0)

        let profile = BrowserEngineProfile(identifier: UUID(), isPrivate: true)
        let config = BrowserPageConfiguration.linoDefault(
            userScripts: LinoBrowserScripts.userScripts(),
            privacySettings: SpacePrivacySettings()
        )
        let page = BrowserPage(profile: profile, configuration: config, delegate: nil)
        defer { page.teardown() }
        let webView = try #require(page.contentView as? WKWebView)

        let pageURL = try #require(URL(string: "http://127.0.0.1:\(port)/"))
        webView.load(URLRequest(url: pageURL))

        var swapped = false
        for _ in 0..<80 {
            if let ok = try? await webView.evaluateJavaScript(
                "document.getElementById('heavy')?.src.startsWith('data:image/png;base64,') === true"
            ) as? Bool, ok {
                swapped = true
                break
            }
            try await Task.sleep(nanoseconds: 100_000_000)
        }
        #expect(swapped == true)

        let logoUnchanged = (try? await webView.evaluateJavaScript(
            "document.getElementById('logo')?.src.endsWith('/static_logo.svg') === true"
        ) as? Bool) ?? false
        #expect(logoUnchanged == true)

        // Regression check: non-nil SingBox proxy port must never deadlock `AnimatedSVGImageGuard.lock`.
        let proxyURL = try #require(URL(string: "http://127.0.0.1:1/nonexistent.svg"))
        _ = await AnimatedSVGImageGuard.shared.inspectAndRasterizeIfHeavyAnimated(
            url: proxyURL,
            pageHost: "127.0.0.1",
            isPrivate: true,
            socks5Port: 1
        )
        _ = AnimatedSVGImageGuard.shared.cachedReplacements(forHost: "127.0.0.1")
    }

    @Test func dynamicStyleChurnGuardParksUnusedComponentStylesAndPreservesActiveOrGlobalRemovals() async throws {
        let profile = BrowserEngineProfile(identifier: UUID(), isPrivate: true)
        let config = BrowserPageConfiguration.linoDefault(
            userScripts: LinoBrowserScripts.userScripts(),
            privacySettings: SpacePrivacySettings()
        )
        let page = BrowserPage(profile: profile, configuration: config, delegate: nil)
        defer { page.teardown() }
        let webView = try #require(page.contentView as? WKWebView)

        let html = """
        <!doctype html><html><head></head><body>
          <div id="live" class="live-card">hello</div>
          <div id="bulk"></div>
        </body></html>
        """
        webView.loadHTMLString(html, baseURL: URL(string: "https://example.com/")!)

        var ready = false
        for _ in 0..<40 {
            if let ok = try? await webView.evaluateJavaScript(
                "document.readyState === 'complete' && HTMLStyleElement.prototype.remove !== Element.prototype.remove"
            ) as? Bool, ok {
                ready = true
                break
            }
            try await Task.sleep(nanoseconds: 50_000_000)
        }
        try #require(ready)

        let resultJSON = try #require(try await webView.evaluateJavaScript("""
        (() => {
          const out = {};
          const head = document.head;

          // 1. Small DOM (<2500 nodes): unused component <style> is removed normally.
          const sSmall = document.createElement('style');
          sSmall.textContent = '.unused-small { color: red; }';
          head.appendChild(sSmall);
          sSmall.remove();
          out.smallRemoved = (sSmall.parentNode === null);

          // 2. Grow DOM above 2500 nodes.
          document.getElementById('bulk').innerHTML = '<span>x</span>'.repeat(2600);
          out.domCount = document.getElementsByTagName('*').length;

          // 3. Global rule (`body { overflow: hidden }`) must NOT be parked.
          const sGlobal = document.createElement('style');
          sGlobal.textContent = 'body { overflow: hidden; }';
          head.appendChild(sGlobal);
          sGlobal.remove();
          out.globalRemoved = (sGlobal.parentNode === null);

          // 4. Rule matching a live element (`.live-card`) must NOT be parked (even with :hover).
          const sActive = document.createElement('style');
          sActive.textContent = '.live-card:hover { color: green; }';
          head.appendChild(sActive);
          sActive.remove();
          out.activeRemoved = (sActive.parentNode === null);

          // 5. Named `<style id="theme">` must NOT be parked.
          const sNamed = document.createElement('style');
          sNamed.id = 'theme';
          sNamed.textContent = '.unused-theme { color: blue; }';
          head.appendChild(sNamed);
          sNamed.remove();
          out.namedRemoved = (sNamed.parentNode === null);

          // 6. Unused component tooltip <style> with @keyframes, custom element tag, and @container IS parked and reused.
          const tipCss = 'mat-menu { display: none; } .mat-mdc-tooltip { opacity: 1; } .mat-mdc-tooltip::before { content: ""; } @container (min-width: 100px) { .mat-mdc-tooltip { opacity: 0.9; } } @keyframes mat-mdc-tooltip-show { from { opacity: 0; } to { opacity: 1; } }';
          const sTip1 = document.createElement('style');
          sTip1.textContent = tipCss;
          head.appendChild(sTip1);
          const countAfterFirstAdd = head.querySelectorAll('style').length;
          sTip1.remove();
          out.tipParkedInHead = (sTip1.parentNode === head);

          const sTip2 = document.createElement('style');
          sTip2.textContent = tipCss;
          const ret = head.appendChild(sTip2);
          out.reAddReturnsChild = (ret === sTip2);
          out.noDuplicateInHead = (head.querySelectorAll('style').length === countAfterFirstAdd);
          out.reusedHasSafeParent = (sTip2.parentNode !== null && sTip2.parentNode !== head);
          sTip2.parentNode.removeChild(sTip2);
          out.legacyParentRemoveWorked = (sTip2.parentNode === null);

          // 7. Re-inserting the SAME parked <style> node via appendChild / insertBefore / append
          // must keep it attached in <head> with a live sheet (never move it to detachedPool).
          const retSameAppendChild = head.appendChild(sTip1);
          out.sameAppendChildStaysInHead = (retSameAppendChild === sTip1 && sTip1.parentNode === head && sTip1.sheet !== null);
          const retSameInsertBefore = head.insertBefore(sTip1, head.firstChild);
          out.sameInsertBeforeStaysInHead = (retSameInsertBefore === sTip1 && sTip1.parentNode === head && sTip1.sheet !== null);
          head.append(sTip1);
          out.sameAppendStaysInHead = (sTip1.parentNode === head && sTip1.sheet !== null);

          // 8. Eviction above MAX_PARKED (32) removes the oldest unused <style> from <head>
          // instead of leaking orphans, while keeping actively-matching parked styles intact.
          const liveTip = document.createElement('div');
          liveTip.className = 'mat-mdc-tooltip';
          document.body.appendChild(liveTip);
          const baseStylesBeforeBurst = head.querySelectorAll('style').length;
          const burstStyles = [];
          for (let i = 0; i < 40; i++) {
            const st = document.createElement('style');
            st.textContent = `.burst-unused-${i} { opacity: 0.5; }`;
            head.appendChild(st);
            st.remove();
            burstStyles.push(st);
          }
          out.liveParkedPreserved = (sTip1.parentNode === head && sTip1.sheet !== null);
          out.oldestUnusedEvicted = (burstStyles[0].parentNode === null);
          out.headStyleCountBounded = (head.querySelectorAll('style').length <= 32 + baseStylesBeforeBurst);
          liveTip.remove();

          // 9. Node.prototype.removeChild and Element.prototype.remove remain native (not wrapped).
          out.nodeProtoClean = Node.prototype.removeChild.toString().includes('[native code]');
          out.elemProtoClean = Element.prototype.remove.toString().includes('[native code]');

          return JSON.stringify(out);
        })()
        """) as? String)

        let data = try #require(resultJSON.data(using: .utf8))
        let parsed = try #require(JSONSerialization.jsonObject(with: data) as? [String: Any])
        #expect((parsed["domCount"] as? Int ?? 0) >= 2500)
        #expect(parsed["smallRemoved"] as? Bool == true)
        #expect(parsed["globalRemoved"] as? Bool == true)
        #expect(parsed["activeRemoved"] as? Bool == true)
        #expect(parsed["namedRemoved"] as? Bool == true)
        #expect(parsed["tipParkedInHead"] as? Bool == true)
        #expect(parsed["reAddReturnsChild"] as? Bool == true)
        #expect(parsed["noDuplicateInHead"] as? Bool == true)
        #expect(parsed["reusedHasSafeParent"] as? Bool == true)
        #expect(parsed["legacyParentRemoveWorked"] as? Bool == true)
        #expect(parsed["sameAppendChildStaysInHead"] as? Bool == true)
        #expect(parsed["sameInsertBeforeStaysInHead"] as? Bool == true)
        #expect(parsed["sameAppendStaysInHead"] as? Bool == true)
        #expect(parsed["liveParkedPreserved"] as? Bool == true)
        #expect(parsed["oldestUnusedEvicted"] as? Bool == true)
        #expect(parsed["headStyleCountBounded"] as? Bool == true)
        #expect(parsed["nodeProtoClean"] as? Bool == true)
        #expect(parsed["elemProtoClean"] as? Bool == true)
    }

    @Test func orderedContainersPublisherIgnoresTabMutationsAndSaves() throws {
        let schema = Schema([TabContainer.self, Lino.Tab.self, Folder.self, History.self, Download.self])
        let config = ModelConfiguration(schema: schema, isStoredInMemoryOnly: true)
        let container = try ModelContainer(for: schema, configurations: [config])
        let context = ModelContext(container)
        let tabManager = TabManager(
            modelContainer: container,
            modelContext: context,
            mediaController: MediaController(),
            startBackgroundMaintenance: false
        )
        tabManager.suppressesWebViewCreation = true
        let space = try #require(tabManager.activeContainer)
        var tabs: [Lino.Tab] = []
        for i in 0..<6 {
            let tab = Lino.Tab(
                url: URL(string: "https://site\(i).example.com")!,
                title: "Tab \(i)",
                container: space,
                type: .normal,
                order: i + 1,
                tabManager: tabManager,
                isPrivate: false
            )
            context.insert(tab)
            space.tabs.append(tab)
            tabs.append(tab)
        }
        try context.save()

        var publishCount = 0
        let cancellable = tabManager.$orderedContainers.dropFirst().sink { _ in
            publishCount += 1
        }
        defer { cancellable.cancel() }

        // Switching tabs, toggling pin, closing a tab, and saving must fire 0 orderedContainers publishes.
        tabManager.activateTab(tabs[0])
        tabManager.activateTab(tabs[1])
        tabManager.activateTab(tabs[2])
        tabManager.togglePinTab(tabs[3])
        tabManager.closeTab(tab: tabs[4], shouldTrackForRestore: false)
        tabManager.flushDeferredSaveIfNeeded()
        try context.save()
        #expect(publishCount == 0)

        // Real container lifecycle changes must publish.
        let secondSpace = tabManager.createContainer(name: "Work", emoji: "💼")
        #expect(publishCount == 1)
        #expect(tabManager.orderedContainers.count == 2)

        tabManager.renameContainer(secondSpace, name: "Work 2", emoji: "🚀")
        #expect(publishCount == 2)
    }

    @Test func splitTabCapsuleItemEquatableIgnoresUnrelatedActiveTabChanges() throws {
        let schema = Schema([TabContainer.self, Lino.Tab.self, Folder.self, History.self, Download.self])
        let config = ModelConfiguration(schema: schema, isStoredInMemoryOnly: true)
        let container = try ModelContainer(for: schema, configurations: [config])
        let context = ModelContext(container)
        let space = TabContainer(name: "Main", emoji: "•")
        context.insert(space)
        let t1 = Lino.Tab(url: URL(string: "https://a.example.com")!, title: "A", container: space, type: .normal, order: 1, isPrivate: false)
        let t2 = Lino.Tab(url: URL(string: "https://b.example.com")!, title: "B", container: space, type: .normal, order: 2, isPrivate: false)
        let unrelated1 = UUID()
        let unrelated2 = UUID()
        let group = SplitViewGroup(spaceID: space.id, tabIDs: [t1.id, t2.id], axis: .horizontal)

        func makeItem(activeID: UUID?) -> SplitTabCapsuleItem {
            SplitTabCapsuleItem(
                group: group,
                tabs: [t1, t2],
                activeTabID: activeID,
                draggedItem: nil,
                activeAgentTabIDs: [],
                agentInterfaceEnabled: false,
                onDrag: { _ in NSItemProvider() },
                onSelect: { _ in },
                onPinToggle: { _ in },
                onFavoriteToggle: { _ in },
                onClose: { _ in },
                onDuplicate: { _ in },
                onMoveToContainer: { _, _ in },
                onUnsplit: { _ in },
                onSwap: { _ in },
                onToggleAxis: { _ in },
                availableContainers: [space]
            )
        }

        // Switching between unrelated tabs outside the group must compare equal (skipping body re-eval).
        #expect(makeItem(activeID: unrelated1) == makeItem(activeID: unrelated2))

        // Focusing a tab inside the group must compare unequal.
        let beforeFocus = makeItem(activeID: unrelated1)
        let focusedT1 = makeItem(activeID: t1.id)
        #expect(beforeFocus != focusedT1)

        // Mutating a member tab's title in place must invalidate equality via snapshot comparison.
        let beforeTitle = makeItem(activeID: t1.id)
        t1.title = "Updated Title"
        let afterTitle = makeItem(activeID: t1.id)
        #expect(beforeTitle != afterTitle)
    }

    // MARK: - Long-Session Endurance & Browsing Smoothness Guardrails

    @Test func hostSetsVisibleBeforeAddSubviewSoViewDidMoveToWindowSeesSingleVisibleState() {
        let host = makeHost()
        let window = NSWindow(
            contentRect: NSRect(x: 0, y: 0, width: 800, height: 600),
            styleMask: [.titled],
            backing: .buffered,
            defer: false
        )
        window.isReleasedWhenClosed = false
        window.contentView = host
        defer { window.close() }

        let view = TrackingContentView(frame: NSRect(x: 0, y: 0, width: 800, height: 600))
        view.isHidden = true

        host.host(contentView: view)

        #expect(view.superview === host)
        #expect(view.isHidden == false)
        #expect(view.wasHiddenDuringMoveToWindow == false)
    }

    @Test func splitViewLiveDragEmitsZeroObjectWillChangeBroadcasts() {
        let store = SplitViewStore.ephemeral()
        let spaceID = UUID()
        let tabA = UUID()
        let tabB = UUID()
        guard let group = store.createSplit(tabIDs: [tabA, tabB], in: spaceID, preset: .horizontal),
              case let .branch(branchID, _, _, _, _) = group.root
        else {
            Issue.record("Failed to create split group")
            return
        }

        var liveBroadcasts = 0
        let sub = store.objectWillChange.sink { _ in liveBroadcasts += 1 }
        defer { sub.cancel() }

        for i in 1...40 {
            let ratio = 0.25 + CGFloat(i) * 0.01
            store.updateBranchRatio(ratio, branchID: branchID, for: group.id, spaceID: spaceID, persist: false)
        }
        #expect(liveBroadcasts == 0)

        let revBefore = store.revision
        store.updateBranchRatio(0.6, branchID: branchID, for: group.id, spaceID: spaceID, persist: true)
        #expect(store.revision == revBefore + 1)
    }

    @Test func periodicInteractionStatePruningAgesOldAndCapsAggregateBytes() throws {
        let schema = Schema([TabContainer.self, Lino.Tab.self, Folder.self, History.self, Download.self])
        let container = try ModelContainer(for: schema, configurations: [ModelConfiguration(schema: schema, isStoredInMemoryOnly: true)])
        let context = ModelContext(container)
        let tabManager = TabManager(
            modelContainer: container,
            modelContext: context,
            mediaController: MediaController(),
            startBackgroundMaintenance: false
        )
        tabManager.suppressesWebViewCreation = true
        defer { tabManager.shutdown() }
        let space = try #require(tabManager.activeContainer)
        let now = Date()

        let agedTab = Lino.Tab(url: URL(string: "https://aged.example.com")!, title: "Aged", container: space, type: .normal, order: 1, tabManager: tabManager, isPrivate: true)
        agedTab.lastAccessedAt = now.addingTimeInterval(-7 * 60 * 60)
        agedTab.savedInteractionState = Data(repeating: 0xAA, count: 100 * 1024)

        let recentHeavy1 = Lino.Tab(url: URL(string: "https://h1.example.com")!, title: "H1", container: space, type: .normal, order: 2, tabManager: tabManager, isPrivate: true)
        recentHeavy1.lastAccessedAt = now.addingTimeInterval(-10 * 60)
        recentHeavy1.savedInteractionState = Data(repeating: 0xBB, count: 500 * 1024)

        let recentHeavy2 = Lino.Tab(url: URL(string: "https://h2.example.com")!, title: "H2", container: space, type: .normal, order: 3, tabManager: tabManager, isPrivate: true)
        recentHeavy2.lastAccessedAt = now.addingTimeInterval(-2 * 60)
        recentHeavy2.savedInteractionState = Data(repeating: 0xCC, count: 500 * 1024)

        for t in [agedTab, recentHeavy1, recentHeavy2] {
            context.insert(t)
            space.tabs.append(t)
        }

        tabManager.pruneStaleInteractionStates(in: [space], now: now, maxAge: 6 * 60 * 60, maxTotalBytes: 600 * 1024)

        #expect(agedTab.savedInteractionState == nil)
        #expect(recentHeavy1.savedInteractionState == nil)
        #expect(recentHeavy2.savedInteractionState != nil)
    }

    @Test func releaseProfileEvictsPersistentSpaceProfileFromCache() {
        let spaceID = UUID()
        let first = BrowserEngine.shared.makeProfile(identifier: spaceID, isPrivate: false)
        let same = BrowserEngine.shared.makeProfile(identifier: spaceID, isPrivate: false)
        #expect(first === same)

        BrowserEngine.shared.releaseProfile(identifier: spaceID, isPrivate: false)
        let second = BrowserEngine.shared.makeProfile(identifier: spaceID, isPrivate: false)
        #expect(first !== second)
        BrowserEngine.shared.releaseProfile(identifier: spaceID, isPrivate: false)
    }

    @Test func downloadManagerClearCompletedDeletesAllDatabaseRowsBeyondRecent50() throws {
        let schema = Schema([TabContainer.self, Lino.Tab.self, Folder.self, History.self, Download.self])
        let container = try ModelContainer(for: schema, configurations: [ModelConfiguration(schema: schema, isStoredInMemoryOnly: true)])
        let context = ModelContext(container)
        let dm = DownloadManager(modelContainer: container, modelContext: context)
        defer { dm.shutdown() }

        for i in 0..<65 {
            let d = Download(
                originalURL: URL(string: "https://example.com/file-\(i).bin")!,
                fileName: "file-\(i).bin",
                fileSize: 1024
            )
            d.markCompleted(destinationURL: URL(fileURLWithPath: "/tmp/file-\(i).bin"))
            context.insert(d)
        }
        try context.save()

        dm.clearCompletedDownloads()
        let remaining = try context.fetch(FetchDescriptor<Download>())
        #expect(remaining.isEmpty)
    }

    @Test func userscriptXHRAbortAlwaysInvokesReplyHandler() async throws {
        let reqID = "abort-test-\(UUID().uuidString)"
        let pageID = ObjectIdentifier(NSObject())
        let reply: [String: Any] = await withCheckedContinuation { cont in
            let req = UserscriptXHRRequest(
                requestID: reqID,
                method: "GET",
                urlString: "https://10.255.255.1/hang",
                headers: [:],
                bodyData: nil,
                responseType: "text",
                timeoutMs: 15_000,
                anonymous: true
            )
            UserscriptXHRService.shared.send(req, spaceID: UUID(), pageID: pageID) { payload in
                cont.resume(returning: payload)
            }
            UserscriptXHRService.shared.abort(requestID: reqID)
        }
        #expect((reply["status"] as? Int) == 0)
        #expect((reply["error"] as? String)?.isEmpty == false)
    }

    @Test func scrollGuardAndNetworkActivityScriptsIncludeTimeBudgetAndHiddenWeakRefReap() {
        let combined = LinoBrowserScripts.userScripts().map(\.source).joined(separator: "\n")
        #expect(combined.contains("MAX_SCAN_MS = 6"))
        #expect(combined.contains("MAX_NODES = 6000"))
        #expect(combined.contains("document.hidden && lastActive"))
        #expect(combined.contains("MAX_CHECK_MS = 8"))
        #expect(combined.contains("definitelyUnmatchedByFastToken"))
    }

    @Test func idleBackgroundSchedulingDemotesToSuspendAndRestoresOnVisible() async throws {
        let schema = Schema([TabContainer.self, Lino.Tab.self, Folder.self, History.self, Download.self])
        let container = try ModelContainer(for: schema, configurations: [ModelConfiguration(schema: schema, isStoredInMemoryOnly: true)])
        let context = ModelContext(container)
        let media = MediaController()
        let tm = TabManager(modelContainer: container, modelContext: context, mediaController: media, isPrivateWindow: true)
        defer { tm.shutdown() }
        let hm = HistoryManager(modelContainer: container, modelContext: context)
        let dm = DownloadManager(modelContainer: container, modelContext: context)
        defer { dm.shutdown() }

        let space = TabContainer(name: "Test", emoji: "🧪")
        context.insert(space)
        tm.activeContainer = space

        let activeTab = try #require(tm.openTab(url: URL(string: "about:blank")!, historyManager: hm, downloadManager: dm, isPrivate: true))
        let bgTab = try #require(tm.openTab(url: URL(string: "about:blank")!, historyManager: hm, downloadManager: dm, isPrivate: true))
        tm.activeTab = activeTab

        let bgWebView = try #require(bgTab.browserPage?.contentView as? WKWebView)
        bgWebView.loadHTMLString("<!doctype html><html><body>idle</body></html>", baseURL: URL(string: "https://bg.example.com"))
        for _ in 0..<40 where bgWebView.isLoading {
            try await Task.sleep(nanoseconds: 50_000_000)
        }
        bgTab.isLoading = false
        bgTab.lastAccessedAt = Date().addingTimeInterval(-120)
        #expect(bgWebView.isLoading == false)
        #expect(bgWebView.configuration.preferences.inactiveSchedulingPolicy == .throttle)

        let demoted = tm.demoteIdleBackgroundScheduling(now: Date(), minIdleSeconds: 90, containers: [space])
        #expect(demoted == 1)
        #expect(bgWebView.configuration.preferences.inactiveSchedulingPolicy == .suspend)

        // Becoming visible restores .throttle immediately.
        bgTab.browserPage?.setHidden(false)
        #expect(bgWebView.configuration.preferences.inactiveSchedulingPolicy == .throttle)

        // Popup opener with background suspension disabled stays .none and is never demoted.
        bgTab.browserPage?.setBackgroundSuspensionDisabled(true)
        #expect(tm.demoteIdleBackgroundScheduling(now: Date(), minIdleSeconds: 0, containers: [space]) == 0)
        #expect(bgWebView.configuration.preferences.inactiveSchedulingPolicy == .none)
    }

    @Test func warningMemoryPressureReclaimsMultipleHeavyTabsPastRunawayToMeet8GBBudget() throws {
        let schema = Schema([TabContainer.self, Lino.Tab.self, Folder.self, History.self, Download.self])
        let container = try ModelContainer(for: schema, configurations: [ModelConfiguration(schema: schema, isStoredInMemoryOnly: true)])
        let context = ModelContext(container)
        let media = MediaController()
        let tm = TabManager(modelContainer: container, modelContext: context, mediaController: media, isPrivateWindow: true)
        defer { tm.shutdown() }

        let space = TabContainer(name: "Test8GB", emoji: "💻")
        context.insert(space)
        tm.activeContainer = space
        let policy8GB = TabMemoryPolicy.resolve(physicalMemoryGB: 8, mode: .balanced)
        let now = Date()

        let active = Lino.Tab(url: URL(string: "https://gemini.example.com")!, title: "Active", container: space, type: .normal, order: 0, isPrivate: true)
        let t1 = Lino.Tab(url: URL(string: "https://flow.example.com")!, title: "Runaway", container: space, type: .normal, order: 1, isPrivate: true)
        let t2 = Lino.Tab(url: URL(string: "https://linux.example.com")!, title: "Heavy1", container: space, type: .normal, order: 2, isPrivate: true)
        let t3 = Lino.Tab(url: URL(string: "https://math.example.com")!, title: "Heavy2", container: space, type: .normal, order: 3, isPrivate: true)
        let t4 = Lino.Tab(url: URL(string: "https://light.example.com")!, title: "Light", container: space, type: .normal, order: 4, isPrivate: true)

        for tab in [active, t1, t2, t3, t4] {
            tab.isWebViewReady = true
            tab.lastAccessedAt = now.addingTimeInterval(-360)
            context.insert(tab)
            space.tabs.append(tab)
        }
        tm.activeTab = active

        // 700 + 580 + 540 + 150 = 1970 MB background (> 900 MB 8 GB soft budget).
        // Old bug: .warning evicted ONLY t1 (700 MB) and early-returned leaving 1270 MB alive!
        let footprints: [UUID: UInt64] = [
            active.id: 600 * 1024 * 1024,
            t1.id: 700 * 1024 * 1024,
            t2.id: 580 * 1024 * 1024,
            t3.id: 540 * 1024 * 1024,
            t4.id: 150 * 1024 * 1024
        ]
        tm.handleMemoryPressure(
            level: .warning,
            now: now,
            containers: [space],
            policy: policy8GB,
            footprintProvider: { footprints[$0.id] },
            pidProvider: { _ in nil }
        )

        // t1 (700 MB) + t2 (580 MB) must BOTH be evicted so remaining background (690 MB) <= 900 MB soft budget.
        #expect(t1.isWebViewReady == false)
        #expect(t2.isWebViewReady == false)
        #expect(t4.isWebViewReady == true)
    }

    @Test func reloadBeforeReadyClearsPendingInteractionStateAndEnqueuesReload() {
        let profile = BrowserEngineProfile(identifier: UUID(), isPrivate: true)
        let page = BrowserPage(
            profile: profile,
            configuration: .linoDefault(userScripts: [], privacySettings: SpacePrivacySettings()),
            delegate: nil
        )
        defer { page.teardown() }

        let fakeState = Data([1, 2, 3])
        page.interactionState = fakeState
        #expect((page.interactionState as? Data) == fakeState)

        page.reload()
        // Reload before ready must drop stale pendingInteractionState instead of silently ignoring reload.
        #expect((page.interactionState as? Data) != fakeState)
    }

    @Test func warmTabStackKeepsRecentViewsAttachedWithoutReparentingAndIsolatesPointerEvents() {
        let host = makeHost()
        host.maxWarmAttachedViews = 2
        let v1 = TrackingContentView()
        let v2 = TrackingContentView()
        let v3 = TrackingContentView()
        let v4 = TrackingContentView()

        host.host(contentView: v1)
        host.host(contentView: v2)
        host.host(contentView: v3)

        // v1 & v2 stay warm-attached (hidden, zero removeFromSuperview calls).
        #expect(v1.superview === host)
        #expect(v1.isHidden == true)
        #expect(v1.removeFromSuperviewCalls == 0)
        #expect(v2.superview === host)
        #expect(v2.isHidden == true)
        #expect(v2.removeFromSuperviewCalls == 0)
        #expect(v3.superview === host)
        #expect(v3.isHidden == false)

        // Switching back to warm v1 must NOT trigger any superview transitions.
        let v1TransitionsBefore = v1.superviewTransitions
        host.host(contentView: v1)
        #expect(v1.isHidden == false)
        #expect(v1.superviewTransitions == v1TransitionsBefore)
        #expect(v1.removeFromSuperviewCalls == 0)

        // Adding v4 exceeds maxWarmAttachedViews=2 -> evicts oldest warm view (v2).
        host.host(contentView: v4)
        #expect(v2.superview == nil)
        #expect(v2.removeFromSuperviewCalls == 1)
        #expect(v3.superview === host)
        #expect(v1.superview === host)
        #expect(v4.superview === host)

        // Explicit memory-pressure flush detaches all warm background views while keeping active v4.
        host.detachAllWarmBackgroundViews()
        #expect(host.subviews.count == 1)
        #expect(host.hostedContentView === v4)
        #expect(v1.superview == nil)
        #expect(v3.superview == nil)
    }

    @Test func resourceLoadDelegateStaysDetachedOnPlainPagesAndPrivacyAvoidsSyncWindowFrameIPC() {
        let profile = BrowserEngineProfile(identifier: UUID(), isPrivate: true)
        let page = BrowserPage(
            profile: profile,
            configuration: .linoDefault(userScripts: [], privacySettings: SpacePrivacySettings()),
            delegate: nil,
            initialURL: URL(string: "https://plain-no-svg.example.com/")
        )
        defer { page.teardown() }

        let webView = page.contentView as? WKWebView
        let getterSel = NSSelectorFromString("_resourceLoadDelegate")
        if let webView, let method = class_getInstanceMethod(type(of: webView), getterSel) {
            typealias GetterFn = @convention(c) (AnyObject, Selector) -> AnyObject?
            let fn = unsafeBitCast(method_getImplementation(method), to: GetterFn.self)
            #expect(fn(webView, getterSel) == nil)
        }

        // LinoWKWebView handles Finder file drags directly with .fileURL registered.
        #expect(webView?.registeredDraggedTypes.contains(.fileURL) == true)

        // Pointer isolation (Ora BrowserWebView pattern): hidden warm pages ignore hitTest.
        page.receivesPointerEvents = false
        #expect(webView?.hitTest(NSPoint(x: 10, y: 10)) == nil)
        page.receivesPointerEvents = true

        // Privacy script must use window.innerWidth/innerHeight (never outerWidth/outerHeight sync IPC)
        // and bound offscreen canvas GPU surfaces (4-entry FIFO, hidden/pagehide clear, 262144px ceiling).
        let privacyJS = BrowserPrivacyService.fingerprintingProtectionScriptSource()
        #expect(!privacyJS.contains("window.outerWidth"))
        #expect(!privacyJS.contains("window.outerHeight"))
        #expect(privacyJS.contains("window.innerWidth"))
        #expect(privacyJS.contains("262144"))
        #expect(privacyJS.contains("visibilitychange"))
        #expect(privacyJS.contains("pagehide"))
        #expect(privacyJS.contains("offScreenCanvas.width=0"))
        #expect(!privacyJS.contains("customElements"), "Eagerly reading globalThis.customElements instantiates WebKit CustomElementRegistry and slows DOM creation")
        #expect(!privacyJS.contains("bezierCurveTo"), "Canvas protection must be readout-only without wrapping hot CanvasRenderingContext2D draw methods")

        // StyleGuard must install head insertion hooks lazily only after parking a style.
        let navJS = LinoBrowserScripts.userScripts().first { $0.name == "lino-navigation" }?.source ?? ""
        #expect(navJS.contains("installInsertHooksIfNeeded"))

        // BrowserEnvironmentScriptBuilder must compact comments/indentation once per profile.
        let isolatedSettings = SpaceEnvironmentSettings(isIsolationEnabled: true)
        let envJS = BrowserEnvironmentScriptBuilder.buildScriptSource(for: isolatedSettings)
        #expect(!envJS.isEmpty)
        #expect(envJS.utf8.count < 60_000, "Compacted environment script should avoid ~94KB unminified payload bloat")
        #expect(!envJS.contains("\n    // "), "Pure comment lines must be stripped from compacted environment script")
    }

    @Test @MainActor func paneCardKeepsMasksToBoundsDisabledOverWebViewWithNonInteractiveCornerSpandrels() {
        let services = WindowServicesHost(isPrivate: true)
        defer { services.unregisterHandlers() }
        let slot = BrowserPaneSlot(services: services, hostWindow: nil, cornerRadius: 13)
        slot.applyAppearanceColors(isDark: false)
        slot.updateCorners(radius: 13, roundTopCorners: true)
        slot.layout(cardFrame: NSRect(x: 0, y: 0, width: 800, height: 600))

        #expect(slot.cardClipView.layer?.masksToBounds == false)
        #expect(slot.cardClipView.layer?.cornerRadius == 0)
        #expect(slot.cardClipView.layer?.backgroundColor == nil)
        #expect(slot.pageHostView.layer?.masksToBounds == false)

        // Corner spandrels must be non-interactive (pass clicks through to WebView/controls)
        // and mirror the card drop shadow so there is no rectangular seam at the corner box edge.
        let spandrelViews = slot.cardClipView.subviews.filter { String(describing: type(of: $0)).contains("CornerSpandrel") }
        #expect(spandrelViews.count == 4)
        for spandrel in spandrelViews {
            #expect(spandrel.hitTest(NSPoint(x: 2, y: 2)) == nil)
            #expect(spandrel.layer?.mask != nil)
        }

        // Long-session teardown: closing a warm-attached background page detaches it from BrowserPageHostView
        // so torn-down WKWebViews are never retained in `warmMRUViews`.
        let host = slot.pageHostView
        let profile = BrowserEngineProfile(identifier: UUID(), isPrivate: true)
        let config = BrowserPageConfiguration.linoDefault(userScripts: [], privacySettings: SpacePrivacySettings())
        let pageA = BrowserPage(profile: profile, configuration: config, delegate: nil)
        let pageB = BrowserPage(profile: profile, configuration: config, delegate: nil)
        host.host(page: pageA)
        host.host(page: pageB)
        #expect(pageA.contentView.superview === host)
        #expect(pageA.contentView.isHidden == true)

        pageA.teardown()
        #expect(pageA.contentView.superview == nil)
        #expect(!host.subviews.contains(pageA.contentView))

        // Window teardown must detach remaining warm/hosted views and clear corner masks cleanly.
        slot.teardownOnWindowClose()
        #expect(host.subviews.isEmpty)
        for spandrel in spandrelViews {
            #expect(spandrel.layer?.mask == nil)
        }
        pageB.teardown()
    }

    @Test func browserPageReportsNonZeroWindowOuterDimensionsViaNativeUIDelegate() async throws {
        let window = NSWindow(
            contentRect: NSRect(x: 120, y: 140, width: 1180, height: 760),
            styleMask: [.titled, .closable, .resizable],
            backing: .buffered,
            defer: false
        )
        window.isReleasedWhenClosed = false
        defer { window.close() }

        let profile = BrowserEngineProfile(identifier: UUID(), isPrivate: true)
        let config = BrowserPageConfiguration.linoDefault(userScripts: [], privacySettings: SpacePrivacySettings())
        let page = BrowserPage(profile: profile, configuration: config, delegate: nil)
        defer { page.teardown() }

        let webView = try #require(page.contentView as? WKWebView)
        webView.frame = window.contentView?.bounds ?? NSRect(x: 0, y: 0, width: 1180, height: 760)
        window.contentView?.addSubview(webView)
        webView.loadHTMLString("<!doctype html><html><body>ok</body></html>", baseURL: URL(string: "https://example.com"))

        var result: [String: Double]?
        for _ in 0..<80 {
            if let dict = try? await webView.evaluateJavaScript(
                "({ outerW: window.outerWidth, outerH: window.outerHeight, innerW: window.innerWidth, innerH: window.innerHeight })"
            ) as? [String: Double],
               (dict["outerW"] ?? 0) > 0
            {
                result = dict
                break
            }
            try await Task.sleep(nanoseconds: 50_000_000)
        }

        let metrics = try #require(result)
        #expect((metrics["outerW"] ?? 0) >= 1180)
        #expect((metrics["outerH"] ?? 0) >= 760)
    }

    @Test func animatedSVGImageGuardByteScannerAndProbeHandleLargeDiscoursePages() {
        // Mixed-case animated SVG with 2 keyframes (e.g., Discourse animated avatars) must be caught.
        let mixedCaseAnimated = Data("""
        <SVG xmlns="http://www.w3.org/2000/svg" viewBox="0 0 48 48">
          <STYLE>@KEYFRAMES f1{0%{opacity:1}100%{opacity:0}} @KeyFrames f2{0%{opacity:0}100%{opacity:1}}</STYLE>
          <PATH d="M0 0 L10 10"/>
        </SVG>
        """.utf8)
        #expect(AnimatedSVGImageGuard.isHeavyAnimatedSVG(mixedCaseAnimated) == true)

        // Probe script must scan beyond the old 64-image / 24-URL cap so avatars below fold 1 are not missed.
        #expect(AnimatedSVGImageGuard.pageProbeScript.contains("256"))
        #expect(AnimatedSVGImageGuard.pageProbeScript.contains("120"))

        // Private hosts must never be persisted into UserDefaults.
        let privateHost = "private-svg-test-\(UUID().uuidString.lowercased()).example"
        AnimatedSVGImageGuard.shared.markHostForMonitoring(privateHost, isPrivate: true)
        let persisted = UserDefaults.standard.stringArray(forKey: "lino.animatedSVGMonitoredHosts") ?? []
        #expect(!persisted.contains(privateHost))
    }

    private func makeHost() -> BrowserPageHostView {
        BrowserPageHostView(frame: NSRect(x: 0, y: 0, width: 800, height: 600))
    }
}

private final class TrackingContentView: NSView {
    var superviewTransitions = 0
    var removeFromSuperviewCalls = 0
    var wasHiddenDuringMoveToWindow: Bool?

    override func removeFromSuperview() {
        removeFromSuperviewCalls += 1
        super.removeFromSuperview()
    }

    override func viewWillMove(toSuperview newSuperview: NSView?) {
        superviewTransitions += 1
        super.viewWillMove(toSuperview: newSuperview)
    }

    override func viewDidMoveToWindow() {
        super.viewDidMoveToWindow()
        if window != nil {
            wasHiddenDuringMoveToWindow = isHidden
        }
    }
}
