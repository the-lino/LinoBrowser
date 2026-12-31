import AppKit
import AuthenticationServices
import Foundation
@testable import Lino
import SwiftData
import Testing
import WebKit

struct ExternalNavigationAndDefaultBrowserTests {
    @Test func externalAppURLDetectionSeparatesWebAndCustomSchemes() throws {
        // Built-in WebKit schemes stay inside the browser
        for raw in [
            "https://antigravity.google/auth-success?app=antigravity",
            "http://localhost:8080/callback",
            "about:blank",
            "data:text/html,<h1>hi</h1>",
            "blob:https://example.com/1234",
            "javascript:void(0)",
            "file:///tmp/index.html"
        ] {
            let url = try #require(URL(string: raw))
            #expect(!BrowserPage.isExternalAppURL(url), "Expected \(raw) to stay in WebKit")
        }

        // External / desktop app schemes must be handed off
        for raw in [
            "antigravity://oauth-success",
            "mailto:hello@example.com",
            "tel:+14155550100",
            "vscode://file/tmp/test.swift",
            "slack://open?team=T123",
            "zoommtg://zoom.us/join?confno=123",
            "itms-apps://apps.apple.com/app/id123"
        ] {
            let url = try #require(URL(string: raw))
            #expect(BrowserPage.isExternalAppURL(url), "Expected \(raw) to be treated as external app URL")
        }
    }

    @Test func openExternalURLIfHandledRespectsAppPresenceAndSelfLoopGuard() throws {
        let externalURL = try #require(URL(string: "antigravity://oauth-success"))
        let fakeOtherApp = URL(fileURLWithPath: "/System/Applications/Calculator.app")

        // Opens when a distinct external handler exists
        var opened: [URL] = []
        let didOpen = BrowserPage.openExternalURLIfHandled(
            externalURL,
            resolveApp: { _ in fakeOtherApp },
            selfBundleID: "com.linobrowser.app",
            openURL: { url in
                opened.append(url)
                return true
            }
        )
        #expect(didOpen)
        #expect(opened == [externalURL])

        // Does not call NSWorkspace.open when no handler is installed (avoids OS alert on app-probe iframes)
        var openCallsWhenMissing = 0
        let missingResult = BrowserPage.openExternalURLIfHandled(
            externalURL,
            resolveApp: { _ in nil },
            selfBundleID: "com.linobrowser.app",
            openURL: { _ in
                openCallsWhenMissing += 1
                return true
            }
        )
        #expect(!missingResult)
        #expect(openCallsWhenMissing == 0)

        // Never self-loops when resolved app matches current bundle ID
        let selfAppURL = Bundle.main.bundleURL
        let selfBundleID = Bundle.main.bundleIdentifier
        var selfLoopCalls = 0
        let selfLoopResult = BrowserPage.openExternalURLIfHandled(
            externalURL,
            resolveApp: { _ in selfAppURL },
            selfBundleID: selfBundleID,
            openURL: { _ in
                selfLoopCalls += 1
                return true
            }
        )
        #expect(!selfLoopResult)
        #expect(selfLoopCalls == 0)
    }

    @Test func shouldIgnoreNavigationErrorFiltersNonPageErrorsOnly() {
        #expect(BrowserPage.shouldIgnoreNavigationError(NSError(domain: NSURLErrorDomain, code: NSURLErrorCancelled)))
        #expect(BrowserPage.shouldIgnoreNavigationError(NSError(domain: "WebKitErrorDomain", code: 101)))
        #expect(BrowserPage.shouldIgnoreNavigationError(NSError(domain: "WebKitErrorDomain", code: 102)))
        #expect(BrowserPage.shouldIgnoreNavigationError(NSError(domain: "WebKitErrorDomain", code: 204)))

        // Real network / TLS errors must still show the error page
        #expect(!BrowserPage.shouldIgnoreNavigationError(NSError(domain: NSURLErrorDomain, code: NSURLErrorNotConnectedToInternet)))
        #expect(!BrowserPage.shouldIgnoreNavigationError(NSError(domain: NSURLErrorDomain, code: NSURLErrorCannotFindHost)))
        #expect(!BrowserPage.shouldIgnoreNavigationError(NSError(domain: NSURLErrorDomain, code: NSURLErrorServerCertificateUntrusted)))
        #expect(!BrowserPage.shouldIgnoreNavigationError(NSError(domain: NSURLErrorDomain, code: NSURLErrorTimedOut)))
    }

