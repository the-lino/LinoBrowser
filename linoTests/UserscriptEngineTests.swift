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

        // Safety invariant: disabled by default in all Spaces.
        #expect(record.enabledSpaceIDs.isEmpty)
        #expect(store.enabledScripts(for: spaceA).isEmpty)
        #expect(store.enabledScripts(for: spaceB).isEmpty)

        // Enabling in Space A never enables in Space B.
        store.setEnabled(true, scriptID: record.id, spaceID: spaceA)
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

        // Proxy-bound Space with running SingBox port wires ProxyConfiguration.
        let customNodeBinding = SpaceProxyBinding.customNode(UUID())
        let proxiedCfg = try? UserscriptXHRService.makeSessionConfiguration(
            proxyBinding: customNodeBinding,
            localProxyPort: 17890,
            timeoutSeconds: 15,
            anonymous: false
        ).get()
        #expect(proxiedCfg != nil)
        #expect(proxiedCfg?.proxyConfigurations.count == 1)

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

        // 1. Disabled by default -> 0 userscripts injected (zero content tax).
        let profileA = BrowserEngineProfile(identifier: spaceA, isPrivate: false)
        let pageA = BrowserPage(
            profile: profileA,
            configuration: config,
            delegate: delegate,
            initialURL: targetURL,
            userscriptStore: store
        )
        defer { pageA.teardown() }
        #expect(pageA.lastInstalledUserscriptCount == 0)

        // 2. Enable in Space A -> unmatched URL still has 0 userscripts injected (Speedometer invariant!).
        store.setEnabled(true, scriptID: record.id, spaceID: spaceA)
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

        // 4. Space B (script not enabled) -> 0 userscripts.
        let profileB = BrowserEngineProfile(identifier: spaceB, isPrivate: false)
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
