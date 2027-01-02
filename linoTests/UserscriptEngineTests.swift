import Foundation
@testable import Lino
import Network
import Testing
import WebKit

@Suite(.serialized)
struct UserscriptEngineTests {
    private func makeTempDirectory() throws -> URL {
        let dir = FileManager.default.temporaryDirectory
            .appendingPathComponent("lino-userscript-tests-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        return dir
    }

    // MARK: - Metadata Parser (incl. real Immersive Translate CRLF header fixture)

    @Test func parsesImmersiveTranslateCRLFMetadataAccurately() {
        let header = [
            "// ==UserScript==",
            "// @name         Immersive Translate: AI Web, PDF & Video Translator",
            "// @description  Free Translate Website",
            "// @version      1.36.6",
            "// @namespace    https://immersive-translate.owenyoung.com/",
            "// @author       immersive translate",
            "// @match      *://*/*",
            "// @include    *",
            "// @exclude    https://accounts.example.com/*",
            "// @run-at     document-end",
            "// @inject-into    content",
            "// @grant       GM.getValue",
            "// @grant       GM.setValue",
            "// @grant       GM_xmlhttpRequest",
            "// @grant       GM.xmlHttpRequest",
            "// @grant       GM_registerMenuCommand",
            "// @grant       GM_addStyle",
            "// @grant       GM_addElement",
            "// @require     https://raw.githubusercontent.com/Tampermonkey/utils/refs/heads/main/requires/gh_2215_make_GM_xhr_more_parallel_again.js",
            "// @connect    translate.googleapis.com",
            "// @noframes",
            "// ==/UserScript==",
            "console.log('ok');"
        ].joined(separator: "\r\n")

        let meta = UserscriptMetadataParser.parse(source: header, fallbackName: "fallback.user.js")
        #expect(meta.name == "Immersive Translate: AI Web, PDF & Video Translator")
        #expect(meta.version == "1.36.6")
        #expect(meta.author == "immersive translate")
        #expect(meta.matches == ["*://*/*"])
        #expect(meta.includes == ["*"])
        #expect(meta.excludes == ["https://accounts.example.com/*"])
        #expect(meta.runAt == .documentEnd)
        #expect(meta.injectInto == "content")
        #expect(meta.grants.contains("GM.xmlHttpRequest"))
        #expect(meta.grants.contains("GM_addElement"))
        #expect(meta.requires.count == 1)
        #expect(meta.connects == ["translate.googleapis.com"])
        #expect(meta.noFrames == true)
        #expect(meta.isGrantNoneOnly == false)
    }

    @Test func parsesGrantNoneOnlyAndFallbackName() {
        let src = """
        // ==UserScript==
        // @match https://example.com/*
        // @run-at document-start
        // @grant none
        // ==/UserScript==
        """
        let meta = UserscriptMetadataParser.parse(source: src, fallbackName: "my-helper.user.js")
        #expect(meta.name == "my-helper")
        #expect(meta.version == "1.0")
        #expect(meta.runAt == .documentStart)
        #expect(meta.isGrantNoneOnly == true)
    }

    // MARK: - URL Matching

    @Test func urlMatcherHandlesMatchIncludeExcludeRegexAndRejectsNonWebSchemes() throws {
        let meta = UserscriptMetadata(
            name: "Matcher Test",
            version: "1.0",
            matches: ["https://*.example.com/docs/*"],
            includes: ["/^https:\\/\\/blog\\.test\\.org\\/post\\/\\d+/i"],
            excludes: ["https://secret.example.com/*"],
            runAt: .documentEnd,
            grants: ["GM_getValue"],
            requires: [],
            connects: [],
            noFrames: false
        )

        #expect(UserscriptURLMatcher.matches(metadata: meta, url: try #require(URL(string: "https://example.com/docs/intro"))))
        #expect(UserscriptURLMatcher.matches(metadata: meta, url: try #require(URL(string: "https://api.example.com/docs/v2"))))
        #expect(!UserscriptURLMatcher.matches(metadata: meta, url: try #require(URL(string: "http://example.com/docs/intro"))))
        #expect(!UserscriptURLMatcher.matches(metadata: meta, url: try #require(URL(string: "https://secret.example.com/docs/intro"))))
        #expect(UserscriptURLMatcher.matches(metadata: meta, url: try #require(URL(string: "https://blog.test.org/post/42"))))
        #expect(!UserscriptURLMatcher.matches(metadata: meta, url: try #require(URL(string: "https://blog.test.org/about"))))

        // Non-http(s) schemes are always rejected even with <all_urls>.
        let allURLs = UserscriptMetadata(
            name: "All",
            version: "1.0",
            matches: ["<all_urls>"],
            includes: ["*"],
            excludes: [],
            runAt: .documentEnd,
            grants: [],
            requires: [],
            connects: [],
            noFrames: false
        )
        #expect(UserscriptURLMatcher.matches(metadata: allURLs, url: try #require(URL(string: "https://wikipedia.org/"))))
        #expect(!UserscriptURLMatcher.matches(metadata: allURLs, url: try #require(URL(string: "file:///etc/passwd"))))
        #expect(!UserscriptURLMatcher.matches(metadata: allURLs, url: try #require(URL(string: "about:blank"))))
        #expect(!UserscriptURLMatcher.matches(metadata: allURLs, url: try #require(URL(string: "javascript:alert(1)"))))
    }

    // MARK: - Store & Per-Space Isolation

    @Test @MainActor func storeDefaultsDisabledIsolatesPerSpaceAndCleansOnDelete() async throws {
        let tempDir = try makeTempDirectory()
        defer { try? FileManager.default.removeItem(at: tempDir) }

        let store = UserscriptStore(baseDirectory: tempDir)
        let spaceA = UUID()
        let spaceB = UUID()

        let src = """
        // ==UserScript==
        // @name Storage Isolation Test
        // @version 1.0
        // @match https://example.com/*
        // @grant GM_getValue
        // @grant GM_setValue
        // ==/UserScript==
        """

        let draft = await store.prepareInstall(source: src, fetchRequires: false)
        let record = try store.commitInstall(draft)

        // Enabled by default in all Spaces unless explicitly disabled per Space.
        #expect(record.disabledSpaceIDs.isEmpty)
        #expect(store.enabledScripts(for: spaceA).map(\.id) == [record.id])
        #expect(store.enabledScripts(for: spaceB).map(\.id) == [record.id])

        // Disabling in Space B never disables in Space A.
        store.setEnabled(false, scriptID: record.id, spaceID: spaceB)
        #expect(store.enabledScripts(for: spaceA).map(\.id) == [record.id])
        #expect(store.enabledScripts(for: spaceB).isEmpty)

        // Storage written in Space A never leaks into Space B.
        store.setStorageValue(.string("secret-a"), forKey: "token", spaceID: spaceA, scriptID: record.id)
        #expect(store.storageSnapshot(spaceID: spaceA, scriptID: record.id)["token"] == .string("secret-a"))
        #expect(store.storageSnapshot(spaceID: spaceB, scriptID: record.id)["token"] == nil)

        store.setStorageValue(.int(99), forKey: "count", spaceID: spaceB, scriptID: record.id)
        let fileA = store.storageFileURL(spaceID: spaceA, scriptID: record.id)
        let fileB = store.storageFileURL(spaceID: spaceB, scriptID: record.id)
        #expect(FileManager.default.fileExists(atPath: fileA.path))
        #expect(FileManager.default.fileExists(atPath: fileB.path))

        // Deleting script clears storage across ALL Spaces.
        store.deleteScript(id: record.id)
        #expect(store.scripts.isEmpty)
        #expect(!FileManager.default.fileExists(atPath: fileA.path))
        #expect(!FileManager.default.fileExists(atPath: fileB.path))
        #expect(store.storageSnapshot(spaceID: spaceA, scriptID: record.id).isEmpty)
        #expect(store.storageSnapshot(spaceID: spaceB, scriptID: record.id).isEmpty)
    }

    @Test @MainActor func coalescedStorageFlushPersistsPendingWritesAndDeleteDoesNotResurrect() async throws {
        let tempDir = try makeTempDirectory()
        defer { try? FileManager.default.removeItem(at: tempDir) }

        let store = UserscriptStore(baseDirectory: tempDir, immediateStorageWrites: false)
        let spaceA = UUID()
        let src = """
        // ==UserScript==
        // @name Coalesced Flush Test
        // @version 1.0
        // @match https://example.com/*
        // @grant GM_setValue
        // ==/UserScript==
        """
        let draft = await store.prepareInstall(source: src, fetchRequires: false)
        let record = try store.commitInstall(draft)

        store.setStorageValue(.string("keep-me"), forKey: "token", spaceID: spaceA, scriptID: record.id)
        store.flushPendingStorageWrites()

        let fileURL = store.storageFileURL(spaceID: spaceA, scriptID: record.id)
        #expect(FileManager.default.fileExists(atPath: fileURL.path))
        let reloaded = UserscriptStore(baseDirectory: tempDir)
        #expect(reloaded.storageSnapshot(spaceID: spaceA, scriptID: record.id)["token"] == .string("keep-me"))

        store.setStorageValue(.string("gone"), forKey: "token", spaceID: spaceA, scriptID: record.id)
        store.deleteScript(id: record.id)
        store.flushPendingStorageWrites()
        #expect(!FileManager.default.fileExists(atPath: fileURL.path))
    }

    // MARK: - XHR Security & Space Proxy Config

    @Test func xhrServiceBlocksNonHTTPSchemesAndHonorsSpaceProxyRouting() {
        #expect((try? UserscriptXHRService.validateTargetURL("https://translate.googleapis.com/translate_a/single").get()) != nil)
        #expect((try? UserscriptXHRService.validateTargetURL("http://localhost:11434/api/chat").get()) != nil)

        if case .failure(.disallowedScheme("file")) = UserscriptXHRService.validateTargetURL("file:///etc/hosts") {
            // Expected
        } else {
            Issue.record("Expected file:// to be blocked")
        }

        if case .failure(.disallowedScheme("javascript")) = UserscriptXHRService.validateTargetURL("javascript:alert(1)") {
            // Expected
        } else {
            Issue.record("Expected javascript: to be blocked")
        }

        // Direct binding disables system proxy dictionary.
        let directCfg = try? UserscriptXHRService.makeSessionConfiguration(
            proxyBinding: .direct(bypassSystemProxy: false),
            localProxyPort: nil,
            timeoutSeconds: 15,
            anonymous: true
        ).get()
        #expect(directCfg != nil)
        #expect(directCfg?.connectionProxyDictionary?.isEmpty == true)
        #expect(directCfg?.httpShouldSetCookies == false)

        // Proxy-bound Space with running SingBox port wires ProxyConfiguration and accepts excludedDomains.
        let customNodeBinding = SpaceProxyBinding.customNode(UUID())
        let proxiedCfg = try? UserscriptXHRService.makeSessionConfiguration(
            proxyBinding: customNodeBinding,
            localProxyPort: 17890,
            timeoutSeconds: 15,
            anonymous: false,
            excludedDomains: ["localhost", "*.local"]
        ).get()
        #expect(proxiedCfg != nil)
        #expect(proxiedCfg?.proxyConfigurations.count == 1)

        // Direct bypassSystemProxy without running SingBox port must fail closed (never leak through TUN/system proxy).
        let directBypassFailClosed = UserscriptXHRService.makeSessionConfiguration(
            proxyBinding: .direct(bypassSystemProxy: true),
            localProxyPort: nil,
            timeoutSeconds: 15,
            anonymous: false
        )
        if case .failure(.proxyUnavailable) = directBypassFailClosed {
            // Expected fail-closed behavior
        } else {
            Issue.record("Expected direct bypassSystemProxy without local port to fail closed")
        }

        // Proxy-bound Space without running port fails closed (never silently falls back to direct).
        let failClosed = UserscriptXHRService.makeSessionConfiguration(
            proxyBinding: customNodeBinding,
            localProxyPort: nil,
            timeoutSeconds: 15,
            anonymous: false
        )
        if case .failure(.proxyUnavailable) = failClosed {
            // Expected fail-closed behavior
        } else {
            Issue.record("Expected proxy-bound Space without local port to fail closed")
        }

        let spaceA = UUID()
        let spaceB = UUID()
        let keyA = UserscriptXHRService.sessionPoolKey(
            spaceID: spaceA,
            proxyBinding: .system,
            localProxyPort: nil,
            anonymous: false,
            excludedDomains: ["localhost"]
        )
        let keyB = UserscriptXHRService.sessionPoolKey(
            spaceID: spaceB,
            proxyBinding: .system,
            localProxyPort: nil,
            anonymous: false,
            excludedDomains: ["localhost"]
        )
        #expect(keyA != keyB)
        #expect(keyA.hasPrefix(spaceA.uuidString))
        #expect(keyB.hasPrefix(spaceB.uuidString))
    }

    // MARK: - Shift-Left WKWebView / BrowserPage Integration & Zero Content-Tax Invariant

    @Test @MainActor func browserPageEnforcesZeroContentTaxAndRunsMatchedScriptWithIsolation() async throws {
        let tempDir = try makeTempDirectory()
        defer { try? FileManager.default.removeItem(at: tempDir) }

        // Start two tiny loopback HTTP servers:
        // - pageServer serves the main HTML page (origin A)
        // - apiServer serves a JSON endpoint with NO CORS headers (origin B) to prove GM_xmlhttpRequest bypasses CORS.
        let pageServer = try LoopbackHTTPServer(
            contentType: "text/html; charset=utf-8",
            body: "<!doctype html><html><head></head><body><p>Hello</p></body></html>"
        )
        defer { pageServer.stop() }
        let apiServer = try LoopbackHTTPServer(
            contentType: "application/json",
            body: "{\"translated\":\"你好世界\"}"
        )
        defer { apiServer.stop() }

        let store = UserscriptStore(baseDirectory: tempDir)
        let spaceA = UUID()
        let spaceB = UUID()
        let targetURL = try #require(URL(string: "http://127.0.0.1:\(pageServer.port)/page"))
        let apiURLString = "http://127.0.0.1:\(apiServer.port)/translate"
        let unmatchedURL = try #require(URL(string: "https://unrelated-speedometer.example/"))

        // Pre-seed a cached @require dependency.
        let requireURL = "https://cdn.example.com/helper.js"
        store.cacheRequireSource("const __helperMarker = 'require-loaded';", for: requireURL)

        let scriptSource = """
        // ==UserScript==
        // @name Integration Smoke Script
        // @version 1.2
        // @match http://127.0.0.1:\(pageServer.port)/*
        // @run-at document-end
        // @require https://cdn.example.com/helper.js
        // @grant GM_getValue
        // @grant GM_setValue
        // @grant GM_addStyle
        // @grant GM_registerMenuCommand
        // @grant GM_xmlhttpRequest
        // ==/UserScript==
        (function() {
          const prev = GM_getValue('runs', 0);
          const next = prev + 1;
          GM_setValue('runs', next);
          GM_addStyle('body { border-top: 3px solid rgb(1, 2, 3); }');
          document.documentElement.setAttribute('data-lino-runs', String(next));
          document.documentElement.setAttribute('data-lino-req', typeof __helperMarker === 'string' ? __helperMarker : 'missing');
          document.documentElement.setAttribute('data-lino-handler', GM_info.scriptHandler);
          GM_registerMenuCommand('Run Test Command', function() {
            document.documentElement.setAttribute('data-lino-menu-fired', 'yes');
          });
          GM_xmlhttpRequest({
            method: 'GET',
            url: '\(apiURLString)',
            responseType: 'json',
            onload: function(resp) {
              document.documentElement.setAttribute('data-lino-xhr', (resp.response && resp.response.translated) || 'bad');
            },
            onerror: function(err) {
              document.documentElement.setAttribute('data-lino-xhr', 'err:' + (err && err.error));
            }
          });
        })();
        """

        let draft = await store.prepareInstall(source: scriptSource, fetchRequires: false)
        let record = try store.commitInstall(draft)

        let delegate = RecordingUserscriptDelegate()
        let config = BrowserPageConfiguration.linoDefault(
            userScripts: [],
            privacySettings: SpacePrivacySettings()
        )

        // 1. Enabled by default in all Spaces -> matching URL injects 1 userscript.
        let profileA = BrowserEngineProfile(identifier: spaceA, isPrivate: false)
        defer { WKWebsiteDataStore.remove(forIdentifier: spaceA) { _ in } }
        let pageA = BrowserPage(
            profile: profileA,
            configuration: config,
            delegate: delegate,
            initialURL: targetURL,
            userscriptStore: store
        )
        defer { pageA.teardown() }
        #expect(pageA.lastInstalledUserscriptCount == 1)

        // 2. Unmatched URL still has 0 userscripts injected (Speedometer invariant!).
        let pageUnmatched = BrowserPage(
            profile: profileA,
            configuration: config,
            delegate: nil,
            initialURL: unmatchedURL,
            userscriptStore: store
        )
        defer { pageUnmatched.teardown() }
        #expect(pageUnmatched.lastInstalledUserscriptCount == 0)

        // 3. Private page -> 0 userscripts even on matching URL.
        let privateProfile = BrowserEngineProfile(identifier: spaceA, isPrivate: true)
        let privatePage = BrowserPage(
            profile: privateProfile,
            configuration: config,
            delegate: nil,
            initialURL: targetURL,
            userscriptStore: store
        )
        defer { privatePage.teardown() }
        #expect(privatePage.lastInstalledUserscriptCount == 0)

        // 4. Space B (explicitly disabled in Space B) -> 0 userscripts, Space A unaffected.
        store.setEnabled(false, scriptID: record.id, spaceID: spaceB)
        let profileB = BrowserEngineProfile(identifier: spaceB, isPrivate: false)
        defer { WKWebsiteDataStore.remove(forIdentifier: spaceB) { _ in } }
        let pageB = BrowserPage(
            profile: profileB,
            configuration: config,
            delegate: nil,
            initialURL: targetURL,
            userscriptStore: store
        )
        defer { pageB.teardown() }
        #expect(pageB.lastInstalledUserscriptCount == 0)

        // 5. Space A on matching URL -> executes @require, GM_setValue/getValue, GM_addStyle, GM_registerMenuCommand, GM_xmlhttpRequest.
        #expect(pageA.lastInstalledUserscriptCount == 1)
        let webViewA = try #require(pageA.contentView as? WKWebView)
        webViewA.load(URLRequest(url: targetURL))

        var runsAttr: String?
        for _ in 0..<80 {
            if let val = try? await webViewA.evaluateJavaScript(
                "document.documentElement.getAttribute('data-lino-runs')"
            ) as? String, !val.isEmpty {
                runsAttr = val
                break
            }
            try await Task.sleep(nanoseconds: 50_000_000)
        }

        #expect(runsAttr == "1")
        let reqAttr = try? await webViewA.evaluateJavaScript(
            "document.documentElement.getAttribute('data-lino-req')"
        ) as? String
        #expect(reqAttr == "require-loaded")

        let handlerAttr = try? await webViewA.evaluateJavaScript(
            "document.documentElement.getAttribute('data-lino-handler')"
        ) as? String
        #expect(handlerAttr == "Lino")

        // Wait for cross-origin GM_xmlhttpRequest (bypasses CORS via native URLSession bridge).
        var xhrAttr: String?
        for _ in 0..<60 {
            if let val = try? await webViewA.evaluateJavaScript(
                "document.documentElement.getAttribute('data-lino-xhr')"
            ) as? String, !val.isEmpty {
                xhrAttr = val
                break
            }
            try await Task.sleep(nanoseconds: 50_000_000)
        }
        #expect(xhrAttr == "你好世界")

        // Verify page world CANNOT see the privileged userscript message handler.
        let pageHasBridge = try? await webViewA.evaluateJavaScript(
            "Boolean(window.webkit && window.webkit.messageHandlers && window.webkit.messageHandlers.linoUserscript)"
        ) as? Bool
        #expect(pageHasBridge == false)

        // Verify GM_addStyle applied.
        let borderTop = try? await webViewA.evaluateJavaScript(
            "getComputedStyle(document.body).borderTopColor"
        ) as? String
        #expect(borderTop == "rgb(1, 2, 3)")

        // Wait for async storage & menu command bridge messages to land.
        for _ in 0..<40 {
            if !delegate.menuCommands.isEmpty,
               store.storageSnapshot(spaceID: spaceA, scriptID: record.id)["runs"] == .int(1)
            {
                break
            }
            try await Task.sleep(nanoseconds: 25_000_000)
        }
        #expect(store.storageSnapshot(spaceID: spaceA, scriptID: record.id)["runs"] == .int(1))
        #expect(store.storageSnapshot(spaceID: spaceB, scriptID: record.id).isEmpty)
        #expect(delegate.menuCommands.count == 1)
        #expect(delegate.menuCommands.first?.caption == "Run Test Command")

        // Invoke GM_registerMenuCommand callback from native and verify execution in isolated world.
        let cmd = try #require(delegate.menuCommands.first)
        pageA.invokeUserscriptMenuCommand(scriptID: cmd.scriptID, commandID: cmd.commandID)
        var menuFired: String?
        for _ in 0..<40 {
            if let v = try? await webViewA.evaluateJavaScript(
                "document.documentElement.getAttribute('data-lino-menu-fired')"
            ) as? String, v == "yes" {
                menuFired = v
                break
            }
            try await Task.sleep(nanoseconds: 25_000_000)
        }
        #expect(menuFired == "yes")

        // 6. Reload -> synchronous GM_getValue picks up persisted value (1 -> 2).
        webViewA.load(URLRequest(url: targetURL))
        var runsAfterReload: String?
        for _ in 0..<80 {
            if let val = try? await webViewA.evaluateJavaScript(
                "document.documentElement.getAttribute('data-lino-runs')"
            ) as? String, val == "2" {
                runsAfterReload = val
                break
            }
            try await Task.sleep(nanoseconds: 50_000_000)
        }
        #expect(runsAfterReload == "2")

        // 7. Disabling stops execution on subsequent load.
        store.setEnabled(false, scriptID: record.id, spaceID: spaceA)
        #expect(pageA.lastInstalledUserscriptCount == 0)
        webViewA.load(URLRequest(url: targetURL))
        try await Task.sleep(nanoseconds: 300_000_000)
        let afterDisable = try? await webViewA.evaluateJavaScript(
            "document.documentElement.getAttribute('data-lino-runs')"
        ) as? String
        #expect(afterDisable == nil || afterDisable == "")
    }

    @Test func autoDetectorRecognizesUserscriptURLsAndScriptPages() {
        #expect(UserscriptAutoDetector.isUserscriptURL(URL(string: "https://update.greasyfork.org/scripts/444969/My%20Novel%20Reader.user.js")!))
        #expect(UserscriptAutoDetector.isUserscriptURL(URL(string: "https://example.com/dl?id=1")!, suggestedFilename: "helper.user.js"))
        #expect(!UserscriptAutoDetector.isUserscriptURL(URL(string: "https://example.com/app.js")!))
        #expect(!UserscriptAutoDetector.isUserscriptURL(URL(string: "file:///tmp/test.user.js")!))

        // GitHub /blob/ -> raw.githubusercontent.com
        let ghBlob = URL(string: "https://github.com/user/repo/blob/main/scripts/helper.user.js")!
        #expect(UserscriptAutoDetector.directUserscriptURL(forPageURL: ghBlob)?.absoluteString
            == "https://raw.githubusercontent.com/user/repo/main/scripts/helper.user.js")
        #expect(UserscriptAutoDetector.directUserscriptURL(forPageURL: URL(string: "https://github.com/user/repo/blob/main/app.js")!) == nil)

        // OpenUserJS script page -> install URL
        let oujs = URL(string: "https://openuserjs.org/scripts/author/CoolScript")!
        #expect(UserscriptAutoDetector.directUserscriptURL(forPageURL: oujs)?.absoluteString
            == "https://openuserjs.org/install/author/CoolScript.user.js")