    @Test func defaultBrowserCheckRequiresBothHTTPAndHTTPS() {
        let linoApp = Bundle.main.bundleURL
        let safariApp = URL(fileURLWithPath: "/System/Volumes/Preboot/Cryptexes/App/System/Applications/Safari.app")
        let bundleID = Bundle.main.bundleIdentifier

        // Both http and https -> default
        #expect(DefaultBrowserManager.checkIsDefault(bundleIdentifier: bundleID, resolveApp: { _ in linoApp }))

        // Only http is Lino while https is Safari -> NOT default
        let partialResult = DefaultBrowserManager.checkIsDefault(
            bundleIdentifier: bundleID,
            resolveApp: { url in
                url.scheme == "http" ? linoApp : safariApp
            }
        )
        #expect(!partialResult)

        // Only https is Lino while http is Safari -> NOT default
        let reversedPartial = DefaultBrowserManager.checkIsDefault(
            bundleIdentifier: bundleID,
            resolveApp: { url in
                url.scheme == "https" ? linoApp : safariApp
            }
        )
        #expect(!reversedPartial)
    }

    @Test func webAuthSessionMatchesCustomSchemeAndHTTPSCallbacks() throws {
        let customCallback = ASWebAuthenticationSession.Callback.customScheme("antigravity")
        let matchCustom = try #require(URL(string: "antigravity://oauth-success?code=abc"))
        let nonMatch = try #require(URL(string: "https://antigravity.google/auth-success"))

        #expect(WebAuthenticationSessionHandler.matchesCallback(matchCustom, callback: customCallback, fallbackScheme: nil))
        #expect(!WebAuthenticationSessionHandler.matchesCallback(nonMatch, callback: customCallback, fallbackScheme: nil))

        let httpsCallback = ASWebAuthenticationSession.Callback.https(host: "app.example.com", path: "/oauth/done")
        let matchHTTPS = try #require(URL(string: "https://app.example.com/oauth/done?state=1"))
        let wrongPathHTTPS = try #require(URL(string: "https://app.example.com/other"))
        #expect(WebAuthenticationSessionHandler.matchesCallback(matchHTTPS, callback: httpsCallback, fallbackScheme: nil))
        #expect(!WebAuthenticationSessionHandler.matchesCallback(wrongPathHTTPS, callback: httpsCallback, fallbackScheme: nil))

        // Legacy scheme fallback (case-insensitive)
        #expect(WebAuthenticationSessionHandler.matchesCallback(matchCustom, callback: nil, fallbackScheme: "ANTIGRAVITY"))
        #expect(!WebAuthenticationSessionHandler.matchesCallback(nonMatch, callback: nil, fallbackScheme: "antigravity"))
    }

    @Test func webAuthSessionInitialRequestAppliesAdditionalHeaders() throws {
        let url = try #require(URL(string: "https://auth.example.com/login"))
        let request = WebAuthenticationSessionHandler.makeInitialRequest(
            for: url,
            additionalHeaders: ["X-Client-ID": "desktop-app", "X-Nonce": "42"]
        )
        #expect(request.value(forHTTPHeaderField: "X-Client-ID") == "desktop-app")
        #expect(request.value(forHTTPHeaderField: "X-Nonce") == "42")
    }

    @Test @MainActor func customSchemeNavigationDoesNotTriggerNavigationErrorPage() async throws {
        final class RecordingDelegate: BrowserPageDelegate {
            var failedErrors: [Error] = []
            func browserPage(_ page: BrowserPage, didFailNavigationWith error: Error, failingURL: URL?) {
                failedErrors.append(error)
            }
        }

        let profile = BrowserEngineProfile(identifier: UUID(), isPrivate: true)
        let config = BrowserPageConfiguration.linoDefault(
            userScripts: [],
            privacySettings: SpacePrivacySettings()
        )
        let delegate = RecordingDelegate()
        let page = BrowserPage(profile: profile, configuration: config, delegate: delegate)
        defer { page.teardown() }

        let customSchemeURL = try #require(URL(string: "lino-test-unregistered-scheme://oauth-success"))
        page.load(URLRequest(url: customSchemeURL))
        try await Task.sleep(nanoseconds: 300_000_000)

        #expect(delegate.failedErrors.isEmpty)
    }

    @Test func backForwardCrossOriginDetection() throws {
        let a = try #require(URL(string: "https://example.com/list"))
        let aOtherPath = try #require(URL(string: "https://example.com/post/42"))
        let b = try #require(URL(string: "https://other.example.org/home"))
        let aHTTP = try #require(URL(string: "http://example.com/list"))

        #expect(!BrowserPage.isCrossOrigin(from: a, to: aOtherPath))
        #expect(BrowserPage.isCrossOrigin(from: a, to: b))
        #expect(BrowserPage.isCrossOrigin(from: a, to: aHTTP))
        #expect(!BrowserPage.isCrossOrigin(from: nil, to: a))
    }