        // Greasy Fork & Sleazy Fork detail pages vs non-detail pages
        let gfDetail = URL(string: "https://greasyfork.org/zh-CN/scripts/444969-my-novel-reader")!
        #expect(UserscriptAutoDetector.greasyForkScriptInfo(for: gfDetail)?.scriptID == "444969")
        #expect(UserscriptAutoDetector.greasyForkFallbackInstallURL(for: gfDetail)?.absoluteString
            == "https://update.greasyfork.org/scripts/444969/script.user.js")
        #expect(UserscriptAutoDetector.greasyForkScriptInfo(for: URL(string: "https://greasyfork.org/zh-CN")!) == nil)
        #expect(UserscriptAutoDetector.greasyForkScriptInfo(for: URL(string: "https://greasyfork.org/zh-CN/scripts/444969-my-novel-reader/feedback")!) == nil)

        // ==UserScript== header validation (including BOM)
        let validSource = "\u{FEFF}// ==UserScript==\n// @name Test\n// ==/UserScript==\nconsole.log(1);"
        #expect(UserscriptMetadataParser.hasUserScriptHeader(in: validSource))
        #expect(!UserscriptMetadataParser.hasUserScriptHeader(in: "<html>404 Not Found</html>"))
        #expect(!UserscriptMetadataParser.hasUserScriptHeader(in: "console.log('plain js');"))
    }

    @Test @MainActor func storeUpdatesExistingUserscriptInPlacePreservingSpaceStateAndStorage() async throws {
        let tempDir = FileManager.default.temporaryDirectory
            .appendingPathComponent("lino-userscript-update-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: tempDir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: tempDir) }

        let store = UserscriptStore(baseDirectory: tempDir)
        let spaceA = UUID()
        let spaceB = UUID()

        let v1Source = """
        // ==UserScript==
        // @name Reader Helper
        // @namespace https://example.com/reader
        // @version 1.0.0
        // @match https://example.com/*
        // ==/UserScript==
        console.log('v1');
        """
        let v1Draft = await store.prepareInstall(
            source: v1Source,
            sourceURL: "https://update.greasyfork.org/scripts/123/reader.user.js",
            fetchRequires: false
        )
        let v1Record = try store.commitInstall(v1Draft)
        store.setEnabled(false, scriptID: v1Record.id, spaceID: spaceB)
        store.setStorageValue(.string("dark"), forKey: "theme", spaceID: spaceA, scriptID: v1Record.id)

        let v2Source = """
        // ==UserScript==
        // @name Reader Helper
        // @namespace https://example.com/reader
        // @version 2.0.0
        // @match https://example.com/*
        // ==/UserScript==
        console.log('v2');
        """
        let v2Draft = await store.prepareInstall(
            source: v2Source,
            sourceURL: "https://update.greasyfork.org/scripts/123/reader.user.js",
            fetchRequires: false
        )
        let matched = store.findExistingRecord(matching: v2Draft.metadata, sourceURL: v2Draft.sourceURL)
        #expect(matched?.id == v1Record.id)

        let updated = try store.commitInstallOrUpdate(v2Draft, replacing: matched?.id)
        #expect(updated.id == v1Record.id)
        #expect(updated.metadata.version == "2.0.0")
        #expect(store.scripts.count == 1)
        #expect(!updated.isEnabled(in: spaceB))
        #expect(updated.isEnabled(in: spaceA))
        #expect(store.storageSnapshot(spaceID: spaceA, scriptID: updated.id)["theme"] == .string("dark"))
        #expect(store.sourceCode(for: updated.id)?.contains("console.log('v2');") == true)
    }

    @Test @MainActor func migratesV150LegacyEnabledSpaceIDsWithoutSilentlyEnablingDisabledSpaces() throws {
        let tempDir = try makeTempDirectory()
        defer { try? FileManager.default.removeItem(at: tempDir) }

        let spaceA = UUID()
        let spaceB = UUID()
        let spaceC = UUID()
        let scriptPartialID = UUID()
        let scriptAllOffID = UUID()

        // Write a real v1.5.0 manifest using opt-in `enabledSpaceIDs` (no `disabledSpaceIDs` key).
        let legacyManifestJSON = """
        [
          {
            "enabledSpaceIDs": ["\(spaceA.uuidString)"],
            "id": "\(scriptPartialID.uuidString)",
            "installedAt": 700000000,
            "metadata": {
              "connects": [],
              "excludes": [],
              "grants": ["none"],
              "includes": [],
              "matches": ["https://example.com/*"],
              "name": "Partial Script",
              "noFrames": false,
              "requires": [],
              "runAt": "document-end",
              "version": "1.0"
            },
            "sourceFileName": "\(scriptPartialID.uuidString).user.js",
            "updatedAt": 700000000
          },
          {
            "enabledSpaceIDs": [],
            "id": "\(scriptAllOffID.uuidString)",
            "installedAt": 700000000,
            "metadata": {
              "connects": [],
              "excludes": [],
              "grants": ["none"],
              "includes": [],
              "matches": ["*://*/*"],
              "name": "Disabled Everywhere Script",
              "noFrames": false,
              "requires": [],
              "runAt": "document-end",
              "version": "1.0"
            },
            "sourceFileName": "\(scriptAllOffID.uuidString).user.js",
            "updatedAt": 700000000
          }
        ]
        """
        try legacyManifestJSON.write(
            to: tempDir.appendingPathComponent("manifest.json"),
            atomically: true,
            encoding: .utf8
        )

        let store = UserscriptStore(baseDirectory: tempDir)
        #expect(store.scripts.count == 2)

        // Before Space IDs are supplied, v1.5.0 opt-in semantics must still hold.
        let partialPre = try #require(store.record(for: scriptPartialID))
        let allOffPre = try #require(store.record(for: scriptAllOffID))
        #expect(partialPre.isEnabled(in: spaceA) == true)
        #expect(partialPre.isEnabled(in: spaceB) == false)
        #expect(allOffPre.isEnabled(in: spaceA) == false)
        #expect(allOffPre.isEnabled(in: spaceB) == false)

        // Migrate against existing Spaces [spaceA, spaceB].
        store.migrateLegacySpaceEnablementIfNeeded(knownSpaceIDs: [spaceA, spaceB])

        let partialPost = try #require(store.record(for: scriptPartialID))
        let allOffPost = try #require(store.record(for: scriptAllOffID))
        #expect(partialPost.legacyEnabledSpaceIDs == nil)
        #expect(partialPost.disabledSpaceIDs == [spaceB])
        #expect(allOffPost.legacyEnabledSpaceIDs == nil)
        #expect(allOffPost.disabledSpaceIDs == [spaceA, spaceB])

        // Persisted JSON must now use `disabledSpaceIDs` and no longer contain `enabledSpaceIDs`.
        let persistedText = try String(contentsOf: tempDir.appendingPathComponent("manifest.json"), encoding: .utf8)
        #expect(persistedText.contains("disabledSpaceIDs"))
        #expect(!persistedText.contains("enabledSpaceIDs"))

        // Reload from disk and confirm v1.5.0 per-Space choices are preserved while future Space C defaults enabled.
        let reloaded = UserscriptStore(baseDirectory: tempDir)
        let partialReloaded = try #require(reloaded.record(for: scriptPartialID))
        let allOffReloaded = try #require(reloaded.record(for: scriptAllOffID))
        #expect(partialReloaded.isEnabled(in: spaceA) == true)
        #expect(partialReloaded.isEnabled(in: spaceB) == false)
        #expect(partialReloaded.isEnabled(in: spaceC) == true)
        #expect(allOffReloaded.isEnabled(in: spaceA) == false)
        #expect(allOffReloaded.isEnabled(in: spaceB) == false)
    }
}