    @Test func backForwardRenderCheckDetectsStaleOrBlankDocumentWithoutFalsePositives() throws {
        let listURL = try #require(URL(string: "https://example.com/list"))
        let rootURL = try #require(URL(string: "https://example.com"))
        let aboutBlank = try #require(URL(string: "about:blank"))

        // Healthy BFCache / SPA back restore: URL matches and body has content -> do NOT reload
        #expect(!BrowserPage.shouldReloadAfterBackForwardCheck(
            webViewURL: listURL,
            documentHref: "https://example.com/list",
            hasBodyContent: true
        ))
        // Trailing slash & empty hash normalization -> do NOT reload
        #expect(!BrowserPage.shouldReloadAfterBackForwardCheck(
            webViewURL: rootURL,
            documentHref: "https://example.com/",
            hasBodyContent: true
        ))
        #expect(!BrowserPage.shouldReloadAfterBackForwardCheck(
            webViewURL: listURL,
            documentHref: "https://example.com/list#",
            hasBodyContent: true
        ))
        // Non-http(s) URLs -> do NOT reload
        #expect(!BrowserPage.shouldReloadAfterBackForwardCheck(
            webViewURL: aboutBlank,
            documentHref: "about:blank",
            hasBodyContent: false
        ))

        // Percent-encoding differences (CJK, %20, hex case) must NOT trigger a false reload
        let encodedCJK = try #require(URL(string: "https://example.com/search?q=%E4%B8%AD%E6%96%87&a=1%202"))
        #expect(!BrowserPage.shouldReloadAfterBackForwardCheck(
            webViewURL: encodedCJK,
            documentHref: "https://example.com/search?q=%e4%b8%ad%e6%96%87&a=1%202",
            hasBodyContent: true
        ))
        // When a fresh document already committed for back/forward, user/SPA same-origin query/hash updates must NOT reload
        #expect(!BrowserPage.shouldReloadAfterBackForwardCheck(
            webViewURL: listURL,
            documentHref: "https://example.com/list?filter=selected#opt",
            hasBodyContent: true,
            didCommitFreshDocument: true
        ))

        // Stale document stuck on previous URL while WKWebView moved back -> MUST reload
        #expect(BrowserPage.shouldReloadAfterBackForwardCheck(
            webViewURL: listURL,
            documentHref: "https://example.com/post/123",
            hasBodyContent: true
        ))
        // Blank/empty body after back restore -> MUST reload
        #expect(BrowserPage.shouldReloadAfterBackForwardCheck(
            webViewURL: listURL,
            documentHref: "https://example.com/list",
            hasBodyContent: false
        ))
        // Missing/unreadable document href -> MUST reload
        #expect(BrowserPage.shouldReloadAfterBackForwardCheck(
            webViewURL: listURL,
            documentHref: nil,
            hasBodyContent: true
        ))
    }

    @Test func navigationScriptListensToPageshowForBFCacheSync() {
        let navScript = LinoBrowserScripts.userScripts().first(where: { $0.name == "lino-navigation" })
        #expect(navScript != nil)
        #expect(navScript?.source.contains("addEventListener('pageshow'") == true)
    }

    @Test @MainActor func cookiePoliciesConfigureWebKitITPAndStorageBlocking() {
        let dataStore = WKWebsiteDataStore.nonPersistent()
        let prefs = WKPreferences()

        BrowserEngineProfile.applyTrackingPreventionPolicy(for: .allowAll, to: dataStore)
        BrowserPage.applyStorageBlockingPolicy(for: .allowAll, to: prefs)
        #expect((dataStore.value(forKey: "_resourceLoadStatisticsEnabled") as? Bool) == false)
        #expect((prefs.value(forKey: "_storageBlockingPolicy") as? Int) == 0)

        BrowserEngineProfile.applyTrackingPreventionPolicy(for: .blockThirdParty, to: dataStore)
        BrowserPage.applyStorageBlockingPolicy(for: .blockThirdParty, to: prefs)
        #expect((dataStore.value(forKey: "_resourceLoadStatisticsEnabled") as? Bool) == true)
        #expect((prefs.value(forKey: "_storageBlockingPolicy") as? Int) == 1)

        BrowserEngineProfile.applyTrackingPreventionPolicy(for: .blockAll, to: dataStore)
        BrowserPage.applyStorageBlockingPolicy(for: .blockAll, to: prefs)
        #expect((dataStore.value(forKey: "_resourceLoadStatisticsEnabled") as? Bool) == true)
        #expect((prefs.value(forKey: "_storageBlockingPolicy") as? Int) == 2)
    }

    @Test @MainActor func closingPopupTabReturnsFocusToOpenerTab() throws {
        let modelContainer = try ModelConfiguration.createLinoContainer(isPrivate: true)
        let modelContext = ModelContext(modelContainer)
        let historyManager = HistoryManager(modelContainer: modelContainer, modelContext: modelContext)
        let downloadManager = DownloadManager(modelContainer: modelContainer, modelContext: modelContext)
        let mediaController = MediaController()
        let tabManager = TabManager(
            modelContainer: modelContainer,
            modelContext: modelContext,
            mediaController: mediaController
        )

        let openerURL = try #require(URL(string: "https://site-a.example.com/verify"))
        let otherURL = try #require(URL(string: "https://mail.example.com/inbox"))
        let popupURL = try #require(URL(string: "https://auth.site-b.example.com/oauth"))

        let openerTab = try #require(
            tabManager.openTab(
                url: openerURL,
                historyManager: historyManager,
                downloadManager: downloadManager,
                isPrivate: true
            )
        )
        let otherTab = try #require(
            tabManager.openTab(
                url: otherURL,
                historyManager: historyManager,
                downloadManager: downloadManager,
                isPrivate: true
            )
        )
        // Make otherTab appear more recently accessed than openerTab
        openerTab.lastAccessedAt = Date().addingTimeInterval(-60)
        otherTab.lastAccessedAt = Date().addingTimeInterval(-5)

        let profile = BrowserEngineProfile(identifier: UUID(), isPrivate: true)
        let popupPage = BrowserPage(
            profile: profile,
            configuration: .linoDefault(userScripts: [], privacySettings: SpacePrivacySettings()),
            delegate: nil
        )
        let popupTab = tabManager.openPopupTab(
            in: openerTab.container,
            url: popupURL,
            page: popupPage,
            openerTab: openerTab,
            historyManager: historyManager,
            downloadManager: downloadManager,
            focusAfterOpening: true,
            isPrivate: true
        )
        #expect(tabManager.activeTab?.id == popupTab.id)
        #expect(popupTab.openerTab?.id == openerTab.id)

        tabManager.closeTab(tab: popupTab, shouldTrackForRestore: false)
        #expect(tabManager.activeTab?.id == openerTab.id)

        openerTab.destroyWebView(preserveInteractionState: false)
        otherTab.destroyWebView(preserveInteractionState: false)
    }

    @Test @MainActor func popupTabProtectsOpenerFromSuspensionAndFreezeUntilClosed() throws {
        let modelContainer = try ModelConfiguration.createLinoContainer(isPrivate: true)
        let modelContext = ModelContext(modelContainer)
        let historyManager = HistoryManager(modelContainer: modelContainer, modelContext: modelContext)
        let downloadManager = DownloadManager(modelContainer: modelContainer, modelContext: modelContext)
        let mediaController = MediaController()
        let tabManager = TabManager(
            modelContainer: modelContainer,
            modelContext: modelContext,
            mediaController: mediaController
        )

        let openerURL = try #require(URL(string: "https://site-a.example.com/login"))
        let popupURL = try #require(URL(string: "https://accounts.google.com/o/oauth2/auth"))
        let openerTab = try #require(
            tabManager.openTab(
                url: openerURL,
                historyManager: historyManager,
                downloadManager: downloadManager,
                isPrivate: true
            )
        )
        openerTab.lastAccessedAt = Date().addingTimeInterval(-600)

        let openerWebView = try #require(openerTab.browserPage?.contentView as? WKWebView)
        #expect(openerWebView.configuration.preferences.inactiveSchedulingPolicy == .throttle)

        let profile = BrowserEngineProfile(identifier: UUID(), isPrivate: true)
        let popupPage = BrowserPage(
            profile: profile,
            configuration: .linoDefault(userScripts: [], privacySettings: SpacePrivacySettings()),
            delegate: nil
        )
        let popupTab = tabManager.openPopupTab(
            in: openerTab.container,
            url: popupURL,
            page: popupPage,
            openerTab: openerTab,
            historyManager: historyManager,
            downloadManager: downloadManager,
            focusAfterOpening: true,
            isPrivate: true
        )

        // While the popup is open, the opener must stay unsuspended, in-window, and unfreezable.
        #expect(openerWebView.configuration.preferences.inactiveSchedulingPolicy == .none)
        let activeOpeners = tabManager.activeOpenerContentViews(excluding: popupTab.id)
        #expect(activeOpeners.contains(where: { $0 === openerWebView }))

        var frozenTabIDs: [UUID] = []
        _ = tabManager.freezeIdleBackgroundTabs(
            now: Date(),
            normalMinIdleSeconds: 0,
            pinnedMinIdleSeconds: 0,
            containers: [openerTab.container],
            freezeAction: { tab in
                frozenTabIDs.append(tab.id)
                return true
            }
        )
        #expect(!frozenTabIDs.contains(openerTab.id))

        // Closing the popup restores focus, clears background host tracking, and re-enables .throttle.
        tabManager.closeTab(tab: popupTab, shouldTrackForRestore: false)
        #expect(tabManager.activeTab?.id == openerTab.id)
        #expect(openerWebView.configuration.preferences.inactiveSchedulingPolicy == .throttle)
        #expect(tabManager.activeOpenerContentViews(excluding: nil).isEmpty)

        openerTab.destroyWebView(preserveInteractionState: false)
    }

    @Test func appBundleAllowsArbitraryHTTPWebContentUnderATS() throws {
        let ats = try #require(
            Bundle.main.object(forInfoDictionaryKey: "NSAppTransportSecurity") as? [String: Any]
        )
        #expect(ats["NSAllowsArbitraryLoadsInWebContent"] as? Bool == true)
    }
}