private final class LoopbackHTTPServer {
    private let listener: NWListener
    private let queue = DispatchQueue(label: "lino.test.loopback-http")
    let port: UInt16

    init(contentType: String, body: String) throws {
        let params = NWParameters.tcp
        params.requiredLocalEndpoint = NWEndpoint.hostPort(host: .ipv4(.loopback), port: .any)
        let listener = try NWListener(using: params)
        self.listener = listener

        let readySem = DispatchSemaphore(value: 0)
        var resolvedPort: UInt16 = 0
        let bodyData = Data(body.utf8)
        let header = "HTTP/1.1 200 OK\r\nContent-Type: \(contentType)\r\nContent-Length: \(bodyData.count)\r\nConnection: close\r\n\r\n"
        let responseData = Data(header.utf8) + bodyData

        listener.stateUpdateHandler = { state in
            if case .ready = state {
                resolvedPort = listener.port?.rawValue ?? 0
                readySem.signal()
            } else if case .failed = state {
                readySem.signal()
            }
        }
        let connQueue = queue
        listener.newConnectionHandler = { conn in
            conn.start(queue: connQueue)
            conn.receive(minimumIncompleteLength: 1, maximumLength: 65536) { _, _, _, _ in
                conn.send(content: responseData, completion: .contentProcessed { _ in
                    conn.cancel()
                })
            }
        }
        listener.start(queue: connQueue)
        _ = readySem.wait(timeout: .now() + 5)
        self.port = resolvedPort
    }

    func stop() {
        listener.cancel()
    }
}

private final class RecordingUserscriptDelegate: BrowserPageDelegate {
    var menuCommands: [UserscriptMenuCommand] = []

    func browserPage(_ page: BrowserPage, didUpdateUserscriptMenuCommands commands: [UserscriptMenuCommand]) {
        menuCommands = commands
    }
}
